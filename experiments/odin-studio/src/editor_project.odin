package main

import "core:path/filepath"
import "core:strings"
import "core:time"

import "cap_project"
import "ffmpeg"
import "job"
import "model"
import "project_io"

editor_load_recording :: proc(path: string, name: string = "") {
	editor_unload()
	duration, width, height, fps, has_audio, probe_err := ffmpeg.probe_media(path)
	if probe_err != "" {
		duration = 0
		width = 0
		height = 0
		fps = 0
		has_audio = false
	}
	source_index := model.timeline_add_source(
		&editor.timeline,
		path,
		duration,
		f64(width),
		f64(height),
		fps,
		has_audio,
	)
	editor_media_load(source_index)
	if source_index >= 0 && source_index < len(editor.timeline.sources) {
		source := &editor.timeline.sources[source_index]
		editor.waiting_duration = source.duration <= 0
		clip_duration := source.duration
		if clip_duration <= 0 {
			clip_duration = 1
		}
		editor.track = model.timeline_ensure_media_track(&editor.timeline)
		_ = model.timeline_add_clip(&editor.timeline, editor.track, source_index, 0, clip_duration, 1)
	}

	editor.project_name = strings.clone(name)
	if editor.project_name == "" {
		editor.project_name = strings.clone(project_io.recording_name(path))
	}
	editor.project_path = ""
	editor.dirty = false
	editor.selected = 0
	editor.active_clip = 0
	editor.active_source = source_index
	editor.playhead = 0
	editor.preview_media = -1
	editor.did_fit = false
	editor.last_label = {}
	editor.last_seek = {}
	editor.last_thumb = -1
	editor.active_clip = 0

	editor_set_active_source(source_index)
	editor_show_time(0, true)
	editor_fit()
	editor_start_thumbs(source_index)
	editor_update_play_button()
	editor_update_labels()
	editor_invalidate_timeline()
}

editor_load :: proc(path: string) {
	editor_load_recording(path)
}

editor_open_cap_project :: proc(path: string) {
	timeline, name, ok, err := cap_project.cap_project_load(path)
	if !ok {
		set_status("Open Cap project failed: %s", err)
		return
	}

	editor_unload()
	editor.timeline = timeline
	editor.track = model.timeline_media_track(&editor.timeline)
	if editor.track < 0 {
		editor.track = 0
	}
	editor.project_name = name
	editor.project_path = ""
	editor.dirty = false
	editor.selected = 0
	editor.active_clip = 0
	editor.active_source = -1
	if clips := editor_track_clips(); len(clips) > 0 {
		editor.active_source = clips[0].source
	}
	editor.playhead = 0
	editor.preview_media = -1
	editor.did_fit = true
	editor.waiting_duration =
		editor.active_source >= 0 &&
		editor.active_source < len(editor.timeline.sources) &&
		editor.timeline.sources[editor.active_source].duration <= 0

	editor_media_load(editor.active_source)
	editor_set_active_source(editor.active_source)
	editor_fit()
	editor_show_time(0, true)
	editor_start_thumbs(editor.active_source)
	editor_update_play_button()
	editor_update_labels()
	editor_invalidate_timeline()
	set_status(project_io.opened_status_format(.Cap), editor.project_name)
}

editor_probe_info :: proc(path: string) -> (info: project_io.Probe_Info, ok: bool) {
	duration, width, height, fps, has_audio, probe_err := ffmpeg.probe_media(path)
	if probe_err != "" {
		return {}, false
	}
	return {duration = duration, width = width, height = height, fps = fps, has_audio = has_audio}, true
}

editor_open_capodin_project :: proc(path: string) {
	timeline, name, ok, err := model.project_load(path)
	if !ok {
		set_status("Open project failed: %s", err)
		return
	}
	editor_unload()
	editor.timeline = timeline
	_ = project_io.fill_missing_source_info(&editor.timeline, editor_probe_info)
	model.timeline_clamp(&editor.timeline)
	editor.track = model.timeline_media_track(&editor.timeline)
	if editor.track < 0 {
		editor.track = 0
	}
	editor.project_name = name
	editor.project_path = strings.clone(path)
	editor.dirty = false
	editor.selected = 0
	editor.active_clip = 0
	editor.active_source = -1
	if clips := editor_track_clips(); len(clips) > 0 {
		editor.active_source = clips[0].source
	}
	editor.playhead = 0
	editor.preview_media = -1
	editor.did_fit = true
	editor.waiting_duration =
		editor.active_source >= 0 &&
		editor.active_source < len(editor.timeline.sources) &&
		editor.timeline.sources[editor.active_source].duration <= 0

	editor_media_load(editor.active_source)
	editor_set_active_source(editor.active_source)
	editor_fit()
	editor_show_time(0, true)
	editor_start_thumbs(editor.active_source)
	editor_update_play_button()
	editor_update_labels()
	editor_invalidate_timeline()
	set_status(project_io.opened_status_format(.CapOdin), editor.project_name)
}

editor_open_project :: proc(path: string) {
	kind := project_io.open_kind(cap_project.cap_project_detect(path))
	switch kind {
	case .Cap:
		editor_open_cap_project(path)
	case .CapOdin:
		editor_open_capodin_project(path)
	}
}

editor_save_project :: proc(path: string, quiet := false) -> bool {
	if path == "" {
		if !quiet {
			set_status("Choose where to save the project")
		}
		return false
	}
	ok, err := model.project_save(path, &editor.timeline, editor.project_name)
	if !ok {
		set_status("Save project failed: %s", err)
		return false
	}
	saved := strings.clone(path)
	if editor.project_path != "" {
		delete(editor.project_path)
	}
	editor.project_path = saved
	editor.dirty = false
	if !quiet {
		set_status("Saved project %s", string(filepath.base(path)))
	}
	return true
}

editor_autosave_tick :: proc() {
	last_edit_ns := i64(0)
	if editor.last_edit._nsec != 0 {
		last_edit_ns = time.time_to_unix_nano(editor.last_edit)
	}
	if !job.autosave_due(
		last_edit_ns,
		time.time_to_unix_nano(time.now()),
		editor.dirty,
		false,
		editor.project_path != "",
	) {
		return
	}
	if !editor_save_project(editor.project_path, true) {
		editor.last_edit = time.now()
	}
}

editor_save_cap :: proc(directory: string) -> bool {
	if directory == "" {
		set_status("Choose a folder for the Cap project")
		return false
	}
	path, ok := project_io.cap_directory(directory, editor.project_name)
	if !ok {
		set_status("Save Cap failed: could not resolve the project path")
		return false
	}
	name := cap_project.cap_project_sanitize_name(editor.project_name)
	defer delete(name)
	saved, err := cap_project.cap_project_write(path, &editor.timeline, name)
	if !saved {
		set_status("Save Cap failed: %s", err)
		return false
	}
	set_status("Saved Cap project %s", name)
	return true
}
