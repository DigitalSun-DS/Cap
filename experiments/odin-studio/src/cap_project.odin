package main

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"

import "export"

CAP_META_FILE :: "recording-meta.json"
CAP_CONFIG_FILE :: "project-config.json"

Cap_Video_Meta :: struct {
	path:       string `json:"path"`,
	fps:        f64    `json:"fps"`,
	start_time: f64    `json:"start_time"`,
}

Cap_Segment :: struct {
	display: Cap_Video_Meta `json:"display"`,
}

Cap_Recording_Meta :: struct {
	pretty_name: string         `json:"pretty_name"`,
	segments:    []Cap_Segment  `json:"segments"`,
	fps:         f64            `json:"fps"`,
	sample_rate: f64            `json:"sample_rate"`,
	display:     Cap_Video_Meta `json:"display"`,
}

Cap_Timeline_Segment :: struct {
	recordingSegment: int    `json:"recordingSegment"`,
	timescale:        f64    `json:"timescale"`,
	start:            f64    `json:"start"`,
	end:              f64    `json:"end"`,
	name:             string `json:"name"`,
}

Cap_Timeline_Config :: struct {
	segments: []Cap_Timeline_Segment `json:"segments"`,
}

Cap_Project_Config :: struct {
	timeline: Cap_Timeline_Config `json:"timeline"`,
}

Cap_Importer :: struct {
	timeline:  Timeline,
	root:      string,
	segments:  []Cap_Segment,
	source_of: []int,
}

cap_has_file :: proc(dir, name: string) -> bool {
	path := filepath.join([]string{dir, name}, context.temp_allocator) or_else ""
	return path != "" && os.is_file(path)
}

cap_project_root :: proc(path: string) -> (root: string, ok: bool) {
	if path == "" {
		return "", false
	}
	if os.is_dir(path) {
		return path, cap_has_file(path, CAP_META_FILE)
	}
	base := filepath.base(path)
	if strings.equal_fold(base, CAP_META_FILE) || strings.equal_fold(base, CAP_CONFIG_FILE) {
		root = filepath.dir(path, context.temp_allocator)
		return root, cap_has_file(root, CAP_META_FILE)
	}
	return "", false
}

cap_project_detect :: proc(path: string) -> bool {
	_, ok := cap_project_root(path)
	return ok
}

cap_content_suffix :: proc(path: string) -> (suffix: string, found: bool) {
	for i := len(path) - 8; i >= 0; i -= 1 {
		if i > 0 && path[i - 1] != '/' && path[i - 1] != '\\' {
			continue
		}
		if (path[i + 7] == '/' || path[i + 7] == '\\') &&
		   strings.equal_fold(path[i:i + 7], "content") {
			return path[i:], true
		}
	}
	return "", false
}

cap_resolve_media :: proc(root, media_path: string) -> (path: string, ok: bool) {
	if media_path == "" {
		return "", false
	}
	if filepath.is_abs(media_path) {
		if os.is_file(media_path) {
			return media_path, true
		}
		// Cap files carry project-relative paths, but shared recordings may also
		// hold an absolute path from the machine that made them.
		if suffix, has_content := cap_content_suffix(media_path); has_content {
			joined := filepath.join([]string{root, suffix}, context.temp_allocator) or_else ""
			return joined, joined != "" && os.is_file(joined)
		}
		return media_path, false
	}
	joined := filepath.join([]string{root, media_path}, context.temp_allocator) or_else ""
	return joined, joined != "" && os.is_file(joined)
}

cap_importer_source :: proc(importer: ^Cap_Importer, segment: int) -> (source: int, err: string) {
	if segment < 0 || segment >= len(importer.segments) {
		return -1, fmt.tprintf("recording segment %d does not exist", segment)
	}
	if importer.source_of[segment] >= 0 {
		return importer.source_of[segment], ""
	}

	display := importer.segments[segment].display
	resolved, found := cap_resolve_media(importer.root, display.path)
	if !found {
		missing := resolved
		if missing == "" {
			missing = display.path
		}
		if missing == "" {
			missing = fmt.tprintf("recording segment %d display", segment)
		}
		return -1, fmt.tprintf("missing media: %s", missing)
	}

	duration, width, height, fps, has_audio, _ := export.probe_media(resolved)
	if display.fps > 0 {
		fps = int(display.fps + 0.5)
	}
	source = timeline_add_source(
		&importer.timeline,
		resolved,
		duration,
		f64(width),
		f64(height),
		fps,
		has_audio,
	)
	importer.source_of[segment] = source
	return source, ""
}

cap_project_load :: proc(path: string) -> (timeline: Timeline, name: string, ok: bool, err: string) {
	root, root_ok := cap_project_root(path)
	if !root_ok {
		return {}, "", false, fmt.tprintf("not a Cap project: %s", path)
	}

	meta_path := filepath.join([]string{root, CAP_META_FILE}, context.temp_allocator) or_else ""
	if meta_path == "" {
		return {}, "", false, fmt.tprintf("could not resolve %s", CAP_META_FILE)
	}
	meta_data, read_ok := os.read_entire_file(meta_path, context.temp_allocator)
	if !read_ok {
		return {}, "", false, fmt.tprintf("could not read %s", meta_path)
	}

	meta: Cap_Recording_Meta
	if unmarshal_err := json.unmarshal(meta_data, &meta, json.DEFAULT_SPECIFICATION, context.temp_allocator); unmarshal_err != nil {
		return {}, "", false, fmt.tprintf("recording-meta.json: %v", unmarshal_err)
	}
	if meta.pretty_name == "" {
		return {}, "", false, "recording-meta.json has no pretty_name"
	}

	segments := meta.segments
	if len(segments) == 0 {
		if meta.display.path != "" {
			segments = make([]Cap_Segment, 1, context.temp_allocator)
			segments[0].display = meta.display
		} else if meta.fps > 0 || meta.sample_rate > 0 {
			return {}, "", false, "Instant recordings are not supported; open a Studio recording"
		} else {
			return {}, "", false, "recording-meta.json has no segments"
		}
	}

	config_path := filepath.join([]string{root, CAP_CONFIG_FILE}, context.temp_allocator) or_else ""
	config: Cap_Project_Config
	if config_path != "" && os.is_file(config_path) {
		config_data, config_ok := os.read_entire_file(config_path, context.temp_allocator)
		if !config_ok {
			return {}, "", false, fmt.tprintf("could not read %s", config_path)
		}
		if unmarshal_err := json.unmarshal(config_data, &config, json.DEFAULT_SPECIFICATION, context.temp_allocator); unmarshal_err != nil {
			return {}, "", false, fmt.tprintf("project-config.json: %v", unmarshal_err)
		}
	}

	importer := Cap_Importer {
		root      = root,
		segments  = segments,
		source_of = make([]int, len(segments), context.temp_allocator),
	}
	for &source in importer.source_of {
		source = -1
	}

	if len(config.timeline.segments) == 0 {
		for _, segment_index in segments {
			source, source_err := cap_importer_source(&importer, segment_index)
			if source_err != "" {
				timeline_clear(&importer.timeline)
				return {}, "", false, source_err
			}
			duration := importer.timeline.sources[source].duration
			if duration <= 0 {
				continue
			}
			_ = timeline_add_clip(&importer.timeline, source, 0, duration, 1)
		}
	} else {
		for clip in config.timeline.segments {
			if clip.recordingSegment < 0 || clip.recordingSegment >= len(segments) {
				continue
			}
			source, source_err := cap_importer_source(&importer, clip.recordingSegment)
			if source_err != "" {
				timeline_clear(&importer.timeline)
				return {}, "", false, source_err
			}
			_ = timeline_add_clip(
				&importer.timeline,
				source,
				clip.start,
				clip.end,
				clip.timescale,
				clip.name,
			)
		}
	}

	if len(importer.timeline.clips) == 0 {
		timeline_clear(&importer.timeline)
		return {}, "", false, "the Cap project has no usable clips"
	}
	timeline_clamp(&importer.timeline)
	if timeline_duration(&importer.timeline) <= 0 {
		timeline_clear(&importer.timeline)
		return {}, "", false, "the Cap project has no usable clips"
	}

	name = strings.clone(meta.pretty_name)
	return importer.timeline, name, true, ""
}

cap_project_test :: proc(path: string) {
	if path == "" {
		fmt.eprintln("cap-project-test: pass --open <project-dir>")
		return
	}
	timeline, name, ok, err := cap_project_load(path)
	defer timeline_clear(&timeline)
	defer delete(name)
	if !ok {
		fmt.eprintln("cap-project-test:", err)
		return
	}
	fmt.println(
		"cap-project-test ok",
		name,
		"sources",
		len(timeline.sources),
		"clips",
		len(timeline.clips),
		"duration",
		timeline_duration(&timeline),
	)
}
