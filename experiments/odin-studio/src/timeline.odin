package main

import "core:encoding/json"
import "core:fmt"
import "core:math"
import "core:os"
import "core:os/os2"
import "core:path/filepath"
import "core:strings"

MIN_CLIP_SECONDS :: 0.1
PROJECT_VERSION :: 1

Timeline_Audio_Track :: struct {
	path:     string,
	duration: f64,
	start:    f64,
	gain:     f32,
}

Timeline_Source :: struct {
	path:      string,
	name:      string,
	duration:  f64,
	width:     int,
	height:    int,
	fps:       int,
	has_audio: bool,
	mic:       Timeline_Audio_Track,
	system:    Timeline_Audio_Track,
}

Timeline_Clip :: struct {
	source:     int,
	source_in:  f64,
	source_out: f64,
	speed:      f64,
	name:       string,
}

Timeline :: struct {
	sources: [dynamic]Timeline_Source,
	clips:   [dynamic]Timeline_Clip,
}

clip_source_span :: proc(clip: Timeline_Clip) -> f64 {
	return max(clip.source_out - clip.source_in, 0)
}

normalize_speed :: proc(speed: f64) -> f64 {
	if math.is_nan(speed) || math.is_inf(speed) || speed < 0.01 {
		return 1
	}
	return speed
}

clip_speed :: proc(clip: Timeline_Clip) -> f64 {
	return normalize_speed(clip.speed)
}

clip_duration :: proc(clip: Timeline_Clip) -> f64 {
	return clip_source_span(clip) / clip_speed(clip)
}

timeline_duration :: proc(timeline: ^Timeline) -> f64 {
	total := 0.0
	for clip in timeline.clips {
		total += clip_duration(clip)
	}
	return total
}

timeline_clip_start :: proc(timeline: ^Timeline, index: int) -> f64 {
	start := 0.0
	for i in 0 ..< min(index, len(timeline.clips)) {
		start += clip_duration(timeline.clips[i])
	}
	return start
}

timeline_at :: proc(timeline: ^Timeline, output: f64) -> (index: int, source_time: f64) {
	if len(timeline.clips) == 0 {
		return -1, 0
	}
	remaining := max(output, 0)
	for clip, i in timeline.clips {
		duration := clip_duration(clip)
		if remaining < duration || i == len(timeline.clips) - 1 {
			local := clamp(remaining, 0, duration)
			source_time = clip.source_in + local * clip_speed(clip)
			return i, clamp(source_time, clip.source_in, clip.source_out)
		}
		remaining -= duration
	}
	last := len(timeline.clips) - 1
	return last, timeline.clips[last].source_out
}

timeline_clip_end :: proc(timeline: ^Timeline, index: int) -> f64 {
	if index < 0 || index >= len(timeline.clips) {
		return 0
	}
	return timeline_clip_start(timeline, index) + clip_duration(timeline.clips[index])
}

timeline_add_source :: proc(
	timeline: ^Timeline,
	path: string,
	duration, width, height: f64,
	fps: int = 0,
	has_audio: bool = false,
) -> int {
	for source, i in timeline.sources {
		if strings.equal_fold(source.path, path) {
			return i
		}
	}
	append(
		&timeline.sources,
		Timeline_Source {
			path = strings.clone(path),
			name = strings.clone(filepath.base(path)),
			duration = max(duration, 0),
			width = int(width),
			height = int(height),
			fps = fps,
			has_audio = has_audio,
		},
	)
	return len(timeline.sources) - 1
}

timeline_add_clip :: proc(
	timeline: ^Timeline,
	source: int,
	source_in, source_out, speed: f64,
	name: string = "",
) -> int {
	append(
		&timeline.clips,
		Timeline_Clip {
			source = source,
			source_in = max(source_in, 0),
			source_out = max(source_out, 0),
			speed = normalize_speed(speed),
			name = strings.clone(name),
		},
	)
	return len(timeline.clips) - 1
}

timeline_clamp :: proc(timeline: ^Timeline) {
	for &clip in timeline.clips {
		if clip.source < 0 || clip.source >= len(timeline.sources) {
			clip.source = 0
		}
		source_duration := 0.0
		if len(timeline.sources) > 0 {
			source_duration = timeline.sources[clip.source].duration
		}
		clip.speed = normalize_speed(clip.speed)
		minimum := MIN_CLIP_SECONDS * clip.speed
		if source_duration > 0 {
			clip.source_in = clamp(clip.source_in, 0, source_duration)
			clip.source_out = clamp(clip.source_out, clip.source_in, source_duration)
			if clip_source_span(clip) < minimum {
				if source_duration - clip.source_in >= minimum {
					clip.source_out = clip.source_in + minimum
				} else {
					clip.source_in = max(source_duration - minimum, 0)
					clip.source_out = source_duration
				}
			}
		}
	}
}

timeline_split :: proc(timeline: ^Timeline, output: f64) -> (new_index: int, ok: bool) {
	index, source_time := timeline_at(timeline, output)
	if index < 0 {
		return -1, false
	}
	clip := timeline.clips[index]
	minimum := MIN_CLIP_SECONDS * clip_speed(clip)
	if source_time <= clip.source_in + minimum || source_time >= clip.source_out - minimum {
		return -1, false
	}

	right := clip
	right.source_in = source_time
	right.name = strings.clone(clip.name)
	timeline.clips[index].source_out = source_time

	append(&timeline.clips, Timeline_Clip{})
	for i := len(timeline.clips) - 1; i > index + 1; i -= 1 {
		timeline.clips[i] = timeline.clips[i - 1]
	}
	timeline.clips[index + 1] = right
	return index + 1, true
}

timeline_delete :: proc(timeline: ^Timeline, index: int) -> bool {
	if index < 0 || index >= len(timeline.clips) {
		return false
	}
	delete(timeline.clips[index].name)
	for i in index ..< len(timeline.clips) - 1 {
		timeline.clips[i] = timeline.clips[i + 1]
	}
	pop(&timeline.clips)
	return true
}

timeline_trim_start :: proc(timeline: ^Timeline, index: int, source_in: f64) -> bool {
	if index < 0 || index >= len(timeline.clips) {
		return false
	}
	clip := &timeline.clips[index]
	maximum := clip.source_out - MIN_CLIP_SECONDS * clip_speed(clip^)
	next := clamp(source_in, 0, max(maximum, 0))
	if abs(next - clip.source_in) < 1e-9 {
		return false
	}
	clip.source_in = next
	return true
}

timeline_trim_end :: proc(timeline: ^Timeline, index: int, source_out: f64) -> bool {
	if index < 0 || index >= len(timeline.clips) {
		return false
	}
	clip := &timeline.clips[index]
	minimum := clip.source_in + MIN_CLIP_SECONDS * clip_speed(clip^)
	ceiling := timeline.sources[clip.source].duration
	if ceiling <= 0 {
		ceiling = source_out
	}
	next := clamp(source_out, minimum, max(ceiling, minimum))
	if abs(next - clip.source_out) < 1e-9 {
		return false
	}
	clip.source_out = next
	return true
}

timeline_clear :: proc(timeline: ^Timeline) {
	for source in timeline.sources {
		delete(source.path)
		delete(source.name)
		delete(source.mic.path)
		delete(source.system.path)
	}
	for clip in timeline.clips {
		delete(clip.name)
	}
	delete(timeline.sources)
	delete(timeline.clips)
	timeline^ = {}
}

timeline_copy :: proc(destination: ^Timeline, source: ^Timeline) {
	timeline_clear(destination)
	for item in source.sources {
		append(
			&destination.sources,
			Timeline_Source {
				path = strings.clone(item.path),
				name = strings.clone(item.name),
				duration = item.duration,
				width = item.width,
				height = item.height,
				fps = item.fps,
				has_audio = item.has_audio,
				mic = {
					path = strings.clone(item.mic.path),
					duration = item.mic.duration,
					start = item.mic.start,
					gain = item.mic.gain,
				},
				system = {
					path = strings.clone(item.system.path),
					duration = item.system.duration,
					start = item.system.start,
					gain = item.system.gain,
				},
			},
		)
	}
	for clip in source.clips {
		append(
			&destination.clips,
			Timeline_Clip {
				source = clip.source,
				source_in = clip.source_in,
				source_out = clip.source_out,
				speed = clip.speed,
				name = strings.clone(clip.name),
			},
		)
	}
}

Project_Source :: struct {
	path:           string `json:"path"`,
	duration:       f64    `json:"duration"`,
	width:          int    `json:"width"`,
	height:         int    `json:"height"`,
	fps:            int    `json:"fps,omitempty"`,
	hasAudio:       bool   `json:"hasAudio"`,
	micPath:        string `json:"micPath,omitempty"`,
	micStart:       f64    `json:"micStart,omitempty"`,
	micDuration:    f64    `json:"micDuration,omitempty"`,
	micGain:        f32    `json:"micGain,omitempty"`,
	systemPath:     string `json:"systemPath,omitempty"`,
	systemStart:    f64    `json:"systemStart,omitempty"`,
	systemDuration: f64    `json:"systemDuration,omitempty"`,
	systemGain:     f32    `json:"systemGain,omitempty"`,
}

Project_Clip :: struct {
	recordingSegment: int     `json:"recordingSegment"`,
	timescale:        f64     `json:"timescale"`,
	start:            f64     `json:"start"`,
	end:              f64     `json:"end"`,
	name:             string  `json:"name,omitempty"`,
}

Project_File :: struct {
	version: int             `json:"version"`,
	name:    string          `json:"name"`,
	sources: []Project_Source `json:"sources"`,
	clips:   []Project_Clip   `json:"clips"`,
}

project_path_is_absolute :: proc(path: string) -> bool {
	return filepath.is_abs(path)
}

project_resolve_source :: proc(project_path, source_path: string) -> string {
	if source_path == "" || project_path_is_absolute(source_path) {
		return strings.clone(source_path)
	}
	joined := filepath.join([]string{filepath.dir(project_path), source_path}) or_else source_path
	return strings.clone(joined)
}

project_load_audio :: proc(
	project_path, audio_path: string,
	start, duration: f64,
	gain: f32,
) -> Timeline_Audio_Track {
	if audio_path == "" {
		return {}
	}
	return {
		path = project_resolve_source(project_path, audio_path),
		duration = duration,
		start = start,
		gain = gain,
	}
}

project_save :: proc(path: string, timeline: ^Timeline, name: string) -> (ok: bool, err: string) {
	file := Project_File {
		version = PROJECT_VERSION,
		name    = name,
		sources = make([]Project_Source, len(timeline.sources)),
		clips   = make([]Project_Clip, len(timeline.clips)),
	}
	defer {
		delete(file.sources)
		delete(file.clips)
	}

	for source, i in timeline.sources {
		file.sources[i] = Project_Source {
			path           = source.path,
			duration       = source.duration,
			width          = source.width,
			height         = source.height,
			fps            = source.fps,
			hasAudio       = source.has_audio,
			micPath        = source.mic.path,
			micStart       = source.mic.start,
			micDuration    = source.mic.duration,
			micGain        = source.mic.gain,
			systemPath     = source.system.path,
			systemStart    = source.system.start,
			systemDuration = source.system.duration,
			systemGain     = source.system.gain,
		}
	}
	for clip, i in timeline.clips {
		file.clips[i] = Project_Clip {
			recordingSegment = clip.source,
			timescale        = clip_speed(clip),
			start            = clip.source_in,
			end              = clip.source_out,
			name             = clip.name,
		}
	}

	data, marshal_err := json.marshal(file, {pretty = true})
	if marshal_err != nil {
		return false, fmt.tprintf("project JSON: %v", marshal_err)
	}
	defer delete(data)

	temporary := fmt.aprintf("%s.tmp", path)
	defer delete(temporary)
	if !os.write_entire_file(temporary, data) {
		return false, fmt.tprintf("could not write %s", temporary)
	}
	if rename_err := os2.rename(temporary, path); rename_err != nil {
		_ = os.remove(temporary)
		return false, fmt.tprintf("could not replace %s: %v", path, rename_err)
	}
	return true, ""
}

project_load :: proc(path: string) -> (timeline: Timeline, name: string, ok: bool, err: string) {
	data, read_ok := os.read_entire_file(path, context.allocator)
	if !read_ok {
		return {}, "", false, fmt.tprintf("could not read %s", path)
	}
	defer delete(data)

	file: Project_File
	if unmarshal_err := json.unmarshal(data, &file, json.DEFAULT_SPECIFICATION, context.temp_allocator); unmarshal_err != nil {
		return {}, "", false, fmt.tprintf("project JSON: %v", unmarshal_err)
	}
	if file.version > PROJECT_VERSION {
		return {}, "", false, fmt.tprintf("project version %d is newer than this build", file.version)
	}
	if len(file.sources) == 0 {
		return {}, "", false, "the project has no media sources"
	}
	for source in file.sources {
		if source.path == "" {
			return {}, "", false, "the project has a source without a path"
		}
	}

	for source in file.sources {
		resolved := project_resolve_source(path, source.path)
		if !os.exists(resolved) {
			timeline_clear(&timeline)
			delete(resolved)
			return {}, "", false, fmt.tprintf("missing media: %s", source.path)
		}
		source_index := timeline_add_source(
			&timeline,
			resolved,
			source.duration,
			f64(source.width),
			f64(source.height),
			source.fps,
			source.hasAudio,
		)
		timeline.sources[source_index].mic = project_load_audio(
			path,
			source.micPath,
			source.micStart,
			source.micDuration,
			source.micGain,
		)
		timeline.sources[source_index].system = project_load_audio(
			path,
			source.systemPath,
			source.systemStart,
			source.systemDuration,
			source.systemGain,
		)
		delete(resolved)
	}

	for clip in file.clips {
		if clip.recordingSegment < 0 || clip.recordingSegment >= len(file.sources) {
			continue
		}
		_ = timeline_add_clip(
			&timeline,
			clip.recordingSegment,
			clip.start,
			clip.end,
			clip.timescale,
			clip.name,
		)
	}
	if len(timeline.clips) == 0 {
		timeline_clear(&timeline)
		return {}, "", false, "the project has no clips"
	}
	timeline_clamp(&timeline)

	name = strings.clone(file.name)
	if name == "" {
		base := filepath.base(path)
		stem := strings.trim_suffix(base, ".capodin.json")
		if stem == base {
			stem = strings.trim_suffix(base, ".json")
		}
		name = strings.clone(stem)
	}
	return timeline, name, true, ""
}

timeline_test :: proc() {
	timeline: Timeline
	defer timeline_clear(&timeline)
	fake_path := filepath.join([]string{work_dir(), "timeline-test-media.mp4"}) or_else "timeline-test-media.mp4"
	defer delete(fake_path)
	if !os.write_entire_file(fake_path, []u8{0}) {
		fmt.eprintln("timeline-test: could not create media placeholder")
		return
	}
	defer os.remove(fake_path)
	source := timeline_add_source(&timeline, fake_path, 10, 1920, 1080, 30, true)
	_ = timeline_add_clip(&timeline, source, 1, 5, 1)

	assert(abs(timeline_duration(&timeline) - 4) < 1e-9)
	index, source_time := timeline_at(&timeline, 2)
	assert(index == 0 && abs(source_time - 3) < 1e-9)

	new_index, split := timeline_split(&timeline, 1.5)
	assert(split && new_index == 1)
	assert(abs(timeline.clips[0].source_in - 1) < 1e-9)
	assert(abs(timeline.clips[0].source_out - 2.5) < 1e-9)
	assert(abs(timeline.clips[1].source_in - 2.5) < 1e-9)
	assert(abs(timeline.clips[1].source_out - 5) < 1e-9)
	assert(abs(timeline_duration(&timeline) - 4) < 1e-9)

	_ = timeline_trim_start(&timeline, 0, 1.5)
	assert(abs(timeline_duration(&timeline) - 3.5) < 1e-9)
	_ = timeline_trim_end(&timeline, 1, 4)
	assert(abs(timeline_duration(&timeline) - 2.5) < 1e-9)

	index, source_time = timeline_at(&timeline, 1.25)
	assert(index == 1 && abs(source_time - 2.75) < 1e-9)

	assert(timeline_delete(&timeline, 0))
	assert(len(timeline.clips) == 1)
	assert(abs(timeline.clips[0].source_in - 2.5) < 1e-9)

	timeline.sources[0].mic = {
		path     = strings.clone(fake_path),
		duration = 2.5,
		start    = -0.25,
		gain     = 0.5,
	}
	timeline.sources[0].system = {
		path     = strings.clone(fake_path),
		duration = 1.5,
		start    = 0.125,
		gain     = 0,
	}

	project_file := filepath.join([]string{work_dir(), "timeline-test.capodin.json"}) or_else "timeline-test.capodin.json"
	defer delete(project_file)
	ok, err := project_save(project_file, &timeline, "timeline-test")
	assert(ok)
	if !ok {
		fmt.eprintln("timeline-test save:", err)
		return
	}
	defer os.remove(project_file)

	loaded, name, loaded_ok, load_err := project_load(project_file)
	defer timeline_clear(&loaded)
	defer delete(name)
	if !loaded_ok {
		fmt.eprintln("timeline-test load:", load_err)
		return
	}
	assert(name == "timeline-test")
	assert(len(loaded.sources) == 1)
	assert(len(loaded.clips) == 1)
	assert(abs(timeline_duration(&loaded) - 1.5) < 1e-9)
	assert(filepath.base(loaded.sources[0].mic.path) == "timeline-test-media.mp4")
	assert(abs(loaded.sources[0].mic.duration - 2.5) < 1e-9)
	assert(abs(loaded.sources[0].mic.start + 0.25) < 1e-9)
	assert(abs(loaded.sources[0].mic.gain - 0.5) < 1e-9)
	assert(filepath.base(loaded.sources[0].system.path) == "timeline-test-media.mp4")
	assert(abs(loaded.sources[0].system.duration - 1.5) < 1e-9)
	assert(abs(loaded.sources[0].system.start - 0.125) < 1e-9)
	assert(abs(loaded.sources[0].system.gain) < 1e-9)

	loaded.clips[0].speed = 2
	assert(abs(timeline_duration(&loaded) - 0.75) < 1e-9)
	index, source_time = timeline_at(&loaded, 0.375)
	assert(index == 0 && abs(source_time - 3.25) < 1e-9)
	loaded.clips[0].speed = 1

	fmt.println("timeline-test ok", name, timeline_duration(&loaded))
}
