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

// Fallback frame cap when the byte cap cannot size the window (no frame size
// yet). With a real frame the window is byte-bound and this is only an override.
DEFAULT_FRAMES :: 256
DEFAULT_BYTES :: 256 << 20

// A tiny synthetic frame would otherwise let the byte cap alone size the window
// into thousands of slots, and each push scans them all for an eviction
// candidate. The retained span only needs a few GOPs, so auto sizing stops here.
AUTO_FRAMES_MAX :: 4096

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

Format :: enum u8 {
	BGRA,
	NV12,
}

// Bytes of a decoded surface at `width`×`height`. The real allocation is
// pitch-rounded, so this is the documented lower-bound estimate used for
// caps. Callers pass the actual surface size (e.g. a 1088-aligned 1080p
// decoder surface), so the estimate never shrinks below the retained
// allocation it accounts for. NV12 output height is even (`format.output_size`
// clears the low bit) and the caller evens the width for the NV12 subtype.
frame_bytes :: proc(format: Format, width, height: int) -> int {
	if width <= 0 || height <= 0 {
		return 0
	}
	switch format {
	case .BGRA:
		return width * height * 4
	case .NV12:
		return width * height * 3 / 2
	}
	return 0
}

// A retained frame's role in the window partition. The active GOP around the
// request is pinned, the reversal reserve keeps the frames just past it so a
// direction change can serve from the window, and prefetch is everything else,
// best effort.
Kind :: enum u8 {
	Active,
	Prefetch,
	Reserve,
}

// Frames kept on the far side of the active GOP for a reversal. Small: a full
// reversal re-seeks anyway, this only covers the few frames a wobble needs.
REVERSAL_RESERVE_FRAMES :: 8

// An inclusive timestamp range; off means empty.
Range :: struct {
	lo, hi: i64,
	on:     bool,
}

in_range :: proc(r: Range, ts: i64) -> bool {
	return r.on && ts >= r.lo && ts <= r.hi
}

Partition :: struct {
	active:  Range,
	reserve: Range,
}

// The window sized for a real decoded frame and the active GOP length. The
// caller's caps stay upper bounds: the frame cap is narrowed by the byte cap at
// this frame size, the active GOP is pinned first, the reserve takes the next
// slice and prefetch only what is left. It never raises a cap, so a large GOP at
// a large frame size leaves no prefetch room instead of growing memory.
Capacity :: struct {
	limits:   Limits,
	pinned:   int,
	reserve:  int,
	prefetch: int,
}

capacity :: proc(
	frame_bytes, gop_frames: int,
	caps: Limits,
	reserve_frames := REVERSAL_RESERVE_FRAMES,
) -> Capacity {
	byte_cap := max(caps.bytes, 1)
	frames := caps.frames
	by_bytes := DEFAULT_FRAMES
	if frame_bytes > 0 {
		by_bytes = max(byte_cap / frame_bytes, 1)
	}
	// A zero frame cap means auto: the real frame size and byte cap decide, up
	// to the slot-scan bound.
	if frames > 0 {
		frames = min(frames, by_bytes)
	} else {
		frames = min(by_bytes, AUTO_FRAMES_MAX)
	}
	frames = max(frames, 1)
	pinned := clamp(gop_frames, 0, frames)
	free := frames - pinned
	reserve := clamp(reserve_frames, 0, free)
	return {
		limits = {frames = frames, bytes = byte_cap},
		pinned = pinned,
		reserve = reserve,
		prefetch = free - reserve,
	}
}

// Free prefetch frames right now: the prefetch room the capacity left minus the
// frames already held as prefetch, never negative. Zero means speculative
// lookback must not run, because it could only displace the pinned active GOP or
// the reversal reserve.
prefetch_free :: proc(room: Capacity, held_prefetch: int) -> int {
	return max(room.prefetch - max(held_prefetch, 0), 0)
}

timestamp_distance :: proc(a, b: i64) -> u64 {
	if a >= b {
		return u64(a) - u64(b)
	}
	return u64(b) - u64(a)
}

evict_rank :: proc(ts: i64, partition: Partition) -> int {
	if in_range(partition.active, ts) {
		return 2
	}
	if in_range(partition.reserve, ts) {
		return 1
	}
	return 0
}

// Chooses the slot to evict for an incoming frame. A prefetch push may only
// evict best-effort frames, so it can never displace the active GOP or the
// reserve. An active push drops prefetch first, then the reserve, and only then
// the farthest active frame. Within a rank the slot farthest from the request
// goes first.
evict_for :: proc(
	slots: []Slot,
	request: i64,
	partition: Partition,
	incoming: Kind,
) -> (
	index: int,
	ok: bool,
) {
	if len(slots) == 0 {
		return 0, false
	}
	max_rank := incoming == .Prefetch ? 0 : 2
	best_rank := max_rank + 1
	best_distance: u64
	for slot, i in slots {
		rank := evict_rank(slot.ts, partition)
		if rank > max_rank {
			continue
		}
		distance := timestamp_distance(request, slot.ts)
		if rank < best_rank || (rank == best_rank && distance > best_distance) {
			best_rank = rank
			best_distance = distance
			index = i
			ok = true
		}
	}
	return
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
	return push_with(s, ts, dur, bytes, value, limits, {}, on_evict, userdata)
}

// The role of an incoming frame and the ranges it must not displace.
Push_Policy :: struct {
	partition: Partition,
	kind:      Kind,
}

// Push with a window partition. A prefetch frame is rejected rather than evict
// a pinned active-GOP or reserve frame; an active frame evicts the best-effort
// frames first.
push_with :: proc(
	s: ^Store($T),
	ts, dur: i64,
	bytes: int,
	value: T,
	limits: Limits,
	policy: Push_Policy,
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
		index, ok := evict_for(s.slots[:], ts, policy.partition, policy.kind)
		if !ok {
			break
		}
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
