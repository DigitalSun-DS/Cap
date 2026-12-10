package main

import "core:fmt"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"

import "base:runtime"

import "export"
import "job"
import "project_io"
import "proxy_gpu"
import "proxy_gpu/policy"

Proxy_Job :: struct {
	thread:       ^thread.Thread,
	mutex:        sync.Mutex,
	control:      export.Render_Control,
	engine:       job.Engine,
	source_path:  string,
	proxy_path:   string,
	staging_path: string,
	width:        int,
	height:       int,
	fps_n:        u32,
	fps_d:        u32,
	adapter_luid: u64,
	encoder:      policy.Proxy_Encoder,
	source_index: int,
	last_pct:     int,
}

proxy_job: Proxy_Job

proxy_job_active :: proc() -> bool {
	sync.lock(&proxy_job.mutex)
	defer sync.unlock(&proxy_job.mutex)
	return job.active(&proxy_job.engine)
}

proxy_job_progress :: proc() -> f64 {
	sync.lock(&proxy_job.mutex)
	defer sync.unlock(&proxy_job.mutex)
	return job.progress(&proxy_job.engine)
}

proxy_failure_latched :: proc(path: string) -> bool {
	for failed in editor.proxy_failed_paths {
		if failed == path {
			return true
		}
	}
	return false
}

proxy_latch_failure :: proc(path: string) {
	if path == "" || proxy_failure_latched(path) {
		return
	}
	append(&editor.proxy_failed_paths, strings.clone(path))
}

proxy_clear_failure :: proc(path: string) {
	for index in 0 ..< len(editor.proxy_failed_paths) {
		if editor.proxy_failed_paths[index] == path {
			delete(editor.proxy_failed_paths[index])
			last := len(editor.proxy_failed_paths) - 1
			editor.proxy_failed_paths[index] = editor.proxy_failed_paths[last]
			pop(&editor.proxy_failed_paths)
			return
		}
	}
}

proxy_job_port :: proc() -> job.Port {
	return {
		ctx        = rawptr(&proxy_job),
		control    = rawptr(&proxy_job.control),
		run        = proxy_job_port_run,
		cancel     = proxy_job_port_cancel,
		progress   = proxy_job_port_progress,
		cancelled  = proxy_job_port_cancelled,
	}
}

proxy_job_port_run :: proc(ctx, control: rawptr) -> (ok: bool, err: string) {
	entry := cast(^Proxy_Job)ctx
	if entry == nil {
		return false, fmt.aprintf("no proxy job")
	}
	return proxy_gpu.generate(
		entry.source_path,
		entry.proxy_path,
		entry.staging_path,
		entry.width,
		entry.height,
		entry.fps_n,
		entry.fps_d,
		entry.adapter_luid,
		entry.encoder,
		cast(^export.Render_Control)control,
	)
}

proxy_job_port_cancel :: proc(ctx, control: rawptr) {
	export.control_cancel(cast(^export.Render_Control)control)
}

proxy_job_port_progress :: proc(ctx, control: rawptr) -> f64 {
	return export.control_progress(cast(^export.Render_Control)control)
}

proxy_job_port_cancelled :: proc(ctx, control: rawptr) -> bool {
	return export.control_cancelled(cast(^export.Render_Control)control)
}

proxy_worker :: proc(t: ^thread.Thread) {
	context = runtime.default_context()
	entry := cast(^Proxy_Job)t.data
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

proxy_job_clear_params :: proc(entry: ^Proxy_Job) {
	if entry.source_path != "" {
		delete(entry.source_path)
		entry.source_path = ""
	}
	if entry.proxy_path != "" {
		delete(entry.proxy_path)
		entry.proxy_path = ""
	}
	if entry.staging_path != "" {
		delete(entry.staging_path)
		entry.staging_path = ""
	}
	entry.width = 0
	entry.height = 0
	entry.fps_n = 0
	entry.fps_d = 0
	entry.adapter_luid = 0
	entry.encoder = .X264
	entry.source_index = -1
	entry.last_pct = -1
}

proxy_job_begin :: proc(
	source_path, proxy_path, staging_path: string,
	width, height: int,
	fps_n, fps_d: u32,
	adapter_luid: u64,
	source_index: int,
) -> bool {
	started, _ := job.start(&proxy_job.engine, proxy_path)
	if !started {
		return false
	}
	proxy_job.control = {}
	proxy_job.source_path = strings.clone(source_path)
	proxy_job.proxy_path = strings.clone(proxy_path)
	proxy_job.staging_path = strings.clone(staging_path)
	proxy_job.width = width
	proxy_job.height = height
	proxy_job.fps_n = fps_n
	proxy_job.fps_d = fps_d
	proxy_job.adapter_luid = adapter_luid
	proxy_job.encoder = proxy_gpu.configured_encoder()
	proxy_job.source_index = source_index
	proxy_job.last_pct = -1
	job.bind(&proxy_job.engine, proxy_job_port())
	job.begin(&proxy_job.engine, time.time_to_unix_nano(time.now()))
	proxy_job.thread = thread.create(proxy_worker)
	if proxy_job.thread == nil {
		job.shutdown(&proxy_job.engine)
		proxy_latch_failure(source_path)
		proxy_job_clear_params(&proxy_job)
		return false
	}
	proxy_job.thread.data = rawptr(&proxy_job)
	thread.start(proxy_job.thread)
	return true
}

proxy_job_poll :: proc() -> (finished: bool, ok: bool, output, message: string, cancelled: bool) {
	sync.lock(&proxy_job.mutex)
	done, succeeded, path, text, was_cancelled := job.take(&proxy_job.engine)
	sync.unlock(&proxy_job.mutex)
	if !done {
		return false, false, "", "", false
	}
	if proxy_job.thread != nil {
		thread.join(proxy_job.thread)
		thread.destroy(proxy_job.thread)
		proxy_job.thread = nil
	}
	return true, succeeded, path, text, was_cancelled
}

proxy_job_shutdown :: proc() {
	if !proxy_job_active() {
		proxy_job_clear_params(&proxy_job)
		return
	}
	sync.lock(&proxy_job.mutex)
	job.request_cancel(&proxy_job.engine)
	sync.unlock(&proxy_job.mutex)
	if proxy_job.thread != nil {
		thread.join(proxy_job.thread)
		thread.destroy(proxy_job.thread)
		proxy_job.thread = nil
	}
	sync.lock(&proxy_job.mutex)
	job.shutdown(&proxy_job.engine)
	sync.unlock(&proxy_job.mutex)
	proxy_job_clear_params(&proxy_job)
}

proxy_job_update :: proc() {
	finished, ok, output, message, cancelled := proxy_job_poll()
	if finished {
		source_path := proxy_job.source_path
		job_proxy_path := proxy_job.proxy_path
		proxy_w := proxy_job.width
		proxy_h := proxy_job.height
		encoder_name := policy.proxy_encoder_name(proxy_job.encoder)
		source_index := proxy_job.source_index
		succeeded := ok && !cancelled && project_io.write_proxy_stamp(source_path, proxy_w, encoder_name)
		if succeeded {
			target := -1
			if source_index >= 0 && source_index < len(editor.timeline.sources) &&
			   editor.timeline.sources[source_index].path == source_path {
				target = source_index
			} else {
				for index in 0 ..< len(editor.timeline.sources) {
					if editor.timeline.sources[index].path == source_path {
						target = index
						break
					}
				}
			}
			if target >= 0 {
				source := &editor.timeline.sources[target]
				if source.proxy_path != "" {
					delete(source.proxy_path)
				}
				source.proxy_path = strings.clone(job_proxy_path)
				source.proxy_w = proxy_w
				source.proxy_h = proxy_h
			}
			proxy_clear_failure(source_path)
			decode_invalidate()
			if !editor.transport.playing && !editor.scrubbing && !editor.scrub_shown &&
			   target >= 0 && target == editor.active_source {
				if layer, has_layer := editor_player_layer(); has_layer && layer.source == target {
					_ = player_show(source_path, layer.source_time)
				}
			}
			set_status("Generated proxy for %s", string(filepath.base(source_path)))
		} else {
			proxy_latch_failure(source_path)
			if cancelled {
				set_status("Proxy generation cancelled")
			} else if message != "" {
				set_status("Proxy generation failed: %s", message)
			} else {
				set_status("Proxy generation failed: could not record the proxy")
			}
		}
		proxy_job_clear_params(&proxy_job)
		if output != "" {
			delete(output)
		}
		if message != "" {
			delete(message)
		}
		return
	}
	if proxy_job_active() {
		progress := proxy_job_progress()
		if job.cancel_requested(&proxy_job.engine) {
			set_status("Cancelling proxy generation…")
		} else {
			pct := int(progress * 100)
			if pct != proxy_job.last_pct {
				proxy_job.last_pct = pct
				set_status("Generating proxy… %d%%", pct)
			}
		}
		return
	}
	for index in 0 ..< len(editor.timeline.sources) {
		source := &editor.timeline.sources[index]
		if source.proxy_path != "" || source.path == "" || source.width <= 0 || source.height <= 0 {
			continue
		}
		if proxy_failure_latched(source.path) {
			continue
		}
		editor_ensure_proxy(index)
		break
	}
}
