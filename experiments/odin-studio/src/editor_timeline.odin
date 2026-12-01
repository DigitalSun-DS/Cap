package main

import "core:c"
import "core:fmt"
import "core:math"
import "core:time"

import "base:runtime"

import "bui"
import "editor_core"
import "editor_state"
import "history"
import "model"
import "thumbs"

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
	header := editor_state.HEADER_WIDTH
	return editor_state.time_at(editor_view(), x - header, width - header)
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
	clips := editor_track_clips()
	if editor.selected >= 0 && editor.selected < len(clips) {
		index = speed_preset_index(model.clip_speed(clips[editor.selected]))
	}
	if int(bui.get_num(editor.speed_dropdown, "value")) != index {
		bui.set_num(editor.speed_dropdown, "value", f64(index))
	}
}

editor_set_speed :: proc(preset: int) {
	if !editor_edit_allowed() {
		editor_refresh_speed()
		return
	}
	editor_cancel_drag()
	index := clamp(preset, 0, len(editor_state.PRESETS) - 1)
	speed := editor_state.PRESETS[index]
	status := editor_core.speed_change(editor_track(), editor.selected, speed)
	switch status {
	case .No_Selection:
		editor_refresh_speed()
		set_status(editor_core.speed_message(status))
		return
	case .Unchanged:
		return
	case .Apply:
	}
	track := editor_track()
	clip := &track.clips[editor.selected]
	if editor.transport.playing {
		editor_pause()
	}
	editor_push_undo()
	clip.speed = speed
	history.clear_redo(&editor.redo)
	editor_commit_edit()
	editor_show_time(editor.playhead, true)
	editor_refresh_speed()
	editor_update_labels()
	set_status("Clip speed set to %s", SPEED_LABELS[index])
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
	editor_refresh_zoom_controls()
}

editor_invalidate_timeline :: proc() {
	if editor.timeline_node != nil {
		bui.BK_node_invalidate(editor.timeline_node)
		bui.BK_custom_request_frame(editor.timeline_node, 16)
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

	header := editor_state.HEADER_WIDTH
	view := editor_state.zoom(
		editor_view(),
		anchor_x - header,
		width - header,
		factor,
		editor_duration(),
	)
	editor.view_start = view.start
	editor.view_seconds = view.seconds
	editor_invalidate_timeline()
}

editor_zoom_center :: proc(factor: f64) {
	if editor.timeline_node == nil {
		return
	}
	width := timeline_node_width()
	header := editor_state.HEADER_WIDTH
	editor_zoom(header + (width - header) * 0.5, factor)
}

editor_history_clamp :: proc() {
	editor.track = editor_core.clamp_media_track(&editor.timeline, editor.track)
	editor.selected_track = editor_core.clamp_track_index(&editor.timeline, editor.selected_track)
	clamped := editor_core.history_clamp(
		editor_track(),
		editor.selected,
		editor.active_clip,
		editor.playhead,
		editor_duration(),
	)
	editor.selected = clamped.selected
	editor.active_clip = clamped.active_clip
	editor.playhead = clamped.playhead
	editor_clamp_zoom()
	editor_refresh_zoom_controls()
}

editor_push_undo :: proc() {
	history.push_undo(&editor.undo, &editor.timeline)
}

editor_commit_edit :: proc() {
	model.timeline_clamp(&editor.timeline)
	commit := editor_core.commit_edit(
		editor_track(),
		editor.selected,
		editor.active_clip,
		editor.playhead,
		editor_duration(),
	)
	editor.selected = commit.clamp.selected
	editor.active_clip = commit.clamp.active_clip
	editor.playhead = commit.clamp.playhead
	editor_clamp_zoom()
	editor_refresh_zoom_controls()
	if model.timeline_clip_count(&editor.timeline) == 0 {
		editor_state.transport_stop(&editor.transport)
		player_hold_clock(false)
		preview_audio_stop()
		player_pause()
		editor_update_play_button()
		editor_update_labels()
		editor_invalidate_timeline()
		return
	}
	editor.dirty = true
	editor.last_edit = time.now()
	if editor.did_fit {
		editor_invalidate_timeline()
	}
}

editor_split_at_playhead :: proc() {
	if !editor_edit_allowed() {
		return
	}
	editor_cancel_drag()
	guard := editor_core.split_guard(editor_track(), editor.playhead)
	if guard == .Empty {
		return
	}
	if editor.transport.playing {
		editor_pause()
	}
	editor_push_undo()
	if guard == .Outside {
		history.stack_drop(&editor.undo)
		set_status(editor_core.split_message(guard))
		return
	}
	new_index, ok := model.track_split(editor_track(), editor.playhead)
	if !ok {
		history.stack_drop(&editor.undo)
		set_status(editor_core.split_message(.Outside))
		return
	}
	editor.selected = new_index
	editor.active_clip = new_index
	history.clear_redo(&editor.redo)
	editor_commit_edit()
	editor_show_time(editor.playhead, true)
	split_buf: [32]u8
	set_status("Split at %s", time_short(editor.playhead, split_buf[:]))
	editor_invalidate_timeline()
}

editor_delete_selected :: proc() {
	if !editor_edit_allowed() {
		return
	}
	editor_cancel_drag()
	guard := editor_core.delete_guard(
		editor_clip_count(),
		model.timeline_clip_count(&editor.timeline),
		editor.selected,
	)
	if guard != .Deleted {
		set_status(editor_core.delete_message(guard))
		return
	}
	if editor.transport.playing {
		editor_pause()
	}
	editor_push_undo()
	if !model.track_delete(editor_track(), editor.selected) {
		history.stack_drop(&editor.undo)
		return
	}
	clamped := editor_core.delete_clamp(
		editor_clip_count(),
		editor.selected,
		editor.playhead,
		editor_duration(),
	)
	editor.active_clip = clamped.active_clip
	editor.selected = clamped.selected
	editor.playhead = clamped.playhead
	history.clear_redo(&editor.redo)
	editor_commit_edit()
	editor_show_time(editor.playhead, true)
	set_status(editor_core.delete_message(.Deleted))
	editor_invalidate_timeline()
}

editor_undo :: proc() {
	editor_cancel_drag()
	if editor_core.history_empty(len(editor.undo.items)) {
		set_status(editor_core.history_message(.Undo))
		return
	}
	if editor.transport.playing {
		editor_pause()
	}
	if !history.undo(&editor.undo, &editor.redo, &editor.timeline) {
		set_status(editor_core.history_message(.Undo))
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
	editor_cancel_drag()
	if editor_core.history_empty(len(editor.redo.items)) {
		set_status(editor_core.history_message(.Redo))
		return
	}
	if editor.transport.playing {
		editor_pause()
	}
	if !history.redo(&editor.undo, &editor.redo, &editor.timeline) {
		set_status(editor_core.history_message(.Redo))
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
	if index < 0 || index >= editor_clip_count() || !editor_edit_allowed() {
		return
	}
	editor_cancel_drag()
	if editor.transport.playing {
		editor_pause()
	}
	width := timeline_node_width()
	editor.trim = editor_state.trim_begin(index, begin, timeline_time_at(x, width), editor_track_clips()[index])
	editor.selected = index
	editor_push_undo()
	editor.last_thumb = -1
	editor.scrub_release = false
	editor_release_scrub_frame()
}

editor_drag_trim :: proc(x: f32) {
	if editor.timeline_node == nil {
		return
	}
	width := timeline_node_width()
	update := editor_state.trim_update(
		&editor.trim,
		editor_track(),
		editor.timeline.sources[:],
		timeline_time_at(x, width),
	)
	if !update.changed {
		return
	}
	editor.playhead = update.playhead
	editor.active_clip = editor.trim.clip
	editor.scrub_time = update.source_time
	clips := editor_track_clips()
	editor_set_active_source(clips[editor.trim.clip].source)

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
			src := &editor.timeline.sources[clips[editor.trim.clip].source]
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
		history.clear_redo(&editor.redo)
		editor_commit_edit()
		editor_show_time(editor.playhead, true)
		set_status(editor_core.TRIMMED_MESSAGE)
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

	if len(editor.timeline.tracks) == 0 || model.timeline_clip_count(&editor.timeline) == 0 {
		message := "No recording loaded — record a clip or open one"
		size := f32(11)
		text_w := f32(len(message)) * size * 0.6
		draw_text(r, x + (w - text_w) * 0.5, y + h * 0.5 + 4, message, size, text_color)
		return
	}

	layout := editor_layout_for_height(h)
	inset := editor_state.TIMELINE_INSET
	track_x := x + layout.header_width + inset
	track_w := w - layout.header_width - inset * 2
	if track_w <= 0 {
		return
	}
	view_end := editor.view_start + editor.view_seconds

	step := ruler_step(editor.view_seconds, track_w)
	first := math.ceil(editor.view_start / step) * step
	label_buf: [32]u8
	t := first
	for t <= view_end + 0.001 {
		tx := track_x + editor_state.x_at(editor_view(), t, track_w)
		bui.BUI_raster_line(r, tx, y + 6, tx, y + h - 6, 1, &line_color[0])
		draw_text(r, tx + 3, y + 16, ruler_label(t, step < 1.0, label_buf[:]), 10, text_color)
		t += step
	}

	editor_draw_zoom_lane(r, x, y, w, layout)

	for &track, index in editor.timeline.tracks {
		row_y := y + layout.row_top + f32(index) * layout.row_height
		if row_y >= y + h {
			break
		}
		row_h := min(layout.row_height - 1, y + h - row_y)
		if row_h <= 0 {
			break
		}
		editor_draw_track_header(r, x, row_y, row_h, layout, index)
		editor_draw_track_clips(r, x, row_y, w, row_h, layout, &track, index)
	}

	editor_draw_move_indicator(r, x, y, w, layout)

	current := editor_display_time()
	px := track_x + editor_state.x_at(editor_view(), current, track_w)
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
	switch editor.drag_mode {
	case .Scrub:
		drag = .Scrub
	case .Move:
		drag = .Move
	case .Track_Move:
		drag = .Track_Move
	case .Zoom:
		drag = .Zoom
	case .None:
	}
	if editor.trim.mode != .None {
		drag = .Trim
	}

	action := editor_state.timeline_action(
		&editor.timeline,
		editor_layout(),
		editor_view(),
		drag,
		{
			kind = kind,
			x = e.x,
			y = e.y,
			button = int(e.button),
			wheel = e.wheel_y,
			key = key,
			mods = mods,
		},
		timeline_node_width(),
	)

	return editor_execute_action(action, node) ? 1 : 0
}

editor_execute_action :: proc(action: editor_state.Action, node: ^bui.BKNode) -> bool {
	switch action.kind {
	case .Begin_Trim:
		editor_cancel_drag()
		track := model.timeline_track(&editor.timeline, action.track)
		if track == nil || track.kind != .Media {
			editor.selected_track = action.track
			break
		}
		if action.track != editor.track {
			editor_select_track(action.track)
		}
		editor.selected = action.index
		editor_begin_trim(action.index, action.edge == -1, action.x)
	case .Begin_Scrub:
		editor_cancel_drag()
		if action.track >= 0 && action.track != editor.track {
			editor_select_track(action.track)
		}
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
	case .Begin_Move:
		editor_begin_move(action)
	case .Move_To:
		editor_drag_move(action.x, action.y)
	case .End_Move:
		editor_end_move()
	case .Track_Move_To:
		editor_drag_track(action.y)
	case .End_Track_Move:
		editor_end_track_drag()
	case .Deselect_Zoom:
		editor.zoom_selected = -1
		editor_refresh_zoom_controls()
		editor_invalidate_timeline()
	case .Begin_Zoom:
		editor_begin_zoom(action.index, action.edge, action.time)
	case .Zoom_To:
		editor_drag_zoom(action.x)
	case .End_Zoom:
		editor_end_zoom()
	case .Select_Track:
		editor_cancel_drag()
		editor_select_track(action.track)
		editor_begin_track_drag(action.track, action.y)
	case .Toggle_Track_Mute:
		editor.selected_track = action.track
		editor_toggle_track_mute(action.track)
	case .Toggle_Track_Hidden:
		editor.selected_track = action.track
		editor_toggle_track_hidden(action.track)
	case .Toggle_Track_Locked:
		editor.selected_track = action.track
		editor_toggle_track_locked(action.track)
	case .Cycle_Track_Gain:
		editor.selected_track = action.track
		editor_cycle_track_gain(action.track)
	case .Hover_Edge:
		if node != nil {
			bui.BK_custom_set_cursor(node, action.edge != 0 ? bui.BK_CURSOR_EW : bui.BK_CURSOR_DEFAULT)
		}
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
		editor.zoom_selected = -1
		editor_refresh_speed()
		editor_refresh_zoom_controls()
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
	case .Pause:
		diag_log("hotkey pause")
		editor_pause()
	case .None:
	}
	return action.handled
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
