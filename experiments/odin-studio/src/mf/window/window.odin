package window

// Pure bookkeeping for the backward-scrub retention window. The store is
// parametric over its payload so the owner (package mf) keeps one entry per slot
// instead of a hand-maintained parallel array. Evicted payloads are handed back
// through the on_evict callback so the owner recycles or releases them exactly
// once.
//
// Slots stay ordered by timestamp. A backward drag decodes older frames and
// inserts them at the front, so the same store accumulates across seeks instead
// of restarting at every miss. The caps are runtime values from the owner.

SUITE_PATH :: "src/mf/window"

// About a second of 60 fps scrub at the default preview size, and enough for a
// whole drag at 720p. Both caps are enforced; the smaller one binds.
DEFAULT_FRAMES :: 256
DEFAULT_BYTES :: 256 << 20

// A seek that moves forward past the newest retained frame by more than this
// many frames abandons the window. A seek inside or behind it keeps it so a
// backward drag accumulates.
SEEK_KEEP_FRAMES :: 2

TICKS_PER_SECOND :: i64(10_000_000)

Limits :: struct {
	frames: int,
	bytes:  int,
}

valid_limits :: proc(limits: Limits) -> Limits {
	return {max(limits.frames, 1), max(limits.bytes, 1)}
}

Slot :: struct {
	ts:    i64,
	dur:   i64,
	bytes: int,
}

Store :: struct($T: typeid) {
	slots:  [dynamic]Slot,
	values: [dynamic]T,
	bytes:  int,
}

count :: proc(s: ^Store($T)) -> int {
	return len(s.slots)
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

// Whether one more slot fits both the frame and byte bounds.
fits :: proc(count, bytes, add_bytes, max_frames, max_bytes: int) -> bool {
	if add_bytes <= 0 || add_bytes > max_bytes {
		return false
	}
	return count + 1 <= max_frames && bytes + add_bytes <= max_bytes
}

// Whether the retained span survives a seek to target. An empty store has
// nothing to keep. A seek just outside the span keeps it (a backward drag must
// accumulate and a short forward step still overlaps); a jump farther than the
// tolerance on either side drops it, because the span can no longer describe
// the decoder and would only burn the cap.
keep_on_seek :: proc(oldest, newest: i64, count, tolerance: int, frame, target: i64) -> bool {
	if count <= 0 {
		return false
	}
	slack := i64(max(tolerance, 0)) * max(frame, 1)
	return target >= oldest - slack && target <= newest + slack
}

// Greatest slot timestamp at or before target, over ascending slots. A slot
// whose recorded duration ends before target leaves a gap: the index is
// returned so the caller can report where the window stops, but found is false.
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
	index = lo - 1
	if slots[index].dur > 0 && target >= slots[index].ts + slots[index].dur {
		return index, false
	}
	return index, true
}

// Whether a timestamp is already retained. A backward refill re-decodes from a
// keyframe and overlaps the existing span, so duplicates are expected.
has :: proc(slots: []Slot, ts: i64) -> bool {
	lo, hi := 0, len(slots)
	for lo < hi {
		mid := (lo + hi) / 2
		if slots[mid].ts < ts {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return lo < len(slots) && slots[lo].ts == ts
}

// Receives a payload by pointer, plus the caller's userdata. The value is only
// valid for the duration of the callback.
Payload :: proc(value: rawptr, userdata: rawptr)

Push_Outcome :: enum u8 {
	Stored,
	// The timestamp is already retained; value was not stored.
	Duplicate,
	// The payload does not fit; value was not stored and any evicted payloads
	// were already handed to the callback.
	Rejected,
}

// The end to evict from: the one farther from the request, so a backward fill
// (prepending) drops the newest frames instead of the ones it just decoded.
evict_index :: proc(slots: []Slot, ts: i64) -> int {
	if len(slots) < 2 {
		return 0
	}
	if ts - slots[0].ts < slots[len(slots) - 1].ts - ts {
		return len(slots) - 1
	}
	return 0
}

// Inserts a payload in timestamp order, evicting until both caps fit. A
// duplicate timestamp is not inserted. Eviction is distance-to-request: frames
// on the far side of the new one go first, so a backward drag keeps its recent
// span instead of churning. Every evicted payload is passed to `on_evict` (when
// non-nil) exactly once.
push :: proc(
	s: ^Store($T),
	ts, dur: i64,
	bytes: int,
	value: T,
	limits: Limits,
	on_evict: Payload = nil,
	userdata: rawptr = nil,
) -> Push_Outcome {
	caps := valid_limits(limits)
	// An impossible payload is rejected before any eviction, so it can never
	// wipe the store on its way to failing.
	if bytes <= 0 || bytes > caps.bytes {
		return .Rejected
	}
	if has(s.slots[:], ts) {
		return .Duplicate
	}
	for len(s.slots) > 0 && !fits(len(s.slots), s.bytes, bytes, caps.frames, caps.bytes) {
		index := evict_index(s.slots[:], ts)
		if on_evict != nil {
			on_evict(&s.values[index], userdata)
		}
		s.bytes -= s.slots[index].bytes
		ordered_remove(&s.slots, index)
		ordered_remove(&s.values, index)
	}
	if !fits(len(s.slots), s.bytes, bytes, caps.frames, caps.bytes) {
		return .Rejected
	}
	index := 0
	for index < len(s.slots) && s.slots[index].ts < ts {
		index += 1
	}
	inject_at(&s.slots, index, Slot{ts = ts, dur = dur, bytes = bytes})
	inject_at(&s.values, index, value)
	s.bytes += bytes
	return .Stored
}

// Resets the bookkeeping but keeps the allocated capacity for the next drag.
// The owner releases the live payloads first.
reset :: proc(s: ^Store($T)) {
	clear(&s.slots)
	clear(&s.values)
	s.bytes = 0
}

// Frees the backing arrays. The owner releases the live payloads first.
destroy :: proc(s: ^Store($T)) {
	delete(s.slots)
	delete(s.values)
	s.bytes = 0
}

// A bounded reuse cache for payloads evicted from a Store. Each slot remembers
// the size class (`key`) and byte cost it was offered with, so a payload is
// only reused for a matching frame and the byte total is capped as well as the
// frame count. Payloads that do not fit are released through the callback.
Ring_Slot :: struct($T: typeid) {
	key:   i64,
	bytes: int,
	value: T,
}

Ring :: struct($T: typeid) {
	slots:  [dynamic]Ring_Slot(T),
	bytes:  int,
	limits: Limits,
}

ring_configure :: proc(r: ^Ring($T), limits: Limits) {
	r.limits = valid_limits(limits)
}

ring_count :: proc(r: ^Ring($T)) -> int {
	return len(r.slots)
}

ring_bytes :: proc(r: ^Ring($T)) -> int {
	return r.bytes
}

// Takes a reusable payload of the given size class, if one is held.
ring_take :: proc(r: ^Ring($T), key: i64) -> (value: T, ok: bool) {
	for slot, index in r.slots {
		if slot.key != key {
			continue
		}
		r.bytes -= slot.bytes
		value = slot.value
		ordered_remove(&r.slots, index)
		return value, true
	}
	return {}, false
}

// Offers an evicted payload. It is kept when the ring has room, otherwise it is
// released exactly once through `on_release`.
ring_give :: proc(
	r: ^Ring($T),
	key: i64,
	bytes: int,
	value: T,
	on_release: Payload = nil,
	userdata: rawptr = nil,
) {
	caps := valid_limits(r.limits)
	if !fits(len(r.slots), r.bytes, bytes, caps.frames, caps.bytes) {
		if on_release != nil {
			released := value
			on_release(&released, userdata)
		}
		return
	}
	append(&r.slots, Ring_Slot(T){key = key, bytes = bytes, value = value})
	r.bytes += bytes
}

ring_clear :: proc(r: ^Ring($T), on_release: Payload = nil, userdata: rawptr = nil) {
	if on_release != nil {
		for &slot in r.slots {
			on_release(&slot.value, userdata)
		}
	}
	clear(&r.slots)
	r.bytes = 0
}

ring_destroy :: proc(r: ^Ring($T), on_release: Payload = nil, userdata: rawptr = nil) {
	ring_clear(r, on_release, userdata)
	delete(r.slots)
}
