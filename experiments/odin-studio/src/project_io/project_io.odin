package project_io

import "core:encoding/json"
import "core:os/os2"
import "core:path/filepath"
import "core:strings"
import "core:time"

import "../cursor"
import "../jsonfile"
import "../model"
import "../proxy_gpu/policy"

SUITE_PATH :: "src/project_io"

Probe_Info :: struct {
	duration:    f64,
	width:       int,
	height:      int,
	fps:         int,
	audio_state: model.Audio_State,
}

Probe :: #type proc(path: string) -> (info: Probe_Info, ok: bool)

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

remembered_dir_for :: proc(path: string, allocator := context.allocator) -> string {
	if path == "" {
		return ""
	}
	return filepath.dir(path, allocator)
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

PROXY_SUFFIX :: ".proxy.mp4"
PROXY_STAGING_SUFFIX :: ".partial.mp4"
PROXY_STAMP_SUFFIX :: ".json"

Proxy_State :: enum {
	Ready,
	Missing,
	Stale,
}

// Stamp fields are decoded with the temp allocator: `encoder` borrows that
// storage (valid until the temp arena resets). Clone it to retain it, and
// never free it with the default allocator.
Proxy_Stamp :: struct {
	size:        i64 `json:"size"`,
	mtime_ns:    i64 `json:"mtime_ns"`,
	proxy_width: int `json:"proxy_width"`,
	encoder:     string `json:"encoder"`,
}

canonical_stamp_encoder :: proc(encoder: string) -> string {
	if encoder == "" {
		return "mf"
	}
	return policy.proxy_encoder_name(policy.parse_proxy_encoder(encoder))
}

canonical_wanted_encoder :: proc(encoder: string) -> string {
	return policy.proxy_encoder_name_for(encoder)
}

proxy_path :: proc(source: string, allocator := context.allocator) -> string {
	if source == "" {
		return ""
	}
	return strings.concatenate({source, PROXY_SUFFIX}, allocator)
}

proxy_staging_path :: proc(source: string, allocator := context.allocator) -> string {
	if source == "" {
		return ""
	}
	proxy := proxy_path(source, context.temp_allocator)
	defer delete(proxy, context.temp_allocator)
	return strings.concatenate({proxy, PROXY_STAGING_SUFFIX}, allocator)
}

proxy_stamp_path :: proc(source: string, allocator := context.allocator) -> string {
	if source == "" {
		return ""
	}
	proxy := proxy_path(source, context.temp_allocator)
	defer delete(proxy, context.temp_allocator)
	return strings.concatenate({proxy, PROXY_STAMP_SUFFIX}, allocator)
}

source_stamp :: proc(path: string) -> (Proxy_Stamp, bool) {
	if path == "" {
		return {}, false
	}
	info, err := os2.stat(path, context.temp_allocator)
	if err != nil {
		return {}, false
	}
	return {size = info.size, mtime_ns = time.time_to_unix_nano(info.modification_time)}, true
}

// The returned stamp's `encoder` string borrows temp-allocator storage from
// the JSON decode; clone it to retain, never delete it with the default allocator.
read_proxy_stamp :: proc(source: string) -> (Proxy_Stamp, bool) {
	path := proxy_stamp_path(source, context.temp_allocator)
	if path == "" {
		return {}, false
	}
	defer delete(path, context.temp_allocator)
	data, err := os2.read_entire_file_from_path(path, context.allocator)
	if err != nil {
		return {}, false
	}
	defer delete(data, context.allocator)
	stamp: Proxy_Stamp
	if unmarshal_err := json.unmarshal(data, &stamp, json.DEFAULT_SPECIFICATION, context.temp_allocator); unmarshal_err != nil {
		return {}, false
	}
	return stamp, true
}

write_proxy_stamp :: proc(source: string, proxy_width: int, encoder: string) -> bool {
	if proxy_width < 0 {
		return false
	}
	stamp, ok := source_stamp(source)
	if !ok {
		return false
	}
	stamp.proxy_width = proxy_width
	stamp.encoder = canonical_stamp_encoder(encoder)
	path := proxy_stamp_path(source, context.temp_allocator)
	if path == "" {
		return false
	}
	defer delete(path, context.temp_allocator)
	written, _ := jsonfile.write_atomic(path, stamp, {pretty = false})
	return written
}

proxy_decision :: proc(source: string, wanted_proxy_width: int, wanted_encoder: string) -> Proxy_State {
	proxy := proxy_path(source, context.temp_allocator)
	if proxy == "" {
		return .Missing
	}
	defer delete(proxy, context.temp_allocator)
	if _, proxy_ok := source_stamp(proxy); !proxy_ok {
		return .Missing
	}
	current, source_ok := source_stamp(source)
	if !source_ok {
		return .Stale
	}
	stamped, stamp_ok := read_proxy_stamp(source)
	if !stamp_ok || stamped.size != current.size || stamped.mtime_ns != current.mtime_ns ||
	   stamped.proxy_width < wanted_proxy_width ||
	   canonical_stamp_encoder(stamped.encoder) != canonical_wanted_encoder(wanted_encoder) {
		return .Stale
	}
	return .Ready
}
