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
	clips := model.timeline_media_clips(&entry.timeline)
	if len(clips) == 0 {
		return false, fmt.aprintf("nothing to export")
	}
	return export.render_controlled(
		entry.timeline.sources[:],
		clips,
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
	if len(model.timeline_media_clips(timeline)) == 0 {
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

export_job_poll :: proc() -> (finished: bool, ok: bool, output, message: string, cancelled: bool) {
	sync.lock(&export_job.mutex)
	done, succeeded, path, text, was_cancelled := job.take(&export_job.engine)
	sync.unlock(&export_job.mutex)
	if !done {
		return false, false, "", "", false
	}
	if export_job.thread != nil {
		thread.join(export_job.thread)
		thread.destroy(export_job.thread)
		export_job.thread = nil
	}
	model.timeline_clear(&export_job.timeline)
	return true, succeeded, path, text, was_cancelled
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
	clip_count := len(model.timeline_media_clips(&editor.timeline))
	#partial switch export.command(export_job_active(), clip_count) {
	case .Cancel:
		export_job_cancel()
		set_status("Cancelling export…")
		return
	case .Empty:
		set_status("Nothing to export")
		return
	}

	dir := recorder.recordings_dir()
	defer delete(dir)
	initial := export.default_name(editor.project_name)
	defer delete(initial)

	filters := [2]cstring{"Video\t*.mp4", "All files\t*"}
	set_status("Choose where to export…")
	if chosen, ok := ask_path(
		"Export video",
		1,
		filters[:],
		strings.clone_to_cstring(initial, context.temp_allocator),
		strings.clone_to_cstring(dir, context.temp_allocator),
	); ok {
		defer delete(chosen)
		path := export.output_path(chosen)
		defer delete(path)
		export_timeline_to(path)
	}
}

export_timeline_to :: proc(path: string) -> bool {
	started, err := export_job_start(&editor.timeline, path)
	if !started {
		set_status("Export failed: %s", err)
		return false
	}
	set_status("Exporting %s…", string(filepath.base(path)))
	if editor.export_button != nil {
		bui.set_str(editor.export_button, "text", "Exporting…")
	}
	return true
}

export_job_update :: proc() {
	finished, ok, output, message, cancelled := export_job_poll()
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
