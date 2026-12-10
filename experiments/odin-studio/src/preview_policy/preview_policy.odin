package preview_policy

import "core:math"

SUITE_PATH :: "src/preview_policy"

PREVIEW_WIDTH :: 1280
PREVIEW_MAX_HEIGHT :: 720
PROXY_MAX_WIDTH :: 2560
PROXY_MAX_HEIGHT :: 1440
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

// A zoom samples a viewport of the frame and scales it back up. Quantizing the
// magnification to half steps keeps a zoom spring from reopening the decoder
// every frame while the decode still covers the visible crop.
zoom_width :: proc(width, src_w: int, viewport: f64) -> int {
	if width <= 0 || viewport <= 0 || viewport >= 1 {
		return width
	}
	magnification := math.ceil(1 / viewport * 2) / 2
	wanted := int(f64(width) * magnification + 0.5)
	if src_w > 0 {
		wanted = min(wanted, src_w)
	}
	return max(wanted &~ 1, 2)
}

zoom_ceiling_width :: proc(width, src_w: int, max_amount: f64, quality: Quality = .Full) -> int {
	if width <= 0 || max_amount <= 1 || math.is_nan(max_amount) || math.is_inf(max_amount) {
		return width
	}
	wanted := int(f64(width) * max_amount + 0.5)
	if src_w > 0 {
		cap := max(int(f64(src_w) * quality_scale(quality)), 2)
		wanted = min(wanted, cap)
	}
	return max(wanted &~ 1, 2)
}

// A resize reopens the reader only after a fraction (1/divisor) of the width
// changes, so a window drag cannot reopen every layer on every frame.
width_step :: proc(current, wanted: int, divisor := 4) -> bool {
	if current <= 0 || wanted <= 0 {
		return current != wanted
	}
	diff := current > wanted ? current - wanted : wanted - current
	return diff * max(divisor, 1) >= max(current, wanted)
}

// Aspect-fits a source into a box and snaps the destination to whole pixels:
// a fractional offset samples between texels and softens the frame even at 1:1.
contain_rect :: proc(x, y, w, h: f32, src_w, src_h: int) -> (dx, dy, dw, dh: f32) {
	if w <= 0 || h <= 0 || src_w <= 0 || src_h <= 0 {
		return
	}
	aspect := f32(src_w) / f32(src_h)
	dw = w
	dh = w / aspect
	if dh > h {
		dh = h
		dw = h * aspect
	}
	dw = f32(max(int(dw + 0.5), 1))
	dh = f32(max(int(dh + 0.5), 1))
	dx = f32(int(x + (w - dw) * 0.5 + 0.5))
	dy = f32(int(y + (h - dh) * 0.5 + 0.5))
	return
}

preview_target_size :: proc(box_w, box_h, src_w, src_h: int) -> (w, h: int) {
	if src_w <= 0 || src_h <= 0 {
		return max(box_w, 0), max(box_h, 0)
	}
	if box_w <= 0 || box_h <= 0 {
		return src_w, src_h
	}
	_, _, dw, dh := contain_rect(0, 0, f32(box_w), f32(box_h), src_w, src_h)
	return max(int(dw), 1), max(int(dh), 1)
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

proxy_width :: proc(src_w, src_h: int, max_zoom: f64) -> int {
	base := width_for(src_w, src_h, 0)
	wanted := zoom_ceiling_width(base, src_w, max_zoom, .Full)
	return width_for_height(src_w, src_h, min(wanted, PROXY_MAX_WIDTH), PROXY_MAX_HEIGHT)
}

proxy_height :: proc(src_w, src_h, proxy_w: int) -> int {
	if src_w <= 0 || src_h <= 0 || proxy_w <= 0 {
		return 2
	}
	height := max(src_h * proxy_w / src_w, 2)
	return height &~ 1
}

scrub_width :: proc(src_w, src_h, cap, box_w, box_h: int, viewport: f64 = 1) -> int {
	width := width_for(src_w, src_h, cap)
	if box_w > 0 && box_h > 0 && src_w > 0 && src_h > 0 {
		contained := min(box_w, box_h * src_w / src_h)
		width = clamp(contained, SCRUB_MIN_WIDTH, width)
	}
	width = max(width &~ 1, 2)
	if viewport > 0 && viewport < 1 {
		width = zoom_width(width, src_w, viewport)
	}
	return width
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

Scrub_Direction :: enum u8 {
	None,
	Forward,
	Backward,
}

scrub_direction :: proc(previous, next: f64) -> Scrub_Direction {
	if next > previous {
		return .Forward
	}
	if next < previous {
		return .Backward
	}
	return .None
}
