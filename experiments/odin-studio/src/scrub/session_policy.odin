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
