package main

import "core:c"
import "core:fmt"
import "core:math"
import "core:path/filepath"
import "core:strings"
import "core:time"

import "base:runtime"

import win32 "core:sys/windows"

import "bui"
import "cap_project"
import "editor_state"
import "ffmpeg"
import "history"
import "job"
import "model"
import "preview_policy"
import "scene"
import "thumbs"

Drag_Mode :: enum {
	None,
	Scrub,
}

Media :: struct {
	video:          ^bui.BKVideo,
	video_src:      []u8,
	filmstrip:      thumbs.Thumb_Set,
	thumbs_started: bool,
	loaded:         bool,
	failed:         bool,
}

Editor :: struct {
	timeline:       model.Timeline,
	media:          [dynamic]^Media,
	selected:       int,
	active_clip:    int,
	active_source:  int,
	preview_media:  int,
	playhead:       f64,
	transport:      editor_state.Transport,
	audio_run_end:  f64,
	prepared:       editor_state.Prepared_Run,
	waiting_duration: bool,
	did_fit:        bool,
	project_path:   string,
	project_name:   string,
	dirty:          bool,
	last_edit:      time.Time,

	video:          ^bui.BKVideo,
	preview:        ^bui.BKNode,
	preview_frame:  ^bui.BKNode,
	scrub_image:    ^bui.BKNode,
	scrub_frame:    ^bui.BKNode,
	scrub_ib:       ^bui.BKImBuf,
	scrub_serial:   u64,
	timeline_node:  ^bui.BKNode,
	grip_dragging:  bool,
	grip_press_y:   f32,
	grip_start_height: f64,
	grip_max_height: f64,
	timeline_height: f64,
	play_button:    ^bui.BKNode,
	time_label:     ^bui.BKNode,
	length_label:   ^bui.BKNode,
	fit_button:     ^bui.BKNode,
	zoom_in:        ^bui.BKNode,
	zoom_out:       ^bui.BKNode,
	speed_dropdown: ^bui.BKNode,
	split_button:   ^bui.BKNode,
	delete_button:  ^bui.BKNode,
	undo_button:    ^bui.BKNode,
	redo_button:    ^bui.BKNode,
	open_project_button: ^bui.BKNode,
	save_button:    ^bui.BKNode,
	save_cap_button: ^bui.BKNode,
	export_button:  ^bui.BKNode,

	view_start:     f64,
	view_seconds:   f64,
	timeline_draw_w: f32,
	drag_mode:      Drag_Mode,
	trim:           editor_state.Trim_Session,
	using scrub:    editor_state.Scrub_Session,
	scrub_time:     f64,
	last_label:     time.Time,
	last_timeline:  time.Time,
	last_seek:      time.Time,
	last_rate_sync: time.Time,
	last_video_seek: time.Time,
	last_thumb:     int,
	undo:           history.Stack,
	redo:           history.Stack,
}

editor: Editor
editor_frame_calls: u64
timeline_class: bui.BKCustomClass
timeline_grip_class: bui.BKCustomClass
scrub_class: bui.BKCustomClass

TIMELINE_MIN_HEIGHT :: 100
TIMELINE_DEFAULT_HEIGHT :: 120
TIMELINE_TRACK_TOP :: 55
TIMELINE_TRACK_HEIGHT :: 38
TIMELINE_GRIP_HEIGHT :: 12
PREVIEW_MIN_HEIGHT :: 160
SCRUB_STREAM :: u64(0x5343_5255_422D_4652)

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
	return editor_state.ruler_step(seconds, pixels)
}

timeline_node_width :: proc() -> f32 {
	if editor.timeline_draw_w > 0 {
		return editor.timeline_draw_w
	}
	if editor.timeline_node == nil {
		return 0
	}
	rect: [4]c.int
	bui.BK_node_rect(editor.timeline_node, &rect[0])
	return f32(rect[2])
}

editor_view :: proc() -> editor_state.View {
	return {start = editor.view_start, seconds = editor.view_seconds}
}

timeline_time_at :: proc(x: f32, width: f32) -> f64 {
	return editor_state.time_at(editor_view(), x, width)
}

timeline_x_at :: proc(seconds: f64, width: f32) -> f32 {
	return editor_state.x_at(editor_view(), seconds, width)
}

editor_duration :: proc() -> f64 {
	return model.timeline_duration(&editor.timeline)
}

SPEED_LABELS := [7]cstring{"0.25×", "0.5×", "1×", "1.5×", "2×", "4×", "8×"}

speed_preset_index :: proc(speed: f64) -> int {
	return editor_state.preset_index(speed)
}

editor_refresh_speed :: proc() {
	if editor.speed_dropdown == nil {
		return
	}
	index := 2
	if editor.selected >= 0 && editor.selected < len(editor.timeline.clips) {
		index = speed_preset_index(model.clip_speed(editor.timeline.clips[editor.selected]))
	}
	if int(bui.get_num(editor.speed_dropdown, "value")) != index {
		bui.set_num(editor.speed_dropdown, "value", f64(index))
	}
}

editor_set_speed :: proc(preset: int) {
	index := clamp(preset, 0, len(editor_state.PRESETS) - 1)
	if editor.selected < 0 || editor.selected >= len(editor.timeline.clips) {
		editor_refresh_speed()
		set_status("Select a clip to change its speed")
		return
	}
	clip := &editor.timeline.clips[editor.selected]
	speed := editor_state.PRESETS[index]
	if abs(model.clip_speed(clip^) - speed) < 0.0001 {
		return
	}
	if editor.transport.playing {
		editor_pause()
	}
	editor_push_undo()
	clip.speed = speed
	editor_commit_edit()
	editor_show_time(editor.playhead, true)
	editor_refresh_speed()
	editor_update_labels()
	set_status("Clip speed set to %s", SPEED_LABELS[index])
}

editor_display_time :: proc() -> f64 {
	return clamp(editor.playhead, 0, editor_duration())
}

editor_clip_source :: proc(index: int) -> ^model.Timeline_Source {
	if index < 0 || index >= len(editor.timeline.clips) {
		return nil
	}
	source_index := editor.timeline.clips[index].source
	if source_index < 0 || source_index >= len(editor.timeline.sources) {
		return nil
	}
	return &editor.timeline.sources[source_index]
}

editor_clip_name :: proc(index: int) -> string {
	if index < 0 || index >= len(editor.timeline.clips) {
		return ""
	}
	clip := editor.timeline.clips[index]
	if clip.name != "" {
		return clip.name
	}
	if source := editor_clip_source(index); source != nil {
		return source.name
	}
	return "Clip"
}

editor_media_ensure :: proc(index: int) -> ^Media {	for len(editor.media) <= index {
		append(&editor.media, new(Media))
	}
	if index < 0 {
		return nil
	}
	return editor.media[index]
}

media_video_path :: proc(path: string) -> []u8 {
	resolved := path
	wide := win32.utf8_to_utf16(path, context.temp_allocator)
	if len(wide) > 0 {
		short: [1024]u16
		length := win32.GetShortPathNameW(
			cast(win32.LPCWSTR)raw_data(wide),
			cast(win32.LPCWSTR)&short[0],
			len(short),
		)
		if length > 0 && length < len(short) {
			text, err := win32.utf16_to_utf8(short[:length], context.temp_allocator)
			if err == nil && text != "" {
				resolved = text
			}
		}
	}
	src := make([]u8, len(resolved) + 1)
	copy(src, resolved)
	src[len(resolved)] = 0
	return src
}

editor_media_load :: proc(index: int) -> ^Media {
	media := editor_media_ensure(index)
	if media == nil || index < 0 || index >= len(editor.timeline.sources) {
		return nil
	}
	if media.loaded || media.failed {
		return media
	}

	source := &editor.timeline.sources[index]
	src := media_video_path(source.path)
	video := bui.BK_video_new(cstring(raw_data(src)))
	if video == nil {
		delete(src)
		media.failed = true
		return media
	}
	bui.BK_video_pause(video)
	bui.BK_video_set_controls(video, 0)
	bui.BK_video_set_loop(video, 0)
	bui.BK_video_seek(video, 0)

	duration := bui.BK_video_duration(video)
	if duration > 0 {
		source.duration = duration
	}
	width, height: c.int
	if bui.BK_video_size(video, &width, &height) != 0 && width > 0 && height > 0 {
		source.width = int(width)
		source.height = int(height)
	}

	media.video = video
	media.video_src = src
	media.loaded = true
	return media
}

editor_media_attach :: proc(index: int) {
	media := editor_media_load(index)
	if media == nil || media.video == nil {
		editor.video = nil
		if editor.preview != nil && editor.preview_media != -1 {
			bui.BK_node_set_video(editor.preview, nil, 0)
			editor.preview_media = -1
		}
		return
	}
	if editor.preview != nil && editor.preview_media != index {
		editor.preview_media = index
	}
	editor.video = media.video
	editor.active_source = index
}

editor_start_thumbs :: proc(index: int) {
	if index < 0 || index >= len(editor.timeline.sources) {
		return
	}
	source := &editor.timeline.sources[index]
	if source.duration <= 0 || source.path == "" {
		return
	}
	media := editor_media_ensure(index)
	if media == nil || media.thumbs_started {
		return
	}
	media.thumbs_started = true
	thumbs.thumbs_start(&media.filmstrip, source.path, source.duration)
}

editor_active_thumbs :: proc() -> ^thumbs.Thumb_Set {
	if editor.active_source < 0 || editor.active_source >= len(editor.media) {
		return nil
	}
	media := editor.media[editor.active_source]
	if media == nil {
		return nil
	}
	return &media.filmstrip
}

scrub_frame_draw :: proc "c" (_: rawptr, node: ^bui.BKNode, r: ^bui.BuiRaster, _: [^]c.int) {
	context = runtime.default_context()
	if !editor.scrub_shown || editor.scrub_ib == nil {
		return
	}
	width, height: c.int
	if bui.BK_imbuf_size(editor.scrub_ib, &width, &height) <= 0 || width <= 0 || height <= 0 {
		return
	}
	px := bui.BK_imbuf_pixels(editor.scrub_ib, 0)
	if px == nil {
		return
	}
	rect: [4]c.int
	bui.BK_node_rect(node, &rect[0])
	w := f32(rect[2])
	h := f32(rect[3])
	if w <= 0 || h <= 0 {
		return
	}
	black := [4]f32{0, 0, 0, 1}
	bui.BUI_raster_fill_rect(r, f32(rect[0]), f32(rect[1]), w, h, &black[0])

	aspect := f32(width) / f32(height)
	draw_w := w
	draw_h := w / aspect
	if draw_h > h {
		draw_h = h
		draw_w = h * aspect
	}
	pixmap := bui.BuiPixmap {
		px = px,
		w = width,
		h = height,
		key = editor.scrub_serial,
		format = bui.BUI_PIXMAP_ARGB,
		stream = SCRUB_STREAM,
	}
	bui.BUI_raster_image(
		r,
		f32(rect[0]) + (w - draw_w) * 0.5,
		f32(rect[1]) + (h - draw_h) * 0.5,
		draw_w,
		draw_h,
		&pixmap,
		nil,
		1,
		0,
	)
}

editor_attach_scrub_frame :: proc(node: ^bui.BKNode) {
	editor.scrub_frame = node
	scrub_class = bui.BKCustomClass {
		draw = scrub_frame_draw,
		natural_w = 640,
		natural_h = 360,
	}
	_ = bui.BK_custom_set(node, &scrub_class, nil)
}

editor_show_video :: proc() {
	editor_state.scrub_hide(&editor.scrub)
	editor.scrub_ib = nil
	decode_release_frame()
	if editor.scrub_image != nil {
		bui.BK_node_set_imbuf(editor.scrub_image, nil)
		bui.BK_geom_set_manager(editor.scrub_image, bui.BK_GEOM_NONE)
	}
	if editor.scrub_frame != nil {
		bui.BK_geom_set_manager(editor.scrub_frame, bui.BK_GEOM_NONE)
		bui.BK_node_invalidate(editor.scrub_frame)
	}
	if player.node != nil {
		bui.BK_geom_set_manager(player.node, bui.BK_GEOM_PLACE)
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
	editor_state.scrub_show(&editor.scrub)
	if editor.preview != nil {
		bui.BK_geom_set_manager(editor.preview, bui.BK_GEOM_NONE)
	}
	if player.node != nil {
		bui.BK_geom_set_manager(player.node, bui.BK_GEOM_NONE)
	}
	if editor.scrub_image != nil {
		bui.BK_geom_set_manager(editor.scrub_image, bui.BK_GEOM_PLACE)
	}
	if editor.scrub_frame != nil {
		bui.BK_geom_set_manager(editor.scrub_frame, bui.BK_GEOM_PLACE)
		bui.BK_node_invalidate(editor.scrub_frame)
	}
	if editor.preview_frame != nil {
		bui.BK_node_relayout(editor.preview_frame)
		bui.BK_node_invalidate(editor.preview_frame)
	}
}

editor_scrub_exact_current :: proc(at: f64) -> bool {
	if editor.active_source < 0 || editor.active_source >= len(editor.timeline.sources) {
		return false
	}
	fps := f64(editor.timeline.sources[editor.active_source].fps)
	return editor_state.scrub_accepts_frame(editor.scrub, editor.active_source, at, fps)
}

editor_refresh_thumb :: proc(at: f64) {
	set := editor_active_thumbs()
	if set == nil || !thumbs.thumbs_ready(set) || editor.scrub_image == nil {
		return
	}
	if editor_scrub_exact_current(at) {
		return
	}
	buf: [512]u8
	path, index := thumbs.thumbs_path_at(set, at, buf[:])
	if path == nil || index == editor.last_thumb {
		return
	}
	editor.last_thumb = index
	bui.BK_node_set_image_source(editor.scrub_image, path, bui.BK_FIT_CONTAIN)
}

editor_scrub_width :: proc(src_w, src_h: int) -> int {
	box_w, box_h := 0, 0
	if editor.preview_frame != nil {
		rect: [4]c.int
		bui.BK_node_rect(editor.preview_frame, &rect[0])
		box_w, box_h = int(rect[2]), int(rect[3])
	}
	return preview_policy.scrub_width(src_w, src_h, preview_width_cap, box_w, box_h)
}

editor_request_scrub_frame :: proc() {
	clip_index, source_time := model.timeline_at(&editor.timeline, editor.scrub_time)
	if clip_index < 0 {
		return
	}
	source_index := editor.timeline.clips[clip_index].source
	if source_index < 0 || source_index >= len(editor.timeline.sources) {
		return
	}
	source := &editor.timeline.sources[source_index]
	decode_request(
		source_index,
		source.path,
		source_time,
		f64(source.fps),
		editor_scrub_width(int(source.width), int(source.height)),
	)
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
		length := time_short(editor_duration(), length_buf[:len(length_buf) - 1])
		length_buf[len(length)] = 0
		bui.set_str(editor.length_label, "text", cstring(&length_buf[0]))
	}
	editor.last_label = time.now()
	editor_refresh_speed()
}

editor_update_play_button :: proc() {
	if editor.play_button == nil {
		return
	}
	text: cstring = "Play"
	if editor.transport.playing {
		text = "Pause"
	}
	bui.set_str(editor.play_button, "text", text)
}

editor_invalidate_timeline :: proc() {
	if editor.timeline_node != nil {
		bui.BK_node_invalidate(editor.timeline_node)
		bui.BK_custom_request_frame(editor.timeline_node, 16)
	}
}

editor_sync_playhead :: proc() {
	if editor.transport.pending_audio_start {
		return
	}
	lower := 0.0
	if editor.transport.playing && editor.active_clip >= 0 &&
	   editor.active_clip < len(editor.timeline.clips) {
		lower = model.timeline_clip_start(&editor.timeline, editor.active_clip)
	}
	position, ok := editor_state.playhead_sample(
		editor.transport.playing,
		preview_audio_active(),
		preview_audio_position(),
		lower,
		editor.transport.play_anchor_output,
		editor_state.transport_elapsed(&editor.transport, time.now()),
		editor_duration(),
	)
	if ok {
		editor.playhead = position
	}
}

editor_player_target :: proc(path: ^string, source_time: ^f64, speed: ^f64) -> bool {
	if !editor.transport.playing {
		return false
	}
	frame, ok := scene.frame_at(&editor.timeline, editor.playhead)
	if !ok {
		return false
	}
	layer := frame.layers[0]
	source := &editor.timeline.sources[layer.source]
	path^ = source.path
	source_time^ = layer.source_time
	speed^ = layer.speed
	return true
}

editor_set_active_source :: proc(index: int) {
	if index < 0 || index >= len(editor.timeline.sources) {
		return
	}
	media := editor_media_load(index)
	if media == nil {
		return
	}
	if editor.active_source != index {
		editor.last_thumb = -1
		editor.last_seek = {}
		editor_state.scrub_reset_exact(&editor.scrub)
	}
	editor.active_source = index
	editor_media_attach(index)
	editor_start_thumbs(index)
	if editor.timeline.sources[index].duration <= 0 {
		editor.waiting_duration = true
	}
}

editor_show_time :: proc(
	output: f64,
	exact: bool,
	hold_overlay := false,
) -> (clip_index: int, source_time: f64) {
	frame, ok := scene.frame_at(&editor.timeline, output)
	if !ok {
		return -1, 0
	}
	layer := frame.layers[0]
	clip_index = layer.clip
	source_time = layer.source_time
	editor_set_active_source(layer.source)
	editor.active_clip = clip_index
	editor.playhead = clamp(output, 0, editor_duration())
	editor.scrub_time = editor.playhead

	if exact && !editor.transport.playing {
		if !editor.scrubbing && !hold_overlay {
			editor_show_video()
		}
		source := &editor.timeline.sources[layer.source]
		player_show(source.path, layer.source_time, source.width, source.height)
		editor.last_seek = time.now()
	}
	editor_update_labels()
	editor_invalidate_timeline()
	return
}

editor_ensure_clip_media :: proc(index: int) -> bool {
	if index < 0 || index >= len(editor.timeline.clips) {
		return false
	}
	clip := editor.timeline.clips[index]
	media := editor_media_load(clip.source)
	return media != nil && media.video != nil
}

editor_scrub_to :: proc(x: f32) {
	if editor.timeline_node == nil || len(editor.timeline.clips) == 0 {
		return
	}
	width := timeline_node_width()
	if width <= 0 {
		return
	}
	t := editor_state.scrub_target(timeline_time_at(x, width), editor_duration())
	frame, ok := scene.frame_at(&editor.timeline, t)
	if !ok {
		return
	}
	layer := frame.layers[0]
	editor_set_active_source(layer.source)
	editor.active_clip = layer.clip
	editor.playhead = t
	editor.scrub_time = t
	editor_request_scrub_frame()
	if !editor_scrub_exact_current(layer.source_time) {
		editor_state.scrub_reset_exact(&editor.scrub)
	}

	editor_update_labels()
	editor_invalidate_timeline()
}

editor_begin_scrub :: proc(x: f32) {
	if len(editor.timeline.clips) == 0 {
		return
	}
	pause := editor_state.scrub_begin(&editor.scrub, editor.transport.playing)
	if pause {
		editor_sync_playhead()
		editor_state.transport_stop(&editor.transport)
		player_hold_clock(false)
		editor_clear_prepared()
		preview_audio_stop()
		player_pause()
		editor_update_play_button()
	}
	editor.last_seek = {}
	editor.last_thumb = -1
	editor_scrub_to(x)
	set := editor_active_thumbs()
	if set != nil && thumbs.thumbs_ready(set) {
		if !editor.scrub_shown {
			editor_show_scrub()
		}
		if clip_index, source_time := model.timeline_at(&editor.timeline, editor.scrub_time); clip_index >= 0 {
			editor_refresh_thumb(source_time)
		}
	}
}

editor_end_scrub :: proc() {
	if !editor.scrubbing {
		return
	}
	_, source_time := model.timeline_at(&editor.timeline, editor.playhead)
	end := editor_state.scrub_end(&editor.scrub, time.now(), source_time)
	_, _ = editor_show_time(editor.playhead, true, end.hold)
	if end.resume {
		editor_play_from(editor.playhead, true)
	}
	editor_update_play_button()
}

editor_settle_scrub_release :: proc(node: ^bui.BKNode) -> bool {
	if !editor.scrub_release {
		return false
	}
	fps := 30.0
	if editor.active_source >= 0 && editor.active_source < len(editor.timeline.sources) {
		fps = f64(editor.timeline.sources[editor.active_source].fps)
	}
	switch editor_state.scrub_settle(
		&editor.scrub,
		time.now(),
		editor.transport.playing,
		player_has_frame(),
		player_presented_time(),
		fps,
		player_error(),
	) {
	case .Inactive:
		return false
	case .Wait:
		bui.BK_custom_request_frame(node, 16)
		return true
	case .Show:
		editor_show_video()
		return false
	}
	return false
}

editor_preview_audio :: proc(output: f64, wait: bool, start_audio := true) -> bool {
	run_end := editor_state.run_end(&editor.timeline, output)
	tracks := scene.audio_at(&editor.timeline, output, run_end)
	if tracks.count == 0 {
		preview_audio_stop()
		return false
	}
	clip_index, _ := model.timeline_at(&editor.timeline, output)
	if clip_index < 0 {
		preview_audio_stop()
		return false
	}
	clip := editor.timeline.clips[clip_index]
	if !preview_audio_play(
		tracks.tracks[:tracks.count],
		model.clip_speed(clip),
		output,
		max(run_end - output, 0.01),
		wait,
		false,
	) {
		return false
	}
	editor.audio_run_end = run_end
	if start_audio {
		return preview_audio_start()
	}
	return true
}

editor_clear_prepared :: proc() {
	editor.prepared = {}
}

editor_prepare_next :: proc() {
	candidate, ok := editor_state.prepare_candidate(&editor.timeline, editor.playhead, editor.active_clip)
	if !editor.transport.playing || editor.prepared.valid || !ok {
		return
	}
	clip := editor.timeline.clips[candidate.clip]
	source := &editor.timeline.sources[clip.source]
	tracks := scene.audio_at(&editor.timeline, candidate.start, candidate.end)
	has_audio := tracks.count > 0
	arm_start := time.tick_now()
	cut_timing_mark(
		"editor.prepare output=%.3f audio=%.3f next=%.3f",
		editor.playhead,
		preview_audio_position(),
		candidate.start,
	)
	if has_audio {
		_ = preview_audio_prepare(
			tracks.tracks[:tracks.count],
			model.clip_speed(clip),
			candidate.start,
			candidate.end - candidate.start,
		)
	}
	cut_timing_span("editor.prepare.audio", arm_start)
	stage_start := time.tick_now()
	player_stage(source.path, clip.source_in, source.width, source.height)
	cut_timing_span("editor.prepare.stage", stage_start)
	editor.prepared = {
		valid     = true,
		has_audio = has_audio,
		clip      = candidate.clip,
		start     = candidate.start,
		end       = candidate.end,
	}
	cut_timing_mark(
		"editor.prepared clip=%d start=%.3f end=%.3f audio=%v",
		candidate.clip,
		candidate.start,
		candidate.end,
		has_audio,
	)
}

editor_play_from :: proc(output: f64, wait_audio := false) {
	diag_mark_ui()
	diag_mark_stage(.Play_From)
	diag_log("editor_play_from output=%.3f wait=%v", output, wait_audio)
	editor_clear_prepared()
	player_hold_clock(false)
	duration := editor_duration()
	if duration <= 0 || len(editor.timeline.clips) == 0 {
		diag_log("editor_play_from: empty timeline")
		return
	}
	start := output
	if start >= duration - 0.01 {
		start = 0
	}
	play_start := time.tick_now()
	cut_timing_mark("editor.play_from output=%.3f", start)
	clip_index, source_time := model.timeline_at(&editor.timeline, start)
	if clip_index < 0 {
		return
	}
	clip := editor.timeline.clips[clip_index]
	set_source_start := time.tick_now()
	editor_set_active_source(clip.source)
	cut_timing_span("editor.set_active_source", set_source_start)
	if editor.video == nil {
		return
	}
	editor_show_video()
	editor.active_clip = clip_index
	editor.playhead = clamp(start, 0, duration)
	editor.audio_run_end = 0
	audio_start := time.tick_now()
	diag_mark_stage(.Play_From_Audio)
	audio_ready := editor_preview_audio(editor.playhead, wait_audio, false)
	cut_timing_span("editor.preview_audio", audio_start)
	diag_log(
		"editor_play_from audio ready=%v in %.1f ms",
		audio_ready,
		time.duration_milliseconds(time.tick_since(audio_start)),
	)
	editor_state.transport_start(&editor.transport, editor.playhead, time.now(), audio_ready)
	player_hold_clock(audio_ready)
	source := &editor.timeline.sources[clip.source]
	player_start := time.tick_now()
	diag_mark_stage(.Play_From_Player)
	player_play(source.path, source_time, model.clip_speed(clip), source.width, source.height)
	cut_timing_span("editor.player_play", player_start)
	diag_log(
		"editor_play_from player in %.1f ms",
		time.duration_milliseconds(time.tick_since(player_start)),
	)
	editor_update_play_button()
	editor_update_labels()
	editor_invalidate_timeline()
	cut_timing_span("editor.play_from_total", play_start)
	diag_log(
		"editor_play_from done total=%.1f ms",
		time.duration_milliseconds(time.tick_since(play_start)),
	)
}

editor_pause :: proc() {
	diag_mark_ui()
	diag_mark_stage(.Pause)
	playing := editor.transport.playing
	diag_log("editor_pause entry playing=%v", playing)
	editor_state.transport_stop(&editor.transport)
	player_hold_clock(false)
	editor_clear_prepared()
	if !playing {
		preview_audio_stop()
		diag_log("editor_pause done (not playing)")
		return
	}
	diag_mark_stage(.Pause_Sync)
	editor_sync_playhead()
	diag_mark_stage(.Pause_Audio)
	diag_log("editor_pause stopping audio at %.3f", editor.playhead)
	preview_audio_stop()
	diag_log("editor_pause audio stopped")
	editor.audio_run_end = 0
	diag_mark_stage(.Pause_Player)
	player_pause()
	diag_log("editor_pause player paused")
	editor_update_play_button()
	editor_update_labels()
	editor_invalidate_timeline()
	diag_log("editor_pause done")
}

editor_toggle_play :: proc() {
	diag_mark_ui()
	diag_mark_stage(.Toggle_Play)
	diag_log("editor_toggle_play playing=%v scrubbing=%v", editor.transport.playing, editor.scrubbing)
	if len(editor.timeline.clips) == 0 {
		diag_log("editor_toggle_play: empty timeline")
		return
	}
	if editor.scrubbing {
		diag_log("editor_toggle_play: ending scrub")
		editor_end_scrub()
		return
	}
	if editor.transport.playing {
		editor_pause()
	} else {
		editor_play_from(editor.playhead, true)
	}
}

editor_fit :: proc() {
	view := editor_state.fit(editor_duration())
	editor.view_start = view.start
	editor.view_seconds = view.seconds
	editor.did_fit = true
	editor_invalidate_timeline()
}

editor_zoom :: proc(anchor_x: f32, factor: f64) {
	if editor.timeline_node == nil || editor.view_seconds <= 0 {
		return
	}
	width := timeline_node_width()
	if width <= 0 {
		return
	}

	view := editor_state.zoom(editor_view(), anchor_x, width, factor, editor_duration())
	editor.view_start = view.start
	editor.view_seconds = view.seconds
	editor_invalidate_timeline()
}

editor_zoom_center :: proc(factor: f64) {
	if editor.timeline_node == nil {
		return
	}
	editor_zoom(timeline_node_width() * 0.5, factor)
}

editor_history_clamp :: proc() {
	editor.selected = clamp(editor.selected, -1, len(editor.timeline.clips) - 1)
	editor.active_clip = clamp(editor.active_clip, 0, len(editor.timeline.clips) - 1)
	editor.playhead = clamp(editor.playhead, 0, editor_duration())
}

editor_push_undo :: proc() {
	history.record(&editor.undo, &editor.redo, &editor.timeline)
}

editor_commit_edit :: proc() {
	model.timeline_clamp(&editor.timeline)
	if len(editor.timeline.clips) == 0 {
		editor.selected = -1
		editor.active_clip = -1
		editor.playhead = 0
		editor_state.transport_stop(&editor.transport)
		player_hold_clock(false)
		preview_audio_stop()
		player_pause()
		editor_update_play_button()
		editor_update_labels()
		editor_invalidate_timeline()
		return
	}
	editor.selected = clamp(editor.selected, 0, len(editor.timeline.clips) - 1)
	editor.active_clip = clamp(editor.active_clip, 0, len(editor.timeline.clips) - 1)
	editor.playhead = clamp(editor.playhead, 0, editor_duration())
	editor.dirty = true
	editor.last_edit = time.now()
	if editor.did_fit {
		editor_invalidate_timeline()
	}
}

editor_split_at_playhead :: proc() {
	if len(editor.timeline.clips) == 0 {
		return
	}
	if editor.transport.playing {
		editor_pause()
	}
	editor_push_undo()
	new_index, ok := model.timeline_split(&editor.timeline, editor.playhead)
	if !ok {
		history.stack_drop(&editor.undo)
		set_status("Split needs the playhead inside a clip")
		return
	}
	editor.selected = new_index
	editor.active_clip = new_index
	editor_commit_edit()
	editor_show_time(editor.playhead, true)
	split_buf: [32]u8
	set_status("Split at %s", time_short(editor.playhead, split_buf[:]))
	editor_invalidate_timeline()
}

editor_delete_selected :: proc() {
	if editor.selected < 0 || editor.selected >= len(editor.timeline.clips) {
		set_status("Select a clip to delete")
		return
	}
	if len(editor.timeline.clips) <= 1 {
		set_status("Keep at least one clip")
		return
	}
	if editor.transport.playing {
		editor_pause()
	}
	editor_push_undo()
	if !model.timeline_delete(&editor.timeline, editor.selected) {
		history.stack_drop(&editor.undo)
		return
	}
	editor.active_clip = clamp(editor.selected, 0, len(editor.timeline.clips) - 1)
	editor.selected = editor.active_clip
	editor.playhead = min(editor.playhead, editor_duration())
	editor_commit_edit()
	editor_show_time(editor.playhead, true)
	set_status("Clip deleted")
	editor_invalidate_timeline()
}

editor_undo :: proc() {
	if len(editor.undo.items) == 0 {
		set_status("Nothing to undo")
		return
	}
	if editor.transport.playing {
		editor_pause()
	}
	if !history.undo(&editor.undo, &editor.redo, &editor.timeline) {
		set_status("Nothing to undo")
		return
	}
	editor_history_clamp()
	editor.dirty = true
	editor.last_edit = time.now()
	editor_show_time(editor.playhead, true)
	set_status("Undo")
	editor_invalidate_timeline()
}

editor_redo :: proc() {
	if len(editor.redo.items) == 0 {
		set_status("Nothing to redo")
		return
	}
	if editor.transport.playing {
		editor_pause()
	}
	if !history.redo(&editor.undo, &editor.redo, &editor.timeline) {
		set_status("Nothing to redo")
		return
	}
	editor_history_clamp()
	editor.dirty = true
	editor.last_edit = time.now()
	editor_show_time(editor.playhead, true)
	set_status("Redo")
	editor_invalidate_timeline()
}

editor_begin_trim :: proc(index: int, begin: bool, x: f32) {
	if index < 0 || index >= len(editor.timeline.clips) {
		return
	}
	if editor.transport.playing {
		editor_pause()
	}
	width := timeline_node_width()
	editor.trim = editor_state.trim_begin(index, begin, timeline_time_at(x, width), editor.timeline.clips[index])
	editor.selected = index
	editor_push_undo()
	editor.last_thumb = -1
	editor.scrub_ib = nil
	editor.scrub_release = false
	decode_release_frame()
}

editor_drag_trim :: proc(x: f32) {
	if editor.timeline_node == nil {
		return
	}
	width := timeline_node_width()
	update := editor_state.trim_update(&editor.trim, &editor.timeline, timeline_time_at(x, width))
	if !update.changed {
		return
	}
	editor.playhead = update.playhead
	editor.active_clip = editor.trim.clip
	editor.scrub_time = update.source_time
	editor_set_active_source(editor.timeline.clips[editor.trim.clip].source)

	set := editor_active_thumbs()
	if set != nil && thumbs.thumbs_ready(set) {
		if !editor.scrub_shown {
			editor_show_scrub()
		}
		editor_refresh_thumb(update.source_time)
	} else if editor.video != nil {
		if editor.scrub_shown {
			editor_show_video()
		}
		if time.since(editor.last_seek) > 100 * time.Millisecond {
			src := &editor.timeline.sources[editor.timeline.clips[editor.trim.clip].source]
			player_show(src.path, update.source_time, src.width, src.height)
			editor.last_seek = time.now()
		}
	}
	editor_update_labels()
	editor_invalidate_timeline()
}

editor_end_trim :: proc() {
	switch editor_state.trim_end(&editor.trim) {
	case .None:
		return
	case .Cancel:
		history.stack_drop(&editor.undo)
		editor_show_video()
	case .Commit:
		editor_show_video()
		editor_commit_edit()
		editor_show_time(editor.playhead, true)
		set_status("Trimmed clip")
	}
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
	editor.timeline_draw_w = w
	bui.BUI_raster_round_rect(r, x, y, w, h, 4, &background[0])

	duration := editor_duration()
	if len(editor.timeline.clips) == 0 || duration <= 0 {
		message := "No recording loaded — record a clip or open one"
		if len(editor.timeline.clips) > 0 {
			message = "Loading recording…"
		}
		size := f32(11)
		text_w := f32(len(message)) * size * 0.6
		draw_text(r, x + (w - text_w) * 0.5, y + h * 0.5 + 4, message, size, text_color)
		return
	}

	inset := editor_state.TIMELINE_INSET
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

	bar_y := y + TIMELINE_TRACK_TOP
	bar_h := f32(TIMELINE_TRACK_HEIGHT)
	for clip, index in editor.timeline.clips {
		start := model.timeline_clip_start(&editor.timeline, index)
		end := start + model.clip_duration(clip)
		if end < editor.view_start || start > view_end {
			continue
		}
		x0 := track_x + timeline_x_at(start, track_w)
		x1 := track_x + timeline_x_at(end, track_w)
		if x1 - x0 < 1 {
			x1 = x0 + 1
		}
		selected := index == editor.selected
		bar_color := theme_rgba("selection", selected ? 0.82 : 0.55)
		if selected {
			accent_bar := accent
			bui.BUI_raster_round_rect(r, x0 - 2, bar_y - 2, x1 - x0 + 4, bar_h + 4, 4, &accent_bar[0])
			bar_color = theme_rgba("selection", 0.9)
		}
		bui.BUI_raster_round_rect(r, x0, bar_y, x1 - x0, bar_h, 3, &bar_color[0])
		if x1 - x0 > 56 {
			draw_text(r, x0 + 6, bar_y + bar_h * 0.68, editor_clip_name(index), 10, theme_rgba("text"))
			speed := model.clip_speed(clip)
			if speed != 1 && x1 - x0 > 110 {
				speed_buf: [16]u8
				speed_label := fmt.bprintf(speed_buf[:], "%.2fx", speed)
				draw_text(r, x1 - 42, bar_y + bar_h * 0.68, speed_label, 9, theme_rgba("text", 0.65))
			}
		}
		if selected {
			handle := accent
			bui.BUI_raster_line(r, x0 + 2, bar_y + 3, x0 + 2, bar_y + bar_h - 3, 3, &handle[0])
			bui.BUI_raster_line(r, x1 - 2, bar_y + 3, x1 - 2, bar_y + bar_h - 3, 3, &handle[0])
		}
	}

	current := editor_display_time()
	px := track_x + timeline_x_at(current, track_w)
	if px >= track_x - 1 && px <= track_x + track_w + 1 {
		bui.BUI_raster_line(r, px, y + 4, px, y + h - 4, 2, &accent[0])
	}
}

timeline_event :: proc "c" (_: rawptr, node: ^bui.BKNode, e: ^bui.BKCustomEvent) -> c.int {
	context = runtime.default_context()
	kind: editor_state.Input_Kind
	switch e.type {
	case bui.BK_CUSTOM_PRESS:
		kind = .Press
	case bui.BK_CUSTOM_MOTION:
		kind = .Motion
	case bui.BK_CUSTOM_RELEASE:
		kind = .Release
	case bui.BK_CUSTOM_WHEEL:
		kind = .Wheel
	case bui.BK_CUSTOM_KEY:
		kind = .Key
	case:
		return 0
	}

	mods: editor_state.Input_Mods
	if (e.mods & bui.BK_CTRL) != 0 {
		mods += {.Ctrl}
	}
	if (e.mods & bui.BK_SHIFT) != 0 {
		mods += {.Shift}
	}
	key := ""
	if e.keysym != nil {
		key = string(e.keysym)
	}
	drag := editor_state.Drag_Mode.None
	if editor.drag_mode == .Scrub {
		drag = .Scrub
	} else if editor.trim.mode != .None {
		drag = .Trim
	}

	action := editor_state.timeline_action(
		&editor.timeline,
		editor_view(),
		drag,
		{
			kind = kind,
			x = e.x,
			button = int(e.button),
			wheel = e.wheel_y,
			key = key,
			mods = mods,
		},
		timeline_node_width(),
	)

	switch action.kind {
	case .Begin_Trim:
		editor.selected = action.index
		editor_begin_trim(action.index, action.edge == -1, action.x)
	case .Begin_Scrub:
		editor.selected = action.index
		editor.drag_mode = .Scrub
		editor_begin_scrub(action.x)
	case .Scrub_To:
		editor_scrub_to(action.x)
	case .End_Scrub:
		editor.drag_mode = .None
		editor_end_scrub()
	case .Trim_To:
		editor_drag_trim(action.x)
	case .End_Trim:
		editor_end_trim()
	case .Hover_Edge:
		bui.BK_custom_set_cursor(node, action.edge != 0 ? bui.BK_CURSOR_EW : bui.BK_CURSOR_DEFAULT)
	case .Zoom:
		editor_zoom(action.x, action.factor)
	case .Toggle_Play:
		editor_toggle_play()
	case .Delete_Selected:
		editor_delete_selected()
	case .Split:
		editor_split_at_playhead()
	case .Save:
		save_project()
	case .Export:
		export_timeline()
	case .Open:
		open_recording()
	case .Undo:
		editor_undo()
	case .Redo:
		editor_redo()
	case .Deselect:
		editor.selected = -1
		editor_refresh_speed()
		editor_invalidate_timeline()
	case .Home:
		editor_pause()
		editor_show_time(0, true)
	case .End:
		editor_pause()
		editor_show_time(editor_duration(), true)
	case .Step_Backward, .Step_Forward:
		editor_pause()
		editor_show_time(clamp(editor.playhead + action.step, 0, editor_duration()), true)
	case .None:
	}
	return action.handled ? 1 : 0
}

editor_handoff_activate :: proc(data: rawptr, output: f64) -> bool {
	return preview_audio_activate_pending(output)
}

editor_handoff_stop :: proc(data: rawptr) {
	preview_audio_stop()
}

editor_handoff_anchor :: proc(data: rawptr, output: f64) {
	editor_state.transport_resume(&editor.transport, output, time.now())
	player_hold_clock(false)
}

editor_handoff_switch :: proc(
	data: rawptr,
	path: string,
	source_in: f64,
	speed: f64,
	width, height: int,
) -> bool {
	return player_switch(path, source_in, speed, width, height)
}

editor_handoff_restart :: proc(data: rawptr, output: f64) {
	editor_play_from(output, false)
}

editor_handoff :: proc() -> editor_state.Handoff {
	return {
		activate_audio = editor_handoff_activate,
		stop_audio = editor_handoff_stop,
		anchor_audio = editor_handoff_anchor,
		switch_reader = editor_handoff_switch,
		restart = editor_handoff_restart,
	}
}

editor_advance_playing :: proc() {
	diag_log("editor_advance_playing clip=%d", editor.active_clip)
	cut_timing_mark("editor.advance_playing clip=%d", editor.active_clip)
	next := editor.active_clip + 1
	staged_ready := false
	pending_ready := false
	if editor.prepared.valid && next < len(editor.timeline.clips) {
		next_clip := editor.timeline.clips[next]
		if next_clip.source >= 0 && next_clip.source < len(editor.timeline.sources) {
			source := &editor.timeline.sources[next_clip.source]
			staged_ready = player_staged_ready(source.path, next_clip.source_in)
			pending_ready = !editor.prepared.has_audio || preview_audio_pending_ready()
		}
	}
	cut_timing_mark(
		"editor.cut_check staged=%v pending=%v audio=%v prepared=%v",
		staged_ready,
		pending_ready,
		preview_audio_active(),
		editor.prepared.valid,
	)
	action := editor_state.cut_action(
		&editor.timeline,
		editor.active_clip,
		editor.audio_run_end,
		editor.prepared,
		preview_audio_active(),
		staged_ready,
		pending_ready,
	)
	switch action {
	case .Finish:
		editor_state.transport_stop(&editor.transport)
		player_hold_clock(false)
		editor.audio_run_end = 0
		editor_clear_prepared()
		preview_audio_stop()
		player_pause()
		editor.playhead = editor_duration()
		editor_update_play_button()
		editor_update_labels()
		editor_invalidate_timeline()
	case .Continue_Run:
		editor.active_clip = next
		editor.playhead = max(editor.playhead, model.timeline_clip_start(&editor.timeline, next))
		editor_update_labels()
		editor_invalidate_timeline()
	case .Use_Prepared:
		outcome := editor_state.activate_prepared(
			editor_handoff(),
			&editor.timeline,
			editor.active_clip,
			editor.prepared,
		)
		if outcome.kind == .Activated {
			editor.active_clip = outcome.clip
			editor.playhead = max(editor.playhead, outcome.start)
			editor.audio_run_end = outcome.end
			editor_state.transport_audio_began(&editor.transport)
			player_hold_clock(false)
			editor.prepared.valid = false
			cut_timing_mark("editor.switch clip=%d start=%.3f", outcome.clip, outcome.start)
			editor_update_labels()
			editor_invalidate_timeline()
			return
		}
	case .Restart:
		editor_play_from(model.timeline_clip_start(&editor.timeline, next), false)
	}
}

timeline_frame :: proc "c" (_: rawptr, node: ^bui.BKNode) {
	context = runtime.default_context()
	editor_frame_calls += 1
	if editor.transport.playing && editor_frame_calls % 60 == 0 {
		diag_log(
			"timeline_frame playhead=%.3f active=%d pending=%v audioActive=%v audio=%.3f buffered=%.3f eof=%v",
			editor.playhead,
			editor.active_clip,
			editor.transport.pending_audio_start,
			preview_audio_active(),
			preview_audio_position(),
			preview_audio_buffered_seconds(),
			preview_audio_eof(),
		)
	}

	if editor.waiting_duration && editor.active_source >= 0 && editor.active_source < len(editor.media) {
		media := editor.media[editor.active_source]
		if media != nil && media.video != nil {
			duration := bui.BK_video_duration(media.video)
			if duration > 0 {
				editor.timeline.sources[editor.active_source].duration = duration
				if len(editor.timeline.clips) == 1 {
					clip := &editor.timeline.clips[0]
					if clip.source == editor.active_source && clip.source_out <= 1.01 {
						clip.source_out = duration
					}
				}
				editor.waiting_duration = false
				model.timeline_clamp(&editor.timeline)
				editor_fit()
				editor_start_thumbs(editor.active_source)
				editor_show_time(editor.playhead, true)
			} else if bui.BK_video_state(media.video) == bui.BK_VIDEO_ERROR {
				editor.waiting_duration = false
				set_status("The preview could not open this video")
			}
		}
		if editor.waiting_duration {
			bui.BK_custom_request_frame(node, 100)
		}
	}

	if editor_settle_scrub_release(node) {
		return
	}

	if editor.transport.playing {
		if editor.video == nil || editor.active_clip < 0 || editor.active_clip >= len(editor.timeline.clips) {
			editor_pause()
			return
		}
		clip := editor.timeline.clips[editor.active_clip]
		clip_start := model.timeline_clip_start(&editor.timeline, editor.active_clip)
		clip_end := clip_start + model.clip_duration(clip)

		if player_error() {
			editor_pause()
			set_status("The preview player could not decode this source")
			return
		}
		editor_prepare_next()
		now := time.now()
		if editor.transport.pending_audio_start &&
		   editor_state.pending_audio_due(&editor.transport, {
			presented_valid = player_has_frame(),
			presented_pts   = player_presented_time(),
			target          = player_target(),
			buffered        = preview_audio_buffered_seconds(),
			elapsed         = editor_state.transport_elapsed(&editor.transport, now),
			eof             = preview_audio_eof(),
		   }) {
			editor_state.transport_audio_began(&editor.transport)
			player_hold_clock(false)
			if preview_audio_start_at(editor.playhead) {
				editor.playhead = clamp(editor.playhead, clip_start, clip_end)
			}
		}

		position := preview_audio_position()
		step := editor_state.playhead_step({
			audio_active   = preview_audio_active(),
			audio_position = position,
			audio_eof      = preview_audio_eof(),
			audio_buffered = preview_audio_buffered_seconds(),
			audio_starved  = preview_audio_starved_seconds(),
			since_restart  = editor_state.transport_since_restart(&editor.transport, now),
			pending_start  = editor.transport.pending_audio_start,
			clip_start     = clip_start,
			clip_end       = clip_end,
			play_anchor    = editor.transport.play_anchor_output,
			elapsed        = editor_state.transport_elapsed(&editor.transport, now),
			duration       = editor_duration(),
		})
		switch step.action {
		case .Hold:
		case .Advance:
			editor_advance_playing()
		case .Stop_Audio:
			preview_audio_stop()
		case .Follow_Audio:
			editor.playhead = step.playhead
			if step.restart_audio {
				editor_state.transport_mark_restart(&editor.transport, now)
				_ = editor_preview_audio(editor.playhead, true, true)
			}
		case .Follow_Wall:
			editor.playhead = step.playhead
		}

		if editor.transport.playing {
			bui.BK_custom_request_frame(node, 16)
			if time.since(editor.last_label) > 100 * time.Millisecond {
				editor_update_labels()
			}
		}
		return
	}

	if editor.scrubbing {
		clip_index, source_time := model.timeline_at(&editor.timeline, editor.scrub_time)
		if clip_index >= 0 && !editor_scrub_exact_current(source_time) {
			editor_state.scrub_reset_exact(&editor.scrub)
			if editor.active_source >= 0 && editor.active_source < len(editor.timeline.sources) {
				if frame_ib, frame_at, ok := decode_take_source(editor.active_source); ok {
					editor.scrub_ib = frame_ib
					editor.scrub_serial += 1
					if !editor.scrub_shown {
						editor_show_scrub()
					}
					if editor.scrub_frame != nil {
						bui.BK_node_invalidate(editor.scrub_frame)
					}
					editor_state.scrub_mark_exact(&editor.scrub, editor.active_source, frame_at)
				}
			}
		}
		bui.BK_custom_request_frame(node, 16)
	}
}

editor_load_recording :: proc(path: string, name: string = "") {
	editor_unload()
	duration, width, height, fps, has_audio, probe_err := ffmpeg.probe_media(path)
	if probe_err != "" {
		duration = 0
		width = 0
		height = 0
		fps = 0
		has_audio = false
	}
	source_index := model.timeline_add_source(
		&editor.timeline,
		path,
		duration,
		f64(width),
		f64(height),
		fps,
		has_audio,
	)
	editor_media_load(source_index)
	if source_index >= 0 && source_index < len(editor.timeline.sources) {
		source := &editor.timeline.sources[source_index]
		editor.waiting_duration = source.duration <= 0
		duration := source.duration
		if duration <= 0 {
			duration = 1
		}
		_ = model.timeline_add_clip(&editor.timeline, source_index, 0, duration, 1)
	}

	editor.project_name = strings.clone(name)
	if editor.project_name == "" {
		base := filepath.base(path)
		stem := strings.trim_suffix(base, filepath.ext(base))
		editor.project_name = strings.clone(stem)
	}
	editor.project_path = ""
	editor.dirty = false
	editor.selected = 0
	editor.active_clip = 0
	editor.active_source = source_index
	editor.playhead = 0
	editor.preview_media = -1
	editor.did_fit = false
	editor.last_label = {}
	editor.last_seek = {}
	editor.last_thumb = -1
	editor.active_clip = 0

	editor_set_active_source(source_index)
	editor_show_time(0, true)
	editor_fit()
	editor_start_thumbs(source_index)
	editor_update_play_button()
	editor_update_labels()
	editor_invalidate_timeline()
}

editor_load :: proc(path: string) {
	editor_load_recording(path)
}

editor_open_cap_project :: proc(path: string) {
	timeline, name, ok, err := cap_project.cap_project_load(path)
	if !ok {
		set_status("Open Cap project failed: %s", err)
		return
	}

	editor_unload()
	editor.timeline = timeline
	editor.project_name = name
	editor.project_path = ""
	editor.dirty = false
	editor.selected = 0
	editor.active_clip = 0
	editor.active_source = editor.timeline.clips[0].source
	editor.playhead = 0
	editor.preview_media = -1
	editor.did_fit = true
	editor.waiting_duration = editor.timeline.sources[editor.active_source].duration <= 0

	editor_media_load(editor.active_source)
	editor_set_active_source(editor.active_source)
	editor_fit()
	editor_show_time(0, true)
	editor_start_thumbs(editor.active_source)
	editor_update_play_button()
	editor_update_labels()
	editor_invalidate_timeline()
	set_status("Opened Cap project %s (Save will create a .capodin.json)", editor.project_name)
}

editor_open_capodin_project :: proc(path: string) {
	timeline, name, ok, err := model.project_load(path)
	if !ok {
		set_status("Open project failed: %s", err)
		return
	}
	editor_unload()
	editor.timeline = timeline
	for &source in editor.timeline.sources {
		if source.duration > 0 && source.width > 0 && source.height > 0 && source.fps > 0 {
			continue
		}
		duration, width, height, fps, has_audio, probe_err := ffmpeg.probe_media(source.path)
		if probe_err != "" {
			continue
		}
		if source.duration <= 0 {
			source.duration = duration
		}
		if source.width <= 0 || source.height <= 0 {
			source.width = width
			source.height = height
		}
		if source.fps <= 0 {
			source.fps = fps
		}
		source.has_audio = source.has_audio || has_audio
	}
	model.timeline_clamp(&editor.timeline)
	editor.project_name = name
	editor.project_path = strings.clone(path)
	editor.dirty = false
	editor.selected = 0
	editor.active_clip = 0
	editor.active_source = editor.timeline.clips[0].source
	editor.playhead = 0
	editor.preview_media = -1
	editor.did_fit = true
	editor.waiting_duration = editor.timeline.sources[editor.active_source].duration <= 0

	editor_media_load(editor.active_source)
	editor_set_active_source(editor.active_source)
	editor_fit()
	editor_show_time(0, true)
	editor_start_thumbs(editor.active_source)
	editor_update_play_button()
	editor_update_labels()
	editor_invalidate_timeline()
	set_status("Opened project %s", editor.project_name)
}

editor_open_project :: proc(path: string) {
	if cap_project.cap_project_detect(path) {
		editor_open_cap_project(path)
	} else {
		editor_open_capodin_project(path)
	}
}

editor_save_project :: proc(path: string, quiet := false) -> bool {
	if path == "" {
		if !quiet {
			set_status("Choose where to save the project")
		}
		return false
	}
	ok, err := model.project_save(path, &editor.timeline, editor.project_name)
	if !ok {
		set_status("Save project failed: %s", err)
		return false
	}
	saved := strings.clone(path)
	if editor.project_path != "" {
		delete(editor.project_path)
	}
	editor.project_path = saved
	editor.dirty = false
	if !quiet {
		set_status("Saved project %s", string(filepath.base(path)))
	}
	return true
}

editor_autosave_tick :: proc() {
	last_edit_ns := i64(0)
	if editor.last_edit._nsec != 0 {
		last_edit_ns = time.time_to_unix_nano(editor.last_edit)
	}
	if !job.autosave_due(
		last_edit_ns,
		time.time_to_unix_nano(time.now()),
		editor.dirty,
		false,
		editor.project_path != "",
	) {
		return
	}
	if !editor_save_project(editor.project_path, true) {
		editor.last_edit = time.now()
	}
}

editor_save_cap :: proc(directory: string) -> bool {
	if directory == "" {
		set_status("Choose a folder for the Cap project")
		return false
	}
	name := cap_project.cap_project_sanitize_name(editor.project_name)
	defer delete(name)
	buf: [512]u8
	folder := fmt.bprintf(buf[:len(buf) - 1], "%s.cap", name)
	path := filepath.join([]string{directory, folder}, context.temp_allocator) or_else ""
	if path == "" {
		set_status("Save Cap failed: could not resolve the project path")
		return false
	}
	ok, err := cap_project.cap_project_write(path, &editor.timeline, name)
	if !ok {
		set_status("Save Cap failed: %s", err)
		return false
	}
	set_status("Saved Cap project %s", name)
	return true
}

editor_unload :: proc() {
	editor_clear_prepared()
	preview_audio_stop()
	player_clear()
	for media in editor.media {
		if media == nil {
			continue
		}
		thumbs.thumbs_stop(&media.filmstrip)
		if media.video != nil {
			bui.BK_video_free(media.video)
			media.video = nil
		}
		if media.video_src != nil {
			delete(media.video_src)
		}
		free(media)
	}
	delete(editor.media)
	editor.media = nil

	history.stack_clear(&editor.undo)
	history.stack_clear(&editor.redo)

	model.timeline_clear(&editor.timeline)
	if editor.project_path != "" {
		delete(editor.project_path)
		editor.project_path = ""
	}
	if editor.project_name != "" {
		delete(editor.project_name)
		editor.project_name = ""
	}

	if editor.preview != nil {
		bui.BK_node_set_video(editor.preview, nil, 0)
	}
	if editor.scrub_image != nil {
		bui.BK_node_set_image_source(editor.scrub_image, nil, bui.BK_FIT_CONTAIN)
	}
	editor.video = nil
	editor.preview_media = -1
	editor.active_source = -1
	editor.active_clip = -1
	editor.selected = -1
	editor_state.transport_stop(&editor.transport)
	player_hold_clock(false)
	preview_audio_stop()
	editor.scrub = {}
	editor.drag_mode = .None
	editor.trim = {}
	editor.playhead = 0
	editor.view_start = 0
	editor.view_seconds = 1
	editor.timeline_draw_w = 0
	editor.dirty = false
	editor.waiting_duration = false
	editor.did_fit = false
	editor.last_thumb = -1
	editor.scrub_ib = nil
	decode_release_frame()
	if editor.scrub_image != nil {
		bui.BK_node_set_imbuf(editor.scrub_image, nil)
	}
	decode_invalidate(-1)
	editor_show_video()
	editor_update_play_button()
	editor_update_labels()
	editor_invalidate_timeline()
}

timeline_grip_press :: proc(node: ^bui.BKNode, e: ^bui.BKCustomEvent) {
	rect: [4]c.int
	bui.BK_node_rect(node, &rect[0])
	editor.grip_dragging = true
	editor.grip_press_y = f32(rect[1]) + e.y
	editor.grip_start_height = editor.timeline_height
	editor.grip_max_height = editor.timeline_height
	if editor.preview_frame != nil {
		bui.BK_node_rect(editor.preview_frame, &rect[0])
		spare := f64(rect[3] - PREVIEW_MIN_HEIGHT)
		if spare > 0 {
			editor.grip_max_height += spare
		}
	}
}

timeline_grip_motion :: proc(node: ^bui.BKNode, e: ^bui.BKCustomEvent) {
	rect: [4]c.int
	bui.BK_node_rect(node, &rect[0])
	y := f32(rect[1]) + e.y
	height := editor.grip_start_height - f64(y - editor.grip_press_y)
	if editor.timeline_node == nil {
		return
	}
	height = clamp(height, f64(TIMELINE_MIN_HEIGHT), max(editor.grip_max_height, f64(TIMELINE_MIN_HEIGHT)))
	if height != editor.timeline_height {
		editor.timeline_height = height
		_ = bui.BK_geom_set(editor.timeline_node, "reqheight", height)
	}
	bui.BK_node_invalidate(node)
}

timeline_grip_event :: proc "c" (_: rawptr, node: ^bui.BKNode, e: ^bui.BKCustomEvent) -> c.int {
	context = runtime.default_context()
	switch e.type {
	case bui.BK_CUSTOM_PRESS:
		if e.button != 1 {
			return 0
		}
		timeline_grip_press(node, e)
		bui.BK_node_invalidate(node)
		return 1
	case bui.BK_CUSTOM_MOTION:
		if editor.grip_dragging {
			timeline_grip_motion(node, e)
			return 1
		}
	case bui.BK_CUSTOM_RELEASE:
		if editor.grip_dragging {
			editor.grip_dragging = false
			bui.BK_node_invalidate(node)
			return 1
		}
	}
	return 0
}

timeline_grip_draw :: proc "c" (_: rawptr, node: ^bui.BKNode, r: ^bui.BuiRaster, _: [^]c.int) {
	context = runtime.default_context()
	rect: [4]c.int
	bui.BK_node_rect(node, &rect[0])
	w := f32(rect[2])
	h := f32(rect[3])
	if w <= 0 || h <= 0 {
		return
	}
	pill_w := min(w * 0.15, 48)
	pill_h := min(h * 0.35, 4)
	color := theme_rgba("text", editor.grip_dragging ? 0.8 : 0.32)
	bui.BUI_raster_round_rect(
		r,
		f32(rect[0]) + (w - pill_w) * 0.5,
		f32(rect[1]) + (h - pill_h) * 0.5,
		pill_w,
		pill_h,
		pill_h * 0.5,
		&color[0],
	)
}

editor_build_grip :: proc() -> ^bui.BKNode {
	grip := bui.node("custom")
	bui.BK_geom_set(grip, "reqheight", TIMELINE_GRIP_HEIGHT)
	timeline_grip_class = bui.BKCustomClass {
		event     = timeline_grip_event,
		draw      = timeline_grip_draw,
		natural_w = 0,
		natural_h = TIMELINE_GRIP_HEIGHT,
	}
	_ = bui.BK_custom_set(grip, &timeline_grip_class, nil)
	bui.BK_custom_set_cursor(grip, bui.BK_CURSOR_NS)
	return grip
}

editor_init :: proc() {
	editor.undo = history.stack_init()
	editor.redo = history.stack_init()
	editor.timeline_height = TIMELINE_DEFAULT_HEIGHT
	timeline_class = bui.BKCustomClass {
		event     = timeline_event,
		frame     = timeline_frame,
		draw      = timeline_draw,
		natural_w = 0,
		natural_h = TIMELINE_DEFAULT_HEIGHT,
	}
	if editor.scrub_image != nil {
		bui.BK_geom_set_manager(editor.scrub_image, bui.BK_GEOM_NONE)
		bui.BK_node_set_image_source(editor.scrub_image, nil, bui.BK_FIT_CONTAIN)
	}
	if editor.scrub_frame != nil {
		bui.BK_geom_set_manager(editor.scrub_frame, bui.BK_GEOM_NONE)
	}
	if editor.timeline_node != nil {
		_ = bui.BK_custom_set(editor.timeline_node, &timeline_class, nil)
		bui.BK_custom_set_cursor(editor.timeline_node, bui.BK_CURSOR_EW)
		_ = bui.BK_geom_set(editor.timeline_node, "reqheight", TIMELINE_DEFAULT_HEIGHT)
	}
	editor.last_thumb = -1
	editor_update_play_button()
	editor_update_labels()
}
