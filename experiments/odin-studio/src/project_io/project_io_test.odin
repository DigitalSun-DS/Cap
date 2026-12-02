package project_io

import "core:fmt"
import "core:os"
import "core:os/os2"
import "core:path/filepath"
import "core:strings"
import "core:testing"
import "core:time"

import "../cursor"
import "../model"

test_temp_dir :: proc() -> string {
	base := os.get_env("CAP_TEST_DIR")
	if base == "" {
		base = os.get_env("TEMP")
	}
	if base == "" {
		base = os.get_env("TMP")
	}
	unique := time.time_to_unix_nano(time.now())
	dir := ""
	if base == "" {
		dir = fmt.aprintf("odin-studio-project-io-test-%d", unique)
	} else {
		defer delete(base)
		dir = fmt.aprintf("%s/odin-studio-project-io-test-%d", base, unique)
	}
	_ = os2.make_directory_all(dir)
	return dir
}

test_temp_path :: proc(dir, name: string) -> string {
	return filepath.join([]string{dir, name}) or_else name
}

probe_complete :: proc(path: string) -> (Probe_Info, bool) {
	return {duration = 1, width = 2, height = 3, fps = 4, audio_state = .Present}, true
}

probe_filled :: proc(path: string) -> (Probe_Info, bool) {
	return {duration = 12.5, width = 1920, height = 1080, fps = 60, audio_state = .Present}, true
}

probe_partial_source :: proc(path: string) -> (Probe_Info, bool) {
	if path == "broken.mp4" {
		return {}, false
	}
	return {duration = 5, width = 1920, height = 1080, fps = 30}, true
}

@(test)
test_open_kind_follows_the_detected_layout :: proc(t: ^testing.T) {
	testing.expect_value(t, open_kind(true), Kind.Cap)
	testing.expect_value(t, open_kind(false), Kind.CapOdin)
}

@(test)
test_opened_status_names_the_cap_write_rule :: proc(t: ^testing.T) {
	cap_status := opened_status_format(.Cap)
	testing.expect(t, strings.contains(cap_status, ".capodin.json"), "a Cap import says Save writes a .capodin.json")
	testing.expect(t, strings.has_prefix(cap_status, "Opened Cap project %s"), "a Cap import names the project")
	testing.expect_value(t, opened_status_format(.CapOdin), "Opened project %s")
}

@(test)
test_recording_name_uses_the_file_stem :: proc(t: ^testing.T) {
	testing.expect_value(t, recording_name("clip.mp4"), "clip")
	testing.expect_value(t, recording_name("recordings/demo.mov"), "demo")
	testing.expect_value(t, recording_name("clip"), "clip")
	testing.expect_value(t, recording_name(""), "")
}

@(test)
test_cap_folder_name_sanitizes_and_appends_the_extension :: proc(t: ^testing.T) {
	name := cap_folder_name("My Project")
	defer delete(name)
	testing.expect_value(t, name, "My Project.cap")

	unsafe_name := cap_folder_name("a/b:c")
	defer delete(unsafe_name)
	testing.expect_value(t, unsafe_name, "a_b_c.cap")

	empty := cap_folder_name("")
	defer delete(empty)
	testing.expect(t, strings.has_suffix(empty, ".cap"), "an empty name still gets the extension")
	testing.expect(t, len(empty) > len(".cap"), "an empty name falls back to the default name")
}

@(test)
test_cap_directory_joins_and_rejects_an_empty_root :: proc(t: ^testing.T) {
	_, ok := cap_directory("", "Project")
	testing.expect(t, !ok, "an empty directory has no target")

	path, joined := cap_directory("C:/Exports", "Project")
	testing.expect(t, joined, "a directory and a name resolve")
	testing.expect(t, strings.has_suffix(path, "Project.cap"), "the target keeps the .cap folder name")
}

@(test)
test_fill_missing_source_info_leaves_complete_sources_alone :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "complete.mp4", 10, 1920, 1080, 30, .Absent)
	_ = model.timeline_add_source(&timeline, "complete-present.mp4", 10, 1920, 1080, 30, .Present)

	filled := fill_missing_source_info(&timeline, probe_complete)
	testing.expect_value(t, filled, 0)
	testing.expect_value(t, timeline.sources[0].width, 1920)
	testing.expect_value(t, timeline.sources[0].fps, 30)
	testing.expect(t, timeline.sources[0].audio_state == .Absent, "a complete absent source keeps its audio state")
	testing.expect(t, timeline.sources[1].audio_state == .Present, "a complete present source keeps its audio state")
}

@(test)
test_fill_missing_source_info_probes_unknown_audio :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "unknown.mp4", 10, 1920, 1080, 30)

	filled := fill_missing_source_info(&timeline, probe_complete)
	testing.expect_value(t, filled, 1)
	testing.expect(t, timeline.sources[0].audio_state == .Present, "complete metadata with unknown audio is probed")
}

@(test)
test_fill_missing_source_info_fills_every_missing_field :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "empty.mp4", 0, 0, 0, 0, .Unknown)

	filled := fill_missing_source_info(&timeline, probe_filled)
	testing.expect_value(t, filled, 1)
	source := timeline.sources[0]
	testing.expect_value(t, source.duration, 12.5)
	testing.expect_value(t, source.width, 1920)
	testing.expect_value(t, source.height, 1080)
	testing.expect_value(t, source.fps, 60)
	testing.expect(t, source.audio_state == .Present, "the probe audio state is merged")
}

@(test)
test_fill_missing_source_info_keeps_known_fields_and_a_failed_probe :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "partial.mp4", 0, 640, 360, 0, .Present)
	_ = model.timeline_add_source(&timeline, "broken.mp4", 0, 0, 0, 0, .Unknown)

	filled := fill_missing_source_info(&timeline, probe_partial_source)
	testing.expect_value(t, filled, 1)

	partial := timeline.sources[0]
	testing.expect_value(t, partial.width, 640)
	testing.expect_value(t, partial.height, 360)
	testing.expect_value(t, partial.duration, 5)
	testing.expect_value(t, partial.fps, 30)
	testing.expect(t, partial.audio_state == .Present, "a known audio state stays on")

	broken := timeline.sources[1]
	testing.expect_value(t, broken.duration, 0)
	testing.expect_value(t, broken.width, 0)
}

@(test)
test_fill_source_info_only_fills_missing_fields :: proc(t: ^testing.T) {
	source := model.Timeline_Source {
		path        = "partial.mp4",
		duration    = 4,
		width       = 640,
		height      = 360,
		fps         = 0,
		audio_state = .Unknown,
	}
	changed := fill_source_info(&source, {duration = 9, width = 1920, height = 1080, fps = 60, audio_state = .Present})
	testing.expect(t, changed, "the missing fields change the source")
	testing.expect_value(t, source.duration, 4)
	testing.expect_value(t, source.width, 640)
	testing.expect_value(t, source.height, 360)
	testing.expect_value(t, source.fps, 60)
	testing.expect(t, source.audio_state == .Present, "the audio state is merged")
}

@(test)
test_fill_source_info_reports_no_change_when_nothing_is_missing :: proc(t: ^testing.T) {
	source := model.Timeline_Source {
		path        = "complete.mp4",
		duration    = 4,
		width       = 640,
		height      = 360,
		fps         = 30,
		audio_state = .Present,
	}
	changed := fill_source_info(&source, {duration = 9, width = 1920, height = 1080, fps = 60, audio_state = .Present})
	testing.expect(t, !changed, "a complete source is left alone")
	testing.expect_value(t, source.duration, 4)
	testing.expect_value(t, source.width, 640)
	testing.expect_value(t, source.height, 360)
	testing.expect_value(t, source.fps, 30)
}

@(test)
test_fill_source_info_upgrades_only_unknown_audio :: proc(t: ^testing.T) {
	present := model.Timeline_Source{path = "present.mp4", audio_state = .Unknown}
	changed := fill_source_info(&present, {audio_state = .Present})
	testing.expect(t, changed, "an unknown audio state is filled")
	testing.expect(t, present.audio_state == .Present, "the probe audio state is adopted")

	absent := model.Timeline_Source{path = "absent.mp4", audio_state = .Unknown}
	changed = fill_source_info(&absent, {audio_state = .Absent})
	testing.expect(t, changed, "an unknown audio state accepts an absent probe")
	testing.expect(t, absent.audio_state == .Absent, "the absent audio state is adopted")

	known := model.Timeline_Source{path = "known.mp4", audio_state = .Present}
	changed = fill_source_info(&known, {audio_state = .Absent})
	testing.expect(t, !changed, "a known audio state is not overwritten")
	testing.expect(t, known.audio_state == .Present, "the known audio state stays")
}

@(test)
test_adopt_source_duration_extends_a_single_placeholder_clip :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "clip.mp4", 0, 1920, 1080, 60, .Present)
	track := model.timeline_add_track(&timeline, .Media)
	_ = model.track_add_clip(model.timeline_track(&timeline, track), 0, 0, 1, 1)

	changed := adopt_source_duration(&timeline, 0, 12.5)
	testing.expect(t, changed, "the probed duration is adopted")
	testing.expect_value(t, timeline.sources[0].duration, 12.5)
	testing.expect_value(t, model.timeline_track(&timeline, track).clips[0].source_out, 12.5)
}

@(test)
test_adopt_source_duration_leaves_a_multi_clip_timeline_alone :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "clip.mp4", 0, 1920, 1080, 60, .Present)
	track := model.timeline_add_track(&timeline, .Media)
	_ = model.track_add_clip(model.timeline_track(&timeline, track), 0, 0, 1, 1)
	_ = model.track_add_clip(model.timeline_track(&timeline, track), 0, 1, 2, 1)

	changed := adopt_source_duration(&timeline, 0, 12.5)
	testing.expect(t, changed, "the source duration changes")
	testing.expect_value(t, timeline.sources[0].duration, 12.5)
	testing.expect_value(t, model.timeline_track(&timeline, track).clips[0].source_out, 1)
	testing.expect_value(t, model.timeline_track(&timeline, track).clips[1].source_out, 2)
}

@(test)
test_adopt_source_duration_ignores_invalid_input :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "clip.mp4", 2, 1920, 1080, 60, .Present)
	track := model.timeline_add_track(&timeline, .Media)
	_ = model.track_add_clip(model.timeline_track(&timeline, track), 0, 0, 2, 1)

	testing.expect(t, !adopt_source_duration(&timeline, -1, 5), "a negative index is ignored")
	testing.expect(t, !adopt_source_duration(&timeline, 1, 5), "an out-of-range index is ignored")
	testing.expect(t, !adopt_source_duration(&timeline, 0, 0), "a zero duration is ignored")
	testing.expect(t, !adopt_source_duration(&timeline, 0, -2), "a negative duration is ignored")
	testing.expect(t, !adopt_source_duration(&timeline, 0, 2), "the same duration changes nothing")
	testing.expect_value(t, timeline.sources[0].duration, 2)
	testing.expect_value(t, model.timeline_track(&timeline, track).clips[0].source_out, 2)
}

@(test)
test_adopt_source_duration_does_not_extend_another_source_clip :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "first.mp4", 0, 1920, 1080, 60, .Present)
	_ = model.timeline_add_source(&timeline, "second.mp4", 2, 1920, 1080, 60, .Present)
	track := model.timeline_add_track(&timeline, .Media)
	_ = model.track_add_clip(model.timeline_track(&timeline, track), 1, 0, 1, 1)

	changed := adopt_source_duration(&timeline, 0, 12.5)
	testing.expect(t, changed, "the source duration changes")
	testing.expect_value(t, timeline.sources[0].duration, 12.5)
	testing.expect_value(t, model.timeline_track(&timeline, track).clips[0].source_out, 1)
}

@(test)
test_attach_recording_cursor_reads_and_clamps_the_sidecar :: proc(t: ^testing.T) {
	dir := test_temp_dir()
	defer os2.remove_all(dir)
	defer delete(dir)
	video := test_temp_path(dir, "capture-20260101-120000.mp4")
	defer delete(video)
	if !testing.expect(t, os.write_entire_file(video, []u8{0}), "create placeholder media") {
		return
	}

	track: cursor.Track
	defer cursor.track_destroy(&track)
	append(&track.samples, cursor.Sample{time = 0.5, x = 0.25, y = 0.5})
	append(&track.samples, cursor.Sample{time = 9, x = 0.75, y = 0.25})
	append(&track.clicks, cursor.Click{time = 1, button = .Left})
	sidecar := cursor.sidecar_path(video)
	defer delete(sidecar)
	ok, err := cursor.write_file(sidecar, track)
	if !testing.expectf(t, ok, "write cursor sidecar: %s", err) {
		return
	}

	source := model.Timeline_Source{path = video, duration = 3}
	testing.expect(t, attach_recording_cursor(&source), "the sidecar attaches to the source")
	testing.expect_value(t, len(source.cursor.samples), 1)
	testing.expect_value(t, source.cursor.samples[0].x, f32(0.25))
	testing.expect_value(t, len(source.cursor.clicks), 1)
	cursor.track_destroy(&source.cursor)
}

@(test)
test_attach_recording_cursor_ignores_a_missing_sidecar :: proc(t: ^testing.T) {
	source := model.Timeline_Source{path = "C:/missing/capture.mp4", duration = 3}
	testing.expect(t, !attach_recording_cursor(&source), "a missing sidecar leaves the source alone")
	testing.expect_value(t, len(source.cursor.samples), 0)
}

@(test)
test_attach_missing_cursors_fills_only_empty_sources :: proc(t: ^testing.T) {
	dir := test_temp_dir()
	defer os2.remove_all(dir)
	defer delete(dir)
	video := test_temp_path(dir, "capture-with-cursor.mp4")
	defer delete(video)
	if !testing.expect(t, os.write_entire_file(video, []u8{0}), "create placeholder media") {
		return
	}

	sidecar := cursor.sidecar_path(video)
	defer delete(sidecar)
	track: cursor.Track
	defer cursor.track_destroy(&track)
	append(&track.samples, cursor.Sample{time = 0.5, x = 0.5, y = 0.5})
	ok, err := cursor.write_file(sidecar, track)
	if !testing.expectf(t, ok, "write cursor sidecar: %s", err) {
		return
	}

	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, video, 3, 0, 0, 0, .Absent)
	second := model.timeline_add_source(&timeline, "C:/missing/other.mp4", 3, 0, 0, 0, .Absent)
	append(&timeline.sources[second].cursor.samples, cursor.Sample{time = 1, x = 1, y = 1})

	attached := attach_missing_cursors(&timeline)
	testing.expect_value(t, attached, 1)
	testing.expect_value(t, len(timeline.sources[0].cursor.samples), 1)
	testing.expect_value(t, len(timeline.sources[second].cursor.samples), 1)
	testing.expect_value(t, timeline.sources[second].cursor.samples[0].x, f32(1))
}
