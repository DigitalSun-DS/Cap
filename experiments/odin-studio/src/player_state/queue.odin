package player_state

SUITE_PATH :: "src/player_state"

SLOTS :: 5

Queue :: struct {
	order:      [SLOTS]int,
	head:       int,
	len:        int,
	free:       [SLOTS]int,
	free_len:   int,
	presenting: int,
}

init :: proc() -> Queue {
	queue: Queue
	reset(&queue)
	return queue
}

reset :: proc(queue: ^Queue) {
	queue^ = {}
	for slot in 0 ..< SLOTS {
		queue.free[slot] = slot
	}
	queue.free_len = SLOTS
	queue.presenting = -1
}

take_free :: proc(queue: ^Queue) -> (slot: int, ok: bool) {
	if queue.free_len <= 0 {
		return -1, false
	}
	queue.free_len -= 1
	return queue.free[queue.free_len], true
}

release :: proc(queue: ^Queue, slot: int) -> bool {
	if slot < 0 || slot >= SLOTS || queue.free_len >= SLOTS {
		return false
	}
	queue.free[queue.free_len] = slot
	queue.free_len += 1
	return true
}

push :: proc(queue: ^Queue, slot: int) -> bool {
	if slot < 0 || slot >= SLOTS || queue.len >= SLOTS {
		return false
	}
	queue.order[(queue.head + queue.len) % SLOTS] = slot
	queue.len += 1
	return true
}

pop_oldest :: proc(queue: ^Queue) -> (slot: int, ok: bool) {
	if queue.len <= 0 {
		return -1, false
	}
	slot = queue.order[queue.head]
	queue.head = (queue.head + 1) % SLOTS
	queue.len -= 1
	return slot, true
}

oldest :: proc(queue: ^Queue) -> (slot: int, ok: bool) {
	if queue.len <= 0 {
		return -1, false
	}
	return queue.order[queue.head], true
}

newest :: proc(queue: ^Queue) -> (slot: int, ok: bool) {
	if queue.len <= 0 {
		return -1, false
	}
	return queue.order[(queue.head + queue.len - 1) % SLOTS], true
}

clear_queued :: proc(queue: ^Queue) {
	for queue.len > 0 {
		slot, ok := pop_oldest(queue)
		if !ok {
			return
		}
		_ = release(queue, slot)
	}
}

release_presenting :: proc(queue: ^Queue) {
	if queue.presenting >= 0 {
		_ = release(queue, queue.presenting)
		queue.presenting = -1
	}
}

apply_selection :: proc(
	queue: ^Queue,
	dropped, chosen: int,
) -> (slot: int, drained: int, ok: bool) {
	if dropped < 0 || chosen < -1 || dropped > queue.len {
		return -1, 0, false
	}
	drained = dropped
	for _ in 0 ..< dropped {
		old, found := pop_oldest(queue)
		if !found {
			return -1, drained, false
		}
		_ = release(queue, old)
	}
	if chosen < 0 || chosen >= queue.len {
		return -1, drained, false
	}
	for _ in 0 ..< chosen {
		skipped, found := pop_oldest(queue)
		if !found {
			return -1, drained, false
		}
		_ = release(queue, skipped)
	}
	found: bool
	slot, found = pop_oldest(queue)
	if !found {
		return -1, drained, false
	}
	release_presenting(queue)
	queue.presenting = slot
	return slot, drained + chosen, true
}

// Removes the entry at `index` and returns it, leaving the entries on both
// sides in place: a paused rewind keeps the frames behind the presented one.
take_at :: proc(queue: ^Queue, index: int) -> (slot: int, ok: bool) {
	if index < 0 || index >= queue.len {
		return -1, false
	}
	slot = queue.order[(queue.head + index) % SLOTS]
	for shift in index ..< queue.len - 1 {
		queue.order[(queue.head + shift) % SLOTS] =
			queue.order[(queue.head + shift + 1) % SLOTS]
	}
	queue.len -= 1
	return slot, true
}

valid :: proc(queue: ^Queue) -> bool {
	if queue.len < 0 || queue.len > SLOTS || queue.free_len < 0 || queue.free_len > SLOTS {
		return false
	}
	seen: [SLOTS]bool
	for index in 0 ..< queue.len {
		slot := queue.order[(queue.head + index) % SLOTS]
		if slot < 0 || slot >= SLOTS || seen[slot] {
			return false
		}
		seen[slot] = true
	}
	if queue.presenting >= 0 {
		if queue.presenting >= SLOTS || seen[queue.presenting] {
			return false
		}
		seen[queue.presenting] = true
	}
	for index in 0 ..< queue.free_len {
		slot := queue.free[index]
		if slot < 0 || slot >= SLOTS || seen[slot] {
			return false
		}
		seen[slot] = true
	}
	occupied := queue.len + queue.free_len
	if queue.presenting >= 0 {
		occupied += 1
	}
	return occupied == SLOTS
}
