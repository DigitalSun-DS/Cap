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

zoom_body_span :: proc(
	regions: []model.Zoom_Region,
	index: int,
	desired_start, span, duration: f64,
) -> (start, end: f64) {
	start = desired_start
	end = start + span
	if index < 0 || index >= len(regions) {
		return
	}
	centre := desired_start + span * 0.5
	if index + 1 < len(regions) && end > regions[index + 1].start {
		next := regions[index + 1]
		if centre > (next.start + next.end) * 0.5 {
			limit := duration
			if index + 2 < len(regions) {
				limit = regions[index + 2].start
			}
			if next.end + span <= limit {
				start = next.end
				end = next.end + span
				return
			}
		}
		start = next.start - span
		end = next.start
		return
	}
	if index > 0 && start < regions[index - 1].end {
		prev := regions[index - 1]
		if centre < (prev.start + prev.end) * 0.5 {
			limit := 0.0
			if index - 2 >= 0 {
				limit = regions[index - 2].end
			}
			if prev.start - span >= limit {
				start = prev.start - span
				end = prev.start
				return
			}
		}
		start = prev.end
		end = prev.end + span
	}
	return
}

zoom_update :: proc(
	session: ^Zoom_Session,
	view: View,
	layout: Layout,
	x, width: f32,
	timeline: ^model.Timeline,
) -> bool {
	if session == nil || !session.active || width <= 0 || timeline == nil {
		return false
	}
	time := time_at(view, x - layout.header_width, width - layout.header_width)
	delta := time - session.press_time
	if math.abs(delta) < ZOOM_DELTA_EPSILON {
		delta = 0
	}
	duration := model.timeline_duration(timeline)
	start := session.origin_start
	end := session.origin_end
	switch session.edge {
	case -1:
		start = clamp(session.origin_start + delta, 0, session.origin_end - model.MIN_ZOOM_SECONDS)
		if session.index > 0 && session.index < len(timeline.zoom_regions) {
			start = max(start, timeline.zoom_regions[session.index - 1].end)
		}
	case 1:
		limit := max(duration, session.origin_start + model.MIN_ZOOM_SECONDS)
		end = clamp(session.origin_end + delta, session.origin_start + model.MIN_ZOOM_SECONDS, limit)
		if session.index >= 0 && session.index + 1 < len(timeline.zoom_regions) {
			end = min(end, timeline.zoom_regions[session.index + 1].start)
		}
	case:
		span := session.origin_end - session.origin_start
		desired := clamp(session.origin_start + delta, 0, max(duration - span, 0))
		start, end = zoom_body_span(timeline.zoom_regions[:], session.index, desired, span, duration)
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
