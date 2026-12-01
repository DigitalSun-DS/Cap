package main

import "core:c"
import "core:fmt"
import "core:time"

import "bui"
import "editor_core"
import "editor_state"
import "history"
import "model"

editor_layout_for_height :: proc(height: f32) -> editor_state.Layout {
	return editor_state.fit_layout(
		f32(TIMELINE_TRACK_TOP),
		height,
		len(editor.timeline.tracks),
	)
}

editor_layout :: proc() -> editor_state.Layout {
	height := f32(0)
	if editor.timeline_node != nil {
		rect: [4]c.int
		bui.BK_node_rect(editor.timeline_node, &rect[0])
		height = f32(rect[3])
	}
	return editor_layout_for_height(height)
}

editor_commit_track_change :: proc() {
	editor.dirty = true
	editor.last_edit = time.now()
	history.clear_redo(&editor.redo)
	editor_commit_edit()
	editor_invalidate_timeline()
}

editor_cancel_drag :: proc() {
	if editor.trim.mode != .None {
		track := editor_track()
		if editor.trim.changed && track != nil &&
		   editor.trim.clip >= 0 && editor.trim.clip < len(track.clips) {
			track.clips[editor.trim.clip] = editor.trim.origin
		}
		history.stack_drop(&editor.undo)
	}
	if editor.zoom_drag.active {
		if editor.zoom_drag.moved &&
		   editor.zoom_drag.index >= 0 &&
		   editor.zoom_drag.index < len(editor.timeline.zoom_regions) {
			if moved, reverted := model.timeline_zoom_set_span(
				&editor.timeline,
				editor.zoom_drag.index,
				editor.zoom_drag.origin_start,
				editor.zoom_drag.origin_end,
			); reverted {
				editor.zoom_selected = moved
				editor_zoom_changed()
			}
		}
		history.stack_drop(&editor.undo)
	}
	editor.trim = {}
	editor.move = {}
	editor.track_move = {}
	editor.zoom_drag = {}
	editor.drag_mode = .None
}

editor_edit_allowed :: proc() -> bool {
	track := editor_track()
	if track == nil {
		return false
	}
	if editor_core.track_edit_blocked(track) {
		set_status(editor_core.LOCKED_MESSAGE)
		return false
	}
	return true
}

editor_track_editable :: proc(index: int) -> bool {
	track := model.timeline_track(&editor.timeline, index)
	if track == nil {
		return false
	}
	if editor_core.track_edit_blocked(track) {
		set_status(editor_core.LOCKED_MESSAGE)
		return false
	}
	return true
}

editor_select_track :: proc(index: int) {
	track := model.timeline_track(&editor.timeline, index)
	if track == nil {
		return
	}
	editor.selected_track = index
	if track.kind != .Media {
		editor_invalidate_timeline()
		return
	}
	select, ok := editor_core.track_select(&editor.timeline, index, editor.playhead)
	if !ok {
		return
	}
	if editor.transport.playing {
		editor_pause()
	}
	editor.track = select.track
	editor.selected = select.selected
	editor.active_clip = select.active_clip
	editor.playhead = select.playhead
	clips := editor_track_clips()
	if select.active_clip >= 0 && select.active_clip < len(clips) {
		editor_set_active_source(clips[select.active_clip].source)
	}
	editor_show_time(editor.playhead, true)
	editor_refresh_speed()
	editor_update_labels()
	editor_invalidate_timeline()
}

editor_toggle_track_mute :: proc(index: int) {
	track := model.timeline_track(&editor.timeline, index)
	if track == nil || track.kind != .Audio {
		return
	}
	if editor.transport.playing {
		editor_pause()
	}
	editor_push_undo()
	track.muted = !track.muted
	editor_commit_track_change()
	set_status(track.muted ? "Track muted" : "Track unmuted")
}

editor_toggle_track_hidden :: proc(index: int) {
	track := model.timeline_track(&editor.timeline, index)
	if track == nil || track.kind != .Media {
		return
	}
	if editor.transport.playing {
		editor_pause()
	}
	editor_push_undo()
	track.hidden = !track.hidden
	editor_commit_track_change()
	if track.hidden && index == editor.track {
		if next := editor_core.first_visible_media_track(&editor.timeline, index); next >= 0 {
			editor_select_track(next)
		}
	} else {
		_, _ = editor_show_time(editor.playhead, true)
	}
	set_status(track.hidden ? "Track hidden" : "Track shown")
}

editor_toggle_track_locked :: proc(index: int) {
	track := model.timeline_track(&editor.timeline, index)
	if track == nil {
		return
	}
	editor_push_undo()
	track.locked = !track.locked
	editor_commit_track_change()
	set_status(track.locked ? "Track locked" : "Track unlocked")
}

editor_cycle_track_gain :: proc(index: int) {
	track := model.timeline_track(&editor.timeline, index)
	if track == nil || track.kind != .Audio {
		return
	}
	if editor.transport.playing {
		editor_pause()
	}
	editor_push_undo()
	track.gain = editor_core.next_gain(track.gain)
	editor_commit_track_change()
	set_status("Track gain %.2fx", track.gain)
}

editor_add_track :: proc(kind: model.Track_Kind) {
	status := editor_core.track_add_guard(&editor.timeline, kind)
	if status != .Ok {
		set_status(editor_core.track_add_message(status))
		return
	}
	editor_cancel_drag()
	if editor.transport.playing {
		editor_pause()
	}
	editor_push_undo()
	_ = model.timeline_add_track(&editor.timeline, kind)
	editor.selected_track = len(editor.timeline.tracks) - 1
	editor_commit_track_change()
	set_status("%s track added", model.track_kind_name(kind))
}

editor_remove_track :: proc(index: int) {
	status := editor_core.track_remove_guard(&editor.timeline, index)
	if status != .Ok {
		if message := editor_core.track_remove_message(status); message != "" {
			set_status(message)
		}
		return
	}
	editor_cancel_drag()
	if editor.transport.playing {
		editor_pause()
	}
	editor_push_undo()
	if !model.timeline_remove_track(&editor.timeline, index) {
		history.stack_drop(&editor.undo)
		return
	}
	editor.selected_track = editor_core.track_index_after_remove(
		&editor.timeline,
		index,
		editor.selected_track,
	)
	editor.track = editor_core.track_after_remove(&editor.timeline, index, editor.track)
	editor.selected = -1
	editor.active_clip = -1
	editor_commit_track_change()
	_, _ = editor_show_time(editor.playhead, true)
	set_status("Track removed")
}

editor_move_track :: proc(from, to: int) {
	status := editor_core.track_move_guard(&editor.timeline, from, to)
	if status != .Ok {
		if message := editor_core.track_move_message(status); message != "" {
			set_status(message)
		}
		return
	}
	editor_cancel_drag()
	if editor.transport.playing {
		editor_pause()
	}
	editor_push_undo()
	if !model.timeline_move_track(&editor.timeline, from, to) {
		history.stack_drop(&editor.undo)
		return
	}
	editor.track = editor_core.track_after_move(from, to, editor.track)
	editor.selected_track = editor_core.track_after_move(from, to, editor.selected_track)
	editor_commit_track_change()
	_, _ = editor_show_time(editor.playhead, true)
	set_status("Track moved")
}

editor_move_clip :: proc(from_track, from_clip, to_track, to_clip: int) -> bool {
	status := editor_core.clip_move_guard(&editor.timeline, from_track, from_clip, to_track, to_clip)
	if status != .Ok {
		if status != .Unchanged {
			if message := editor_core.clip_move_message(status); message != "" {
				set_status(message)
			}
		}
		return false
	}
	editor_cancel_drag()
	if editor.transport.playing {
		editor_pause()
	}
	editor_push_undo()
	if !model.timeline_move_clip(&editor.timeline, from_track, from_clip, to_track, to_clip) {
		history.stack_drop(&editor.undo)
		return false
	}
	editor.track = to_track
	editor.selected_track = to_track
	editor.selected = to_clip
	editor.active_clip = to_clip
	clips := editor_track_clips()
	if to_clip >= 0 && to_clip < len(clips) {
		editor_set_active_source(clips[to_clip].source)
	}
	editor_commit_track_change()
	_, _ = editor_show_time(model.track_clip_start(editor_track(), to_clip), true)
	set_status("Clip moved")
	return true
}

editor_begin_move :: proc(action: editor_state.Action) {
	editor_cancel_drag()
	track := model.timeline_track(&editor.timeline, action.track)
	if track == nil || track.kind != .Media {
		editor_select_track(action.track)
		return
	}
	if !editor_track_editable(action.track) {
		return
	}
	editor_select_track(action.track)
	editor.selected_track = action.track
	editor.selected = action.index
	editor.move = editor_state.move_begin(action.track, action.index, f64(action.x), action.time)
	editor.drag_mode = .Move
	editor_invalidate_timeline()
}

editor_drag_move :: proc(x, y: f32) {
	if !editor.move.active {
		return
	}
	changed := editor_state.move_update(
		&editor.move,
		&editor.timeline,
		editor_layout(),
		editor_view(),
		x,
		y,
		timeline_node_width(),
		editor.playhead,
	)
	if changed {
		editor_invalidate_timeline()
	}
}

editor_end_move :: proc() {
	result := editor.move
	outcome := editor_state.move_end(&editor.move)
	editor.drag_mode = .None
	switch outcome {
	case .None:
	case .Click:
		editor_pause()
		_, _ = editor_show_time(result.origin_time, true)
	case .Commit:
		to_track, to_clip := editor_state.move_destination(result)
		_ = editor_move_clip(result.track, result.clip, to_track, to_clip)
	}
	editor_invalidate_timeline()
}

editor_begin_track_drag :: proc(index: int, y: f32) {
	editor_cancel_drag()
	editor.track_move = editor_state.track_drag_begin(index, y)
	editor.drag_mode = .Track_Move
}

editor_drag_track :: proc(y: f32) {
	if !editor.track_move.active {
		return
	}
	if editor_state.track_drag_update(
		&editor.track_move,
		editor_layout(),
		y,
		len(editor.timeline.tracks),
	) {
		editor_invalidate_timeline()
	}
}

editor_end_track_drag :: proc() {
	result := editor.track_move
	outcome := editor_state.track_drag_end(&editor.track_move)
	editor.drag_mode = .None
	if outcome == .Commit {
		editor_move_track(result.from, result.target)
	}
	editor_invalidate_timeline()
}

editor_track_clip_name :: proc(track: ^model.Timeline_Track, index: int) -> string {
	if track == nil || index < 0 || index >= len(track.clips) {
		return "Clip"
	}
	clip := track.clips[index]
	if clip.name != "" {
		return clip.name
	}
	if clip.source >= 0 && clip.source < len(editor.timeline.sources) {
		return editor.timeline.sources[clip.source].name
	}
	return "Clip"
}

editor_text_to_width :: proc(text: string, width, size: f32) -> string {
	if width <= 0 || text == "" {
		return text
	}
	max_chars := int(width / max(size * 0.6, 1))
	if len(text) <= max_chars {
		return text
	}
	cut := max(max_chars, 0)
	for cut > 0 && (text[cut] & 0xC0) == 0x80 {
		cut -= 1
	}
	return text[:cut]
}

editor_draw_header_button :: proc(
	r: ^bui.BuiRaster,
	zone: editor_state.Header_Zone,
	x, y, h: f32,
	label: string,
	on: bool,
) {
	if zone.width <= 0 || label == "" {
		return
	}
	box_y := y + (h - editor_state.HEADER_BUTTON_HEIGHT) * 0.5
	background := theme_rgba("text", on ? 0.28 : 0.08)
	bui.BUI_raster_round_rect(r, x + zone.x, box_y, zone.width, editor_state.HEADER_BUTTON_HEIGHT, 3, &background[0])
	text := theme_rgba("text", on ? 0.95 : 0.5)
	draw_text(r, x + zone.x + 4, box_y + 11, label, 9, text)
}

editor_draw_track_header :: proc(
	r: ^bui.BuiRaster,
	x, y, h: f32,
	layout: editor_state.Layout,
	index: int,
) {
	track := model.timeline_track(&editor.timeline, index)
	if track == nil {
		return
	}
	active := index == editor.track
	selected := index == editor.selected_track
	background_alpha: f32 = active ? 0.10 : (selected ? 0.07 : 0.04)
	background := theme_rgba("text", background_alpha)
	bui.BUI_raster_round_rect(r, x + 1, y, layout.header_width - 2, h, 3, &background[0])
	if active {
		accent := theme_rgba("selection")
		bui.BUI_raster_round_rect(r, x + 1, y, 3, h, 1, &accent[0])
	}
	if editor.drag_mode == .Track_Move && editor.track_move.target == index {
		drag := theme_rgba("selection", 0.20)
		bui.BUI_raster_round_rect(r, x + 1, y, layout.header_width - 2, h, 3, &drag[0])
	}
	name_color := theme_rgba("text", track.hidden || track.muted ? 0.45 : 0.85)
	label_zone := editor_state.header_zone(.Label, track.kind, layout)
	draw_text(r, x + 8, y + h * 0.68, editor_text_to_width(track.name, label_zone.width - 12, 10), 10, name_color)
	switch track.kind {
	case .Media:
		editor_draw_header_button(
			r,
			editor_state.header_zone(.Hidden, track.kind, layout),
			x,
			y,
			h,
			"H",
			track.hidden,
		)
	case .Audio:
		gain_buf: [16]u8
		gain_label := fmt.bprintf(gain_buf[:], "%d%%", int(track.gain * 100 + 0.5))
		editor_draw_header_button(
			r,
			editor_state.header_zone(.Gain, track.kind, layout),
			x,
			y,
			h,
			gain_label,
			track.gain != 1,
		)
		editor_draw_header_button(
			r,
			editor_state.header_zone(.Mute, track.kind, layout),
			x,
			y,
			h,
			"M",
			track.muted,
		)
	}
	editor_draw_header_button(
		r,
		editor_state.header_zone(.Locked, track.kind, layout),
		x,
		y,
		h,
		"L",
		track.locked,
	)
}

editor_draw_track_clips :: proc(
	r: ^bui.BuiRaster,
	x, y, w, h: f32,
	layout: editor_state.Layout,
	track: ^model.Timeline_Track,
	index: int,
) {
	inset := editor_state.TIMELINE_INSET
	track_w := w - layout.header_width - inset * 2
	if track_w <= 0 {
		return
	}
	track_x := x + layout.header_width + inset
	bar_y := y + 2
	bar_h := max(h - 4, 1)
	view_end := editor.view_start + editor.view_seconds
	start := 0.0
	for clip, clip_index in track.clips {
		duration := model.clip_duration(clip)
		end := start + duration
		if end < editor.view_start || start > view_end {
			start = end
			continue
		}
		x0 := track_x + editor_state.x_at(editor_view(), start, track_w)
		x1 := track_x + editor_state.x_at(editor_view(), end, track_w)
		if x1 - x0 < 1 {
			x1 = x0 + 1
		}
		selected := index == editor.track && clip_index == editor.selected
		alpha: f32 = selected ? 0.90 : (index == editor.track ? 0.68 : 0.42)
		if track.kind == .Audio {
			alpha *= 0.85
		}
		if track.hidden || track.muted {
			alpha *= 0.50
		}
		bar_color := theme_rgba("selection", alpha)
		if selected {
			accent := theme_rgba("selection")
			bui.BUI_raster_round_rect(r, x0 - 2, bar_y - 2, x1 - x0 + 4, bar_h + 4, 4, &accent[0])
			bar_color = theme_rgba("selection", 0.92)
		}
		bui.BUI_raster_round_rect(r, x0, bar_y, x1 - x0, bar_h, 3, &bar_color[0])
		if x1 - x0 > 56 {
			draw_text(
				r,
				x0 + 6,
				bar_y + bar_h * 0.68,
				editor_track_clip_name(track, clip_index),
				10,
				theme_rgba("text"),
			)
			speed := model.clip_speed(clip)
			if speed != 1 && x1 - x0 > 110 {
				speed_buf: [16]u8
				speed_label := fmt.bprintf(speed_buf[:], "%.2fx", speed)
				draw_text(r, x1 - 42, bar_y + bar_h * 0.68, speed_label, 9, theme_rgba("text", 0.65))
			}
		}
		if selected {
			handle := theme_rgba("selection")
			bui.BUI_raster_line(r, x0 + 2, bar_y + 3, x0 + 2, bar_y + bar_h - 3, 3, &handle[0])
			bui.BUI_raster_line(r, x1 - 2, bar_y + 3, x1 - 2, bar_y + bar_h - 3, 3, &handle[0])
		}
		start = end
	}
}

editor_draw_move_indicator :: proc(
	r: ^bui.BuiRaster,
	x, y, w: f32,
	layout: editor_state.Layout,
) {
	if !editor.move.active || editor.move.target_track < 0 {
		return
	}
	track := model.timeline_track(&editor.timeline, editor.move.target_track)
	if track == nil {
		return
	}
	inset := editor_state.TIMELINE_INSET
	track_w := w - layout.header_width - inset * 2
	if track_w <= 0 {
		return
	}
	track_x := x + layout.header_width + inset
	row_y := y + layout.row_top + f32(editor.move.target_track) * layout.row_height
	highlight := theme_rgba("selection", 0.12)
	bui.BUI_raster_round_rect(
		r,
		x + layout.header_width,
		row_y,
		w - layout.header_width,
		layout.row_height - 1,
		3,
		&highlight[0],
	)
	drop_x := track_x + editor_state.x_at(editor_view(), editor.move.time, track_w)
	line := theme_rgba("selection")
	bui.BUI_raster_line(r, drop_x, row_y + 2, drop_x, row_y + layout.row_height - 3, 2, &line[0])
}
