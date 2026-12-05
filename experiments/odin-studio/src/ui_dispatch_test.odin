package main

import "core:strings"

import "bui"
import "app_actions"
import "editor_document"
import "effect"
import "harness"
import "model"
import "recorder"
import "settings"
import "testargs"

ui_click :: proc(node: ^bui.BKNode) {
	emit(nil, node, bui.BK_EV_CLICK, nil, 0, 0)
}

ui_change :: proc(node: ^bui.BKNode, value: f64) {
	emit(nil, node, bui.BK_EV_CHANGE, nil, value, 0)
}

ui_status :: proc() -> string {
	if app.status == nil {
		return ""
	}
	text := bui.get_str(app.status, "text")
	if text == nil {
		return ""
	}
	return string(text)
}

ui_clear_sources :: proc() {
	if app.displays != nil {
		recorder.free_displays(app.displays)
		app.displays = nil
	}
	if app.windows != nil {
		recorder.free_windows(app.windows)
		app.windows = nil
	}
	app.display_choice = 0
	app.window_choice = 0
	app.area_valid = false
}

run_ui_dispatch_test :: proc(_: ^testargs.Args) {
	harness.test_begin("ui", .Software)
	if app.display_toggle == nil || app.record_button == nil || app.status == nil || app.preview_gpu == nil || app.preview_quality == nil {
		harness.test_abort("the UI was not built")
		return
	}

	saved_output := strings.clone(settings.app_settings.output_device)
	saved_mic := strings.clone(settings.app_settings.mic_device)
	saved_system := strings.clone(settings.app_settings.system_device)
	saved_preview_gpu := strings.clone(settings.app_settings.preview_gpu)
	saved_preview_quality := strings.clone(settings.app_settings.preview_quality)
	defer {
		_ = settings.settings_set_output(saved_output)
		_ = settings.settings_set_mic(saved_mic)
		_ = settings.settings_set_system(saved_system)
		_ = settings.settings_set_preview_gpu(saved_preview_gpu)
		_ = settings.settings_set_preview_quality(saved_preview_quality)
		delete(saved_output)
		delete(saved_mic)
		delete(saved_system)
		delete(saved_preview_gpu)
		delete(saved_preview_quality)
	}

	ui_clear_sources()
	app.source_mode = .Display
	bui.set_num(app.display_toggle, "value", 1)
	bui.set_num(app.window_toggle, "value", 0)
	bui.set_num(app.area_toggle, "value", 0)
	set_status("ready")

	ui_click(app.record_button)
	_ = harness.test_require(!recorder.session_active(), "a record click with no source must not start a session")
	_ = harness.test_require(ui_status() == app_actions.NO_DISPLAY, "display mode reports no display")

	ui_change(app.area_toggle, 1)
	_ = harness.test_require(app.source_mode == .Area, "the area toggle selects area mode")
	_ = harness.test_require(bui.get_num(app.area_toggle, "value") == 1, "the area toggle is checked")
	_ = harness.test_require(bui.get_num(app.display_toggle, "value") == 0, "the display toggle clears")
	ui_click(app.record_button)
	_ = harness.test_require(ui_status() == app_actions.NO_AREA, "area mode reports no area")
	_ = harness.test_require(!recorder.session_active(), "an area record click must not start a session")

	ui_change(app.window_toggle, 1)
	_ = harness.test_require(app.source_mode == .Window, "the window toggle selects window mode")
	ui_click(app.record_button)
	_ = harness.test_require(ui_status() == app_actions.NO_WINDOW, "window mode reports no window")
	_ = harness.test_require(!recorder.session_active(), "a window record click must not start a session")

	ui_change(app.display_toggle, 1)
	_ = harness.test_require(app.source_mode == .Display, "the display toggle returns to display mode")

	ui_change(app.quality, 2)
	_ = harness.test_require(ui_status() == "Quality set to 4K", "the quality dropdown maps to its label")
	ui_change(app.fps, 2)
	_ = harness.test_require(ui_status() == "Frame rate set to 120 fps", "the fps dropdown maps to its label")

	_ = settings.settings_set_preview_gpu("auto")
	ui_change(app.preview_gpu, 2)
	_ = harness.test_require(settings.app_settings.preview_gpu == "discrete", "the preview GPU dropdown persists the discrete preference")
	_ = harness.test_require(ui_status() == "Preview GPU: Discrete — applies on restart", "the preview GPU status explains the restart")
	ui_change(app.preview_gpu, 0)
	_ = harness.test_require(settings.app_settings.preview_gpu == "auto", "the preview GPU dropdown persists auto")

	_ = settings.settings_set_preview_quality("auto")
	ui_change(app.preview_quality, 1)
	_ = harness.test_require(settings.app_settings.preview_quality == "high", "the preview quality dropdown persists high")
	_ = harness.test_require(ui_status() == "Preview quality: High (1080p) — applies on restart", "the preview quality status explains the restart")
	ui_change(app.preview_quality, 0)
	_ = harness.test_require(settings.app_settings.preview_quality == "auto", "the preview quality dropdown persists auto")

	_ = settings.settings_set_output("Speakers")
	_ = settings.settings_set_mic("Microphone")
	_ = settings.settings_set_system("Loopback")
	ui_change(app.output_dropdown, 0)
	_ = harness.test_require(settings.app_settings.output_device == "", "the output dropdown clears the device")
	_ = harness.test_require(ui_status() == "Output device: system default", "the output status names the default")
	ui_change(app.mic_dropdown, 0)
	_ = harness.test_require(settings.app_settings.mic_device == "", "the mic dropdown clears the device")
	ui_change(app.system_dropdown, 0)
	_ = harness.test_require(settings.app_settings.system_device == "", "the system dropdown clears the device")

	_ = model.timeline_add_source(&editor.timeline, "ui.mp4", 4, 1920, 1080, 30, .Present)
	track := model.timeline_ensure_media_track(&editor.timeline)
	editor.track = track
	_ = model.track_add_clip(model.timeline_track(&editor.timeline, track), 0, 0, 4, 1, "UI")
	editor.selected = 0
	editor.playhead = 1
	editor.zoom_selected = -1
	editor_refresh_attributes()

	_ = harness.test_require(
		editor_document.attribute_target(&editor.document) == editor_document.Attribute_Target.None,
		"the panel has no target without a selection",
	)
	ui_click(editor.attributes.effect_add)
	_ = harness.test_require(
		editor.timeline.tracks[track].clips[0].effect.id == .Grade,
		"the panel adds a grade to the selected clip",
	)
	ui_change(editor.attributes.exposure, 1)
	_ = harness.test_require(
		editor.timeline.tracks[track].clips[0].effect.params[effect.GRADE_EXPOSURE_PARAM] == 1,
		"the exposure slider edits the grade",
	)
	ui_click(editor.attributes.effect_remove)
	_ = harness.test_require(
		editor.timeline.tracks[track].clips[0].effect.id == .None,
		"the panel removes the grade",
	)

	ui_click(editor.attributes.zoom_add)
	_ = harness.test_require(len(editor.timeline.zoom_regions) == 1, "the panel adds a zoom region")
	ui_change(editor.attributes.zoom_amount, 3)
	_ = harness.test_require(
		editor.timeline.zoom_regions[0].amount == 3,
		"the zoom amount slider edits the region",
	)
	ui_click(editor.attributes.zoom_remove)
	_ = harness.test_require(len(editor.timeline.zoom_regions) == 0, "the panel removes the zoom region")

	zoom_add := editor.attributes.zoom_add
	editor_reset()
	_ = harness.test_require(
		editor.attributes.zoom_add == zoom_add,
		"the panel keeps its widget handles across a document reset",
	)
	_ = model.timeline_add_source(&editor.timeline, "ui.mp4", 4, 1920, 1080, 30, .Present)
	track = model.timeline_ensure_media_track(&editor.timeline)
	editor.track = track
	_ = model.track_add_clip(model.timeline_track(&editor.timeline, track), 0, 0, 4, 1, "UI")
	editor.playhead = 1
	editor_refresh_attributes()
	ui_click(editor.attributes.zoom_add)
	_ = harness.test_require(len(editor.timeline.zoom_regions) == 1, "the panel adds a zoom after a document reset")
	_ = harness.test_require(editor.zoom_selected == 0, "the added zoom is selected")
	_ = harness.test_require(
		string(bui.get_str(editor.attributes.target_label, "text")) == "Zoom region",
		"the panel shows the selected zoom's attributes",
	)
	ui_click(editor.attributes.zoom_remove)
	_ = harness.test_require(len(editor.timeline.zoom_regions) == 0, "the panel removes a zoom after a document reset")

	editor_reset()
	refresh_sources()
	harness.test_end()
}
