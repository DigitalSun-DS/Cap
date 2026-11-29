package loop

import "core:sync"
import "core:time"

import "../pacing"
import "../queue"

SUITE_PATH :: "src/recorder/loop"

ERROR_MAX :: 512

Source :: struct {
	data:  rawptr,
	frame: proc(data: rawptr) -> []u8,
	lost:  proc(data: rawptr) -> bool,
	error: proc(data: rawptr) -> string,
}

Sink :: struct {
	data:  rawptr,
	write: proc(data: rawptr, frame: []u8) -> bool,
}

Capture_Step :: enum u8 {
	Idle,
	Pushed,
	Evicted,
	Failed,
}

Encoder_Step :: enum u8 {
	Idle,
	Wrote,
	Finished,
	Failed,
}

Loop :: struct {
	source:          Source,
	sink:            Sink,
	queue:           queue.Frame_Queue,
	fps:             int,
	interval_ns:     i64,
	last_capture_ns: i64,
	captured:        int,
	encoded:         int,
	drops:           u64,
	repeats:         u64,
	capture_steps:   u64,
	encoder_failed:  b32,
	error:           [ERROR_MAX]u8,
	error_len:       int,
	last_slot:       int,
	frame_slot:      int,
	frame_index:     u64,
	have_frame:      bool,
}

init :: proc(l: ^Loop, frame_bytes, fps: int, source: Source, sink: Sink) {
	destroy(l)
	l.fps = max(fps, 1)
	l.interval_ns = time.duration_nanoseconds(time.Second / time.Duration(l.fps))
	l.source = source
	l.sink = sink
	l.last_slot = -1
	l.frame_slot = -1
	l.captured = 0
	l.encoded = 0
	l.drops = 0
	l.repeats = 0
	l.capture_steps = 0
	l.error_len = 0
	l.error = {}
	queue.frame_queue_init(&l.queue, frame_bytes)
}

destroy :: proc(l: ^Loop) {
	queue.frame_queue_destroy(&l.queue)
	l.source = {}
	l.sink = {}
	l.last_capture_ns = 0
	l.last_slot = -1
	l.frame_slot = -1
	l.frame_index = 0
	l.have_frame = false
	l.encoder_failed = false
}

fail :: proc(l: ^Loop, message: string) {
	n := min(len(message), len(l.error))
	copy(l.error[:n], message)
	l.error_len = n
}

error_text :: proc(l: ^Loop) -> string {
	return string(l.error[:l.error_len])
}

failed :: proc(l: ^Loop) -> bool {
	return bool(sync.atomic_load(&l.encoder_failed))
}

capture_step :: proc(l: ^Loop, elapsed_ns: i64) -> Capture_Step {
	_ = sync.atomic_add(&l.capture_steps, 1)
	if l.source.lost != nil && l.source.lost(l.source.data) {
		message := "capture stopped"
		if l.source.error != nil {
			if text := l.source.error(l.source.data); text != "" {
				message = text
			}
		}
		fail(l, message)
		return .Failed
	}
	if failed(l) {
		fail(l, "the encoder stopped accepting frames")
		return .Failed
	}
	due, next_ns := pacing.tick_due(elapsed_ns, l.last_capture_ns, l.interval_ns)
	if !due {
		return .Idle
	}
	frame := l.source.frame(l.source.data)
	if len(frame) == 0 {
		return .Idle
	}
	dropped, queued := queue.frame_queue_push(&l.queue, frame)
	if !queued {
		if dropped {
			_ = sync.atomic_add(&l.drops, 1)
		}
		l.last_capture_ns = next_ns
		return .Idle
	}
	if dropped {
		_ = sync.atomic_add(&l.drops, 1)
	}
	_ = sync.atomic_add(&l.captured, 1)
	l.last_capture_ns = next_ns
	if dropped {
		return .Evicted
	}
	return .Pushed
}

encoder_step :: proc(l: ^Loop, elapsed_ns: i64) -> Encoder_Step {
	if failed(l) {
		return .Failed
	}
	if !l.have_frame {
		if entry, ok := queue.frame_queue_take(&l.queue); ok {
			l.frame_slot = entry.slot
			l.frame_index = entry.index
			l.have_frame = true
		}
	}
	if !l.have_frame && l.last_slot < 0 {
		if queue.frame_queue_finished(&l.queue) {
			return .Finished
		}
		return .Idle
	}

	target := pacing.frames_for_span(time.Duration(elapsed_ns), l.fps)
	index, claimed := queue.frame_queue_claim(&l.queue, target)
	if !claimed {
		if queue.frame_queue_finished(&l.queue) {
			return .Finished
		}
		return .Idle
	}

	use_frame := l.have_frame && (l.frame_index <= u64(index) || l.last_slot < 0)
	source := use_frame ? l.frame_slot : l.last_slot
	if source < 0 {
		return .Idle
	}
	if l.sink.write == nil || !l.sink.write(l.sink.data, l.queue.buffers[source]) {
		sync.atomic_store(&l.encoder_failed, true)
		return .Failed
	}
	_ = sync.atomic_add(&l.encoded, 1)
	if !use_frame {
		_ = sync.atomic_add(&l.repeats, 1)
	}
	if use_frame {
		if l.last_slot >= 0 {
			queue.frame_queue_release(&l.queue, l.last_slot)
		}
		l.last_slot = l.frame_slot
		l.have_frame = false
	}
	return .Wrote
}

finish :: proc(l: ^Loop, final_frames: int) {
	_ = queue.frame_queue_finish(&l.queue, final_frames)
}

finish_encoder :: proc(l: ^Loop) {
	if l.have_frame {
		queue.frame_queue_release(&l.queue, l.frame_slot)
		l.have_frame = false
	}
	if l.last_slot >= 0 {
		queue.frame_queue_release(&l.queue, l.last_slot)
		l.last_slot = -1
	}
}
