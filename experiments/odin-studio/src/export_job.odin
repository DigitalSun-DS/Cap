package main

import "core:fmt"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"

import "base:runtime"

import "bui"
import "export"
import "job"
import "model"
import "recorder"

Export_Job :: struct {
	thread:  ^thread.Thread,
	timeline: model.Timeline,
	mutex:   sync.Mutex,
	control: export.Render_Control,
	engine:  job.Engine,
}

export_job: Export_Job
export_job_options: export.Export_Options

export_job_configure :: proc(options: export.Export_Options) {
	export_job_options = options
}

export_job_active :: proc() -> bool {
	sync.lock(&export_job.mutex)
	defer sync.unlock(&export_job.mutex)
	return job.active(&export_job.engine)
}

export_job_seconds :: proc() -> int {
	sync.lock(&export_job.mutex)
	defer sync.unlock(&export_job.mutex)
	return job.elapsed_seconds(&export_job.engine, time.time_to_unix_nano(time.now()))
}

export_job_progress :: proc() -> f64 {
	sync.lock(&export_job.mutex)
	defer sync.unlock(&export_job.mutex)
	return job.progress(&export_job.engine)
}

export_job_cancel :: proc() {
	if !export_job_active() {
		return
	}
	sync.lock(&export_job.mutex)
	defer sync.unlock(&export_job.mutex)
	job.request_cancel(&export_job.engine)
}

export_job_port :: proc() -> job.Port {
	return {
		ctx = rawptr(&export_job),
		control = rawptr(&export_job.control),
		run = export_job_port_run,
		cancel = export_job_port_cancel,
		progress = export_job_port_progress,
		cancelled = export_job_port_cancelled,
	}
}

export_job_port_run :: proc(ctx, control: rawptr) -> (ok: bool, err: string) {
	entry := cast(^Export_Job)ctx
	if entry == nil {
		return false, fmt.aprintf("no export job")
	}
	return export.render_controlled(
		entry.timeline.sources[:],
		entry.timeline.clips[:],
		entry.engine.output,
		cast(^export.Render_Control)control,
		export_job_options,
	)
}

export_job_port_cancel :: proc(ctx, control: rawptr) {
	export.control_cancel(cast(^export.Render_Control)control)
}

export_job_port_progress :: proc(ctx, control: rawptr) -> f64 {
	return export.control_progress(cast(^export.Render_Control)control)
}

export_job_port_cancelled :: proc(ctx, control: rawptr) -> bool {
	return export.control_cancelled(cast(^export.Render_Control)control)
}

export_worker :: proc(t: ^thread.Thread) {
	context = runtime.default_context()
	entry := cast(^Export_Job)t.data
	if entry == nil {
		return
	}

	ok, err := job.port_run(&entry.engine.port)
	sync.lock(&entry.mutex)
	job.finish(&entry.engine, ok, err)
	sync.unlock(&entry.mutex)
	if err != "" {
		delete(err)
	}
}

export_job_start :: proc(timeline: ^model.Timeline, output: string) -> (ok: bool, err: string) {
	started, start_err := job.start(&export_job.engine, output)
	if !started {
		return false, start_err
	}
	export_job.control = {}
	job.bind(&export_job.engine, export_job_port())
	if len(timeline.clips) == 0 {
		job.shutdown(&export_job.engine)
		return false, "nothing to export"
	}

	model.timeline_copy(&export_job.timeline, timeline)
	job.begin(&export_job.engine, time.time_to_unix_nano(time.now()))
	export_job.thread = thread.create(export_worker)
	if export_job.thread == nil {
		job.shutdown(&export_job.engine)
		model.timeline_clear(&export_job.timeline)
		return false, "could not start the export thread"
	}
	export_job.thread.data = rawptr(&export_job)
	thread.start(export_job.thread)
	return true, ""
}

export_job_poll :: proc() -> (finished: bool, ok: bool, output, message: string) {
	sync.lock(&export_job.mutex)
	done, succeeded, path, text, _ := job.take(&export_job.engine)
	sync.unlock(&export_job.mutex)
	if !done {
		return false, false, "", ""
	}
	if export_job.thread != nil {
		thread.join(export_job.thread)
		thread.destroy(export_job.thread)
		export_job.thread = nil
	}
	model.timeline_clear(&export_job.timeline)
	return true, succeeded, path, text
}

export_job_shutdown :: proc() {
	if !export_job_active() {
		return
	}
	sync.lock(&export_job.mutex)
	job.request_cancel(&export_job.engine)
	sync.unlock(&export_job.mutex)
	if export_job.thread != nil {
		thread.join(export_job.thread)
		thread.destroy(export_job.thread)
		export_job.thread = nil
	}
	model.timeline_clear(&export_job.timeline)
	sync.lock(&export_job.mutex)
	job.shutdown(&export_job.engine)
	sync.unlock(&export_job.mutex)
}

export_timeline :: proc() {
	if export_job_active() {
		export_job_cancel()
		set_status("Cancelling export…")
		return
	}
	if len(editor.timeline.clips) == 0 {
		set_status("Nothing to export")
		return
	}

	dir := recorder.recordings_dir()
	defer delete(dir)
	name := editor.project_name
	if name == "" {
		name = "timeline"
	}
	initial := fmt.aprintf("export-%s.mp4", name)
	defer delete(initial)

	filters := [2]cstring{"Video\t*.mp4", "All files\t*"}
	paths: [^]cstring
	set_status("Choose where to export…")
	count := bui.BK_file_dialog(
		"Export video",
		1,
		strings.clone_to_cstring(dir, context.temp_allocator),
		strings.clone_to_cstring(initial, context.temp_allocator),
		cast([^]cstring)&filters[0],
		len(filters),
		0,
		&paths,
	)
	if count > 0 && paths != nil && paths[0] != nil {
		path := string(paths[0])
		if !strings.has_suffix(path, ".mp4") {
			path = fmt.aprintf("%s.mp4", path)
			defer delete(path)
		}
		started, err := export_job_start(&editor.timeline, path)
		if !started {
			set_status("Export failed: %s", err)
		} else {
			set_status("Exporting %s…", string(filepath.base(path)))
			if editor.export_button != nil {
				bui.set_str(editor.export_button, "text", "Exporting…")
			}
		}
	}
	if paths != nil {
		bui.BK_file_dialog_free(paths)
	}
	focus_main_window()
}

export_job_update :: proc() {
	cancelled := job.cancel_requested(&export_job.engine)
	finished, ok, output, message := export_job_poll()
	if finished {
		if editor.export_button != nil {
			bui.set_str(editor.export_button, "text", "Export…")
		}
		if cancelled {
			set_status("Export cancelled")
		} else if ok {
			set_status("Exported %s", string(filepath.base(output)))
		} else {
			set_status("Export failed: %s", message)
		}
		if output != "" {
			delete(output)
		}
		if message != "" {
			delete(message)
		}
		return
	}
	if export_job_active() {
		if job.cancel_requested(&export_job.engine) {
			set_status("Cancelling export…")
		} else {
			set_status("Exporting… %d%%", int(export_job_progress() * 100))
		}
	}
}
