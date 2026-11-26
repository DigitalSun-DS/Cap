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
import "recorder"

Export_Job :: struct {
	running: b32,
	done:    b32,
	ok:      b32,
	thread:  ^thread.Thread,
	timeline: Timeline,
	output:  string,
	error:   string,
	started: time.Time,
	mutex:   sync.Mutex,
	control: export.Render_Control,
}

export_job: Export_Job

export_job_active :: proc() -> bool {
	return bool(sync.atomic_load(&export_job.running))
}

export_job_seconds :: proc() -> int {
	if !export_job_active() || export_job.started._nsec == 0 {
		return 0
	}
	return int(time.duration_seconds(time.since(export_job.started)))
}

export_job_progress :: proc() -> f64 {
	if !export_job_active() {
		return 0
	}
	return export.control_progress(&export_job.control)
}

export_job_cancel :: proc() {
	if !export_job_active() {
		return
	}
	export.control_cancel(&export_job.control)
}

export_worker :: proc(t: ^thread.Thread) {
	context = runtime.default_context()
	job := cast(^Export_Job)t.data
	if job == nil {
		return
	}

	sources := make([]export.Source, len(job.timeline.sources))
	clips := make([]export.Clip, len(job.timeline.clips))
	defer delete(sources)
	defer delete(clips)

	for source, index in job.timeline.sources {
		sources[index] = export.Source {
			path      = source.path,
			duration  = source.duration,
			width     = source.width,
			height    = source.height,
			fps       = source.fps,
			has_audio = source.has_audio,
		}
	}
	for clip, index in job.timeline.clips {
		clips[index] = export.Clip {
			source     = clip.source,
			source_in  = clip.source_in,
			source_out = clip.source_out,
			speed      = clip_speed(clip),
		}
	}

	ok, err := export.render_controlled(sources, clips, job.output, &job.control)
	sync.lock(&job.mutex)
	job.ok = b32(ok)
	job.error = err
	sync.unlock(&job.mutex)
	sync.atomic_store(&job.done, true)
}

export_job_start :: proc(timeline: ^Timeline, output: string) -> (ok: bool, err: string) {
	if export_job_active() {
		return false, "an export is already running"
	}
	if output == "" {
		return false, "no output path"
	}
	if len(timeline.clips) == 0 {
		return false, "nothing to export"
	}

	timeline_copy(&export_job.timeline, timeline)
	export_job.output = strings.clone(output)
	export_job.error = ""
	export_job.ok = false
	export_job.done = false
	export_job.started = time.now()
	export_job.control = {}
	sync.atomic_store(&export_job.running, true)

	export_job.thread = thread.create(export_worker)
	if export_job.thread == nil {
		sync.atomic_store(&export_job.running, false)
		timeline_clear(&export_job.timeline)
		delete(export_job.output)
		export_job.output = ""
		return false, "could not start the export thread"
	}
	export_job.thread.data = rawptr(&export_job)
	thread.start(export_job.thread)
	return true, ""
}

export_job_poll :: proc() -> (finished: bool, ok: bool, output, message: string) {
	if !export_job_active() || !bool(sync.atomic_load(&export_job.done)) {
		return false, false, "", ""
	}
	if export_job.thread != nil {
		thread.join(export_job.thread)
		thread.destroy(export_job.thread)
		export_job.thread = nil
	}

	sync.lock(&export_job.mutex)
	ok = bool(export_job.ok)
	if export_job.error != "" {
		message = strings.clone(export_job.error)
	}
	sync.unlock(&export_job.mutex)

	output = strings.clone(export_job.output)
	timeline_clear(&export_job.timeline)
	delete(export_job.output)
	export_job.output = ""
	if export_job.error != "" {
		delete(export_job.error)
		export_job.error = ""
	}
	sync.atomic_store(&export_job.done, false)
	sync.atomic_store(&export_job.ok, false)
	sync.atomic_store(&export_job.running, false)
	return true, ok, output, message
}

export_job_shutdown :: proc() {
	if !export_job_active() {
		return
	}
	export.control_cancel(&export_job.control)
	if export_job.thread != nil {
		thread.join(export_job.thread)
		thread.destroy(export_job.thread)
		export_job.thread = nil
	}
	timeline_clear(&export_job.timeline)
	if export_job.output != "" {
		delete(export_job.output)
		export_job.output = ""
	}
	if export_job.error != "" {
		delete(export_job.error)
		export_job.error = ""
	}
	sync.atomic_store(&export_job.done, false)
	sync.atomic_store(&export_job.ok, false)
	sync.atomic_store(&export_job.running, false)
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
	finished, ok, output, message := export_job_poll()
	if finished {
		cancelled := export.control_cancelled(&export_job.control)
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
		if export.control_cancelled(&export_job.control) {
			set_status("Cancelling export…")
		} else {
			set_status("Exporting… %d%%", int(export_job_progress() * 100))
		}
	}
}
