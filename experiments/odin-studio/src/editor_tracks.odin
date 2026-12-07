package main

import "core:c"
import "core:fmt"

import "bui"
import "editor_core"
import "editor_document"
import "editor_state"
import "model"

editor_layout_for_height :: proc(height: f32) -> editor_state.Layout {
	return editor_state.fit_layout(height, len(editor.timeline.tracks))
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

editor_cancel_drag :: proc() {
	if editor.trim.mode != .None {
		track := editor_track()
		if editor.trim.changed && track != nil &&
		   editor.trim.clip >= 0 && editor.trim.clip < len(track.clips) {
			track.clips[editor.trim.clip] = editor.trim.origin
		}
		editor_document.drop_undo(&editor.document)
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
				editor_document.select_zoom(&editor.document, moved)
				editor_zoom_changed()
			}
		}
		editor_document.drop_undo(&editor.document)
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
	editor_document.select_clip(&editor.document, select.selected)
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
	res := editor_document.set_track_muted(&editor.document, index, editor_document_ports())
	if !res.changed {
		if res.message != "" {
			set_status(res.message)
		}
		return
	}
	editor_record_edit()
	set_status(res.message)
	editor_reconcile_program()
}

editor_toggle_track_hidden :: proc(index: int) {
	res := editor_document.set_track_hidden(&editor.document, index, editor_document_ports())
	if !res.changed {
		if res.message != "" {
			set_status(res.message)
		}
		return
	}
	editor_record_edit()
	track := model.timeline_track(&editor.timeline, index)
	if track != nil && track.hidden && index == editor.track {
		if next := editor_core.other_visible_media_track(&editor.timeline, index); next >= 0 {
			editor_select_track(next)
		}
	} else {
		_, _ = editor_show_time(editor.playhead, true)
	}
	editor_reconcile_program()
	set_status(res.message)
}

editor_toggle_track_locked :: proc(index: int) {
	res := editor_document.set_track_locked(&editor.document, index, editor_document_ports())
	if !res.changed {
		if res.message != "" {
			set_status(res.message)
		}
		return
	}
	editor_record_edit()
	set_status(res.message)
}

editor_cycle_track_gain :: proc(index: int) {
	res := editor_document.cycle_track_gain(&editor.document, index, editor_document_ports())
	if !res.changed {
		if res.message != "" {
			set_status(res.message)
		}
		return
	}
	editor_record_edit()
	set_status(res.message)
}

editor_add_track :: proc(kind: model.Track_Kind) {
	editor_cancel_drag()
	res := editor_document.add_track(&editor.document, kind, editor_document_ports())
	if !res.changed {
		if res.message != "" {
			set_status(res.message)
		}
		return
	}
	editor_record_edit()
	set_status(res.message)
	editor_reconcile_program()
}

editor_remove_track :: proc(index: int) {
	editor_cancel_drag()
	res := editor_document.remove_track(&editor.document, index, editor_document_ports())
	if !res.changed {
		if res.message != "" {
			set_status(res.message)
		}
		return
	}
	if res.empty {
		editor_stop_empty_timeline()
	} else {
		_, _ = editor_show_time(editor.playhead, true)
	}
	editor_record_edit()
	editor_reconcile_program()
	set_status(res.message)
}

editor_move_track :: proc(from, to: int) {
	editor_cancel_drag()
	res := editor_document.move_track(&editor.document, from, to, editor_document_ports())
	if !res.changed {
		if res.message != "" {
			set_status(res.message)
		}
		return
	}
	editor_record_edit()
	_, _ = editor_show_time(editor.playhead, true)
	editor_reconcile_program()
	set_status(res.message)
}

editor_move_clip :: proc(from_track, from_clip, to_track, to_clip: int) -> bool {
	editor_cancel_drag()
	res := editor_document.move_clip(
		&editor.document,
		from_track,
		from_clip,
		to_track,
		to_clip,
		editor_document_ports(),
	)
	if !res.changed {
		if res.message != "" {
			set_status(res.message)
		}
		return false
	}
	editor_record_edit()
	_, _ = editor_show_time(model.track_clip_start(editor_track(), to_clip), true)
	editor_reconcile_program()
	set_status(res.message)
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
	editor_document.select_clip(&editor.document, action.index)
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
		return ""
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

editor_draw_header_background :: proc(
	r: ^bui.BuiRaster,
	zone: editor_state.Header_Zone,
	x, y, h: f32,
	on: bool,
) -> f32 {
	box_y := y + (h - editor_state.HEADER_BUTTON_HEIGHT) * 0.5
	background := theme_rgba("text", on ? 0.28 : 0.08)
	bui.BUI_raster_round_rect(r, x + zone.x, box_y, zone.width, editor_state.HEADER_BUTTON_HEIGHT, RADIUS_SMALL, &background[0])
	return box_y
}

editor_draw_header_icon :: proc(
	r: ^bui.BuiRaster,
	zone: editor_state.Header_Zone,
	x, y, h: f32,
	icon: Icon,
	on: bool,
) {
	if zone.width <= 0 {
		return
	}
	box_y := editor_draw_header_background(r, zone, x, y, h, on)
	size := f32(12)
	icon_draw(
		r,
		icon,
		x + zone.x + (zone.width - size) * 0.5,
		box_y + (editor_state.HEADER_BUTTON_HEIGHT - size) * 0.5,
		size,
		on ? 0.95 : 0.5,
	)
}

editor_draw_header_text :: proc(
	r: ^bui.BuiRaster,
	zone: editor_state.Header_Zone,
	x, y, h: f32,
	label: string,
	on: bool,
) {
	if zone.width <= 0 || label == "" {
		return
	}
	box_y := editor_draw_header_background(r, zone, x, y, h, on)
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
	background := active ? theme_rgba("text", 0.14) : (selected ? theme_rgba("selection", 0.14) : theme_rgba("text", 0.04))
	bui.BUI_raster_round_rect(r, x + 1, y, layout.header_width - 2, h, 3, &background[0])
	if active {
		accent := theme_rgba("selection")
		bui.BUI_raster_round_rect(r, x + 1, y, 3, h, 1, &accent[0])
	} else if selected {
		accent := theme_rgba("selection", 0.55)
		bui.BUI_raster_round_rect(r, x + 1, y, 3, h, 1, &accent[0])
	}
	if editor.drag_mode == .Track_Move && editor.track_move.target == index {
		drag := theme_rgba("selection", 0.20)
		bui.BUI_raster_round_rect(r, x + 1, y, layout.header_width - 2, h, 3, &drag[0])
	}
	name_color := theme_rgba("text", track.hidden || track.muted ? 0.45 : (active ? 1.0 : 0.85))
	label_zone := editor_state.header_zone(.Label, track.kind, layout)
	type_icon: Icon = track.kind == .Media ? .Film : .Audio_Lines
	type_size := f32(12)
	icon_draw(r, type_icon, x + 7, y + (h - type_size) * 0.5, type_size, 0.55)
	name_x := x + 7 + type_size + 4
	draw_text(
		r,
		name_x,
		y + h * 0.68,
		editor_text_to_width(track.name, label_zone.width - (name_x - x) - 4, FONT_SMALL),
		FONT_SMALL,
		name_color,
	)
	switch track.kind {
	case .Media:
		editor_draw_header_icon(
			r,
			editor_state.header_zone(.Hidden, track.kind, layout),
			x,
			y,
			h,
			track.hidden ? .Eye_Off : .Eye,
			track.hidden,
		)
	case .Audio:
		gain_buf: [16]u8
		gain_label := fmt.bprintf(gain_buf[:], "%d%%", int(track.gain * 100 + 0.5))
		editor_draw_header_text(
			r,
			editor_state.header_zone(.Gain, track.kind, layout),
			x,
			y,
			h,
			gain_label,
			track.gain != 1,
		)
		editor_draw_header_icon(
			r,
			editor_state.header_zone(.Mute, track.kind, layout),
			x,
			y,
			h,
			track.muted ? .Volume_X : .Volume_2,
			track.muted,
		)
	}
	editor_draw_header_icon(
		r,
		editor_state.header_zone(.Locked, track.kind, layout),
		x,
		y,
		h,
		track.locked ? .Lock : .Lock_Open,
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
		left_edge := x0 >= track_x
		right_edge := x1 <= track_x + track_w
		x0 = max(x0, track_x)
		x1 = min(x1, track_x + track_w)
		if x1 - x0 < 1 {
			start = end
			continue
		}
		selected := index == editor.track && clip_index == editor.selected
		level: f32 = selected ? 0.32 : (index == editor.track ? 0.22 : 0.14)
		if track.kind == .Audio {
			level *= 0.85
		}
		if track.hidden || track.muted {
			level *= 0.60
		}
		fill := theme_shade("selection", level)
		edge := selected ? theme_rgba("cursor") : theme_shade("selection", track.hidden || track.muted ? 0.45 : 0.95)
		ring := f32(1)
		bui.BUI_raster_round_rect(r, x0, bar_y, x1 - x0, bar_h, 3, &edge[0])
		if x1 - x0 > ring * 2 + 2 && bar_h > ring * 2 + 2 {
			bui.BUI_raster_round_rect(
				r,
				x0 + ring,
				bar_y + ring,
				x1 - x0 - ring * 2,
				bar_h - ring * 2,
				max(3 - ring, 1),
				&fill[0],
			)
		}
		if x1 - x0 > 56 {
			draw_text(
				r,
				x0 + 6,
				bar_y + bar_h * 0.68,
				editor_track_clip_name(track, clip_index),
				10,
				theme_rgba("text", 0.95),
			)
			speed := model.clip_speed(clip)
			if speed != 1 && x1 - x0 > 110 {
				speed_buf: [16]u8
				speed_label := fmt.bprintf(speed_buf[:], "%.2fx", speed)
				draw_text(r, x1 - 42, bar_y + bar_h * 0.68, speed_label, 9, theme_rgba("text", 0.70))
			}
		}
		if selected {
			handle := theme_rgba("cursor")
			if left_edge {
				bui.BUI_raster_line(r, x0 + 3, bar_y + 3, x0 + 3, bar_y + bar_h - 3, 2, &handle[0])
			}
			if right_edge {
				bui.BUI_raster_line(r, x1 - 3, bar_y + 3, x1 - 3, bar_y + bar_h - 3, 2, &handle[0])
			}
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
	highlight := theme_rgba("selection", 0.16)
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
