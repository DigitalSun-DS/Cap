package export_gpu

import "core:fmt"
import "core:os"
import "core:sync"
import "core:thread"

import "base:runtime"

import "../export"
import "../frame_budget"
import "../model"

// The cancel watcher outlives run_project's frame by a scheduling window, so
// the control it signals lives with the package for the one-shot child process.
@(private)
child_control: export.Render_Control

@(private)
child_budget_state: frame_budget.Shared
@(private)
child_budget_once: sync.Once

@(private)
child_budget_create :: proc() {
	child_budget_state = frame_budget.shared_init_default()
}

@(private)
child_budget :: proc() -> ^frame_budget.Shared {
	sync.once_do(&child_budget_once, child_budget_create)
	return &child_budget_state
}

run_project :: proc(
	project_path, output: string,
	bits_per_pixel := 0.0,
	parent_pipe := false,
	width := u32(0),
	height := u32(0),
	fps_n := u32(0),
	fps_d := u32(0),
) -> (code: int, err: string) {
	timeline, _, loaded, load_err := model.project_load(project_path)
	if !loaded {
		return export.CHILD_EXIT_FAILED, load_err
	}
	defer model.timeline_clear(&timeline)

	child_control = {}
	child_control.on_progress = report_progress
	start_cancel_watcher(parent_pipe)

	_, ok, run_err := run(&timeline, output, &child_control, {
		preference     = .Discrete,
		width          = width,
		height         = height,
		fps_n          = fps_n,
		fps_d          = fps_d,
		bits_per_pixel = bits_per_pixel,
	}, child_budget())
	if ok {
		return 0, ""
	}
	if export.control_cancelled(&child_control) {
		return export.CHILD_EXIT_CANCELLED, ""
	}
	return export.CHILD_EXIT_FAILED, run_err
}

render_frame_project :: proc(
	project_path, output: string,
	seconds: f64,
	parent_pipe := false,
) -> (code: int, err: string) {
	timeline, _, loaded, load_err := model.project_load(project_path)
	if !loaded {
		return export.CHILD_EXIT_FAILED, load_err
	}
	defer model.timeline_clear(&timeline)

	child_control = {}
	child_control.on_progress = report_progress
	start_cancel_watcher(parent_pipe)

	ok, run_err := render_frame(&timeline, output, seconds, &child_control, {preference = .Discrete})
	if ok {
		return 0, ""
	}
	if export.control_cancelled(&child_control) {
		return export.CHILD_EXIT_CANCELLED, ""
	}
	return export.CHILD_EXIT_FAILED, run_err
}

// A parent-spawned child owns a pipe: closing it (parent exit or crash) or
// writing the cancel byte stops the render. A direct invocation has no watcher.
@(private)
start_cancel_watcher :: proc(parent_pipe: bool) {
	if !parent_pipe {
		return
	}
	watcher := thread.create(cancel_watcher)
	if watcher != nil {
		watcher.data = rawptr(&child_control)
		thread.start(watcher)
	}
}

@(private)
report_progress :: proc(_: rawptr, progress: f64) {
	fmt.printf("%s%.6f\n", export.CHILD_PROGRESS_PREFIX, progress)
}

// The watcher sits in a blocking kernel read until the parent writes the cancel
// byte or closes the pipe (EOF). Either is a cancel; without a pipe the watcher
// is never started, so a direct `--render-frame` runs to completion.
@(private)
cancel_watcher :: proc(t: ^thread.Thread) {
	context = runtime.default_context()
	control := cast(^export.Render_Control)t.data
	buf: [1]u8
	_, _ = os.read(os.stdin, buf[:1])
	export.control_cancel(control)
}
