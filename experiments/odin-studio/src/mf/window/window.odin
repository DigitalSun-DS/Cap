package window

// Pure bookkeeping for the backward-scrub retention window. The store is
// parametric over its payload so the owner (package mf) keeps one entry per slot
// instead of a hand-maintained parallel array. Evicted payloads are handed back
// through the on_evict callback so the owner releases them exactly once.

SUITE_PATH :: "src/mf/window"

// Retained frames are reader-owned textures, not decoder surfaces, so the frame
// bound is a memory budget rather than the DXVA sample pool. About one second
// of 60 fps scrub at the default preview size.
MAX_FRAMES :: 24
// An upper bound on retained texture memory. The owner records each texture's
// byte size and the store evicts until both caps fit.
MAX_BYTES :: 96 << 20
// How far behind a miss the reader rewinds before refilling. The window can
// hold MAX_FRAMES; a monotonic drag refills it in one seek so misses are as
// rare as the capacity allows.
REWIND_FRAMES :: MAX_FRAMES + 1

TICKS_PER_SECOND :: i64(10_000_000)

Slot :: struct {
	ts:    i64,
	bytes: int,
}

Store :: struct($T: typeid) {
	slots:  [MAX_FRAMES]Slot,
	values: [MAX_FRAMES]T,
	count:  int,
	bytes:  int,
}

frame_100ns :: proc(fps_n, fps_d: u32) -> i64 {
	if fps_n == 0 {
		return 0
	}
	return TICKS_PER_SECOND * i64(fps_d) / i64(fps_n)
}

// Bytes of a decoded BGRA surface at the drawn size. The real allocation is
// pitch-rounded, so this is the documented lower-bound estimate used for caps.
bgra_bytes :: proc(width, height: int) -> int {
	if width <= 0 || height <= 0 {
		return 0
	}
	return width * height * 4
}

// The seek target when a backward request cannot be served from the window:
// land `frames` behind the target (never below zero) so the decoded samples
// between the rewind point and the target refill the window.
rewind_target :: proc(target, frame: i64, frames: int) -> i64 {
	if frame <= 0 || frames <= 0 {
		return max(target, 0)
	}
	return max(target - frame * i64(frames), 0)
}

// Whether one more slot fits both the frame and byte bounds.
fits :: proc(count, bytes, add_bytes, max_frames, max_bytes: int) -> bool {
	if add_bytes > max_bytes {
		return false
	}
	return count + 1 <= max_frames && bytes + add_bytes <= max_bytes
}

// Greatest slot timestamp at or before target, over ascending slots.
find :: proc(slots: []Slot, target: i64) -> (index: int, found: bool) {
	lo, hi := 0, len(slots)
	for lo < hi {
		mid := (lo + hi) / 2
		if slots[mid].ts <= target {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	if lo == 0 {
		return 0, false
	}
	return lo - 1, true
}

// Adds a payload, evicting the oldest until it fits. Every evicted payload is
// passed to `on_evict` (when non-nil) exactly once. Returns false when even an
// empty store cannot hold the payload; the caller still owns `value` then.
push :: proc(s: ^Store($T), ts: i64, bytes: int, value: T, on_evict: proc(value: T)) -> bool {
	for s.count > 0 && !fits(s.count, s.bytes, bytes, MAX_FRAMES, MAX_BYTES) {
		if on_evict != nil {
			on_evict(s.values[0])
		}
		s.bytes -= s.slots[0].bytes
		for i in 1 ..< s.count {
			s.slots[i - 1] = s.slots[i]
			s.values[i - 1] = s.values[i]
		}
		s.count -= 1
	}
	if !fits(s.count, s.bytes, bytes, MAX_FRAMES, MAX_BYTES) {
		return false
	}
	s.slots[s.count] = Slot {
		ts    = ts,
		bytes = bytes,
	}
	s.values[s.count] = value
	s.count += 1
	s.bytes += bytes
	return true
}

// Resets the bookkeeping. The owner releases the live payloads first.
clear :: proc(s: ^Store($T)) {
	s.count = 0
	s.bytes = 0
}
