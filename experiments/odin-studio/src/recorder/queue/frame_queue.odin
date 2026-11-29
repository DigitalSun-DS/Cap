package queue

import "core:sync"

SUITE_PATH :: "src/recorder/queue"

CAPTURE_QUEUE_SLOTS   :: 4
CAPTURE_QUEUE_BUFFERS :: CAPTURE_QUEUE_SLOTS + 2

// Bounded CFR queue: a full queue evicts its oldest frame so capture never
// blocks; the encoder worker repeats the last frame for late ticks.
Queue_Entry :: struct {
	slot:  int,
	index: u64,
}

Frame_Queue :: struct {
	lock:         sync.Mutex,
	buffers:      [CAPTURE_QUEUE_BUFFERS][]u8,
	free:         [CAPTURE_QUEUE_BUFFERS]int,
	ready:        [CAPTURE_QUEUE_BUFFERS]Queue_Entry,
	free_count:   int,
	ready_head:   int,
	ready_count:  int,
	next_index:   u64,
	encoded:      int,
	final_frames: int,
	frame_bytes:  int,
	closed:       bool,
}

frame_queue_init :: proc(q: ^Frame_Queue, frame_bytes: int) {
	frame_queue_destroy(q)
	q.frame_bytes = frame_bytes
	for i in 0 ..< CAPTURE_QUEUE_BUFFERS {
		q.buffers[i] = make([]u8, frame_bytes)
		q.free[i] = i
	}
	q.free_count = CAPTURE_QUEUE_BUFFERS
}

frame_queue_destroy :: proc(q: ^Frame_Queue) {
	for i in 0 ..< CAPTURE_QUEUE_BUFFERS {
		if q.buffers[i] != nil {
			delete(q.buffers[i])
			q.buffers[i] = nil
		}
	}
	q.free_count = 0
	q.ready_head = 0
	q.ready_count = 0
	q.next_index = 0
	q.encoded = 0
	q.final_frames = 0
	q.frame_bytes = 0
	q.closed = false
}

frame_queue_push :: proc(q: ^Frame_Queue, frame: []u8) -> (dropped: bool, ok: bool) {
	if len(frame) != q.frame_bytes {
		return false, false
	}

	sync.lock(&q.lock)
	defer sync.unlock(&q.lock)

	if q.closed {
		return false, false
	}

	if q.free_count == 0 {
		if q.ready_count == 0 {
			return true, false
		}
		evicted := q.ready[q.ready_head]
		q.ready_head = (q.ready_head + 1) % CAPTURE_QUEUE_BUFFERS
		q.ready_count -= 1
		q.free[q.free_count] = evicted.slot
		q.free_count += 1
		dropped = true
	}

	slot := q.free[q.free_count - 1]
	q.free_count -= 1
	copy(q.buffers[slot], frame)
	tail := (q.ready_head + q.ready_count) % CAPTURE_QUEUE_BUFFERS
	q.ready[tail] = Queue_Entry{slot = slot, index = q.next_index}
	q.next_index += 1
	q.ready_count += 1
	return dropped, true
}

frame_queue_take :: proc(q: ^Frame_Queue) -> (entry: Queue_Entry, ok: bool) {
	sync.lock(&q.lock)
	defer sync.unlock(&q.lock)

	if q.ready_count == 0 {
		return {}, false
	}
	entry = q.ready[q.ready_head]
	q.ready_head = (q.ready_head + 1) % CAPTURE_QUEUE_BUFFERS
	q.ready_count -= 1
	return entry, true
}

frame_queue_release :: proc(q: ^Frame_Queue, slot: int) {
	if slot < 0 || slot >= CAPTURE_QUEUE_BUFFERS {
		return
	}

	sync.lock(&q.lock)
	defer sync.unlock(&q.lock)

	for i in 0 ..< q.free_count {
		if q.free[i] == slot {
			return
		}
	}
	if q.free_count < CAPTURE_QUEUE_BUFFERS {
		q.free[q.free_count] = slot
		q.free_count += 1
	}
}

frame_queue_claim :: proc(q: ^Frame_Queue, target: int) -> (index: int, ok: bool) {
	sync.lock(&q.lock)
	defer sync.unlock(&q.lock)

	limit := target
	if q.closed {
		limit = q.final_frames
	}
	if q.encoded >= limit {
		return q.encoded, false
	}
	index = q.encoded
	q.encoded += 1
	return index, true
}

frame_queue_finish :: proc(q: ^Frame_Queue, final: int) -> int {
	sync.lock(&q.lock)
	defer sync.unlock(&q.lock)

	limit := max(final, q.encoded)
	q.final_frames = limit
	q.closed = true
	return limit
}

frame_queue_finished :: proc(q: ^Frame_Queue) -> bool {
	sync.lock(&q.lock)
	defer sync.unlock(&q.lock)
	return q.closed
}
