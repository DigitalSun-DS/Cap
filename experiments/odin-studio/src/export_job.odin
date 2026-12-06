package main

import "core:fmt"
import "core:os"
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
import "settings"

Export_Job :: struct {
	thread:      ^thread.Thread,
	timeline:    model.Timeline,
	mutex:       sync.Mutex,
	control:     export.Render_Control,
	engine:      job.Engine,
	output_kind: export.Child_Output,
	frame_time:  f64,
	options:     export.Child_Options,
}

export_job: Export_Job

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
	if len(model.timeline_media_clips(&entry.timeline)) == 0 {
		return false, fmt.aprintf("nothing to export")
	}
	switch entry.output_kind {
	case .Frame:
		return export.child_frame_run(
			os.args[0],
			&entry.timeline,
			entry.engine.output,
			entry.frame_time,
			cast(^export.Render_Control)control,
		)
	case .Video:
	}
	return export.child_export_run(
		os.args[0],
		&entry.timeline,
		entry.engine.output,
		cast(^export.Render_Control)control,
		entry.options,
	)
}

// Resolve the UI's export settings once, on the UI thread, when the job starts.
export_child_options :: proc() -> export.Child_Options {
	return export.child_options_from_settings(
		settings.app_settings.export_resolution,
		settings.app_settings.export_fps,
		settings.app_settings.export_quality,
		app.export_bpp,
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
	return export_job_begin(timeline, output, .Video, 0)
}

export_job_start_frame :: proc(timeline: ^model.Timeline, output: string, seconds: f64) -> (ok: bool, err: string) {
	return export_job_begin(timeline, output, .Frame, seconds)
}

export_job_begin :: proc(
	timeline: ^model.Timeline,
	output: string,
	output_kind: export.Child_Output,
	seconds: f64,
) -> (ok: bool, err: string) {
	started, start_err := job.start(&export_job.engine, output)
	if !started {
		return false, start_err
	}
	export_job.control = {}
	export_job.output_kind = output_kind
	export_job.frame_time = seconds
	export_job.options = export_child_options()
	job.bind(&export_job.engine, export_job_port())
	if len(model.timeline_media_clips(timeline)) == 0 {
		job.shutdown(&export_job.engine)
		return false, output_kind == .Frame ? "nothing to render" : "nothing to export"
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

export_ui_show_progress :: proc(progress: f64) {
	value := clamp(progress, 0, 1)
	if editor.export_button != nil {
		bui.set_num(editor.export_button, "visible", 0)
	}
	if editor.export_progress == nil {
		return
	}
	buf: [64]u8
	text := fmt.bprintf(buf[:], "Exporting… %d%%", int(value * 100))
	buf[len(text)] = 0
	bui.set_num(editor.export_progress, "visible", 1)
	bui.set_num(editor.export_progress, "factor", value)
	bui.set_str(editor.export_progress, "text", cstring(&buf[0]))
}

export_ui_show_button :: proc() {
	if editor.export_progress != nil {
		bui.set_num(editor.export_progress, "visible", 0)
		bui.set_num(editor.export_progress, "factor", 0)
		bui.set_str(editor.export_progress, "text", "")
	}
	if editor.export_button != nil {
		bui.set_num(editor.export_button, "visible", 1)
		bui.set_str(editor.export_button, "text", "Export…")
	}
}

export_timeline :: proc() {
	clip_count := len(model.timeline_media_clips(&editor.timeline))
	#partial switch export.command(export_job_active(), clip_count) {
	case .Cancel:
		export_job_cancel()
		set_status(export_job.output_kind == .Frame ? "Cancelling render…" : "Cancelling export…")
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
	export_ui_show_progress(0)
	return true
}

render_frame_action :: proc() {
	clip_count := len(model.timeline_media_clips(&editor.timeline))
	#partial switch export.command(export_job_active(), clip_count) {
	case .Cancel:
		export_job_cancel()
		set_status(export_job.output_kind == .Frame ? "Cancelling render…" : "Cancelling export…")
		return
	case .Empty:
		set_status("Nothing to render")
		return
	}

	requested := editor.playhead
	initial := export.frame_name_for(&editor.timeline, editor.project_name, requested)
	defer delete(initial)
	dir := recorder.recordings_dir()
	defer delete(dir)
	dir_arg := dir
	if editor.project_path != "" {
		dir_arg = filepath.dir(editor.project_path, context.temp_allocator)
	}

	filters := [2]cstring{"PNG\t*.png", "All files\t*"}
	set_status("Choose where to render the frame…")
	if chosen, ok := ask_path(
		"Render frame",
		1,
		filters[:],
		strings.clone_to_cstring(initial, context.temp_allocator),
		strings.clone_to_cstring(dir_arg, context.temp_allocator),
	); ok {
		defer delete(chosen)
		path := export.frame_output_path(chosen)
		defer delete(path)
		render_frame_to(path, requested)
	}
}

render_frame_to :: proc(path: string, seconds: f64) -> bool {
	started, err := export_job_start_frame(&editor.timeline, path, seconds)
	if !started {
		set_status("Render failed: %s", err)
		return false
	}
	set_status("Rendering %s…", string(filepath.base(path)))
	if editor.render_frame_button != nil {
		bui.set_str(editor.render_frame_button, "text", "Rendering…")
	}
	return true
}

export_job_update :: proc() {
	finished, ok, output, message, cancelled := export_job_poll()
	if finished {
		frame := export_job.output_kind == .Frame
		if frame {
			if editor.render_frame_button != nil {
				bui.set_str(editor.render_frame_button, "text", "Render frame")
			}
		} else {
			export_ui_show_button()
		}
		if cancelled {
			set_status(frame ? "Render cancelled" : "Export cancelled")
		} else if ok {
			set_status(frame ? "Rendered %s" : "Exported %s", string(filepath.base(output)))
		} else {
			set_status(frame ? "Render failed: %s" : "Export failed: %s", message)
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
		frame := export_job.output_kind == .Frame
		progress := frame ? 0 : export_job_progress()
		if !frame {
			export_ui_show_progress(progress)
		}
		if job.cancel_requested(&export_job.engine) {
			set_status(frame ? "Cancelling render…" : "Cancelling export…")
		} else if frame {
			set_status("Rendering frame…")
		} else {
			set_status("Exporting… %d%%", int(progress * 100))
		}
	}
}
