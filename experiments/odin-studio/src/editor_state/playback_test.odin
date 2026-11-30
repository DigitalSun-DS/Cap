package editor_state

import "core:testing"

playhead_base :: proc() -> Playhead_Input {
	return {
		clip_start = 2,
		clip_end = 6,
		play_anchor = 2,
		duration = 10,
	}
}

expect_step :: proc(
	t: ^testing.T,
	label: string,
	input: Playhead_Input,
	action: Playhead_Action,
	playhead: f64,
	restart: bool,
) {
	step := playhead_step(input)
	testing.expectf(t, step.action == action, "%s: action %v, want %v", label, step.action, action)
	testing.expectf(t, abs(step.playhead - playhead) < 1e-9, "%s: playhead %v, want %v", label, step.playhead, playhead)
	testing.expectf(t, step.restart_audio == restart, "%s: restart_audio %v, want %v", label, step.restart_audio, restart)
}

@(test)
test_audio_follow_tracks_and_clamps_the_clip :: proc(t: ^testing.T) {
	cases := []struct {
		position: f64,
		want:     f64,
	}{
		{1.0, 2.0},
		{2.5, 2.5},
		{5.5, 5.5},
	}
	for c in cases {
		input := playhead_base()
		input.audio_active = true
		input.audio_position = c.position
		expect_step(t, "audio follow", input, .Follow_Audio, c.want, false)
	}
}

@(test)
test_audio_advances_at_the_end_margin :: proc(t: ^testing.T) {
	input := playhead_base()
	input.audio_active = true

	input.audio_position = input.clip_end - AUDIO_END_MARGIN
	expect_step(t, "audio exactly at the end margin", input, .Advance, 0, false)

	input.audio_position = input.clip_end - AUDIO_END_MARGIN - 0.001
	expect_step(t, "audio just below the end margin", input, .Follow_Audio, input.audio_position, false)
}

@(test)
test_audio_drain_advances_at_the_drain_margin :: proc(t: ^testing.T) {
	input := playhead_base()
	input.audio_active = true
	input.audio_eof = true
	input.audio_buffered = AUDIO_DRAIN_BUFFERED

	input.audio_position = input.clip_end - AUDIO_DRAIN_END_MARGIN
	expect_step(t, "drained audio at the drain margin", input, .Advance, 0, false)

	input.audio_position = input.clip_end - AUDIO_DRAIN_END_MARGIN - 0.001
	expect_step(t, "drained audio short of the drain margin", input, .Stop_Audio, 0, false)
}

@(test)
test_audio_drain_stops_audio_mid_clip :: proc(t: ^testing.T) {
	input := playhead_base()
	input.audio_active = true
	input.audio_eof = true
	input.audio_buffered = 0
	input.audio_position = 3

	expect_step(t, "drained audio mid clip", input, .Stop_Audio, 0, false)
}

@(test)
test_audio_eof_with_a_full_buffer_keeps_following :: proc(t: ^testing.T) {
	input := playhead_base()
	input.audio_active = true
	input.audio_eof = true
	input.audio_buffered = AUDIO_DRAIN_BUFFERED + 0.01
	input.audio_position = input.clip_end - AUDIO_DRAIN_END_MARGIN

	expect_step(t, "eof with buffered audio", input, .Follow_Audio, input.audio_position, false)
}

@(test)
test_audio_restart_backoff :: proc(t: ^testing.T) {
	cases := []struct {
		label:    string,
		starved:  f64,
		buffered: f64,
		since:    f64,
		want:     bool,
	}{
		{"starved past the threshold with an empty buffer after the backoff", 0.16, 0.005, 1.01, true},
		{"starved exactly at the threshold", 0.15, 0.005, 1.01, false},
		{"buffer exactly at the floor", 0.16, 0.01, 1.01, false},
		{"backoff exactly at one second", 0.16, 0.005, 1.0, false},
	}
	for c in cases {
		input := playhead_base()
		input.audio_active = true
		input.audio_position = 3
		input.audio_starved = c.starved
		input.audio_buffered = c.buffered
		input.since_restart = c.since
		expect_step(t, c.label, input, .Follow_Audio, 3, c.want)
	}
}

@(test)
test_pending_start_holds_the_playhead :: proc(t: ^testing.T) {
	input := playhead_base()
	input.audio_active = true
	input.audio_position = 3
	input.pending_start = true
	expect_step(t, "audio pending start", input, .Hold, 0, false)

	input = playhead_base()
	input.pending_start = true
	expect_step(t, "wall clock pending start", input, .Hold, 0, false)

	input = playhead_base()
	input.audio_active = true
	input.audio_position = 0
	input.pending_start = true
	expect_step(t, "audio pending start without a position", input, .Hold, 0, false)
}

@(test)
test_pending_start_still_advances_at_a_boundary :: proc(t: ^testing.T) {
	input := playhead_base()
	input.audio_active = true
	input.pending_start = true

	input.audio_position = input.clip_end - AUDIO_END_MARGIN
	expect_step(t, "audio pending start at the end margin", input, .Advance, 0, false)

	input.audio_eof = true
	input.audio_buffered = 0
	input.audio_position = input.clip_end - AUDIO_DRAIN_END_MARGIN
	expect_step(t, "drained audio pending start at the drain margin", input, .Advance, 0, false)
}

@(test)
test_wall_clock_follows_the_anchor :: proc(t: ^testing.T) {
	cases := []struct {
		label:   string,
		elapsed: f64,
		want:    f64,
	}{
		{"wall clock at the anchor", 0, 2},
		{"wall clock one second in", 1, 3},
		{"wall clock halfway", 2.5, 4.5},
	}
	for c in cases {
		input := playhead_base()
		input.elapsed = c.elapsed
		expect_step(t, c.label, input, .Follow_Wall, c.want, false)
	}
}

@(test)
test_wall_clock_advances_at_the_wall_margin :: proc(t: ^testing.T) {
	input := playhead_base()
	input.play_anchor = input.clip_end - WALL_END_MARGIN
	expect_step(t, "wall clock exactly at the end margin", input, .Advance, 0, false)

	input.play_anchor = input.clip_end - WALL_END_MARGIN - 0.001
	expect_step(t, "wall clock just below the end margin", input, .Follow_Wall, input.play_anchor, false)
}

@(test)
test_wall_clock_clamps_to_the_duration :: proc(t: ^testing.T) {
	input := playhead_base()
	input.clip_end = 20
	input.play_anchor = 9
	input.elapsed = 1
	input.duration = 10

	expect_step(t, "wall clock past the duration", input, .Follow_Wall, 10, false)
}

@(test)
test_audio_without_a_position_falls_back_to_the_wall_clock :: proc(t: ^testing.T) {
	cases := []struct {
		position: f64,
		want:     f64,
	}{
		{0, 3},
		{-0.5, 3},
	}
	for c in cases {
		input := playhead_base()
		input.audio_active = true
		input.audio_position = c.position
		input.elapsed = 1
		expect_step(t, "audio without a position", input, .Follow_Wall, c.want, false)
	}
}

@(test)
test_playhead_sample_prefers_audio_then_the_wall_anchor :: proc(t: ^testing.T) {
	position, ok := playhead_sample(true, true, 4, 2, 1, 0.5, 10)
	testing.expect(t, ok && abs(position - 4) < 1e-9, "an audio position wins")

	position, ok = playhead_sample(true, true, 0, 2, 1, 0.5, 10)
	testing.expect(t, ok && abs(position - 1.5) < 1e-9, "no audio position falls back to the anchor")

	position, ok = playhead_sample(true, false, 0, 0, 30, 1, 10)
	testing.expect(t, ok && abs(position - 10) < 1e-9, "the wall sample clamps to the duration")

	position, ok = playhead_sample(true, true, 4, 6, 1, 0.5, 10)
	testing.expect(t, ok && abs(position - 6) < 1e-9, "the audio sample clamps to the lower bound")

	_, ok = playhead_sample(false, false, 4, 0, 1, 0.5, 10)
	testing.expect(t, !ok, "a paused transport with no audio has no sample")
}
