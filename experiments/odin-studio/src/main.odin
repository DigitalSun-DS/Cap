package main

import "core:c"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:time"
import "base:runtime"

import win32 "core:sys/windows"

import "bui"
import "app_actions"
import "capture_options"
import "cli"
import "editor_state"
import "effect"
import "export"
import "export_gpu"
import "ffmpeg"
import "harness"
import "mf"
import "model"
import "options"
import "preview_policy"
import "project_io"
import "proxy_gpu"
import "proxy_gpu/policy"
import "recorder"
import "render"
import "settings"

APP_TITLE :: "Cap Studio — Odin spike"
APP_WIDTH :: 1180
APP_HEIGHT :: 760

App :: struct {
	root:           ^bui.BKNode,
	ctx:            ^bui.BKContext,
	win:            ^bui.BKWindow,
	status:         ^bui.BKNode,
	version:        ^bui.BKNode,
	timer_label:    ^bui.BKNode,
	capture_note:   ^bui.BKNode,
	record_button:  ^bui.BKNode,
	capture_panel:  ^bui.BKNode,
	export_panel:   ^bui.BKNode,
	timeline_panel: ^bui.BKNode,
	attributes_panel: ^bui.BKNode,
	theme_button:   ^bui.BKNode,
	open_button:    ^bui.BKNode,
	display_toggle: ^bui.BKNode,
	window_toggle:  ^bui.BKNode,
	area_toggle:    ^bui.BKNode,
	mic_toggle:     ^bui.BKNode,
	system_audio_toggle: ^bui.BKNode,
	follow_toggle:  ^bui.BKNode,
	mic_dropdown:   ^bui.BKNode,
	system_dropdown: ^bui.BKNode,
	device_refresh:  ^bui.BKNode,
	output_dropdown: ^bui.BKNode,
	quality:        ^bui.BKNode,
	fps:            ^bui.BKNode,
	preview_gpu:    ^bui.BKNode,
	preview_quality: ^bui.BKNode,
	export_resolution_dropdown: ^bui.BKNode,
	export_fps_dropdown:        ^bui.BKNode,
	export_quality_dropdown:    ^bui.BKNode,
	export_bpp:                 f64,
	source_dropdown: ^bui.BKNode,
	source_refresh: ^bui.BKNode,
	area_button:    ^bui.BKNode,
	area_label:     ^bui.BKNode,
	source_mode:    app_actions.Mode,
	displays:       []recorder.Display_Info,
	windows:        []recorder.Window_Info,
	display_choice: int,
	window_choice:  int,
	area:           recorder.Rect,
	area_valid:     bool,
	dark:           bool,
}

app: App
scratch: [512]u8
headless_playback: bool

quality_items := capture_options.QUALITY_LABELS
fps_items := capture_options.FPS_LABELS
preview_gpu_adapters: [dynamic]mf.Adapter_Info
preview_gpu_names: [dynamic]string
preview_gpu_selected: int
preview_quality_items := [?]cstring{"Quarter", "Half", "Full"}

preview_gpu_names_ensure :: proc() {
	if len(preview_gpu_names) == 0 {
		append(&preview_gpu_names, strings.clone("Auto"))
	}
}

preview_gpu_refresh_node :: proc() {
	if app.preview_gpu == nil {
		return
	}
	set_dropdown_items(app.preview_gpu, preview_gpu_names[:])
	bui.set_num(app.preview_gpu, "value", f64(preview_gpu_selected))
}

preview_gpu_names_build :: proc(resolved_index: int, auto_selected: bool) {
	for name in preview_gpu_names {
		delete(name)
	}
	clear(&preview_gpu_names)
	append(&preview_gpu_names, strings.clone("Auto"))
	preview_gpu_selected = 0
	for info in preview_gpu_adapters {
		if info.software {
			continue
		}
		append(&preview_gpu_names, strings.clone(info.name))
		if !auto_selected && info.index == resolved_index {
			preview_gpu_selected = len(preview_gpu_names) - 1
		}
	}
	preview_gpu_refresh_node()
}

preview_gpu_names_destroy :: proc() {
	for name in preview_gpu_names {
		delete(name)
	}
	delete(preview_gpu_names)
	preview_gpu_names = nil
	mf.adapter_list_destroy(&preview_gpu_adapters)
	preview_gpu_adapters = nil
}

label :: proc(text: cstring) -> ^bui.BKNode {
	n := bui.node("label")
	bui.set_str(n, "text", text)
	return n
}

button :: proc(text: cstring) -> ^bui.BKNode {
	n := bui.node("button")
	bui.set_str(n, "text", text)
	return n
}

toggle :: proc(text: cstring, on: bool) -> ^bui.BKNode {
	n := bui.node("toggle")
	bui.set_str(n, "label", text)
	bui.set_num(n, "value", on ? f64(1) : f64(0))
	return n
}

dropdown :: proc(text: cstring, items: []cstring, index: int) -> ^bui.BKNode {
	n := bui.node("dropdown")
	bui.set_str(n, "label", text)
	bui.set_items(n, items)
	bui.set_num(n, "value", f64(index))
	return n
}

slider :: proc(text: cstring, min, max, value: f64) -> ^bui.BKNode {
	n := bui.node("slider")
	bui.set_str(n, "label", text)
	bui.set_num(n, "min", min)
	bui.set_num(n, "max", max)
	bui.set_num(n, "value", value)
	return n
}

number_field :: proc(text: cstring, min, max, value: f64) -> ^bui.BKNode {
	n := bui.node("number")
	bui.set_str(n, "label", text)
	bui.set_num(n, "min", min)
	bui.set_num(n, "max", max)
	bui.set_num(n, "value", value)
	return n
}

panel :: proc(title: cstring) -> (p: ^bui.BKNode, body: ^bui.BKNode) {
	p = bui.node("panel")
	bui.set_str(p, "text", title)
	body = bui.child(p, 0)
	if body != nil {
		bui.set_num(body, "padding", 8)
		bui.set_num(body, "spacing", 6)
	}
	return
}

apply_panel_collapsed :: proc(node: ^bui.BKNode, kind: settings.Panel) {
	if node != nil {
		bui.set_num(node, "collapsed", settings.panel_collapsed(kind) ? 1 : 0)
	}
}

panel_for_node :: proc(node: ^bui.BKNode) -> (settings.Panel, bool) {
	if node == app.capture_panel {
		return .Capture, true
	}
	if node == app.export_panel {
		return .Export, true
	}
	if node == app.timeline_panel {
		return .Timeline, true
	}
	if node == app.attributes_panel {
		return .Attributes, true
	}
	return .Capture, false
}

toolbar_separator :: proc() -> ^bui.BKNode {
	sep := bui.node("separator")
	bui.set_num(sep, "weight", 0)
	bui.set_num(sep, "vertical", 1)
	bui.set_num(sep, "line", 1)
	factor := 0.5
	if unit := bui.BK_unit(); unit > 0 {
		factor = f64(TOOLBAR_GROUP_SPACING) / f64(unit)
	}
	bui.set_num(sep, "factor", factor)
	return sep
}

toolbar_spacer :: proc() -> ^bui.BKNode {
	spacer := label("")
	bui.set_num(spacer, "weight", 1)
	return spacer
}

set_status :: proc(format: string, args: ..any) {
	if app.status == nil {
		return
	}
	s := fmt.bprintf(scratch[:len(scratch) - 1], format, ..args)
	scratch[len(s)] = 0
	bui.set_str(app.status, "text", cstring(&scratch[0]))
}

set_capture_note :: proc(text: string) {
	if app.capture_note == nil {
		return
	}
	buf: [1024]u8
	s := fmt.bprintf(buf[:len(buf) - 1], "%s", text)
	buf[len(s)] = 0
	bui.set_str(app.capture_note, "text", cstring(&buf[0]))
}

update_clock :: proc() {
	if app.timer_label == nil {
		return
	}
	buf: [192]u8
	stats := recorder.session_stats()
	text := app_actions.recording_stats_text(
		buf[:],
		recorder.session_active(),
		recorder.session_seconds(),
		app_actions.Recording_Stats {
			captured_frames = stats.captured_frames,
			encoded_frames = stats.encoded_frames,
			queue_drops = stats.queue_drops,
		},
	)
	buf[len(text)] = 0
	bui.set_str(app.timer_label, "text", cstring(&buf[0]))
}

build_capture :: proc() -> ^bui.BKNode {
	p, body := panel("Capture")
	if body == nil {
		return p
	}
	app.capture_panel = p
	apply_panel_collapsed(p, .Capture)

	targets := bui.node("row")
	bui.set_num(targets, "spacing", 6)
	app.display_toggle = toggle("Display", true)
	app.window_toggle = toggle("Window", false)
	app.area_toggle = toggle("Area", false)
	bui.add(targets, app.display_toggle)
	bui.add(targets, app.window_toggle)
	bui.add(targets, app.area_toggle)
	bui.add(body, targets)

	source_row := bui.node("row")
	bui.set_num(source_row, "spacing", 6)
	app.source_dropdown = dropdown("Source", []cstring{"—"}, 0)
	bui.set_num(app.source_dropdown, "weight", 1)
	bui.add(source_row, app.source_dropdown)
	app.source_refresh = button("Refresh")
	bui.set_num(app.source_refresh, "weight", 0)
	bui.add(source_row, app.source_refresh)
	bui.add(body, source_row)

	area_row := bui.node("row")
	bui.set_num(area_row, "spacing", 6)
	app.area_button = button("Select area")
	bui.set_num(app.area_button, "weight", 0)
	bui.add(area_row, app.area_button)
	app.area_label = label("Area: none")
	bui.set_num(app.area_label, "weight", 1)
	bui.add(area_row, app.area_label)
	bui.add(body, area_row)

	bui.add(body, bui.node("separator"))

	devices := bui.node("row")
	bui.set_num(devices, "spacing", 6)
	app.mic_toggle = toggle("Microphone", true)
	app.system_audio_toggle = toggle("System audio", false)
	app.follow_toggle = toggle("Follow window", true)
	bui.add(devices, app.mic_toggle)
	bui.add(devices, app.system_audio_toggle)
	bui.add(devices, app.follow_toggle)
	bui.add(body, devices)

	audio_row := bui.node("row")
	bui.set_num(audio_row, "spacing", 6)
	app.mic_dropdown = audio_dropdown("Mic", .Capture, settings.app_settings.mic_device)
	bui.set_num(app.mic_dropdown, "weight", 1)
	bui.add(audio_row, app.mic_dropdown)
	app.system_dropdown = audio_dropdown("System", .Playback, settings.app_settings.system_device)
	bui.set_num(app.system_dropdown, "weight", 1)
	bui.add(audio_row, app.system_dropdown)
	app.device_refresh = button("Refresh")
	bui.set_num(app.device_refresh, "weight", 0)
	bui.add(audio_row, app.device_refresh)
	bui.add(body, audio_row)

	bui.add(body, bui.node("separator"))

	app.fps = dropdown("Frame rate", fps_items[:], 1)
	bui.add(body, app.fps)
	app.quality = dropdown("Quality", quality_items[:], 0)
	bui.add(body, app.quality)

	bui.add(body, bui.node("separator"))

	app.record_button = button("Record")
	bui.set_num(app.record_button, "emboss", 1)
	bui.add(body, app.record_button)

	app.timer_label = label("Idle")
	bui.add(body, app.timer_label)

	app.capture_note = label("")
	bui.add(body, app.capture_note)

	return p
}

export_dropdown :: proc(text: cstring, labels: []string, index: int) -> ^bui.BKNode {
	node := dropdown(text, nil, index)
	set_dropdown_items(node, labels)
	bui.set_num(node, "value", f64(index))
	return node
}

build_export :: proc() -> ^bui.BKNode {
	p, body := panel("Export")
	if body == nil {
		return p
	}
	app.export_panel = p
	apply_panel_collapsed(p, .Export)
	app.export_resolution_dropdown = export_dropdown(
		"Resolution",
		export.RESOLUTION_LABELS,
		int(export.resolution_from_name(settings.app_settings.export_resolution)),
	)
	bui.add(body, app.export_resolution_dropdown)
	app.export_fps_dropdown = export_dropdown(
		"Frame rate",
		export.FPS_LABELS,
		int(export.fps_from_name(settings.app_settings.export_fps)),
	)
	bui.add(body, app.export_fps_dropdown)
	app.export_quality_dropdown = export_dropdown(
		"Quality",
		export.QUALITY_LABELS,
		int(export.quality_from_name(settings.app_settings.export_quality)),
	)
	bui.add(body, app.export_quality_dropdown)

	spacer := label("")
	bui.set_num(spacer, "fill", 1)
	bui.add(body, spacer)

	editor.export_progress = bui.node("progress")
	bui.set_num(editor.export_progress, "factor", 0)
	bui.set_num(editor.export_progress, "visible", 0)
	bui.add(body, editor.export_progress)

	editor.export_button = button("Export…")
	bui.set_num(editor.export_button, "emboss", 1)
	bui.add(body, editor.export_button)
	return p
}

build_preview :: proc() -> ^bui.BKNode {
	area := bui.node("frame")
	bui.set_num(area, "padding", 8)
	bui.set_num(area, "fill", 1)

	body := bui.node("column")
	bui.set_num(body, "spacing", 6)
	bui.add(area, body)
	bui.BK_geom_set_manager(body, bui.BK_GEOM_PACK)
	bui.BK_geom_set(body, "fill", 3)
	bui.BK_geom_set(body, "expand", 1)

	title := bui.node("row")
	bui.set_num(title, "spacing", 8)
	bui.add(title, label("Preview"))
	bui.add(title, toolbar_spacer())
	app.preview_quality = dropdown(
		"",
		preview_quality_items[:],
		preview_policy.quality_index(preview_policy.quality_from_name(settings.app_settings.preview_quality)),
	)
	bui.BK_geom_set(app.preview_quality, "reqwidth", 110)
	bui.add(title, app.preview_quality)
	preview_gpu_names_ensure()
	app.preview_gpu = dropdown("GPU", nil, preview_gpu_selected)
	bui.BK_geom_set(app.preview_gpu, "reqwidth", 140)
	preview_gpu_refresh_node()
	bui.add(title, app.preview_gpu)
	bui.add(body, title)

	frame := bui.node("frame")
	bui.set_num(frame, "padding", 0)
	bui.set_num(frame, "fill", 1)
	bui.BK_geom_set_manager(frame, bui.BK_GEOM_PACK)
	bui.BK_geom_set(frame, "reqwidth", 720)
	bui.BK_geom_set(frame, "reqheight", PREVIEW_MIN_HEIGHT)

	preview := bui.node("video")
	bui.add(frame, preview)
	bui.BK_geom_set_manager(preview, bui.BK_GEOM_PACK)
	bui.BK_geom_set(preview, "reqwidth", 720)
	bui.BK_geom_set(preview, "reqheight", PREVIEW_MIN_HEIGHT)
	bui.BK_geom_set(preview, "fill", 3)
	bui.BK_geom_set(preview, "expand", 1)
	editor.preview = preview

	player_node := bui.node("custom")
	bui.add(frame, player_node)
	bui.BK_geom_set_manager(player_node, bui.BK_GEOM_PLACE)
	bui.BK_geom_set(player_node, "relwidth", 1)
	bui.BK_geom_set(player_node, "relheight", 1)
	player_attach(player_node)

	overlay := bui.node("image")
	bui.add(frame, overlay)
	bui.BK_geom_set_manager(overlay, bui.BK_GEOM_PLACE)
	bui.BK_geom_set(overlay, "relwidth", 1)
	bui.BK_geom_set(overlay, "relheight", 1)
	editor.scrub_image = overlay

	scrub_node := bui.node("custom")
	bui.add(frame, scrub_node)
	bui.BK_geom_set_manager(scrub_node, bui.BK_GEOM_PLACE)
	bui.BK_geom_set(scrub_node, "relwidth", 1)
	bui.BK_geom_set(scrub_node, "relheight", 1)
	editor_attach_scrub_frame(scrub_node)
	editor.preview_frame = frame

	bui.add(body, frame)

	transport := bui.node("row")
	bui.set_num(transport, "spacing", 8)

	editor.play_button = icon_button(.Play, "Play")
	bui.add(transport, editor.play_button)

	editor.time_label = label("00:00")
	bui.set_num(editor.time_label, "weight", 0)
	bui.add(transport, editor.time_label)

	editor.length_label = label("/ 00:00")
	bui.set_num(editor.length_label, "weight", 0)
	bui.add(transport, editor.length_label)

	bui.add(transport, toolbar_spacer())

	editor.fit_button = icon_button(.Maximize_2, "Fit timeline")
	bui.add(transport, editor.fit_button)

	app.open_button = icon_button(.Folder_Open, "Open recording")
	bui.add(transport, app.open_button)
	bui.add(body, transport)
	return area
}

build_editor :: proc() -> ^bui.BKNode {
	p, body := panel("Editor timeline")
	if body == nil {
		return p
	}
	app.timeline_panel = p
	apply_panel_collapsed(p, .Timeline)

	controls := bui.node("row")
	bui.set_num(controls, "spacing", f64(TOOLBAR_SPACING))
	bui.BK_geom_set(controls, "reqheight", 28)

	editor.undo_button = icon_button(.Undo_2, "Undo")
	bui.add(controls, editor.undo_button)

	editor.redo_button = icon_button(.Redo_2, "Redo")
	bui.add(controls, editor.redo_button)

	bui.add(controls, toolbar_separator())

	editor.split_button = icon_button(.Scissors, "Split at playhead")
	bui.add(controls, editor.split_button)

	editor.delete_button = icon_button(.Trash_2, "Delete selected clip")
	bui.add(controls, editor.delete_button)

	bui.add(controls, toolbar_separator())

	editor.zoom_out = icon_button(.Zoom_Out, "Zoom out")
	bui.add(controls, editor.zoom_out)

	editor.zoom_in = icon_button(.Zoom_In, "Zoom in")
	bui.add(controls, editor.zoom_in)

	editor.speed_dropdown = bui.node("dropdown")
	bui.set_str(editor.speed_dropdown, "label", "Speed")
	bui.set_items(editor.speed_dropdown, SPEED_LABELS[:])
	bui.set_num(editor.speed_dropdown, "value", 2)
	bui.set_num(editor.speed_dropdown, "weight", 0)
	bui.add(controls, editor.speed_dropdown)

	bui.add(controls, toolbar_separator())

	editor.render_frame_button = icon_button(.Scan, "Render frame")
	bui.add(controls, editor.render_frame_button)

	bui.add(controls, toolbar_separator())

	editor.add_video_button = icon_button(.Film, "Add video track")
	bui.add(controls, editor.add_video_button)

	editor.add_audio_button = icon_button(.Audio_Lines, "Add audio track")
	bui.add(controls, editor.add_audio_button)

	editor.remove_track_button = icon_button(.Square_X, "Remove selected track")
	bui.add(controls, editor.remove_track_button)

	bui.add(controls, toolbar_spacer())

	bui.add(body, controls)

	timeline := bui.node("custom")
	bui.set_num(timeline, "height", 5)
	bui.add(body, timeline)
	editor.timeline_node = timeline

	hint := label("Drag clips to move/reorder · edges trim · headers reorder · + Zoom adds · S split · Del · Ctrl+Z")
	bui.set_num(hint, "font_scale", 0.8)
	bui.set_num(hint, "text_color", 0xFF888888)
	bui.add(body, hint)
	return p
}

Attribute_Slider :: struct {
	param: int,
	label: cstring,
	min:   f64,
	max:   f64,
	value: f64,
}

build_attribute_slot :: proc(
	parent: ^bui.BKNode,
	title: cstring,
	specs: []Attribute_Slider,
) -> Attribute_Slot {
	slot: Attribute_Slot
	slot.section = bui.node("column")
	bui.set_num(slot.section, "spacing", 4)
	bui.add(parent, slot.section)
	bui.add(slot.section, label(title))

	slot.params = bui.node("column")
	bui.set_num(slot.params, "spacing", 4)
	bui.add(slot.section, slot.params)
	for spec in specs {
		if spec.param < 0 || spec.param >= effect.MAX_PARAMS {
			continue
		}
		node := slider(spec.label, spec.min, spec.max, spec.value)
		slot.sliders[spec.param] = node
		bui.add(slot.params, node)
	}

	row := bui.node("row")
	bui.set_num(row, "spacing", 4)
	slot.add = button("Add")
	bui.add(row, slot.add)
	slot.remove = button("Remove")
	bui.add(row, slot.remove)
	bui.add(slot.section, row)
	return slot
}

build_attributes :: proc() -> ^bui.BKNode {
	p, body := panel("Attributes")
	if body == nil {
		return p
	}
	app.attributes_panel = p
	apply_panel_collapsed(p, .Attributes)

	scroll := bui.node("scroll")
	bui.set_num(scroll, "weight", 1)
	bui.add(body, scroll)

	column := bui.node("column")
	bui.set_num(column, "spacing", 6)
	bui.add(scroll, column)

	editor.attributes.target_label = label("Nothing selected")
	bui.add(column, editor.attributes.target_label)

	editor.attributes.empty_label = label("Select a zoom region or a clip with an effect")
	bui.set_num(editor.attributes.empty_label, "font_scale", 0.8)
	bui.add(column, editor.attributes.empty_label)

	zoom := bui.node("column")
	bui.set_num(zoom, "spacing", 4)
	editor.attributes.zoom_section = zoom
	bui.add(column, zoom)

	bui.add(zoom, label("Zoom region"))
	editor.attributes.zoom_amount = slider(
		"Amount",
		model.MIN_ZOOM_AMOUNT,
		model.MAX_ZOOM_AMOUNT,
		model.DEFAULT_ZOOM_AMOUNT,
	)
	bui.add(zoom, editor.attributes.zoom_amount)
	editor.attributes.zoom_instant = toggle("Glide", true)
	bui.add(zoom, editor.attributes.zoom_instant)

	span_row := bui.node("row")
	bui.set_num(span_row, "spacing", 4)
	editor.attributes.zoom_start = number_field("Start", 0, 0, 0)
	bui.set_num(editor.attributes.zoom_start, "weight", 1)
	bui.add(span_row, editor.attributes.zoom_start)
	editor.attributes.zoom_end = number_field("End", 0, 0, 0)
	bui.set_num(editor.attributes.zoom_end, "weight", 1)
	bui.add(span_row, editor.attributes.zoom_end)
	bui.add(zoom, span_row)

	editor.attributes.zoom_remove = button("Remove zoom")
	bui.add(zoom, editor.attributes.zoom_remove)

	clip := bui.node("column")
	bui.set_num(clip, "spacing", 4)
	editor.attributes.clip_section = clip
	bui.add(column, clip)

	bui.add(clip, label("Grade"))
	editor.attributes.exposure = slider(
		"Exposure",
		-f64(effect.GRADE_EXPOSURE_LIMIT),
		f64(effect.GRADE_EXPOSURE_LIMIT),
		0,
	)
	bui.add(clip, editor.attributes.exposure)
	editor.attributes.contrast = slider(
		"Contrast",
		0,
		f64(effect.GRADE_CONTRAST_LIMIT),
		f64(effect.DEFAULT_GRADE.contrast),
	)
	bui.add(clip, editor.attributes.contrast)
	editor.attributes.saturation = slider(
		"Saturation",
		0,
		f64(effect.GRADE_SATURATION_LIMIT),
		f64(effect.DEFAULT_GRADE.saturation),
	)
	bui.add(clip, editor.attributes.saturation)

	effect_row := bui.node("row")
	bui.set_num(effect_row, "spacing", 4)
	editor.attributes.effect_add = button("Add grade")
	bui.add(effect_row, editor.attributes.effect_add)
	editor.attributes.effect_remove = button("Remove effect")
	bui.add(effect_row, editor.attributes.effect_remove)
	bui.add(clip, effect_row)

	editor.attributes.transition = build_attribute_slot(
		column,
		"Transition",
		[]Attribute_Slider {
			{
				param = effect.CROSSFADE_DURATION_PARAM,
				label = "Duration",
				min = f64(effect.CROSSFADE_DURATION_MIN),
				max = f64(effect.CROSSFADE_DURATION_MAX),
				value = f64(effect.DEFAULT_CROSSFADE.duration),
			},
		},
	)
	editor.attributes.camera = build_attribute_slot(
		column,
		"Camera",
		[]Attribute_Slider {
			{
				param = effect.CAMERA_ZOOM_START_PARAM,
				label = "Zoom start",
				min = f64(effect.CAMERA_ZOOM_MIN),
				max = f64(effect.CAMERA_ZOOM_MAX),
				value = f64(effect.DEFAULT_CAMERA.zoom_start),
			},
			{
				param = effect.CAMERA_ZOOM_END_PARAM,
				label = "Zoom end",
				min = f64(effect.CAMERA_ZOOM_MIN),
				max = f64(effect.CAMERA_ZOOM_MAX),
				value = f64(effect.DEFAULT_CAMERA.zoom_end),
			},
			{
				param = effect.CAMERA_CENTRE_X_PARAM,
				label = "Centre X",
				min = f64(effect.CAMERA_CENTRE_MIN),
				max = f64(effect.CAMERA_CENTRE_MAX),
				value = f64(effect.DEFAULT_CAMERA.centre_x),
			},
			{
				param = effect.CAMERA_CENTRE_Y_PARAM,
				label = "Centre Y",
				min = f64(effect.CAMERA_CENTRE_MIN),
				max = f64(effect.CAMERA_CENTRE_MAX),
				value = f64(effect.DEFAULT_CAMERA.centre_y),
			},
		},
	)

	bui.add(column, bui.node("separator"))
	editor.attributes.zoom_add = button("Add zoom at playhead")
	bui.add(column, editor.attributes.zoom_add)

	return p
}

build_ui :: proc() -> ^bui.BKNode {
	root := bui.node("column")
	bui.set_num(root, "padding", 10)
	bui.set_num(root, "spacing", 8)

	header := bui.node("row")
	bui.set_num(header, "spacing", 8)
	title := label(APP_TITLE)
	bui.set_num(title, "weight", 0)
	bui.add(header, title)

	editor.open_project_button = icon_button(.Folder_Open, "Open project")
	bui.add(header, editor.open_project_button)

	editor.save_button = icon_button(.Save, "Save project")
	bui.add(header, editor.save_button)

	bui.add(header, toolbar_spacer())

	app.output_dropdown = audio_dropdown("Output", .Playback, settings.app_settings.output_device)
	bui.set_num(app.output_dropdown, "weight", 0)
	bui.add(header, app.output_dropdown)
	app.theme_button = icon_button(
		app.dark ? .Sun : .Moon,
		app.dark ? "Light theme" : "Dark theme",
	)
	bui.add(header, app.theme_button)
	bui.add(root, header)

	body := bui.node("row")
	bui.set_num(body, "spacing", 8)
	bui.set_num(body, "fill", 1)

	sidebar := bui.node("column")
	bui.set_num(sidebar, "spacing", 8)
	bui.BK_geom_set(sidebar, "reqwidth", 320)
	bui.set_num(sidebar, "weight", 0)

	capture := build_capture()
	bui.set_num(capture, "weight", 0)
	bui.add(sidebar, capture)

	export_panel := build_export()
	bui.set_num(export_panel, "weight", 2)
	bui.add(sidebar, export_panel)
	bui.add(body, sidebar)

	right := bui.node("column")
	bui.set_num(right, "spacing", 0)
	bui.set_num(right, "weight", 1)
	bui.add(right, build_preview())
	bui.add(right, editor_build_grip())
	bui.add(right, build_editor())
	bui.add(body, right)

	attributes := build_attributes()
	bui.BK_geom_set(attributes, "reqwidth", 260)
	bui.set_num(attributes, "weight", 0)
	bui.add(body, attributes)
	bui.add(root, body)

	footer := bui.node("row")
	bui.set_num(footer, "spacing", 8)
	app.status = label("Ready")
	bui.set_num(app.status, "weight", 1)
	bui.add(footer, app.status)
	bui.add(footer, label("BUI"))
	app.version = label(bui.BK_version_string())
	bui.add(footer, app.version)
	bui.add(root, footer)

	return root
}

set_dropdown_items :: proc(node: ^bui.BKNode, labels: []string) {
	if node == nil {
		return
	}
	if len(labels) == 0 {
		bui.set_items(node, nil)
		bui.set_num(node, "value", 0)
		return
	}
	bufs := make([][]u8, len(labels))
	cstrs := make([]cstring, len(labels))
	for text, i in labels {
		buf := make([]u8, len(text) + 1)
		copy(buf, text)
		buf[len(text)] = 0
		bufs[i] = buf
		cstrs[i] = cstring(raw_data(buf))
	}
	bui.set_items(node, cstrs)
	for buf in bufs {
		delete(buf)
	}
	delete(bufs)
	delete(cstrs)
}

audio_dropdown_items :: proc(devices: []Audio_Device) -> []string {
	labels := make([]string, len(devices) + 1, context.temp_allocator)
	labels[0] = "System default"
	for device, index in devices {
		labels[index + 1] = device.name
	}
	return labels
}

populate_audio_dropdown :: proc(node: ^bui.BKNode, kind: Audio_Device_Kind, selected: string) -> int {
	if node == nil {
		return 0
	}

	devices := audio_devices_list(kind)
	defer audio_devices_free(devices)

	labels := audio_dropdown_items(devices)
	selected_index, _ := app_actions.device_refresh_choice(selected, labels[1:])
	set_dropdown_items(node, labels)
	return selected_index
}

audio_dropdown :: proc(text: cstring, kind: Audio_Device_Kind, selected: string) -> ^bui.BKNode {
	node := dropdown(text, nil, 0)
	bui.set_num(node, "value", f64(populate_audio_dropdown(node, kind, selected)))
	return node
}

refresh_audio_dropdown :: proc(node: ^bui.BKNode, kind: Audio_Device_Kind, selected: string) -> bool {
	if node == nil {
		return false
	}

	devices := audio_devices_list(kind)
	defer audio_devices_free(devices)

	labels := audio_dropdown_items(devices)
	index, keep_current := app_actions.device_refresh_choice(selected, labels[1:])
	if keep_current {
		return false
	}
	set_dropdown_items(node, labels)
	bui.set_num(node, "value", f64(index))
	resolved := index == 0 ? "" : labels[index]
	if !strings.equal_fold(resolved, selected) {
		if kind == .Capture {
			_ = settings.settings_set_mic(resolved)
		} else {
			_ = settings.settings_set_system(resolved)
		}
	}
	return true
}

refresh_audio_devices :: proc() {
	mic_refreshed := refresh_audio_dropdown(app.mic_dropdown, .Capture, settings.app_settings.mic_device)
	system_refreshed := refresh_audio_dropdown(
		app.system_dropdown,
		.Playback,
		settings.app_settings.system_device,
	)
	if !mic_refreshed && !system_refreshed {
		set_status("%s", app_actions.NO_AUDIO_DEVICES)
	} else {
		set_status("Audio devices refreshed")
	}
}

audio_choice_name :: proc(kind: Audio_Device_Kind, index: int) -> string {
	if index <= 0 {
		return ""
	}

	devices := audio_devices_list(kind)
	defer audio_devices_free(devices)

	device_index := index - 1
	if device_index >= len(devices) {
		return ""
	}
	return strings.clone(devices[device_index].name)
}

focus_main_window :: proc() {
	if app.win == nil {
		return
	}
	handle := bui.BK_window_handle(app.win)
	if handle != nil {
		_ = win32.SetForegroundWindow(win32.HWND(handle))
	}
}

when SUITE_ENABLED {
	expose_test_window :: proc() {
		if app.win == nil {
			return
		}
		handle := bui.BK_window_handle(app.win)
		if handle == nil {
			return
		}
		hwnd := win32.HWND(handle)
		_ = win32.ShowWindow(hwnd, win32.SW_RESTORE)
		_ = win32.SetWindowPos(
			hwnd,
			win32.HWND_TOPMOST,
			0,
			0,
			0,
			0,
			win32.SWP_NOMOVE | win32.SWP_NOSIZE | win32.SWP_SHOWWINDOW,
		)
		_ = win32.SetForegroundWindow(hwnd)
	}
}

update_area_label :: proc() {
	if app.area_label == nil {
		return
	}
	buf: [128]u8
	text := "Area: none"
	if app.area_valid {
		text = fmt.bprintf(buf[:len(buf) - 1], "Area: %dx%d at %d,%d", app.area.w, app.area.h, app.area.x, app.area.y)
		buf[len(text)] = 0
	}
	bui.set_str(app.area_label, "text", cstring(raw_data(text)))
}

update_source_items :: proc() {
	if app.source_dropdown == nil {
		return
	}

	labels: [dynamic]string
	switch app.source_mode {
	case .Display:
		for display in app.displays {
			append(&labels, fmt.aprintf("%s", display.name))
		}
		if len(labels) == 0 {
			append(&labels, fmt.aprintf("No displays found"))
		}
		app.display_choice = app_actions.clamp_choice(app.display_choice, len(app.displays))
	case .Window:
		for window in app.windows {
			append(&labels, fmt.aprintf("%s  (%dx%d)", window.title, window.rect.w, window.rect.h))
		}
		if len(labels) == 0 {
			append(&labels, fmt.aprintf("No windows found"))
		}
		app.window_choice = app_actions.clamp_choice(app.window_choice, len(app.windows))
	case .Area:
		append(&labels, fmt.aprintf("Use Select area"))
	}

	set_dropdown_items(app.source_dropdown, labels[:])
	for label in labels {
		delete(label)
	}
	delete(labels)

	choice := app.display_choice
	if app.source_mode == .Window {
		choice = app.window_choice
	} else if app.source_mode == .Area {
		choice = 0
	}
	bui.set_num(app.source_dropdown, "value", f64(choice))
	update_area_label()
}

refresh_sources :: proc() {
	previous_display := i64(-1)
	if len(app.displays) > 0 {
		active := app_actions.clamp_choice(app.display_choice, len(app.displays))
		previous_display = i64(app.displays[active].index)
	}
	previous_window := i64(-1)
	if len(app.windows) > 0 {
		active := app_actions.clamp_choice(app.window_choice, len(app.windows))
		previous_window = i64(uintptr(app.windows[active].hwnd))
	}

	if app.displays != nil {
		recorder.free_displays(app.displays)
		app.displays = nil
	}
	if app.windows != nil {
		recorder.free_windows(app.windows)
		app.windows = nil
	}

	app.displays = recorder.list_displays()
	app.windows = recorder.list_windows()

	display_ids := make([]i64, len(app.displays), context.temp_allocator)
	for display, index in app.displays {
		display_ids[index] = i64(display.index)
	}
	app.display_choice = app_actions.refreshed_choice(previous_display, display_ids)

	window_ids := make([]i64, len(app.windows), context.temp_allocator)
	for window, index in app.windows {
		window_ids[index] = i64(uintptr(window.hwnd))
	}
	app.window_choice = app_actions.refreshed_choice(previous_window, window_ids)

	update_source_items()
	set_status("Found %d display(s), %d window(s)", len(app.displays), len(app.windows))
}

selected_source :: proc() -> (source: recorder.Source, ok: bool) {
	index, ready := app_actions.source_index(
		app.source_mode,
		app.display_choice,
		len(app.displays),
		len(app.windows),
		app.area_valid,
	)
	if !ready {
		return {}, false
	}
	switch app.source_mode {
	case .Display:
		return {kind = .Display, display_index = app.displays[index].index}, true
	case .Window:
		follow := app.follow_toggle != nil && bui.get_num(app.follow_toggle, "value") != 0
		return recorder.source_from_window(app.windows[index].hwnd, follow), true
	case .Area:
		return recorder.source_from_area(app.area), true
	}
	return {}, false
}

choose_area :: proc() {
	rect, ok := select_area()
	if ok {
		app.area = rect
		app.area_valid = true
		if app.source_mode != .Area {
			select_target(app.area_toggle)
		}
		set_status("Area selected: %dx%d at %d,%d", rect.w, rect.h, rect.x, rect.y)
		update_source_items()
	} else {
		set_status("Area selection cancelled")
	}
	focus_main_window()
}

ask_path :: proc(
	title: cstring,
	mode: c.int,
	filters: []cstring,
	dir: cstring = nil,
	initial: cstring = nil,
) -> (
	path: string,
	ok: bool,
) {
	paths: [^]cstring
	count := bui.BK_file_dialog(
		title,
		mode,
		dir,
		initial,
		len(filters) > 0 ? raw_data(filters) : nil,
		c.int(len(filters)),
		0,
		&paths,
	)
	if count > 0 && paths != nil && paths[0] != nil {
		path = strings.clone(string(paths[0]))
		ok = true
	}
	if paths != nil {
		bui.BK_file_dialog_free(paths)
	}
	focus_main_window()
	return
}

confirm_discard :: proc() -> bool {
	if !editor.dirty {
		return true
	}
	text: [64]u16
	caption: [16]u16
	win32.utf8_to_utf16_buf(text[:], "Discard unsaved changes?")
	win32.utf8_to_utf16_buf(caption[:], "Cap Studio")
	parent: win32.HWND
	if app.win != nil {
		if handle := bui.BK_window_handle(app.win); handle != nil {
			parent = win32.HWND(handle)
		}
	}
	result := win32.MessageBoxW(
		parent,
		cast(win32.LPCWSTR)&text[0],
		cast(win32.LPCWSTR)&caption[0],
		win32.MB_YESNO | win32.MB_ICONWARNING,
	)
	return result == win32.IDYES
}

open_recording :: proc() {
	filters := [2]cstring{"Video\t*.mp4 *.mov", "All files\t*"}
	if path, ok := ask_path("Open recording", 0, filters[:]); ok {
		defer delete(path)
		if !confirm_discard() {
			return
		}
		editor_load(path)
		set_status("Opened %s", string(filepath.base(path)))
	}
}

open_project :: proc() {
	filters := [2]cstring{"Odin project\t*.capodin.json", "All files\t*"}
	if path, ok := ask_path(
		"Open project",
		0,
		filters[:],
		strings.clone_to_cstring(settings.app_settings.last_open_dir, context.temp_allocator),
	); ok {
		defer delete(path)
		_ = settings.settings_set_last_open_dir(project_io.remembered_dir_for(path, context.temp_allocator))
		if !confirm_discard() {
			return
		}
		editor_open_project(path)
	}
}

save_project :: proc() {
	if editor.project_path != "" {
		_ = editor_save_project(editor.project_path)
		focus_main_window()
		return
	}

	filters := [2]cstring{"Cap Odin project\t*.capodin.json", "All files\t*"}
	initial := fmt.aprintf("%s.capodin.json", editor.project_name)
	defer delete(initial)
	if path, ok := ask_path(
		"Save project",
		1,
		filters[:],
		strings.clone_to_cstring(settings.app_settings.last_open_dir, context.temp_allocator),
		strings.clone_to_cstring(initial, context.temp_allocator),
	); ok {
		defer delete(path)
		suffixed := project_io.ensure_project_path(path)
		defer delete(suffixed)
		_ = settings.settings_set_last_open_dir(project_io.remembered_dir_for(suffixed, context.temp_allocator))
		_ = editor_save_project(suffixed)
	}
}

apply_recording_result :: proc(path, err: string) {
	defer delete(path)
	defer delete(err)
	bui.set_str(app.record_button, "text", "Record")
	note := recorder.session_note()
	if err != "" || path != "" {
		note_buf: [1024]u8
		set_capture_note(app_actions.capture_note_text(note_buf[:], err, note))
	}
	if err != "" {
		set_status("Recording failed: %s", err)
	} else if path != "" {
		if editor.dirty && !confirm_discard() {
			set_status("Saved %s; kept the current project", string(filepath.base(path)))
			update_clock()
			return
		}
		editor_load(path)
		if note != "" {
			set_status("Saved %s — %s", string(filepath.base(path)), note)
		} else {
			set_status("Saved %s", string(filepath.base(path)))
		}
	}
	update_clock()
}

poll_recording :: proc() {
	if recorder.session_capture_failed() &&
	   recorder.session_active() &&
	   !recorder.session_stop_pending() {
		if recorder.session_stop_begin() {
			bui.set_str(app.record_button, "text", "Saving…")
			error_text := recorder.session_capture_error_text()
			if error_text != "" {
				set_status("Capture stopped: %s", error_text)
				note_buf: [1024]u8
				set_capture_note(fmt.bprintf(note_buf[:len(note_buf) - 1], "Capture stopped: %s", error_text))
			} else {
				set_status("Capture stopped")
				set_capture_note("Capture stopped")
			}
		} else {
			path, err := recorder.session_stop()
			apply_recording_result(path, err)
			return
		}
	}
	switch recorder.session_finalize_poll() {
	case .Done:
		path, err := recorder.session_finalize_take()
		apply_recording_result(path, err)
	case .Running:
		set_status("Saving the recording…")
	case .None:
	}
}

toggle_recording :: proc() {
	if recorder.session_active() {
		if !recorder.session_stop_begin() {
			if recorder.session_stop_pending() {
				set_status("The recording is still being saved")
				return
			}
			path, err := recorder.session_stop()
			apply_recording_result(path, err)
			return
		}
		bui.set_str(app.record_button, "text", "Saving…")
	} else {
		source, source_ok := selected_source()
		if !source_ok {
			set_status("%s", app_actions.missing_source_status(app.source_mode))
			set_capture_note(app_actions.missing_source_status(app.source_mode))
			return
		}

		fps_preset := 0
		if app.fps != nil {
			fps_preset = int(bui.get_num(app.fps, "value"))
		}
		quality_preset := 0
		if app.quality != nil {
			quality_preset = int(bui.get_num(app.quality, "value"))
		}
		mic := app.mic_toggle == nil || bui.get_num(app.mic_toggle, "value") != 0
		system_audio := app.system_audio_toggle != nil && bui.get_num(app.system_audio_toggle, "value") != 0
		capture := capture_options.from_ui(fps_preset, quality_preset, mic, system_audio)
		title := recorder.source_title(source)
		defer delete(title)

		record_options := recorder.Start_Options {
			fps              = capture.fps,
			source           = source,
			mic              = capture.mic,
			system_audio     = capture.system_audio,
			max_height       = capture.max_height,
			mic_device       = settings.app_settings.mic_device,
			system_device    = settings.app_settings.system_device,
			encoder_stall_ms = record_stall_ms,
		}
		_, err := recorder.session_start(record_options)
		if err != "" {
			set_status("Record failed: %s", err)
			note_buf: [1024]u8
			set_capture_note(fmt.bprintf(note_buf[:len(note_buf) - 1], "Record failed: %s", err))
			update_clock()
			return
		}
		set_capture_note("")
		bui.set_str(app.record_button, "text", "Stop")
		width, height := recorder.session_size()
		set_status(
			"Recording %s — %s %dx%d",
			title,
			recorder.session_encoder_name(),
			width,
			height,
		)
	}
	update_clock()
}

toggle_theme :: proc() {
	app.dark = !app.dark
	if app.dark {
		bui.BK_set_theme("dark")
	} else {
		bui.BK_set_theme("light")
	}
	icon_cache_rebuild()
	icon_set(app.theme_button, app.dark ? .Sun : .Moon)
	bui.set_str(app.theme_button, "description", app.dark ? "Light theme" : "Dark theme")
	apply_window_theme(app.win, app.dark)
}

quality_name :: proc(index: int) -> cstring {
	if index >= 0 && index < len(quality_items) {
		return quality_items[index]
	}
	return "unknown"
}

fps_name :: proc(index: int) -> cstring {
	if index >= 0 && index < len(fps_items) {
		return fps_items[index]
	}
	return "unknown"
}

select_target :: proc(selected: ^bui.BKNode) {
	if selected == app.display_toggle {
		app.source_mode = .Display
	} else if selected == app.window_toggle {
		app.source_mode = .Window
	} else if selected == app.area_toggle {
		app.source_mode = .Area
	}
	bui.set_num(app.display_toggle, "value", selected == app.display_toggle ? f64(1) : f64(0))
	bui.set_num(app.window_toggle, "value", selected == app.window_toggle ? f64(1) : f64(0))
	bui.set_num(app.area_toggle, "value", selected == app.area_toggle ? f64(1) : f64(0))
	update_source_items()
	switch app.source_mode {
	case .Display:
		if len(app.displays) > 0 {
			index := clamp(app.display_choice, 0, len(app.displays) - 1)
			set_status("Capture source: %s", app.displays[index].name)
		}
	case .Window:
		if len(app.windows) > 0 {
			index := clamp(app.window_choice, 0, len(app.windows) - 1)
			set_status("Capture source: %s", app.windows[index].title)
		} else {
			set_status("No windows found — use Refresh")
		}
	case .Area:
		if app.area_valid {
			set_status("Capture source: area %dx%d at %d,%d", app.area.w, app.area.h, app.area.x, app.area.y)
		} else {
			set_status("Use Select area to choose a region")
		}
	}
}

on_change :: proc(node: ^bui.BKNode, value: f64) {
	if kind, ok := panel_for_node(node); ok {
		_ = settings.settings_set_panel_collapsed(kind, value == 0)
		return
	}
	if node == app.quality {
		set_status("Quality set to %s", string(quality_name(int(value))))
	} else if node == app.fps {
		set_status("Frame rate set to %s", string(fps_name(int(value))))
	} else if node == app.preview_gpu {
		if len(preview_gpu_names) == 0 {
			return
		}
		index := clamp(int(value), 0, len(preview_gpu_names) - 1)
		name := preview_gpu_names[index]
		stored := index == 0 ? "auto" : name
		_ = settings.settings_set_preview_gpu(stored)
		set_status("Preview GPU: %s (applies on restart)", name)
	} else if node == app.preview_quality {
		index := clamp(int(value), 0, len(preview_quality_items) - 1)
		quality := preview_policy.quality_from_index(index)
		_ = settings.settings_set_preview_quality(preview_policy.quality_name(quality))
		player_set_preview_quality(quality)
		if player_playing() {
			set_status("Preview quality: %s (applies on next play)", string(preview_quality_items[index]))
		} else {
			editor_show_time(editor.playhead, true)
			set_status("Preview quality: %s", string(preview_quality_items[index]))
		}
	} else if node == app.export_resolution_dropdown {
		labels := export.RESOLUTION_LABELS
		index := clamp(int(value), 0, len(labels) - 1)
		preset := export.resolution_from_name(labels[index])
		_ = settings.settings_set_export_resolution(export.resolution_name(preset))
		set_status("Export resolution: %s", labels[index])
	} else if node == app.export_fps_dropdown {
		labels := export.FPS_LABELS
		index := clamp(int(value), 0, len(labels) - 1)
		preset := export.fps_from_name(labels[index])
		_ = settings.settings_set_export_fps(export.fps_name(preset))
		set_status("Export frame rate: %s", labels[index])
	} else if node == app.export_quality_dropdown {
		labels := export.QUALITY_LABELS
		index := clamp(int(value), 0, len(labels) - 1)
		preset := export.quality_from_name(labels[index])
		_ = settings.settings_set_export_quality(export.quality_name(preset))
		set_status("Export quality: %s", labels[index])
	} else if node == app.mic_toggle {
		set_status("Microphone %s", value != 0 ? "enabled" : "disabled")
	} else if node == app.system_audio_toggle {
		set_status("System audio %s", value != 0 ? "enabled" : "disabled")
	} else if node == app.follow_toggle {
		set_status("Window capture %s", value != 0 ? "follows the window" : "uses the screen region")
	} else if node == app.output_dropdown {
		name := audio_choice_name(.Playback, int(value))
		defer {
			if name != "" {
				delete(name)
			}
		}
		_ = settings.settings_set_output(name)
		set_status("Output device: %s", name == "" ? "system default" : name)
	} else if node == app.mic_dropdown {
		name := audio_choice_name(.Capture, int(value))
		defer {
			if name != "" {
				delete(name)
			}
		}
		_ = settings.settings_set_mic(name)
		set_status("Microphone: %s", name == "" ? "system default" : name)
	} else if node == app.system_dropdown {
		name := audio_choice_name(.Playback, int(value))
		defer {
			if name != "" {
				delete(name)
			}
		}
		_ = settings.settings_set_system(name)
		set_status("System audio: %s", name == "" ? "system default" : name)
	} else if node == app.display_toggle || node == app.window_toggle || node == app.area_toggle {
		select_target(node)
	} else if node == app.source_dropdown {
		switch app.source_mode {
		case .Display:
			app.display_choice = app_actions.clamp_choice(int(value), len(app.displays))
			if len(app.displays) > 0 {
				set_status("Capture source: %s", app.displays[app.display_choice].name)
			}
		case .Window:
			app.window_choice = app_actions.clamp_choice(int(value), len(app.windows))
			if len(app.windows) > 0 {
				set_status("Capture source: %s", app.windows[app.window_choice].title)
			}
		case .Area:
		}
	} else if node == editor.speed_dropdown {
		editor_set_speed(int(value))
	} else if editor_attributes_change(node, value) {
		return
	}
}

on_click :: proc(node: ^bui.BKNode) {
	diag_mark_ui()
	diag_mark_stage(.Click)
	if node != nil {
		diag_log("click %p %s", node, bui.BK_node_type(node))
	}
	if node == app.record_button {
		diag_log("click record")
		toggle_recording()
	} else if node == app.theme_button {
		diag_log("click theme")
		toggle_theme()
	} else if node == app.source_refresh {
		refresh_sources()
	} else if node == app.device_refresh {
		refresh_audio_devices()
	} else if node == app.area_button {
		choose_area()
	} else if node == app.open_button {
		open_recording()
	} else if node == editor.play_button {
		editor_toggle_play()
	} else if node == editor.fit_button {
		editor_fit()
	} else if node == editor.zoom_in {
		editor_zoom_center(1.0 / 1.5)
	} else if node == editor.zoom_out {
		editor_zoom_center(1.5)
	} else if node == editor.split_button {
		editor_split_at_playhead()
	} else if node == editor.delete_button {
		editor_delete_selected()
	} else if node == editor.undo_button {
		editor_undo()
	} else if node == editor.redo_button {
		editor_redo()
	} else if node == editor.add_video_button {
		editor_add_track(.Media)
	} else if node == editor.add_audio_button {
		editor_add_track(.Audio)
	} else if node == editor.remove_track_button {
		editor_remove_track(editor.selected_track)
	} else if editor_attributes_click(node) {
		return
	} else if node == editor.open_project_button {
		open_project()
	} else if node == editor.save_button {
		save_project()
	} else if node == editor.export_button {
		if !export_job_active() {
			export_timeline()
		}
	} else if node == editor.render_frame_button {
		render_frame_action()
	}
}

emit :: proc "c" (_: rawptr, node: ^bui.BKNode, kind: c.int, ref: rawptr, a: f64, _: f64) {
	context = runtime.default_context()
	switch kind {
	case bui.BK_EV_CLICK:
		on_click(node)
	case bui.BK_EV_CHANGE:
		on_change(node, a)
	case bui.BK_EV_CALL:
		index := int(uintptr(ref)) - 1
		if index >= 0 && index < len(editor_state.SHORTCUTS) {
			_ = editor_execute_action(editor_state.SHORTCUTS[index].action, node)
		}
	case:
	}
}

on_timer :: proc "c" (_: rawptr, win: ^bui.BKWindow, _: c.int) {
	context = runtime.default_context()
	diag_mark_ui()
	diag_subclass_window(win)
	diag_state_counter += 1
	if editor.transport.playing || diag_state_counter % 5 == 0 {
		diag_window_state(win)
	}
	poll_recording()
	when SUITE_ENABLED {
		if player_test_tick(win) {
			return
		}
		if av_sync_tick(win) {
			return
		}
	}
	if player_seek_pending() && !player_playing() && win != nil {
		player_update()
		bui.BK_window_render_now(win)
		if player_seek_pending() {
			bui.BK_window_timer(win, 16)
		}
		return
	}
	when SUITE_ENABLED {
		if rate_test_tick(win) {
			return
		}
	}
	if recorder.session_active() {
		update_clock()
	}
	editor_autosave_tick()
	export_job_update()
	proxy_job_update()
	if win != nil {
		fast := export_job_active() || recorder.session_stop_pending()
		bui.BK_window_timer(win, fast ? 250 : 1000)
	}
	diag_mark_stage(.Idle)
}

on_frame :: proc "c" (_: rawptr, win: ^bui.BKWindow) {
	context = runtime.default_context()
	diag_mark_ui()
	diag_subclass_window(win)
	if editor.transport.playing {
		input_pump(win)
	}
	when SUITE_ENABLED {
		if player_test_active {
			_ = player_test_tick(nil)
		}
		if av_sync_active {
			_ = av_sync_tick(nil)
		}
		if rate_test_active {
			_ = rate_test_tick(nil)
		}
	}
	if editor.transport.playing {
		bui.BK_window_request_frame(win, 1)
	}
	diag_mark_stage(.Idle)
}

on_focus :: proc "c" (_: rawptr, win: ^bui.BKWindow, active: c.int) {
	context = runtime.default_context()
	diag_log("window focus active=%v playing=%v", active != 0, editor.transport.playing)
	if active == 0 && editor.transport.playing && !headless_playback {
		diag_log("window focus lost; pausing playback")
		editor_pause()
	}
}

on_close :: proc "c" (_: rawptr, _: ^bui.BKWindow) -> c.int {
	context = runtime.default_context()
	return confirm_discard() ? 1 : 0
}

shutdown_editor_services :: proc() {
	export_job_shutdown()
	editor_unload()
	decode_stop()
	preview_audio_shutdown()
	player_shutdown()
}

startup_fatal :: proc(message: string) {
	when SUITE_ENABLED {
		fmt.eprintf("cap-studio: %s\n", message)
	} else {
		text: [512]u16
		caption: [32]u16
		win32.utf8_to_utf16_buf(text[:], message)
		win32.utf8_to_utf16_buf(caption[:], "Cap Studio")
		_ = win32.MessageBoxW(
			nil,
			cast(win32.LPCWSTR)&text[0],
			cast(win32.LPCWSTR)&caption[0],
			win32.MB_OK | win32.MB_ICONERROR,
		)
	}
	os.exit(1)
}

window_wait_gpu :: proc(win: ^bui.BKWindow, timeout_ms: int) -> bool {
	start := time.now()
	for time.duration_milliseconds(time.since(start)) < f64(timeout_ms) {
		if bui.BK_window_gpu(win) != 0 {
			return true
		}
		_ = bui.BK_window_pump()
		bui.BK_window_render_now(win)
		time.sleep(1 * time.Millisecond)
	}
	return bui.BK_window_gpu(win) != 0
}

shutdown_app_window :: proc() {
	if recorder.session_active() || recorder.session_stop_pending() {
		path, err := recorder.session_stop()
		delete(path)
		delete(err)
	}
	shutdown_editor_services()
	if app.win != nil {
		bui.BK_window_free(app.win)
		app.win = nil
	}
	bui.BK_context_free(app.ctx)
	bui.BK_node_free(app.root)
	icon_shutdown()
	app.ctx = nil
	app.root = nil
	preview_gpu_names_destroy()
	mf.shutdown_device()
	settings.settings_destroy()
}

preview_gpu_startup_error :: proc(list_err: string) {
	available := strings.builder_make()
	defer strings.builder_destroy(&available)
	for info, i in preview_gpu_adapters {
		if i > 0 {
			fmt.sbprint(&available, ", ")
		}
		fmt.sbprintf(&available, "%s (%d MB%s)", info.name, info.vram_mb, info.software ? ", software" : "")
	}
	if list_err != "" {
		if len(preview_gpu_adapters) > 0 {
			fmt.sbprint(&available, "; ")
		}
		fmt.sbprint(&available, list_err)
	} else if len(preview_gpu_adapters) == 0 {
		fmt.sbprint(&available, "none")
	}
	message := fmt.aprintf(
		"Cap Studio could not use the preview GPU \"%s\": no matching adapter. Available adapters: %s. Change Preview GPU in settings.",
		settings.app_settings.preview_gpu,
		strings.to_string(available),
	)
	defer delete(message)
	startup_fatal(message)
}

apply_preview_gpu_preference :: proc(explicit_adapter: int) {
	infos, list_err := mf.adapter_list()
	if infos != nil {
		preview_gpu_adapters = infos
	}
	adapters := make([]render.Adapter, len(preview_gpu_adapters))
	defer delete(adapters)
	for info, i in preview_gpu_adapters {
		adapters[i] = render.Adapter{
			index = info.index,
			name = info.name,
			vendor_id = info.vendor_id,
			vram_mb = info.vram_mb,
			software = info.software,
		}
	}
	stored_index, resolution := render.resolve_adapter_index(adapters, settings.app_settings.preview_gpu)
	resolved := explicit_adapter
	auto_selected := false
	if resolved < 0 {
		if resolution == .Unmatched {
			preview_gpu_startup_error(list_err)
			return
		}
		resolved = stored_index
		auto_selected = resolution == .Auto
	}
	if resolved >= 0 {
		mf.configure_adapter(resolved)
	}
	preview_gpu_names_build(resolved, auto_selected)
}

main :: proc() {
	_ = win32.SetProcessDpiAwarenessContext(win32.DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2)
	when SUITE_ENABLED {
		defer harness.test_finish_process()
	}
	opts := options.from_env()
	defer options.destroy(&opts)
	app.export_bpp = opts.export_bpp
	ffmpeg.configure(opts.ffmpeg, opts.ffprobe, opts.encoder)
	settings.configure(opts.settings_path)
	diag_configure(opts.diag)
	mf.configure_adapter(opts.mf_adapter)
	mf.configure_scrub_nv12(opts.scrub_nv12)
	if opts.proxy_encoder != "" && !policy.proxy_encoder_recognized(opts.proxy_encoder) {
		fmt.eprintfln("warning: CAP_PROXY_ENCODER=%s is not recognized; falling back to x264 (valid: x264, libx264, mf, h264_mf)", opts.proxy_encoder)
	}
	proxy_gpu.configure_encoder(policy.parse_proxy_encoder(opts.proxy_encoder))
	record_stall_ms = opts.record_stall_ms
	settings.settings_load()
	quality := preview_policy.quality_from_name(settings.app_settings.preview_quality)
	player_configure(opts.playback, opts.preview_width, quality, opts.player_stage, opts.cut_timing)
	audio_devices_install()
	defer audio_shutdown()

	parsed := cli.parse(os.args)
	if parsed.unknown != "" {
		fmt.eprintfln("cli: unknown argument %s", parsed.unknown)
		fmt.eprintln("run --list-tests for the registry")
		os.exit(2)
	}
	if !harness.set_gates(parsed.args.gates[:parsed.args.gate_count]) {
		os.exit(2)
	}
	harness.set_deny_skips(parsed.args.deny_skips)
	ui_test_name := ""

	switch parsed.command {
	case .Select_Area:
		rect, ok := select_area()
		if ok {
			fmt.println("AREA", rect.x, rect.y, rect.w, rect.h)
		} else {
			fmt.println("CANCELLED")
		}
		return
	case .Export_Child:
		export_bpp := parsed.args.export_bpp
		if export_bpp <= 0 {
			export_bpp = opts.export_bpp
		}
		code, export_err := export_gpu.run_project(
			parsed.export_project,
			parsed.export_output,
			export_bpp,
			parsed.child_pipe,
			parsed.args.export_width,
			parsed.args.export_height,
			parsed.args.export_fps,
			parsed.args.export_fps_d,
		)
		if export_err != "" {
			fmt.eprintfln("%s%s", export.CHILD_ERROR_PREFIX, export_err)
		}
		if code != 0 {
			os.exit(code)
		}
		return
	case .Render_Frame:
		code, frame_err := export_gpu.render_frame_project(
			parsed.render_project,
			parsed.render_output,
			parsed.render_time,
			parsed.child_pipe,
		)
		if frame_err != "" {
			fmt.eprintfln("%s%s", export.CHILD_ERROR_PREFIX, frame_err)
		}
		if code != 0 {
			os.exit(code)
		}
		return
	case .List_Tests, .Run_Suite, .Run_Test:
		when SUITE_ENABLED {
			switch parsed.command {
			case .List_Tests:
				if !validate_registry() {
					os.exit(2)
				}
				if parsed.json {
					if !harness.test_list_json(2, &parsed.args) {
						os.exit(2)
					}
				} else {
					harness.test_list(2, parsed.args.list_all)
				}
				return
			case .Run_Suite:
				if !run_app_suite(&parsed.args, os.args[0]) {
					os.exit(1)
				}
				return
			case .Run_Test:
				if dispatch_test(&parsed.args) == .Done {
					return
				}
				ui_test_name = parsed.args.name
				headless_playback = !ui_test_needs_window(ui_test_name)
			case .Select_Area, .Set_Output, .Set_Mic, .Set_System, .Ui, .Export_Child, .Render_Frame:
			}
		} else {
			_ = ui_test_name
			fmt.eprintln("cli: this build has no test suite; use build.ps1 -Suite for --list-tests, --run-suite and --test")
			os.exit(2)
		}
	case .Set_Output:
		if !settings.settings_set_output(parsed.setting) {
			fmt.eprintln("could not save the output device setting")
		} else {
			fmt.println("output device:", parsed.setting)
		}
		return
	case .Set_Mic:
		if !settings.settings_set_mic(parsed.setting) {
			fmt.eprintln("could not save the microphone device setting")
		} else {
			fmt.println("microphone device:", parsed.setting)
		}
		return
	case .Set_System:
		if !settings.settings_set_system(parsed.setting) {
			fmt.eprintln("could not save the system audio device setting")
		} else {
			fmt.println("system audio device:", parsed.setting)
		}
		return
	case .Ui:
	}

	app.dark = true
	diag_init()
	diag_mark_ui()
	bui.BK_set_theme("dark")
	player_init(nil)
	app.root = build_ui()
	refresh_sources()
	editor_init()
	defer {
		if app.displays != nil {
			recorder.free_displays(app.displays)
			app.displays = nil
		}
		if app.windows != nil {
			recorder.free_windows(app.windows)
			app.windows = nil
		}
		audio_shutdown()
		diag_shutdown()
	}
	app.ctx = bui.BK_context_new(app.root)
	host := bui.BKHost {
		emit = emit,
	}
	bui.BK_context_set_host(app.ctx, &host)
	for shortcut, index in editor_state.SHORTCUTS {
		bui.BK_bind(app.ctx, cstring(raw_data(shortcut.combo)), rawptr(uintptr(index + 1)))
	}

	// The kit applies a theme to the context it exists in; setting it before
	// `BK_context_new` leaves the new context on the default (light) theme.
	bui.BK_set_theme("dark")

	when SUITE_ENABLED {
		switch run_ui_test(ui_test_name, &parsed.args, nil) {
		case .Done:
			shutdown_app_window()
			return
		case .Needs_Window, .Not_Found:
		}
	}

	if bui.BK_window_supported() == 0 {
		when SUITE_ENABLED {
			if ui_test_needs_window(ui_test_name) {
				harness.test_begin(ui_test_name, .Hardware)
				harness.test_abort("BUI has no native window host on this platform")
			}
		}
		fmt.println("BUI has no native window host on this platform")
		shutdown_app_window()
		return
	}

	apply_preview_gpu_preference(opts.mf_adapter)
	bui.BUI_gpu_set_default(1)
	if !mf.init_device() {
		startup_fatal(
			"Cap Studio needs a Direct3D 11 GPU with hardware video decoding and a video processor. Update the display driver or run on a supported GPU.",
		)
		return
	}
	bui.BUI_gpu_set_device(mf.device_handle(), mf.context_handle())
	app.win = bui.BK_window_new(app.ctx, APP_TITLE, APP_WIDTH, APP_HEIGHT)
	player.win = app.win
	callbacks := bui.BKWindowCallbacks {
		on_timer = on_timer,
		on_close = on_close,
		on_frame = on_frame,
		on_focus = on_focus,
	}
	bui.BK_window_set_callbacks(app.win, &callbacks)
	bui.BK_window_show(app.win)
	apply_window_theme(app.win, app.dark)
	bui.BK_window_set_gpu(app.win, 1)
	diag_subclass_window(app.win)
	when SUITE_ENABLED {
		if ui_test_name != "" {
			expose_test_window()
		}

		switch run_ui_test(ui_test_name, &parsed.args, app.win) {
		case .Done:
			shutdown_app_window()
			return
		case .Needs_Window, .Not_Found:
		}
	}

	if !window_wait_gpu(app.win, 5000) {
		startup_fatal(
			"Cap Studio could not start its Direct3D 11 renderer. Update the display driver or run on a supported GPU.",
		)
		return
	}

	bui.BK_window_timer(app.win, 1000)

	if parsed.args.open_project != "" {
		editor_open_project(parsed.args.open_project)
	} else if parsed.args.open_path != "" {
		editor_load(parsed.args.open_path)
	}

	fmt.println("BUI", string(bui.BK_version_string()))
	bui.BK_window_run()

	shutdown_app_window()
}
