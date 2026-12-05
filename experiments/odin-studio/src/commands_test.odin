package main

import "core:c"
import "core:strings"
import "core:time"

import "bui"
import "editor_document"
import "editor_state"
import "harness"
import "model"
import "testargs"

commands_wait_for_timeline :: proc() -> bool {
	deadline := time.now()
	for time.since(deadline) < 5 * time.Second {
		if !editor.waiting_duration && editor_clip_count() > 0 && editor_duration() > 0 {
			return true
		}
		timeline_frame(nil, editor.timeline_node)
		time.sleep(10 * time.Millisecond)
	}
	return false
}

run_commands_test :: proc(args: ^testargs.Args) {
	harness.test_begin("commands", .Software)
	if args.open_project == "" && args.open_path == "" {
		harness.test_abort("needs --open <video> or --open-project <project>")
		return
	}
	if args.open_project != "" {
		editor_open_project(args.open_project)
	} else {
		editor_load(args.open_path)
	}
	if !harness.test_require(commands_wait_for_timeline(), "the timeline did not load") {
		harness.test_end()
		return
	}

	duration := editor_duration()
	harness.test_metric("duration_s", duration)
	harness.test_metric("clips", f64(editor_clip_count()))
	if !harness.test_require(editor_clip_count() == 1, "the source should open as one clip") {
		harness.test_end()
		return
	}

	editor.playhead = duration * 0.5
	editor.selected = 0
	editor_split_at_playhead()
	split_clips := f64(editor_clip_count())
	harness.test_metric("split_clips", split_clips)
	_ = harness.test_require(split_clips == 2, "split at the playhead should produce two clips")
	_ = harness.test_require(abs(editor_duration() - duration) < 0.001, "split should preserve the duration")

	editor.selected = 1
	editor_delete_selected()
	harness.test_metric("delete_clips", f64(editor_clip_count()))
	_ = harness.test_require(editor_clip_count() == 1, "delete should remove the selected clip")

	editor_undo()
	undo_clips := f64(editor_clip_count())
	harness.test_metric("undo_clips", undo_clips)
	_ = harness.test_require(undo_clips == 2, "undo should restore the deleted clip")

	editor.selected = 0
	before_speed := editor_duration()
	editor_set_speed(4)
	speed_duration := editor_duration()
	harness.test_metric("speed_duration_s", speed_duration)
	_ = harness.test_require(speed_duration < before_speed - 0.001, "a faster preset should shorten the timeline")
	editor_undo()
	_ = harness.test_require(abs(editor_duration() - before_speed) < 0.001, "undo should restore the clip speed")

	editor_fit()
	editor.timeline_draw_w = 1000
	before_trim := editor_duration()
	editor_begin_trim(0, false, 1000)
	editor_drag_trim(700)
	editor_end_trim()
	editor.timeline_draw_w = 0
	trimmed := editor_duration()
	harness.test_metric("trim_duration_s", trimmed)
	_ = harness.test_require(trimmed < before_trim - 0.001, "dragging the end handle should shorten the clip")

	editor_fit()
	editor.timeline_draw_w = 1000
	editor_begin_trim(0, false, 1000)
	editor_drag_trim(800)
	editor_undo()
	editor.timeline_draw_w = 0
	_ = harness.test_require(
		abs(editor_duration() - before_trim) < 0.001,
		"undo during a trim reverts the drag and the previous trim",
	)

	harness.test_metric("undo_depth", f64(len(editor.undo.items)))
	clips_before_save := editor_clip_count()
	save_path := harness.test_path("commands.capodin.json")
	defer delete(save_path)
	if harness.test_require(editor_save_project(save_path, true), "the project should save") {
		editor_open_project(save_path)
		harness.test_metric("reload_clips", f64(editor_clip_count()))
		_ = harness.test_require(
			editor_clip_count() == clips_before_save,
			"the saved project should reopen with the same clips",
		)
	}

	event_clips := editor_clip_count()
	editor.selected = 0
	delete_event := bui.BKCustomEvent {
		type   = bui.BK_CUSTOM_KEY,
		keysym = cstring("Delete"),
	}
	_ = timeline_event(nil, editor.timeline_node, &delete_event)
	_ = harness.test_require(
		editor_clip_count() == event_clips - 1,
		"a Delete key event should remove the selected clip",
	)
	undo_event := bui.BKCustomEvent {
		type   = bui.BK_CUSTOM_KEY,
		keysym = cstring("z"),
		mods   = bui.BK_CTRL,
	}
	_ = timeline_event(nil, editor.timeline_node, &undo_event)
	_ = harness.test_require(
		editor_clip_count() == event_clips,
		"a Ctrl+Z key event should restore the clip",
	)

	editor.selected = 0
	editor_delete_selected()
	saved_clips := editor_clip_count()
	save_project()
	save_status := ui_status()
	harness.test_metric("save_direct", save_status == "Saved project commands.capodin.json" ? 1 : 0)
	_ = harness.test_require(
		save_status == "Saved project commands.capodin.json",
		"a save with a known path skips the dialog: '%s'",
		save_status,
	)
	reloaded, reloaded_name, reload_ok, _ := model.project_load(save_path)
	defer model.timeline_clear(&reloaded)
	defer delete(reloaded_name)
	harness.test_metric("save_direct_clips", f64(model.timeline_clip_count(&reloaded)))
	_ = harness.test_require(
		reload_ok && model.timeline_clip_count(&reloaded) == saved_clips,
		"a direct save rewrites the project file",
	)
	editor_undo()
	_ = harness.test_require(
		editor_clip_count() == event_clips,
		"undo restores the clip after a direct save",
	)

	commands_multi_track()
	commands_zoom()
	commands_delete_selected()

	shot_path := harness.test_path("commands.png")
	defer delete(shot_path)
	render_shot(1180, 760, strings.clone_to_cstring(shot_path, context.temp_allocator))
	harness.test_end()
}

commands_zoom :: proc() {
	if editor_duration() <= 0 || editor_clip_count() == 0 {
		return
	}
	start_regions := len(editor.timeline.zoom_regions)
	editor.playhead = editor_duration() * 0.5
	editor_add_zoom()
	harness.test_metric("zoom_regions", f64(len(editor.timeline.zoom_regions)))
	_ = harness.test_require(
		len(editor.timeline.zoom_regions) == start_regions + 1 && editor.zoom_selected >= 0,
		"a zoom region is added at the playhead and selected",
	)
	if len(editor.timeline.zoom_regions) == 0 {
		return
	}

	res := editor_document.set_zoom_amount(
		&editor.document,
		model.DEFAULT_ZOOM_AMOUNT + 1,
		editor_document_ports(),
	)
	if res.changed {
		editor_zoom_changed()
	}
	harness.test_metric("zoom_amount", editor.timeline.zoom_regions[editor.zoom_selected].amount)
	_ = harness.test_require(
		editor.timeline.zoom_regions[editor.zoom_selected].amount > model.DEFAULT_ZOOM_AMOUNT,
		"the amount edit raises the zoom amount",
	)

	res = editor_document.set_zoom_instant(&editor.document, true, editor_document_ports())
	if res.changed {
		editor_zoom_changed()
	}
	harness.test_metric("zoom_instant", editor.timeline.zoom_regions[editor.zoom_selected].instant ? 1 : 0)
	_ = harness.test_require(
		editor.timeline.zoom_regions[editor.zoom_selected].instant,
		"the instant toggle switches the region",
	)

	editor_fit()
	editor.timeline_draw_w = 1000
	layout := editor_layout()
	width := timeline_node_width()
	view := editor_view()
	track_w := width - layout.header_width - editor_state.TIMELINE_INSET * 2
	left := layout.header_width + editor_state.TIMELINE_INSET
	lane_y := layout.zoom_top + layout.zoom_height * 0.5
	end_before := editor.timeline.zoom_regions[editor.zoom_selected].end
	from_x := left + editor_state.x_at(view, end_before, track_w)
	to_x := left + editor_state.x_at(view, end_before - 0.25, track_w)
	commands_timeline_event(bui.BK_CUSTOM_PRESS, from_x, lane_y)
	commands_timeline_event(bui.BK_CUSTOM_MOTION, (from_x + to_x) * 0.5, lane_y)
	commands_timeline_event(bui.BK_CUSTOM_MOTION, to_x, lane_y)
	commands_timeline_event(bui.BK_CUSTOM_RELEASE, to_x, lane_y)
	editor.timeline_draw_w = 0
	harness.test_metric("zoom_drag_end", editor.timeline.zoom_regions[editor.zoom_selected].end)
	_ = harness.test_require(
		editor.timeline.zoom_regions[editor.zoom_selected].end < end_before,
		"dragging the right handle shortens the region",
	)

	editor_undo()
	harness.test_metric("zoom_undo_end", editor.timeline.zoom_regions[editor.zoom_selected].end)
	_ = harness.test_require(
		editor.timeline.zoom_regions[editor.zoom_selected].end > end_before - 0.01,
		"undo restores the region span",
	)

	editor_remove_zoom()
	harness.test_metric("zoom_after_remove", f64(len(editor.timeline.zoom_regions)))
	_ = harness.test_require(
		len(editor.timeline.zoom_regions) == start_regions,
		"the zoom region is removed",
	)
}

commands_delete_selected :: proc() {
	start_clips := editor_clip_count()
	start_regions := len(editor.timeline.zoom_regions)
	editor.selected = 0
	editor.playhead = editor_duration() * 0.5
	editor_add_zoom()
	_ = harness.test_require(
		len(editor.timeline.zoom_regions) == start_regions + 1 && editor.zoom_selected >= 0,
		"a zoom region is added and selected before delete",
	)
	editor_delete_selected()
	harness.test_metric("delete_zoom_regions", f64(len(editor.timeline.zoom_regions)))
	_ = harness.test_require(
		len(editor.timeline.zoom_regions) == start_regions,
		"delete removes the selected zoom region",
	)
	_ = harness.test_require(
		editor_clip_count() == start_clips,
		"delete keeps the clip while a zoom region is selected",
	)
	editor.zoom_selected = -1
	editor.selected = 0
	editor_delete_selected()
	harness.test_metric("delete_clip_without_zoom", f64(editor_clip_count()))
	_ = harness.test_require(
		editor_clip_count() == start_clips - 1,
		"delete removes the clip when no zoom region is selected",
	)
	editor_undo()
}

commands_timeline_event :: proc(kind: c.int, x, y: f32) {
	event := bui.BKCustomEvent {
		type   = kind,
		x      = x,
		y      = y,
		button = kind == bui.BK_CUSTOM_MOTION ? 0 : 1,
	}
	_ = timeline_event(nil, editor.timeline_node, &event)
}

commands_row_center :: proc(layout: editor_state.Layout, index: int) -> f32 {
	return layout.row_top + (f32(index) + 0.5) * layout.row_height
}

commands_multi_track :: proc() {
	base_track := editor.track
	base_clips := editor_clip_count()
	start_tracks := len(editor.timeline.tracks)

	editor_add_track(.Media)
	editor_add_track(.Audio)
	harness.test_metric("track_count", f64(len(editor.timeline.tracks)))
	_ = harness.test_require(
		len(editor.timeline.tracks) == start_tracks + 2,
		"adding a video and an audio track grows the timeline",
	)
	if len(editor.timeline.tracks) < start_tracks + 2 {
		return
	}
	media_track := start_tracks
	audio_track := start_tracks + 1

	editor_select_track(media_track)
	_ = harness.test_require(editor.track == media_track, "a media header selects the edit track")
	_source := editor.timeline.sources[0]
	clip_end := min(max(_source.duration * 0.4, model.MIN_CLIP_SECONDS), 1.5)
	_ = model.track_add_clip(editor_track(), 0, 0, clip_end, 1, "Lane A")
	_ = model.track_add_clip(editor_track(), 0, 0, clip_end, 1, "Lane B")
	editor_commit_edit()
	harness.test_metric("new_track_clips", f64(editor_clip_count()))
	_ = harness.test_require(editor_clip_count() == 2, "the new lane takes two clips")

	editor.playhead = clip_end * 0.5
	editor.selected = 0
	editor_split_at_playhead()
	_ = harness.test_require(editor_clip_count() == 3, "split edits the selected lane")
	editor.selected = 0
	editor_delete_selected()
	_ = harness.test_require(editor_clip_count() == 2, "delete edits the selected lane")

	editor_fit()
	editor.timeline_draw_w = 1000
	layout := editor_layout()
	width := timeline_node_width()
	view := editor_view()
	track_w := width - layout.header_width - editor_state.TIMELINE_INSET * 2
	left := layout.header_width + editor_state.TIMELINE_INSET
	clip := editor_track_clips()[0]
	from_time := model.track_clip_start(editor_track(), 0) + model.clip_duration(clip) * 0.5
	from_x := left + editor_state.x_at(view, from_time, track_w)
	to_x := left + editor_state.x_at(view, 0.05, track_w)
	from_y := commands_row_center(layout, media_track)
	to_y := commands_row_center(layout, base_track)
	before_destination := model.timeline_clip_count(&editor.timeline)
	commands_timeline_event(bui.BK_CUSTOM_PRESS, from_x, from_y)
	commands_timeline_event(bui.BK_CUSTOM_MOTION, (from_x + to_x) * 0.5, from_y)
	commands_timeline_event(bui.BK_CUSTOM_MOTION, to_x, to_y)
	commands_timeline_event(bui.BK_CUSTOM_RELEASE, to_x, to_y)
	editor.timeline_draw_w = 0

	harness.test_metric("clip_move", editor.track == base_track ? 1 : 0)
	_ = harness.test_require(editor.track == base_track, "a clip drag activates the destination lane")
	_ = harness.test_require(
		editor.selected_track == base_track,
		"a clip drag selects the destination header",
	)
	_ = harness.test_require(
		editor_clip_count() == base_clips + 1,
		"a clip drag lands on the destination track",
	)
	_ = harness.test_require(
		model.timeline_clip_count(&editor.timeline) == before_destination,
		"moving a clip does not duplicate or drop it",
	)

	editor_toggle_track_locked(media_track)
	locked_tracks := len(editor.timeline.tracks)
	editor_remove_track(media_track)
	harness.test_metric("locked_remove", f64(len(editor.timeline.tracks)))
	_ = harness.test_require(
		len(editor.timeline.tracks) == locked_tracks,
		"a locked track cannot be removed",
	)
	editor_toggle_track_locked(media_track)

	editor_cycle_track_gain(audio_track)
	editor.timeline_draw_w = 1000
	layout = editor_layout()
	mute_zone := editor_state.header_zone(.Mute, .Audio, layout)
	commands_timeline_event(
		bui.BK_CUSTOM_PRESS,
		mute_zone.x + mute_zone.width * 0.5,
		commands_row_center(layout, audio_track),
	)
	editor.timeline_draw_w = 0
	audio := model.timeline_track(&editor.timeline, audio_track)
	harness.test_metric("audio_gain", f64(audio.gain))
	_ = harness.test_require(
		audio.gain != 1 && audio.muted,
		"audio headers cycle gain and mute",
	)

	editor.timeline_draw_w = 1000
	layout = editor_layout()
	label_zone := editor_state.header_zone(.Label, .Audio, layout)
	commands_timeline_event(
		bui.BK_CUSTOM_PRESS,
		label_zone.x + 8,
		commands_row_center(layout, audio_track),
	)
	commands_timeline_event(
		bui.BK_CUSTOM_MOTION,
		label_zone.x + 8,
		commands_row_center(layout, 0),
	)
	commands_timeline_event(
		bui.BK_CUSTOM_RELEASE,
		label_zone.x + 8,
		commands_row_center(layout, 0),
	)
	editor.timeline_draw_w = 0
	harness.test_metric("track_after_move", f64(editor.track))
	_ = harness.test_require(
		model.timeline_track(&editor.timeline, 0).kind == .Audio,
		"dragging a header reorders the track",
	)
	_ = harness.test_require(
		editor.track == base_track + 1,
		"the active track follows a header reorder",
	)
	_ = harness.test_require(
		editor.selected_track == 0,
		"the dragged audio header stays selected",
	)

	editor_remove_track(2)
	_ = harness.test_require(len(editor.timeline.tracks) == 2, "removing a lane leaves the base tracks")
	editor_remove_track(editor.selected_track)
	harness.test_metric("track_remove_count", f64(len(editor.timeline.tracks)))
	_ = harness.test_require(
		len(editor.timeline.tracks) == start_tracks && editor.track == 0,
		"removing back to the program track restores the edit lane",
	)
	_ = harness.test_require(
		editor.selected_track == 0,
		"removing the selected audio lane clamps the selection",
	)
	_ = harness.test_require(
		editor_clip_count() == base_clips + 1,
		"the dragged clip survives the track removals",
	)
}
