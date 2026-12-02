package model

import "core:encoding/json"
import "core:fmt"
import "core:math"
import "core:os"
import "core:os/os2"
import "core:path/filepath"
import "core:strings"
import "core:testing"
import "core:time"

import "../cursor"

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
	source := timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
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
	first := timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	second := timeline_add_source(&timeline, "b.mp4", 20, 1920, 1080, 30, .Present)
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

	source := timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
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
	source := timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	_ = track_add_clip(track, source, 1, 5, 1)

	new_index, split := track_split(track, 1.5)
	testing.expect(t, split, "split succeeds")
	expect_equal(t, new_index, 1, "split inserts after the source clip")
	expect_equal(t, len(track.clips), 2, "split keeps both halves")
	expect_near(t, track.clips[0].source_in, 1, "left half in")
	expect_near(t, track.clips[0].source_out, 2.5, "left half out")
	expect_near(t, track.clips[1].source_in, 2.5, "right half in")
	expect_near(t, track.clips[1].source_out, 5, "right half out")
	expect_near(t, track_duration(track), 4, "split preserves duration")

	_, split_at_start := track_split(track, 0)
	testing.expect(t, !split_at_start, "split rejects a zero-length left half")

	testing.expect(t, track_trim_start(track, timeline.sources[:], 0, 1.5), "trim start")
	expect_near(t, track_duration(track), 3.5, "trim start shortens")
	testing.expect(t, !track_trim_start(track, timeline.sources[:], 0, 1.5), "same trim is a no-op")

	testing.expect(t, track_trim_end(track, timeline.sources[:], 1, 4), "trim end")
	expect_near(t, track_duration(track), 2.5, "trim end shortens")

	index, at := track_at(track, 1.25)
	expect_equal(t, index, 1, "lookup after trims")
	expect_near(t, at, 2.75, "source time after trims")

	testing.expect(t, track_delete(track, 0), "delete first clip")
	expect_equal(t, len(track.clips), 1, "delete leaves one clip")
	expect_near(t, track.clips[0].source_in, 2.5, "delete keeps the survivor")
	testing.expect(t, !track_delete(track, 5), "delete rejects an out-of-range index")
}

@(test)
test_clamp_enforces_minimum_clip :: proc(t: ^testing.T) {
	timeline: Timeline
	defer timeline_clear(&timeline)

	track := new_media_track(&timeline)
	source := timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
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
test_zoom_region_clamp :: proc(t: ^testing.T) {
	timeline: Timeline
	defer timeline_clear(&timeline)
	track := new_media_track(&timeline)
	source := timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	_ = track_add_clip(track, source, 0, 4, 1)

	append(
		&timeline.zoom_regions,
		Zoom_Region{start = 3, end = 4, amount = 1.5, instant = true},
		Zoom_Region{start = -2, end = 20, amount = 9},
		Zoom_Region{start = 1, end = 2, amount = 0},
		Zoom_Region{start = 2, end = 2.05, amount = 2},
	)
	timeline_clamp(&timeline)
	expect_equal(t, len(timeline.zoom_regions), 4, "every region grows to the minimum span")
	region := timeline.zoom_regions[0]
	expect_near(t, region.start, 0, "a negative start clamps to zero")
	expect_near(t, region.end, 4, "an end clamps to the timeline duration")
	expect_near(t, region.amount, MAX_ZOOM_AMOUNT, "an amount clamps to the maximum")
	expect_near(t, timeline.zoom_regions[1].amount, DEFAULT_ZOOM_AMOUNT, "zero uses the default amount")
	expect_near(t, timeline.zoom_regions[2].end, 2 + MIN_ZOOM_SECONDS, "a tiny region grows")
	expect_near(t, timeline.zoom_regions[3].amount, 1.5, "a valid amount is kept")
	expect_near(t, timeline.zoom_regions[1].start, 1, "regions are sorted by start")

	empty: Timeline
	defer timeline_clear(&empty)
	append(&empty.zoom_regions, Zoom_Region{start = 0, end = 1, amount = 2})
	timeline_clamp(&empty)
	expect_equal(t, len(empty.zoom_regions), 0, "an empty timeline drops regions")

	clamped, ok := zoom_region_clamp(Zoom_Region{start = 10, end = 20, amount = 2}, 10)
	testing.expect(t, ok, "a region at the end keeps its minimum span")
	expect_near(t, clamped.start, 10 - MIN_ZOOM_SECONDS, "a late region backs off to its minimum")
	expect_near(t, clamped.end, 10, "a late region stops at the duration")

	_, nan_ok := zoom_region_clamp(Zoom_Region{start = math.nan_f64(), end = 2, amount = 2}, 10)
	testing.expect(t, !nan_ok, "a non-finite region is rejected")
}

@(test)
test_zoom_region_mutations :: proc(t: ^testing.T) {
	timeline: Timeline
	defer timeline_clear(&timeline)
	track := new_media_track(&timeline)
	source := timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	_ = track_add_clip(track, source, 0, 10, 1)

	late, added := timeline_zoom_add(&timeline, Zoom_Region{start = 6, end = 8, amount = 2})
	testing.expect(t, added && late == 0, "the first region lands at zero")
	early, early_ok := timeline_zoom_add(&timeline, Zoom_Region{start = 1, end = 3, amount = 9})
	testing.expect(t, early_ok && early == 0, "an earlier region is inserted first")
	expect_equal(t, len(timeline.zoom_regions), 2, "both regions are kept")
	expect_near(t, timeline.zoom_regions[0].amount, MAX_ZOOM_AMOUNT, "add clamps the amount")
	expect_near(t, timeline.zoom_regions[1].start, 6, "the later region follows the earlier one")

	moved, moved_ok := timeline_zoom_set_span(&timeline, 0, 8.5, 9.5)
	testing.expectf(t, moved_ok && moved == 1, "a span that crosses a neighbour re-sorts (moved %d, ok %v)", moved, moved_ok)
	expect_near(t, timeline.zoom_regions[1].start, 8.5, "the moved region keeps its new start")
	_, reversed_ok := timeline_zoom_set_span(&timeline, 1, 4, 2)
	testing.expect(t, reversed_ok, "a reversed span is repaired")
	expect_near(t, timeline.zoom_regions[0].end, 4 + MIN_ZOOM_SECONDS, "a reversed span keeps the minimum")

	_, bad_span := timeline_zoom_set_span(&timeline, 5, 0, 1)
	testing.expect(t, !bad_span, "an out-of-range span edit fails")

	changed := timeline_zoom_set_amount(&timeline, 0, 1.5)
	testing.expect(t, changed, "a new amount is applied")
	testing.expect(t, !timeline_zoom_set_amount(&timeline, 0, 1.5), "an unchanged amount reports no edit")
	toggled := timeline_zoom_set_instant(&timeline, 0, true)
	testing.expect(t, toggled && timeline.zoom_regions[0].instant, "the instant flag toggles on")
	testing.expect(t, !timeline_zoom_set_instant(&timeline, 0, true), "an unchanged flag reports no edit")

	testing.expect(t, timeline_zoom_remove(&timeline, 0), "a region is removed")
	expect_equal(t, len(timeline.zoom_regions), 1, "remove drops one region")
	testing.expect(t, !timeline_zoom_remove(&timeline, 4), "an out-of-range remove fails")

	empty: Timeline
	defer timeline_clear(&empty)
	_, none := timeline_zoom_add(&empty, Zoom_Region{start = 0, end = 1, amount = 2})
	testing.expect(t, !none, "an empty timeline takes no regions")
}

@(test)
test_zoom_span_edit_keeps_duplicate_identity :: proc(t: ^testing.T) {
	timeline: Timeline
	defer timeline_clear(&timeline)
	track := new_media_track(&timeline)
	source := timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	_ = track_add_clip(track, source, 0, 10, 1)
	append(
		&timeline.zoom_regions,
		Zoom_Region{start = 1, end = 2, amount = 2},
		Zoom_Region{start = 1, end = 2, amount = 2},
	)

	moved, ok := timeline_zoom_set_span(&timeline, 1, 1.5, 2.5)
	testing.expect(t, ok && moved == 1, "the second duplicate keeps its identity")
	expect_near(t, timeline.zoom_regions[0].start, 1, "the untouched duplicate stays put")
	expect_near(t, timeline.zoom_regions[0].end, 2, "the untouched duplicate keeps its span")
	expect_near(t, timeline.zoom_regions[1].start, 1.5, "the edited duplicate moves")
	expect_near(t, timeline.zoom_regions[1].end, 2.5, "the edited duplicate keeps its new span")

	first, first_ok := timeline_zoom_set_span(&timeline, 0, 0.5, 1.4)
	testing.expect(t, first_ok && first == 0, "an earlier duplicate stays first")
	expect_near(t, timeline.zoom_regions[0].start, 0.5, "the earlier duplicate starts first")
	expect_near(t, timeline.zoom_regions[1].start, 1.5, "the later duplicate follows")
}

@(test)
test_copy_preserves_tracks :: proc(t: ^testing.T) {
	timeline: Timeline
	defer timeline_clear(&timeline)
	source := timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	media := new_media_track(&timeline)
	audio := timeline_track(&timeline, timeline_add_track(&timeline, .Audio, "Music"))
	audio.gain = 0.5
	audio.muted = true
	_ = track_add_clip(media, source, 0, 4, 1, "shot")
	_ = track_add_clip(audio, source, 2, 8, 2)
	append(&timeline.zoom_regions, Zoom_Region{start = 0.5, end = 2, amount = 2.5, instant = true})

	copied: Timeline
	defer timeline_clear(&copied)
	timeline_copy(&copied, &timeline)

	expect_equal(t, len(copied.tracks), 2, "both tracks are copied")
	expect_equal(t, len(copied.tracks[0].clips), 1, "media clips are copied")
	expect_equal(t, len(copied.tracks[1].clips), 1, "audio clips are copied")
	expect_equal(t, len(copied.zoom_regions), 1, "zoom regions are copied")
	expect_near(t, copied.zoom_regions[0].amount, 2.5, "zoom amount is copied")
	testing.expect(t, copied.zoom_regions[0].instant, "the instant flag is copied")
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
	source := timeline_add_source(&timeline, media, 10, 1920, 1080, 30, .Present)
	second := timeline_add_source(&timeline, second_media, 8, 1280, 720, 60, .Present)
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
	append(
		&timeline.zoom_regions,
		Zoom_Region{start = 0.5, end = 2.5, amount = 2.25},
		Zoom_Region{start = 3, end = 5, amount = 4, instant = true},
	)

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
	expect_equal(t, len(loaded.zoom_regions), 2, "zoom regions round trip")
	expect_near(t, loaded.zoom_regions[0].start, 0.5, "zoom region start")
	expect_near(t, loaded.zoom_regions[0].end, 2.5, "zoom region end")
	expect_near(t, loaded.zoom_regions[0].amount, 2.25, "zoom region amount")
	expect_near(t, loaded.zoom_regions[1].start, 3, "second zoom region start")
	testing.expect(t, loaded.zoom_regions[1].instant, "zoom instant flag round trips")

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
test_project_loads_v2_tracks :: proc(t: ^testing.T) {
	dir := test_temp_dir()
	defer os2.remove_all(dir)
	defer delete(dir)
	media := test_temp_path(dir, "model-test-v2.mp4")
	defer delete(media)
	project := test_temp_path(dir, "model-test-v2.capodin.json")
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
		`{{"version":2,"name":"v2","sources":[{{"path":"%s","duration":10,"width":1920,"height":1080}}],"tracks":[{{"kind":"media","name":"Video 1","gain":1,"clips":[{{"recordingSegment":0,"timescale":1.0,"start":1.0,"end":5.0}}]}}]}}`,
		escaped,
	)
	defer delete(data)
	if !testing.expect(t, os.write_entire_file(project, transmute([]u8)data), "write v2 project") {
		return
	}

	loaded, name, ok, err := project_load(project)
	defer timeline_clear(&loaded)
	defer delete(name)
	if !testing.expectf(t, ok, "load v2 project: %s", err) {
		return
	}
	testing.expect(t, name == "v2", "the v2 project name is kept")
	expect_equal(t, len(loaded.tracks), 1, "the v2 track loads")
	expect_equal(t, len(loaded.tracks[0].clips), 1, "the v2 clip loads")
	expect_near(t, loaded.tracks[0].clips[0].source_in, 1, "the v2 clip keeps its range")
	expect_equal(t, len(loaded.zoom_regions), 0, "a v2 project has no zoom regions")
}

@(test)
test_project_save_writes_v3_and_omits_empty_regions :: proc(t: ^testing.T) {
	dir := test_temp_dir()
	defer os2.remove_all(dir)
	defer delete(dir)
	media := test_temp_path(dir, "model-test-v3.mp4")
	defer delete(media)
	project := test_temp_path(dir, "model-test-v3.capodin.json")
	defer delete(project)

	if !testing.expect(t, os.write_entire_file(media, []u8{0}), "create placeholder media") {
		return
	}
	defer os.remove(media)
	defer os.remove(project)

	timeline: Timeline
	defer timeline_clear(&timeline)
	source := timeline_add_source(&timeline, media, 10, 1920, 1080, 30, .Present)
	track := new_media_track(&timeline)
	_ = track_add_clip(track, source, 0, 4, 1)

	ok, err := project_save(project, &timeline, "v3")
	if !testing.expectf(t, ok, "save project: %s", err) {
		return
	}
	data, read_ok := os.read_entire_file(project, context.allocator)
	defer delete(data)
	if !testing.expect(t, read_ok, "read the saved project") {
		return
	}
	text := string(data)
	testing.expect(t, strings.contains(text, "\"version\": 3"), "new projects are version 3")
	testing.expect(t, !strings.contains(text, "zoomRegions"), "an empty region list is omitted")
}

@(test)
test_zoom_region_cap :: proc(t: ^testing.T) {
	dir := test_temp_dir()
	defer os2.remove_all(dir)
	defer delete(dir)
	project := test_temp_path(dir, "model-test-cap.capodin.json")
	defer delete(project)

	timeline: Timeline
	defer timeline_clear(&timeline)
	source := timeline_add_source(&timeline, "a.mp4", 20, 1920, 1080, 30, .Present)
	track := new_media_track(&timeline)
	_ = track_add_clip(track, source, 0, 20, 1)
	for index in 0 ..< MAX_ZOOM_REGIONS + 10 {
		start := f64(index) * 0.05
		append(&timeline.zoom_regions, Zoom_Region{start = start, end = start + 0.2, amount = 2})
	}

	ok, err := project_save(project, &timeline, "cap")
	testing.expect(t, !ok, "an over-cap timeline does not save silently")
	testing.expectf(t, strings.contains(err, "zoom regions"), "unexpected error: %s", err)

	timeline_clamp(&timeline)
	expect_equal(t, len(timeline.zoom_regions), MAX_ZOOM_REGIONS, "clamp caps the region list")
	ok, err = project_save(project, &timeline, "cap")
	if !testing.expectf(t, ok, "a capped timeline saves: %s", err) {
		return
	}
	defer os.remove(project)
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
test_project_rejects_audio_only :: proc(t: ^testing.T) {
	dir := test_temp_dir()
	defer os2.remove_all(dir)
	defer delete(dir)
	media := test_temp_path(dir, "model-test-audio-only.mp4")
	defer delete(media)
	project := test_temp_path(dir, "model-test-audio-only.capodin.json")
	defer delete(project)

	if !testing.expect(t, os.write_entire_file(media, []u8{0}), "create placeholder media") {
		return
	}
	escaped, escaped_ok := strings.replace_all(media, "\\", "\\\\")
	defer delete(escaped)
	if !testing.expect(t, escaped_ok, "escape the media path") {
		return
	}
	data := fmt.aprintf(
		`{{"version":2,"name":"audio-only","sources":[{{"path":"%s","duration":10,"width":1920,"height":1080}}],"tracks":[{{"kind":"audio","name":"Music","clips":[{{"recordingSegment":0,"timescale":1.0,"start":0.0,"end":4.0}}],"gain":1}}]}}`,
		escaped,
	)
	defer delete(data)
	if !testing.expect(t, os.write_entire_file(project, transmute([]u8)data), "write audio-only project") {
		return
	}
	_, _, ok, err := project_load(project)
	testing.expect(t, !ok, "a project with no video track is rejected")
	testing.expectf(t, strings.contains(err, "video track"), "unexpected error: %s", err)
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

@(test)
test_timeline_remove_track :: proc(t: ^testing.T) {
	timeline: Timeline
	defer timeline_clear(&timeline)

	source := timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	_ = timeline_add_track(&timeline, .Media)
	_ = timeline_add_track(&timeline, .Media)
	_ = timeline_add_track(&timeline, .Audio, "Music")
	_ = track_add_clip(timeline_track(&timeline, 0), source, 0, 4, 1, "one")
	_ = track_add_clip(timeline_track(&timeline, 1), source, 1, 3, 1, "two")
	_ = track_add_clip(timeline_track(&timeline, 2), source, 2, 8, 1, "three")

	testing.expect(t, !timeline_remove_track(nil, 0), "a nil timeline is rejected")
	testing.expect(t, !timeline_remove_track(&timeline, -1), "a negative index is rejected")
	testing.expect(t, !timeline_remove_track(&timeline, len(timeline.tracks)), "an out-of-range index is rejected")
	expect_equal(t, len(timeline.tracks), 3, "rejected removals keep every track")

	testing.expect(t, timeline_remove_track(&timeline, 1), "an extra media track is removed")
	expect_equal(t, len(timeline.tracks), 2, "removal shrinks the track list")
	expect_equal(t, timeline_clip_count(&timeline), 2, "the removed track clips leave with it")
	testing.expect(t, timeline.tracks[0].name == "Video 1", "the first media track keeps its place")
	testing.expect(t, timeline.tracks[1].kind == .Audio, "later tracks shift down")
	testing.expect(t, timeline.tracks[1].name == "Music", "the shifted track keeps its name")
	testing.expect(t, timeline.tracks[1].clips[0].name == "three", "the shifted track keeps its clip")

	testing.expect(t, timeline_remove_track(&timeline, 1), "an audio track is removed")
	expect_equal(t, len(timeline.tracks), 1, "only the program media track remains")
	testing.expect(t, timeline.tracks[0].kind == .Media, "the remaining track is media")
	expect_near(t, timeline_duration(&timeline), 4, "the remaining track keeps its clip")

	testing.expect(t, !timeline_remove_track(&timeline, 0), "the last media track is kept")
	expect_equal(t, len(timeline.tracks), 1, "the rejected removal leaves the program track")
	expect_near(t, timeline_duration(&timeline), 4, "the rejected removal leaves the clips")
}

@(test)
test_timeline_move_track :: proc(t: ^testing.T) {
	timeline: Timeline
	defer timeline_clear(&timeline)

	source := timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	_ = timeline_add_track(&timeline, .Media, "A")
	_ = timeline_add_track(&timeline, .Media, "B")
	_ = timeline_add_track(&timeline, .Audio, "C")
	_ = track_add_clip(timeline_track(&timeline, 0), source, 0, 2, 1, "a")
	_ = track_add_clip(timeline_track(&timeline, 1), source, 0, 3, 1, "b")
	_ = track_add_clip(timeline_track(&timeline, 2), source, 0, 4, 1, "c")

	testing.expect(t, !timeline_move_track(nil, 0, 1), "a nil timeline is rejected")
	testing.expect(t, !timeline_move_track(&timeline, -1, 0), "a negative source index is rejected")
	testing.expect(t, !timeline_move_track(&timeline, 0, -1), "a negative destination index is rejected")
	testing.expect(t, !timeline_move_track(&timeline, 0, 3), "an out-of-range destination is rejected")
	testing.expect(t, !timeline_move_track(&timeline, 3, 0), "an out-of-range source is rejected")
	testing.expect(t, !timeline_move_track(&timeline, 1, 1), "moving a track onto itself is a no-op")

	testing.expect(t, timeline_move_track(&timeline, 2, 0), "a track moves to the front")
	testing.expect(t, timeline.tracks[0].name == "C", "the moved track is first")
	testing.expect(t, timeline.tracks[1].name == "A", "the others shift right")
	testing.expect(t, timeline.tracks[2].name == "B", "the last track keeps its place")
	testing.expect(t, timeline.tracks[0].clips[0].name == "c", "the moved track keeps its clip")
	expect_near(t, track_duration(&timeline.tracks[0]), 4, "the moved track keeps its duration")

	testing.expect(t, timeline_move_track(&timeline, 0, 2), "a track moves to the back")
	testing.expect(t, timeline.tracks[0].name == "A", "the front track shifts left")
	testing.expect(t, timeline.tracks[1].name == "B", "the middle track keeps its place")
	testing.expect(t, timeline.tracks[2].name == "C", "the moved track is last")
	testing.expect(t, timeline.tracks[0].clips[0].name == "a", "clip ownership follows the front track")
	testing.expect(t, timeline.tracks[2].clips[0].name == "c", "the back track keeps its clip")
}

@(test)
test_track_take_and_insert_clip :: proc(t: ^testing.T) {
	timeline: Timeline
	defer timeline_clear(&timeline)

	source := timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	track := timeline_track(&timeline, timeline_add_track(&timeline, .Media))
	_ = track_add_clip(track, source, 0, 2, 1, "one")
	_ = track_add_clip(track, source, 2, 5, 1, "two")
	_ = track_add_clip(track, source, 5, 9, 1, "three")

	_, missing := track_take_clip(nil, 0)
	testing.expect(t, !missing, "a nil track is rejected")
	_, negative := track_take_clip(track, -1)
	testing.expect(t, !negative, "a negative index is rejected")
	_, past_end := track_take_clip(track, 3)
	testing.expect(t, !past_end, "an out-of-range index is rejected")
	expect_equal(t, len(track.clips), 3, "rejected takes leave the track intact")

	clip, taken := track_take_clip(track, 1)
	testing.expect(t, taken, "a valid take succeeds")
	testing.expect(t, clip.name == "two", "the taken clip keeps its name for the caller")
	expect_near(t, clip_duration(clip), 3, "the taken clip keeps its range")
	expect_equal(t, len(track.clips), 2, "the take shrinks the track")
	testing.expect(t, track.clips[0].name == "one", "earlier clips stay")
	testing.expect(t, track.clips[1].name == "three", "later clips shift left")
	expect_near(t, track_duration(track), 2 + 4, "the take removes its duration")

	expect_equal(t, track_insert_clip(track, 99, clip), 2, "an index past the end clamps to the end")
	expect_equal(t, len(track.clips), 3, "the insert grows the track")
	testing.expect(t, track.clips[2].name == "two", "the inserted clip lands at the end")
	expect_near(t, track_duration(track), 2 + 4 + 3, "the insert restores its duration")

	moved, moved_ok := track_take_clip(track, 2)
	testing.expect(t, moved_ok, "the clip can be taken again")
	expect_equal(t, track_insert_clip(track, -5, moved), 0, "a negative index clamps to the front")
	testing.expect(t, track.clips[0].name == "two", "the clip lands at the front")
	testing.expect(t, track.clips[1].name == "one", "the front clip shifts right")
	testing.expect(t, track.clips[2].name == "three", "the last clip stays")

	expect_equal(t, track_insert_clip(nil, 0, Timeline_Clip{}), -1, "a nil track cannot be inserted into")
}

@(test)
test_track_move_clip :: proc(t: ^testing.T) {
	timeline: Timeline
	defer timeline_clear(&timeline)

	source := timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	track := timeline_track(&timeline, timeline_add_track(&timeline, .Media))
	_ = track_add_clip(track, source, 0, 1, 1, "one")
	_ = track_add_clip(track, source, 1, 3, 1, "two")
	_ = track_add_clip(track, source, 3, 6, 1, "three")
	one_name := raw_data(track.clips[0].name)

	testing.expect(t, !track_move_clip(nil, 0, 1), "a nil track is rejected")
	testing.expect(t, !track_move_clip(track, -1, 0), "a negative source index is rejected")
	testing.expect(t, !track_move_clip(track, 0, -1), "a negative destination index is rejected")
	testing.expect(t, !track_move_clip(track, 0, 3), "an out-of-range destination is rejected")
	testing.expect(t, !track_move_clip(track, 3, 0), "an out-of-range source is rejected")
	testing.expect(t, !track_move_clip(track, 1, 1), "moving a clip onto itself is a no-op")
	expect_near(t, track_duration(track), 6, "rejected moves keep the order")

	testing.expect(t, track_move_clip(track, 0, 2), "a clip moves forward")
	testing.expect(t, track.clips[0].name == "two", "forward move pulls the next clips left")
	testing.expect(t, track.clips[1].name == "three", "forward move keeps the middle clip")
	testing.expect(t, track.clips[2].name == "one", "forward move lands the clip at the end")
	testing.expect(t, raw_data(track.clips[2].name) == one_name, "the moved name is not cloned or freed")
	expect_near(t, track_clip_start(track, 0), 0, "the reordered track starts at zero")
	expect_near(t, track_clip_start(track, 1), 2, "the second clip follows the two second clip")
	expect_near(t, track_clip_start(track, 2), 5, "the moved clip follows the three second clip")
	expect_near(t, track_duration(track), 6, "reordering preserves the duration")

	testing.expect(t, track_move_clip(track, 2, 0), "a clip moves backward")
	testing.expect(t, track.clips[0].name == "one", "backward move lands the clip at the front")
	testing.expect(t, track.clips[1].name == "two", "backward move shifts the others right")
	testing.expect(t, track.clips[2].name == "three", "backward move keeps the last clip")
	testing.expect(t, raw_data(track.clips[0].name) == one_name, "the moved name survives backward too")
	expect_near(t, track_clip_end(track, 0), 1, "the moved clip keeps its own duration")
	expect_near(t, track_clip_end(track, 2), 6, "the track end is unchanged")
}

@(test)
test_timeline_move_clip :: proc(t: ^testing.T) {
	timeline: Timeline
	defer timeline_clear(&timeline)

	source := timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	_ = timeline_add_track(&timeline, .Media, "Top")
	_ = timeline_add_track(&timeline, .Media, "Bottom")
	top := timeline_track(&timeline, 0)
	bottom := timeline_track(&timeline, 1)
	_ = track_add_clip(top, source, 0, 2, 1, "a")
	_ = track_add_clip(top, source, 2, 5, 1, "b")
	_ = track_add_clip(top, source, 5, 9, 1, "c")
	_ = track_add_clip(bottom, source, 0, 1, 1, "z")

	b_name := raw_data(top.clips[1].name)
	testing.expect(t, timeline_move_clip(&timeline, 0, 1, 1, 0), "a clip moves to the front of another track")
	expect_equal(t, len(top.clips), 2, "the source track loses the clip")
	expect_equal(t, len(bottom.clips), 2, "the destination track gains the clip")
	testing.expect(t, bottom.clips[0].name == "b", "the clip lands at the front")
	testing.expect(t, raw_data(bottom.clips[0].name) == b_name, "the moved name is transferred, not cloned")
	testing.expect(t, top.clips[0].name == "a", "the source keeps its earlier clip")
	testing.expect(t, top.clips[1].name == "c", "the source shifts its later clip left")
	testing.expect(t, bottom.clips[1].name == "z", "the destination keeps its earlier clip")

	testing.expect(t, timeline_move_clip(&timeline, 1, 0, 0, 99), "a destination index past the end clamps")
	expect_equal(t, len(top.clips), 3, "the clip returns to the media track")
	testing.expect(t, top.clips[2].name == "b", "the clamped insert lands at the end")
	expect_equal(t, len(bottom.clips), 1, "the destination track loses the clip")
	testing.expect(t, bottom.clips[0].name == "z", "the destination keeps its remaining clip")

	testing.expect(t, timeline_move_clip(&timeline, 0, 1, 1, 0), "a clip can move back down")
	testing.expect(t, timeline_move_clip(&timeline, 0, 1, 1, 1), "a clip can move into the middle")
	expect_equal(t, len(top.clips), 1, "the source track loses two clips")
	expect_equal(t, len(bottom.clips), 3, "the destination track holds three clips")
	testing.expect(t, bottom.clips[0].name == "c", "the middle insert keeps the front clip")
	testing.expect(t, bottom.clips[1].name == "b", "the middle insert lands the clip in the middle")
	testing.expect(t, bottom.clips[2].name == "z", "the middle insert keeps the last clip")
	expect_near(t, track_duration(bottom), 4 + 3 + 1, "the destination duration adds up")

	before_top := len(top.clips)
	before_bottom := len(bottom.clips)
	testing.expect(t, !timeline_move_clip(&timeline, 5, 0, 0, 0), "an invalid source track is rejected")
	testing.expect(t, !timeline_move_clip(&timeline, 0, 0, 5, 0), "an invalid destination track is rejected")
	testing.expect(t, !timeline_move_clip(&timeline, 0, 5, 1, 0), "an invalid source clip is rejected")
	testing.expect(t, !timeline_move_clip(nil, 0, 0, 1, 0), "a nil timeline is rejected")
	expect_equal(t, len(top.clips), before_top, "invalid moves leave the source untouched")
	expect_equal(t, len(bottom.clips), before_bottom, "invalid moves leave the destination untouched")

	testing.expect(t, timeline_move_clip(&timeline, 1, 0, 1, 2), "a same-track move delegates")
	testing.expect(t, bottom.clips[0].name == "b", "the same-track move pulls the next clip left")
	testing.expect(t, bottom.clips[1].name == "z", "the same-track move keeps the middle clip")
	testing.expect(t, bottom.clips[2].name == "c", "the same-track move lands at the final index")
	testing.expect(t, !timeline_move_clip(&timeline, 1, 0, 1, 0), "a same-track move onto itself fails")
	testing.expect(t, !timeline_move_clip(&timeline, 1, 0, 1, 3), "a same-track move out of range fails")
}

@(test)
test_project_cursor_round_trip :: proc(t: ^testing.T) {
	dir := test_temp_dir()
	defer os2.remove_all(dir)
	defer delete(dir)
	media := test_temp_path(dir, "model-test-cursor.mp4")
	defer delete(media)
	project := test_temp_path(dir, "model-test-cursor.capodin.json")
	defer delete(project)

	if !testing.expect(t, os.write_entire_file(media, []u8{0}), "create placeholder media") {
		return
	}
	defer os.remove(media)
	defer os.remove(project)

	timeline: Timeline
	defer timeline_clear(&timeline)
	source := timeline_add_source(&timeline, media, 6, 1920, 1080, 30, .Absent)
	_ = timeline_add_track(&timeline, .Media)
	_ = track_add_clip(timeline_track(&timeline, 0), source, 0, 6, 1)
	append(&timeline.sources[source].cursor.samples, cursor.Sample{time = 0.5, x = 0.25, y = 0.5})
	append(&timeline.sources[source].cursor.samples, cursor.Sample{time = 1.5, x = 0.75, y = 0.25})
	append(&timeline.sources[source].cursor.clicks, cursor.Click{time = 1, button = .Left})

	ok, err := project_save(project, &timeline, "cursor")
	if !testing.expectf(t, ok, "save project: %s", err) {
		return
	}

	loaded, name, loaded_ok, load_err := project_load(project)
	defer timeline_clear(&loaded)
	defer delete(name)
	if !testing.expectf(t, loaded_ok, "load project: %s", load_err) {
		return
	}

	testing.expect_value(t, len(loaded.sources[0].cursor.samples), 2)
	testing.expect_value(t, loaded.sources[0].cursor.samples[1].x, f32(0.75))
	testing.expect_value(t, len(loaded.sources[0].cursor.clicks), 1)
	testing.expect_value(t, loaded.sources[0].cursor.clicks[0].button, cursor.Button.Left)

	copied: Timeline
	defer timeline_clear(&copied)
	timeline_copy(&copied, &loaded)
	testing.expect_value(t, len(copied.sources[0].cursor.samples), 2)
	copied.sources[0].cursor.samples[0].x = 0.9
	testing.expect_value(t, loaded.sources[0].cursor.samples[0].x, f32(0.25))
}

@(test)
test_project_round_trip_after_clip_move :: proc(t: ^testing.T) {
	dir := test_temp_dir()
	defer os2.remove_all(dir)
	defer delete(dir)
	media := test_temp_path(dir, "model-test-move.mp4")
	defer delete(media)
	project := test_temp_path(dir, "model-test-move.capodin.json")
	defer delete(project)

	if !testing.expect(t, os.write_entire_file(media, []u8{0}), "create placeholder media") {
		return
	}
	defer os.remove(media)
	defer os.remove(project)

	timeline: Timeline
	defer timeline_clear(&timeline)
	source := timeline_add_source(&timeline, media, 12, 1920, 1080, 30, .Present)
	_ = timeline_add_track(&timeline, .Media, "Main")
	_ = timeline_add_track(&timeline, .Media, "Overlay")
	main := timeline_track(&timeline, 0)
	overlay := timeline_track(&timeline, 1)
	_ = track_add_clip(main, source, 0, 2, 1, "alpha")
	_ = track_add_clip(main, source, 2, 6, 1, "beta")
	_ = track_add_clip(overlay, source, 6, 9, 1, "gamma")

	testing.expect(t, timeline_move_clip(&timeline, 0, 1, 1, 0), "move a named clip across tracks")

	ok, err := project_save(project, &timeline, "moved")
	if !testing.expectf(t, ok, "save project: %s", err) {
		return
	}

	loaded, name, loaded_ok, load_err := project_load(project)
	defer timeline_clear(&loaded)
	defer delete(name)
	if !testing.expectf(t, loaded_ok, "load project: %s", load_err) {
		return
	}

	testing.expect(t, name == "moved", "the moved project name round trips")
	expect_equal(t, len(loaded.tracks), 2, "both tracks round trip")
	expect_equal(t, len(loaded.tracks[0].clips), 1, "the source track keeps one clip")
	expect_equal(t, len(loaded.tracks[1].clips), 2, "the destination track keeps two clips")
	testing.expect(t, loaded.tracks[0].clips[0].name == "alpha", "the source clip keeps its place")
	testing.expect(t, loaded.tracks[1].clips[0].name == "beta", "the moved clip keeps its new place")
	testing.expect(t, loaded.tracks[1].clips[1].name == "gamma", "the destination clip keeps its place")
	expect_near(t, track_duration(&loaded.tracks[0]), 2, "the source track duration persists")
	expect_near(t, track_duration(&loaded.tracks[1]), 4 + 3, "the destination track duration persists")
	expect_near(t, timeline_duration(&loaded), 7, "the moved order sets the project duration")
}

@(test)
test_timeline_add_source_defaults_to_unknown_audio :: proc(t: ^testing.T) {
	timeline: Timeline
	defer timeline_clear(&timeline)
	source := timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30)
	testing.expect(t, timeline.sources[source].audio_state == .Unknown, "an omitted audio state is unknown")
}

@(test)
test_timeline_copy_preserves_the_audio_state :: proc(t: ^testing.T) {
	timeline: Timeline
	defer timeline_clear(&timeline)
	_ = timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Absent)
	_ = timeline_add_source(&timeline, "b.mp4", 10, 1920, 1080, 30, .Present)

	copied: Timeline
	defer timeline_clear(&copied)
	timeline_copy(&copied, &timeline)
	testing.expect(t, copied.sources[0].audio_state == .Absent, "an absent state survives the copy")
	testing.expect(t, copied.sources[1].audio_state == .Present, "a present state survives the copy")
}

@(test)
test_project_round_trips_the_audio_state :: proc(t: ^testing.T) {
	dir := test_temp_dir()
	defer {
		os2.remove_all(dir)
		delete(dir)
	}
	present_media := test_temp_path(dir, "model-test-audio-present.mp4")
	defer delete(present_media)
	absent_media := test_temp_path(dir, "model-test-audio-absent.mp4")
	defer delete(absent_media)
	project := test_temp_path(dir, "model-test-audio-state.capodin.json")
	defer delete(project)

	if !testing.expect(t, os.write_entire_file(present_media, []u8{0}), "create present media") {
		return
	}
	if !testing.expect(t, os.write_entire_file(absent_media, []u8{0}), "create absent media") {
		return
	}
	defer os.remove(present_media)
	defer os.remove(absent_media)
	defer os.remove(project)

	timeline: Timeline
	defer timeline_clear(&timeline)
	present := timeline_add_source(&timeline, present_media, 4, 1920, 1080, 30, .Present)
	absent := timeline_add_source(&timeline, absent_media, 4, 1920, 1080, 30, .Absent)
	track := new_media_track(&timeline)
	_ = track_add_clip(track, present, 0, 2, 1)
	_ = track_add_clip(track, absent, 0, 2, 1)

	ok, err := project_save(project, &timeline, "audio-state")
	if !testing.expectf(t, ok, "save project: %s", err) {
		return
	}
	data, read_ok := os.read_entire_file(project, context.allocator)
	defer delete(data)
	if !testing.expect(t, read_ok, "read the saved project") {
		return
	}
	text := string(data)
	testing.expect(t, strings.contains(text, "\"hasAudio\": true"), "a present source writes hasAudio for old readers")
	testing.expect(t, strings.contains(text, "\"hasAudio\": false"), "an absent source writes hasAudio false")
	testing.expect(t, strings.contains(text, "\"audioState\": \"present\""), "a present source names its state")
	testing.expect(t, strings.contains(text, "\"audioState\": \"absent\""), "an absent source names its state")

	loaded, name, loaded_ok, load_err := project_load(project)
	defer timeline_clear(&loaded)
	defer delete(name)
	if !testing.expectf(t, loaded_ok, "load project: %s", load_err) {
		return
	}
	testing.expect(t, loaded.sources[0].audio_state == .Present, "the present state round trips")
	testing.expect(t, loaded.sources[1].audio_state == .Absent, "the absent state round trips")
}

@(test)
test_project_loads_legacy_has_audio :: proc(t: ^testing.T) {
	dir := test_temp_dir()
	defer {
		os2.remove_all(dir)
		delete(dir)
	}
	unknown_media := test_temp_path(dir, "model-test-legacy-unknown.mp4")
	defer delete(unknown_media)
	present_media := test_temp_path(dir, "model-test-legacy-present.mp4")
	defer delete(present_media)
	project := test_temp_path(dir, "model-test-legacy-audio.capodin.json")
	defer delete(project)

	if !testing.expect(t, os.write_entire_file(unknown_media, []u8{0}), "create unknown media") {
		return
	}
	if !testing.expect(t, os.write_entire_file(present_media, []u8{0}), "create present media") {
		return
	}
	defer os.remove(unknown_media)
	defer os.remove(present_media)
	defer os.remove(project)

	file := Project_File {
		version = 3,
		name    = "legacy-audio",
		sources = []Project_Source {
			{path = unknown_media, duration = 4, width = 1920, height = 1080, fps = 30, hasAudio = false},
			{path = present_media, duration = 4, width = 1920, height = 1080, fps = 30, hasAudio = true},
		},
		tracks = []Project_Track {
			{
				kind = "media",
				name = "Video 1",
				gain = 1,
				clips = []Project_Clip {
					{recordingSegment = 0, timescale = 1, start = 0, end = 2},
					{recordingSegment = 1, timescale = 1, start = 0, end = 2},
				},
			},
		},
	}
	data, marshal_err := json.marshal(file, json.Marshal_Options{})
	if !testing.expect(t, marshal_err == nil, "marshal the legacy project") {
		return
	}
	defer delete(data)
	if !testing.expect(t, os.write_entire_file(project, data), "write legacy project") {
		return
	}

	loaded, name, ok, err := project_load(project)
	defer timeline_clear(&loaded)
	defer delete(name)
	if !testing.expectf(t, ok, "load legacy project: %s", err) {
		return
	}
	testing.expect(t, loaded.sources[0].audio_state == .Unknown, "hasAudio false leaves the state unknown")
	testing.expect(t, loaded.sources[1].audio_state == .Present, "hasAudio true loads as present")
}

@(test)
test_project_save_omits_unknown_audio_state :: proc(t: ^testing.T) {
	dir := test_temp_dir()
	defer {
		os2.remove_all(dir)
		delete(dir)
	}
	media := test_temp_path(dir, "model-test-audio-unknown.mp4")
	defer delete(media)
	project := test_temp_path(dir, "model-test-audio-unknown.capodin.json")
	defer delete(project)

	if !testing.expect(t, os.write_entire_file(media, []u8{0}), "create unknown media") {
		return
	}
	defer os.remove(media)
	defer os.remove(project)

	timeline: Timeline
	defer timeline_clear(&timeline)
	source := timeline_add_source(&timeline, media, 4, 1920, 1080, 30)
	track := new_media_track(&timeline)
	_ = track_add_clip(track, source, 0, 2, 1)

	ok, err := project_save(project, &timeline, "unknown-audio")
	if !testing.expectf(t, ok, "save project: %s", err) {
		return
	}
	data, read_ok := os.read_entire_file(project, context.allocator)
	defer delete(data)
	if !testing.expect(t, read_ok, "read the saved project") {
		return
	}
	text := string(data)
	testing.expect(t, strings.contains(text, "\"hasAudio\": false"), "an unknown state writes hasAudio false")
	testing.expect(t, !strings.contains(text, "audioState"), "an unknown state omits audioState")

	loaded, name, loaded_ok, load_err := project_load(project)
	defer timeline_clear(&loaded)
	defer delete(name)
	if !testing.expectf(t, loaded_ok, "load project: %s", load_err) {
		return
	}
	testing.expect(t, loaded.sources[0].audio_state == .Unknown, "an omitted audioState loads as unknown")
}

@(test)
test_audio_state_from_project_falls_back_on_unrecognized_names :: proc(t: ^testing.T) {
	testing.expect(t, audio_state_from_project(false, "bogus") == .Unknown, "an unrecognized name with no audio is unknown")
	testing.expect(t, audio_state_from_project(true, "bogus") == .Present, "an unrecognized name with audio is present")
	testing.expect(t, audio_state_from_project(false, "") == .Unknown, "an empty name with no audio is unknown")
	testing.expect(t, audio_state_from_project(true, "") == .Present, "an empty name with audio is present")
	testing.expect(t, audio_state_from_project(false, "present") == .Present, "a present name wins over hasAudio")
	testing.expect(t, audio_state_from_project(true, "absent") == .Absent, "an absent name wins over hasAudio")
}

@(test)
test_copying_a_timeline_into_itself_keeps_it :: proc(t: ^testing.T) {
	timeline: Timeline
	defer timeline_clear(&timeline)
	source := timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Absent)
	_ = timeline_add_track(&timeline, .Media, "Main")
	_ = track_add_clip(timeline_track(&timeline, 0), source, 0, 4, 1, "alpha")

	timeline_copy(&timeline, &timeline)

	expect_equal(t, len(timeline.sources), 1, "a self copy keeps the sources")
	expect_equal(t, len(timeline.tracks), 1, "a self copy keeps the tracks")
	expect_equal(t, len(timeline.tracks[0].clips), 1, "a self copy keeps the clips")
	testing.expect(t, timeline.sources[0].path == "a.mp4", "the source path survives")
	testing.expect(t, timeline.tracks[0].clips[0].name == "alpha", "the clip name survives")
}
