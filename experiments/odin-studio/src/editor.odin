package main

import "core:c"
import "core:fmt"
import "core:math"
import "core:path/filepath"
import "core:time"

import "base:runtime"

import "bui"

Editor :: struct {
	video:          ^bui.BKVideo,
	video_src:      []u8,
	path:           string,
	clip_name:      string,
	preview:        ^bui.BKNode,
	preview_frame:  ^bui.BKNode,
	scrub_image:    ^bui.BKNode,
	timeline:       ^bui.BKNode,
	play_button:    ^bui.BKNode,
	time_label:     ^bui.BKNode,
	length_label:   ^bui.BKNode,
	fit_button:     ^bui.BKNode,
	zoom_in:        ^bui.BKNode,
	zoom_out:       ^bui.BKNode,
	duration:       f64,
	view_start:     f64,
	view_seconds:   f64,
	dragging:       bool,
	scrubbing:      bool,
	scrub_shown:    bool,
	scrub_time:     f64,
	was_playing:    bool,
	fitted:         bool,
	last_label:     time.Time,
	last_seek:      time.Time,
	last_thumb:     int,
	thumbs:         Thumb_Set,
	thumbs_started: bool,
	loaded:         bool,
}

editor: Editor
timeline_class: bui.BKCustomClass

theme_rgba :: proc(key: cstring, alpha: f32 = 1) -> [4]f32 {
	color: [4]f32
	if bui.BK_theme_color(key, &color[0]) == 0 {
		color = {0.5, 0.5, 0.5, 1}
	}
	color[3] *= alpha
	return color
}

time_short :: proc(seconds: f64, buf: []u8) -> string {
	total := int(seconds + 0.5)
	if total < 0 {
		total = 0
	}
	return fmt.bprintf(buf, "%02d:%02d", total / 60, total % 60)
}

ruler_label :: proc(seconds: f64, tenths: bool, buf: []u8) -> string {
	if tenths {
		value := max(seconds, 0)
		return fmt.bprintf(buf, "%d:%04.1f", int(value) / 60, math.mod(value, 60))
	}
	return time_short(seconds, buf)
}

text_len :: proc(text: string) -> c.int {
	return c.int(len(text))
}

draw_text :: proc(r: ^bui.BuiRaster, x, y: f32, text: string, size: f32, color: [4]f32) {
	if len(text) == 0 {
		return
	}
	rgba := color
	bui.BUI_raster_text(
		r,
		x,
		y,
		cstring(raw_data(text)),
		text_len(text),
		size,
		&rgba[0],
	)
}

ruler_step :: proc(seconds: f64, pixels: f32) -> f64 {
	steps := [16]f64{0.25, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600, 7200}
	target := 80.0 / f64(max(pixels, 1)) * seconds
	for step in steps {
		if step >= target {
			return step
		}
	}
	return steps[len(steps) - 1]
}

TIMELINE_INSET :: f32(10)

timeline_time_at :: proc(x: f32, width: f32) -> f64 {
	track_w := width - TIMELINE_INSET * 2
	if track_w <= 0 {
		return 0
	}
	position := clamp(x - TIMELINE_INSET, 0, track_w)
	return editor.view_start + (f64(position) / f64(track_w)) * editor.view_seconds
}

timeline_x_at :: proc(seconds: f64, width: f32) -> f32 {
	if editor.view_seconds <= 0 {
		return 0
	}
	return f32((seconds - editor.view_start) / editor.view_seconds) * width
}

editor_display_time :: proc() -> f64 {
	if editor.scrubbing {
		return editor.scrub_time
	}
	if editor.video != nil {
		return bui.BK_video_time(editor.video)
	}
	return 0
}

timeline_draw :: proc "c" (_: rawptr, _: ^bui.BKNode, r: ^bui.BuiRaster, rect: [^]c.int) {
	context = runtime.default_context()
	x := f32(rect[0])
	y := f32(rect[1])
	w := f32(rect[2])
	h := f32(rect[3])
	if w <= 1 || h <= 1 {
		return
	}

	background := theme_rgba("panel_back")
	line_color := theme_rgba("text", 0.18)
	text_color := theme_rgba("text", 0.75)
	accent := theme_rgba("selection")
	bui.BUI_raster_round_rect(r, x, y, w, h, 4, &background[0])

	if !editor.loaded || editor.duration <= 0 {
		message := "No recording loaded — record a clip or open one"
		if editor.loaded {
			message = "Loading recording…"
		}
		size := f32(11)
		text_w := f32(len(message)) * size * 0.6
		draw_text(r, x + (w - text_w) * 0.5, y + h * 0.5 + 4, message, size, text_color)
		return
	}

	inset := TIMELINE_INSET
	track_x := x + inset
	track_w := w - inset * 2
	view_end := editor.view_start + editor.view_seconds

	step := ruler_step(editor.view_seconds, track_w)
	first := math.ceil(editor.view_start / step) * step
	label_buf: [32]u8
	t := first
	for t <= view_end + 0.001 {
		tx := track_x + timeline_x_at(t, track_w)
		bui.BUI_raster_line(r, tx, y + 6, tx, y + h - 6, 1, &line_color[0])
		draw_text(r, tx + 3, y + 16, ruler_label(t, step < 1.0, label_buf[:]), 10, text_color)
		t += step
	}

	clip_start := max(editor.view_start, 0)
	clip_end := min(view_end, editor.duration)
	if clip_end > clip_start {
		x0 := track_x + timeline_x_at(clip_start, track_w)
		x1 := track_x + timeline_x_at(clip_end, track_w)
		bar_y := y + h * 0.46
		bar_h := h * 0.32
		bar_color := theme_rgba("selection", 0.55)
		bui.BUI_raster_round_rect(r, x0, bar_y, x1 - x0, bar_h, 3, &bar_color[0])
		if x1 - x0 > 70 {
			name := editor.clip_name
			if name == "" {
				name = filepath.base(editor.path)
			}
			draw_text(r, x0 + 6, bar_y + bar_h * 0.68, name, 10, theme_rgba("text"))
		}
	}

	current := editor_display_time()
	px := track_x + timeline_x_at(current, track_w)
	if px >= track_x - 1 && px <= track_x + track_w + 1 {
		bui.BUI_raster_line(r, px, y + 4, px, y + h - 4, 2, &accent[0])
	}
}

editor_refresh_thumb :: proc(at: f64) {
	if !thumbs_ready(&editor.thumbs) || editor.scrub_image == nil {
		return
	}
	buf: [512]u8
	path, index := thumbs_path_at(&editor.thumbs, at, buf[:])
	if path == nil || index == editor.last_thumb {
		return
	}
	editor.last_thumb = index
	bui.BK_node_set_image_source(editor.scrub_image, path, bui.BK_FIT_CONTAIN)
}

editor_show_video :: proc() {
	editor.scrub_shown = false
	if editor.scrub_image != nil {
		bui.BK_geom_set_manager(editor.scrub_image, bui.BK_GEOM_NONE)
	}
	if editor.preview != nil {
		bui.BK_geom_set_manager(editor.preview, bui.BK_GEOM_PACK)
	}
	if editor.preview_frame != nil {
		bui.BK_node_relayout(editor.preview_frame)
		bui.BK_node_invalidate(editor.preview_frame)
	}
}

editor_show_scrub :: proc() {
	editor.scrub_shown = true
	if editor.preview != nil {
		bui.BK_geom_set_manager(editor.preview, bui.BK_GEOM_NONE)
	}
	if editor.scrub_image != nil {
		bui.BK_geom_set_manager(editor.scrub_image, bui.BK_GEOM_PLACE)
	}
	if editor.preview_frame != nil {
		bui.BK_node_relayout(editor.preview_frame)
		bui.BK_node_invalidate(editor.preview_frame)
	}
}

editor_scrub_to :: proc(x: f32) {
	if editor.video == nil || editor.timeline == nil {
		return
	}
	rect: [4]c.int
	bui.BK_node_rect(editor.timeline, &rect[0])
	width := f32(rect[2])
	t := timeline_time_at(x, width)
	if editor.duration > 0 {
		t = clamp(t, 0, editor.duration)
	}
	editor.scrub_time = t

	if thumbs_ready(&editor.thumbs) {
		if !editor.scrub_shown {
			editor_show_scrub()
		}
		editor_refresh_thumb(t)
	} else {
		if editor.scrub_shown {
			editor_show_video()
		}
		if time.since(editor.last_seek) > 150*time.Millisecond {
			bui.BK_video_seek(editor.video, t)
			editor.last_seek = time.now()
		}
	}

	editor_update_labels()
	if editor.timeline != nil {
		bui.BK_node_invalidate(editor.timeline)
		bui.BK_custom_request_frame(editor.timeline, 16)
	}
}

editor_begin_scrub :: proc(x: f32) {
	if editor.video == nil {
		return
	}
	editor.scrubbing = true
	editor.was_playing = bui.BK_video_state(editor.video) == bui.BK_VIDEO_PLAYING
	if editor.was_playing {
		bui.BK_video_pause(editor.video)
	}
	editor.last_seek = {}
	editor.last_thumb = -1
	if thumbs_ready(&editor.thumbs) {
		editor_show_scrub()
	} else {
		editor_show_video()
	}
	editor_scrub_to(x)
}

editor_end_scrub :: proc() {
	if !editor.scrubbing {
		return
	}
	editor.scrubbing = false
	editor_show_video()
	if editor.video != nil {
		bui.BK_video_seek(editor.video, editor.scrub_time)
	}
	editor_update_labels()
	if editor.timeline != nil {
		bui.BK_node_invalidate(editor.timeline)
		bui.BK_custom_request_frame(editor.timeline, 16)
	}
	if editor.was_playing {
		bui.BK_video_play(editor.video)
		editor_update_play_button()
	}
	editor.was_playing = false
}

editor_zoom :: proc(anchor_x: f32, factor: f64) {
	if editor.timeline == nil || editor.view_seconds <= 0 {
		return
	}
	rect: [4]c.int
	bui.BK_node_rect(editor.timeline, &rect[0])
	width := f32(rect[2])
	if width <= 0 {
		return
	}

	anchor_t := timeline_time_at(anchor_x, width)
	upper := max(editor.duration, 1) * 4
	new_seconds := clamp(editor.view_seconds * factor, 0.25, upper)
	track_w := max(width - TIMELINE_INSET * 2, 1)
	anchor_ratio := clamp((anchor_x - TIMELINE_INSET) / track_w, 0, 1)
	editor.view_seconds = new_seconds
	editor.view_start = anchor_t - f64(anchor_ratio) * new_seconds
	if editor.duration > 0 {
		max_start := max(editor.duration - new_seconds, 0)
		editor.view_start = clamp(editor.view_start, 0, max_start)
	} else if editor.view_start < 0 {
		editor.view_start = 0
	}
	if editor.timeline != nil {
		bui.BK_node_invalidate(editor.timeline)
	}
}

timeline_event :: proc "c" (_: rawptr, _: ^bui.BKNode, e: ^bui.BKCustomEvent) -> c.int {
	context = runtime.default_context()
	switch e.type {
	case bui.BK_CUSTOM_PRESS:
		if e.button != 1 {
			return 0
		}
		editor.dragging = true
		editor_begin_scrub(e.x)
		return 1
	case bui.BK_CUSTOM_MOTION:
		if editor.dragging {
			editor_scrub_to(e.x)
			return 1
		}
	case bui.BK_CUSTOM_RELEASE:
		if editor.dragging {
			editor.dragging = false
			editor_end_scrub()
			return 1
		}
	case bui.BK_CUSTOM_WHEEL:
		factor := math.pow(1.2, -f64(e.wheel_y))
		editor_zoom(e.x, factor)
		return 1
	case bui.BK_CUSTOM_KEY:
		if e.keysym != nil {
			key := string(e.keysym)
			if key == "space" {
				editor_toggle_play()
				return 1
			}
		}
	case:
	}
	return 0
}

editor_update_labels :: proc() {
	if editor.time_label == nil {
		return
	}
	current := editor_display_time()
	buf: [32]u8
	time_text := time_short(current, buf[:len(buf) - 1])
	buf[len(time_text)] = 0
	bui.set_str(editor.time_label, "text", cstring(&buf[0]))

	if editor.length_label != nil {
		length_buf: [32]u8
		length := time_short(editor.duration, length_buf[:len(length_buf) - 1])
		length_buf[len(length)] = 0
		bui.set_str(editor.length_label, "text", cstring(&length_buf[0]))
	}
	editor.last_label = time.now()
}

editor_update_play_button :: proc() {
	if editor.play_button == nil {
		return
	}
	text: cstring = "Play"
	if editor.video != nil && bui.BK_video_state(editor.video) == bui.BK_VIDEO_PLAYING {
		text = "Pause"
	}
	bui.set_str(editor.play_button, "text", text)
}

timeline_frame :: proc "c" (_: rawptr, node: ^bui.BKNode) {
	context = runtime.default_context()
	if editor.video == nil {
		return
	}

	if !editor.fitted {
		duration := bui.BK_video_duration(editor.video)
		if duration > 0 {
			editor.duration = duration
			editor.fitted = true
			editor_fit()
			editor_start_thumbs()
			editor_update_labels()
		} else if bui.BK_video_state(editor.video) == bui.BK_VIDEO_ERROR {
			editor.fitted = true
		}
	}

	if editor.scrubbing {
		if thumbs_ready(&editor.thumbs) {
			if !editor.scrub_shown {
				editor_show_scrub()
			}
			if editor.last_thumb < 0 {
				editor_refresh_thumb(editor.scrub_time)
			}
		}
		bui.BK_custom_request_frame(node, 16)
		return
	}

	state := bui.BK_video_state(editor.video)
	if state == bui.BK_VIDEO_PLAYING {
		bui.BK_custom_request_frame(node, 16)
		if time.since(editor.last_label) > 100 * time.Millisecond {
			editor_update_labels()
		}
	} else if state == bui.BK_VIDEO_ENDED {
		bui.BK_video_pause(editor.video)
		editor_update_play_button()
		editor_update_labels()
	} else if state == bui.BK_VIDEO_LOADING {
		bui.BK_custom_request_frame(node, 50)
	}
}

editor_fit :: proc() {
	editor.view_start = 0
	editor.view_seconds = max(editor.duration, 1)
	if editor.timeline != nil {
		bui.BK_node_invalidate(editor.timeline)
	}
}

editor_start_thumbs :: proc() {
	if editor.thumbs_started || editor.path == "" || editor.duration <= 0 {
		return
	}
	editor.thumbs_started = true
	thumbs_start(&editor.thumbs, editor.path, editor.duration)
}

editor_toggle_play :: proc() {
	if editor.video == nil {
		return
	}
	if editor.scrubbing {
		editor_end_scrub()
	}
	state := bui.BK_video_state(editor.video)
	if state == bui.BK_VIDEO_PLAYING {
		bui.BK_video_pause(editor.video)
	} else {
		if editor.duration > 0 && bui.BK_video_time(editor.video) >= editor.duration - 0.05 {
			bui.BK_video_seek(editor.video, 0)
		}
		bui.BK_video_play(editor.video)
	}
	editor_update_play_button()
	if editor.timeline != nil {
		bui.BK_node_invalidate(editor.timeline)
		bui.BK_custom_request_frame(editor.timeline, 16)
	}
}

editor_unload :: proc() {
	thumbs_stop(&editor.thumbs)
	if editor.preview != nil {
		bui.BK_node_set_video(editor.preview, nil, 0)
	}
	if editor.video != nil {
		bui.BK_video_free(editor.video)
		editor.video = nil
	}
	if editor.video_src != nil {
		delete(editor.video_src)
		editor.video_src = nil
	}
	if editor.clip_name != "" {
		delete(editor.clip_name)
		editor.clip_name = ""
	}
	editor.loaded = false
	editor.fitted = false
	editor.scrubbing = false
	editor.duration = 0
	editor.view_start = 0
	editor.view_seconds = 1
	if editor.path != "" {
		delete(editor.path)
		editor.path = ""
	}
	editor.thumbs_started = false
	editor.last_thumb = -1
	if editor.scrub_image != nil {
		bui.BK_node_set_image_source(editor.scrub_image, nil, bui.BK_FIT_CONTAIN)
	}
	editor_show_video()
	editor_update_play_button()
	editor_update_labels()
}

editor_load :: proc(path: string) {
	editor_unload()
	src_bytes := make([]u8, len(path) + 1)
	copy(src_bytes, path)
	src_bytes[len(path)] = 0
	video := bui.BK_video_new(cstring(raw_data(src_bytes)))
	if video == nil {
		delete(src_bytes)
		set_status("Could not open %s", string(filepath.base(path)))
		return
	}
	bui.BK_video_pause(video)
	bui.BK_video_set_controls(video, 0)
	bui.BK_video_set_loop(video, 0)
	bui.BK_video_seek(video, 0)

	editor.video = video
	editor.video_src = src_bytes
	editor.path = fmt.aprintf("%s", path)
	editor.clip_name = fmt.aprintf("%s", filepath.base(path))
	editor.loaded = true
	editor.duration = bui.BK_video_duration(video)
	editor.view_start = 0
	editor.view_seconds = max(editor.duration, 1)
	editor.fitted = editor.duration > 0
	editor.last_label = {}
	editor.last_seek = {}
	editor.last_thumb = -1

	if editor.preview != nil {
		bui.BK_node_set_video(editor.preview, video, bui.BK_FIT_CONTAIN)
	}
	if editor.fitted {
		editor_start_thumbs()
	}
	editor_update_play_button()
	editor_update_labels()
	if editor.timeline != nil {
		bui.BK_node_invalidate(editor.timeline)
		bui.BK_custom_request_frame(editor.timeline, 50)
	}
}

editor_zoom_center :: proc(factor: f64) {
	if editor.timeline == nil {
		return
	}
	rect: [4]c.int
	bui.BK_node_rect(editor.timeline, &rect[0])
	editor_zoom(f32(rect[2]) * 0.5, factor)
}

editor_init :: proc() {
	timeline_class = bui.BKCustomClass {
		event     = timeline_event,
		frame     = timeline_frame,
		draw      = timeline_draw,
		natural_w = 0,
		natural_h = 120,
	}
	if editor.scrub_image != nil {
		bui.BK_geom_set_manager(editor.scrub_image, bui.BK_GEOM_NONE)
	}
	if editor.timeline != nil {
		_ = bui.BK_custom_set(editor.timeline, &timeline_class, nil)
		bui.BK_custom_set_cursor(editor.timeline, bui.BK_CURSOR_EW)
	}
	editor.last_thumb = -1
	editor_update_play_button()
	editor_update_labels()
}
