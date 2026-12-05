package main

import "core:fmt"

import "bui"
import "editor_document"
import "editor_state"
import "model"

editor_zoom_changed :: proc() {
	player_zoom_changed()
	if editor.scrub_shown {
		editor_request_scrub_frame()
	}
	editor_invalidate_timeline()
}

editor_add_zoom :: proc() {
	editor_cancel_drag()
	res := editor_document.add_zoom(&editor.document, editor_document_ports())
	if res.message != "" {
		set_status(res.message)
	}
	if !res.changed {
		return
	}
	editor_record_edit()
	editor_zoom_changed()
	editor_refresh_attributes()
}

editor_remove_zoom :: proc() {
	editor_cancel_drag()
	res := editor_document.remove_zoom(&editor.document, editor_document_ports())
	if res.message != "" {
		set_status(res.message)
	}
	if !res.changed {
		return
	}
	editor_record_edit()
	editor_zoom_changed()
	editor_refresh_attributes()
}

editor_begin_zoom :: proc(index, edge: int, time: f64) {
	if index < 0 || index >= len(editor.timeline.zoom_regions) {
		return
	}
	editor_cancel_drag()
	if editor.transport.playing {
		editor_pause()
	}
	editor_document.select_zoom(&editor.document, index)
	editor.zoom_drag = editor_state.zoom_begin(
		index,
		edge,
		time,
		editor.timeline.zoom_regions[index],
	)
	editor.drag_mode = .Zoom
	editor_push_undo()
	editor_refresh_attributes()
	editor_invalidate_timeline()
}

editor_drag_zoom :: proc(x: f32) {
	if !editor.zoom_drag.active || editor.timeline_node == nil {
		return
	}
	if !editor_state.zoom_update(
		&editor.zoom_drag,
		editor_view(),
		editor_layout(),
		x,
		timeline_node_width(),
		&editor.timeline,
	) {
		return
	}
	moved, ok := model.timeline_zoom_set_span(
		&editor.timeline,
		editor.zoom_drag.index,
		editor.zoom_drag.start,
		editor.zoom_drag.end,
	)
	if !ok || moved < 0 || moved >= len(editor.timeline.zoom_regions) {
		return
	}
	region := editor.timeline.zoom_regions[moved]
	editor.zoom_drag.index = moved
	editor.zoom_drag.start = region.start
	editor.zoom_drag.end = region.end
	editor_document.select_zoom(&editor.document, moved)
	editor_zoom_changed()
	editor_update_labels()
}

editor_end_zoom :: proc() {
	result := editor.zoom_drag
	outcome := editor_state.zoom_end(&editor.zoom_drag)
	editor.drag_mode = .None
	switch outcome {
	case .Commit:
		editor_commit_edit()
		editor_zoom_changed()
		editor_refresh_attributes()
		set_status("Zoom region %.1f–%.1f s", result.start, result.end)
	case .Click:
		editor_document.drop_undo(&editor.document)
		editor_document.select_zoom(&editor.document, result.index)
		editor_refresh_attributes()
	case .None:
	}
	editor_invalidate_timeline()
}

editor_draw_zoom_lane :: proc(r: ^bui.BuiRaster, x, y, w: f32, layout: editor_state.Layout) {
	inset := editor_state.TIMELINE_INSET
	top := y + layout.zoom_top
	height := layout.zoom_height
	background := theme_rgba("text", 0.05)
	bui.BUI_raster_round_rect(r, x + 1, top, w - 2, height, RADIUS_MEDIUM, &background[0])
	hairline := theme_rgba("text", 0.10)
	bui.BUI_raster_line(r, x + 1, top + height, x + w - 1, top + height, 1, &hairline[0])
	icon_size := f32(12)
	icon_draw(r, .Scan, x + 7, top + (height - icon_size) * 0.5, icon_size, 0.7)
	draw_text(r, x + 7 + icon_size + 5, top + height * 0.68, "Zoom", FONT_TINY, theme_rgba("text", 0.75))

	track_w := w - layout.header_width - inset * 2
	if track_w <= 0 || len(editor.timeline.zoom_regions) == 0 {
		return
	}
	track_x := x + layout.header_width + inset
	view_end := editor.view_start + editor.view_seconds
	for region, index in editor.timeline.zoom_regions {
		if region.end < editor.view_start || region.start > view_end {
			continue
		}
		x0 := track_x + editor_state.x_at(editor_view(), region.start, track_w)
		x1 := track_x + editor_state.x_at(editor_view(), region.end, track_w)
		if x1 - x0 < 2 {
			x1 = x0 + 2
		}
		left_edge := x0 >= track_x
		right_edge := x1 <= track_x + track_w
		x0 = max(x0, track_x)
		x1 = min(x1, track_x + track_w)
		if x1 - x0 < 1 {
			continue
		}
		selected := index == editor.zoom_selected
		fill := theme_shade("selection", selected ? 0.32 : 0.20)
		edge := selected ? theme_rgba("cursor") : theme_shade("selection", 0.90)
		ring := f32(1)
		bui.BUI_raster_round_rect(r, x0, top + 2, x1 - x0, height - 4, 3, &edge[0])
		if x1 - x0 > ring * 2 + 2 && height - 4 > ring * 2 + 2 {
			bui.BUI_raster_round_rect(
				r,
				x0 + ring,
				top + 2 + ring,
				x1 - x0 - ring * 2,
				height - 4 - ring * 2,
				max(3 - ring, 1),
				&fill[0],
			)
		}
		if x1 - x0 > 34 {
			buf: [32]u8
			label := fmt.bprintf(buf[:len(buf) - 1], "%.1f×", region.amount)
			buf[len(label)] = 0
			draw_text(
				r,
				x0 + 5,
				top + height * 0.70,
				string(buf[:len(label)]),
				9,
				theme_rgba("text", selected ? 0.95 : 0.75),
			)
			if region.instant && x1 - x0 > 90 {
				draw_text(r, x1 - 45, top + height * 0.70, "instant", 9, theme_rgba("text", 0.65))
			}
		}
		if selected {
			handle := theme_rgba("cursor")
			if left_edge {
				bui.BUI_raster_line(r, x0 + 3, top + 4, x0 + 3, top + height - 4, 2, &handle[0])
			}
			if right_edge {
				bui.BUI_raster_line(r, x1 - 3, top + 4, x1 - 3, top + height - 4, 2, &handle[0])
			}
		}
	}
}
