package project_io

import "core:fmt"
import "core:os"
import "core:os/os2"
import "core:path/filepath"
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
test_recording_name_uses_the_file_stem :: proc(t: ^testing.T) {
	testing.expect_value(t, recording_name("clip.mp4"), "clip")
	testing.expect_value(t, recording_name("recordings/demo.mov"), "demo")
	testing.expect_value(t, recording_name("clip"), "clip")
	testing.expect_value(t, recording_name(""), "")
}

@(test)
test_remembered_dir_for_a_file_is_its_directory :: proc(t: ^testing.T) {
	dir := remembered_dir_for("projects/demo.capodin.json")
	defer delete(dir)
	testing.expect_value(t, dir, "projects")
}

@(test)
test_remembered_dir_for_an_extensionless_file_is_its_directory :: proc(t: ^testing.T) {
	dir := remembered_dir_for("projects/clip")
	defer delete(dir)
	testing.expect_value(t, dir, "projects")
}

@(test)
test_remembered_dir_for_a_bare_name_or_an_empty_path :: proc(t: ^testing.T) {
	bare := remembered_dir_for("projects")
	defer delete(bare)
	testing.expect_value(t, bare, ".")
	empty := remembered_dir_for("")
	defer delete(empty)
	testing.expect_value(t, empty, "")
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

@(test)
test_proxy_paths_append_literal_suffixes :: proc(t: ^testing.T) {
	source := "recordings/my clip.mp4"
	proxy := proxy_path(source)
	defer delete(proxy)
	testing.expect_value(t, proxy, "recordings/my clip.mp4.proxy.mp4")
	staging := proxy_staging_path(source)
	defer delete(staging)
	testing.expect_value(t, staging, "recordings/my clip.mp4.proxy.mp4.partial.mp4")
	stamp := proxy_stamp_path(source)
	defer delete(stamp)
	testing.expect_value(t, stamp, "recordings/my clip.mp4.proxy.mp4.json")
	testing.expect_value(t, proxy_path(""), "")
	testing.expect_value(t, proxy_staging_path(""), "")
	testing.expect_value(t, proxy_stamp_path(""), "")
}

@(test)
test_proxy_decision_missing_without_a_proxy :: proc(t: ^testing.T) {
	dir := test_temp_dir()
	defer os2.remove_all(dir)
	defer delete(dir)
	video := test_temp_path(dir, "lonely.mp4")
	defer delete(video)
	if !testing.expect(t, os.write_entire_file(video, []u8{1, 2, 3}), "create source media") {
		return
	}
	testing.expect(t, proxy_decision(video, 640, "x264") == .Missing, "no proxy file is missing")
	testing.expect(t, proxy_decision("", 640, "x264") == .Missing, "an empty source has no proxy")
}

@(test)
test_proxy_decision_ready_then_stale_then_missing :: proc(t: ^testing.T) {
	dir := test_temp_dir()
	defer os2.remove_all(dir)
	defer delete(dir)
	video := test_temp_path(dir, "clip.mp4")
	defer delete(video)
	if !testing.expect(t, os.write_entire_file(video, []u8{1, 2, 3}), "create source media") {
		return
	}
	proxy := proxy_path(video)
	defer delete(proxy)
	if !testing.expect(t, os.write_entire_file(proxy, []u8{0}), "create proxy media") {
		return
	}
	testing.expect(t, proxy_decision(video, 640, "x264") == .Stale, "a proxy without a stamp is stale")
	if !testing.expect(t, write_proxy_stamp(video, 640, "x264"), "write the proxy stamp") {
		return
	}
	testing.expect(t, proxy_decision(video, 640, "x264") == .Ready, "a stamped proxy matching the source is ready")

	if !testing.expect(t, os.write_entire_file(video, []u8{1, 2, 3, 4}), "change the source size") {
		return
	}
	testing.expect(t, proxy_decision(video, 640, "x264") == .Stale, "a size change makes the proxy stale")

	stamp := proxy_stamp_path(video)
	defer delete(stamp)
	_ = os2.remove(stamp)
	testing.expect(t, proxy_decision(video, 640, "x264") == .Stale, "a deleted stamp makes the proxy stale")

	_ = os2.remove(proxy)
	testing.expect(t, proxy_decision(video, 640, "x264") == .Missing, "a deleted proxy is missing")
}

@(test)
test_proxy_decision_stale_when_the_source_is_gone_but_the_proxy_remains :: proc(t: ^testing.T) {
	dir := test_temp_dir()
	defer os2.remove_all(dir)
	defer delete(dir)
	video := test_temp_path(dir, "vanished source.mp4")
	defer delete(video)
	if !testing.expect(t, os.write_entire_file(video, []u8{1}), "create source media") {
		return
	}
	proxy := proxy_path(video)
	defer delete(proxy)
	if !testing.expect(t, os.write_entire_file(proxy, []u8{0}), "create proxy media") {
		return
	}
	if !testing.expect(t, write_proxy_stamp(video, 640, "x264"), "write the proxy stamp") {
		return
	}
	_ = os2.remove(video)
	testing.expect(t, proxy_decision(video, 640, "x264") == .Stale, "a missing source with a proxy is stale")
}

@(test)
test_proxy_decision_stale_when_the_stamp_is_unreadable :: proc(t: ^testing.T) {
	dir := test_temp_dir()
	defer os2.remove_all(dir)
	defer delete(dir)
	video := test_temp_path(dir, "clip.mp4")
	defer delete(video)
	if !testing.expect(t, os.write_entire_file(video, []u8{1, 2}), "create source media") {
		return
	}
	proxy := proxy_path(video)
	defer delete(proxy)
	if !testing.expect(t, os.write_entire_file(proxy, []u8{0}), "create proxy media") {
		return
	}
	stamp := proxy_stamp_path(video)
	defer delete(stamp)
	if err := os2.write_entire_file_from_string(stamp, "not json"); err != nil {
		testing.expectf(t, false, "write a corrupt stamp: %v", err)
		return
	}
	testing.expect(t, proxy_decision(video, 640, "x264") == .Stale, "an unreadable stamp is stale")
	_, stamp_ok := read_proxy_stamp(video)
	testing.expect(t, !stamp_ok, "a corrupt stamp does not read back")
}

@(test)
test_proxy_stamp_round_trips_through_write_and_read :: proc(t: ^testing.T) {
	dir := test_temp_dir()
	defer os2.remove_all(dir)
	defer delete(dir)
	video := test_temp_path(dir, "clip.mp4")
	defer delete(video)
	if !testing.expect(t, os.write_entire_file(video, []u8{1, 2, 3}), "create source media") {
		return
	}
	expected, expected_ok := source_stamp(video)
	testing.expect(t, expected_ok, "the source stats")
	testing.expect_value(t, expected.size, i64(3))
	testing.expect(t, expected.mtime_ns != 0, "the source mtime is recorded")
	expected.proxy_width = 640
	expected.encoder = "x264"
	if !testing.expect(t, write_proxy_stamp(video, 640, "x264"), "write the proxy stamp") {
		return
	}
	got, got_ok := read_proxy_stamp(video)
	testing.expect(t, got_ok, "the written stamp reads back")
	testing.expect_value(t, got, expected)

	missing := test_temp_path(dir, "absent.mp4")
	defer delete(missing)
	_, missing_ok := source_stamp(missing)
	testing.expect(t, !missing_ok, "a missing source does not stat")
	testing.expect(t, !write_proxy_stamp(missing, 640, "x264"), "a missing source writes no stamp")
	missing_stamp := proxy_stamp_path(missing)
	defer delete(missing_stamp)
	testing.expect(t, !os2.exists(missing_stamp), "no stamp is left for a missing source")
}

@(test)
test_proxy_decision_compares_the_wanted_width_to_the_stamped_width :: proc(t: ^testing.T) {
	dir := test_temp_dir()
	defer os2.remove_all(dir)
	defer delete(dir)
	video := test_temp_path(dir, "clip.mp4")
	defer delete(video)
	if !testing.expect(t, os.write_entire_file(video, []u8{1, 2, 3}), "create source media") {
		return
	}
	proxy := proxy_path(video)
	defer delete(proxy)
	if !testing.expect(t, os.write_entire_file(proxy, []u8{0}), "create proxy media") {
		return
	}
	if !testing.expect(t, write_proxy_stamp(video, 640, "x264"), "write the proxy stamp") {
		return
	}
	testing.expect(t, proxy_decision(video, 641, "x264") == .Stale, "a wanted width above the stamped width is stale")
	testing.expect(t, proxy_decision(video, 640, "x264") == .Ready, "a wanted width equal to the stamped width is ready")
	testing.expect(t, proxy_decision(video, 320, "x264") == .Ready, "a wanted width below the stamped width is ready")
	testing.expect(t, !write_proxy_stamp(video, -1, "x264"), "a negative proxy width writes no stamp")
}

@(test)
test_proxy_decision_treats_a_legacy_stamp_without_encoder_as_mf :: proc(t: ^testing.T) {
	dir := test_temp_dir()
	defer os2.remove_all(dir)
	defer delete(dir)
	video := test_temp_path(dir, "clip.mp4")
	defer delete(video)
	if !testing.expect(t, os.write_entire_file(video, []u8{1, 2, 3}), "create source media") {
		return
	}
	proxy := proxy_path(video)
	defer delete(proxy)
	if !testing.expect(t, os.write_entire_file(proxy, []u8{0}), "create proxy media") {
		return
	}
	current, current_ok := source_stamp(video)
	testing.expect(t, current_ok, "the source stats")
	stamp := proxy_stamp_path(video)
	defer delete(stamp)
	legacy := fmt.aprintf(
		"{{\"size\":%d,\"mtime_ns\":%d,\"proxy_width\":640}}",
		current.size,
		current.mtime_ns,
	)
	defer delete(legacy)
	if err := os2.write_entire_file_from_string(stamp, legacy); err != nil {
		testing.expectf(t, false, "write a legacy stamp: %v", err)
		return
	}
	got, got_ok := read_proxy_stamp(video)
	testing.expect(t, got_ok, "a legacy stamp parses")
	testing.expect(t, got.encoder == "", "a legacy stamp has no encoder")
	testing.expect(t, proxy_decision(video, 640, "mf") == .Ready, "a legacy stamp is ready for mf")
	testing.expect(t, proxy_decision(video, 640, "x264") == .Stale, "a legacy stamp is stale for x264")
}

@(test)
test_proxy_decision_stale_when_the_encoder_mismatches :: proc(t: ^testing.T) {
	dir := test_temp_dir()
	defer os2.remove_all(dir)
	defer delete(dir)
	video := test_temp_path(dir, "clip.mp4")
	defer delete(video)
	if !testing.expect(t, os.write_entire_file(video, []u8{1, 2, 3}), "create source media") {
		return
	}
	proxy := proxy_path(video)
	defer delete(proxy)
	if !testing.expect(t, os.write_entire_file(proxy, []u8{0}), "create proxy media") {
		return
	}
	if !testing.expect(t, write_proxy_stamp(video, 640, "x264"), "write the proxy stamp") {
		return
	}
	testing.expect(t, proxy_decision(video, 640, "x264") == .Ready, "a matching encoder is ready")
	testing.expect(t, proxy_decision(video, 640, "mf") == .Stale, "a mismatched encoder is stale")
	got, got_ok := read_proxy_stamp(video)
	testing.expect(t, got_ok, "the written stamp reads back")
	testing.expect(t, got.encoder == "x264", "the stamp round-trips the encoder")
}

write_raw_stamp :: proc(t: ^testing.T, video, encoder: string) -> bool {
	current, current_ok := source_stamp(video)
	testing.expect(t, current_ok, "the source stats")
	stamp := proxy_stamp_path(video)
	defer delete(stamp)
	text := fmt.aprintf(
		"{{\"size\":%d,\"mtime_ns\":%d,\"proxy_width\":640,\"encoder\":\"%s\"}}",
		current.size,
		current.mtime_ns,
		encoder,
	)
	defer delete(text)
	err := os2.write_entire_file_from_string(stamp, text)
	testing.expectf(t, err == nil, "write a raw stamp: %v", err)
	return err == nil
}

@(test)
test_proxy_decision_canonicalizes_encoder_aliases :: proc(t: ^testing.T) {
	dir := test_temp_dir()
	defer os2.remove_all(dir)
	defer delete(dir)
	video := test_temp_path(dir, "clip.mp4")
	defer delete(video)
	if !testing.expect(t, os.write_entire_file(video, []u8{1, 2, 3}), "create source media") {
		return
	}
	proxy := proxy_path(video)
	defer delete(proxy)
	if !testing.expect(t, os.write_entire_file(proxy, []u8{0}), "create proxy media") {
		return
	}
	if !write_raw_stamp(t, video, "libx264") {
		return
	}
	testing.expect(t, proxy_decision(video, 640, "x264") == .Ready, "a libx264 stamp is ready for x264")
	testing.expect(t, proxy_decision(video, 640, "mf") == .Stale, "a libx264 stamp is stale for mf")
	if !write_raw_stamp(t, video, "h264_mf") {
		return
	}
	testing.expect(t, proxy_decision(video, 640, "mf") == .Ready, "an h264_mf stamp is ready for mf")
	testing.expect(t, proxy_decision(video, 640, "x264") == .Stale, "an h264_mf stamp is stale for x264")
}

@(test)
test_write_proxy_stamp_canonicalizes_the_encoder :: proc(t: ^testing.T) {
	dir := test_temp_dir()
	defer os2.remove_all(dir)
	defer delete(dir)
	video := test_temp_path(dir, "clip.mp4")
	defer delete(video)
	if !testing.expect(t, os.write_entire_file(video, []u8{1, 2, 3}), "create source media") {
		return
	}
	proxy := proxy_path(video)
	defer delete(proxy)
	if !testing.expect(t, os.write_entire_file(proxy, []u8{0}), "create proxy media") {
		return
	}
	if !testing.expect(t, write_proxy_stamp(video, 640, "libx264"), "write the proxy stamp") {
		return
	}
	got, got_ok := read_proxy_stamp(video)
	testing.expect(t, got_ok, "the written stamp reads back")
	testing.expect(t, got.encoder == "x264", "the stored encoder is canonical")
	testing.expect(t, proxy_decision(video, 640, "x264") == .Ready, "the canonical stamp is ready for x264")
}
