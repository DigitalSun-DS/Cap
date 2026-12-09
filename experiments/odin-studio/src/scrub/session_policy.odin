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

// How many frames a forward continuation may read while the worker is idle.
// Only inside the GOP the request already sits in: the keyframe index supplies
// the span end, so continuing needs no seek. A backward drag, a pending newer
// request or an unknown GOP end allows none. The caller's prefetch limit and the
// remaining budget both cap it.
idle_forward_frames :: proc(
	from: int,
	gop_end: int,
	has_gop_end: bool,
	backward: bool,
	superseded: bool,
	prefetch_limit, budget_frames: int,
) -> int {
	if backward || superseded || !has_gop_end || prefetch_limit <= 0 || budget_frames <= 0 {
		return 0
	}
	if from >= gop_end {
		return 0
	}
	return min(min(gop_end - from, prefetch_limit), budget_frames)
}
