package export_gpu

import "core:fmt"
import "core:os"
import "core:thread"

import "base:runtime"

import "../export"
import "../model"

// The cancel watcher outlives run_project's frame by a scheduling window, so
// the control it signals lives with the package for the one-shot child process.
@(private)
child_control: export.Render_Control

run_project :: proc(project_path, output: string, bits_per_pixel := 0.0) -> (code: int, err: string) {
	timeline, _, loaded, load_err := model.project_load(project_path)
	if !loaded {
		return export.CHILD_EXIT_FAILED, load_err
	}
	defer model.timeline_clear(&timeline)

	child_control = {}
	child_control.on_progress = report_progress

	watcher := thread.create(cancel_watcher)
	if watcher != nil {
		watcher.data = rawptr(&child_control)
		thread.start(watcher)
	}

	_, ok, run_err := run(&timeline, output, &child_control, {preference = .Discrete, bits_per_pixel = bits_per_pixel})
	if ok {
		return 0, ""
	}
	if export.control_cancelled(&child_control) {
		return export.CHILD_EXIT_CANCELLED, ""
	}
	return export.CHILD_EXIT_FAILED, run_err
}

@(private)
report_progress :: proc(_: rawptr, progress: f64) {
	fmt.printf("%s%.6f\n", export.CHILD_PROGRESS_PREFIX, progress)
}

// The watcher sits in a blocking kernel read until the parent closes the pipe,
// so it is deliberately not joined: the process exits right after the export.
@(private)
cancel_watcher :: proc(t: ^thread.Thread) {
	context = runtime.default_context()
	control := cast(^export.Render_Control)t.data
	buf: [1]u8
	_, _ = os.read(os.stdin, buf[:1])
	export.control_cancel(control)
}
