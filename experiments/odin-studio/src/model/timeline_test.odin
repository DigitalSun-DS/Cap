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

@(test)
test_clip_duration_and_speed :: proc(t: ^testing.T) {
	timeline: Timeline
	defer timeline_clear(&timeline)

	source := timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, true)
	_ = timeline_add_clip(&timeline, source, 1, 5, 1)

	expect_near(t, clip_speed(timeline.clips[0]), 1, "default speed")
	expect_near(t, clip_duration(timeline.clips[0]), 4, "clip duration")
	expect_near(t, timeline_duration(&timeline), 4, "timeline duration")

	timeline.clips[0].speed = 2
	expect_near(t, clip_duration(timeline.clips[0]), 2, "double speed duration")

	timeline.clips[0].speed = 0
	expect_near(t, clip_speed(timeline.clips[0]), 1, "zero speed normalizes to 1")

	timeline.clips[0].speed = -4
	expect_near(t, clip_speed(timeline.clips[0]), 1, "negative speed normalizes to 1")

	timeline.clips[0].speed = 1.5
	expect_near(t, clip_duration(timeline.clips[0]), 4.0 / 1.5, "1.5x speed duration")
}

@(test)
test_timeline_at_maps_output_to_source :: proc(t: ^testing.T) {
	timeline: Timeline
	defer timeline_clear(&timeline)

	first := timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, true)
	second := timeline_add_source(&timeline, "b.mp4", 20, 1920, 1080, 30, true)
	_ = timeline_add_clip(&timeline, first, 1, 3, 1)
	_ = timeline_add_clip(&timeline, second, 5, 9, 2)

	expect_near(t, timeline_duration(&timeline), 2 + 2, "total duration")
	expect_near(t, timeline_clip_start(&timeline, 0), 0, "first clip start")
	expect_near(t, timeline_clip_start(&timeline, 1), 2, "second clip start")
	expect_near(t, timeline_clip_end(&timeline, 0), 2, "first clip end")

	index, at := timeline_at(&timeline, 0)
	expect_equal(t, index, 0, "start clip")
	expect_near(t, at, 1, "start source time")

	index, at = timeline_at(&timeline, 1)
	expect_equal(t, index, 0, "mid first clip")
	expect_near(t, at, 2, "mid first source time")

	index, at = timeline_at(&timeline, 2)
	expect_equal(t, index, 1, "clip boundary lands on next clip")
	expect_near(t, at, 5, "boundary source time")

	index, at = timeline_at(&timeline, 3)
	expect_equal(t, index, 1, "mid second clip")
	expect_near(t, at, 7, "second clip 2x source time")

	index, at = timeline_at(&timeline, 99)
	expect_equal(t, index, 1, "past the end clamps to last clip")
	expect_near(t, at, 9, "past the end clamps to source_out")
}

@(test)
test_empty_timeline_lookup :: proc(t: ^testing.T) {
	timeline: Timeline
	defer timeline_clear(&timeline)

	index, at := timeline_at(&timeline, 5)
	expect_equal(t, index, -1, "empty timeline has no clip")
	expect_near(t, at, 0, "empty timeline source time")
	expect_near(t, timeline_duration(&timeline), 0, "empty duration")
	expect_near(t, timeline_clip_end(&timeline, 0), 0, "missing clip end")
}

@(test)
test_split_trim_delete :: proc(t: ^testing.T) {
	timeline: Timeline
	defer timeline_clear(&timeline)

	source := timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, true)
	_ = timeline_add_clip(&timeline, source, 1, 5, 1)

	new_index, split := timeline_split(&timeline, 1.5)
	testing.expect(t, split, "split succeeds")
	expect_equal(t, new_index, 1, "split inserts after the source clip")
	expect_equal(t, len(timeline.clips), 2, "split keeps both halves")
	expect_near(t, timeline.clips[0].source_in, 1, "left half in")
	expect_near(t, timeline.clips[0].source_out, 2.5, "left half out")
	expect_near(t, timeline.clips[1].source_in, 2.5, "right half in")
	expect_near(t, timeline.clips[1].source_out, 5, "right half out")
	expect_near(t, timeline_duration(&timeline), 4, "split preserves duration")

	_, split_at_start := timeline_split(&timeline, 0)
	testing.expect(t, !split_at_start, "split rejects a zero-length left half")

	testing.expect(t, timeline_trim_start(&timeline, 0, 1.5), "trim start")
	expect_near(t, timeline_duration(&timeline), 3.5, "trim start shortens")
	testing.expect(t, !timeline_trim_start(&timeline, 0, 1.5), "same trim is a no-op")

	testing.expect(t, timeline_trim_end(&timeline, 1, 4), "trim end")
	expect_near(t, timeline_duration(&timeline), 2.5, "trim end shortens")

	index, at := timeline_at(&timeline, 1.25)
	expect_equal(t, index, 1, "lookup after trims")
	expect_near(t, at, 2.75, "source time after trims")

	testing.expect(t, timeline_delete(&timeline, 0), "delete first clip")
	expect_equal(t, len(timeline.clips), 1, "delete leaves one clip")
	expect_near(t, timeline.clips[0].source_in, 2.5, "delete keeps the survivor")
	testing.expect(t, !timeline_delete(&timeline, 5), "delete rejects an out-of-range index")
}

@(test)
test_clamp_enforces_minimum_clip :: proc(t: ^testing.T) {
	timeline: Timeline
	defer timeline_clear(&timeline)

	source := timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, true)
	_ = timeline_add_clip(&timeline, source, 4, 4.01, 1)

	timeline_clamp(&timeline)
	expect_near(t, clip_source_span(timeline.clips[0]), MIN_CLIP_SECONDS, "clamp grows a tiny clip")

	timeline.clips[0].source_out = 99
	timeline_clamp(&timeline)
	expect_near(t, timeline.clips[0].source_out, 10, "clamp caps at source duration")

	timeline.clips[0].source = 7
	timeline_clamp(&timeline)
	expect_equal(t, timeline.clips[0].source, 0, "clamp repairs a dangling source index")
}

@(test)
test_project_round_trip :: proc(t: ^testing.T) {
	dir := test_temp_dir()
	defer os2.remove_all(dir)
	defer delete(dir)
	media := test_temp_path(dir, "model-test-media.mp4")
	defer delete(media)
	project := test_temp_path(dir, "model-test.capodin.json")
	defer delete(project)

	if !testing.expect(t, os.write_entire_file(media, []u8{0}), "create placeholder media") {
		return
	}
	defer os.remove(media)
	defer os.remove(project)

	timeline: Timeline
	defer timeline_clear(&timeline)
	source := timeline_add_source(&timeline, media, 10, 1920, 1080, 30, true)
	_ = timeline_add_clip(&timeline, source, 1, 5, 1)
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
	expect_equal(t, len(loaded.sources), 1, "project source count")
	expect_equal(t, len(loaded.clips), 1, "project clip count")
	expect_near(t, timeline_duration(&loaded), 4, "project duration")
	expect_near(t, loaded.sources[0].mic.duration, 2.5, "mic duration")
	expect_near(t, loaded.sources[0].mic.start, -0.25, "mic start")
	expect_near(t, f64(loaded.sources[0].mic.gain), 0.5, "mic gain")
	expect_near(t, loaded.sources[0].system.duration, 1.5, "system duration")
	expect_near(t, loaded.sources[0].system.start, 0.125, "system start")

	loaded.clips[0].speed = 2
	expect_near(t, timeline_duration(&loaded), 2, "speed survives a reload")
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
