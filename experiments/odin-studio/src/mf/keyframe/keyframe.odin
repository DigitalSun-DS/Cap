package keyframe

import "../window"

// Sync-sample bookkeeping for one source. A reader records every clean point it
// decodes and consults the table before paying a seek: a forward target inside a
// known GOP can decode forward, and a retained span survives a seek when the
// target's GOP keyframe is still inside it.
//
// Stamps are unique and ascending. The table is bounded; when it is full the
// entry farthest from the newly recorded timestamp is evicted, so a drag keeps
// the keyframes around its request instead of churning them.

SUITE_PATH :: "src/mf/keyframe"

DEFAULT_CAPACITY :: 4096

Index :: struct {
	stamps:   [dynamic]i64,
	capacity: int,
}

// Configures the bound and starts from an empty table.
configure :: proc(ix: ^Index, capacity: int) {
	clear(&ix.stamps)
	ix.capacity = max(capacity, 1)
}

count :: proc(ix: ^Index) -> int {
	return len(ix.stamps)
}

contains :: proc(ix: ^Index, ts: i64) -> bool {
	index := lower_bound(ix.stamps[:], ts)
	return index < len(ix.stamps) && ix.stamps[index] == ts
}

// Returns whether ts was newly recorded. A duplicate is a no-op, checked before
// eviction so a repeated stamp never pushes out a neighbour. An out-of-order
// timestamp is inserted in sorted position.
record :: proc(ix: ^Index, ts: i64) -> bool {
	capacity := max(ix.capacity, 1)
	index := lower_bound(ix.stamps[:], ts)
	if index < len(ix.stamps) && ix.stamps[index] == ts {
		return false
	}
	if len(ix.stamps) >= capacity {
		evict := farthest_index(ix.stamps[:], ts)
		ordered_remove(&ix.stamps, evict)
		if evict < index {
			index -= 1
		}
	}
	inject_at(&ix.stamps, index, ts)
	return true
}

destroy :: proc(ix: ^Index) {
	delete(ix.stamps)
	ix.stamps = nil
	ix.capacity = 0
}

// Greatest recorded stamp at or before ts.
keyframe_at_or_before :: proc(ix: ^Index, ts: i64) -> (stamp: i64, found: bool) {
	index := upper_bound(ix.stamps[:], ts)
	if index == 0 {
		return 0, false
	}
	return ix.stamps[index - 1], true
}

// The GOP around ts: its keyframe start and, when the next keyframe has been
// recorded, the exclusive end.
Span :: struct {
	start:     i64,
	end:       i64,
	has_start: bool,
	has_end:   bool,
}

gop_span :: proc(ix: ^Index, ts: i64) -> Span {
	index := upper_bound(ix.stamps[:], ts)
	if index == 0 {
		return {}
	}
	span := Span {
		start     = ix.stamps[index - 1],
		has_start = true,
	}
	if index < len(ix.stamps) {
		span.end = ix.stamps[index]
		span.has_end = true
	}
	return span
}

// Whether a forward read that started at `from` has reached the end of its GOP,
// now that ts has been recorded. The span is read again after the record, so a
// read that discovers the next keyframe completes the span and reports that
// boundary sample. A trailing span has no end to cross.
crossed_end :: proc(ix: ^Index, from, ts: i64) -> bool {
	span := gop_span(ix, from)
	if !span.has_end {
		return false
	}
	return ts >= span.end
}

// Whether a and b are known to lie in one GOP. The trailing GOP has no known
// end, so it is never claimed: an unrecorded keyframe could sit between them,
// and reading forward across it is exactly the wasted decode a seek avoids.
same_gop :: proc(ix: ^Index, a, b: i64) -> bool {
	span := gop_span(ix, min(a, b))
	if !span.has_start || !span.has_end {
		return false
	}
	return max(a, b) < span.end
}

// Whether a forward read from `from` reaches `target` inside one known GOP.
forward_same_gop :: proc(ix: ^Index, from, target: i64) -> bool {
	return target > from && same_gop(ix, from, target)
}

// Whether ts's GOP keyframe is inside [lo, hi], the retained span.
gop_keyframe_in :: proc(ix: ^Index, ts, lo, hi: i64) -> bool {
	stamp, found := keyframe_at_or_before(ix, ts)
	return found && stamp >= lo && stamp <= hi
}

// Whether a retained span survives a seek to target. The index only widens the
// old tolerance rule: the span is kept when it contains the target, holds the
// target's GOP keyframe, or the fixed frame tolerance still reaches it.
keep_on_seek :: proc(
	ix: ^Index,
	target, oldest, newest: i64,
	tolerance: int,
	frame: i64,
) -> bool {
	if oldest > newest {
		return false
	}
	if target >= oldest && target <= newest {
		return true
	}
	if gop_keyframe_in(ix, target, oldest, newest) {
		return true
	}
	return window.keep_on_seek(oldest, newest, 1, tolerance, frame, target)
}

lower_bound :: proc(stamps: []i64, ts: i64) -> int {
	lo, hi := 0, len(stamps)
	for lo < hi {
		mid := (lo + hi) / 2
		if stamps[mid] < ts {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return lo
}

upper_bound :: proc(stamps: []i64, ts: i64) -> int {
	lo, hi := 0, len(stamps)
	for lo < hi {
		mid := (lo + hi) / 2
		if stamps[mid] <= ts {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return lo
}

farthest_index :: proc(stamps: []i64, ts: i64) -> int {
	if len(stamps) < 2 {
		return 0
	}
	if distance(ts, stamps[0]) >= distance(ts, stamps[len(stamps) - 1]) {
		return 0
	}
	return len(stamps) - 1
}

distance :: proc(a, b: i64) -> u64 {
	if a >= b {
		return u64(a) - u64(b)
	}
	return u64(b) - u64(a)
}
