package main

import "core:strings"
import "core:time"

import "bui"
import "harness"
import "model"
import "testargs"

commands_wait_for_timeline :: proc() -> bool {
	deadline := time.now()
	for time.since(deadline) < 5 * time.Second {
		if !editor.waiting_duration && len(editor.timeline.clips) > 0 && editor_duration() > 0 {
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
	harness.test_metric("clips", f64(len(editor.timeline.clips)))
	if !harness.test_require(len(editor.timeline.clips) == 1, "the source should open as one clip") {
		harness.test_end()
		return
	}

	editor.playhead = duration * 0.5
	editor.selected = 0
	editor_split_at_playhead()
	split_clips := f64(len(editor.timeline.clips))
	harness.test_metric("split_clips", split_clips)
	_ = harness.test_require(split_clips == 2, "split at the playhead should produce two clips")
	_ = harness.test_require(abs(editor_duration() - duration) < 0.001, "split should preserve the duration")

	editor.selected = 1
	editor_delete_selected()
	harness.test_metric("delete_clips", f64(len(editor.timeline.clips)))
	_ = harness.test_require(len(editor.timeline.clips) == 1, "delete should remove the selected clip")

	editor_undo()
	undo_clips := f64(len(editor.timeline.clips))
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

	harness.test_metric("undo_depth", f64(len(editor.undo.items)))
	clips_before_save := len(editor.timeline.clips)
	save_path := harness.test_path("commands.capodin.json")
	defer delete(save_path)
	if harness.test_require(editor_save_project(save_path, true), "the project should save") {
		editor_open_project(save_path)
		harness.test_metric("reload_clips", f64(len(editor.timeline.clips)))
		_ = harness.test_require(
			len(editor.timeline.clips) == clips_before_save,
			"the saved project should reopen with the same clips",
		)
	}

	event_clips := len(editor.timeline.clips)
	editor.selected = 0
	delete_event := bui.BKCustomEvent {
		type   = bui.BK_CUSTOM_KEY,
		keysym = cstring("Delete"),
	}
	_ = timeline_event(nil, editor.timeline_node, &delete_event)
	_ = harness.test_require(
		len(editor.timeline.clips) == event_clips - 1,
		"a Delete key event should remove the selected clip",
	)
	undo_event := bui.BKCustomEvent {
		type   = bui.BK_CUSTOM_KEY,
		keysym = cstring("z"),
		mods   = bui.BK_CTRL,
	}
	_ = timeline_event(nil, editor.timeline_node, &undo_event)
	_ = harness.test_require(
		len(editor.timeline.clips) == event_clips,
		"a Ctrl+Z key event should restore the clip",
	)

	editor.selected = 0
	editor_delete_selected()
	saved_clips := len(editor.timeline.clips)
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
	harness.test_metric("save_direct_clips", f64(len(reloaded.clips)))
	_ = harness.test_require(
		reload_ok && len(reloaded.clips) == saved_clips,
		"a direct save rewrites the project file",
	)
	editor_undo()
	_ = harness.test_require(
		len(editor.timeline.clips) == event_clips,
		"undo restores the clip after a direct save",
	)

	shot_path := harness.test_path("commands.png")
	defer delete(shot_path)
	render_shot(1180, 760, strings.clone_to_cstring(shot_path, context.temp_allocator))
	harness.test_end()
}
