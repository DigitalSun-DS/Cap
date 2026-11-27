package main

import "core:encoding/json"
import "core:fmt"
import "core:math"
import "core:os"
import "core:os/os2"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:time"
import "core:unicode/utf8"

import "export"
import "recorder"

CAP_META_FILE :: "recording-meta.json"
CAP_CONFIG_FILE :: "project-config.json"
CAP_NAME_MAX_BYTES :: 100
CAP_DEFAULT_NAME :: "Cap Odin project"
CAP_CLIP_ALIGNMENT_VERSION :: 1
CAP_SCREEN_MOTION_BLUR :: 1.0

Cap_Video_Meta :: struct {
	path:       string `json:"path"`,
	fps:        f64    `json:"fps"`,
	start_time: f64    `json:"start_time"`,
}

Cap_Audio_Meta :: struct {
	path:       string `json:"path"`,
	start_time: f64    `json:"start_time"`,
}

Cap_Audio_Config :: struct {
	mute:           bool `json:"mute"`,
	micVolumeDb:    f32  `json:"micVolumeDb"`,
	systemVolumeDb: f32  `json:"systemVolumeDb"`,
}

Cap_Segment :: struct {
	display:      Cap_Video_Meta        `json:"display"`,
	mic:          Maybe(Cap_Audio_Meta) `json:"mic,omitempty"`,
	system_audio: Maybe(Cap_Audio_Meta) `json:"system_audio,omitempty"`,
}

Cap_Recording_Meta :: struct {
	pretty_name: string                `json:"pretty_name"`,
	segments:    []Cap_Segment         `json:"segments"`,
	fps:         f64                   `json:"fps"`,
	sample_rate: f64                   `json:"sample_rate"`,
	display:     Cap_Video_Meta        `json:"display"`,
	audio:       Maybe(Cap_Audio_Meta) `json:"audio,omitempty"`,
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
	audio:    Cap_Audio_Config    `json:"audio"`,
}

Cap_Importer :: struct {
	timeline:     Timeline,
	root:         string,
	segments:     []Cap_Segment,
	source_of:    []int,
	audio:        Cap_Audio_Config,
	legacy_audio: Maybe(Cap_Audio_Meta),
}

Cap_Status :: struct {
	status: string `json:"status"`,
}

Cap_Writer_Segment :: struct {
	display: Cap_Video_Meta     `json:"display"`,
	mic:     Maybe(Cap_Audio_Meta) `json:"mic,omitempty"`,
}

Cap_Writer_Recording_Meta :: struct {
	platform:    string                 `json:"platform"`,
	pretty_name: string                 `json:"pretty_name"`,
	sharing:     json.Value             `json:"sharing"`,
	segments:    []Cap_Writer_Segment   `json:"segments"`,
	status:      Cap_Status             `json:"status"`,
}

Cap_Writer_Timeline_Segment :: struct {
	recordingSegment: int    `json:"recordingSegment"`,
	timescale:        f64    `json:"timescale"`,
	start:            f64    `json:"start"`,
	end:              f64    `json:"end"`,
	name:             string `json:"name,omitempty"`,
}

Cap_Writer_Timeline :: struct {
	segments:     []Cap_Writer_Timeline_Segment `json:"segments"`,
	zoomSegments: []json.Value                  `json:"zoomSegments"`,
}

Cap_Writer_Clip_Offsets :: struct {
	camera:       f32 `json:"camera"`,
	mic:          f32 `json:"mic"`,
	system_audio: f32 `json:"system_audio"`,
}

Cap_Writer_Clip :: struct {
	index:                 int                    `json:"index"`,
	offsets:               Cap_Writer_Clip_Offsets `json:"offsets"`,
	offsetsAutoCalculated: bool                   `json:"offsetsAutoCalculated"`,
}

Cap_Writer_Project_Config :: struct {
	timeline:             Cap_Writer_Timeline `json:"timeline"`,
	clips:                []Cap_Writer_Clip   `json:"clips"`,
	clipAlignmentVersion: int                 `json:"clipAlignmentVersion"`,
	screenMotionBlur:     f64                 `json:"screenMotionBlur"`,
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

cap_audio_gain :: proc(muted: bool, volume_db: f32) -> f32 {
	if muted {
		return 0
	}
	return f32(math.pow(10.0, f64(volume_db) / 20.0))
}

cap_probe_audio_duration :: proc(path: string) -> (duration: f64, ok: bool) {
	args := []string{
		recorder.ffprobe_path(),
		"-hide_banner",
		"-loglevel", "error",
		"-select_streams", "a:0",
		"-show_entries", "format=duration",
		"-of", "default=noprint_wrappers=1:nokey=1",
		path,
	}
	state, stdout, _, run_err := os2.process_exec({command = args}, context.temp_allocator)
	if run_err != nil {
		return 0, false
	}
	if !state.exited || state.exit_code != 0 {
		return 0, false
	}
	value, parsed := strconv.parse_f64(strings.trim_space(string(stdout)))
	if !parsed || value <= 0 || math.is_nan(value) || math.is_inf(value) {
		return 0, false
	}
	return value, true
}

cap_probe_audio :: proc(path: string) -> (duration: f64, ok: bool) {
	probed, _, _, _, has_audio, probe_err := export.probe_media(path)
	if probe_err == "" {
		return probed, has_audio && probed > 0
	}
	// export.probe_media requires a video stream first, so audio-only Cap tracks
	// fall back to a duration probe that ffprobe can answer from the container.
	return cap_probe_audio_duration(path)
}

cap_import_audio :: proc(
	root: string,
	meta: Maybe(Cap_Audio_Meta),
	display_start: f64,
	volume_db: f32,
	muted: bool,
) -> Timeline_Audio_Track {
	audio, has_audio := meta.?
	if !has_audio || audio.path == "" {
		return {}
	}
	resolved, found := cap_resolve_media(root, audio.path)
	if !found {
		return {}
	}
	duration, readable := cap_probe_audio(resolved)
	if !readable {
		return {}
	}
	return {
		path = strings.clone(resolved),
		duration = duration,
		start = display_start - audio.start_time,
		gain = cap_audio_gain(muted, volume_db),
	}
}

cap_audio_replace :: proc(target: ^Timeline_Audio_Track, track: Timeline_Audio_Track) {
	if target.path != "" {
		delete(target.path)
	}
	target^ = track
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
	mic_meta := importer.segments[segment].mic
	if _, has_mic := mic_meta.?; !has_mic {
		mic_meta = importer.legacy_audio
	}
	entry := &importer.timeline.sources[source]
	cap_audio_replace(
		&entry.mic,
		cap_import_audio(
			importer.root,
			mic_meta,
			display.start_time,
			importer.audio.micVolumeDb,
			importer.audio.mute,
		),
	)
	cap_audio_replace(
		&entry.system,
		cap_import_audio(
			importer.root,
			importer.segments[segment].system_audio,
			display.start_time,
			importer.audio.systemVolumeDb,
			importer.audio.mute,
		),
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
		root         = root,
		segments     = segments,
		source_of    = make([]int, len(segments), context.temp_allocator),
		audio        = config.audio,
		legacy_audio = meta.audio,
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

cap_project_sanitize_name :: proc(name: string) -> string {
	trimmed := strings.trim_space(name)
	builder := strings.builder_make()
	for i := 0; i < len(trimmed); {
		r, width := utf8.decode_rune_in_string(trimmed[i:])
		if width <= 0 {
			break
		}
		if r == '\\' || r == '/' || r == ':' || r == '*' || r == '?' ||
		   r == '"' || r == '<' || r == '>' || r == '|' {
			r = '_'
		}
		size := utf8.rune_size(r)
		if strings.builder_len(builder) + size > CAP_NAME_MAX_BYTES {
			break
		}
		encoded, encoded_len := utf8.encode_rune(r)
		strings.write_bytes(&builder, encoded[:encoded_len])
		i += width
	}
	if strings.builder_len(builder) == 0 {
		strings.builder_destroy(&builder)
		return strings.clone(CAP_DEFAULT_NAME)
	}
	return strings.to_string(builder)
}

cap_media_place :: proc(source_path, destination: string) -> (ok: bool, err: string) {
	source_absolute, source_ok := filepath.abs(source_path, context.temp_allocator)
	destination_absolute, destination_ok := filepath.abs(destination, context.temp_allocator)
	if !source_ok || !destination_ok {
		return false, "could not resolve media paths"
	}
	if strings.equal_fold(source_absolute, destination_absolute) {
		return true, ""
	}

	if os.is_file(destination) {
		if destination_info, destination_err := os.stat(destination, context.temp_allocator); destination_err == nil {
			if source_info, source_err := os.stat(source_absolute, context.temp_allocator); source_err == nil {
				if destination_info.size == source_info.size {
					return true, ""
				}
			}
		}
	}
	if os.exists(destination) {
		if remove_err := os2.remove_all(destination); remove_err != nil {
			return false, fmt.tprintf("remove %s: %v", destination, remove_err)
		}
	}

	link_err := os2.link(source_absolute, destination)
	if link_err == nil {
		return true, ""
	}
	if copy_err := os2.copy_file(destination, source_absolute); copy_err != nil {
		return false, fmt.tprintf(
			"hardlink/copy %s -> %s failed (link: %v, copy: %v)",
			source_absolute,
			destination,
			link_err,
			copy_err,
		)
	}
	return true, ""
}

cap_write_json :: proc(path: string, value: any) -> (ok: bool, err: string) {
	data, marshal_err := json.marshal(
		value,
		{pretty = true, use_spaces = true, spaces = 2},
	)
	if marshal_err != nil {
		return false, fmt.tprintf("JSON: %v", marshal_err)
	}
	defer delete(data)

	temporary := fmt.aprintf("%s.tmp", path)
	defer delete(temporary)
	if !os.write_entire_file(temporary, data) {
		return false, fmt.tprintf("could not write %s", temporary)
	}
	if rename_err := os2.rename(temporary, path); rename_err != nil {
		_ = os2.remove(temporary)
		return false, fmt.tprintf("could not replace %s: %v", path, rename_err)
	}
	return true, ""
}

cap_project_write :: proc(path: string, timeline: ^Timeline, name: string) -> (ok: bool, err: string) {
	display_name := cap_project_sanitize_name(name)
	defer delete(display_name)
	if strings.trim_space(name) == "" {
		return false, "the project name is empty"
	}
	if path == "" {
		return false, "the project path is empty"
	}
	if len(timeline.clips) == 0 {
		return false, "the timeline has no clips"
	}
	if os.exists(path) {
		if !os.is_dir(path) {
			return false, fmt.tprintf("%s is not a directory", path)
		}
		if cap_has_file(path, CAP_META_FILE) || cap_has_file(path, CAP_CONFIG_FILE) {
			return false, fmt.tprintf("%s already contains a Cap project", path)
		}
	}

	source_count := len(timeline.sources)
	used := make([]bool, source_count, context.temp_allocator)
	source_paths := make([]string, source_count, context.temp_allocator)
	for clip, clip_index in timeline.clips {
		if clip.source < 0 || clip.source >= source_count {
			return false, fmt.tprintf("clip %d references missing source %d", clip_index, clip.source)
		}
		source := timeline.sources[clip.source]
		if source.path == "" {
			return false, fmt.tprintf("clip %d has a source without a path", clip_index)
		}
		if source_paths[clip.source] == "" {
			absolute, absolute_ok := filepath.abs(source.path, context.temp_allocator)
			if !absolute_ok || !os.is_file(absolute) {
				return false, fmt.tprintf("missing media: %s", source.path)
			}
			source_paths[clip.source] = absolute
		}
		used[clip.source] = true
	}

	segment_of := make([]int, source_count, context.temp_allocator)
	for &segment in segment_of {
		segment = -1
	}
	segment_count := 0
	for is_used, source_index in used {
		if !is_used {
			continue
		}
		segment_of[source_index] = segment_count
		segment_count += 1
	}

	meta_segments := make([]Cap_Writer_Segment, segment_count, context.temp_allocator)
	for source, source_index in timeline.sources {
		if !used[source_index] {
			continue
		}
		segment_index := segment_of[source_index]
		media_path := fmt.tprintf("content/segments/segment-%d/display.mp4", segment_index)
		fps := source.fps
		if fps <= 0 {
			fps = 30
		}
		meta_segments[segment_index] = Cap_Writer_Segment {
			display = {
				path = media_path,
				fps = f64(fps),
				start_time = 0,
			},
		}
		if source.has_audio {
			meta_segments[segment_index].mic = Cap_Audio_Meta {
				path = media_path,
				start_time = 0,
			}
		}
	}

	config_segments := make(
		[]Cap_Writer_Timeline_Segment,
		len(timeline.clips),
		context.temp_allocator,
	)
	for clip, clip_index in timeline.clips {
		config_segments[clip_index] = Cap_Writer_Timeline_Segment {
			recordingSegment = segment_of[clip.source],
			timescale = clip_speed(clip),
			start = clip.source_in,
			end = clip.source_out,
			name = clip.name,
		}
	}

	config_clips := make([]Cap_Writer_Clip, segment_count, context.temp_allocator)
	for segment_index in 0 ..< segment_count {
		config_clips[segment_index] = {
			index = segment_index,
			offsetsAutoCalculated = true,
		}
	}

	meta := Cap_Writer_Recording_Meta {
		platform = "Windows",
		pretty_name = display_name,
		sharing = json.Value(json.Null(nil)),
		segments = meta_segments,
		status = {status = "Complete"},
	}
	config := Cap_Writer_Project_Config {
		timeline = {
			segments = config_segments,
			zoomSegments = make([]json.Value, 0),
		},
		clips = config_clips,
		clipAlignmentVersion = CAP_CLIP_ALIGNMENT_VERSION,
		screenMotionBlur = CAP_SCREEN_MOTION_BLUR,
	}

	content_dir := filepath.join(
		[]string{path, "content", "segments"},
		context.temp_allocator,
	) or_else ""
	if content_dir == "" {
		return false, "could not resolve the content directory"
	}
	if mkdir_err := os2.make_directory_all(content_dir); mkdir_err != nil {
		return false, fmt.tprintf("create %s: %v", content_dir, mkdir_err)
	}

	for is_used, source_index in used {
		if !is_used {
			continue
		}
		segment_index := segment_of[source_index]
		segment_dir := filepath.join(
			[]string{path, "content", "segments", fmt.tprintf("segment-%d", segment_index)},
			context.temp_allocator,
		) or_else ""
		if segment_dir == "" {
			return false, fmt.tprintf("could not resolve segment %d", segment_index)
		}
		if mkdir_err := os2.make_directory_all(segment_dir); mkdir_err != nil {
			return false, fmt.tprintf("create %s: %v", segment_dir, mkdir_err)
		}
		destination := filepath.join([]string{segment_dir, "display.mp4"}, context.temp_allocator) or_else ""
		if destination == "" {
			return false, fmt.tprintf("could not resolve segment %d media", segment_index)
		}
		if place_ok, place_err := cap_media_place(source_paths[source_index], destination); !place_ok {
			return false, fmt.tprintf("place media for segment %d: %s", segment_index, place_err)
		}
	}

	config_path := filepath.join([]string{path, CAP_CONFIG_FILE}, context.temp_allocator) or_else ""
	if config_path == "" {
		return false, fmt.tprintf("could not resolve %s", CAP_CONFIG_FILE)
	}
	if write_ok, write_err := cap_write_json(config_path, config); !write_ok {
		return false, fmt.tprintf("%s: %s", CAP_CONFIG_FILE, write_err)
	}

	meta_path := filepath.join([]string{path, CAP_META_FILE}, context.temp_allocator) or_else ""
	if meta_path == "" {
		return false, fmt.tprintf("could not resolve %s", CAP_META_FILE)
	}
	if write_ok, write_err := cap_write_json(meta_path, meta); !write_ok {
		return false, fmt.tprintf("%s: %s", CAP_META_FILE, write_err)
	}
	return true, ""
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
	for source in timeline.sources {
		fmt.println(
			"cap-project-test source",
			source.path,
			"mic-path",
			source.mic.path,
			"mic-start",
			source.mic.start,
			"mic-duration",
			source.mic.duration,
			"mic-gain",
			source.mic.gain,
			"system-path",
			source.system.path,
			"system-start",
			source.system.start,
			"system-duration",
			source.system.duration,
			"system-gain",
			source.system.gain,
		)
	}
}

cap_project_write_test :: proc(source_path: string) {
	if source_path == "" {
		fmt.eprintln("cap-write-test: pass --open <video>")
		return
	}
	duration, width, height, fps, has_audio, probe_err := export.probe_media(source_path)
	if probe_err != "" {
		fmt.eprintln("cap-write-test probe:", probe_err)
		delete(probe_err)
		return
	}
	if duration <= 2.0 * MIN_CLIP_SECONDS + 1e-9 {
		fmt.eprintln("cap-write-test: the source must be longer than 0.2s")
		return
	}

	timeline: Timeline
	defer timeline_clear(&timeline)
	unused_path := fmt.aprintf("%s/cap-write-unused.mp4", work_dir())
	defer delete(unused_path)
	_ = timeline_add_source(
		&timeline,
		unused_path,
		duration,
		f64(width),
		f64(height),
		fps,
		false,
	)
	source := timeline_add_source(
		&timeline,
		source_path,
		duration,
		f64(width),
		f64(height),
		fps,
		has_audio,
	)
	first_out := min(1.0, duration)
	second_in := 2.0
	if duration <= second_in + MIN_CLIP_SECONDS {
		second_in = duration * 0.5
		first_out = second_in
	}
	second_out := min(3.0, duration)
	_ = timeline_add_clip(&timeline, source, 0, first_out, 1)
	_ = timeline_add_clip(&timeline, source, second_in, second_out, 1, "tail")

	root := filepath.join(
		[]string{work_dir(), fmt.tprintf("cap-write-%d", time.time_to_unix_nano(time.now()))},
		context.temp_allocator,
	) or_else ""
	if root == "" {
		fmt.eprintln("cap-write-test: could not resolve the fixture path")
		return
	}
	defer os2.remove_all(root)
	if remove_err := os2.remove_all(root); remove_err != nil {
		fmt.eprintln("cap-write-test remove:", remove_err)
		return
	}

	write_ok, write_err := cap_project_write(root, &timeline, "cap-write-test")
	if !write_ok {
		fmt.eprintln("cap-write-test write:", write_err)
		return
	}
	fmt.println("cap-write-test wrote", root)

	meta_path := filepath.join([]string{root, CAP_META_FILE}, context.temp_allocator) or_else ""
	meta_data, meta_read := os.read_entire_file(meta_path, context.temp_allocator)
	if !meta_read {
		fmt.eprintln("cap-write-test: could not read", CAP_META_FILE)
		return
	}
	config_path := filepath.join([]string{root, CAP_CONFIG_FILE}, context.temp_allocator) or_else ""
	config_data, config_read := os.read_entire_file(config_path, context.temp_allocator)
	if !config_read {
		fmt.eprintln("cap-write-test: could not read", CAP_CONFIG_FILE)
		return
	}

	meta: Cap_Writer_Recording_Meta
	if unmarshal_err := json.unmarshal(meta_data, &meta, json.DEFAULT_SPECIFICATION, context.temp_allocator); unmarshal_err != nil {
		fmt.eprintln("cap-write-test recording-meta.json:", unmarshal_err)
		return
	}
	config: Cap_Writer_Project_Config
	if unmarshal_err := json.unmarshal(config_data, &config, json.DEFAULT_SPECIFICATION, context.temp_allocator); unmarshal_err != nil {
		fmt.eprintln("cap-write-test project-config.json:", unmarshal_err)
		return
	}

	fmt.println(CAP_META_FILE)
	fmt.println(string(meta_data))
	fmt.println(CAP_CONFIG_FILE)
	fmt.println(string(config_data))

	meta_ok := len(meta.segments) == 1 && meta.pretty_name == "cap-write-test"
	remap_ok := len(config.timeline.segments) == 2 &&
		config.timeline.segments[0].recordingSegment == 0 &&
		config.timeline.segments[1].recordingSegment == 0
	zoom_ok := len(config.timeline.zoomSegments) == 0
	ranges_ok := len(config.timeline.segments) == 2 &&
		abs(config.timeline.segments[0].timescale - 1) < 1e-9 &&
		abs(config.timeline.segments[0].start) < 1e-9 &&
		abs(config.timeline.segments[0].end - first_out) < 1e-9 &&
		abs(config.timeline.segments[1].timescale - 1) < 1e-9 &&
		abs(config.timeline.segments[1].start - second_in) < 1e-9 &&
		abs(config.timeline.segments[1].end - second_out) < 1e-9
	clips_ok := len(config.clips) == 1 &&
		config.clips[0].index == 0 &&
		config.clips[0].offsetsAutoCalculated &&
		config.clips[0].offsets.camera == 0 &&
		config.clips[0].offsets.mic == 0 &&
		config.clips[0].offsets.system_audio == 0
	names_ok := len(config.timeline.segments) == 2 &&
		config.timeline.segments[0].name == "" &&
		config.timeline.segments[1].name == "tail"

	media_relative := false
	media_readable := false
	mic_present := false
	mic_path_ok := !has_audio
	media_path := ""
	if len(meta.segments) == 1 {
		display := meta.segments[0].display
		media_path = display.path
		media_relative = !filepath.is_abs(display.path) &&
			strings.has_prefix(display.path, "content/segments/segment-0/") &&
			abs(display.start_time) < 1e-9
		resolved, found := cap_resolve_media(root, display.path)
		media_readable = found && os.is_file(resolved)
		if mic, has_mic := meta.segments[0].mic.?; has_mic {
			mic_present = true
			mic_path_ok = mic.path == display.path && abs(mic.start_time) < 1e-9
		}
	}
	mic_ok := mic_present == has_audio && mic_path_ok

	loaded, name, load_ok, load_err := cap_project_load(root)
	defer timeline_clear(&loaded)
	defer delete(name)
	if !load_ok {
		fmt.eprintln("cap-write-test reload:", load_err)
		return
	}
	loaded_ranges_ok := len(loaded.clips) == 2 &&
		abs(loaded.clips[0].source_in) < 1e-9 &&
		abs(loaded.clips[0].source_out - first_out) < 1e-9 &&
		abs(loaded.clips[1].source_in - second_in) < 1e-9 &&
		abs(loaded.clips[1].source_out - second_out) < 1e-9 &&
		loaded.clips[0].name == "" &&
		loaded.clips[1].name == "tail"
	fmt.println(
		"cap-write-test reload",
		"name",
		name,
		"sources",
		len(loaded.sources),
		"clips",
		len(loaded.clips),
		"duration",
		timeline_duration(&loaded),
		"ranges",
		loaded_ranges_ok,
		"remap",
		remap_ok,
		"zoom",
		zoom_ok,
		"relative",
		media_relative,
		"readable",
		media_readable,
		"mic",
		mic_present,
	)

	written_media := filepath.join(
		[]string{root, "content", "segments", "segment-0", "display.mp4"},
		context.temp_allocator,
	) or_else ""
	media_duration, media_width, media_height, media_fps, media_audio, media_err := export.probe_media(written_media)
	media_probe_ok := media_err == ""
	if !media_probe_ok {
		fmt.eprintln("cap-write-test ffprobe:", media_err)
		delete(media_err)
	} else {
		fmt.println(
			"cap-write-test media",
			media_path,
			"duration",
			media_duration,
			"size",
			media_width,
			media_height,
			"fps",
			media_fps,
			"audio",
			media_audio,
		)
	}

	passed := meta_ok &&
		remap_ok &&
		zoom_ok &&
		ranges_ok &&
		clips_ok &&
		names_ok &&
		media_relative &&
		media_readable &&
		mic_ok &&
		loaded_ranges_ok &&
		media_probe_ok &&
		media_duration > 0
	if passed {
		fmt.println("cap-write-test ok")
	} else {
		fmt.eprintln(
			"cap-write-test failed",
			"meta",
			meta_ok,
			"remap",
			remap_ok,
			"zoom",
			zoom_ok,
			"ranges",
			ranges_ok,
			"clips",
			clips_ok,
			"names",
			names_ok,
			"relative",
			media_relative,
			"readable",
			media_readable,
			"mic",
			mic_ok,
			"loaded-ranges",
			loaded_ranges_ok,
			"media-probe",
			media_probe_ok,
		)
	}
}
