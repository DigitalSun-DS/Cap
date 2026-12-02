package main

import "core:path/filepath"
import "core:strings"
import "core:time"

import "cap_project"
import "editor_core"
import "ffmpeg"
import "job"
import "model"
import "project_io"

editor_load_recording :: proc(path: string, name: string = "") {
	editor_unload()
	audio_state: model.Audio_State
	duration, width, height, fps, has_audio, probe_err := ffmpeg.probe_media(path)
	if probe_err != "" {
		delete(probe_err)
		duration = 0
		width = 0
		height = 0
		fps = 0
	} else {
		audio_state = model.audio_state_from_probe(has_audio)
	}
	source_index := model.timeline_add_source(
		&editor.timeline,
		path,
		duration,
		f64(width),
		f64(height),
		fps,
		audio_state,
	)
	editor_media_load(source_index)
	if source_index >= 0 && source_index < len(editor.timeline.sources) {
		_ = project_io.attach_recording_cursor(&editor.timeline.sources[source_index])
		source := &editor.timeline.sources[source_index]
		load := editor_core.recording_load(&editor.timeline, source_index, source.duration)
		editor.track = load.track
		editor.selected_track = load.track
		_ = model.track_add_clip(editor_track(), source_index, 0, load.clip_duration, 1)
		editor.selected = load.selected
		editor.active_clip = load.active_clip
		editor.active_source = load.active_source
		editor.playhead = load.playhead
		editor.waiting_duration = load.waiting_duration
	}

	editor.project_name = strings.clone(name)
	if editor.project_name == "" {
		editor.project_name = strings.clone(project_io.recording_name(path))
	}
	editor.project_path = ""
	editor.dirty = false
	editor.preview_media = -1
	editor.last_label = {}
	editor.last_seek = {}
	editor.last_thumb = -1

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
	load := editor_core.project_load(&editor.timeline)
	editor.track = load.track
	editor.selected_track = load.track
	editor.project_name = name
	editor.project_path = ""
	editor.dirty = false
	editor.selected = load.selected
	editor.active_clip = load.active_clip
	editor.active_source = load.active_source
	editor.playhead = load.playhead
	editor.preview_media = -1
	editor.waiting_duration = load.waiting_duration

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
		delete(probe_err)
		return {}, false
	}
	return {
		duration = duration,
		width = width,
		height = height,
		fps = fps,
		audio_state = model.audio_state_from_probe(has_audio),
	}, true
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
	_ = project_io.attach_missing_cursors(&editor.timeline)
	load := editor_core.project_load(&editor.timeline)
	editor.track = load.track
	editor.selected_track = load.track
	editor.project_name = name
	editor.project_path = strings.clone(path)
	editor.dirty = false
	editor.selected = load.selected
	editor.active_clip = load.active_clip
	editor.active_source = load.active_source
	editor.playhead = load.playhead
	editor.preview_media = -1
	editor.waiting_duration = load.waiting_duration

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
		if !quiet {
			set_status("Save project failed: %s", err)
		}
		return false
	}
	saved := strings.clone(path)
	if editor.project_path != "" {
		delete(editor.project_path)
	}
	editor.project_path = saved
	editor.dirty = false
	editor.autosave_failed = false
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
		if !editor.autosave_failed {
			editor.autosave_failed = true
			set_status("Autosave failed; use Save to see the error")
		}
		return
	}
	editor.autosave_failed = false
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
