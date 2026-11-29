package preview_policy

import "core:math"

SUITE_PATH :: "src/preview_policy"

PREVIEW_WIDTH :: 1280
PREVIEW_MAX_HEIGHT :: 720

width_for :: proc(src_w, src_h, cap: int) -> int {
	width := PREVIEW_WIDTH
	if cap > 0 {
		width = cap
	}
	if src_w > 0 && src_h > 0 {
		height := width * src_h / src_w
		if height > PREVIEW_MAX_HEIGHT {
			width = src_w * PREVIEW_MAX_HEIGHT / src_h
		}
	}
	return max(width &~ 1, 2)
}

rate :: proc(fps: f64) -> f64 {
	if math.is_nan(fps) || math.is_inf(fps) || fps < 1 || fps > 240 {
		return 30
	}
	return fps
}

frame_index :: proc(at: f64, fps: f64) -> int {
	if math.is_nan(at) || math.is_inf(at) || at <= 0 {
		return 0
	}
	return int(at * rate(fps))
}

Key :: struct {
	source: int,
	frame:  int,
}

path_hash :: proc(path: string) -> u64 {
	hash := u64(0xcbf29ce484222325)
	for byte in path {
		hash = (hash ~ u64(byte)) * 0x100000001b3
	}
	return hash
}

is_disabled :: proc(unavailable: bool, disabled_hash: u64, path: string) -> bool {
	return unavailable || disabled_hash == path_hash(path)
}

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

cache_victim :: proc(used: []u64, pinned: []bool) -> int {
	count := min(len(used), len(pinned))
	victim := -1
	for index in 0 ..< count {
		if pinned[index] {
			continue
		}
		if victim < 0 || used[index] < used[victim] {
			victim = index
		}
	}
	return victim
}

Audio_Start :: struct {
	pts_tolerance: f64,
	min_elapsed:   f64,
	max_wait:      f64,
	prebuffer:     f64,
}

AUDIO_START :: Audio_Start{0.15, 0.05, 0.5, 0.25}

audio_start_due :: proc(
	presented_valid: bool,
	presented_pts, target, buffered, elapsed: f64,
	eof: bool,
	config: Audio_Start,
) -> bool {
	ready := presented_valid &&
		abs(presented_pts - target) < config.pts_tolerance &&
		(buffered >= config.prebuffer || eof)
	return (ready && elapsed > config.min_elapsed) || elapsed > config.max_wait
}
