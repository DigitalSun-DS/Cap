package main

import "core:fmt"
import "core:os"
import "core:time"

import "bui"
import "harness"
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

run_export_ui_test :: proc(args: ^testargs.Args) {
	harness.test_begin("export-ui", .Software)
	if editor.export_button == nil || app.status == nil {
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

	cancel_path := harness.test_path("export-ui-cancel.mp4")
	defer delete(cancel_path)
	_ = os.remove(cancel_path)
	if !harness.test_require(export_timeline_to(cancel_path), "the export should start") {
		harness.test_end()
		return
	}
	harness.test_metric("started", 1)
	_ = harness.test_require(
		export_ui_button_text() == "Exporting…",
		"the export button reports progress: '%s'",
		export_ui_button_text(),
	)
	_ = harness.test_require(
		export_job_active(),
		"the export job is active until it is polled",
	)

	ui_click(editor.export_button)
	cancelling_status := ui_status()
	_ = harness.test_require(
		cancelling_status == "Cancelling export…",
		"a click during an export cancels: '%s'",
		cancelling_status,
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
		os.file_size_from_path(output) > 0,
		"the export wrote a non-empty file",
	)
	harness.test_end()
}
