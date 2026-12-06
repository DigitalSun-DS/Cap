package main

import "core:os"
import "core:strings"

import "bui"
import "app_actions"
import "editor_document"
import "effect"
import "harness"
import "mf"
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
	if app.display_toggle == nil || app.record_button == nil || app.status == nil || app.preview_gpu == nil || app.preview_quality == nil || app.export_resolution_dropdown == nil || app.export_fps_dropdown == nil || app.export_quality_dropdown == nil || app.capture_panel == nil || app.export_panel == nil || app.timeline_panel == nil || app.attributes_panel == nil {
		harness.test_abort("the UI was not built")
		return
	}

	saved_output := strings.clone(settings.app_settings.output_device)
	saved_mic := strings.clone(settings.app_settings.mic_device)
	saved_system := strings.clone(settings.app_settings.system_device)
	saved_preview_gpu := strings.clone(settings.app_settings.preview_gpu)
	saved_preview_quality := strings.clone(settings.app_settings.preview_quality)
	saved_export_resolution := strings.clone(settings.app_settings.export_resolution)
	saved_export_fps := strings.clone(settings.app_settings.export_fps)
	saved_export_quality := strings.clone(settings.app_settings.export_quality)
	saved_capture := settings.app_settings.capture_collapsed
	saved_export := settings.app_settings.export_collapsed
	saved_timeline_collapsed := settings.app_settings.timeline_collapsed
	saved_attributes := settings.app_settings.attributes_collapsed
	saved_timeline_height := settings.app_settings.timeline_height
	saved_editor_height := editor.timeline_height
	saved_editor_dirty := editor.timeline_height_dirty
	defer {
		_ = settings.settings_set_panel_collapsed(.Capture, saved_capture)
		_ = settings.settings_set_panel_collapsed(.Export, saved_export)
		_ = settings.settings_set_panel_collapsed(.Timeline, saved_timeline_collapsed)
		_ = settings.settings_set_panel_collapsed(.Attributes, saved_attributes)
		_ = settings.settings_set_timeline_height(saved_timeline_height)
		editor.timeline_height = saved_editor_height
		editor.timeline_height_dirty = saved_editor_dirty
		_ = settings.settings_set_output(saved_output)
		_ = settings.settings_set_mic(saved_mic)
		_ = settings.settings_set_system(saved_system)
		_ = settings.settings_set_preview_gpu(saved_preview_gpu)
		_ = settings.settings_set_preview_quality(saved_preview_quality)
		_ = settings.settings_set_export_resolution(saved_export_resolution)
		_ = settings.settings_set_export_fps(saved_export_fps)
		_ = settings.settings_set_export_quality(saved_export_quality)
		delete(saved_output)
		delete(saved_mic)
		delete(saved_system)
		delete(saved_preview_gpu)
		delete(saved_preview_quality)
		delete(saved_export_resolution)
		delete(saved_export_fps)
		delete(saved_export_quality)
	}

	ui_clear_sources()
	app.source_mode = .Display
	bui.set_num(app.display_toggle, "value", 1)
	bui.set_num(app.window_toggle, "value", 0)
	bui.set_num(app.area_toggle, "value", 0)
	set_status("ready")

	_ = settings.settings_set_panel_collapsed(.Capture, false)
	bui.set_num(app.capture_panel, "collapsed", 0)
	emit(nil, app.capture_panel, bui.BK_EV_CHANGE, nil, 0, 0)
	_ = harness.test_require(settings.panel_collapsed(.Capture), "a panel change stores collapsed")
	capture_path := settings.settings_path()
	defer delete(capture_path)
	capture_data, capture_ok := os.read_entire_file(capture_path, context.allocator)
	defer delete(capture_data)
	_ = harness.test_require(capture_ok, "the capture settings file reads back")
	_ = harness.test_require(strings.contains(string(capture_data), `"captureCollapsed": true`), "the collapsed flag is written to the settings JSON")
	emit(nil, app.capture_panel, bui.BK_EV_CHANGE, nil, 1, 0)
	_ = harness.test_require(!settings.panel_collapsed(.Capture), "a panel change clears collapsed")

	_ = settings.settings_set_panel_collapsed(.Export, true)
	apply_panel_collapsed(app.export_panel, .Export)
	_ = harness.test_require(bui.get_num(app.export_panel, "collapsed") == 1, "the export panel applies the stored state")
	_ = settings.settings_set_panel_collapsed(.Timeline, true)
	apply_panel_collapsed(app.timeline_panel, .Timeline)
	_ = harness.test_require(bui.get_num(app.timeline_panel, "collapsed") == 1, "the timeline panel applies the stored state")
	_ = settings.settings_set_panel_collapsed(.Attributes, true)
	apply_panel_collapsed(app.attributes_panel, .Attributes)
	_ = harness.test_require(bui.get_num(app.attributes_panel, "collapsed") == 1, "the attributes panel applies the stored state")

	editor.timeline_height = 222
	editor.timeline_height_dirty = true
	editor_timeline_height_commit()
	_ = harness.test_require(settings.app_settings.timeline_height == 222, "the grip height commit persists")
	_ = harness.test_require(!editor.timeline_height_dirty, "the commit clears the dirty flag")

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

	saved_adapters := preview_gpu_adapters
	preview_gpu_adapters = make([dynamic]mf.Adapter_Info)
	append(&preview_gpu_adapters, mf.Adapter_Info{index = 0, name = strings.clone("Synthetic iGPU"), vram_mb = 0})
	append(&preview_gpu_adapters, mf.Adapter_Info{index = 1, name = strings.clone("Synthetic dGPU"), vram_mb = 6144})
	defer {
		mf.adapter_list_destroy(&preview_gpu_adapters)
		preview_gpu_adapters = saved_adapters
	}

	preview_gpu_names_build(1, false)
	_ = harness.test_require(len(preview_gpu_names) == 3, "the GPU dropdown lists Auto plus each hardware adapter")
	_ = harness.test_require(preview_gpu_selected == 2, "the resolved adapter is selected")
	_ = harness.test_require(bui.get_num(app.preview_gpu, "value") == 2, "the dropdown node shows the resolved adapter")

	_ = settings.settings_set_preview_gpu("auto")
	ui_change(app.preview_gpu, 2)
	_ = harness.test_require(settings.app_settings.preview_gpu == "Synthetic dGPU", "changing to a named adapter persists its name")
	_ = harness.test_require(ui_status() == "Preview GPU: Synthetic dGPU (applies on restart)", "the status names the adapter")
	ui_change(app.preview_gpu, 0)
	_ = harness.test_require(settings.app_settings.preview_gpu == "auto", "the Auto item persists auto")

	_ = settings.settings_set_preview_quality("full")
	ui_change(app.preview_quality, 0)
	_ = harness.test_require(settings.app_settings.preview_quality == "quarter", "the preview quality dropdown persists quarter")
	_ = harness.test_require(ui_status() == "Preview quality: Quarter", "the preview quality status names the preset")
	ui_change(app.preview_quality, 2)
	_ = harness.test_require(settings.app_settings.preview_quality == "full", "the preview quality dropdown persists full")

	_ = settings.settings_set_export_resolution("source")
	ui_change(app.export_resolution_dropdown, 2)
	_ = harness.test_require(settings.app_settings.export_resolution == "1080p", "the export resolution dropdown persists 1080p")
	_ = harness.test_require(ui_status() == "Export resolution: 1080p", "the export resolution status names the preset")
	_ = settings.settings_set_export_fps("source")
	ui_change(app.export_fps_dropdown, 3)
	_ = harness.test_require(settings.app_settings.export_fps == "60", "the export frame rate dropdown persists 60")
	_ = harness.test_require(ui_status() == "Export frame rate: 60", "the export frame rate status names the preset")
	_ = settings.settings_set_export_quality("social")
	ui_change(app.export_quality_dropdown, 3)
	_ = harness.test_require(settings.app_settings.export_quality == "maximum", "the export quality dropdown persists maximum")
	_ = harness.test_require(ui_status() == "Export quality: Maximum", "the export quality status names the preset")

	saved_bpp := app.export_bpp
	app.export_bpp = 0
	resolved := export_child_options()
	_ = harness.test_require(resolved.height == 1080, "the export options carry the resolution height")
	_ = harness.test_require(resolved.fps_n == 60, "the export options carry the frame rate")
	_ = harness.test_require(abs(resolved.bits_per_pixel - 0.24) < 1e-9, "the quality preset sets the bits per pixel")
	app.export_bpp = 0.5
	_ = harness.test_require(export_child_options().bits_per_pixel == 0.5, "an explicit bpp wins over the quality preset")
	app.export_bpp = saved_bpp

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

	_ = settings.settings_set_panel_collapsed(.Capture, true)
	_ = build_capture()
	_ = harness.test_require(bui.get_num(app.capture_panel, "collapsed") == 1, "a fresh capture build applies the collapsed setting")
	_ = settings.settings_set_panel_collapsed(.Capture, saved_capture)
	_ = build_capture()

	editor_reset()
	refresh_sources()
	harness.test_end()
}
