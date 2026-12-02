package project_io

import "core:path/filepath"
import "core:strings"

import "../cap_project"
import "../cursor"
import "../model"

SUITE_PATH :: "src/project_io"

Kind :: enum u8 {
	Cap,
	CapOdin,
}

Probe_Info :: struct {
	duration:    f64,
	width:       int,
	height:      int,
	fps:         int,
	audio_state: model.Audio_State,
}

Probe :: #type proc(path: string) -> (info: Probe_Info, ok: bool)

open_kind :: proc(is_cap_project: bool) -> Kind {
	return is_cap_project ? .Cap : .CapOdin
}

opened_status_format :: proc(kind: Kind) -> string {
	switch kind {
	case .Cap:
		return "Opened Cap project %s (Save will create a .capodin.json)"
	case .CapOdin:
		return "Opened project %s"
	}
	return ""
}

recording_name :: proc(path: string) -> string {
	if path == "" {
		return ""
	}
	base := filepath.base(path)
	return strings.trim_suffix(base, filepath.ext(base))
}

PROJECT_SUFFIX :: ".capodin.json"

ensure_project_path :: proc(path: string) -> string {
	if strings.has_suffix(path, PROJECT_SUFFIX) {
		return strings.clone(path)
	}
	return strings.concatenate({path, PROJECT_SUFFIX})
}

cap_folder_name :: proc(project_name: string) -> string {
	sanitized := cap_project.cap_project_sanitize_name(project_name)
	defer delete(sanitized)
	return strings.concatenate({sanitized, ".cap"})
}

cap_directory :: proc(directory, project_name: string) -> (path: string, ok: bool) {
	if directory == "" {
		return "", false
	}
	folder := cap_folder_name(project_name)
	defer delete(folder)
	joined := filepath.join({directory, folder}, context.temp_allocator) or_else ""
	if joined == "" {
		return "", false
	}
	return joined, true
}

fill_source_info :: proc(source: ^model.Timeline_Source, info: Probe_Info) -> bool {
	changed := false
	if source.duration <= 0 && source.duration != info.duration {
		source.duration = info.duration
		changed = true
	}
	if (source.width <= 0 || source.height <= 0) && (source.width != info.width || source.height != info.height) {
		source.width = info.width
		source.height = info.height
		changed = true
	}
	if source.fps <= 0 && source.fps != info.fps {
		source.fps = info.fps
		changed = true
	}
	if source.audio_state == .Unknown && info.audio_state != .Unknown {
		source.audio_state = info.audio_state
		changed = true
	}
	return changed
}

fill_missing_source_info :: proc(timeline: ^model.Timeline, probe: Probe) -> int {
	filled := 0
	for &source in timeline.sources {
		if source.duration > 0 && source.width > 0 && source.height > 0 && source.fps > 0 &&
		   source.audio_state != .Unknown {
			continue
		}
		info, ok := probe(source.path)
		if !ok {
			continue
		}
		_ = fill_source_info(&source, info)
		filled += 1
	}
	return filled
}

adopt_source_duration :: proc(timeline: ^model.Timeline, source_index: int, duration: f64) -> bool {
	if duration <= 0 || source_index < 0 || source_index >= len(timeline.sources) {
		return false
	}
	changed := timeline.sources[source_index].duration != duration
	timeline.sources[source_index].duration = duration
	clips := model.timeline_media_clips(timeline)
	if len(clips) == 1 {
		clip := &clips[0]
		if clip.source == source_index && clip.source_out <= 1.01 && clip.source_out != duration {
			clip.source_out = duration
			changed = true
		}
	}
	return changed
}

attach_recording_cursor :: proc(source: ^model.Timeline_Source) -> bool {
	if source == nil || source.path == "" {
		return false
	}
	path := cursor.sidecar_path(source.path)
	defer delete(path)
	if path == "" {
		return false
	}
	track, found, _ := cursor.read_file(path)
	if !found {
		cursor.track_destroy(&track)
		return false
	}
	cursor.track_clamp(&track, source.duration)
	cursor.track_destroy(&source.cursor)
	source.cursor = track
	return !cursor.track_empty(source.cursor)
}

attach_missing_cursors :: proc(timeline: ^model.Timeline) -> int {
	if timeline == nil {
		return 0
	}
	attached := 0
	for &source in timeline.sources {
		if !cursor.track_empty(source.cursor) {
			continue
		}
		if attach_recording_cursor(&source) {
			attached += 1
		}
	}
	return attached
}
