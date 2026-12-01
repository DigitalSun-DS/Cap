package editor_state

import "core:math"

import "../model"

ZOOM_HANDLE_PIXELS :: f32(8)
ZOOM_DELTA_EPSILON :: 1e-6

zoom_hit :: proc(timeline: ^model.Timeline, view: View, x, width: f32) -> Hit {
	track_w := width - TIMELINE_INSET * 2
	if track_w <= 0 || timeline == nil {
		return {-1, 0}
	}
	// Later-started regions draw on top, so they take the hit first.
	for index := len(timeline.zoom_regions) - 1; index >= 0; index -= 1 {
		region := timeline.zoom_regions[index]
		x0 := x_at(view, region.start, track_w) + TIMELINE_INSET
		x1 := x_at(view, region.end, track_w) + TIMELINE_INSET
		if x < x0 - ZOOM_HANDLE_PIXELS || x > x1 + ZOOM_HANDLE_PIXELS {
			continue
		}
		if abs(x - x0) <= ZOOM_HANDLE_PIXELS {
			return {index, -1}
		}
		if abs(x1 - x) <= ZOOM_HANDLE_PIXELS {
			return {index, 1}
		}
		if x >= x0 && x <= x1 {
			return {index, 0}
		}
	}
	return {-1, 0}
}

Zoom_Session :: struct {
	active:       bool,
	index:        int,
	edge:         int,
	press_time:   f64,
	origin_start: f64,
	origin_end:   f64,
	start:        f64,
	end:          f64,
	moved:        bool,
}

zoom_begin :: proc(index, edge: int, time: f64, region: model.Zoom_Region) -> Zoom_Session {
	return {
		active = true,
		index = index,
		edge = edge,
		press_time = time,
		origin_start = region.start,
		origin_end = region.end,
		start = region.start,
		end = region.end,
	}
}

zoom_update :: proc(
	session: ^Zoom_Session,
	view: View,
	layout: Layout,
	x, width: f32,
	duration: f64,
) -> bool {
	if session == nil || !session.active || width <= 0 {
		return false
	}
	time := time_at(view, x - layout.header_width, width - layout.header_width)
	delta := time - session.press_time
	if math.abs(delta) < ZOOM_DELTA_EPSILON {
		delta = 0
	}
	start := session.origin_start
	end := session.origin_end
	switch session.edge {
	case -1:
		start = clamp(session.origin_start + delta, 0, session.origin_end - model.MIN_ZOOM_SECONDS)
	case 1:
		limit := max(duration, session.origin_start + model.MIN_ZOOM_SECONDS)
		end = clamp(session.origin_end + delta, session.origin_start + model.MIN_ZOOM_SECONDS, limit)
	case:
		span := session.origin_end - session.origin_start
		start = clamp(session.origin_start + delta, 0, max(duration - span, 0))
		end = start + span
	}
	if start != session.start || end != session.end {
		session.moved = true
		session.start = start
		session.end = end
		return true
	}
	return false
}

zoom_end :: proc(session: ^Zoom_Session) -> Move_Outcome {
	if session == nil {
		return .None
	}
	outcome := drag_outcome(session.active, session.moved)
	session^ = {}
	return outcome
}
