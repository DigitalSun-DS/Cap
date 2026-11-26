package main

import "core:c"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:time"
import "base:runtime"

import stbi "vendor:stb/image"

import "bui"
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
	display_toggle: ^bui.BKNode,
	window_toggle:  ^bui.BKNode,
	area_toggle:    ^bui.BKNode,
	camera_toggle:  ^bui.BKNode,
	mic_toggle:     ^bui.BKNode,
	quality:        ^bui.BKNode,
	fps:            ^bui.BKNode,
	preview_slider: ^bui.BKNode,
	bitrate:        ^bui.BKNode,
	hardware:       ^bui.BKNode,
	project_name:   ^bui.BKNode,
	dark:           bool,
}

app: App
scratch: [512]u8

quality_items := [3]cstring{"1080p", "1440p", "4K"}
fps_items := [3]cstring{"30 fps", "60 fps", "120 fps"}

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
	seconds := recorder.session_seconds()
	s := fmt.bprintf(scratch[:len(scratch) - 1], "Recording %02d:%02d", seconds / 60, seconds % 60)
	scratch[len(s)] = 0
	bui.set_str(app.timer_label, "text", cstring(&scratch[0]))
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

	sep := bui.node("separator")
	bui.add(body, sep)

	devices := bui.node("row")
	bui.set_num(devices, "spacing", 6)
	app.camera_toggle = toggle("Camera", true)
	app.mic_toggle = toggle("Microphone", true)
	bui.add(devices, app.camera_toggle)
	bui.add(devices, app.mic_toggle)
	bui.add(body, devices)

	bui.add(body, bui.node("separator"))

	app.quality = dropdown("Quality", quality_items[:], 0)
	bui.add(body, app.quality)
	app.fps = dropdown("Frame rate", fps_items[:], 1)
	bui.add(body, app.fps)

	bui.add(body, bui.node("separator"))

	app.record_button = button("Record")
	bui.set_num(app.record_button, "emboss", 1)
	bui.add(body, app.record_button)

	app.timer_label = label("Recording 00:00")
	bui.add(body, app.timer_label)

	return left
}

build_preview :: proc() -> ^bui.BKNode {
	p, body := panel("Preview")
	if body != nil {
		frame := bui.node("frame")
		bui.set_num(frame, "padding", 0)

		preview := bui.node("video")
		bui.add(frame, preview)
		bui.BK_geom_set_manager(preview, bui.BK_GEOM_PACK)
		bui.BK_geom_set(preview, "reqwidth", 720)
		bui.BK_geom_set(preview, "reqheight", 240)
		bui.BK_geom_set(preview, "fill", 1)
		bui.BK_geom_set(preview, "expand", 1)
		editor.preview = preview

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

		editor.fit_button = button("Fit")
		bui.set_num(editor.fit_button, "weight", 0)
		bui.add(transport, editor.fit_button)
		bui.add(body, transport)
	}
	return p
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

	spacer := label("")
	bui.set_num(spacer, "weight", 1)
	bui.add(controls, spacer)
	bui.add(body, controls)

	timeline := bui.node("custom")
	bui.set_num(timeline, "height", 5)
	bui.add(body, timeline)
	editor.timeline = timeline

	bui.add(body, label("Drag to seek · wheel to zoom"))
	return p
}

build_settings :: proc() -> ^bui.BKNode {
	p, body := panel("Settings (demo)")
	if body == nil {
		return p
	}
	bui.set_num(p, "collapsed", 1)
	app.preview_slider = slider("Preview scale", 0, 2, 1)
	bui.add(body, app.preview_slider)
	app.bitrate = number("Bitrate (Mbps)", 4, 100, 12)
	bui.add(body, app.bitrate)
	app.hardware = toggle("Hardware encoder", true)
	bui.add(body, app.hardware)
	name := bui.node("text")
	bui.set_str(name, "label", "Project name")
	bui.set_str(name, "value", "Untitled")
	app.project_name = name
	bui.add(body, name)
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
	bui.set_num(right, "spacing", 8)
	bui.set_num(right, "weight", 66)
	bui.add(right, build_preview())
	bui.add(right, build_editor())
	bui.add(right, build_settings())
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

toggle_recording :: proc() {
	if recorder.session_active() {
		path, err := recorder.session_stop()
		bui.set_str(app.record_button, "text", "Record")
		if err != "" {
			set_status("Recording failed: %s", err)
		} else {
			editor_load(path)
			set_status("Saved %s", string(filepath.base(path)))
		}
	} else {
		fps := 30
		if app.fps != nil {
			switch int(bui.get_num(app.fps, "value")) {
			case 1:
				fps = 60
			case 2:
				fps = 120
			}
		}
		path, err := recorder.session_start(fps)
		if err != "" {
			set_status("Record failed: %s", err)
			update_clock()
			return
		}
		bui.set_str(app.record_button, "text", "Stop")
		set_status("Recording to %s", string(filepath.base(path)))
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
	bui.set_num(app.display_toggle, "value", selected == app.display_toggle ? f64(1) : f64(0))
	bui.set_num(app.window_toggle, "value", selected == app.window_toggle ? f64(1) : f64(0))
	bui.set_num(app.area_toggle, "value", selected == app.area_toggle ? f64(1) : f64(0))
	set_status("Capture target set to %s", string(bui.get_str(selected, "label")))
}

on_change :: proc(node: ^bui.BKNode, value: f64) {
	if node == app.quality {
		set_status("Quality set to %s", string(quality_name(int(value))))
	} else if node == app.fps {
		set_status("Frame rate set to %s", string(fps_name(int(value))))
	} else if node == app.camera_toggle {
		set_status("Camera %s", value != 0 ? "enabled" : "disabled")
	} else if node == app.mic_toggle {
		set_status("Microphone %s", value != 0 ? "enabled" : "disabled")
	} else if node == app.display_toggle || node == app.window_toggle || node == app.area_toggle {
		select_target(node)
	} else if node == app.hardware {
		set_status("Hardware encoder %s", value != 0 ? "on" : "off")
	} else if node == app.preview_slider {
		set_status("Preview scale %.2f", value)
	} else if node == app.bitrate {
		set_status("Bitrate %d Mbps", int(value))
	}
}

on_click :: proc(node: ^bui.BKNode) {
	if node == app.record_button {
		toggle_recording()
	} else if node == app.theme_button {
		toggle_theme()
	} else if node == editor.play_button {
		editor_toggle_play()
	} else if node == editor.fit_button {
		editor_fit()
	} else if node == editor.zoom_in {
		editor_zoom_center(1.0 / 1.5)
	} else if node == editor.zoom_out {
		editor_zoom_center(1.5)
	} else if node != nil {
		set_status("TODO: %s", string(bui.get_str(node, "text")))
	}
}

emit :: proc "c" (_: rawptr, node: ^bui.BKNode, kind: c.int, _: rawptr, a: f64, _: f64) {
	context = runtime.default_context()
	switch kind {
	case bui.BK_EV_CLICK:
		on_click(node)
	case bui.BK_EV_CHANGE:
		on_change(node, a)
	case:
	}
}

on_timer :: proc "c" (_: rawptr, win: ^bui.BKWindow, _: c.int) {
	context = runtime.default_context()
	if recorder.session_active() {
		update_clock()
	}
	if win != nil {
		bui.BK_window_timer(win, 1000)
	}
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
	path := ".build/encode-test.mp4"
	width, height, fps := 640, 360, 30
	enc, err := recorder.encoder_start(path, width, height, fps)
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
	if err := recorder.mic_start(&m); err != "" {
		fmt.eprintln("mic-test:", err)
		return
	}
	time.sleep(3 * time.Second)
	recorder.mic_stop(&m)
	samples := recorder.mic_samples(&m)
	werr := recorder.write_wav(".build/mic-test.wav", samples)
	fmt.printf("mic-test: %d samples, wav=%v\n", len(samples), werr)
	recorder.mic_free(&m)
}

run_mux_test :: proc() {
	ok, err := recorder.mux_audio(".build/encode-test.mp4", ".build/mic-test.wav", ".build/mux-test.mp4")
	fmt.println("mux-test", ok, err)
}

run_record_test :: proc() {
	started_path, err := recorder.session_start(30)
	if err != "" {
		fmt.eprintln("record-test:", err)
		return
	}
	time.sleep(1 * time.Second)
	path, stop_err := recorder.session_stop()
	fmt.println("record-test started:", started_path)
	if stop_err != "" {
		fmt.eprintln("record-test stop:", stop_err)
		return
	}
	fmt.println("record-test output:", path)
}

main :: proc() {
	smoke := false
	shot := false
	encode_test := false
	mic_test := false
	mux_test := false
	record_test := false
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
	}

	open_path := ""
	for i := 1; i < len(os.args); i += 1 {
		if os.args[i] == "--open" && i + 1 < len(os.args) {
			open_path = os.args[i + 1]
		}
	}

	if record_test {
		run_record_test()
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
	bui.BK_set_theme("dark")
	app.root = build_ui()
	editor_init()
	if open_path != "" {
		editor_load(open_path)
	}

	app.ctx = bui.BK_context_new(app.root)
	host := bui.BKHost {
		emit = emit,
	}
	bui.BK_context_set_host(app.ctx, &host)

	// The kit applies a theme to the context it exists in; setting it before
	// `BK_context_new` leaves the new context on the default (light) theme.
	bui.BK_set_theme("dark")

	if shot {
		if open_path != "" {
			time.sleep(600 * time.Millisecond)
		}
		render_shot(1180, 760, ".build/shot.png")
		editor_unload()
		bui.BK_context_free(app.ctx)
		bui.BK_node_free(app.root)
		return
	}

	if bui.BK_window_supported() == 0 {
		fmt.println("BUI has no native window host on this platform")
		bui.BK_context_free(app.ctx)
		bui.BK_node_free(app.root)
		return
	}

	app.win = bui.BK_window_new(app.ctx, "Cap Studio — Odin spike", 1180, 760)
	callbacks := bui.BKWindowCallbacks {
		on_timer = on_timer,
	}
	bui.BK_window_set_callbacks(app.win, &callbacks)
	bui.BK_window_show(app.win)

	if smoke {
		bui.BK_window_render_now(app.win)
		fmt.println("smoke ok: native window created and rendered")
		editor_unload()
		bui.BK_window_free(app.win)
		bui.BK_context_free(app.ctx)
		bui.BK_node_free(app.root)
		return
	}

	bui.BK_window_set_gpu(app.win, 1)
	bui.BK_window_timer(app.win, 1000)

	fmt.println("BUI", string(bui.BK_version_string()))
	bui.BK_window_run()

	editor_unload()
	bui.BK_window_free(app.win)
	bui.BK_context_free(app.ctx)
	bui.BK_node_free(app.root)
}
