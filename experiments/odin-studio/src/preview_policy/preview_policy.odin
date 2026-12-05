package preview_policy

import "core:math"

SUITE_PATH :: "src/preview_policy"

PREVIEW_WIDTH :: 1280
PREVIEW_MAX_HEIGHT :: 720
SCRUB_MIN_WIDTH :: 320

Quality :: enum u8 {
	Quarter,
	Half,
	Full,
}

QUALITY_NAMES := [3]string{"quarter", "half", "full"}
QUALITY_SCALES := [3]f64{0.25, 0.5, 1.0}

quality_index :: proc(quality: Quality) -> int {
	return clamp(int(quality), 0, len(QUALITY_NAMES) - 1)
}

quality_from_index :: proc(index: int) -> Quality {
	return Quality(clamp(index, 0, len(QUALITY_NAMES) - 1))
}

quality_name :: proc(quality: Quality) -> string {
	return QUALITY_NAMES[quality_index(quality)]
}

quality_from_name :: proc(name: string) -> Quality {
	for value, index in QUALITY_NAMES {
		if value == name {
			return Quality(index)
		}
	}
	return .Full
}

quality_scale :: proc(quality: Quality) -> f64 {
	return QUALITY_SCALES[quality_index(quality)]
}

// Source-relative quality, then the drawn pane: decoding more pixels than the
// preview can show only costs memory and a second resample.
preview_width :: proc(src_w, src_h, cap, box_w, box_h: int, quality: Quality) -> int {
	scale := quality_scale(quality)
	width := max(int(f64(PREVIEW_WIDTH) * scale), 2)
	if src_w > 0 {
		width = max(int(f64(src_w) * scale), 2)
	}
	if cap > 0 {
		width = min(width, cap)
	}
	if src_w > 0 && src_h > 0 {
		if box_w > 0 && box_h > 0 {
			contained := min(box_w, box_h * src_w / src_h)
			width = min(width, contained)
		} else {
			width = width_for_height(src_w, src_h, width, PREVIEW_MAX_HEIGHT)
		}
	}
	return max(width &~ 1, 2)
}

width_for :: proc(src_w, src_h, cap: int) -> int {
	return width_for_height(src_w, src_h, cap, PREVIEW_MAX_HEIGHT)
}

width_for_height :: proc(src_w, src_h, cap, max_height: int) -> int {
	width := PREVIEW_WIDTH
	if cap > 0 {
		width = cap
	}
	if src_w > 0 {
		width = min(width, src_w)
	}
	if src_w > 0 && src_h > 0 {
		height := width * src_h / src_w
		if height > max_height {
			width = src_w * max_height / src_h
		}
	}
	return max(width &~ 1, 2)
}

scrub_width :: proc(src_w, src_h, cap, box_w, box_h: int) -> int {
	width := width_for(src_w, src_h, cap)
	if box_w > 0 && box_h > 0 && src_w > 0 && src_h > 0 {
		contained := min(box_w, box_h * src_w / src_h)
		width = clamp(contained, SCRUB_MIN_WIDTH, width)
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
