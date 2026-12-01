package model

import "core:fmt"
import "core:os"
import "core:os/os2"
import "core:path/filepath"
import "core:strings"
import "core:testing"
import "core:time"

expect_near :: proc(t: ^testing.T, actual, expected: f64, label: string) {
	testing.expectf(t, abs(actual - expected) < 1e-9, "%s: got %v, want %v", label, actual, expected)
}

expect_equal :: proc(t: ^testing.T, actual, expected: int, label: string) {
	testing.expectf(t, actual == expected, "%s: got %d, want %d", label, actual, expected)
}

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
		dir = fmt.aprintf("odin-studio-model-test-%d", unique)
	} else {
		defer delete(base)
		dir = fmt.aprintf("%s/odin-studio-model-test-%d", base, unique)
	}
	_ = os2.make_directory_all(dir)
	return dir
}

test_temp_path :: proc(dir, name: string) -> string {
	return filepath.join([]string{dir, name}) or_else name
}

new_media_track :: proc(timeline: ^Timeline) -> ^Timeline_Track {
	index := timeline_add_track(timeline, .Media)
	return timeline_track(timeline, index)
}

@(test)
test_clip_duration_and_speed :: proc(t: ^testing.T) {
	timeline: Timeline
	defer timeline_clear(&timeline)

	track := new_media_track(&timeline)
	source := timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, true)
	_ = track_add_clip(track, source, 1, 5, 1)

	expect_near(t, clip_speed(track.clips[0]), 1, "default speed")
	expect_near(t, clip_duration(track.clips[0]), 4, "clip duration")
	expect_near(t, track_duration(track), 4, "track duration")
	expect_near(t, timeline_duration(&timeline), 4, "timeline duration")

	track.clips[0].speed = 2
	expect_near(t, clip_duration(track.clips[0]), 2, "double speed duration")

	track.clips[0].speed = 0
	expect_near(t, clip_speed(track.clips[0]), 1, "zero speed normalizes to 1")

	track.clips[0].speed = -4
	expect_near(t, clip_speed(track.clips[0]), 1, "negative speed normalizes to 1")

	track.clips[0].speed = 1.5
	expect_near(t, clip_duration(track.clips[0]), 4.0 / 1.5, "1.5x speed duration")
}

@(test)
test_track_at_maps_output_to_source :: proc(t: ^testing.T) {
	timeline: Timeline
	defer timeline_clear(&timeline)

	track := new_media_track(&timeline)
	first := timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, true)
	second := timeline_add_source(&timeline, "b.mp4", 20, 1920, 1080, 30, true)
	_ = track_add_clip(track, first, 1, 3, 1)
	_ = track_add_clip(track, second, 5, 9, 2)

	expect_near(t, track_duration(track), 2 + 2, "total duration")
	expect_near(t, track_clip_start(track, 0), 0, "first clip start")
	expect_near(t, track_clip_start(track, 1), 2, "second clip start")
	expect_near(t, track_clip_end(track, 0), 2, "first clip end")

	index, at := track_at(track, 0)
	expect_equal(t, index, 0, "start clip")
	expect_near(t, at, 1, "start source time")

	index, at = track_at(track, 1)
	expect_equal(t, index, 0, "mid first clip")
	expect_near(t, at, 2, "mid first source time")

	index, at = track_at(track, 2)
	expect_equal(t, index, 1, "clip boundary lands on next clip")
	expect_near(t, at, 5, "boundary source time")

	index, at = track_at(track, 3)
	expect_equal(t, index, 1, "mid second clip")
	expect_near(t, at, 7, "second clip 2x source time")

	index, at = track_at(track, 99)
	expect_equal(t, index, -1, "past the end has no clip")
	expect_near(t, at, 0, "past the end has no source time")

	index, at = track_at_clamped(track, 99)
	expect_equal(t, index, 1, "the clamped lookup holds the last clip")
	expect_near(t, at, 9, "the clamped lookup holds source_out")
}

@(test)
test_empty_timeline_lookup :: proc(t: ^testing.T) {
	timeline: Timeline
	defer timeline_clear(&timeline)

	index, at := track_at(nil, 5)
	expect_equal(t, index, -1, "an empty track has no clip")
	expect_near(t, at, 0, "an empty track source time")
	expect_near(t, timeline_duration(&timeline), 0, "empty duration")
	expect_near(t, track_clip_end(nil, 0), 0, "missing clip end")
	expect_near(t, track_duration(nil), 0, "missing track duration")
}

@(test)
test_tracks_are_independent :: proc(t: ^testing.T) {
	timeline: Timeline
	defer timeline_clear(&timeline)

	source := timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, true)
	first := new_media_track(&timeline)
	second := new_media_track(&timeline)
	audio := timeline_track(&timeline, timeline_add_track(&timeline, .Audio))
	_ = track_add_clip(first, source, 0, 4, 1)
	_ = track_add_clip(second, source, 4, 10, 1)
	_ = track_add_clip(audio, source, 2, 8, 1)

	expect_near(t, track_duration(first), 4, "first track duration")
	expect_near(t, track_duration(second), 6, "second track duration")
	expect_near(t, track_duration(audio), 6, "audio track duration")
	expect_near(t, timeline_duration(&timeline), 6, "the program duration follows the media tracks")
	expect_equal(t, timeline_clip_count(&timeline), 3, "the timeline counts every track")
	expect_equal(t, timeline_media_track(&timeline), 0, "the first media track is primary")

	index, at := track_at(first, 5)
	expect_equal(t, index, -1, "a shorter track has no clip past its end")
	_ = index
	_ = at
}

@(test)
test_split_trim_delete :: proc(t: ^testing.T) {
	timeline: Timeline
	defer timeline_clear(&timeline)

	track := new_media_track(&timeline)
	source := timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, true)
	_ = track_add_clip(track, source, 1, 5, 1)

	new_index, split := timeline_split(&timeline, 0, 1.5)
	testing.expect(t, split, "split succeeds")
	expect_equal(t, new_index, 1, "split inserts after the source clip")
	expect_equal(t, len(track.clips), 2, "split keeps both halves")
	expect_near(t, track.clips[0].source_in, 1, "left half in")
	expect_near(t, track.clips[0].source_out, 2.5, "left half out")
	expect_near(t, track.clips[1].source_in, 2.5, "right half in")
	expect_near(t, track.clips[1].source_out, 5, "right half out")
	expect_near(t, track_duration(track), 4, "split preserves duration")

	_, split_at_start := timeline_split(&timeline, 0, 0)
	testing.expect(t, !split_at_start, "split rejects a zero-length left half")

	testing.expect(t, timeline_trim_start(&timeline, 0, 0, 1.5), "trim start")
	expect_near(t, track_duration(track), 3.5, "trim start shortens")
	testing.expect(t, !timeline_trim_start(&timeline, 0, 0, 1.5), "same trim is a no-op")

	testing.expect(t, timeline_trim_end(&timeline, 0, 1, 4), "trim end")
	expect_near(t, track_duration(track), 2.5, "trim end shortens")

	index, at := track_at(track, 1.25)
	expect_equal(t, index, 1, "lookup after trims")
	expect_near(t, at, 2.75, "source time after trims")

	testing.expect(t, timeline_delete(&timeline, 0, 0), "delete first clip")
	expect_equal(t, len(track.clips), 1, "delete leaves one clip")
	expect_near(t, track.clips[0].source_in, 2.5, "delete keeps the survivor")
	testing.expect(t, !timeline_delete(&timeline, 0, 5), "delete rejects an out-of-range index")
}

@(test)
test_clamp_enforces_minimum_clip :: proc(t: ^testing.T) {
	timeline: Timeline
	defer timeline_clear(&timeline)

	track := new_media_track(&timeline)
	source := timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, true)
	_ = track_add_clip(track, source, 4, 4.01, 1)

	timeline_clamp(&timeline)
	expect_near(t, clip_source_span(track.clips[0]), MIN_CLIP_SECONDS, "clamp grows a tiny clip")

	track.clips[0].source_out = 99
	timeline_clamp(&timeline)
	expect_near(t, track.clips[0].source_out, 10, "clamp caps at source duration")

	track.clips[0].source = 7
	timeline_clamp(&timeline)
	expect_equal(t, track.clips[0].source, 0, "clamp repairs a dangling source index")
}

@(test)
test_copy_preserves_tracks :: proc(t: ^testing.T) {
	timeline: Timeline
	defer timeline_clear(&timeline)
	source := timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, true)
	media := new_media_track(&timeline)
	audio := timeline_track(&timeline, timeline_add_track(&timeline, .Audio, "Music"))
	audio.gain = 0.5
	audio.muted = true
	_ = track_add_clip(media, source, 0, 4, 1, "shot")
	_ = track_add_clip(audio, source, 2, 8, 2)

	copied: Timeline
	defer timeline_clear(&copied)
	timeline_copy(&copied, &timeline)

	expect_equal(t, len(copied.tracks), 2, "both tracks are copied")
	expect_equal(t, len(copied.tracks[0].clips), 1, "media clips are copied")
	expect_equal(t, len(copied.tracks[1].clips), 1, "audio clips are copied")
	testing.expect(t, copied.tracks[0].name == "Video 1", "track names are copied")
	testing.expect(t, copied.tracks[1].name == "Music", "explicit names are copied")
	testing.expect(t, copied.tracks[1].muted, "mute is copied")
	expect_near(t, f64(copied.tracks[1].gain), 0.5, "gain is copied")
	testing.expect(
		t,
		raw_data(copied.tracks[0].clips[0].name) != raw_data(timeline.tracks[0].clips[0].name),
		"clip names are deep copied",
	)
}

@(test)
test_project_round_trip :: proc(t: ^testing.T) {
	dir := test_temp_dir()
	defer os2.remove_all(dir)
	defer delete(dir)
	media := test_temp_path(dir, "model-test-media.mp4")
	defer delete(media)
	second_media := test_temp_path(dir, "model-test-second.mp4")
	defer delete(second_media)
	project := test_temp_path(dir, "model-test.capodin.json")
	defer delete(project)

	if !testing.expect(t, os.write_entire_file(media, []u8{0}), "create placeholder media") {
		return
	}
	if !testing.expect(t, os.write_entire_file(second_media, []u8{0}), "create second placeholder media") {
		return
	}
	defer os.remove(media)
	defer os.remove(second_media)
	defer os.remove(project)

	timeline: Timeline
	defer timeline_clear(&timeline)
	source := timeline_add_source(&timeline, media, 10, 1920, 1080, 30, true)
	second := timeline_add_source(&timeline, second_media, 8, 1280, 720, 60, true)
	media_track := new_media_track(&timeline)
	top_track := timeline_track(&timeline, timeline_add_track(&timeline, .Media, "Overlay"))
	audio := timeline_track(&timeline, timeline_add_track(&timeline, .Audio, "Music"))
	second_audio := timeline_track(&timeline, timeline_add_track(&timeline, .Audio, "Voice"))
	_ = track_add_clip(media_track, source, 1, 5, 1, "main")
	_ = track_add_clip(media_track, source, 5, 7, 1)
	_ = track_add_clip(top_track, second, 0, 4, 2)
	_ = track_add_clip(audio, source, 0, 6, 1)
	_ = track_add_clip(second_audio, second, 1, 3, 1)
	top_track.hidden = true
	audio.gain = 0.75
	audio.muted = true
	audio.locked = true
	timeline.sources[0].mic = {
		path     = strings.clone(media),
		duration = 2.5,
		start    = -0.25,
		gain     = 0.5,
	}
	timeline.sources[0].system = {
		path     = strings.clone(media),
		duration = 1.5,
		start    = 0.125,
		gain     = 0,
	}

	ok, err := project_save(project, &timeline, "model-test")
	if !testing.expectf(t, ok, "save project: %s", err) {
		return
	}

	loaded, name, loaded_ok, load_err := project_load(project)
	defer timeline_clear(&loaded)
	defer delete(name)
	if !testing.expectf(t, loaded_ok, "load project: %s", load_err) {
		return
	}

	testing.expect(t, name == "model-test", "project name round trips")
	expect_equal(t, len(loaded.sources), 2, "project source count")
	expect_equal(t, len(loaded.tracks), 4, "project track count")
	expect_equal(t, len(loaded.tracks[0].clips), 2, "first media track clips")
	testing.expect(t, loaded.tracks[0].clips[0].name == "main", "clip name round trips")
	expect_near(t, track_duration(&loaded.tracks[0]), 6, "first media track duration")
	expect_near(t, track_duration(&loaded.tracks[1]), 2, "second media track duration")
	expect_near(t, timeline_duration(&loaded), 6, "project duration")
	testing.expect(t, loaded.tracks[1].hidden, "hidden survives the round trip")
	testing.expect(t, loaded.tracks[2].muted, "mute survives the round trip")
	testing.expect(t, loaded.tracks[2].locked, "lock survives the round trip")
	expect_near(t, f64(loaded.tracks[2].gain), 0.75, "gain survives the round trip")
	expect_near(t, loaded.sources[0].mic.duration, 2.5, "mic duration")
	expect_near(t, loaded.sources[0].mic.start, -0.25, "mic start")
	expect_near(t, f64(loaded.sources[0].mic.gain), 0.5, "mic gain")
	expect_near(t, loaded.sources[0].system.duration, 1.5, "system duration")
	expect_near(t, loaded.sources[0].system.start, 0.125, "system start")

	loaded.tracks[0].clips[0].speed = 2
	expect_near(t, track_duration(&loaded.tracks[0]), 4, "speed survives a reload")
}

@(test)
test_project_migrates_v1_clips :: proc(t: ^testing.T) {
	dir := test_temp_dir()
	defer os2.remove_all(dir)
	defer delete(dir)
	media := test_temp_path(dir, "model-test-v1.mp4")
	defer delete(media)
	project := test_temp_path(dir, "model-test-v1.capodin.json")
	defer delete(project)

	if !testing.expect(t, os.write_entire_file(media, []u8{0}), "create placeholder media") {
		return
	}
	defer os.remove(media)
	defer os.remove(project)

	escaped, escaped_ok := strings.replace_all(media, "\\", "\\\\")
	defer delete(escaped)
	if !testing.expect(t, escaped_ok, "escape the media path") {
		return
	}
	data := fmt.aprintf(
		`{{"version":1,"name":"old","sources":[{{"path":"%s","duration":10,"width":1920,"height":1080}}],"clips":[{{"recordingSegment":0,"timescale":1.0,"start":1.0,"end":5.0}},{{"recordingSegment":0,"timescale":2.0,"start":5.0,"end":9.0}}]}}`,
		escaped,
	)
	defer delete(data)
	if !testing.expect(t, os.write_entire_file(project, transmute([]u8)data), "write v1 project") {
		return
	}

	loaded, name, ok, err := project_load(project)
	defer timeline_clear(&loaded)
	defer delete(name)
	if !testing.expectf(t, ok, "load v1 project: %s", err) {
		return
	}

	testing.expect(t, name == "old", "the v1 project name is kept")
	expect_equal(t, len(loaded.tracks), 1, "a v1 project becomes one media track")
	testing.expect(t, loaded.tracks[0].kind == .Media, "the migrated track is a media track")
	expect_equal(t, len(loaded.tracks[0].clips), 2, "both v1 clips migrate")
	expect_near(t, loaded.tracks[0].clips[0].source_in, 1, "the first v1 clip keeps its range")
	expect_near(t, loaded.tracks[0].clips[1].speed, 2, "the second v1 clip keeps its speed")
	expect_near(t, timeline_duration(&loaded), 6, "the migrated duration is preserved")
}

@(test)
test_project_rejects_bad_input :: proc(t: ^testing.T) {
	dir := test_temp_dir()
	defer os2.remove_all(dir)
	defer delete(dir)
	project := test_temp_path(dir, "model-test-bad.capodin.json")
	defer delete(project)

	data := `{"version":999,"name":"future","sources":[{"path":"a.mp4","duration":1}],"clips":[]}`
	if !testing.expect(t, os.write_entire_file(project, transmute([]u8)data), "write future version project") {
		return
	}
	defer os.remove(project)

	_, _, ok, err := project_load(project)
	testing.expect(t, !ok, "a newer project version is rejected")
	if ok {
		return
	}
	testing.expectf(t, strings.contains(err, "newer"), "unexpected error: %s", err)

	missing := test_temp_path(dir, "model-test-missing.capodin.json")
	defer delete(missing)
	_, _, missing_ok, _ := project_load(missing)
	testing.expect(t, !missing_ok, "a missing project is rejected")
}

@(test)
test_project_save_absolutizes_source :: proc(t: ^testing.T) {
	owned: [dynamic]string
	defer {
		for path in owned {
			delete(path)
		}
		delete(owned)
	}

	absolute := project_absolute_source("relative-clip.mp4", &owned)
	testing.expect(t, filepath.is_abs(absolute), "a relative source becomes absolute on save")
	testing.expect(t, strings.has_suffix(absolute, "relative-clip.mp4"), "the file name survives")
	testing.expect(t, len(owned) == 1, "the owned path is tracked for freeing")

	already := project_absolute_source("C:/media/clip.mp4", &owned)
	testing.expect(t, already == "C:/media/clip.mp4", "an absolute source is left alone")
	testing.expect(t, len(owned) == 1, "an absolute source allocates nothing")
}

@(test)
test_project_source_resolution :: proc(t: ^testing.T) {
	project := strings.clone("C:/projects/demo/demo.capodin.json")
	defer delete(project)

	relative := project_resolve_source(project, "media/clip.mp4")
	defer delete(relative)
	testing.expectf(t, filepath.is_abs(relative), "relative source resolves to absolute: %s", relative)
	testing.expectf(t, strings.has_suffix(relative, "clip.mp4"), "resolved path keeps the file name: %s", relative)

	absolute := project_resolve_source(project, "D:/media/clip.mp4")
	defer delete(absolute)
	testing.expectf(t, absolute == "D:/media/clip.mp4", "absolute source is kept: %s", absolute)

	fmt.println("model tests ran")
}
