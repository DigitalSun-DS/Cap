package editor_core

import "../model"

ZOOM_SPAN_SECONDS :: 2.0
ZOOM_LEAD_SECONDS :: 0.5

ZOOM_AMOUNTS := [5]f64{1.5, 2, 3, 4, 5}

zoom_add_span :: proc(playhead, duration: f64) -> (start, end: f64, ok: bool) {
	if duration < model.MIN_ZOOM_SECONDS {
		return 0, 0, false
	}
	length := min(ZOOM_SPAN_SECONDS, duration)
	start = clamp(playhead - ZOOM_LEAD_SECONDS, 0, duration - length)
	end = start + length
	return start, end, true
}

zoom_amount_next :: proc(amount: f64) -> f64 {
	normalized := model.zoom_amount(amount)
	for candidate in ZOOM_AMOUNTS {
		if candidate > normalized + 1e-6 {
			return candidate
		}
	}
	return ZOOM_AMOUNTS[0]
}
