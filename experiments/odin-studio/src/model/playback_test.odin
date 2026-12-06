package model

import "core:testing"

@(test)
test_playback_clock_initializes_to_target :: proc(t: ^testing.T) {
	clock := Playback_Clock{pts = 4, valid = false}
	playback_clock_step(&clock, 0.016, 9, 1, DEFAULT_PLAYBACK_CONFIG)
	expect_near(t, clock.pts, 9, "an invalid clock snaps to the target")
	testing.expect(t, clock.valid, "the clock becomes valid")
}

@(test)
test_playback_clock_snaps_on_large_error :: proc(t: ^testing.T) {
	clock := Playback_Clock{pts = 0, valid = true}
	playback_clock_step(&clock, 0.016, 1.0, 1, DEFAULT_PLAYBACK_CONFIG)
	expect_near(t, clock.pts, 1.0, "a large error snaps")
}

@(test)
test_playback_clock_corrects_small_error :: proc(t: ^testing.T) {
	clock := Playback_Clock{pts = 0, valid = true}
	target := 0.05
	playback_clock_step(&clock, 0.016, target, 1, DEFAULT_PLAYBACK_CONFIG)
	expect_near(t, clock.pts, 0.016 + (target - 0.016) * 0.08, "small error is corrected")
}

@(test)
test_playback_clock_applies_speed :: proc(t: ^testing.T) {
	clock := Playback_Clock{pts = 0, valid = true}
	playback_clock_step(&clock, 0.016, 0.032, 2, DEFAULT_PLAYBACK_CONFIG)
	expect_near(t, clock.pts, 0.032, "double speed advances two ticks")
}

@(test)
test_playback_select_playing_lead :: proc(t: ^testing.T) {
	pts := []f64{0.0, 0.016, 0.033}
	selection := playback_select(pts, 0.02, true, 1.0 / 60.0, {valid = true}, DEFAULT_PLAYBACK_CONFIG)
	expect_equal(t, selection.chosen, 1, "the newest frame inside the lead window")
	expect_equal(t, selection.dropped, 0, "nothing is stale")

	selection = playback_select(pts, 0.03, true, 1.0 / 60.0, {valid = true}, DEFAULT_PLAYBACK_CONFIG)
	expect_equal(t, selection.chosen, 2, "the lead advances with the clock")
}

@(test)
test_playback_select_drops_stale :: proc(t: ^testing.T) {
	pts := []f64{0.0, 0.5, 1.0}
	selection := playback_select(pts, 1.0, true, 1.0 / 60.0, {valid = true}, DEFAULT_PLAYBACK_CONFIG)
	expect_equal(t, selection.dropped, 2, "frames older than the stale cutoff")
	expect_equal(t, selection.chosen, 0, "the surviving frame is relative to the post-drop queue")
}

@(test)
test_playback_select_all_stale_returns_none :: proc(t: ^testing.T) {
	pts := []f64{0.0, 0.1}
	selection := playback_select(pts, 10, true, 1.0 / 60.0, {valid = true}, DEFAULT_PLAYBACK_CONFIG)
	expect_equal(t, selection.dropped, 2, "everything is stale")
	expect_equal(t, selection.chosen, -1, "no frame is presented from an empty queue")
}

@(test)
test_playback_select_waits_for_the_first_frame :: proc(t: ^testing.T) {
	pts := []f64{0.1}
	selection := playback_select(pts, 0.0, true, 1.0 / 60.0, {valid = true}, DEFAULT_PLAYBACK_CONFIG)
	expect_equal(t, selection.chosen, -1, "a presented frame waits for the next one")

	selection = playback_select(pts, 0.0, true, 1.0 / 60.0, {}, DEFAULT_PLAYBACK_CONFIG)
	expect_equal(t, selection.chosen, 0, "the first frame is shown even when early")
}

@(test)
test_playback_select_paused_nearest :: proc(t: ^testing.T) {
	pts := []f64{0.0, 0.4, 2.0}
	selection := playback_select(pts, 0.5, false, 1.0 / 60.0, {}, DEFAULT_PLAYBACK_CONFIG)
	expect_equal(t, selection.chosen, 1, "a paused seek picks the nearest frame")
	expect_equal(t, selection.dropped, 0, "a paused seek never drops")
}

@(test)
test_playback_select_paused_keeps_the_presented_frame :: proc(t: ^testing.T) {
	pts := []f64{0.5, 0.533}
	presented := Playback_Frame{pts = 0, duration = 1.0 / 30, valid = true}
	selection := playback_select(pts, 0.01, false, 1.0 / 30, presented, DEFAULT_PLAYBACK_CONFIG)
	expect_equal(t, selection.chosen, -1, "a presented frame containing the clock is kept")
	expect_equal(t, selection.dropped, 0, "the prefetch ahead of it is kept for the next step")

	stale := Playback_Frame{pts = 0, duration = 1.0 / 30, valid = false}
	selection = playback_select(pts, 0.01, false, 1.0 / 30, stale, DEFAULT_PLAYBACK_CONFIG)
	expect_equal(t, selection.chosen, 0, "without a valid presented frame the queue is used")
}

@(test)
test_playback_select_paused_prefers_the_frame_containing_the_clock :: proc(t: ^testing.T) {
	pts := []f64{1.0, 1.0333333}
	durations := []f64{0.0333333, 0.0333333}
	nearest := playback_select(pts, 1.02, false, 1.0 / 30, {}, DEFAULT_PLAYBACK_CONFIG)
	expect_equal(t, nearest.chosen, 1, "without durations the nearest frame wins")

	containing := playback_select(pts, 1.02, false, 1.0 / 30, {}, DEFAULT_PLAYBACK_CONFIG, durations)
	expect_equal(t, containing.chosen, 0, "the frame containing the clock wins over the nearer boundary")
}

@(test)
test_playback_select_empty :: proc(t: ^testing.T) {
	selection := playback_select(nil, 0, true, 1.0 / 60.0, {}, DEFAULT_PLAYBACK_CONFIG)
	expect_equal(t, selection.chosen, -1, "an empty queue selects nothing")
}

@(test)
test_frame_contains_is_half_open :: proc(t: ^testing.T) {
	testing.expect(t, frame_contains(1.0, 0.033, 1.02), "a time inside the frame is contained")
	testing.expect(t, frame_contains(1.0, 0.033, 1.0), "the frame start is contained")
	testing.expect(t, !frame_contains(1.0, 0.033, 1.033), "the next frame boundary is not contained")
	testing.expect(t, !frame_contains(1.0, 0.033, 0.99), "a time before the frame is not contained")
	testing.expect(t, !frame_contains(1.0, 0, 1.0), "a zero duration contains nothing")
}

@(test)
test_playback_late_and_rewind :: proc(t: ^testing.T) {
	testing.expect(t, playback_is_late(0.5, 0.2, 1.0 / 60.0, DEFAULT_PLAYBACK_CONFIG), "lag beyond the cutoff is late")
	testing.expect(t, !playback_is_late(0.4, 0.2, 1.0 / 60.0, DEFAULT_PLAYBACK_CONFIG), "lag inside the cutoff is not late")
	testing.expect(t, playback_is_rewind(0.4, 1.0, DEFAULT_PLAYBACK_CONFIG), "a backward jump is a rewind")
	testing.expect(t, !playback_is_rewind(0.6, 1.0, DEFAULT_PLAYBACK_CONFIG), "a small backward step is not a rewind")
}

@(test)
test_playback_config_is_honored :: proc(t: ^testing.T) {
	config := DEFAULT_PLAYBACK_CONFIG
	config.lead_seconds = 0.2
	config.stale_frames = 0
	pts := []f64{0.0, 0.1, 0.2}
	selection := playback_select(pts, 0.0, true, 1.0 / 60.0, {valid = true}, config)
	expect_equal(t, selection.chosen, 2, "a wider lead selects further ahead")
	expect_equal(t, selection.dropped, 0, "zero stale frames drops nothing")

	clock := Playback_Clock{pts = 0, valid = true}
	config = DEFAULT_PLAYBACK_CONFIG
	config.snap_seconds = 0.001
	playback_clock_step(&clock, 0.016, 0.05, 1, config)
	expect_near(t, clock.pts, 0.05, "a tighter snap threshold snaps earlier")
}
