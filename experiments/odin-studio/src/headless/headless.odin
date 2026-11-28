package headless

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:os/os2"
import "core:path/filepath"
import "core:strings"
import "core:time"

import "../cap_project"
import "../export"
import "../harness"
import "../history"
import "../model"
import "../thumbs"

run_project :: proc(path: string, keep := false) {
	harness.test_begin("project", .Software)
	if path == "" {
		harness.test_abort("pass --open <video>")
		return
	}
	duration, width, height, fps, has_audio, probe_err := export.probe_media(path)
	if probe_err != "" {
		harness.test_abort("probe: %s", probe_err)
		delete(probe_err)
		return
	}
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	source := model.timeline_add_source(&timeline, path, duration, f64(width), f64(height), fps, has_audio)
	mid := clamp(duration * 0.5, 0, max(duration - model.MIN_CLIP_SECONDS, 0))
	_ = model.timeline_add_clip(&timeline, source, 0, mid, 1)
	if duration > mid + model.MIN_CLIP_SECONDS {
		_ = model.timeline_add_clip(&timeline, source, mid, duration, 1)
	}

	project_path := harness.test_path("project-test.capodin.json")
	defer delete(project_path)
	if !keep {
		defer os.remove(project_path)
	}
	ok, err := model.project_save(project_path, &timeline, "project-test")
	if !harness.test_require(ok, "save: %s", err) {
		harness.test_end()
		return
	}
	loaded, name, loaded_ok, load_err := model.project_load(project_path)
	defer model.timeline_clear(&loaded)
	defer delete(name)
	if !harness.test_require(loaded_ok, "load: %s", load_err) {
		harness.test_end()
		return
	}
	harness.test_metric("sources", f64(len(loaded.sources)))
	harness.test_metric("clips", f64(len(loaded.clips)))
	harness.test_metric("duration_s", model.timeline_duration(&loaded))
	_ = harness.test_require(len(loaded.sources) == len(timeline.sources), "the source count changed")
	_ = harness.test_require(len(loaded.clips) == len(timeline.clips), "the clip count changed")
	_ = harness.test_require(abs(model.timeline_duration(&loaded) - model.timeline_duration(&timeline)) < 1e-6, "the duration changed")
	harness.test_end()
}

run_export :: proc(path: string) {
	harness.test_begin("export", .Software)
	if path == "" {
		harness.test_abort("pass --open <video>")
		return
	}
	duration, width, height, fps, has_audio, probe_err := export.probe_media(path)
	if probe_err != "" {
		harness.test_abort("probe: %s", probe_err)
		delete(probe_err)
		return
	}
	if duration <= model.MIN_CLIP_SECONDS * 2 {
		harness.test_abort("clip is too short")
		return
	}
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	source := model.timeline_add_source(&timeline, path, duration, f64(width), f64(height), fps, has_audio)
	mid := duration * 0.5
	_ = model.timeline_add_clip(&timeline, source, 0, mid, 1)
	_ = model.timeline_add_clip(&timeline, source, mid, duration, 1)
	export_timeline(&timeline)
}

run_export_project :: proc(path: string) {
	harness.test_begin("export", .Software)
	timeline, name, loaded, load_err := model.project_load(path)
	if !harness.test_require(loaded, "project: %s", load_err) {
		harness.test_end()
		return
	}
	defer model.timeline_clear(&timeline)
	delete(name)
	export_timeline(&timeline)
}

headless_export_options: export.Export_Options

configure :: proc(options: export.Export_Options) {
	headless_export_options = options
}

export_timeline :: proc(timeline: ^model.Timeline) {
	output := harness.test_path("export-test.mp4")
	defer delete(output)

	ok, err := export.render(timeline.sources[:], timeline.clips[:], output, headless_export_options)
	if !harness.test_require(ok, "render: %s", err) {
		harness.test_end()
		return
	}

	out_duration, out_width, out_height, out_fps, out_audio, out_err := export.probe_media(output)
	if !harness.test_require(out_err == "", "output probe: %s", out_err) {
		harness.test_end()
		return
	}
	harness.test_metric("duration_s", out_duration)
	harness.test_metric("width", f64(out_width))
	harness.test_metric("height", f64(out_height))
	harness.test_metric("fps", f64(out_fps))
	harness.test_metric("audio", out_audio ? 1 : 0)
	_ = harness.test_require(out_duration > 0, "the export has no duration")
	_ = harness.test_require(out_width > 0 && out_height > 0, "the export has no video size")
	harness.test_end()
}

edit_push :: proc(stack: ^[dynamic]history.Snapshot, timeline: ^model.Timeline) {
	history.push(stack, history.take(timeline))
}

edit_undo :: proc(
	timeline: ^model.Timeline,
	undo, redo: ^[dynamic]history.Snapshot,
) -> bool {
	if len(undo) == 0 {
		return false
	}
	history.push(redo, history.take(timeline))
	last := len(undo) - 1
	history.apply(&undo[last], timeline)
	history.free(&undo[last])
	pop(undo)
	return true
}

edit_redo :: proc(
	timeline: ^model.Timeline,
	undo, redo: ^[dynamic]history.Snapshot,
) -> bool {
	if len(redo) == 0 {
		return false
	}
	history.push(undo, history.take(timeline))
	last := len(redo) - 1
	history.apply(&redo[last], timeline)
	history.free(&redo[last])
	pop(redo)
	return true
}

run_edit :: proc(path: string) {
	harness.test_begin("edit", .Software)
	if path == "" {
		harness.test_abort("pass --open <video>")
		return
	}
	duration, width, height, fps, has_audio, probe_err := export.probe_media(path)
	if probe_err != "" {
		harness.test_abort("probe: %s", probe_err)
		delete(probe_err)
		return
	}
	if duration < model.MIN_CLIP_SECONDS * 8 {
		harness.test_abort("the clip is too short for an edit sequence")
		return
	}

	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	undo: [dynamic]history.Snapshot
	redo: [dynamic]history.Snapshot
	defer history.clear_all(&undo)
	defer history.clear_all(&redo)

	source := model.timeline_add_source(&timeline, path, duration, f64(width), f64(height), fps, has_audio)
	full := min(duration, 3.0)
	_ = model.timeline_add_clip(&timeline, source, 0, full, 1)

	edit_push(&undo, &timeline)
	if !harness.test_require(model.timeline_trim_end(&timeline, 0, full * 0.8), "trim the clip") {
		harness.test_end()
		return
	}
	trimmed := model.timeline_duration(&timeline)
	if !harness.test_require(abs(trimmed - full * 0.8) < 1e-6, "the trim shortens the timeline") {
		harness.test_end()
		return
	}

	edit_push(&undo, &timeline)
	split_at := trimmed * 0.5
	new_index, split_ok := model.timeline_split(&timeline, split_at)
	if !harness.test_require(split_ok && new_index == 1, "split at the playhead") {
		harness.test_end()
		return
	}
	if !harness.test_require(len(timeline.clips) == 2, "the split adds a clip") {
		harness.test_end()
		return
	}
	_ = harness.test_require(
		abs(model.timeline_duration(&timeline) - trimmed) < 1e-6,
		"the split preserves the duration",
	)

	edit_push(&undo, &timeline)
	if !harness.test_require(model.timeline_delete(&timeline, 1), "delete the selected clip") {
		harness.test_end()
		return
	}
	_ = harness.test_require(len(timeline.clips) == 1, "the delete removes the clip")

	if !harness.test_require(edit_undo(&timeline, &undo, &redo), "undo the delete") {
		harness.test_end()
		return
	}
	_ = harness.test_require(len(timeline.clips) == 2, "undo restores the deleted clip")

	if !harness.test_require(edit_undo(&timeline, &undo, &redo), "undo the split") {
		harness.test_end()
		return
	}
	_ = harness.test_require(len(timeline.clips) == 1, "undo merges the split")
	_ = harness.test_require(
		abs(model.timeline_duration(&timeline) - trimmed) < 1e-6,
		"undo restores the trimmed duration",
	)

	if !harness.test_require(edit_redo(&timeline, &undo, &redo), "redo the split") {
		harness.test_end()
		return
	}
	if !harness.test_require(len(timeline.clips) == 2, "redo splits again") {
		harness.test_end()
		return
	}

	project_path := harness.test_path("edit-test.capodin.json")
	defer delete(project_path)
	defer os.remove(project_path)
	ok, save_err := model.project_save(project_path, &timeline, "edit-test")
	if !harness.test_require(ok, "save: %s", save_err) {
		harness.test_end()
		return
	}
	loaded, name, loaded_ok, load_err := model.project_load(project_path)
	defer model.timeline_clear(&loaded)
	defer delete(name)
	if !harness.test_require(loaded_ok, "load: %s", load_err) {
		harness.test_end()
		return
	}
	_ = harness.test_require(len(loaded.clips) == 2, "the saved project keeps both clips")
	_ = harness.test_require(
		len(loaded.clips) == 2 &&
		abs(loaded.clips[0].source_in) < 1e-9 &&
		abs(loaded.clips[0].source_out - split_at) < 1e-6 &&
		abs(loaded.clips[1].source_in - split_at) < 1e-6,
		"the saved ranges survive the round trip",
	)

	harness.test_metric("clips", f64(len(timeline.clips)))
	harness.test_metric("duration_s", model.timeline_duration(&timeline))
	harness.test_metric("undo_depth", f64(len(undo)))
	harness.test_metric("redo_depth", f64(len(redo)))
	harness.test_end()
}

run_thumbs :: proc(path: string) {
	harness.test_begin("thumbs", .Software)
	if path == "" {
		harness.test_abort("needs --open <video>")
		return
	}
	set: thumbs.Thumb_Set
	thumbs.thumbs_start(&set, path, 2.0)
	if !thumbs.thumbs_wait(&set, 20 * time.Second) {
		thumbs.thumbs_stop(&set)
		harness.test_abort("timed out waiting for the filmstrip")
		return
	}
	ready := thumbs.thumbs_ready(&set)
	harness.test_metric("count", f64(set.count))
	harness.test_metric("fps", set.fps)
	_ = harness.test_require(ready, "the filmstrip did not produce a thumbnail")
	thumbs.thumbs_stop(&set)
	harness.test_end()
}

run_cap_project :: proc(path: string) {
	harness.test_begin("cap-project", .Software)
	if path == "" {
		harness.test_abort("pass --open <project-dir>")
		return
	}

	timeline, name, ok, err := cap_project.cap_project_load(path)
	defer model.timeline_clear(&timeline)
	defer delete(name)
	if !harness.test_require(ok, "load: %s", err) {
		harness.test_end()
		return
	}

	harness.test_metric("sources", f64(len(timeline.sources)))
	harness.test_metric("clips", f64(len(timeline.clips)))
	harness.test_metric("duration_s", model.timeline_duration(&timeline))
	_ = harness.test_require(len(timeline.sources) > 0, "the project has no sources")
	_ = harness.test_require(len(timeline.clips) > 0, "the project has no clips")
	_ = harness.test_require(model.timeline_duration(&timeline) > 0, "the project has no duration")

	for source, index in timeline.sources {
		_ = harness.test_require(source.path != "", "source %d has no path", index)
		if source.mic.path != "" {
			_ = harness.test_require(source.mic.duration > 0, "source %d mic has no duration", index)
			_ = harness.test_require(source.mic.gain >= 0, "source %d mic has a negative gain", index)
		}
		if source.system.path != "" {
			_ = harness.test_require(source.system.duration > 0, "source %d system audio has no duration", index)
			_ = harness.test_require(source.system.gain >= 0, "source %d system audio has a negative gain", index)
		}
	}

	harness.test_end()
}

run_cap_write :: proc(source_path: string) {
	harness.test_begin("cap-write", .Software)
	if source_path == "" {
		harness.test_abort("pass --open <video>")
		return
	}

	duration, width, height, fps, has_audio, probe_err := export.probe_media(source_path)
	if !harness.test_require(probe_err == "", "probe: %s", probe_err) {
		harness.test_end()
		return
	}
	if !harness.test_require(duration > 2.0 * model.MIN_CLIP_SECONDS + 1e-9, "the source must be longer than 0.2 s") {
		harness.test_end()
		return
	}

	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	unused_path := harness.test_path("cap-write-unused.mp4")
	defer delete(unused_path)
	_ = model.timeline_add_source(&timeline, unused_path, duration, f64(width), f64(height), fps, false)
	source := model.timeline_add_source(&timeline, source_path, duration, f64(width), f64(height), fps, has_audio)

	first_out := min(1.0, duration)
	second_in := 2.0
	if duration <= second_in + model.MIN_CLIP_SECONDS {
		second_in = duration * 0.5
		first_out = second_in
	}
	second_out := min(3.0, duration)
	_ = model.timeline_add_clip(&timeline, source, 0, first_out, 1)
	_ = model.timeline_add_clip(&timeline, source, second_in, second_out, 1, "tail")

	root := harness.test_path(fmt.tprintf("cap-write-%d", time.time_to_unix_nano(time.now())))
	defer delete(root)
	defer os2.remove_all(root)
	if !harness.test_require(root != "", "could not resolve the fixture path") {
		harness.test_end()
		return
	}
	_ = os2.remove_all(root)

	write_ok, write_err := cap_project.cap_project_write(root, &timeline, "cap-write-test")
	if !harness.test_require(write_ok, "write: %s", write_err) {
		harness.test_end()
		return
	}

	meta_path := filepath.join([]string{root, cap_project.CAP_META_FILE}, context.temp_allocator) or_else ""
	meta_data, meta_read := os.read_entire_file(meta_path, context.temp_allocator)
	if !harness.test_require(meta_read, "could not read %s", cap_project.CAP_META_FILE) {
		harness.test_end()
		return
	}
	config_path := filepath.join([]string{root, cap_project.CAP_CONFIG_FILE}, context.temp_allocator) or_else ""
	config_data, config_read := os.read_entire_file(config_path, context.temp_allocator)
	if !harness.test_require(config_read, "could not read %s", cap_project.CAP_CONFIG_FILE) {
		harness.test_end()
		return
	}

	meta: cap_project.Cap_Writer_Recording_Meta
	meta_unmarshal := json.unmarshal(meta_data, &meta, json.DEFAULT_SPECIFICATION, context.temp_allocator)
	config: cap_project.Cap_Writer_Project_Config
	config_unmarshal := json.unmarshal(config_data, &config, json.DEFAULT_SPECIFICATION, context.temp_allocator)
	if !harness.test_require(meta_unmarshal == nil, "%s: %v", cap_project.CAP_META_FILE, meta_unmarshal) {
		harness.test_end()
		return
	}
	if !harness.test_require(config_unmarshal == nil, "%s: %v", cap_project.CAP_CONFIG_FILE, config_unmarshal) {
		harness.test_end()
		return
	}

	_ = harness.test_require(len(meta.segments) == 1 && meta.pretty_name == "cap-write-test", "recording meta")
	_ = harness.test_require(
		len(config.timeline.segments) == 2 &&
		config.timeline.segments[0].recordingSegment == 0 &&
		config.timeline.segments[1].recordingSegment == 0,
		"segment remap",
	)
	_ = harness.test_require(len(config.timeline.zoomSegments) == 0, "zoom segments")
	_ = harness.test_require(
		len(config.timeline.segments) == 2 &&
		abs(config.timeline.segments[0].timescale - 1) < 1e-9 &&
		abs(config.timeline.segments[0].start) < 1e-9 &&
		abs(config.timeline.segments[0].end - first_out) < 1e-9 &&
		abs(config.timeline.segments[1].timescale - 1) < 1e-9 &&
		abs(config.timeline.segments[1].start - second_in) < 1e-9 &&
		abs(config.timeline.segments[1].end - second_out) < 1e-9,
		"segment ranges",
	)
	_ = harness.test_require(
		len(config.clips) == 1 &&
		config.clips[0].index == 0 &&
		config.clips[0].offsetsAutoCalculated &&
		config.clips[0].offsets.camera == 0 &&
		config.clips[0].offsets.mic == 0 &&
		config.clips[0].offsets.system_audio == 0,
		"clip offsets",
	)
	_ = harness.test_require(
		len(config.timeline.segments) == 2 &&
		config.timeline.segments[0].name == "" &&
		config.timeline.segments[1].name == "tail",
		"segment names",
	)

	media_relative := false
	media_readable := false
	mic_present := false
	mic_path_ok := !has_audio
	if len(meta.segments) == 1 {
		display := meta.segments[0].display
		media_relative =
			!filepath.is_abs(display.path) &&
			strings.has_prefix(display.path, "content/segments/segment-0/") &&
			abs(display.start_time) < 1e-9
		resolved, found := cap_project.cap_resolve_media(root, display.path)
		media_readable = found && os.is_file(resolved)
		if mic, has_mic := meta.segments[0].mic.?; has_mic {
			mic_present = true
			mic_path_ok = mic.path == display.path && abs(mic.start_time) < 1e-9
		}
	}
	_ = harness.test_require(media_relative, "the media path is not relative")
	_ = harness.test_require(media_readable, "the media path does not resolve")
	_ = harness.test_require(mic_present == has_audio && mic_path_ok, "the mic segment does not match the source audio")

	loaded, name, load_ok, load_err := cap_project.cap_project_load(root)
	defer model.timeline_clear(&loaded)
	defer delete(name)
	if !harness.test_require(load_ok, "reload: %s", load_err) {
		harness.test_end()
		return
	}
	_ = harness.test_require(
		len(loaded.clips) == 2 &&
		abs(loaded.clips[0].source_in) < 1e-9 &&
		abs(loaded.clips[0].source_out - first_out) < 1e-9 &&
		abs(loaded.clips[1].source_in - second_in) < 1e-9 &&
		abs(loaded.clips[1].source_out - second_out) < 1e-9 &&
		loaded.clips[0].name == "" &&
		loaded.clips[1].name == "tail",
		"the written project does not reload with the same ranges",
	)

	written_media := filepath.join(
		[]string{root, "content", "segments", "segment-0", "display.mp4"},
		context.temp_allocator,
	) or_else ""
	media_duration, media_width, media_height, _, _, media_err := export.probe_media(written_media)
	if !harness.test_require(media_err == "", "the written media does not probe: %s", media_err) {
		harness.test_end()
		return
	}
	_ = harness.test_require(media_duration > 0, "the written media has no duration")
	_ = harness.test_require(media_width == width && media_height == height, "the written media changed size")

	harness.test_metric("clips", f64(len(loaded.clips)))
	harness.test_metric("sources", f64(len(loaded.sources)))
	harness.test_metric("media_duration_s", media_duration)
	harness.test_metric("audio", has_audio ? 1 : 0)
	harness.test_end()
}
