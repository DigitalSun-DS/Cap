package editor_state

import "core:math"

import "../model"

SUITE_PATH :: "src/editor_state"

TIMELINE_INSET :: f32(10)
TRIM_HANDLE_PIXELS :: f32(10)
MIN_VIEW_SECONDS :: 0.25
MAX_VIEW_FACTOR :: 4.0
RULER_TARGET_PIXELS :: 80.0

View :: struct {
	start:   f64,
	seconds: f64,
}

make_view :: proc(start, seconds: f64) -> View {
	return {start = start, seconds = seconds}
}

time_at :: proc(view: View, x, width: f32) -> f64 {
	track_w := width - TIMELINE_INSET * 2
	if track_w <= 0 {
		return view.start
	}
	position := clamp(x - TIMELINE_INSET, 0, track_w)
	return view.start + (f64(position) / f64(track_w)) * view.seconds
}

x_at :: proc(view: View, seconds: f64, width: f32) -> f32 {
	if view.seconds <= 0 {
		return 0
	}
	return f32((seconds - view.start) / view.seconds) * width
}

ruler_step :: proc(seconds: f64, pixels: f32) -> f64 {
	steps := [16]f64{0.25, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600, 7200}
	target := RULER_TARGET_PIXELS / f64(max(pixels, 1)) * seconds
	for step in steps {
		if step >= target {
			return step
		}
	}
	return steps[len(steps) - 1]
}

fit :: proc(duration: f64) -> View {
	return {start = 0, seconds = max(duration, 1)}
}

zoom :: proc(view: View, anchor_x, width: f32, factor: f64, duration: f64) -> View {
	if view.seconds <= 0 || width <= 0 {
		return view
	}
	anchor_t := time_at(view, anchor_x, width)
	new_seconds := clamp(view.seconds * factor, MIN_VIEW_SECONDS, max(duration, 1) * MAX_VIEW_FACTOR)
	track_w := max(width - TIMELINE_INSET * 2, 1)
	anchor_ratio := clamp((anchor_x - TIMELINE_INSET) / track_w, 0, 1)
	start := anchor_t - f64(anchor_ratio) * new_seconds
	if duration > 0 {
		start = clamp(start, 0, max(duration - new_seconds, 0))
	} else {
		start = max(start, 0)
	}
	return {start = start, seconds = new_seconds}
}

Hit :: struct {
	index: int,
	edge:  int,
}

hit :: proc(track: ^model.Timeline_Track, view: View, x, width: f32) -> Hit {
	track_w := width - TIMELINE_INSET * 2
	if track_w <= 0 || track == nil {
		return {-1, 0}
	}
	for clip, index in track.clips {
		start := model.track_clip_start(track, index)
		end := start + model.clip_duration(clip)
		x0 := x_at(view, start, track_w) + TIMELINE_INSET
		x1 := x_at(view, end, track_w) + TIMELINE_INSET
		if x < x0 - TRIM_HANDLE_PIXELS || x > x1 + TRIM_HANDLE_PIXELS {
			continue
		}
		if abs(x - x0) <= TRIM_HANDLE_PIXELS {
			return {index, -1}
		}
		if abs(x1 - x) <= TRIM_HANDLE_PIXELS {
			return {index, 1}
		}
		if x >= x0 && x <= x1 {
			return {index, 0}
		}
	}
	return {-1, 0}
}

trim_delta :: proc(anchor, current, speed: f64) -> f64 {
	return (current - anchor) * speed
}

PRESETS := [7]f64{0.25, 0.5, 1, 1.5, 2, 4, 8}

preset_index :: proc(speed: f64) -> int {
	best := 2
	best_delta := math.INF_F64
	for preset, index in PRESETS {
		delta := abs(preset - speed)
		if delta < best_delta {
			best = index
			best_delta = delta
		}
	}
	return best
}
