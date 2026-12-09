package scrub

Session_State :: struct {
	active:         bool,
	killed:         bool,
	hardware:       bool,
	path:           string,
	source:         int,
	rate:           f64,
	out_w:          int,
	frame:          int,
	next_frame:     int,
	catchup_frames: int,
}

closer_frame :: proc(candidate, best, target: int) -> bool {
	if best < 0 {
		return true
	}
	candidate_distance := abs(candidate - target)
	best_distance := abs(best - target)
	return candidate_distance < best_distance ||
		(candidate_distance == best_distance && candidate < best)
}

session_serves :: proc(
	s: Session_State,
	path: string,
	source: int,
	rate: f64,
	out_w: int,
	frame: int,
) -> bool {
	if !s.active || s.killed {
		return false
	}
	if s.path != path || s.source != source || s.rate != rate || s.out_w != out_w {
		return false
	}
	if s.hardware {
		return true
	}
	return frame >= s.next_frame && frame <= s.next_frame + s.catchup_frames
}

// How many frames a forward continuation may read while the worker is idle. A
// backward drag or a pending newer request allows none. With a known GOP end it
// stays inside the span, so continuing needs no seek. An unknown end reads a
// bounded run instead: the read seeds the next keyframe into the index and stops
// at it, so the following prefetch has the span end. The caller's prefetch limit
// and the remaining budget both cap every path.
idle_forward_frames :: proc(
	from: int,
	gop_end: int,
	has_gop_end: bool,
	backward: bool,
	superseded: bool,
	prefetch_limit, budget_frames: int,
) -> int {
	if backward || superseded || prefetch_limit <= 0 || budget_frames <= 0 {
		return 0
	}
	if !has_gop_end {
		return min(prefetch_limit, budget_frames)
	}
	if from >= gop_end {
		return 0
	}
	return min(min(gop_end - from, prefetch_limit), budget_frames)
}
