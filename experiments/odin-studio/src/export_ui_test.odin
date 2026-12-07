package main

import "core:fmt"
import "core:os"
import "core:os/os2"
import "core:strings"
import "core:time"

import "bui"
import "export"
import "harness"
import "model"
import "scene"
import "testargs"

export_ui_button_text :: proc() -> string {
	if editor.export_button == nil {
		return ""
	}
	text := bui.get_str(editor.export_button, "text")
	if text == nil {
		return ""
	}
	return string(text)
}

export_ui_progress_text :: proc() -> string {
	if editor.export_progress == nil {
		return ""
	}
	text := bui.get_str(editor.export_progress, "text")
	if text == nil {
		return ""
	}
	return string(text)
}

export_ui_wait :: proc(timeout: time.Duration) -> (finished: bool, progress_peak: f64) {
	deadline := time.now()
	for time.since(deadline) < timeout {
		if export_job_active() {
			progress_peak = max(progress_peak, export_job_progress())
		}
		export_job_update()
		if !export_job_active() {
			return true, progress_peak
		}
		time.sleep(5 * time.Millisecond)
	}
	return false, progress_peak
}

export_ui_project_size :: proc() -> (width, height: int) {
	track_index, has_program := scene.program_track(&editor.timeline)
	if !has_program {
		return 0, 0
	}
	track := model.timeline_track(&editor.timeline, track_index)
	if track == nil || len(track.clips) == 0 {
		return 0, 0
	}
	source_index := track.clips[0].source
	if source_index < 0 || source_index >= len(editor.timeline.sources) {
		return 0, 0
	}
	source := editor.timeline.sources[source_index]
	return export.output_size(source.width, source.height)
}

export_ui_png_luma :: proc(pixels: []u8) -> f64 {
	if len(pixels) < 4 {
		return 0
	}
	sum := 0.0
	count := len(pixels) / 4
	for index in 0 ..< count {
		r := f64(pixels[index * 4 + 0]) / 255
		g := f64(pixels[index * 4 + 1]) / 255
		b := f64(pixels[index * 4 + 2]) / 255
		sum += 0.2126 * r + 0.7152 * g + 0.0722 * b
	}
	return sum / f64(count)
}

run_export_ui_test :: proc(args: ^testargs.Args) {
	harness.test_begin("export-ui", .Hardware)
	if editor.export_button == nil || editor.export_progress == nil || editor.render_frame_button == nil || app.status == nil {
		harness.test_abort("the UI was not built")
		return
	}

	editor_reset()
	ui_click(editor.export_button)
	empty_status := ui_status()
	harness.test_metric("empty_guard", empty_status == "Nothing to export" ? 1 : 0)
	_ = harness.test_require(
		empty_status == "Nothing to export",
		"an export click with no clips reports nothing to export: '%s'",
		empty_status,
	)

	ui_click(editor.render_frame_button)
	frame_empty_status := ui_status()
	harness.test_metric("frame_empty_guard", frame_empty_status == "Nothing to render" ? 1 : 0)
	_ = harness.test_require(
		frame_empty_status == "Nothing to render",
		"a frame click with no clips reports nothing to render: '%s'",
		frame_empty_status,
	)

	if !harness.test_require(
		!export_timeline_to(""),
		"an export with an empty path must not start a job",
	) {
		harness.test_end()
		return
	}
	missing_path_status := ui_status()
	harness.test_metric("missing_path", missing_path_status == "Export failed: no output path" ? 1 : 0)
	_ = harness.test_require(
		missing_path_status == "Export failed: no output path",
		"a rejected export names the failure: '%s'",
		missing_path_status,
	)
	_ = harness.test_require(!export_job_active(), "a rejected export leaves no job running")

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

	frame_path := harness.test_path("export-ui-frame.png")
	defer delete(frame_path)
	frame_staging := fmt.aprintf("%s.partial.png", frame_path)
	defer delete(frame_staging)
	_ = os.remove(frame_path)
	_ = os.remove(frame_staging)
	expected_frame_w, expected_frame_h := export_ui_project_size()
	if !harness.test_require(render_frame_to(frame_path, 1.0), "the frame render should start") {
		harness.test_end()
		return
	}
	harness.test_metric("frame_started", 1)
	frame_button_text := ""
	if editor.render_frame_button != nil {
		if text := bui.get_str(editor.render_frame_button, "text"); text != nil {
			frame_button_text = string(text)
		}
	}
	_ = harness.test_require(frame_button_text == "Rendering…", "the frame button reports progress: '%s'", frame_button_text)

	frame_finished, _ := export_ui_wait(60 * time.Second)
	frame_status := ui_status()
	frame_bytes := os.file_size_from_path(frame_path)
	frame_w, frame_h, frame_luma := 0, 0, 0.0
	if image, loaded := render_load_png(strings.clone_to_cstring(frame_path, context.temp_allocator)); loaded {
		frame_w = image.width
		frame_h = image.height
		frame_luma = export_ui_png_luma(image.pixels)
		delete(image.pixels)
	}
	frame_size_ok := frame_w == expected_frame_w && frame_h == expected_frame_h && expected_frame_w > 0
	harness.test_metric("frame_finished", frame_finished ? 1 : 0)
	harness.test_metric("frame_png", os.exists(frame_path) ? 1 : 0)
	harness.test_metric("frame_bytes", f64(frame_bytes))
	harness.test_metric("frame_w", f64(frame_w))
	harness.test_metric("frame_h", f64(frame_h))
	harness.test_metric("frame_luma", frame_luma)
	harness.test_metric("frame_size_ok", frame_size_ok ? 1 : 0)
	_ = harness.test_require(frame_finished, "the frame render should finish")
	_ = harness.test_require(
		frame_status == "Rendered export-ui-frame.png",
		"a finished frame names the file: '%s'",
		frame_status,
	)
	_ = harness.test_require(frame_bytes > 0, "the frame wrote a non-empty PNG")
	_ = harness.test_require(
		frame_size_ok,
		"the frame is %dx%d, the project output is %dx%d",
		frame_w,
		frame_h,
		expected_frame_w,
		expected_frame_h,
	)
	_ = harness.test_require(frame_luma >= 0.02, "the frame has visible content: luma %.4f", frame_luma)
	_ = harness.test_require(!os.exists(frame_staging), "a finished frame leaves no partial PNG")
	frame_button_text = ""
	if editor.render_frame_button != nil {
		if text := bui.get_str(editor.render_frame_button, "text"); text != nil {
			frame_button_text = string(text)
		}
	}
	_ = harness.test_require(frame_button_text == "Render frame", "the frame button is restored: '%s'", frame_button_text)

	bad_frame := harness.test_path("export-ui-frame-dir")
	defer delete(bad_frame)
	_ = os2.make_directory_all(bad_frame)
	bad_staging := fmt.aprintf("%s.partial.png", bad_frame)
	defer delete(bad_staging)
	_ = os.remove(bad_staging)
	_ = harness.test_require(render_frame_to(bad_frame, 1.0), "a frame job whose destination is a directory should start")
	bad_finished, _ := export_ui_wait(60 * time.Second)
	bad_status := ui_status()
	harness.test_metric("frame_failed", bad_finished && strings.has_prefix(bad_status, "Render failed:") ? 1 : 0)
	_ = harness.test_require(bad_finished, "the failed frame job should finish")
	_ = harness.test_require(
		strings.has_prefix(bad_status, "Render failed:"),
		"a failed frame names the failure: '%s'",
		bad_status,
	)
	_ = harness.test_require(!os.exists(bad_staging), "a failed frame leaves no partial PNG")

	cancel_path := harness.test_path("export-ui-cancel.mp4")
	defer delete(cancel_path)
	_ = os.remove(cancel_path)
	if !harness.test_require(export_timeline_to(cancel_path), "the export should start") {
		harness.test_end()
		return
	}
	harness.test_metric("started", 1)
	progress_text := export_ui_progress_text()
	progress_factor := bui.get_num(editor.export_progress, "factor")
	harness.test_metric("progress_shown", strings.has_prefix(progress_text, "Exporting…") ? 1 : 0)
	_ = harness.test_require(
		strings.has_prefix(progress_text, "Exporting…"),
		"the export progress reports the percent: '%s'",
		progress_text,
	)
	_ = harness.test_require(
		progress_factor >= 0 && progress_factor <= 1,
		"the progress fill stays in range: %.3f",
		progress_factor,
	)
	_ = harness.test_require(
		export_job_active(),
		"the export job is active until it is polled",
	)

	ui_click(editor.export_button)
	cancelling_status := ui_status()
	harness.test_metric("still_running", export_job_active() ? 1 : 0)
	_ = harness.test_require(
		export_job_active() && cancelling_status != "Cancelling export…",
		"a click during an export does not cancel it: '%s'",
		cancelling_status,
	)
	export_timeline()
	cancelling_after := ui_status()
	_ = harness.test_require(
		cancelling_after == "Cancelling export…",
		"the cancel command reports it is stopping: '%s'",
		cancelling_after,
	)
	cancelled_finished, _ := export_ui_wait(60 * time.Second)
	cancelled_status := ui_status()
	harness.test_metric("cancel_finished", cancelled_finished ? 1 : 0)
	harness.test_metric("cancelled", cancelled_status == "Export cancelled" ? 1 : 0)
	_ = harness.test_require(cancelled_finished, "the cancelled export should stop")
	_ = harness.test_require(
		cancelled_status == "Export cancelled",
		"a cancelled export reports its outcome: '%s'",
		cancelled_status,
	)
	_ = harness.test_require(
		!os.exists(cancel_path),
		"a cancelled export leaves no file at the destination",
	)
	cancel_staging := fmt.aprintf("%s.partial.mp4", cancel_path)
	defer delete(cancel_staging)
	_ = harness.test_require(
		!os.exists(cancel_staging),
		"a cancelled export removes its staging file",
	)

	output := harness.test_path("export-ui.mp4")
	defer delete(output)
	_ = os.remove(output)
	if !harness.test_require(export_timeline_to(output), "the second export should start") {
		harness.test_end()
		return
	}
	started_at := time.now()
	finished, progress_peak := export_ui_wait(120 * time.Second)
	seconds := time.duration_seconds(time.since(started_at))
	exported_status := ui_status()
	harness.test_metric("finished", finished ? 1 : 0)
	harness.test_metric("exported", exported_status == "Exported export-ui.mp4" ? 1 : 0)
	harness.test_metric("export_bytes", f64(os.file_size_from_path(output)))
	harness.test_metric("export_seconds", seconds)
	harness.test_metric("progress_peak", progress_peak)
	_ = harness.test_require(finished, "the export should finish")
	_ = harness.test_require(
		exported_status == "Exported export-ui.mp4",
		"a finished export names the file: '%s'",
		exported_status,
	)
	_ = harness.test_require(
		export_ui_button_text() == "Export…",
		"the export button is restored: '%s'",
		export_ui_button_text(),
	)
	_ = harness.test_require(
		export_ui_progress_text() == "",
		"the progress indicator is cleared: '%s'",
		export_ui_progress_text(),
	)
	_ = harness.test_require(
		os.file_size_from_path(output) > 0,
		"the export wrote a non-empty file",
	)
	_ = os.remove(frame_path)
	harness.test_end()
}
