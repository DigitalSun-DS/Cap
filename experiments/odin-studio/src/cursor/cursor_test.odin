package cursor

import "core:fmt"
import "core:os"
import "core:os/os2"
import "core:path/filepath"
import "core:strings"
import "core:testing"
import "core:time"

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
		dir = fmt.aprintf("odin-studio-cursor-test-%d", unique)
	} else {
		defer delete(base)
		dir = fmt.aprintf("%s/odin-studio-cursor-test-%d", base, unique)
	}
	_ = os2.make_directory_all(dir)
	return dir
}

@(test)
test_record_quantizes_time_and_position :: proc(t: ^testing.T) {
	recorder: Recorder
	defer recorder_reset(&recorder)

	result := record(&recorder, 1.23456, 0.25, 0.75, {})
	testing.expect(t, result.sampled, "the first observation is sampled")
	testing.expect_value(t, len(recorder.track.samples), 1)
	testing.expect_value(t, recorder.track.samples[0].time, 1.235)
	testing.expect_value(t, recorder.track.samples[0].x, f32(0.25))
	testing.expect_value(t, recorder.track.samples[0].y, f32(0.75))
}

@(test)
test_record_dedupes_a_stationary_cursor :: proc(t: ^testing.T) {
	recorder: Recorder
	defer recorder_reset(&recorder)

	_ = record(&recorder, 0, 0.5, 0.5, {})
	_ = record(&recorder, 0.02, 0.5, 0.5, {})
	_ = record(&recorder, 0.06, 0.5, 0.5, {})
	testing.expect_value(t, len(recorder.track.samples), 1)

	_ = record(&recorder, 0.12, 0.5, 0.5, {})
	testing.expect_value(t, len(recorder.track.samples), 2)
	testing.expect_value(t, recorder.track.samples[1].time, 0.12)
}

@(test)
test_record_keeps_a_small_move :: proc(t: ^testing.T) {
	recorder: Recorder
	defer recorder_reset(&recorder)

	_ = record(&recorder, 0, 0.5, 0.5, {})
	_ = record(&recorder, 0.01, 0.5006, 0.5, {})
	testing.expect_value(t, len(recorder.track.samples), 2)
}

@(test)
test_record_clamps_positions_to_the_frame :: proc(t: ^testing.T) {
	recorder: Recorder
	defer recorder_reset(&recorder)

	_ = record(&recorder, 0, -1, 2, {})
	testing.expect_value(t, recorder.track.samples[0].x, f32(0))
	testing.expect_value(t, recorder.track.samples[0].y, f32(1))
}

@(test)
test_first_sample_never_reports_a_click :: proc(t: ^testing.T) {
	recorder: Recorder
	defer recorder_reset(&recorder)

	result := record(&recorder, 0, 0.5, 0.5, {.Left})
	testing.expect(t, !result.clicked, "a held button at the start is not a click")
	testing.expect_value(t, len(recorder.track.clicks), 0)

	result = record(&recorder, 0.1, 0.5, 0.5, {.Left})
	testing.expect(t, result.clicked, "a later press is a click")
	testing.expect_value(t, len(recorder.track.clicks), 1)
	testing.expect_value(t, recorder.track.clicks[0].button, Button.Left)
}

@(test)
test_click_presses_inside_one_frame_collapse :: proc(t: ^testing.T) {
	recorder: Recorder
	defer recorder_reset(&recorder)

	_ = record(&recorder, 0, 0.5, 0.5, {})
	_ = record(&recorder, 0.2, 0.5, 0.5, {.Left})
	_ = record(&recorder, 0.205, 0.5, 0.5, {.Right})
	testing.expect_value(t, len(recorder.track.clicks), 1)

	_ = record(&recorder, 0.25, 0.5, 0.5, {.Middle})
	testing.expect_value(t, len(recorder.track.clicks), 2)
	testing.expect_value(t, recorder.track.clicks[1].button, Button.Middle)
}

@(test)
test_capacity_prunes_the_oldest_positions :: proc(t: ^testing.T) {
	recorder: Recorder
	recorder.sample_limit = 3
	defer recorder_reset(&recorder)

	for index in 0 ..< 20 {
		time := f64(index) * 0.01
		x := 0.1 + f64(index) * 0.01
		_ = record(&recorder, time, x, 0.5, {})
		testing.expectf(
			t,
			len(recorder.track.samples) <= 3,
			"the track stays bounded at %d samples",
			len(recorder.track.samples),
		)
	}
	testing.expect_value(t, recorder.track.samples[len(recorder.track.samples) - 1].time, 0.19)
}

@(test)
test_track_clamp_drops_samples_outside_the_source :: proc(t: ^testing.T) {
	track: Track
	defer track_destroy(&track)
	append(&track.samples, Sample{time = -0.1}, Sample{time = 0.5}, Sample{time = 4})
	append(&track.clicks, Click{time = 5, button = .Left})

	track_clamp(&track, 2)
	testing.expect_value(t, len(track.samples), 1)
	testing.expect_value(t, track.samples[0].time, 0.5)
	testing.expect_value(t, len(track.clicks), 0)
}

@(test)
test_track_copy_owns_its_arrays :: proc(t: ^testing.T) {
	source: Track
	defer track_destroy(&source)
	append(&source.samples, Sample{time = 0.1, x = 0.5, y = 0.5})
	append(&source.clicks, Click{time = 0.2, button = .Right})

	destination: Track
	defer track_destroy(&destination)
	track_copy(&destination, source)
	testing.expect_value(t, len(destination.samples), 1)
	testing.expect_value(t, len(destination.clicks), 1)
	destination.samples[0].x = 0.9
	testing.expect_value(t, source.samples[0].x, f32(0.5))
}

@(test)
test_decode_sorts_and_rejects_bad_values :: proc(t: ^testing.T) {
	track: Track
	defer track_destroy(&track)
	decode(
		&track,
		[][3]f64{{0.3, 0.5, 0.5}, {-1, 0.5, 0.5}, {0.1, 2, -1}, {0.2, 0.5, 0.5}},
		[][2]f64{{0.9, 0}, {0.4, 9}, {0.2, 2}},
	)

	testing.expect_value(t, len(track.samples), 3)
	testing.expect_value(t, track.samples[0].time, 0.1)
	testing.expect_value(t, track.samples[0].x, f32(1))
	testing.expect_value(t, track.samples[0].y, f32(0))
	testing.expect_value(t, track.samples[2].time, 0.3)

	testing.expect_value(t, len(track.clicks), 2)
	testing.expect_value(t, track.clicks[0].time, 0.2)
	testing.expect_value(t, track.clicks[1].button, Button.Left)
}

@(test)
test_sidecar_path_replaces_the_video_extension :: proc(t: ^testing.T) {
	path := sidecar_path("C:/Videos/capture-20260101-120000.mp4")
	defer delete(path)
	testing.expect(t, strings.has_suffix(path, "capture-20260101-120000.cursor.json"), "the sidecar shares the stem")
	testing.expect_value(t, sidecar_path(""), "")
}

@(test)
test_file_round_trip :: proc(t: ^testing.T) {
	dir := test_temp_dir()
	defer os2.remove_all(dir)
	defer delete(dir)
	path := filepath.join({dir, "round-trip.cursor.json"}) or_else ""
	defer delete(path)

	recorder: Recorder
	defer recorder_reset(&recorder)
	_ = record(&recorder, 0, 0.25, 0.5, {})
	_ = record(&recorder, 0.5, 0.75, 0.25, {.Left})

	ok, err := write_file(path, recorder.track)
	if !testing.expectf(t, ok, "write cursor: %s", err) {
		return
	}

	loaded, found, read_err := read_file(path)
	defer track_destroy(&loaded)
	testing.expectf(t, found, "read cursor: %s", read_err)
	testing.expect_value(t, len(loaded.samples), 2)
	testing.expect_value(t, loaded.samples[0].x, f32(0.25))
	testing.expect_value(t, loaded.samples[1].y, f32(0.25))
	testing.expect_value(t, len(loaded.clicks), 1)
	testing.expect_value(t, loaded.clicks[0].button, Button.Left)
}

@(test)
test_missing_file_is_not_an_error :: proc(t: ^testing.T) {
	loaded, found, err := read_file("C:/definitely/missing/cursor.json")
	defer track_destroy(&loaded)
	testing.expect(t, !found, "a missing sidecar yields no track")
	testing.expect_value(t, err, "")
}

@(test)
test_a_newer_file_version_is_rejected :: proc(t: ^testing.T) {
	dir := test_temp_dir()
	defer os2.remove_all(dir)
	defer delete(dir)
	path := filepath.join({dir, "newer.cursor.json"}) or_else ""
	defer delete(path)
	if !testing.expect(
		t,
		os.write_entire_file(path, transmute([]u8)string(`{"version":2,"cursorSamples":[[1,0.5,0.5]]}`)),
		"write a newer sidecar",
	) {
		return
	}

	loaded, found, err := read_file(path)
	defer track_destroy(&loaded)
	testing.expect(t, !found, "a newer sidecar is not loaded")
	testing.expect(t, strings.contains(err, "newer"), "the error names the version")
}
