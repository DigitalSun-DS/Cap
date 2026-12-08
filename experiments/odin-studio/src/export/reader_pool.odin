package export

import "../model"

// A frame reads at most one primary reader per drawn layer plus one outgoing
// reader per active transition, so two readers per media track bound any
// frame. Capacity is concurrent demand, never the timeline source count.
READER_POOL_MAX :: 2 * model.MAX_MEDIA_TRACKS

// The outgoing half of a crossfade is read every frame while the transition is
// active, so this window only affects cuts and layer toggles. Two idle frames
// let a toggled layer return without a reopen while still closing a cut's old
// source promptly: a reader last used at frame L survives L+1 and L+2 and
// closes at the end of L+3 (`frame - frames[slot] > READER_KEEP_FRAMES`).
READER_KEEP_FRAMES :: 2

Reader_Acquire_Kind :: enum {
	None,
	Hit,
	Open,
	Evict_Open,
}

// Evict_Open means the caller must close `slot` before opening it again.
Reader_Acquire :: struct {
	kind: Reader_Acquire_Kind,
	slot: int,
}

Reader_Trim :: struct {
	slots: [READER_POOL_MAX]int,
	count: int,
}

// Reader_Pool is the pure LRU table the GPU host maps onto Media Foundation
// readers. Keys are source indices; the caller owns opening and closing the
// handles behind each slot.
Reader_Pool :: struct {
	capacity:  int,
	keys:      [READER_POOL_MAX]int,
	ticks:     [READER_POOL_MAX]u64,
	frames:    [READER_POOL_MAX]u64,
	busy:      [READER_POOL_MAX]bool,
	count:     int,
	frame:     u64,
	tick:      u64,
	peak:      int,
	opens:     int,
	evictions: int,
}

reader_pool_init :: proc(pool: ^Reader_Pool, capacity: int) {
	pool^ = {
		capacity = clamp(capacity, 1, READER_POOL_MAX),
	}
	for index in 0 ..< READER_POOL_MAX {
		pool.keys[index] = -1
	}
}

reader_pool_begin_frame :: proc(pool: ^Reader_Pool) {
	pool.frame += 1
	for index in 0 ..< READER_POOL_MAX {
		pool.busy[index] = false
	}
}

// acquire pins a source for the current frame. A busy entry is never evicted,
// so a frame can only fail when its demand exceeds the configured capacity.
reader_pool_acquire :: proc(pool: ^Reader_Pool, key: int) -> (result: Reader_Acquire, ok: bool) {
	if pool == nil || key < 0 {
		return {}, false
	}
	pool.tick += 1
	for index in 0 ..< READER_POOL_MAX {
		if pool.keys[index] == key {
			pool.ticks[index] = pool.tick
			pool.frames[index] = pool.frame
			pool.busy[index] = true
			return {kind = .Hit, slot = index}, true
		}
	}
	slot := -1
	evicted := false
	if pool.count < pool.capacity {
		for index in 0 ..< READER_POOL_MAX {
			if pool.keys[index] == -1 {
				slot = index
				break
			}
		}
	}
	if slot < 0 {
		oldest := max(u64)
		for index in 0 ..< READER_POOL_MAX {
			if pool.keys[index] == -1 || pool.busy[index] {
				continue
			}
			if pool.ticks[index] < oldest {
				oldest = pool.ticks[index]
				slot = index
			}
		}
		if slot < 0 {
			return {}, false
		}
		evicted = true
		pool.evictions += 1
	} else {
		pool.count += 1
		if pool.count > pool.peak {
			pool.peak = pool.count
		}
	}
	pool.keys[slot] = key
	pool.ticks[slot] = pool.tick
	pool.frames[slot] = pool.frame
	pool.busy[slot] = true
	return {kind = evicted ? .Evict_Open : .Open, slot = slot}, true
}

// opened records a successful handle open; the host calls it only after the
// media foundation open returns true.
reader_pool_opened :: proc(pool: ^Reader_Pool) {
	pool.opens += 1
}

// abort rolls back an entry whose handle failed to open, so a failed open
// leaves no key, count or open behind.
reader_pool_abort :: proc(pool: ^Reader_Pool, slot: int) {
	if slot < 0 || slot >= READER_POOL_MAX || pool.keys[slot] == -1 {
		return
	}
	pool.keys[slot] = -1
	pool.busy[slot] = false
	pool.count -= 1
}

// end_frame releases entries outside the keep window and returns the slots the
// caller must close. The current frame's entries stay pinned until it returns.
reader_pool_end_frame :: proc(pool: ^Reader_Pool) -> (trim: Reader_Trim) {
	for index in 0 ..< READER_POOL_MAX {
		if pool.keys[index] == -1 || pool.busy[index] {
			continue
		}
		// Keep exactly READER_KEEP_FRAMES idle frames: trim on the first frame
		// past the window.
		if pool.frame - pool.frames[index] > READER_KEEP_FRAMES {
			trim.slots[trim.count] = index
			trim.count += 1
			pool.keys[index] = -1
			pool.count -= 1
		}
	}
	for index in 0 ..< READER_POOL_MAX {
		pool.busy[index] = false
	}
	return
}

// reader_pool_clear is the terminal reset after every handle is closed; it
// zeroes the counters as well as the slots.
reader_pool_clear :: proc(pool: ^Reader_Pool) {
	pool^ = {}
	for index in 0 ..< READER_POOL_MAX {
		pool.keys[index] = -1
	}
}
