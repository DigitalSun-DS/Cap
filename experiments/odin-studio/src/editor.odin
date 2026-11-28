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
import "export"

Drag_Mode :: enum {
	None,
	Scrub,
	Trim_Start,
	Trim_End,
}

Media :: struct {
	video:          ^bui.BKVideo,
	video_src:      []u8,
	thumbs:         Thumb_Set,
	thumbs_started: bool,
	loaded:         bool,
	failed:         bool,
}

Editor_Snapshot :: struct {
	clips: []Timeline_Clip,
}

Editor :: struct {
	timeline:       Timeline,
	media:          [dynamic]^Media,
	selected:       int,
	active_clip:    int,
	active_source:  int,
	preview_media:  int,
	playhead:       f64,
	playing:        bool,
	audio_pending_start: bool,
	play_anchor_output: f64,
	audio_run_end:  f64,
	prepared_valid: bool,
	prepared_has_audio: bool,
	prepared_clip:  int,
	prepared_source: int,
	prepared_start: f64,
	prepared_end:   f64,
	play_started:   time.Time,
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
	drag_clip:      int,
	drag_anchor:    f64,
	drag_origin:    Timeline_Clip,
	drag_changed:   bool,
	drag_was_playing: bool,
	scrubbing:      bool,
	scrub_shown:    bool,
	scrub_time:     f64,
	scrub_exact:    bool,
	scrub_exact_time: f64,
	scrub_exact_source: int,
	scrub_release:  bool,
	scrub_release_at: time.Time,
	scrub_release_time: f64,
	last_label:     time.Time,
	last_timeline:  time.Time,
	last_seek:      time.Time,
	last_rate_sync: time.Time,
	last_video_seek: time.Time,
	last_audio_restart: time.Time,
	last_thumb:     int,
	undo:           [dynamic]Editor_Snapshot,
	redo:           [dynamic]Editor_Snapshot,
}

editor: Editor
editor_frame_calls: u64
timeline_class: bui.BKCustomClass
timeline_grip_class: bui.BKCustomClass
scrub_class: bui.BKCustomClass

MAX_UNDO :: 64
EDITOR_AUDIO_STARVE_SECONDS :: 0.15
EDITOR_CUT_PREPARE_LEAD :: 2.5
TIMELINE_MIN_HEIGHT :: 100
TIMELINE_DEFAULT_HEIGHT :: 120
TIMELINE_TRACK_TOP :: 55
TIMELINE_TRACK_HEIGHT :: 38
TIMELINE_GRIP_HEIGHT :: 12
PREVIEW_MIN_HEIGHT :: 160
SCRUB_MIN_WIDTH :: 320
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
TRIM_HANDLE_PIXELS :: f32(10)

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

editor_duration :: proc() -> f64 {
	return timeline_duration(&editor.timeline)
}

SPEED_PRESETS := [7]f64{0.25, 0.5, 1, 1.5, 2, 4, 8}
SPEED_LABELS := [7]cstring{"0.25×", "0.5×", "1×", "1.5×", "2×", "4×", "8×"}

speed_preset_index :: proc(speed: f64) -> int {
	best := 2
	best_delta := math.INF_F64
	for preset, i in SPEED_PRESETS {
		delta := abs(preset - speed)
		if delta < best_delta {
			best = i
			best_delta = delta
		}
	}
	return best
}

editor_refresh_speed :: proc() {
	if editor.speed_dropdown == nil {
		return
	}
	index := 2
	if editor.selected >= 0 && editor.selected < len(editor.timeline.clips) {
		index = speed_preset_index(clip_speed(editor.timeline.clips[editor.selected]))
	}
	if int(bui.get_num(editor.speed_dropdown, "value")) != index {
		bui.set_num(editor.speed_dropdown, "value", f64(index))
	}
}

editor_set_speed :: proc(preset: int) {
	index := clamp(preset, 0, len(SPEED_PRESETS) - 1)
	if editor.selected < 0 || editor.selected >= len(editor.timeline.clips) {
		editor_refresh_speed()
		set_status("Select a clip to change its speed")
		return
	}
	clip := &editor.timeline.clips[editor.selected]
	speed := SPEED_PRESETS[index]
	if abs(clip_speed(clip^) - speed) < 0.0001 {
		return
	}
	if editor.playing {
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

editor_clip_source :: proc(index: int) -> ^Timeline_Source {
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
	thumbs_start(&media.thumbs, source.path, source.duration)
}

editor_active_thumbs :: proc() -> ^Thumb_Set {
	if editor.active_source < 0 || editor.active_source >= len(editor.media) {
		return nil
	}
	media := editor.media[editor.active_source]
	if media == nil {
		return nil
	}
	return &media.thumbs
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
	editor.scrub_shown = false
	editor.scrub_exact = false
	editor.scrub_release = false
	editor.scrub_ib = nil
	if editor.scrub_image != nil {
		bui.BK_node_set_imbuf(editor.scrub_image, nil)
		bui.BK_geom_set_manager(editor.scrub_image, bui.BK_GEOM_NONE)
	}
	if editor.scrub_frame != nil {
		bui.BK_geom_set_manager(editor.scrub_frame, bui.BK_GEOM_NONE)
		bui.BK_node_invalidate(editor.scrub_frame)
	}
	decode_display(nil)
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
	editor.scrub_shown = true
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
	if !editor.scrub_exact || editor.active_source < 0 || editor.active_source >= len(editor.timeline.sources) {
		return false
	}
	if editor.scrub_exact_source != editor.active_source {
		return false
	}
	fps := f64(editor.timeline.sources[editor.active_source].fps)
	return scrub_frame_index(at, fps) == scrub_frame_index(editor.scrub_exact_time, fps)
}

editor_refresh_thumb :: proc(at: f64) {
	set := editor_active_thumbs()
	if set == nil || !thumbs_ready(set) || editor.scrub_image == nil {
		return
	}
	if editor_scrub_exact_current(at) {
		return
	}
	buf: [512]u8
	path, index := thumbs_path_at(set, at, buf[:])
	if path == nil || index == editor.last_thumb {
		return
	}
	editor.last_thumb = index
	bui.BK_node_set_image_source(editor.scrub_image, path, bui.BK_FIT_CONTAIN)
	decode_display(nil)
}

editor_scrub_width :: proc(src_w, src_h: int) -> int {
	width := preview_width_for(src_w, src_h)
	if editor.preview_frame != nil && src_w > 0 && src_h > 0 {
		rect: [4]c.int
		bui.BK_node_rect(editor.preview_frame, &rect[0])
		if rect[2] > 0 && rect[3] > 0 {
			contained := min(int(rect[2]), int(rect[3]) * src_w / src_h)
			width = clamp(contained, SCRUB_MIN_WIDTH, width)
		}
	}
	return max(width &~ 1, 2)
}

editor_request_scrub_frame :: proc() {
	clip_index, source_time := timeline_at(&editor.timeline, editor.scrub_time)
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
	if editor.playing {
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
	if editor.audio_pending_start {
		return
	}
	if preview_audio_active() {
		position := preview_audio_position()
		if position > 0 {
			lower := 0.0
			if editor.playing && editor.active_clip >= 0 &&
			   editor.active_clip < len(editor.timeline.clips) {
				lower = timeline_clip_start(&editor.timeline, editor.active_clip)
			}
			editor.playhead = clamp(position, lower, editor_duration())
			return
		}
	}
	if editor.playing {
		elapsed := time.duration_seconds(time.since(editor.play_started))
		editor.playhead = clamp(editor.play_anchor_output + elapsed, 0, editor_duration())
	}
}

editor_player_target :: proc(path: ^string, source_time: ^f64, speed: ^f64) -> bool {
	if !editor.playing || len(editor.timeline.clips) == 0 {
		return false
	}
	index, at := timeline_at(&editor.timeline, editor.playhead)
	if index < 0 {
		return false
	}
	clip := editor.timeline.clips[index]
	if clip.source < 0 || clip.source >= len(editor.timeline.sources) {
		return false
	}
	source := &editor.timeline.sources[clip.source]
	path^ = source.path
	source_time^ = at
	speed^ = clip_speed(clip)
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
		editor.scrub_exact = false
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
	clip_index, source_time = timeline_at(&editor.timeline, output)
	if clip_index < 0 {
		return -1, 0
	}
	clip := editor.timeline.clips[clip_index]
	editor_set_active_source(clip.source)
	editor.active_clip = clip_index
	editor.playhead = clamp(output, 0, editor_duration())
	editor.scrub_time = editor.playhead

	if exact && !editor.playing {
		if !editor.scrubbing && !hold_overlay {
			editor_show_video()
		}
		source := &editor.timeline.sources[clip.source]
		player_show(source.path, source_time, source.width, source.height)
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
	t := clamp(timeline_time_at(x, width), 0, editor_duration())
	clip_index, source_time := timeline_at(&editor.timeline, t)
	if clip_index < 0 {
		return
	}
	clip := editor.timeline.clips[clip_index]
	editor_set_active_source(clip.source)
	editor.active_clip = clip_index
	editor.playhead = t
	editor.scrub_time = t
	editor_request_scrub_frame()
	if !editor_scrub_exact_current(source_time) {
		editor.scrub_exact = false
	}

	editor_update_labels()
	editor_invalidate_timeline()
}

editor_begin_scrub :: proc(x: f32) {
	if len(editor.timeline.clips) == 0 {
		return
	}
	editor.scrubbing = true
	editor.drag_was_playing = editor.playing
	editor.scrub_exact = false
	editor.scrub_release = false
	if editor.playing {
		editor_sync_playhead()
		editor.playing = false
		editor.audio_pending_start = false
		editor_clear_prepared()
		preview_audio_stop()
		player_pause()
		editor_update_play_button()
	}
	editor.last_seek = {}
	editor.last_thumb = -1
	editor_scrub_to(x)
	set := editor_active_thumbs()
	if set != nil && thumbs_ready(set) {
		if !editor.scrub_shown {
			editor_show_scrub()
		}
		if clip_index, source_time := timeline_at(&editor.timeline, editor.scrub_time); clip_index >= 0 {
			editor_refresh_thumb(source_time)
		}
	}
}

editor_end_scrub :: proc() {
	if !editor.scrubbing {
		return
	}
	editor.scrubbing = false
	hold_overlay := editor.scrub_shown && !editor.drag_was_playing
	if hold_overlay {
		editor.scrub_release = true
		editor.scrub_release_at = time.now()
	}
	_, source_time := editor_show_time(editor.playhead, true, hold_overlay)
	if hold_overlay {
		editor.scrub_release_time = source_time
	}
	if editor.drag_was_playing {
		editor_play_from(editor.playhead, true)
	}
	editor.drag_was_playing = false
	editor_update_play_button()
}

editor_settle_scrub_release :: proc(node: ^bui.BKNode) -> bool {
	if !editor.scrub_release {
		return false
	}
	if editor.playing {
		editor_show_video()
		return false
	}
	fps := 30.0
	if editor.active_source >= 0 && editor.active_source < len(editor.timeline.sources) {
		fps = f64(editor.timeline.sources[editor.active_source].fps)
	}
	tolerance := max(1.0 / scrub_rate(fps), 0.01)
	arrived := player_has_frame() &&
		abs(player_presented_time() - editor.scrub_release_time) <= tolerance
	if arrived || player_error() || time.since(editor.scrub_release_at) > 250*time.Millisecond {
		editor_show_video()
		return false
	}
	bui.BK_custom_request_frame(node, 16)
	return true
}

editor_add_audio_track :: proc(
	tracks: ^[3]Preview_Audio_Track,
	count: int,
	track: Timeline_Audio_Track,
	display_path: string,
	source_time, source_out, speed: f64,
) -> int {
	if track.path == "" || track.duration <= 0 || track.gain <= 0 ||
	   track.path == display_path {
		return count
	}
	position := source_time + track.start
	delay := 0.0
	if position < 0 {
		delay = -position / speed
		position = 0
	}
	end := min(track.duration, source_out + track.start)
	if end <= position {
		return count
	}
	tracks[count] = Preview_Audio_Track {
		path  = track.path,
		start = position,
		span  = end - position,
		delay = delay,
		gain  = track.gain,
	}
	return count + 1
}

editor_audio_run_end :: proc(output: f64) -> f64 {
	index, _ := timeline_at(&editor.timeline, output)
	if index < 0 || index >= len(editor.timeline.clips) {
		return output
	}
	clip := editor.timeline.clips[index]
	speed := clip_speed(clip)
	end := timeline_clip_start(&editor.timeline, index) + clip_duration(clip)
	for next_index := index + 1; next_index < len(editor.timeline.clips); next_index += 1 {
		previous := editor.timeline.clips[next_index - 1]
		next := editor.timeline.clips[next_index]
		if next.source != previous.source ||
		   abs(clip_speed(next) - speed) > 0.0001 ||
		   abs(next.source_in - previous.source_out) > 0.0005 {
			break
		}
		end += clip_duration(next)
	}
	return end
}

editor_audio_tracks :: proc(
	output, run_end: f64,
	tracks: ^[3]Preview_Audio_Track,
) -> int {
	clip_index, source_time := timeline_at(&editor.timeline, output)
	if clip_index < 0 {
		return 0
	}
	clip := editor.timeline.clips[clip_index]
	if clip.source < 0 || clip.source >= len(editor.timeline.sources) {
		return 0
	}
	source := editor.timeline.sources[clip.source]
	speed := clip_speed(clip)
	source_end := clip.source_in +
		max(run_end - timeline_clip_start(&editor.timeline, clip_index), 0) * speed
	source_end = min(source_end, source.duration)
	count := 0
	if source.has_audio {
		tracks[count] = Preview_Audio_Track {
			path  = source.path,
			start = source_time,
			span  = max(source_end - source_time, 0),
			gain  = 1,
		}
		count += 1
	}
	count = editor_add_audio_track(tracks, count, source.mic, source.path, source_time, source_end, speed)
	count = editor_add_audio_track(tracks, count, source.system, source.path, source_time, source_end, speed)
	return count
}

editor_preview_audio :: proc(output: f64, wait: bool, start_audio := true) -> bool {
	run_end := editor_audio_run_end(output)
	tracks: [3]Preview_Audio_Track
	count := editor_audio_tracks(output, run_end, &tracks)
	if count == 0 {
		preview_audio_stop()
		return false
	}
	clip_index, _ := timeline_at(&editor.timeline, output)
	if clip_index < 0 {
		preview_audio_stop()
		return false
	}
	clip := editor.timeline.clips[clip_index]
	if !preview_audio_play(
		tracks[:count],
		clip_speed(clip),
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
	editor.prepared_valid = false
	editor.prepared_has_audio = false
	editor.prepared_clip = -1
	editor.prepared_source = -1
	editor.prepared_start = 0
	editor.prepared_end = 0
}

editor_prepare_next :: proc() {
	if !editor.playing || editor.prepared_valid || len(editor.timeline.clips) == 0 {
		return
	}
	output := editor.playhead
	run_end := editor_audio_run_end(output)
	if run_end <= output + 0.001 || run_end - output > EDITOR_CUT_PREPARE_LEAD {
		return
	}
	if run_end >= editor_duration() - 0.01 {
		return
	}
	next_index, _ := timeline_at(&editor.timeline, run_end + 0.0005)
	if next_index <= editor.active_clip || next_index >= len(editor.timeline.clips) {
		return
	}
	next_start := timeline_clip_start(&editor.timeline, next_index)
	if abs(next_start - run_end) > 0.01 {
		return
	}
	clip := editor.timeline.clips[next_index]
	if clip.source < 0 || clip.source >= len(editor.timeline.sources) {
		return
	}
	source := &editor.timeline.sources[clip.source]
	next_end := editor_audio_run_end(next_start)
	if next_end <= next_start + 0.001 {
		return
	}
	tracks: [3]Preview_Audio_Track
	count := editor_audio_tracks(next_start, next_end, &tracks)
	has_audio := count > 0
	arm_start := time.tick_now()
	cut_timing_mark(
		"editor.prepare output=%.3f audio=%.3f next=%.3f",
		output,
		preview_audio_position(),
		next_start,
	)
	if has_audio {
		_ = preview_audio_prepare(
			tracks[:count],
			clip_speed(clip),
			next_start,
			next_end - next_start,
		)
	}
	cut_timing_span("editor.prepare.audio", arm_start)
	stage_start := time.tick_now()
	player_stage(source.path, clip.source_in, source.width, source.height)
	cut_timing_span("editor.prepare.stage", stage_start)
	editor.prepared_valid = true
	editor.prepared_has_audio = has_audio
	editor.prepared_clip = next_index
	editor.prepared_source = clip.source
	editor.prepared_start = next_start
	editor.prepared_end = next_end
	cut_timing_mark(
		"editor.prepared clip=%d start=%.3f end=%.3f audio=%v",
		next_index,
		next_start,
		next_end,
		has_audio,
	)
}

editor_play_from :: proc(output: f64, wait_audio := false) {
	diag_mark_ui()
	diag_mark_stage(.Play_From)
	diag_log("editor_play_from output=%.3f wait=%v", output, wait_audio)
	editor_clear_prepared()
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
	clip_index, source_time := timeline_at(&editor.timeline, start)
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
	editor.playing = true
	editor.audio_run_end = 0
	editor.play_anchor_output = editor.playhead
	editor.play_started = time.now()
	editor.last_audio_restart = {}
	audio_start := time.tick_now()
	diag_mark_stage(.Play_From_Audio)
	audio_ready := editor_preview_audio(editor.playhead, wait_audio, false)
	cut_timing_span("editor.preview_audio", audio_start)
	diag_log(
		"editor_play_from audio ready=%v in %.1f ms",
		audio_ready,
		time.duration_milliseconds(time.tick_since(audio_start)),
	)
	source := &editor.timeline.sources[clip.source]
	player_start := time.tick_now()
	diag_mark_stage(.Play_From_Player)
	player_play(source.path, source_time, clip_speed(clip), source.width, source.height)
	cut_timing_span("editor.player_play", player_start)
	diag_log(
		"editor_play_from player in %.1f ms",
		time.duration_milliseconds(time.tick_since(player_start)),
	)
	editor.audio_pending_start = audio_ready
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
	diag_log("editor_pause entry playing=%v", editor.playing)
	editor.audio_pending_start = false
	editor_clear_prepared()
	if !editor.playing {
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
	editor.playing = false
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
	diag_log("editor_toggle_play playing=%v scrubbing=%v", editor.playing, editor.scrubbing)
	if len(editor.timeline.clips) == 0 {
		diag_log("editor_toggle_play: empty timeline")
		return
	}
	if editor.scrubbing {
		diag_log("editor_toggle_play: ending scrub")
		editor_end_scrub()
		return
	}
	if editor.playing {
		editor_pause()
	} else {
		editor_play_from(editor.playhead, true)
	}
}

editor_fit :: proc() {
	editor.view_start = 0
	editor.view_seconds = max(editor_duration(), 1)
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

	anchor_t := timeline_time_at(anchor_x, width)
	upper := max(editor_duration(), 1) * 4
	new_seconds := clamp(editor.view_seconds * factor, 0.25, upper)
	track_w := max(width - TIMELINE_INSET * 2, 1)
	anchor_ratio := clamp((anchor_x - TIMELINE_INSET) / track_w, 0, 1)
	editor.view_seconds = new_seconds
	editor.view_start = anchor_t - f64(anchor_ratio) * new_seconds
	if editor_duration() > 0 {
		max_start := max(editor_duration() - new_seconds, 0)
		editor.view_start = clamp(editor.view_start, 0, max_start)
	} else if editor.view_start < 0 {
		editor.view_start = 0
	}
	editor_invalidate_timeline()
}

editor_zoom_center :: proc(factor: f64) {
	if editor.timeline_node == nil {
		return
	}
	editor_zoom(timeline_node_width() * 0.5, factor)
}

editor_snapshot_take :: proc() -> Editor_Snapshot {
	snapshot := Editor_Snapshot {
		clips = make([]Timeline_Clip, len(editor.timeline.clips)),
	}
	for clip, i in editor.timeline.clips {
		snapshot.clips[i] = clip
		snapshot.clips[i].name = strings.clone(clip.name)
	}
	return snapshot
}

editor_snapshot_free :: proc(snapshot: ^Editor_Snapshot) {
	for clip in snapshot.clips {
		delete(clip.name)
	}
	delete(snapshot.clips)
	snapshot^ = {}
}

editor_snapshot_apply :: proc(snapshot: ^Editor_Snapshot) {
	for clip in editor.timeline.clips {
		delete(clip.name)
	}
	delete(editor.timeline.clips)
	editor.timeline.clips = nil
	for clip in snapshot.clips {
		append(&editor.timeline.clips, clip)
	}
	delete(snapshot.clips)
	snapshot.clips = nil
	editor.selected = clamp(editor.selected, -1, len(editor.timeline.clips) - 1)
	editor.active_clip = clamp(editor.active_clip, 0, len(editor.timeline.clips) - 1)
	editor.playhead = clamp(editor.playhead, 0, editor_duration())
}

editor_stack_push :: proc(stack: ^[dynamic]Editor_Snapshot, snapshot: Editor_Snapshot) {
	if len(stack) >= MAX_UNDO {
		editor_snapshot_free(&stack[0])
		for i in 0 ..< len(stack) - 1 {
			stack[i] = stack[i + 1]
		}
		pop(stack)
	}
	append(stack, snapshot)
}

editor_push_undo :: proc() {
	editor_stack_push(&editor.undo, editor_snapshot_take())
	for &snapshot in editor.redo {
		editor_snapshot_free(&snapshot)
	}
	clear(&editor.redo)
}

editor_commit_edit :: proc() {
	timeline_clamp(&editor.timeline)
	if len(editor.timeline.clips) == 0 {
		editor.selected = -1
		editor.active_clip = -1
		editor.playhead = 0
		editor.playing = false
		editor.audio_pending_start = false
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
	if editor.playing {
		editor_pause()
	}
	editor_push_undo()
	new_index, ok := timeline_split(&editor.timeline, editor.playhead)
	if !ok {
		editor_snapshot_free(&editor.undo[len(editor.undo) - 1])
		pop(&editor.undo)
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
	if editor.playing {
		editor_pause()
	}
	editor_push_undo()
	if !timeline_delete(&editor.timeline, editor.selected) {
		editor_snapshot_free(&editor.undo[len(editor.undo) - 1])
		pop(&editor.undo)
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
	if len(editor.undo) == 0 {
		set_status("Nothing to undo")
		return
	}
	if editor.playing {
		editor_pause()
	}
	editor_stack_push(&editor.redo, editor_snapshot_take())
	remove_last := len(editor.undo) - 1
	editor_snapshot_apply(&editor.undo[remove_last])
	editor_snapshot_free(&editor.undo[remove_last])
	pop(&editor.undo)
	editor.dirty = true
	editor.last_edit = time.now()
	editor_show_time(editor.playhead, true)
	set_status("Undo")
	editor_invalidate_timeline()
}

editor_redo :: proc() {
	if len(editor.redo) == 0 {
		set_status("Nothing to redo")
		return
	}
	if editor.playing {
		editor_pause()
	}
	editor_stack_push(&editor.undo, editor_snapshot_take())
	remove_last := len(editor.redo) - 1
	editor_snapshot_apply(&editor.redo[remove_last])
	editor_snapshot_free(&editor.redo[remove_last])
	pop(&editor.redo)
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
	if editor.playing {
		editor_pause()
	}
	width := timeline_node_width()
	editor.drag_mode = begin ? .Trim_Start : .Trim_End
	editor.drag_clip = index
	editor.drag_origin = editor.timeline.clips[index]
	editor.drag_anchor = timeline_time_at(x, width)
	editor.drag_changed = false
	editor.selected = index
	editor_push_undo()
	editor.last_thumb = -1
	editor.scrub_ib = nil
	editor.scrub_release = false
}

editor_drag_trim :: proc(x: f32) {
	if editor.drag_clip < 0 || editor.drag_clip >= len(editor.timeline.clips) || editor.timeline_node == nil {
		return
	}
	width := timeline_node_width()
	now := timeline_time_at(x, width)
	speed := clip_speed(editor.drag_origin)
	delta := (now - editor.drag_anchor) * speed
	clip := editor.timeline.clips[editor.drag_clip]
	source_time := clip.source_in
	if editor.drag_mode == .Trim_Start {
		new_in := editor.drag_origin.source_in + delta
		if !timeline_trim_start(&editor.timeline, editor.drag_clip, new_in) && !editor.drag_changed {
			return
		}
		source_time = editor.timeline.clips[editor.drag_clip].source_in
		editor.playhead = timeline_clip_start(&editor.timeline, editor.drag_clip)
	} else if editor.drag_mode == .Trim_End {
		new_out := editor.drag_origin.source_out + delta
		if !timeline_trim_end(&editor.timeline, editor.drag_clip, new_out) && !editor.drag_changed {
			return
		}
		source_time = editor.timeline.clips[editor.drag_clip].source_out
		editor.playhead = timeline_clip_end(&editor.timeline, editor.drag_clip)
	}
	editor.drag_changed = true
	editor.active_clip = editor.drag_clip
	editor.scrub_time = source_time
	editor_set_active_source(editor.timeline.clips[editor.drag_clip].source)

	set := editor_active_thumbs()
	if set != nil && thumbs_ready(set) {
		if !editor.scrub_shown {
			editor_show_scrub()
		}
		editor_refresh_thumb(source_time)
	} else if editor.video != nil {
		if editor.scrub_shown {
			editor_show_video()
		}
		if time.since(editor.last_seek) > 100 * time.Millisecond {
			src := &editor.timeline.sources[editor.timeline.clips[editor.drag_clip].source]
			player_show(src.path, source_time, src.width, src.height)
			editor.last_seek = time.now()
		}
	}
	editor_update_labels()
	editor_invalidate_timeline()
}

editor_end_trim :: proc() {
	if editor.drag_clip < 0 || editor.drag_clip >= len(editor.timeline.clips) {
		editor.drag_mode = .None
		return
	}
	if !editor.drag_changed {
		if len(editor.undo) > 0 {
			editor_snapshot_free(&editor.undo[len(editor.undo) - 1])
			pop(&editor.undo)
		}
		editor.drag_mode = .None
		editor.drag_clip = -1
		editor_show_video()
		return
	}
	editor.drag_mode = .None
	editor.drag_clip = -1
	editor_show_video()
	editor_commit_edit()
	editor_show_time(editor.playhead, true)
	set_status("Trimmed clip")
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

	bar_y := y + TIMELINE_TRACK_TOP
	bar_h := f32(TIMELINE_TRACK_HEIGHT)
	for clip, index in editor.timeline.clips {
		start := timeline_clip_start(&editor.timeline, index)
		end := start + clip_duration(clip)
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
			speed := clip_speed(clip)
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

timeline_hit :: proc(x: f32, width: f32) -> (index: int, edge: int) {
	track_w := width - TIMELINE_INSET * 2
	if track_w <= 0 {
		return -1, 0
	}
	for clip, i in editor.timeline.clips {
		start := timeline_clip_start(&editor.timeline, i)
		end := start + clip_duration(clip)
		x0 := timeline_x_at(start, track_w) + TIMELINE_INSET
		x1 := timeline_x_at(end, track_w) + TIMELINE_INSET
		if x < x0 - TRIM_HANDLE_PIXELS || x > x1 + TRIM_HANDLE_PIXELS {
			continue
		}
		if abs(x - x0) <= TRIM_HANDLE_PIXELS {
			return i, -1
		}
		if abs(x1 - x) <= TRIM_HANDLE_PIXELS {
			return i, 1
		}
		if x >= x0 && x <= x1 {
			return i, 0
		}
	}
	return -1, 0
}

timeline_event :: proc "c" (_: rawptr, node: ^bui.BKNode, e: ^bui.BKCustomEvent) -> c.int {
	context = runtime.default_context()
	switch e.type {
	case bui.BK_CUSTOM_PRESS:
		if e.button != 1 || len(editor.timeline.clips) == 0 {
			return 0
		}
		index, edge := timeline_hit(e.x, timeline_node_width())
		if index >= 0 {
			editor.selected = index
			if edge == -1 {
				editor_begin_trim(index, true, e.x)
				return 1
			}
			if edge == 1 {
				editor_begin_trim(index, false, e.x)
				return 1
			}
		} else {
			editor.selected = -1
		}
		editor.drag_mode = .Scrub
		editor_begin_scrub(e.x)
		return 1
	case bui.BK_CUSTOM_MOTION:
		if editor.drag_mode == .Scrub {
			editor_scrub_to(e.x)
			return 1
		}
		if editor.drag_mode == .Trim_Start || editor.drag_mode == .Trim_End {
			editor_drag_trim(e.x)
			return 1
		}
		_, edge := timeline_hit(e.x, timeline_node_width())
		bui.BK_custom_set_cursor(node, edge != 0 ? bui.BK_CURSOR_EW : bui.BK_CURSOR_DEFAULT)
	case bui.BK_CUSTOM_RELEASE:
		if editor.drag_mode == .Scrub {
			editor.drag_mode = .None
			editor_end_scrub()
			return 1
		}
		if editor.drag_mode == .Trim_Start || editor.drag_mode == .Trim_End {
			editor_end_trim()
			return 1
		}
	case bui.BK_CUSTOM_WHEEL:
		factor := math.pow(1.2, -f64(e.wheel_y))
		editor_zoom(e.x, factor)
		return 1
	case bui.BK_CUSTOM_KEY:
		if e.keysym == nil {
			return 0
		}
		key := string(e.keysym)
		ctrl := (e.mods & bui.BK_CTRL) != 0
		shift := (e.mods & bui.BK_SHIFT) != 0
		switch key {
		case "space":
			editor_toggle_play()
			return 1
		case "Delete", "BackSpace":
			editor_delete_selected()
			return 1
		case "s":
			if ctrl {
				save_project()
			} else {
				editor_split_at_playhead()
			}
			return 1
		case "e":
			if ctrl {
				export_timeline()
				return 1
			}
		case "o":
			if ctrl {
				open_recording()
				return 1
			}
		case "z":
			if ctrl {
				if shift {
					editor_redo()
				} else {
					editor_undo()
				}
				return 1
			}
		case "y":
			if ctrl {
				editor_redo()
				return 1
			}
		case "Escape":
			editor.selected = -1
			editor_refresh_speed()
			editor_invalidate_timeline()
			return 1
		case "Home":
			editor_pause()
			editor_show_time(0, true)
			return 1
		case "End":
			editor_pause()
			editor_show_time(editor_duration(), true)
			return 1
		case "Left", "Right":
			editor_pause()
			step := shift ? 1.0 : 1.0 / 30.0
			if key == "Left" {
				step = -step
			}
			editor_show_time(clamp(editor.playhead + step, 0, editor_duration()), true)
			return 1
		}
	case:
	}
	return 0
}

editor_advance_playing :: proc() {
	diag_log("editor_advance_playing clip=%d", editor.active_clip)
	cut_timing_mark("editor.advance_playing clip=%d", editor.active_clip)
	next := editor.active_clip + 1
	if next < len(editor.timeline.clips) {
		next_start := timeline_clip_start(&editor.timeline, next)
		clip := editor.timeline.clips[editor.active_clip]
		next_clip := editor.timeline.clips[next]
		if preview_audio_active() &&
		   editor.audio_run_end > next_start + 0.01 &&
		   next_clip.source == clip.source &&
		   abs(next_clip.source_in - clip.source_out) < 0.0005 &&
		   abs(clip_speed(next_clip) - clip_speed(clip)) < 0.0001 {
			editor.active_clip = next
			editor.playhead = max(editor.playhead, next_start)
			editor_update_labels()
			editor_invalidate_timeline()
			return
		}
		if editor.prepared_valid &&
		   editor.prepared_clip == next &&
		   abs(editor.prepared_start - next_start) < 0.01 &&
		   next_clip.source >= 0 && next_clip.source < len(editor.timeline.sources) {
			source := &editor.timeline.sources[next_clip.source]
			if player_staged_ready(source.path, next_clip.source_in) &&
			   (!editor.prepared_has_audio || preview_audio_pending_ready()) {
				audio_ok := true
				if editor.prepared_has_audio {
					audio_ok = preview_audio_activate_pending(next_start)
				} else {
					preview_audio_stop()
					editor.play_anchor_output = next_start
					editor.play_started = time.now()
				}
				if audio_ok && player_switch(
					source.path,
					next_clip.source_in,
					clip_speed(next_clip),
					source.width,
					source.height,
				) {
					editor.active_clip = next
					editor.playhead = max(editor.playhead, next_start)
					editor.audio_run_end = editor.prepared_end
					editor.audio_pending_start = false
					editor.prepared_valid = false
					cut_timing_mark("editor.switch clip=%d start=%.3f", next, next_start)
					editor_update_labels()
					editor_invalidate_timeline()
					return
				}
			}
		}
		editor_play_from(next_start, false)
		return
	}
	editor.playing = false
	editor.audio_pending_start = false
	editor.audio_run_end = 0
	editor_clear_prepared()
	preview_audio_stop()
	player_pause()
	editor.playhead = editor_duration()
	editor_update_play_button()
	editor_update_labels()
	editor_invalidate_timeline()
}

timeline_frame :: proc "c" (_: rawptr, node: ^bui.BKNode) {
	context = runtime.default_context()
	editor_frame_calls += 1
	if editor.playing && editor_frame_calls % 60 == 0 {
		diag_log(
			"timeline_frame playhead=%.3f active=%d pending=%v audioActive=%v audio=%.3f buffered=%.3f eof=%v",
			editor.playhead,
			editor.active_clip,
			editor.audio_pending_start,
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
				timeline_clamp(&editor.timeline)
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

	if editor.playing {
		if editor.video == nil || editor.active_clip < 0 || editor.active_clip >= len(editor.timeline.clips) {
			editor_pause()
			return
		}
		clip := editor.timeline.clips[editor.active_clip]
		clip_start := timeline_clip_start(&editor.timeline, editor.active_clip)
		clip_end := clip_start + clip_duration(clip)

		if player_error() {
			editor_pause()
			set_status("The preview player could not decode this source")
			return
		}
		editor_prepare_next()
		if editor.audio_pending_start && time.since(editor.play_started) > 500*time.Millisecond {
			editor.audio_pending_start = false
			if preview_audio_start_at(editor.playhead) {
				editor.playhead = clamp(editor.playhead, clip_start, clip_end)
			}
		}

		if preview_audio_active() && preview_audio_position() > 0 {
			position := preview_audio_position()
			audio_drained := preview_audio_eof() &&
				preview_audio_buffered_seconds() <= 0.01
			if audio_drained && position >= clip_end - 0.25 {
				editor_advance_playing()
			} else if audio_drained {
				preview_audio_stop()
			} else if position >= clip_end - 0.05 {
				editor_advance_playing()
			} else if !editor.audio_pending_start {
				editor.playhead = clamp(position, clip_start, clip_end)
				if preview_audio_starved_seconds() > EDITOR_AUDIO_STARVE_SECONDS &&
				   preview_audio_buffered_seconds() < 0.01 &&
				   time.since(editor.last_audio_restart) > time.Second {
					editor.last_audio_restart = time.now()
					_ = editor_preview_audio(editor.playhead, true, true)
				}
			}
		} else if !editor.audio_pending_start {
			elapsed := time.duration_seconds(time.since(editor.play_started))
			output := editor.play_anchor_output + elapsed
			if output >= clip_end - 0.004 {
				editor_advance_playing()
			} else {
				editor.playhead = clamp(output, 0, editor_duration())
			}
		}

		if editor.playing {
			bui.BK_custom_request_frame(node, 16)
			if time.since(editor.last_label) > 100 * time.Millisecond {
				editor_update_labels()
			}
		}
		return
	}

	if editor.scrubbing {
		clip_index, source_time := timeline_at(&editor.timeline, editor.scrub_time)
		if clip_index >= 0 && !editor_scrub_exact_current(source_time) {
			editor.scrub_exact = false
			if editor.active_source >= 0 && editor.active_source < len(editor.timeline.sources) {
				if frame_ib, frame_at, ok := decode_take_source(editor.active_source); ok {
					editor.scrub_ib = frame_ib
					editor.scrub_serial += 1
					decode_display(frame_ib)
					if !editor.scrub_shown {
						editor_show_scrub()
					}
					if editor.scrub_frame != nil {
						bui.BK_node_invalidate(editor.scrub_frame)
					}
					editor.scrub_exact = true
					editor.scrub_exact_source = editor.active_source
					editor.scrub_exact_time = frame_at
				}
			}
		}
		bui.BK_custom_request_frame(node, 16)
	}
}

editor_load_recording :: proc(path: string, name: string = "") {
	editor_unload()
	duration, width, height, fps, has_audio, probe_err := export.probe_media(path)
	if probe_err != "" {
		duration = 0
		width = 0
		height = 0
		fps = 0
		has_audio = false
	}
	source_index := timeline_add_source(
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
		_ = timeline_add_clip(&editor.timeline, source_index, 0, duration, 1)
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
	timeline, name, ok, err := cap_project_load(path)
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
	timeline, name, ok, err := project_load(path)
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
		duration, width, height, fps, has_audio, probe_err := export.probe_media(source.path)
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
	timeline_clamp(&editor.timeline)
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
	if cap_project_detect(path) {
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
	ok, err := project_save(path, &editor.timeline, editor.project_name)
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

AUTOSAVE_SECONDS :: 2.0

editor_autosave_tick :: proc() {
	if !editor.dirty || editor.project_path == "" || editor.last_edit._nsec == 0 {
		return
	}
	if time.duration_seconds(time.since(editor.last_edit)) < AUTOSAVE_SECONDS {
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
	name := cap_project_sanitize_name(editor.project_name)
	defer delete(name)
	buf: [512]u8
	folder := fmt.bprintf(buf[:len(buf) - 1], "%s.cap", name)
	path := filepath.join([]string{directory, folder}, context.temp_allocator) or_else ""
	if path == "" {
		set_status("Save Cap failed: could not resolve the project path")
		return false
	}
	ok, err := cap_project_write(path, &editor.timeline, name)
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
		thumbs_stop(&media.thumbs)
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

	for &snapshot in editor.undo {
		editor_snapshot_free(&snapshot)
	}
	for &snapshot in editor.redo {
		editor_snapshot_free(&snapshot)
	}
	delete(editor.undo)
	delete(editor.redo)
	editor.undo = nil
	editor.redo = nil

	timeline_clear(&editor.timeline)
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
	editor.playing = false
	editor.audio_pending_start = false
	preview_audio_stop()
	editor.scrubbing = false
	editor.drag_mode = .None
	editor.drag_clip = -1
	editor.playhead = 0
	editor.view_start = 0
	editor.view_seconds = 1
	editor.timeline_draw_w = 0
	editor.dirty = false
	editor.waiting_duration = false
	editor.did_fit = false
	editor.last_thumb = -1
	editor.scrub_exact = false
	editor.scrub_ib = nil
	if editor.scrub_image != nil {
		bui.BK_node_set_imbuf(editor.scrub_image, nil)
	}
	decode_display(nil)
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
