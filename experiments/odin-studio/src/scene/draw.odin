package scene

import "../model"

// Everything a preview or export draw needs at one output time, derived from
// metadata alone. The frame, the resolved zoom view and the normalized crop are
// one value so both paths consume the same plan instead of re-deriving it.
Draw_Spec :: struct {
	valid:            bool,
	frame:            Frame,
	zoom:             Zoom_View,
	crop:             [4]f32,
	crop_active:      bool,
	width:            int,
	height:           int,
	composite_width:  int,
	composite_height: int,
}

draw_spec :: proc(
	timeline: ^model.Timeline,
	output: f64,
	program_track: int,
	cache: ^Zoom_Cache,
	width, height, composite_width, composite_height: int,
) -> Draw_Spec {
	frame, ok := frame_at(timeline, output)
	if !ok {
		frame = {}
	}
	program := Layer{}
	has_layer := false
	if program_track >= 0 {
		program, has_layer = layer_for_track(frame, program_track)
	}
	view := zoom_view_for(timeline, frame, program, has_layer, output, cache)
	anchor := program
	has_anchor := has_layer
	if !has_anchor {
		anchor, has_anchor = top_layer(frame)
	}
	if has_anchor {
		view = camera_view(view, anchor.camera, layer_clip_progress(timeline, anchor, output))
	}
	crop, active := normalized_crop(view)
	return {
		valid            = ok,
		frame            = frame,
		zoom             = view,
		crop             = crop,
		crop_active      = active && zoom_is_active(view),
		width            = width,
		height           = height,
		composite_width  = composite_width,
		composite_height = composite_height,
	}
}

// The visible part of the frame in 0..1 space, or an inactive crop when the
// viewport covers the whole frame or has no area.
normalized_crop :: proc(view: Zoom_View) -> (crop: [4]f32, active: bool) {
	width := clamp(f32(view.viewport.width), 0, 1)
	height := clamp(f32(view.viewport.height), 0, 1)
	if width <= 0 || height <= 0 {
		return {}, false
	}
	if width >= 1 && height >= 1 {
		return {}, false
	}
	x := clamp(f32(view.viewport.x), 0, 1 - width)
	y := clamp(f32(view.viewport.y), 0, 1 - height)
	return {x, y, width, height}, true
}

// Maps a normalized crop to a source-pixel rect. An inactive crop is the full
// frame, so callers can pass the result to every draw unconditionally.
crop_source_rect :: proc(crop: [4]f32, active: bool, width, height: int) -> [4]f32 {
	full := [4]f32{0, 0, f32(width), f32(height)}
	if width <= 0 || height <= 0 || !active {
		return full
	}
	return {
		crop[0] * f32(width),
		crop[1] * f32(height),
		crop[2] * f32(width),
		crop[3] * f32(height),
	}
}
