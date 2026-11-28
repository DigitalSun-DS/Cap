package main

import "core:c"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:time"
import "base:runtime"

import win32 "core:sys/windows"

import stbi "vendor:stb/image"

import "bui"
import "export"
import "recorder"

App :: struct {
	root:           ^bui.BKNode,
	ctx:            ^bui.BKContext,
	win:            ^bui.BKWindow,
	status:         ^bui.BKNode,
	version:        ^bui.BKNode,
	timer_label:    ^bui.BKNode,
	record_button:  ^bui.BKNode,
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
	output_dropdown: ^bui.BKNode,
	quality:        ^bui.BKNode,
	fps:            ^bui.BKNode,
	source_dropdown: ^bui.BKNode,
	source_refresh: ^bui.BKNode,
	area_button:    ^bui.BKNode,
	area_label:     ^bui.BKNode,
	source_mode:    recorder.Source_Kind,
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
rate_test_active: bool
rate_test_started: bool
rate_test_video: ^bui.BKVideo
rate_test_start: time.Time
rate_test_samples: int
headless_playback: bool

quality_items := [3]cstring{"1080p", "1440p", "4K"}
fps_items := [3]cstring{"30 fps", "60 fps", "120 fps"}

ACTION_UNDO :: uintptr(1)
ACTION_REDO :: uintptr(2)
ACTION_SAVE :: uintptr(3)
ACTION_EXPORT :: uintptr(4)
ACTION_OPEN :: uintptr(5)
ACTION_PAUSE :: uintptr(6)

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

number :: proc(text: cstring, min, max, value: f64) -> ^bui.BKNode {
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

set_status :: proc(format: string, args: ..any) {
	if app.status == nil {
		return
	}
	s := fmt.bprintf(scratch[:len(scratch) - 1], format, ..args)
	scratch[len(s)] = 0
	bui.set_str(app.status, "text", cstring(&scratch[0]))
}

update_clock :: proc() {
	if app.timer_label == nil {
		return
	}
	text: string
	buf: [64]u8
	if recorder.session_active() {
		seconds := recorder.session_seconds()
		text = fmt.bprintf(buf[:len(buf) - 1], "Recording %02d:%02d", seconds / 60, seconds % 60)
	} else {
		text = "Idle"
	}
	buf[len(text)] = 0
	bui.set_str(app.timer_label, "text", cstring(&buf[0]))
}

build_capture :: proc() -> ^bui.BKNode {
	left := bui.node("column")
	bui.set_num(left, "spacing", 8)

	p, body := panel("Capture")
	bui.add(left, p)
	if body == nil {
		return left
	}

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
	app.mic_dropdown = audio_dropdown("Mic", .Capture, app_settings.mic_device)
	bui.set_num(app.mic_dropdown, "weight", 1)
	bui.add(audio_row, app.mic_dropdown)
	app.system_dropdown = audio_dropdown("System", .Playback, app_settings.system_device)
	bui.set_num(app.system_dropdown, "weight", 1)
	bui.add(audio_row, app.system_dropdown)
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

	return left
}

build_preview :: proc() -> ^bui.BKNode {
	area := bui.node("frame")
	bui.set_str(area, "text", "Preview")
	bui.set_num(area, "padding", 8)
	bui.set_num(area, "fill", 1)

	body := bui.node("column")
	bui.set_num(body, "spacing", 6)
	bui.add(area, body)
	bui.BK_geom_set_manager(body, bui.BK_GEOM_PACK)
	bui.BK_geom_set(body, "fill", 3)
	bui.BK_geom_set(body, "expand", 1)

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

	editor.play_button = button("Play")
	bui.set_num(editor.play_button, "weight", 0)
	bui.add(transport, editor.play_button)

	editor.time_label = label("00:00")
	bui.set_num(editor.time_label, "weight", 0)
	bui.add(transport, editor.time_label)

	editor.length_label = label("/ 00:00")
	bui.set_num(editor.length_label, "weight", 0)
	bui.add(transport, editor.length_label)

	spacer := label("")
	bui.set_num(spacer, "weight", 1)
	bui.add(transport, spacer)

	app.open_button = button("Open…")
	bui.set_num(app.open_button, "weight", 0)
	bui.add(transport, app.open_button)

	editor.fit_button = button("Fit")
	bui.set_num(editor.fit_button, "weight", 0)
	bui.add(transport, editor.fit_button)
	bui.add(body, transport)
	return area
}

build_editor :: proc() -> ^bui.BKNode {
	p, body := panel("Editor timeline")
	if body == nil {
		return p
	}

	controls := bui.node("row")
	bui.set_num(controls, "spacing", 6)

	editor.zoom_out = button("-")
	bui.set_num(editor.zoom_out, "weight", 0)
	bui.add(controls, editor.zoom_out)

	editor.zoom_in = button("+")
	bui.set_num(editor.zoom_in, "weight", 0)
	bui.add(controls, editor.zoom_in)

	editor.speed_dropdown = bui.node("dropdown")
	bui.set_str(editor.speed_dropdown, "label", "Speed")
	bui.set_items(editor.speed_dropdown, SPEED_LABELS[:])
	bui.set_num(editor.speed_dropdown, "value", 2)
	bui.set_num(editor.speed_dropdown, "weight", 0)
	bui.add(controls, editor.speed_dropdown)

	editor.split_button = button("Split")
	bui.set_num(editor.split_button, "weight", 0)
	bui.add(controls, editor.split_button)

	editor.delete_button = button("Delete")
	bui.set_num(editor.delete_button, "weight", 0)
	bui.add(controls, editor.delete_button)

	editor.undo_button = button("Undo")
	bui.set_num(editor.undo_button, "weight", 0)
	bui.add(controls, editor.undo_button)

	editor.redo_button = button("Redo")
	bui.set_num(editor.redo_button, "weight", 0)
	bui.add(controls, editor.redo_button)

	spacer := label("")
	bui.set_num(spacer, "weight", 1)
	bui.add(controls, spacer)
	bui.add(body, controls)

	project_row := bui.node("row")
	bui.set_num(project_row, "spacing", 6)

	editor.open_project_button = button("Open project")
	bui.set_num(editor.open_project_button, "weight", 0)
	bui.add(project_row, editor.open_project_button)

	editor.save_button = button("Save")
	bui.set_num(editor.save_button, "weight", 0)
	bui.add(project_row, editor.save_button)

	editor.save_cap_button = button("Save Cap…")
	bui.set_num(editor.save_cap_button, "weight", 0)
	bui.add(project_row, editor.save_cap_button)

	editor.export_button = button("Export…")
	bui.set_num(editor.export_button, "weight", 0)
	bui.add(project_row, editor.export_button)

	project_spacer := label("")
	bui.set_num(project_spacer, "weight", 1)
	bui.add(project_row, project_spacer)
	bui.add(body, project_row)

	timeline := bui.node("custom")
	bui.set_num(timeline, "height", 5)
	bui.add(body, timeline)
	editor.timeline_node = timeline

	bui.add(body, label("Click timeline · drag edges to trim · S split · Delete removes · Ctrl+Z undo · Ctrl+S save"))
	return p
}

build_ui :: proc() -> ^bui.BKNode {
	root := bui.node("column")
	bui.set_num(root, "padding", 10)
	bui.set_num(root, "spacing", 8)

	header := bui.node("row")
	bui.set_num(header, "spacing", 8)
	title := label("Cap Studio — Odin spike")
	bui.set_num(title, "weight", 1)
	bui.add(header, title)
	app.output_dropdown = audio_dropdown("Output", .Playback, app_settings.output_device)
	bui.set_num(app.output_dropdown, "weight", 0)
	bui.add(header, app.output_dropdown)
	app.theme_button = button("Light theme")
	bui.set_num(app.theme_button, "weight", 0)
	bui.add(header, app.theme_button)
	bui.add(root, header)

	body := bui.node("row")
	bui.set_num(body, "spacing", 8)
	bui.set_num(body, "fill", 1)

	left := build_capture()
	bui.set_num(left, "weight", 34)
	bui.add(body, left)

	right := bui.node("column")
	bui.set_num(right, "spacing", 0)
	bui.set_num(right, "weight", 66)
	bui.add(right, build_preview())
	bui.add(right, editor_build_grip())
	bui.add(right, build_editor())
	bui.add(body, right)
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

populate_audio_dropdown :: proc(node: ^bui.BKNode, kind: Audio_Device_Kind, selected: string) -> int {
	if node == nil {
		return 0
	}

	devices := audio_devices_list(kind)
	defer audio_devices_free(devices)

	labels := make([]string, len(devices) + 1, context.temp_allocator)
	labels[0] = "System default"
	selected_index := 0
	for device, index in devices {
		labels[index + 1] = device.name
		if selected != "" && strings.equal_fold(device.name, selected) {
			selected_index = index + 1
		}
	}
	set_dropdown_items(node, labels)
	return selected_index
}

audio_dropdown :: proc(text: cstring, kind: Audio_Device_Kind, selected: string) -> ^bui.BKNode {
	node := dropdown(text, nil, 0)
	bui.set_num(node, "value", f64(populate_audio_dropdown(node, kind, selected)))
	return node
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
		app.display_choice = clamp(app.display_choice, 0, max(len(labels) - 1, 0))
	case .Window:
		for window in app.windows {
			append(&labels, fmt.aprintf("%s  (%dx%d)", window.title, window.rect.w, window.rect.h))
		}
		if len(labels) == 0 {
			append(&labels, fmt.aprintf("No windows found"))
		}
		app.window_choice = clamp(app.window_choice, 0, max(len(labels) - 1, 0))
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
	previous_display := -1
	if len(app.displays) > 0 {
		previous_display = app.displays[clamp(app.display_choice, 0, len(app.displays) - 1)].index
	}
	previous_window: win32.HWND
	if len(app.windows) > 0 {
		previous_window = app.windows[clamp(app.window_choice, 0, len(app.windows) - 1)].hwnd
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
	app.display_choice = 0
	app.window_choice = 0
	for display, i in app.displays {
		if display.index == previous_display {
			app.display_choice = i
			break
		}
	}
	for window, i in app.windows {
		if window.hwnd == previous_window {
			app.window_choice = i
			break
		}
	}
	update_source_items()
	set_status("Found %d display(s), %d window(s)", len(app.displays), len(app.windows))
}

selected_source :: proc() -> (source: recorder.Source, ok: bool) {
	switch app.source_mode {
	case .Display:
		if len(app.displays) == 0 {
			return {}, false
		}
		index := clamp(app.display_choice, 0, len(app.displays) - 1)
		return {kind = .Display, display_index = app.displays[index].index}, true
	case .Window:
		if len(app.windows) == 0 {
			return {}, false
		}
		index := clamp(app.window_choice, 0, len(app.windows) - 1)
		follow := app.follow_toggle != nil && bui.get_num(app.follow_toggle, "value") != 0
		return recorder.source_from_window(app.windows[index].hwnd, follow), true
	case .Area:
		if !app.area_valid {
			return {}, false
		}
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

open_recording :: proc() {
	filters := [2]cstring{"Video\t*.mp4 *.mov", "All files\t*"}
	paths: [^]cstring
	count := bui.BK_file_dialog(
		"Open recording",
		0,
		nil,
		nil,
		cast([^]cstring)&filters[0],
		len(filters),
		0,
		&paths,
	)
	if count > 0 && paths != nil && paths[0] != nil {
		path := string(paths[0])
		editor_load(path)
		set_status("Opened %s", string(filepath.base(path)))
	}
	if paths != nil {
		bui.BK_file_dialog_free(paths)
	}
	focus_main_window()
}

open_project :: proc() {
	filters := [3]cstring{"Cap project\tproject-config.json;recording-meta.json", "Odin project\t*.capodin.json", "All files\t*"}
	paths: [^]cstring
	count := bui.BK_file_dialog(
		"Open project",
		0,
		nil,
		nil,
		cast([^]cstring)&filters[0],
		len(filters),
		0,
		&paths,
	)
	if count > 0 && paths != nil && paths[0] != nil {
		editor_open_project(string(paths[0]))
	}
	if paths != nil {
		bui.BK_file_dialog_free(paths)
	}
	focus_main_window()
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
	paths: [^]cstring
	count := bui.BK_file_dialog(
		"Save project",
		1,
		nil,
		strings.clone_to_cstring(initial, context.temp_allocator),
		cast([^]cstring)&filters[0],
		len(filters),
		0,
		&paths,
	)
	if count > 0 && paths != nil && paths[0] != nil {
		path := string(paths[0])
		if !strings.has_suffix(path, ".capodin.json") {
			path = fmt.aprintf("%s.capodin.json", path)
			defer delete(path)
		}
		_ = editor_save_project(path)
	}
	if paths != nil {
		bui.BK_file_dialog_free(paths)
	}
	focus_main_window()
}

save_cap_project :: proc() {
	paths: [^]cstring
	count := bui.BK_file_dialog(
		"Save Cap project",
		2,
		nil,
		nil,
		nil,
		0,
		0,
		&paths,
	)
	if count > 0 && paths != nil && paths[0] != nil {
		_ = editor_save_cap(string(paths[0]))
	}
	if paths != nil {
		bui.BK_file_dialog_free(paths)
	}
	focus_main_window()
}

toggle_recording :: proc() {
	if recorder.session_active() {
		path, err := recorder.session_stop()
		bui.set_str(app.record_button, "text", "Record")
		if err != "" {
			set_status("Recording failed: %s", err)
		} else {
			note := recorder.session_note()
			editor_load(path)
			if note != "" {
				set_status("Saved %s — %s", string(filepath.base(path)), note)
			} else {
				set_status("Saved %s", string(filepath.base(path)))
			}
		}
	} else {
		source, source_ok := selected_source()
		if !source_ok {
			if app.source_mode == .Area {
				set_status("Select an area first")
			} else if app.source_mode == .Window {
				set_status("Select a window first")
			} else {
				set_status("No display available")
			}
			return
		}

		fps := 30
		if app.fps != nil {
			switch int(bui.get_num(app.fps, "value")) {
			case 1:
				fps = 60
			case 2:
				fps = 120
			}
		}
		max_height := 1080
		if app.quality != nil {
			switch int(bui.get_num(app.quality, "value")) {
			case 1:
				max_height = 1440
			case 2:
				max_height = 2160
			}
		}
		mic := app.mic_toggle == nil || bui.get_num(app.mic_toggle, "value") != 0
		system_audio := app.system_audio_toggle != nil && bui.get_num(app.system_audio_toggle, "value") != 0
		title := recorder.source_title(source)
		defer delete(title)

		options := recorder.Start_Options {
			fps           = fps,
			source        = source,
			mic           = mic,
			system_audio  = system_audio,
			max_height    = max_height,
			mic_device    = app_settings.mic_device,
			system_device = app_settings.system_device,
		}
		path, err := recorder.session_start(options)
		if err != "" {
			set_status("Record failed: %s", err)
			update_clock()
			return
		}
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
		bui.set_str(app.theme_button, "text", "Light theme")
	} else {
		bui.BK_set_theme("light")
		bui.set_str(app.theme_button, "text", "Dark theme")
	}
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
	if node == app.quality {
		set_status("Quality set to %s", string(quality_name(int(value))))
	} else if node == app.fps {
		set_status("Frame rate set to %s", string(fps_name(int(value))))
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
		_ = settings_set_output(name)
		set_status("Output device: %s", name == "" ? "system default" : name)
	} else if node == app.mic_dropdown {
		name := audio_choice_name(.Capture, int(value))
		defer {
			if name != "" {
				delete(name)
			}
		}
		_ = settings_set_mic(name)
		set_status("Microphone: %s", name == "" ? "system default" : name)
	} else if node == app.system_dropdown {
		name := audio_choice_name(.Playback, int(value))
		defer {
			if name != "" {
				delete(name)
			}
		}
		_ = settings_set_system(name)
		set_status("System audio: %s", name == "" ? "system default" : name)
	} else if node == app.display_toggle || node == app.window_toggle || node == app.area_toggle {
		select_target(node)
	} else if node == app.source_dropdown {
		switch app.source_mode {
		case .Display:
			app.display_choice = clamp(int(value), 0, max(len(app.displays) - 1, 0))
			if len(app.displays) > 0 {
				index := clamp(app.display_choice, 0, len(app.displays) - 1)
				set_status("Capture source: %s", app.displays[index].name)
			}
		case .Window:
			app.window_choice = clamp(int(value), 0, max(len(app.windows) - 1, 0))
			if len(app.windows) > 0 {
				index := clamp(app.window_choice, 0, len(app.windows) - 1)
				set_status("Capture source: %s", app.windows[index].title)
			}
		case .Area:
		}
	} else if node == editor.speed_dropdown {
		editor_set_speed(int(value))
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
	} else if node == editor.open_project_button {
		open_project()
	} else if node == editor.save_button {
		save_project()
	} else if node == editor.save_cap_button {
		save_cap_project()
	} else if node == editor.export_button {
		export_timeline()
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
		switch uintptr(ref) {
		case ACTION_UNDO:
			editor_undo()
		case ACTION_REDO:
			editor_redo()
		case ACTION_SAVE:
			save_project()
		case ACTION_EXPORT:
			export_timeline()
		case ACTION_OPEN:
			open_recording()
		case ACTION_PAUSE:
			diag_log("hotkey pause")
			editor_pause()
		}
	case:
	}
}

on_timer :: proc "c" (_: rawptr, win: ^bui.BKWindow, _: c.int) {
	context = runtime.default_context()
	diag_mark_ui()
	diag_subclass_window(win)
	diag_state_counter += 1
	if editor.playing || diag_state_counter % 5 == 0 {
		diag_window_state(win)
	}
	if player_test_tick(win) {
		return
	}
	if av_sync_tick(win) {
		return
	}
	if player.seek_pending && !player.playing && win != nil {
		player_update()
		bui.BK_window_render_now(win)
		if player.seek_pending {
			bui.BK_window_timer(win, 16)
		}
		return
	}
	if rate_test_tick(win) {
		return
	}
	if recorder.session_active() {
		update_clock()
	}
	editor_autosave_tick()
	export_job_update()
	if win != nil {
		bui.BK_window_timer(win, export_job_active() ? 250 : 1000)
	}
	diag_mark_stage(.Idle)
}

on_frame :: proc "c" (_: rawptr, win: ^bui.BKWindow) {
	context = runtime.default_context()
	diag_mark_ui()
	diag_subclass_window(win)
	if editor.playing {
		input_pump(win)
	}
	if player_test_active {
		_ = player_test_tick(nil)
	}
	if av_sync_active {
		_ = av_sync_tick(nil)
	}
	if rate_test_active {
		_ = rate_test_tick(nil)
	}
	if editor.playing {
		bui.BK_window_request_frame(win, 1)
	}
	diag_mark_stage(.Idle)
}

on_focus :: proc "c" (_: rawptr, win: ^bui.BKWindow, active: c.int) {
	context = runtime.default_context()
	diag_log("window focus active=%v playing=%v", active != 0, editor.playing)
	if active == 0 && editor.playing && !headless_playback {
		diag_log("window focus lost; pausing playback")
		editor_pause()
	}
}

rate_test_tick :: proc(win: ^bui.BKWindow) -> bool {
	if !rate_test_active {
		return false
	}
	elapsed := time.since(rate_test_start)
	video_time := player_presented_time()
	if player_has_frame() {
		rate_test_started = true
	}
	if elapsed >= time.Duration(rate_test_samples + 1) * 500 * time.Millisecond {
		rate_test_samples += 1
		fmt.println(
			"rate-test t",
			f64(elapsed) / f64(time.Second),
			"video",
			video_time,
			"playhead",
			editor.playhead,
			"frame",
			player_has_frame(),
		)
	}
	if (rate_test_started && !editor.playing) || elapsed >= 5 * time.Second {
		rate_test_active = false
		editor_pause()
		test_metric("samples", f64(rate_test_samples))
		test_metric("video_s", video_time)
		test_metric("playhead_s", editor.playhead)
		test_metric("speed", clip_speed(editor.timeline.clips[0]))
		if !rate_test_started || !player_has_frame() {
			_ = test_fail("playback did not present a frame")
		}
		fmt.println("rate-test done")
		test_end()
		bui.BK_window_quit()
		return true
	}
	if win != nil {
		bui.BK_window_timer(win, 100)
	}
	return true
}

work_dir :: proc() -> string {
	dir := filepath.dir(os.args[0])
	if dir == "" {
		return "."
	}
	return dir
}

shutdown_editor_services :: proc() {
	export_job_shutdown()
	editor_unload()
	decode_stop()
	preview_audio_shutdown()
	player_shutdown()
}

shutdown_app_window :: proc() {
	shutdown_editor_services()
	if app.win != nil {
		bui.BK_window_free(app.win)
		app.win = nil
	}
	bui.BK_context_free(app.ctx)
	bui.BK_node_free(app.root)
}

render_shot :: proc(width, height: c.int, path: cstring) {
	raster := bui.BUI_raster_create(width, height)
	if raster == nil {
		fmt.eprintln("raster create failed")
		return
	}
	bui.BK_render(app.ctx, raster, width, height, 1)

	w := int(bui.BUI_raster_width(raster))
	h := int(bui.BUI_raster_height(raster))
	src := bui.BUI_raster_pixels(raster)
	out := make([]u8, w * h * 4)
	defer delete(out)

	bg: [4]f32
	bui.BK_theme_color("region_bg", &bg[0])
	for y in 0 ..< h {
		for x in 0 ..< w {
			p := src[y * w + x]
			a := u32((p >> 24) & 0xff)
			if a == 0 {
				a = 255
			}
			r := u32((p >> 16) & 0xff)
			g := u32((p >> 8) & 0xff)
			b := u32(p & 0xff)
			inv := 255 - a
			i := (y * w + x) * 4
			out[i + 0] = u8(min(r + u32(bg[0] * 255) * inv / 255, 255))
			out[i + 1] = u8(min(g + u32(bg[1] * 255) * inv / 255, 255))
			out[i + 2] = u8(min(b + u32(bg[2] * 255) * inv / 255, 255))
			out[i + 3] = 255
		}
	}

	ok := stbi.write_png(path, c.int(w), c.int(h), 4, raw_data(out), c.int(w * 4))
	bui.BUI_raster_free(raster)
	fmt.println("shot", string(path), "ok", ok)
}

run_encode_test :: proc() {
	path := test_path("encode-test.mp4")
	defer delete(path)
	width, height, fps := 640, 360, 30
	enc, err := recorder.encoder_start(path, width, height, width, height, fps)
	if err != "" {
		fmt.eprintln(err)
		return
	}

	frame := make([]u8, width * height * 4)
	defer delete(frame)
	for f in 0 ..< 90 {
		for y in 0 ..< height {
			for x in 0 ..< width {
				i := (y * width + x) * 4
				frame[i + 0] = u8((x + f * 3) % 256)
				frame[i + 1] = u8(y % 256)
				frame[i + 2] = u8((f * 2) % 256)
				frame[i + 3] = 255
			}
		}
		if !recorder.encoder_write(&enc, frame) {
			fmt.eprintln("encode-test: write failed")
			recorder.encoder_abort(&enc)
			return
		}
	}

	ok, finish_err := recorder.encoder_finish(&enc)
	if ok {
		fmt.println("encode-test ok:", path)
	} else {
		fmt.eprintln("encode-test failed:", finish_err)
	}
}

run_mic_test :: proc() {
	m: recorder.Mic
	if err := recorder.mic_start(&m, app_settings.mic_device); err != "" {
		fmt.eprintln("mic-test:", err)
		return
	}
	time.sleep(3 * time.Second)
	recorder.mic_stop(&m)
	samples := recorder.mic_samples(&m)
	wav_path := test_path("mic-test.wav")
	defer delete(wav_path)
	werr := recorder.write_wav(wav_path, samples)
	fmt.printf("mic-test: %d samples, wav=%v\n", len(samples), werr)
	recorder.mic_free(&m)
}

run_mux_test :: proc() {
	video := test_path("encode-test.mp4")
	defer delete(video)
	audio := test_path("mic-test.wav")
	defer delete(audio)
	output := test_path("mux-test.mp4")
	defer delete(output)
	ok, err := recorder.mux_audio(video, audio, output)
	fmt.println("mux-test", ok, err)
}

run_project_test :: proc(path: string, keep := false) {
	test_begin("project", .Software)
	if path == "" {
		test_abort("pass --open <video>")
		return
	}
	duration, width, height, fps, has_audio, probe_err := export.probe_media(path)
	if probe_err != "" {
		test_abort("probe: %s", probe_err)
		delete(probe_err)
		return
	}
	timeline: Timeline
	defer timeline_clear(&timeline)
	source := timeline_add_source(
		&timeline,
		path,
		duration,
		f64(width),
		f64(height),
		fps,
		has_audio,
	)
	mid := clamp(duration * 0.5, 0, max(duration - MIN_CLIP_SECONDS, 0))
	_ = timeline_add_clip(&timeline, source, 0, mid, 1)
	if duration > mid + MIN_CLIP_SECONDS {
		_ = timeline_add_clip(&timeline, source, mid, duration, 1)
	}

	project_path := test_path("project-test.capodin.json")
	defer delete(project_path)
	if !keep {
		defer os.remove(project_path)
	}
	ok, err := project_save(project_path, &timeline, "project-test")
	if !ok {
		test_abort("save: %s", err)
		return
	}
	loaded, name, loaded_ok, load_err := project_load(project_path)
	defer timeline_clear(&loaded)
	defer delete(name)
	if !loaded_ok {
		test_abort("load: %s", load_err)
		return
	}
	test_metric("sources", f64(len(loaded.sources)))
	test_metric("clips", f64(len(loaded.clips)))
	test_metric("duration_s", timeline_duration(&loaded))
	fmt.println(
		"project-test ok",
		name,
		"sources",
		len(loaded.sources),
		"clips",
		len(loaded.clips),
		"duration",
		timeline_duration(&loaded),
	)
	if keep {
		fmt.println("project-test file:", project_path)
	}
	test_end()
}

run_export_test :: proc(path: string) {
	test_begin("export", .Software)
	if path == "" {
		test_abort("pass --open <video>")
		return
	}
	duration, width, height, fps, has_audio, probe_err := export.probe_media(path)
	if probe_err != "" {
		test_abort("probe: %s", probe_err)
		delete(probe_err)
		return
	}
	if duration <= MIN_CLIP_SECONDS * 2 {
		test_abort("clip is too short")
		return
	}
	timeline: Timeline
	defer timeline_clear(&timeline)
	source := timeline_add_source(
		&timeline,
		path,
		duration,
		f64(width),
		f64(height),
		fps,
		has_audio,
	)
	mid := duration * 0.5
	_ = timeline_add_clip(&timeline, source, 0, mid, 1)
	_ = timeline_add_clip(&timeline, source, mid, duration, 1)

	run_export_job(&timeline)
}

run_export_project_test :: proc(path: string) {
	test_begin("export", .Software)
	timeline, name, loaded, load_err := project_load(path)
	if !loaded {
		test_abort("project: %s", load_err)
		return
	}
	defer timeline_clear(&timeline)
	delete(name)
	run_export_job(&timeline)
}

run_export_job :: proc(timeline: ^Timeline) {
	output := test_path("export-test.mp4")
	defer delete(output)
	started, start_err := export_job_start(timeline, output)
	if !started {
		test_abort("start: %s", start_err)
		return
	}

	job_ok := false
	job_output := ""
	job_message := ""
	for _ in 0 ..< 2400 {
		finished, ok, produced, message := export_job_poll()
		if finished {
			job_ok = ok
			job_output = produced
			job_message = message
			break
		}
		time.sleep(50 * time.Millisecond)
	}
	if job_output == "" {
		export_job_shutdown()
		test_abort("timed out")
		return
	}
	defer delete(job_output)
	defer delete(job_message)
	if !job_ok {
		test_abort("failed: %s", job_message)
		return
	}

	out_duration, out_width, out_height, out_fps, out_audio, out_err := export.probe_media(job_output)
	if out_err != "" {
		test_abort("output probe: %s", out_err)
		delete(out_err)
		return
	}
	test_metric("duration_s", out_duration)
	test_metric("width", f64(out_width))
	test_metric("height", f64(out_height))
	test_metric("fps", f64(out_fps))
	test_metric("audio", out_audio ? 1 : 0)
	fmt.println(
		"export-test ok",
		job_output,
		"duration",
		out_duration,
		"size",
		out_width,
		out_height,
		"fps",
		out_fps,
		"audio",
		out_audio,
	)
	test_end()
}

run_thumbs_test :: proc(path: string) {
	test_begin("thumbs", .Software)
	if path == "" {
		test_abort("needs --open <video>")
		return
	}
	set: Thumb_Set
	thumbs_start(&set, path, 2.0)
	if !thumbs_wait(&set, 20 * time.Second) {
		thumbs_stop(&set)
		test_abort("timed out waiting for the filmstrip")
		return
	}
	ready := thumbs_ready(&set)
	test_metric("count", f64(set.count))
	test_metric("fps", set.fps)
	fmt.println("thumbs ready", ready, "count", set.count, "failed", set.failed, "fps", set.fps)
	buf: [512]u8
	thumb, index := thumbs_path_at(&set, 0.5, buf[:])
	fmt.println("thumb", string(thumb), "index", index)
	if !test_require(ready, "the filmstrip did not produce a thumbnail") {
		thumbs_stop(&set)
		test_end()
		return
	}
	thumbs_stop(&set)
	test_end()
}

run_record_test :: proc(options: recorder.Start_Options, seconds: int) {
	started_path, err := recorder.session_start(options)
	if err != "" {
		fmt.eprintln("record-test:", err)
		return
	}
	time.sleep(time.Duration(seconds) * time.Second)
	path, stop_err := recorder.session_stop()
	fmt.println("record-test started:", started_path)
	fmt.println("record-test encoder:", recorder.session_encoder_name())
	w, h := recorder.session_size()
	fmt.println("record-test size:", w, h)
	stats := recorder.session_stats()
	fmt.println(
		"record-test frames captured",
		stats.captured_frames,
		"encoded",
		stats.encoded_frames,
		"drops",
		stats.queue_drops,
		"micStartMs",
		stats.mic_start_ms,
		"systemStartMs",
		stats.system_start_ms,
	)
	note := recorder.session_note()
	if note != "" {
		fmt.println("record-test note:", note)
	}
	if stop_err != "" {
		fmt.eprintln("record-test stop:", stop_err)
		return
	}
	fmt.println("record-test output:", path)
}

list_audio_devices :: proc() {
	playback := audio_devices_list(.Playback)
	defer audio_devices_free(playback)
	fmt.println("playback:")
	for device in playback {
		fmt.println(device.is_default ? " *" : "  ", device.name)
	}

	capture := audio_devices_list(.Capture)
	defer audio_devices_free(capture)
	fmt.println("capture:")
	for device in capture {
		fmt.println(device.is_default ? " *" : "  ", device.name)
	}
}

list_sources :: proc() {
	displays := recorder.list_displays()
	defer recorder.free_displays(displays)
	fmt.println("displays:")
	for display in displays {
		fmt.println(" ", display.index, display.name)
	}

	windows := recorder.list_windows()
	defer recorder.free_windows(windows)
	fmt.println("windows:")
	for window in windows {
		fmt.println(
			" ",
			rawptr(window.hwnd),
			window.rect.w,
			"x",
			window.rect.h,
			window.title,
		)
	}
}

arg_int :: proc(value: string, fallback := 0) -> int {
	parsed, ok := strconv.parse_int(value)
	if !ok {
		return fallback
	}
	return parsed
}

find_window :: proc(title: string) -> win32.HWND {
	windows := recorder.list_windows()
	defer recorder.free_windows(windows)
	needle := strings.to_lower(title)
	for window in windows {
		haystack := strings.to_lower(window.title)
		if strings.contains(haystack, needle) {
			return window.hwnd
		}
	}
	return nil
}

run_video_rate_test :: proc(win: ^bui.BKWindow, path: string, speed: f64) {
	test_begin("rate", .Hardware)
	if path == "" {
		test_abort("needs --open <video>")
		return
	}
	if !player_wait_gpu(win, 5000) {
		test_abort("GPU renderer did not become ready")
		return
	}
	editor_load(path)
	if !player_wait_media(win, 5000) {
		test_abort("could not load the video")
		return
	}
	editor.selected = 0
	editor_set_speed(speed_preset_index(speed))
	clip := editor.timeline.clips[0]
	fmt.println("rate-test speed", clip_speed(clip), "duration", editor_duration())
	editor_play_from(0)
	fmt.println("rate-test start video", player_presented_time(), "playhead", editor.playhead)

	rate_test_active = true
	rate_test_started = false
	rate_test_video = editor.video
	rate_test_start = time.now()
	rate_test_samples = 0
	bui.BK_window_timer(win, 100)
	bui.BK_window_run()
}

main :: proc() {
	defer test_finish_process()
	settings_load()
	audio_devices_install()
	defer audio_shutdown()

	smoke := false
	shot := false
	encode_test := false
	mic_test := false
	mux_test := false
	record_test := false
	thumbs_test := false
	timeline_test_flag := false
	project_test := false
	cap_project_test_flag := false
	cap_write_test_flag := false
	export_test := false
	decode_test_flag := false
	decode_compare_flag := false
	scrub_benchmark := false
	scrub_benchmark_steps := 30
	scrub_benchmark_step_frames := 4
	audio_test := false
	system_audio_test_flag := false
	scale_test_flag := false
	rate_test := false
	av_sync_test := false
	av_sync_seconds := 6.0
	player_test := false
	player_seconds := 10.0
	player_seek_test := false
	player_seek_seconds := 5.0
	keep_project := false
	list_sources_flag := false
	list_audio_devices_flag := false
	list_tests_flag := false
	json_output := false
	for arg in os.args {
		if arg == "--smoke" {
			smoke = true
		}
		if arg == "--shot" {
			shot = true
		}
		if arg == "--encode-test" {
			encode_test = true
		}
		if arg == "--mic-test" {
			mic_test = true
		}
		if arg == "--mux-test" {
			mux_test = true
		}
		if arg == "--record-test" {
			record_test = true
		}
		if arg == "--thumbs-test" {
			thumbs_test = true
		}
		if arg == "--timeline-test" {
			timeline_test_flag = true
		}
		if arg == "--project-test" {
			project_test = true
		}
		if arg == "--cap-project-test" {
			cap_project_test_flag = true
		}
		if arg == "--cap-write-test" {
			cap_write_test_flag = true
		}
		if arg == "--export-test" {
			export_test = true
		}
		if arg == "--decode-test" {
			decode_test_flag = true
		}
		if arg == "--decode-compare" {
			decode_compare_flag = true
		}
		if arg == "--scrub-benchmark" {
			scrub_benchmark = true
		}
		if arg == "--audio-test" {
			audio_test = true
		}
		if arg == "--system-audio-test" {
			system_audio_test_flag = true
		}
		if arg == "--scale-test" {
			scale_test_flag = true
		}
		if arg == "--rate-test" {
			rate_test = true
		}
		if arg == "--av-sync-test" {
			av_sync_test = true
		}
		if arg == "--player-test" {
			player_test = true
		}
		if arg == "--player-seek-test" {
			player_seek_test = true
		}
		if arg == "--keep-project" {
			keep_project = true
		}
		if arg == "--list-sources" {
			list_sources_flag = true
		}
		if arg == "--list-tests" {
			list_tests_flag = true
		}
		if arg == "--json" {
			json_output = true
		}
		if arg == "--list-audio-devices" {
			list_audio_devices_flag = true
		}
		if arg == "--area-test" {
			rect, ok := select_area()
			if ok {
				fmt.println("AREA", rect.x, rect.y, rect.w, rect.h)
			} else {
				fmt.println("CANCELLED")
			}
			return
		}
	}

	if list_tests_flag {
		if json_output {
			test_list_json()
		} else {
			test_list()
		}
		return
	}

	open_path := ""
	open_project_path := ""
	test_name := ""
	record_source := recorder.Source {kind = .Display, display_index = 0}
	record_seconds := 1
	record_fps := 30
	record_mic := true
	record_system_audio := false
	rate_test_speed := 2.0
	for i := 1; i < len(os.args); i += 1 {
		if os.args[i] == "--open" && i + 1 < len(os.args) {
			open_path = os.args[i + 1]
			i += 1
		} else if os.args[i] == "--open-project" && i + 1 < len(os.args) {
			open_project_path = os.args[i + 1]
			i += 1
		} else if os.args[i] == "--test" && i + 1 < len(os.args) {
			test_name = os.args[i + 1]
			i += 1
		} else if os.args[i] == "--record-seconds" && i + 1 < len(os.args) {
			record_seconds = max(arg_int(os.args[i + 1], 1), 1)
			i += 1
		} else if os.args[i] == "--no-mic" {
			record_mic = false
		} else if os.args[i] == "--system-audio" {
			record_system_audio = true
		} else if os.args[i] == "--audio-output" && i + 1 < len(os.args) {
			if !settings_set_output(os.args[i + 1]) {
				fmt.eprintln("could not save the output device setting")
			} else {
				fmt.println("output device:", os.args[i + 1])
			}
			return
		} else if os.args[i] == "--mic-device" && i + 1 < len(os.args) {
			if !settings_set_mic(os.args[i + 1]) {
				fmt.eprintln("could not save the microphone device setting")
			} else {
				fmt.println("microphone device:", os.args[i + 1])
			}
			return
		} else if os.args[i] == "--system-device" && i + 1 < len(os.args) {
			if !settings_set_system(os.args[i + 1]) {
				fmt.eprintln("could not save the system audio device setting")
			} else {
				fmt.println("system audio device:", os.args[i + 1])
			}
			return
		} else if os.args[i] == "--rate-speed" && i + 1 < len(os.args) {
			if parsed, ok := strconv.parse_f64(os.args[i + 1]); ok && parsed > 0 {
				rate_test_speed = parsed
			}
			i += 1
		} else if os.args[i] == "--av-sync-seconds" && i + 1 < len(os.args) {
			if parsed, ok := strconv.parse_f64(os.args[i + 1]); ok && parsed > 0 {
				av_sync_seconds = parsed
			}
			i += 1
		} else if os.args[i] == "--player-seconds" && i + 1 < len(os.args) {
			if parsed, ok := strconv.parse_f64(os.args[i + 1]); ok && parsed > 0 {
				player_seconds = parsed
			}
			i += 1
		} else if os.args[i] == "--player-seek" && i + 1 < len(os.args) {
			if parsed, ok := strconv.parse_f64(os.args[i + 1]); ok && parsed >= 0 {
				player_seek_seconds = parsed
			}
			i += 1
		} else if os.args[i] == "--bench-steps" && i + 1 < len(os.args) {
			scrub_benchmark_steps = max(arg_int(os.args[i + 1], 30), 1)
			i += 1
		} else if os.args[i] == "--bench-step-frames" && i + 1 < len(os.args) {
			scrub_benchmark_step_frames = max(arg_int(os.args[i + 1], 4), 1)
			i += 1
		} else if os.args[i] == "--record-fps" && i + 1 < len(os.args) {
			record_fps = clamp(arg_int(os.args[i + 1], 30), 1, 120)
			i += 1
		} else if os.args[i] == "--record-display" && i + 1 < len(os.args) {
			record_source = {
				kind          = .Display,
				display_index = max(arg_int(os.args[i + 1], 0), 0),
			}
			i += 1
		} else if os.args[i] == "--record-window" && i + 1 < len(os.args) {
			hwnd := find_window(os.args[i + 1])
			if hwnd == nil {
				fmt.eprintln("no window matched:", os.args[i + 1])
				return
			}
			record_source = recorder.source_from_window(hwnd, true)
			i += 1
		} else if os.args[i] == "--record-window-region" && i + 1 < len(os.args) {
			hwnd := find_window(os.args[i + 1])
			if hwnd == nil {
				fmt.eprintln("no window matched:", os.args[i + 1])
				return
			}
			record_source = recorder.source_from_window(hwnd, false)
			i += 1
		} else if os.args[i] == "--record-area" && i + 4 < len(os.args) {
			rect := recorder.Rect {
				x = arg_int(os.args[i + 1]),
				y = arg_int(os.args[i + 2]),
				w = arg_int(os.args[i + 3]),
				h = arg_int(os.args[i + 4]),
			}
			record_source = recorder.source_from_area(rect)
			i += 4
		}
	}

	headless_playback = player_test || player_seek_test || av_sync_test || rate_test

	if test_name != "" {
		switch test_name {
		case "timeline":
			timeline_test()
			return
		case "project":
			run_project_test(open_path, keep_project)
			return
		case "cap-project":
			cap_project_test(open_path)
			return
		case "cap-write":
			cap_project_write_test(open_path)
			return
		case "export":
			if open_project_path != "" {
				run_export_project_test(open_project_path)
			} else {
				run_export_test(open_path)
			}
			return
		case "thumbs":
			run_thumbs_test(open_path)
			return
		case "encode":
			run_encode_test()
			return
		case "mic":
			run_mic_test()
			return
		case "mux":
			run_mux_test()
			return
		case "record":
			run_record_test(
				{
					fps = record_fps,
					source = record_source,
					mic = record_mic,
					system_audio = record_system_audio,
					mic_device = app_settings.mic_device,
					system_device = app_settings.system_device,
				},
				record_seconds,
			)
			return
		case "smoke":
			smoke = true
		case "shot":
			shot = true
		case "decode":
			decode_test(open_path)
			return
		case "decode-compare":
			decode_compare_test(open_path)
			return
		case "scrub":
			run_scrub_benchmark(open_path, scrub_benchmark_steps, scrub_benchmark_step_frames)
			return
		case "player":
			player_test = true
		case "player-seek":
			player_seek_test = true
		case "av-sync":
			av_sync_test = true
		case "rate":
			rate_test = true
		case "audio":
			preview_audio_test(open_path)
			preview_audio_shutdown()
			return
		case "system-audio":
			recorder.system_audio_test(app_settings.system_device)
			return
		case "scale":
			recorder.scale_test()
			return
		case "list-sources":
			list_sources()
			return
		case "list-audio-devices":
			list_audio_devices()
			return
		case:
			spec, known := test_spec_by_name(test_name)
			if known {
				fmt.eprintf("--test %s: no in-process runner (use %s)\n", test_name, spec.flag)
			} else {
				fmt.eprintf("--test %s: unknown test name\n", test_name)
			}
			os.exit(2)
		}
		headless_playback = player_test || player_seek_test || av_sync_test || rate_test
	}

	if list_audio_devices_flag {
		list_audio_devices()
		return
	}

	if thumbs_test {
		run_thumbs_test(open_path)
		return
	}

	if timeline_test_flag {
		timeline_test()
		return
	}

	if project_test {
		run_project_test(open_path, keep_project)
		return
	}

	if cap_project_test_flag {
		cap_project_test(open_path)
		return
	}

	if cap_write_test_flag {
		cap_project_write_test(open_path)
		return
	}

	if export_test {
		if open_project_path != "" {
			run_export_project_test(open_project_path)
		} else {
			run_export_test(open_path)
		}
		return
	}

	if decode_test_flag {
		decode_test(open_path)
		return
	}

	if decode_compare_flag {
		decode_compare_test(open_path)
		return
	}

	if scrub_benchmark {
		run_scrub_benchmark(open_path, scrub_benchmark_steps, scrub_benchmark_step_frames)
		return
	}

	if audio_test {
		preview_audio_test(open_path)
		preview_audio_shutdown()
		return
	}

	if system_audio_test_flag {
		recorder.system_audio_test(app_settings.system_device)
		return
	}

	if scale_test_flag {
		recorder.scale_test()
		return
	}

	if list_sources_flag {
		list_sources()
		return
	}

	if record_test {
		run_record_test(
			{
				fps = record_fps,
				source = record_source,
				mic = record_mic,
				system_audio = record_system_audio,
				mic_device = app_settings.mic_device,
				system_device = app_settings.system_device,
			},
			record_seconds,
		)
		return
	}

	if mux_test {
		run_mux_test()
		return
	}

	if mic_test {
		run_mic_test()
		return
	}

	if encode_test {
		run_encode_test()
		return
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
		if recorder.session_active() {
			_, _ = recorder.session_stop()
		}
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
	bui.BK_bind(app.ctx, "ctrl+z", rawptr(ACTION_UNDO))
	bui.BK_bind(app.ctx, "ctrl+shift+z", rawptr(ACTION_REDO))
	bui.BK_bind(app.ctx, "ctrl+y", rawptr(ACTION_REDO))
	bui.BK_bind(app.ctx, "ctrl+s", rawptr(ACTION_SAVE))
	bui.BK_bind(app.ctx, "ctrl+e", rawptr(ACTION_EXPORT))
	bui.BK_bind(app.ctx, "ctrl+o", rawptr(ACTION_OPEN))
	bui.BK_bind(app.ctx, "F9", rawptr(ACTION_PAUSE))

	// The kit applies a theme to the context it exists in; setting it before
	// `BK_context_new` leaves the new context on the default (light) theme.
	bui.BK_set_theme("dark")

	if shot {
		test_begin("shot", .Hardware)
		if open_project_path != "" {
			editor_open_project(open_project_path)
		} else if open_path != "" {
			editor_load(open_path)
		}
		shot_path := test_path("shot.png")
		defer delete(shot_path)
		deadline := time.now()
		for !player_has_frame() && time.duration_seconds(time.since(deadline)) < 2 {
			player_update()
			time.sleep(10 * time.Millisecond)
		}
		render_shot(1180, 760, strings.clone_to_cstring(shot_path, context.temp_allocator))

		if editor.timeline_draw_w > 0 {
			w := f32(editor.timeline_draw_w)
			steps := 60
			accepted := 0
			last_exact := f64(-1)
			started := time.now()
			editor_begin_scrub(w * 0.1)
			for step in 0 ..< steps {
				editor_scrub_to(w * (0.1 + 0.8 * f32(step) / f32(steps - 1)))
				for _ in 0 ..< 12 {
					timeline_frame(nil, editor.timeline_node)
					if editor.scrub_exact && editor.scrub_exact_time != last_exact {
						accepted += 1
						last_exact = editor.scrub_exact_time
						break
					}
					time.sleep(2 * time.Millisecond)
				}
			}
			elapsed := time.duration_milliseconds(time.since(started))
			stats := decode_stats()
			test_metric("drag_accepted", f64(accepted))
			test_metric("drag_steps", f64(steps))
			test_metric("drag_ms", elapsed)
			test_metric("restarts", f64(stats.restarts))
			test_metric("requests", f64(stats.requests))
			test_require(accepted > 0, "the scrub drag produced no exact frames")
			fmt.println(
				"verify drag accepted", accepted, "of", steps,
				"ms", elapsed,
				"restarts", stats.restarts,
				"requests", stats.requests,
				"backend", stats.backend,
			)
			scrub_path := test_path("scrub-shot.png")
			defer delete(scrub_path)
			render_shot(1180, 760, strings.clone_to_cstring(scrub_path, context.temp_allocator))
			editor_end_scrub()
			for _ in 0 ..< 100 {
				timeline_frame(nil, editor.timeline_node)
				if !editor.scrub_release {
					break
				}
				time.sleep(5 * time.Millisecond)
			}
		}
		test_end()
		shutdown_editor_services()
		bui.BK_context_free(app.ctx)
		bui.BK_node_free(app.root)
		return
	}

	if bui.BK_window_supported() == 0 {
		if smoke || shot {
			test_begin(smoke ? "smoke" : "shot", .Hardware)
			test_abort("BUI has no native window host on this platform")
		}
		fmt.println("BUI has no native window host on this platform")
		bui.BK_context_free(app.ctx)
		bui.BK_node_free(app.root)
		return
	}

	bui.BUI_gpu_set_default(1)
	app.win = bui.BK_window_new(app.ctx, "Cap Studio — Odin spike", 1180, 760)
	player.win = app.win
	callbacks := bui.BKWindowCallbacks {
		on_timer = on_timer,
		on_frame = on_frame,
		on_focus = on_focus,
	}
	bui.BK_window_set_callbacks(app.win, &callbacks)
	bui.BK_window_show(app.win)
	bui.BK_window_set_gpu(app.win, 1)
	diag_subclass_window(app.win)

	if smoke {
		test_begin("smoke", .Hardware)
		bui.BK_window_render_now(app.win)
		test_metric("gpu", f64(bui.BK_window_gpu(app.win)))
		fmt.println("smoke ok: native window created and rendered")
		test_end()
		shutdown_app_window()
		return
	}

	if rate_test {
		run_video_rate_test(app.win, open_path, rate_test_speed)
		shutdown_app_window()
		return
	}

	if av_sync_test {
		run_video_sync_test(app.win, open_path, open_project_path, av_sync_seconds)
		shutdown_app_window()
		return
	}

	if player_test {
		run_player_test(app.win, open_path, open_project_path, player_seconds)
		shutdown_app_window()
		return
	}

	if player_seek_test {
		run_player_seek_test(app.win, open_path, open_project_path, player_seek_seconds)
		shutdown_app_window()
		return
	}

	bui.BK_window_timer(app.win, 1000)

	if open_project_path != "" {
		editor_open_project(open_project_path)
	} else if open_path != "" {
		editor_load(open_path)
	}

	fmt.println("BUI", string(bui.BK_version_string()))
	bui.BK_window_run()

	shutdown_app_window()
}
