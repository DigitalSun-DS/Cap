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
