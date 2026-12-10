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
import "../effect"

expect_near :: proc(t: ^testing.T, actual, expected: f64, label: string) {
	testing.expectf(t, abs(actual - expected) < 1e-9, "%s: got %v, want %v", label, actual, expected)
}

expect_equal :: proc(t: ^testing.T, actual, expected: int, label: string) {
	testing.expectf(t, actual == expected, "%s: got %d, want %d", label, actual, expected)
}

expect_zoom_regions_valid :: proc(t: ^testing.T, timeline: ^Timeline, label: string) {
	for region, index in timeline.zoom_regions {
		testing.expectf(
			t,
			region.end - region.start >= MIN_ZOOM_SECONDS - 1e-9,
			"%s: region %d keeps the minimum span",
			label,
			index,
		)
		if index > 0 {
			testing.expectf(
				t,
				region.start >= timeline.zoom_regions[index - 1].end - 1e-9,
				"%s: region %d starts after region %d ends",
				label,
				index,
				index - 1,
			)
		}
	}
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
		Zoom_Region{start = -2, end = 0.5, amount = 9},
		Zoom_Region{start = 1, end = 2, amount = 0},
		Zoom_Region{start = 2.05, end = 2.1, amount = 2},
	)
	timeline_clamp(&timeline)
	expect_equal(t, len(timeline.zoom_regions), 4, "every region grows to the minimum span")
	region := timeline.zoom_regions[0]
	expect_near(t, region.start, 0, "a negative start clamps to zero")
	expect_near(t, region.end, 0.5, "an end stays inside the timeline")
	expect_near(t, region.amount, MAX_ZOOM_AMOUNT, "an amount clamps to the maximum")
	expect_near(t, timeline.zoom_regions[1].amount, DEFAULT_ZOOM_AMOUNT, "zero uses the default amount")
	expect_near(t, timeline.zoom_regions[2].end, 2.05 + MIN_ZOOM_SECONDS, "a tiny region grows")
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
test_zoom_add_avoids_overlap :: proc(t: ^testing.T) {
	timeline: Timeline
	defer timeline_clear(&timeline)
	track := new_media_track(&timeline)
	source := timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	_ = track_add_clip(track, source, 0, 10, 1)

	first, first_ok := timeline_zoom_add(&timeline, Zoom_Region{start = 2, end = 4, amount = 2})
	testing.expect(t, first_ok && first == 0, "the first region lands at zero")
	inside, inside_ok := timeline_zoom_add(&timeline, Zoom_Region{start = 3, end = 5, amount = 2})
	testing.expect(t, inside_ok && inside == 0, "a region starting inside a neighbour lands in the gap before it")
	expect_equal(t, len(timeline.zoom_regions), 2, "both regions are kept")
	expect_zoom_regions_valid(t, &timeline, "add inside")

	after, after_ok := timeline_zoom_add(&timeline, Zoom_Region{start = 4.5, end = 6, amount = 2})
	testing.expect(t, after_ok && after == 2, "a region after the neighbour lands after it")
	expect_zoom_regions_valid(t, &timeline, "add after")
}

@(test)
test_zoom_span_stays_between_neighbours :: proc(t: ^testing.T) {
	timeline: Timeline
	defer timeline_clear(&timeline)
	track := new_media_track(&timeline)
	source := timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	_ = track_add_clip(track, source, 0, 10, 1)
	append(
		&timeline.zoom_regions,
		Zoom_Region{start = 1, end = 3, amount = 2},
		Zoom_Region{start = 5, end = 7, amount = 2},
	)

	_, dragged := timeline_zoom_set_span(&timeline, 0, 2, 6)
	testing.expect(t, dragged, "dragging one edge into a neighbour is accepted")
	expect_near(t, timeline.zoom_regions[0].end, 5, "the end stops at the neighbour")
	expect_zoom_regions_valid(t, &timeline, "drag into neighbour")

	moved, inside := timeline_zoom_set_span(&timeline, 0, 5.2, 5.6)
	testing.expect(t, inside && moved == 0, "a span fully inside a neighbour lands in the free gap")
	expect_near(
		t,
		timeline.zoom_regions[moved].end,
		5,
		"the repaired span stops at the neighbour",
	)
	expect_zoom_regions_valid(t, &timeline, "span inside neighbour")
}

@(test)
test_zoom_invariant_survives_edits :: proc(t: ^testing.T) {
	timeline: Timeline
	defer timeline_clear(&timeline)
	track := new_media_track(&timeline)
	source := timeline_add_source(&timeline, "a.mp4", 30, 1920, 1080, 30, .Present)
	_ = track_add_clip(track, source, 0, 30, 1)

	seed := u64(7)
	for step in 0 ..< 60 {
		seed = seed * 6364136223846793005 + 1442695040888963407
		start := f64((seed >> 33) % 300) / 10
		span := 0.2 + f64((seed >> 20) % 20) / 10
		if step % 3 == 0 || len(timeline.zoom_regions) == 0 {
			_, _ = timeline_zoom_add(
				&timeline,
				Zoom_Region{start = start, end = start + span, amount = 2},
			)
		} else {
			index := int((seed >> 12) % u64(len(timeline.zoom_regions)))
			_, _ = timeline_zoom_set_span(&timeline, index, start, start + span)
		}
		expect_zoom_regions_valid(t, &timeline, "edit sequence")
	}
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
	media_track.clips[0].effect = effect.grade_ref({exposure = 0.5, contrast = 1.25, saturation = 0.75})
	media_track.clips[0].transition = effect.crossfade_ref({duration = 0.75})
	media_track.clips[0].camera = effect.camera_ref({zoom_start = 1.5, zoom_end = 2.5, centre_x = 0.25, centre_y = 0.75})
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
	expect_equal(t, loaded.sources[0].width, 1920, "first source width round trips")
	expect_equal(t, loaded.sources[0].height, 1080, "first source height round trips")
	expect_equal(t, loaded.sources[1].width, 1280, "second source width round trips")
	expect_equal(t, loaded.sources[1].height, 720, "second source height round trips")
	expect_equal(t, len(loaded.tracks), 4, "project track count")
	expect_equal(t, len(loaded.tracks[0].clips), 2, "first media track clips")
	testing.expect(t, loaded.tracks[0].clips[0].name == "main", "clip name round trips")
	testing.expect(t, loaded.tracks[0].clips[0].effect.id == .Grade, "the clip effect id round trips")
	testing.expect(t, loaded.tracks[0].clips[0].effect.version == effect.GRADE_VERSION, "the clip effect version round trips")
	testing.expect(t, loaded.tracks[0].clips[0].effect.params == effect.grade_ref({exposure = 0.5, contrast = 1.25, saturation = 0.75}).params, "the clip effect params round trip")
	testing.expect(t, loaded.tracks[0].clips[1].effect.id == .None, "a clip without an effect loads as none")
	testing.expect(t, loaded.tracks[0].clips[0].transition.id == .Crossfade, "the clip transition id round trips")
	testing.expect(t, loaded.tracks[0].clips[0].transition.params == effect.crossfade_ref({duration = 0.75}).params, "the clip transition params round trip")
	testing.expect(t, loaded.tracks[0].clips[0].camera.id == .Camera, "the clip camera id round trips")
	testing.expect(t, loaded.tracks[0].clips[0].camera.params == effect.camera_ref({zoom_start = 1.5, zoom_end = 2.5, centre_x = 0.25, centre_y = 0.75}).params, "the clip camera params round trip")
	testing.expect(
		t,
		loaded.tracks[0].clips[1].transition.id == .None && loaded.tracks[0].clips[1].camera.id == .None,
		"a clip without a transition or camera loads them inactive",
	)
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
test_project_save_writes_v5_and_omits_empty_lists :: proc(t: ^testing.T) {
	dir := test_temp_dir()
	defer os2.remove_all(dir)
	defer delete(dir)
	media := test_temp_path(dir, "model-test-v4.mp4")
	defer delete(media)
	project := test_temp_path(dir, "model-test-v4.capodin.json")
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

	ok, err := project_save(project, &timeline, "v4")
	if !testing.expectf(t, ok, "save project: %s", err) {
		return
	}
	data, read_ok := os.read_entire_file(project, context.allocator)
	defer delete(data)
	if !testing.expect(t, read_ok, "read the saved project") {
		return
	}
	text := string(data)
	testing.expect(t, strings.contains(text, "\"version\": 5"), "new projects are version 5")
	testing.expect(t, !strings.contains(text, "zoomRegions"), "an empty region list is omitted")
	testing.expect(t, !strings.contains(text, "effects"), "a clip without an effect omits effects")
	testing.expect(t, !strings.contains(text, "transition"), "a clip without a transition omits it")
	testing.expect(t, !strings.contains(text, "camera"), "a clip without a camera omits it")
}

@(test)
test_project_loads_v3_without_effects :: proc(t: ^testing.T) {
	dir := test_temp_dir()
	defer os2.remove_all(dir)
	defer delete(dir)
	media := test_temp_path(dir, "model-test-v3-effects.mp4")
	defer delete(media)
	project := test_temp_path(dir, "model-test-v3-effects.capodin.json")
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
		`{{"version":3,"name":"v3","sources":[{{"path":"%s","duration":10,"width":1920,"height":1080}}],"tracks":[{{"kind":"media","name":"Video 1","gain":1,"clips":[{{"recordingSegment":0,"timescale":1.0,"start":0.0,"end":4.0}}]}}]}}`,
		escaped,
	)
	defer delete(data)
	if !testing.expect(t, os.write_entire_file(project, transmute([]u8)data), "write v3 project") {
		return
	}

	loaded, name, ok, err := project_load(project)
	defer timeline_clear(&loaded)
	defer delete(name)
	if !testing.expectf(t, ok, "load v3 project: %s", err) {
		return
	}
	testing.expect(t, name == "v3", "the v3 project name is kept")
	testing.expect(t, loaded.tracks[0].clips[0].effect.id == .None, "a v3 clip has no effect")
}

@(test)
test_project_loads_v4_without_transition_or_camera :: proc(t: ^testing.T) {
	dir := test_temp_dir()
	defer os2.remove_all(dir)
	defer delete(dir)
	media := test_temp_path(dir, "model-test-v4-load.mp4")
	defer delete(media)
	project := test_temp_path(dir, "model-test-v4-load.capodin.json")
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
		`{{"version":4,"name":"v4","sources":[{{"path":"%s","duration":10,"width":1920,"height":1080}}],"tracks":[{{"kind":"media","name":"Video 1","gain":1,"clips":[{{"recordingSegment":0,"timescale":1.0,"start":0.0,"end":4.0,"effects":[{{"id":"grade","version":1,"params":[0,1,1,0]}}]}}]}}]}}`,
		escaped,
	)
	defer delete(data)
	if !testing.expect(t, os.write_entire_file(project, transmute([]u8)data), "write v4 project") {
		return
	}

	loaded, name, ok, err := project_load(project)
	defer timeline_clear(&loaded)
	defer delete(name)
	if !testing.expectf(t, ok, "load v4 project: %s", err) {
		return
	}
	testing.expect(t, name == "v4", "the v4 project name is kept")
	testing.expect(t, loaded.tracks[0].clips[0].effect.id == .Grade, "the v4 clip effect loads")
	testing.expect(t, loaded.tracks[0].clips[0].transition.id == .None, "a missing transition is inactive")
	testing.expect(t, loaded.tracks[0].clips[0].camera.id == .None, "a missing camera is inactive")
}

@(test)
test_project_rejects_bad_effects :: proc(t: ^testing.T) {
	dir := test_temp_dir()
	defer os2.remove_all(dir)
	defer delete(dir)
	media := test_temp_path(dir, "model-test-bad-effect.mp4")
	defer delete(media)

	if !testing.expect(t, os.write_entire_file(media, []u8{0}), "create placeholder media") {
		return
	}
	defer os.remove(media)

	escaped, escaped_ok := strings.replace_all(media, "\\", "\\\\")
	defer delete(escaped)
	if !testing.expect(t, escaped_ok, "escape the media path") {
		return
	}

	cases := [?]struct {
		effects: string,
		label:   string,
		want:    string,
	} {
		{`[{"id":"missing","version":1,"params":[]}]`, "unknown name", "unknown effect"},
		{`[{"id":"grade","version":99,"params":[]}]`, "unsupported version", "unsupported effect"},
		{`[{"id":"grade","version":1,"params":[]},{"id":"grade","version":1,"params":[]}]`, "multiple effects", "more than one effect"},
		{`[{"id":"crossfade","version":1,"params":[]}]`, "a crossfade in the grade slot", "unsupported effect"},
	}
	for item, index in cases {
		project_name := fmt.aprintf("model-test-bad-effect-%d.capodin.json", index)
		project := test_temp_path(dir, project_name)
		delete(project_name)
		defer delete(project)
		defer os.remove(project)
		data := fmt.aprintf(
			`{{"version":4,"name":"bad","sources":[{{"path":"%s","duration":10,"width":1920,"height":1080}}],"tracks":[{{"kind":"media","name":"Video 1","gain":1,"clips":[{{"recordingSegment":0,"timescale":1.0,"start":0.0,"end":4.0,"effects":%s}}]}}]}}`,
			escaped,
			item.effects,
		)
		defer delete(data)
		if !testing.expect(t, os.write_entire_file(project, transmute([]u8)data), "write project") {
			continue
		}
		_, _, ok, err := project_load(project)
		testing.expectf(t, !ok, "%s is rejected", item.label)
		testing.expectf(t, strings.contains(err, item.want), "%s: unexpected error %s", item.label, err)
	}
}

@(test)
test_project_rejects_bad_transition_and_camera :: proc(t: ^testing.T) {
	dir := test_temp_dir()
	defer os2.remove_all(dir)
	defer delete(dir)
	media := test_temp_path(dir, "model-test-bad-slot.mp4")
	defer delete(media)

	if !testing.expect(t, os.write_entire_file(media, []u8{0}), "create placeholder media") {
		return
	}
	defer os.remove(media)

	escaped, escaped_ok := strings.replace_all(media, "\\", "\\\\")
	defer delete(escaped)
	if !testing.expect(t, escaped_ok, "escape the media path") {
		return
	}

	cases := [?]struct {
		field: string,
		label: string,
		want:  string,
	} {
		{`"transition":{"id":"missing","version":1,"params":[]}`, "unknown transition", "unknown effect"},
		{`"transition":{"id":"crossfade","version":99,"params":[]}`, "unsupported transition", "unsupported effect"},
		{`"transition":{"id":"crossfade","version":1,"params":[0,0,0,0,0]}`, "too many transition params", "more than"},
		{`"transition":{"id":"grade","version":1,"params":[]}`, "wrong transition kind", "unsupported effect"},
		{`"camera":{"id":"missing","version":1,"params":[]}`, "unknown camera", "unknown effect"},
		{`"camera":{"id":"camera","version":99,"params":[]}`, "unsupported camera", "unsupported effect"},
		{`"camera":{"id":"crossfade","version":1,"params":[]}`, "wrong camera kind", "unsupported effect"},
	}
	for item, index in cases {
		project_name := fmt.aprintf("model-test-bad-slot-%d.capodin.json", index)
		project := test_temp_path(dir, project_name)
		delete(project_name)
		defer delete(project)
		defer os.remove(project)
		data := fmt.aprintf(
			`{{"version":5,"name":"bad","sources":[{{"path":"%s","duration":10,"width":1920,"height":1080}}],"tracks":[{{"kind":"media","name":"Video 1","gain":1,"clips":[{{"recordingSegment":0,"timescale":1.0,"start":0.0,"end":4.0,%s}}]}}]}}`,
			escaped,
			item.field,
		)
		defer delete(data)
		if !testing.expect(t, os.write_entire_file(project, transmute([]u8)data), "write project") {
			continue
		}
		_, _, ok, err := project_load(project)
		testing.expectf(t, !ok, "%s is rejected", item.label)
		testing.expectf(t, strings.contains(err, item.want), "%s: unexpected error %s", item.label, err)
	}
}

@(test)
test_project_normalizes_transition_and_camera_on_load :: proc(t: ^testing.T) {
	dir := test_temp_dir()
	defer os2.remove_all(dir)
	defer delete(dir)
	media := test_temp_path(dir, "model-test-slot-normalize.mp4")
	defer delete(media)
	project := test_temp_path(dir, "model-test-slot-normalize.capodin.json")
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
		`{{"version":5,"name":"norm","sources":[{{"path":"%s","duration":10,"width":1920,"height":1080}}],"tracks":[{{"kind":"media","name":"Video 1","gain":1,"clips":[{{"recordingSegment":0,"timescale":1.0,"start":0.0,"end":4.0,"transition":{{"id":"crossfade","version":1,"params":[0]}},"camera":{{"id":"camera","version":1,"params":[0,100,-1,2]}}}}]}}]}}`,
		escaped,
	)
	defer delete(data)
	if !testing.expect(t, os.write_entire_file(project, transmute([]u8)data), "write project") {
		return
	}

	loaded, name, ok, err := project_load(project)
	defer timeline_clear(&loaded)
	defer delete(name)
	if !testing.expectf(t, ok, "load normalized project: %s", err) {
		return
	}
	clip := loaded.tracks[0].clips[0]
	testing.expect(t, clip.transition.params[effect.CROSSFADE_DURATION_PARAM] == effect.CROSSFADE_DURATION_MIN, "a zero transition duration clamps to the minimum")
	testing.expect(t, clip.camera.params[effect.CAMERA_ZOOM_START_PARAM] == effect.CAMERA_ZOOM_MIN, "camera zoom clamps to the minimum")
	testing.expect(t, clip.camera.params[effect.CAMERA_ZOOM_END_PARAM] == effect.CAMERA_ZOOM_MAX, "camera zoom clamps to the maximum")
	testing.expect(t, clip.camera.params[effect.CAMERA_CENTRE_X_PARAM] == effect.CAMERA_CENTRE_MIN, "camera centre clamps low")
	testing.expect(t, clip.camera.params[effect.CAMERA_CENTRE_Y_PARAM] == effect.CAMERA_CENTRE_MAX, "camera centre clamps high")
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
	source := timeline_add_source(&timeline, "a.mp4", 60, 1920, 1080, 30, .Present)
	track := new_media_track(&timeline)
	_ = track_add_clip(track, source, 0, 60, 1)
	for index in 0 ..< MAX_ZOOM_REGIONS + 10 {
		start := f64(index) * 0.2
		append(&timeline.zoom_regions, Zoom_Region{start = start, end = start + 0.1, amount = 2})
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

	data := fmt.aprintf(
		`{{"version":%d,"name":"future","sources":[{{"path":"a.mp4","duration":1}}],"clips":[]}}`,
		PROJECT_VERSION + 1,
	)
	defer delete(data)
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
test_timeline_copy_preserves_the_proxy :: proc(t: ^testing.T) {
	timeline: Timeline
	defer timeline_clear(&timeline)
	source := timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	timeline.sources[source].proxy_path = strings.clone("a.mp4.proxy.mp4")
	timeline.sources[source].proxy_w = 1920
	timeline.sources[source].proxy_h = 1080
	empty_source := timeline_add_source(&timeline, "b.mp4", 10, 320, 180, 30, .Present)

	copied: Timeline
	defer timeline_clear(&copied)
	stale := timeline_add_source(&copied, "stale.mp4", 10, 320, 180, 30, .Present)
	copied.sources[stale].proxy_path = strings.clone("stale.mp4.proxy.mp4")
	copied.sources[stale].proxy_w = 320
	timeline_copy(&copied, &timeline)

	testing.expect(t, copied.sources[source].proxy_path == "a.mp4.proxy.mp4", "a ready proxy path survives the copy")
	expect_equal(t, copied.sources[source].proxy_w, 1920, "the proxy width survives the copy")
	expect_equal(t, copied.sources[source].proxy_h, 1080, "the proxy height survives the copy")
	testing.expect(
		t,
		raw_data(copied.sources[source].proxy_path) != raw_data(timeline.sources[source].proxy_path),
		"proxy paths are deep copied",
	)
	testing.expect(t, copied.sources[empty_source].proxy_path == "", "an absent proxy stays absent")
	expect_equal(t, copied.sources[empty_source].proxy_w, 0, "an absent proxy width stays zero")
	expect_equal(t, copied.sources[empty_source].proxy_h, 0, "an absent proxy height stays zero")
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

find_problem :: proc(problems: []Timeline_Error, code: Error_Code) -> (Timeline_Error, bool) {
	for problem in problems {
		if problem.code == code {
			return problem, true
		}
	}
	return {}, false
}

expect_no_problems :: proc(t: ^testing.T, timeline: ^Timeline, label: string) {
	problems := timeline_validate(timeline)
	defer delete(problems)
	testing.expectf(t, len(problems) == 0, "%s: %d problems", label, len(problems))
}

expect_problem :: proc(
	t: ^testing.T,
	timeline: ^Timeline,
	code: Error_Code,
	label: string,
) -> Timeline_Error {
	problems := timeline_validate(timeline)
	defer delete(problems)
	problem, found := find_problem(problems[:], code)
	testing.expectf(t, found, "%s: expected %v, got %d problems", label, code, len(problems))
	return problem
}

write_project_file :: proc(t: ^testing.T, path: string, file: Project_File) -> bool {
	data, marshal_err := json.marshal(file, json.Marshal_Options{})
	if !testing.expect(t, marshal_err == nil, "marshal project") {
		return false
	}
	defer delete(data)
	return testing.expect(t, os.write_entire_file(path, data), "write project")
}

@(test)
test_timeline_validate_accepts_a_valid_document :: proc(t: ^testing.T) {
	timeline: Timeline
	defer timeline_clear(&timeline)
	source := timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	media := timeline_track(&timeline, timeline_add_track(&timeline, .Media))
	audio := timeline_track(&timeline, timeline_add_track(&timeline, .Audio))
	_ = track_add_clip(media, source, 0, 4, 1)
	_ = track_add_clip(audio, source, 1, 3, 1)
	audio.gain = 0.8
	append(
		&timeline.zoom_regions,
		Zoom_Region{start = 3, end = 4, amount = 1.5},
		Zoom_Region{start = 1, end = 2, amount = 2},
		Zoom_Region{start = 1.5, end = 2.5, amount = 3},
	)

	expect_no_problems(t, &timeline, "a valid two-track document with unsorted overlapping zoom regions")
}

@(test)
test_timeline_validate_nil_is_one_problem :: proc(t: ^testing.T) {
	problems := timeline_validate(nil)
	defer delete(problems)
	expect_equal(t, len(problems), 1, "a nil timeline is one problem")
	testing.expect(t, problems[0].code == .No_Media_Track, "a nil timeline has no video track")
}

@(test)
test_timeline_validate_sources :: proc(t: ^testing.T) {
	timeline: Timeline
	defer timeline_clear(&timeline)
	source := timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	track := timeline_track(&timeline, timeline_add_track(&timeline, .Media))
	_ = track_add_clip(track, source, 0, 4, 1)

	expect_no_problems(t, &timeline, "a valid source")

	delete(timeline.sources[0].path)
	timeline.sources[0].path = ""
	problem := expect_problem(t, &timeline, .Source_Path, "an empty source path")
	expect_equal(t, problem.item, 0, "the source path problem names the source")
	timeline.sources[0].path = strings.clone("a.mp4")

	timeline.sources[0].duration = math.nan_f64()
	problem = expect_problem(t, &timeline, .Source_Info, "a NaN source duration")
	expect_equal(t, problem.item, 0, "the source info problem names the source")
	timeline.sources[0].duration = -1
	_ = expect_problem(t, &timeline, .Source_Info, "a negative source duration")

	timeline.sources[0].duration = 10
	timeline.sources[0].width = -1
	_ = expect_problem(t, &timeline, .Source_Info, "a negative source width")
	timeline.sources[0].width = 1920
	timeline.sources[0].height = -1
	_ = expect_problem(t, &timeline, .Source_Info, "a negative source height")
	timeline.sources[0].height = 1080
	timeline.sources[0].fps = -1
	_ = expect_problem(t, &timeline, .Source_Info, "a negative source fps")

	timeline.sources[0].fps = 30
	timeline.sources[0].duration = 0
	expect_no_problems(t, &timeline, "an unprobed source duration of zero is allowed")
}

@(test)
test_timeline_validate_requires_a_media_track_and_clips :: proc(t: ^testing.T) {
	audio_only: Timeline
	defer timeline_clear(&audio_only)
	source := timeline_add_source(&audio_only, "a.mp4", 10, 1920, 1080, 30, .Present)
	audio := timeline_track(&audio_only, timeline_add_track(&audio_only, .Audio))
	_ = track_add_clip(audio, source, 0, 4, 1)

	problems := timeline_validate(&audio_only)
	defer delete(problems)
	_, no_media := find_problem(problems[:], .No_Media_Track)
	testing.expect(t, no_media, "an audio-only timeline has no video track")
	_, no_clips := find_problem(problems[:], .No_Clips)
	testing.expect(t, !no_clips, "an audio clip satisfies the total clip count")
	expect_equal(t, len(problems), 1, "the audio-only timeline has one structural problem")

	empty_media: Timeline
	defer timeline_clear(&empty_media)
	source = timeline_add_source(&empty_media, "a.mp4", 10, 1920, 1080, 30, .Present)
	_ = timeline_add_track(&empty_media, .Media)
	audio = timeline_track(&empty_media, timeline_add_track(&empty_media, .Audio))
	_ = track_add_clip(audio, source, 0, 4, 1)
	expect_no_problems(t, &empty_media, "an empty media track with an audio clip is valid")

	empty: Timeline
	defer timeline_clear(&empty)
	_ = timeline_add_track(&empty, .Media)
	_ = expect_problem(t, &empty, .No_Clips, "a timeline with no clips at all")
}

@(test)
test_timeline_validate_media_track_limit :: proc(t: ^testing.T) {
	timeline: Timeline
	defer timeline_clear(&timeline)
	source := timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	for _ in 0 ..< MAX_MEDIA_TRACKS + 1 {
		_ = timeline_add_track(&timeline, .Media)
	}
	_ = track_add_clip(timeline_track(&timeline, 0), source, 0, 4, 1)

	_ = expect_problem(t, &timeline, .Media_Track_Limit, "more media tracks than the limit")
}

@(test)
test_timeline_validate_audio_track_limit :: proc(t: ^testing.T) {
	timeline: Timeline
	defer timeline_clear(&timeline)
	source := timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	_ = timeline_add_track(&timeline, .Media)
	_ = track_add_clip(timeline_track(&timeline, 0), source, 0, 4, 1)
	for _ in 0 ..< MAX_AUDIO_TRACKS + 1 {
		_ = timeline_add_track(&timeline, .Audio)
	}

	_ = expect_problem(t, &timeline, .Audio_Track_Limit, "more audio tracks than the limit")
}

@(test)
test_timeline_validate_clips :: proc(t: ^testing.T) {
	timeline: Timeline
	defer timeline_clear(&timeline)
	source := timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	track := timeline_track(&timeline, timeline_add_track(&timeline, .Media))
	_ = track_add_clip(track, source, 0, 4, 1)

	track.clips[0].source = 5
	problem := expect_problem(t, &timeline, .Clip_Source, "a dangling source index")
	expect_equal(t, problem.track, 0, "the source problem names the track")
	expect_equal(t, problem.item, 0, "the source problem names the clip")

	track.clips[0].source = source
	track.clips[0].source_in = 2
	track.clips[0].source_out = 2
	_ = expect_problem(t, &timeline, .Clip_Range, "a zero-length source span")

	track.clips[0].source_in = 3
	track.clips[0].source_out = 2
	_ = expect_problem(t, &timeline, .Clip_Range, "an inverted source span")

	track.clips[0].source_in = 0
	track.clips[0].source_out = 11
	_ = expect_problem(t, &timeline, .Clip_Range, "a source span past the known duration")

	track.clips[0].source_out = 4
	track.clips[0].source_in = math.nan_f64()
	_ = expect_problem(t, &timeline, .Clip_Range, "a NaN source in")

	track.clips[0].source_in = 0
	track.clips[0].speed = math.nan_f64()
	_ = expect_problem(t, &timeline, .Clip_Speed, "a NaN clip speed")
	track.clips[0].speed = 0
	_ = expect_problem(t, &timeline, .Clip_Speed, "a zero clip speed")
	track.clips[0].speed = -1
	_ = expect_problem(t, &timeline, .Clip_Speed, "a negative clip speed")
	track.clips[0].speed = 0.005
	_ = expect_problem(t, &timeline, .Clip_Speed, "a clip speed below the normalizer threshold")

	track.clips[0].speed = 1
	track.clips[0].transition = {id = .Crossfade, version = effect.CROSSFADE_VERSION + 1}
	_ = expect_problem(t, &timeline, .Clip_Effect, "an unsupported transition version")
	track.clips[0].transition = effect.grade_ref({})
	_ = expect_problem(t, &timeline, .Clip_Effect, "a grade in the transition slot")
	track.clips[0].transition = effect.crossfade_ref({})
	track.clips[0].camera = effect.crossfade_ref({})
	_ = expect_problem(t, &timeline, .Clip_Effect, "a crossfade in the camera slot")
	track.clips[0].camera = effect.camera_ref({})
	expect_no_problems(t, &timeline, "a valid clip")
}

@(test)
test_timeline_validate_audio_gain :: proc(t: ^testing.T) {
	timeline: Timeline
	defer timeline_clear(&timeline)
	source := timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	media := timeline_track(&timeline, timeline_add_track(&timeline, .Media))
	audio := timeline_track(&timeline, timeline_add_track(&timeline, .Audio))
	_ = track_add_clip(media, source, 0, 4, 1)

	audio.gain = 5
	problem := expect_problem(t, &timeline, .Track_Gain, "a gain above four")
	expect_equal(t, problem.track, 1, "the gain problem names the audio track")

	audio.gain = f32(math.nan_f64())
	_ = expect_problem(t, &timeline, .Track_Gain, "a NaN audio gain")

	audio.gain = 1
	media.gain = 5
	problem = expect_problem(t, &timeline, .Track_Gain, "a media gain above four")
	expect_equal(t, problem.track, 0, "the media gain problem names the media track")

	media.gain = f32(math.inf_f64(1))
	_ = expect_problem(t, &timeline, .Track_Gain, "an infinite media gain")

	media.gain = 0
	expect_no_problems(t, &timeline, "a zero media gain is valid")
	media.gain = 1
	expect_no_problems(t, &timeline, "a one media gain is valid")
}

@(test)
test_timeline_validate_zoom_regions :: proc(t: ^testing.T) {
	timeline: Timeline
	defer timeline_clear(&timeline)
	source := timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	track := timeline_track(&timeline, timeline_add_track(&timeline, .Media))
	_ = track_add_clip(track, source, 0, 10, 1)

	append(&timeline.zoom_regions, Zoom_Region{start = 5, end = 4, amount = 2})
	problem := expect_problem(t, &timeline, .Zoom_Range, "an inverted zoom span")
	expect_equal(t, problem.item, 0, "the zoom problem names the region")
	resize(&timeline.zoom_regions, 0)

	append(&timeline.zoom_regions, Zoom_Region{start = 1, end = 1 + MIN_ZOOM_SECONDS * 0.5, amount = 2})
	_ = expect_problem(t, &timeline, .Zoom_Range, "a zoom span below the minimum")
	resize(&timeline.zoom_regions, 0)

	append(&timeline.zoom_regions, Zoom_Region{start = 9, end = 11, amount = 2})
	_ = expect_problem(t, &timeline, .Zoom_Range, "a zoom span past the timeline duration")
	resize(&timeline.zoom_regions, 0)

	append(&timeline.zoom_regions, Zoom_Region{start = -1, end = 1, amount = 2})
	_ = expect_problem(t, &timeline, .Zoom_Range, "a negative zoom start")
	resize(&timeline.zoom_regions, 0)

	append(&timeline.zoom_regions, Zoom_Region{start = 1, end = 2, amount = 0.5})
	_ = expect_problem(t, &timeline, .Zoom_Amount, "a zoom amount below one")
	resize(&timeline.zoom_regions, 0)

	append(&timeline.zoom_regions, Zoom_Region{start = 1, end = 2, amount = 6})
	_ = expect_problem(t, &timeline, .Zoom_Amount, "a zoom amount above five")
	resize(&timeline.zoom_regions, 0)

	append(&timeline.zoom_regions, Zoom_Region{start = 1, end = 2, amount = math.nan_f64()})
	_ = expect_problem(t, &timeline, .Zoom_Amount, "a NaN zoom amount")
	resize(&timeline.zoom_regions, 0)

	for index in 0 ..< MAX_ZOOM_REGIONS + 1 {
		start := f64(index) * 0.01
		append(&timeline.zoom_regions, Zoom_Region{start = start, end = start + 0.2, amount = 2})
	}
	_ = expect_problem(t, &timeline, .Zoom_Limit, "more zoom regions than the cap")
}

@(test)
test_timeline_error_text_names_indices :: proc(t: ^testing.T) {
	text := timeline_error_text(timeline_problem(.Clip_Source, track = 1, item = 2))
	testing.expectf(t, strings.contains(text, "track 1 clip 2"), "unexpected text: %s", text)
	text = timeline_error_text(timeline_problem(.Source_Path, item = 7))
	testing.expectf(t, strings.contains(text, "source 7"), "unexpected text: %s", text)
	text = timeline_error_text(timeline_problem(.Source_Duplicate, track = 2, item = 5))
	testing.expectf(t, strings.contains(text, "sources 2 and 5 use the same path"), "unexpected text: %s", text)
	text = timeline_error_text(timeline_problem(.Zoom_Range, item = 0))
	testing.expectf(t, strings.contains(text, "zoom region 0"), "unexpected text: %s", text)
	text = timeline_error_text(timeline_problem(.Zoom_Amount, item = 3))
	testing.expectf(t, strings.contains(text, "zoom region 3 has an invalid amount"), "unexpected text: %s", text)
	text = timeline_error_text(timeline_problem(.No_Media_Track))
	testing.expectf(t, strings.contains(text, "no video track"), "unexpected text: %s", text)
}

@(test)
test_project_save_refuses_an_invalid_timeline :: proc(t: ^testing.T) {
	dir := test_temp_dir()
	defer {
		os2.remove_all(dir)
		delete(dir)
	}
	project := test_temp_path(dir, "model-test-invalid-save.capodin.json")
	defer delete(project)

	timeline: Timeline
	defer timeline_clear(&timeline)
	source := timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	track := timeline_track(&timeline, timeline_add_track(&timeline, .Media))
	_ = track_add_clip(track, source, 0, 4, 1)
	track.clips[0].source = 5

	ok, err := project_save(project, &timeline, "invalid")
	testing.expect(t, !ok, "a dangling source does not save")
	testing.expectf(t, strings.contains(err, "invalid source"), "unexpected error: %s", err)
	testing.expect(t, !os.exists(project), "a refused save writes nothing")
}

@(test)
test_project_load_rejects_an_out_of_range_segment :: proc(t: ^testing.T) {
	dir := test_temp_dir()
	defer {
		os2.remove_all(dir)
		delete(dir)
	}
	media := test_temp_path(dir, "model-test-bad-segment.mp4")
	defer delete(media)
	project := test_temp_path(dir, "model-test-bad-segment.capodin.json")
	defer delete(project)

	if !testing.expect(t, os.write_entire_file(media, []u8{0}), "create placeholder media") {
		return
	}
	file := Project_File {
		version = 3,
		name    = "bad-segment",
		sources = []Project_Source {
			{path = media, duration = 10, width = 1920, height = 1080, fps = 30},
		},
		tracks = []Project_Track {
			{
				kind  = "media",
				name  = "Video 1",
				gain  = 1,
				clips = []Project_Clip {
					{recordingSegment = 5, timescale = 1, start = 0, end = 5},
				},
			},
		},
	}
	data, marshal_err := json.marshal(file, json.Marshal_Options{})
	if !testing.expect(t, marshal_err == nil, "marshal the bad project") {
		return
	}
	defer delete(data)
	if !testing.expect(t, os.write_entire_file(project, data), "write the bad project") {
		return
	}

	loaded, name, ok, err := project_load(project)
	defer timeline_clear(&loaded)
	defer delete(name)
	testing.expect(t, !ok, "an out-of-range recording segment is rejected")
	if ok {
		return
	}
	testing.expectf(t, strings.contains(err, "track 0 clip 0"), "unexpected error: %s", err)
	testing.expectf(t, strings.contains(err, "invalid source"), "unexpected error: %s", err)
	expect_equal(t, len(loaded.sources), 0, "a rejected project clears the timeline")
	expect_equal(t, len(loaded.tracks), 0, "a rejected project clears the tracks")
}

@(test)
test_project_load_rejects_an_invalid_zoom_region :: proc(t: ^testing.T) {
	dir := test_temp_dir()
	defer {
		os2.remove_all(dir)
		delete(dir)
	}
	media := test_temp_path(dir, "model-test-bad-zoom.mp4")
	defer delete(media)
	project := test_temp_path(dir, "model-test-bad-zoom.capodin.json")
	defer delete(project)

	if !testing.expect(t, os.write_entire_file(media, []u8{0}), "create placeholder media") {
		return
	}
	file := Project_File {
		version = 3,
		name    = "bad-zoom",
		sources = []Project_Source {
			{path = media, duration = 10, width = 1920, height = 1080, fps = 30},
		},
		tracks = []Project_Track {
			{
				kind  = "media",
				name  = "Video 1",
				gain  = 1,
				clips = []Project_Clip {
					{recordingSegment = 0, timescale = 1, start = 0, end = 5},
				},
			},
		},
		zoomRegions = []Zoom_Region {
			{start = 5, end = 4, amount = 2},
		},
	}
	data, marshal_err := json.marshal(file, json.Marshal_Options{})
	if !testing.expect(t, marshal_err == nil, "marshal the bad project") {
		return
	}
	defer delete(data)
	if !testing.expect(t, os.write_entire_file(project, data), "write the bad project") {
		return
	}

	loaded, name, ok, err := project_load(project)
	defer timeline_clear(&loaded)
	defer delete(name)
	testing.expect(t, !ok, "an invalid zoom region is rejected")
	if ok {
		return
	}
	testing.expectf(t, strings.contains(err, "zoom region 0"), "unexpected error: %s", err)
	expect_equal(t, len(loaded.zoom_regions), 0, "a rejected project clears the zoom regions")
}

@(test)
test_project_load_normalizes_overlapping_zoom :: proc(t: ^testing.T) {
	dir := test_temp_dir()
	defer {
		os2.remove_all(dir)
		delete(dir)
	}
	media := test_temp_path(dir, "model-test-overlap-zoom.mp4")
	defer delete(media)
	project := test_temp_path(dir, "model-test-overlap-zoom.capodin.json")
	defer delete(project)

	if !testing.expect(t, os.write_entire_file(media, []u8{0}), "create placeholder media") {
		return
	}
	file := Project_File {
		version = 3,
		name    = "overlap-zoom",
		sources = []Project_Source {
			{path = media, duration = 10, width = 1920, height = 1080, fps = 30},
		},
		tracks = []Project_Track {
			{
				kind  = "media",
				name  = "Video 1",
				gain  = 1,
				clips = []Project_Clip {
					{recordingSegment = 0, timescale = 1, start = 0, end = 8},
				},
			},
		},
		zoomRegions = []Zoom_Region {
			{start = 5, end = 6, amount = 2},
			{start = 1, end = 3, amount = 2},
			{start = 2, end = 4, amount = 2},
			{start = 2.5, end = 2.6, amount = 2},
		},
	}
	data, marshal_err := json.marshal(file, json.Marshal_Options{})
	if !testing.expect(t, marshal_err == nil, "marshal the overlapping project") {
		return
	}
	defer delete(data)
	if !testing.expect(t, os.write_entire_file(project, data), "write the overlapping project") {
		return
	}

	loaded, name, ok, err := project_load(project)
	defer timeline_clear(&loaded)
	defer delete(name)
	if !testing.expectf(t, ok, "an overlapping project still loads: %s", err) {
		return
	}
	expect_equal(t, len(loaded.zoom_regions), 3, "the contained region is dropped")
	expect_near(t, loaded.zoom_regions[0].start, 1, "the earlier region is kept")
	expect_near(t, loaded.zoom_regions[0].end, 3, "the earlier region keeps its span")
	expect_near(t, loaded.zoom_regions[1].start, 3, "the later region starts at the earlier end")
	expect_near(t, loaded.zoom_regions[1].end, 4, "the later region keeps its end")
	expect_near(t, loaded.zoom_regions[2].start, 5, "a separate region is untouched")
	expect_zoom_regions_valid(t, &loaded, "load normalization")
}

@(test)
test_project_load_accepts_a_valid_file :: proc(t: ^testing.T) {
	dir := test_temp_dir()
	defer {
		os2.remove_all(dir)
		delete(dir)
	}
	media := test_temp_path(dir, "model-test-valid-load.mp4")
	defer delete(media)
	project := test_temp_path(dir, "model-test-valid-load.capodin.json")
	defer delete(project)

	if !testing.expect(t, os.write_entire_file(media, []u8{0}), "create placeholder media") {
		return
	}
	file := Project_File {
		version = 3,
		name    = "valid-load",
		sources = []Project_Source {
			{path = media, duration = 10, width = 1920, height = 1080, fps = 30, hasAudio = true},
		},
		tracks = []Project_Track {
			{
				kind  = "media",
				name  = "Video 1",
				gain  = 1,
				clips = []Project_Clip {
					{recordingSegment = 0, timescale = 1, start = 0, end = 4},
				},
			},
			{
				kind  = "audio",
				name  = "Music",
				gain  = 0.8,
				clips = []Project_Clip {
					{recordingSegment = 0, timescale = 1, start = 1, end = 3},
				},
			},
		},
		zoomRegions = []Zoom_Region {
			{start = 1, end = 2, amount = 2},
		},
	}
	data, marshal_err := json.marshal(file, json.Marshal_Options{})
	if !testing.expect(t, marshal_err == nil, "marshal the valid project") {
		return
	}
	defer delete(data)
	if !testing.expect(t, os.write_entire_file(project, data), "write the valid project") {
		return
	}

	loaded, name, ok, err := project_load(project)
	defer timeline_clear(&loaded)
	defer delete(name)
	if !testing.expectf(t, ok, "load valid project: %s", err) {
		return
	}
	expect_equal(t, len(loaded.tracks), 2, "the valid project keeps both tracks")
	expect_equal(t, len(loaded.zoom_regions), 1, "the valid project keeps its zoom region")
	expect_near(t, timeline_duration(&loaded), 4, "the valid project duration")
}

@(test)
test_project_load_validates_track_gain :: proc(t: ^testing.T) {
	dir := test_temp_dir()
	defer {
		os2.remove_all(dir)
		delete(dir)
	}
	media := test_temp_path(dir, "model-test-gain.mp4")
	defer delete(media)
	if !testing.expect(t, os.write_entire_file(media, []u8{0}), "create placeholder media") {
		return
	}

	bad_project := test_temp_path(dir, "model-test-gain-bad.capodin.json")
	defer delete(bad_project)
	bad := Project_File {
		version = 3,
		name    = "gain-bad",
		sources = []Project_Source {
			{path = media, duration = 10, width = 1920, height = 1080, fps = 30},
		},
		tracks = []Project_Track {
			{
				kind  = "media",
				name  = "Video 1",
				gain  = 1,
				clips = []Project_Clip {
					{recordingSegment = 0, timescale = 1, start = 0, end = 4},
				},
			},
			{kind = "audio", name = "Music", gain = 5},
		},
	}
	bad_data, bad_marshal := json.marshal(bad, json.Marshal_Options{})
	if !testing.expect(t, bad_marshal == nil, "marshal the bad gain project") {
		return
	}
	defer delete(bad_data)
	if !testing.expect(t, os.write_entire_file(bad_project, bad_data), "write the bad gain project") {
		return
	}

	loaded_bad, bad_name, bad_ok, bad_err := project_load(bad_project)
	defer timeline_clear(&loaded_bad)
	defer delete(bad_name)
	testing.expect(t, !bad_ok, "a gain above four is rejected")
	if !bad_ok {
		testing.expectf(t, strings.contains(bad_err, "invalid gain"), "unexpected error: %s", bad_err)
		testing.expectf(t, strings.contains(bad_err, "track 1"), "unexpected error: %s", bad_err)
	}

	good_project := test_temp_path(dir, "model-test-gain-good.capodin.json")
	defer delete(good_project)
	good := Project_File {
		version = 3,
		name    = "gain-good",
		sources = []Project_Source {
			{path = media, duration = 10, width = 1920, height = 1080, fps = 30},
		},
		tracks = []Project_Track {
			{
				kind  = "media",
				name  = "Video 1",
				gain  = 1,
				clips = []Project_Clip {
					{recordingSegment = 0, timescale = 1, start = 0, end = 4},
				},
			},
			{kind = "audio", name = "Music", gain = 0.5},
		},
	}
	good_data, good_marshal := json.marshal(good, json.Marshal_Options{})
	if !testing.expect(t, good_marshal == nil, "marshal the fractional gain project") {
		return
	}
	defer delete(good_data)
	if !testing.expect(t, os.write_entire_file(good_project, good_data), "write the fractional gain project") {
		return
	}

	loaded_good, good_name, good_ok, good_err := project_load(good_project)
	defer timeline_clear(&loaded_good)
	defer delete(good_name)
	if !testing.expectf(t, good_ok, "load gain 0.5: %s", good_err) {
		return
	}
	expect_near(t, f64(loaded_good.tracks[1].gain), 0.5, "a fractional gain loads")

	round_project := test_temp_path(dir, "model-test-gain-round.capodin.json")
	defer delete(round_project)
	saved, save_err := project_save(round_project, &loaded_good, "gain-round")
	if !testing.expectf(t, saved, "save gain 0.5: %s", save_err) {
		return
	}
	reloaded, reloaded_name, reloaded_ok, reloaded_err := project_load(round_project)
	defer timeline_clear(&reloaded)
	defer delete(reloaded_name)
	if !testing.expectf(t, reloaded_ok, "reload gain 0.5: %s", reloaded_err) {
		return
	}
	expect_near(t, f64(reloaded.tracks[1].gain), 0.5, "a fractional gain round-trips")

	omitted_project := test_temp_path(dir, "model-test-gain-omitted.capodin.json")
	defer delete(omitted_project)
	escaped, escaped_ok := strings.replace_all(media, "\\", "\\\\")
	defer delete(escaped)
	if !testing.expect(t, escaped_ok, "escape the media path") {
		return
	}
	omitted_text := fmt.aprintf(
		`{{"version":3,"name":"gain-omitted","sources":[{{"path":"%s","duration":10,"width":1920,"height":1080}}],"tracks":[{{"kind":"media","name":"Video 1","gain":1,"clips":[{{"recordingSegment":0,"timescale":1.0,"start":0.0,"end":4.0}}]}},{{"kind":"audio","name":"Music","clips":[]}}]}}`,
		escaped,
	)
	defer delete(omitted_text)
	if !testing.expect(t, os.write_entire_file(omitted_project, transmute([]u8)omitted_text), "write the omitted gain project") {
		return
	}
	loaded_omitted, omitted_name, omitted_ok, omitted_err := project_load(omitted_project)
	defer timeline_clear(&loaded_omitted)
	defer delete(omitted_name)
	if !testing.expectf(t, omitted_ok, "load omitted gain: %s", omitted_err) {
		return
	}
	expect_near(t, f64(loaded_omitted.tracks[1].gain), 1, "an omitted gain loads as the default one")
}

@(test)
test_project_load_rejects_media_track_gain :: proc(t: ^testing.T) {
	dir := test_temp_dir()
	defer {
		os2.remove_all(dir)
		delete(dir)
	}
	media := test_temp_path(dir, "model-test-media-gain.mp4")
	defer delete(media)
	if !testing.expect(t, os.write_entire_file(media, []u8{0}), "create placeholder media") {
		return
	}

	high_path := test_temp_path(dir, "model-test-media-gain-high.capodin.json")
	defer delete(high_path)
	high_file := Project_File {
		version = 3,
		name    = "media-gain-high",
		sources = []Project_Source {
			{path = media, duration = 10, width = 1920, height = 1080, fps = 30},
		},
		tracks = []Project_Track {
			{
				kind  = "media",
				name  = "Video 1",
				gain  = 5,
				clips = []Project_Clip {
					{recordingSegment = 0, timescale = 1, start = 0, end = 4},
				},
			},
		},
	}
	if !write_project_file(t, high_path, high_file) {
		return
	}
	_, high_name, high_ok, high_err := project_load(high_path)
	defer delete(high_name)
	testing.expect(t, !high_ok, "a media track gain above four is rejected")
	if !high_ok {
		testing.expectf(t, strings.contains(high_err, "track 0 has an invalid gain"), "unexpected error: %s", high_err)
	}

	infinite_path := test_temp_path(dir, "model-test-media-gain-infinite.capodin.json")
	defer delete(infinite_path)
	escaped, escaped_ok := strings.replace_all(media, "\\", "\\\\")
	defer delete(escaped)
	if !testing.expect(t, escaped_ok, "escape the media path") {
		return
	}
	infinite_text := fmt.aprintf(
		`{{"version":3,"name":"media-gain-infinite","sources":[{{"path":"%s","duration":10,"width":1920,"height":1080}}],"tracks":[{{"kind":"media","name":"Video 1","gain":1e40,"clips":[{{"recordingSegment":0,"timescale":1.0,"start":0.0,"end":4.0}}]}}]}}`,
		escaped,
	)
	defer delete(infinite_text)
	if !testing.expect(t, os.write_entire_file(infinite_path, transmute([]u8)infinite_text), "write the infinite gain project") {
		return
	}
	_, infinite_name, infinite_ok, infinite_err := project_load(infinite_path)
	defer delete(infinite_name)
	testing.expect(t, !infinite_ok, "an infinite media gain is rejected")
	if !infinite_ok {
		testing.expectf(t, strings.contains(infinite_err, "track 0 has an invalid gain"), "unexpected error: %s", infinite_err)
	}
}

@(test)
test_project_load_rejects_raw_structural_values :: proc(t: ^testing.T) {
	dir := test_temp_dir()
	defer {
		os2.remove_all(dir)
		delete(dir)
	}
	media := test_temp_path(dir, "model-test-raw.mp4")
	defer delete(media)
	if !testing.expect(t, os.write_entire_file(media, []u8{0}), "create placeholder media") {
		return
	}

	speed_path := test_temp_path(dir, "model-test-raw-speed.capodin.json")
	defer delete(speed_path)
	speed_file := Project_File {
		version = 3,
		name    = "raw-speed",
		sources = []Project_Source {
			{path = media, duration = 10, width = 1920, height = 1080, fps = 30},
		},
		tracks = []Project_Track {
			{
				kind  = "media",
				name  = "Video 1",
				gain  = 1,
				clips = []Project_Clip {
					{recordingSegment = 0, timescale = 0, start = 0, end = 4},
				},
			},
		},
	}
	if !write_project_file(t, speed_path, speed_file) {
		return
	}
	_, speed_name, speed_ok, speed_err := project_load(speed_path)
	defer delete(speed_name)
	testing.expect(t, !speed_ok, "a zero timescale is rejected before normalization")
	if !speed_ok {
		testing.expectf(t, strings.contains(speed_err, "invalid speed"), "unexpected error: %s", speed_err)
	}

	low_speed_path := test_temp_path(dir, "model-test-raw-low-speed.capodin.json")
	defer delete(low_speed_path)
	low_speed_file := Project_File {
		version = 3,
		name    = "raw-low-speed",
		sources = []Project_Source {
			{path = media, duration = 10, width = 1920, height = 1080, fps = 30},
		},
		tracks = []Project_Track {
			{
				kind  = "media",
				name  = "Video 1",
				gain  = 1,
				clips = []Project_Clip {
					{recordingSegment = 0, timescale = 0.005, start = 0, end = 4},
				},
			},
		},
	}
	if !write_project_file(t, low_speed_path, low_speed_file) {
		return
	}
	_, low_speed_name, low_speed_ok, low_speed_err := project_load(low_speed_path)
	defer delete(low_speed_name)
	testing.expect(t, !low_speed_ok, "a timescale below the normalizer threshold is rejected")
	if !low_speed_ok {
		testing.expectf(t, strings.contains(low_speed_err, "invalid speed"), "unexpected error: %s", low_speed_err)
	}

	start_path := test_temp_path(dir, "model-test-raw-start.capodin.json")
	defer delete(start_path)
	start_file := Project_File {
		version = 3,
		name    = "raw-start",
		sources = []Project_Source {
			{path = media, duration = 10, width = 1920, height = 1080, fps = 30},
		},
		tracks = []Project_Track {
			{
				kind  = "media",
				name  = "Video 1",
				gain  = 1,
				clips = []Project_Clip {
					{recordingSegment = 0, timescale = 1, start = -1, end = 4},
				},
			},
		},
	}
	if !write_project_file(t, start_path, start_file) {
		return
	}
	_, start_name, start_ok, start_err := project_load(start_path)
	defer delete(start_name)
	testing.expect(t, !start_ok, "a negative start is rejected before sanitization")
	if !start_ok {
		testing.expectf(t, strings.contains(start_err, "invalid source range"), "unexpected error: %s", start_err)
	}

	duration_path := test_temp_path(dir, "model-test-raw-duration.capodin.json")
	defer delete(duration_path)
	duration_file := Project_File {
		version = 3,
		name    = "raw-duration",
		sources = []Project_Source {
			{path = media, duration = -1, width = 1920, height = 1080, fps = 30},
		},
		tracks = []Project_Track {
			{
				kind  = "media",
				name  = "Video 1",
				gain  = 1,
				clips = []Project_Clip {
					{recordingSegment = 0, timescale = 1, start = 0, end = 4},
				},
			},
		},
	}
	if !write_project_file(t, duration_path, duration_file) {
		return
	}
	_, duration_name, duration_ok, duration_err := project_load(duration_path)
	defer delete(duration_name)
	testing.expect(t, !duration_ok, "a negative source duration is rejected before clamping")
	if !duration_ok {
		testing.expectf(t, strings.contains(duration_err, "invalid metadata"), "unexpected error: %s", duration_err)
	}
}

@(test)
test_project_load_rejects_duplicate_sources :: proc(t: ^testing.T) {
	dir := test_temp_dir()
	defer {
		os2.remove_all(dir)
		delete(dir)
	}
	media := test_temp_path(dir, "model-test-duplicate.mp4")
	defer delete(media)
	project := test_temp_path(dir, "model-test-duplicate.capodin.json")
	defer delete(project)
	if !testing.expect(t, os.write_entire_file(media, []u8{0}), "create placeholder media") {
		return
	}
	case_path, case_ok := strings.replace_all(media, "model-test", "MODEL-TEST")
	defer delete(case_path)
	if !testing.expect(t, case_ok, "make a case variant of the media path") {
		return
	}
	file := Project_File {
		version = 3,
		name    = "duplicate-sources",
		sources = []Project_Source {
			{path = media, duration = 10, width = 1920, height = 1080, fps = 30},
			{path = case_path, duration = 12, width = 1920, height = 1080, fps = 30},
		},
		tracks = []Project_Track {
			{
				kind  = "media",
				name  = "Video 1",
				gain  = 1,
				clips = []Project_Clip {
					{recordingSegment = 1, timescale = 1, start = 0, end = 4},
				},
			},
		},
	}
	if !write_project_file(t, project, file) {
		return
	}
	loaded, name, ok, err := project_load(project)
	defer timeline_clear(&loaded)
	defer delete(name)
	testing.expect(t, !ok, "duplicate source paths are rejected")
	if !ok {
		testing.expectf(t, strings.contains(err, "sources 0 and 1 use the same path"), "unexpected error: %s", err)
	}
	expect_equal(t, len(loaded.sources), 0, "a rejected duplicate-source project allocates no sources")
}

@(test)
test_project_load_accepts_audio_clip_with_empty_media_track :: proc(t: ^testing.T) {
	dir := test_temp_dir()
	defer {
		os2.remove_all(dir)
		delete(dir)
	}
	media := test_temp_path(dir, "model-test-empty-media.mp4")
	defer delete(media)
	project := test_temp_path(dir, "model-test-empty-media.capodin.json")
	defer delete(project)
	if !testing.expect(t, os.write_entire_file(media, []u8{0}), "create placeholder media") {
		return
	}
	file := Project_File {
		version = 3,
		name    = "empty-media",
		sources = []Project_Source {
			{path = media, duration = 10, width = 1920, height = 1080, fps = 30},
		},
		tracks = []Project_Track {
			{kind = "media", name = "Video 1", gain = 1},
			{
				kind  = "audio",
				name  = "Music",
				gain  = 0.5,
				clips = []Project_Clip {
					{recordingSegment = 0, timescale = 1, start = 0, end = 4},
				},
			},
		},
	}
	if !write_project_file(t, project, file) {
		return
	}
	loaded, name, ok, err := project_load(project)
	defer timeline_clear(&loaded)
	defer delete(name)
	if !testing.expectf(t, ok, "load an empty media track with an audio clip: %s", err) {
		return
	}
	expect_equal(t, len(loaded.tracks), 2, "both tracks load")
	expect_equal(t, timeline_clip_count(&loaded), 1, "the audio clip is the only clip")
}

@(test)
test_project_effects_normalize_and_reject :: proc(t: ^testing.T) {
	ref, problem := project_effects_ref(
		[]Project_Effect{{id = "grade", version = effect.GRADE_VERSION, params = []f32{100, -1, 0.5}}},
	)
	testing.expect(t, problem == .None, "a known effect parses")
	testing.expect(t, ref.params == effect.Params{4, 0, 0.5, 0}, "loaded params normalize")

	ref, problem = project_effects_ref([]Project_Effect{{id = "grade", version = effect.GRADE_VERSION}})
	testing.expect(t, problem == .None, "the grade defaults parse")
	testing.expect(t, ref.params == effect.Params{0, 1, 1, 0}, "missing params use the effect defaults")

	_, problem = project_effects_ref([]Project_Effect{{}})
	testing.expect(t, problem == .Unknown_Name, "an empty effect id is rejected")
	_, problem = project_effects_ref(
		[]Project_Effect{{id = "grade", version = effect.GRADE_VERSION, params = []f32{0, 1, 1, 0, 0}}},
	)
	testing.expect(t, problem == .Too_Many_Params, "five params are rejected")
}

@(test)
test_effect_survives_split_and_timeline_copy :: proc(t: ^testing.T) {
	timeline: Timeline
	defer timeline_clear(&timeline)
	track := new_media_track(&timeline)
	_ = track_add_clip(track, 0, 0, 4, 1)
	track.clips[0].effect = effect.grade_ref({contrast = 1.5})
	track.clips[0].transition = effect.crossfade_ref({duration = 1})
	track.clips[0].camera = effect.camera_ref({zoom_start = 2})

	_, split := track_split(track, 2)
	testing.expect(t, split, "the clip splits")
	testing.expect(
		t,
		track.clips[0].effect.id == .Grade && track.clips[1].effect.id == .Grade,
		"both halves keep the effect",
	)
	testing.expect(
		t,
		track.clips[0].transition.id == .Crossfade && track.clips[1].transition.id == .Crossfade,
		"both halves keep the transition",
	)
	testing.expect(
		t,
		track.clips[0].camera.id == .Camera && track.clips[1].camera.id == .Camera,
		"both halves keep the camera",
	)

	copied: Timeline
	defer timeline_clear(&copied)
	timeline_copy(&copied, &timeline)
	testing.expect(
		t,
		copied.tracks[0].clips[0].effect.params == timeline.tracks[0].clips[0].effect.params,
		"the copy keeps the effect",
	)
	testing.expect(
		t,
		copied.tracks[0].clips[0].transition.params == timeline.tracks[0].clips[0].transition.params,
		"the copy keeps the transition",
	)
	testing.expect(
		t,
		copied.tracks[0].clips[0].camera.params == timeline.tracks[0].clips[0].camera.params,
		"the copy keeps the camera",
	)
}

@(test)
test_clip_effect_mutations :: proc(t: ^testing.T) {
	timeline: Timeline
	defer timeline_clear(&timeline)
	track := new_media_track(&timeline)
	_ = track_add_clip(track, 0, 0, 4, 1)
	clip := &track.clips[0]

	testing.expect(t, !clip_effect_active(clip^), "a new clip has no effect")
	testing.expect(t, !clip_effect_remove(clip), "removing a missing effect is rejected")
	testing.expect(t, !clip_effect_add(clip, .Crossfade), "a crossfade is not a grade")

	testing.expect(t, clip_effect_add(clip, .Grade), "a grade is added")
	testing.expect(t, clip_effect_active(clip^), "the clip now has an effect")
	testing.expect(t, !clip_effect_add(clip, .Grade), "a second effect is rejected")
	testing.expect(t, !clip_effect_set(clip, effect.crossfade_ref({})), "a crossfade cannot replace the grade")

	ref := clip.effect
	ref.params[effect.GRADE_EXPOSURE_PARAM] = 100
	testing.expect(t, clip_effect_set(clip, ref), "the effect params are set")
	testing.expect(
		t,
		clip.effect.params[effect.GRADE_EXPOSURE_PARAM] == effect.GRADE_EXPOSURE_LIMIT,
		"the set normalizes the params",
	)
	testing.expect(t, !clip_effect_set(clip, clip.effect), "setting the same effect is unchanged")

	testing.expect(t, clip_effect_remove(clip), "the effect is removed")
	testing.expect(t, !clip_effect_active(clip^), "the clip has no effect again")
}

@(test)
test_clip_transition_and_camera_mutations :: proc(t: ^testing.T) {
	timeline: Timeline
	defer timeline_clear(&timeline)
	track := new_media_track(&timeline)
	_ = track_add_clip(track, 0, 0, 4, 1)
	clip := &track.clips[0]

	testing.expect(t, !clip_transition_active(clip^), "a new clip has no transition")
	testing.expect(t, !clip_transition_remove(clip), "removing a missing transition is rejected")
	testing.expect(t, !clip_transition_add(clip, .Grade), "a grade is not a transition")
	testing.expect(t, clip_transition_add(clip, .Crossfade), "a crossfade is added")
	testing.expect(t, clip_transition_active(clip^), "the clip now has a transition")
	testing.expect(t, !clip_transition_add(clip, .Crossfade), "a second transition is rejected")

	transition := clip.transition
	transition.params[effect.CROSSFADE_DURATION_PARAM] = 0
	testing.expect(t, clip_transition_set(clip, transition), "the transition params are set")
	testing.expect(
		t,
		clip.transition.params[effect.CROSSFADE_DURATION_PARAM] == effect.CROSSFADE_DURATION_MIN,
		"the transition duration normalizes",
	)
	testing.expect(t, !clip_transition_set(clip, clip.transition), "setting the same transition is unchanged")
	testing.expect(t, clip_transition_remove(clip), "the transition is removed")

	testing.expect(t, !clip_camera_active(clip^), "a new clip has no camera")
	testing.expect(t, !clip_camera_add(clip, .Crossfade), "a crossfade is not a camera")
	testing.expect(t, clip_camera_add(clip, .Camera), "a camera is added")
	camera := clip.camera
	camera.params[effect.CAMERA_CENTRE_X_PARAM] = -1
	testing.expect(t, clip_camera_set(clip, camera), "the camera params are set")
	testing.expect(
		t,
		clip.camera.params[effect.CAMERA_CENTRE_X_PARAM] == effect.CAMERA_CENTRE_MIN,
		"the camera centre normalizes",
	)
	testing.expect(t, clip_camera_remove(clip), "the camera is removed")
}
