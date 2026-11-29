package session_state

import "core:testing"

stop_input :: proc() -> Stop_Input {
	return {
		fps = 30,
		encoded_frames = 90,
		sample_rate = 48000,
		mic_channels = 1,
		system_channels = 2,
		mic_samples = 1000,
		system_samples = 0,
		mic_limit = 28_800_000,
		system_limit = 57_600_000,
		mic_aligned_samples = 1000,
		system_aligned_samples = 0,
	}
}

@(test)
test_output_size_identity_below_cap :: proc(t: ^testing.T) {
	w, h := output_size(1920, 1080, 1080)
	testing.expect_value(t, w, 1920)
	testing.expect_value(t, h, 1080)
}

@(test)
test_output_size_uncapped_rounds_down_to_even :: proc(t: ^testing.T) {
	w, h := output_size(1921, 1081, 0)
	testing.expect_value(t, w, 1920)
	testing.expect_value(t, h, 1080)

	big_w, big_h := output_size(2560, 1440, 2000)
	testing.expect_value(t, big_w, 2560)
	testing.expect_value(t, big_h, 1440)
}

@(test)
test_output_size_caps_height_and_keeps_aspect :: proc(t: ^testing.T) {
	w, h := output_size(2560, 1440, 720)
	testing.expect_value(t, w, 1280)
	testing.expect_value(t, h, 720)
}

@(test)
test_output_size_cap_rounds_both_axes_down_to_even :: proc(t: ^testing.T) {
	w, h := output_size(1921, 1081, 541)
	testing.expect_value(t, h, 540)
	testing.expect_value(t, w, 958)
}

@(test)
test_output_size_rejects_tiny_sources :: proc(t: ^testing.T) {
	sources := [?][2]int{{1, 1080}, {1920, 1}, {0, 0}, {-4, 1080}, {1920, -4}}
	for source in sources {
		w, h := output_size(source[0], source[1], 0)
		testing.expectf(
			t,
			w == 0 && h == 0,
			"source %dx%d produced %dx%d",
			source[0],
			source[1],
			w,
			h,
		)
	}
}

@(test)
test_output_size_negative_cap_is_no_cap :: proc(t: ^testing.T) {
	w, h := output_size(1920, 1080, -5)
	testing.expect_value(t, w, 1920)
	testing.expect_value(t, h, 1080)
}

@(test)
test_start_plan_defaults :: proc(t: ^testing.T) {
	plan := start_plan({fps = 30, max_height = 0})
	testing.expect(t, plan.ok, "an inactive session must start")
	testing.expect_value(t, plan.err, "")
	testing.expect_value(t, plan.fps, 30)
	testing.expect_value(t, plan.max_height, 0)
}

@(test)
test_start_plan_clamps_fps :: proc(t: ^testing.T) {
	clamp_cases := [?][2]int{{0, 1}, {-24, 1}, {1, 1}, {120, 120}, {300, 120}}
	for clamp_case in clamp_cases {
		plan := start_plan({fps = clamp_case[0]})
		testing.expectf(
			t,
			plan.fps == clamp_case[1],
			"fps %d planned as %d, want %d",
			clamp_case[0],
			plan.fps,
			clamp_case[1],
		)
	}
}

@(test)
test_start_plan_negative_max_height_becomes_zero :: proc(t: ^testing.T) {
	plan := start_plan({fps = 60, max_height = -1})
	testing.expect(t, plan.ok, "a negative cap is not an error")
	testing.expect_value(t, plan.max_height, 0)
}

@(test)
test_start_plan_rejects_already_recording :: proc(t: ^testing.T) {
	plan := start_plan({fps = 60, max_height = 720, active = true})
	testing.expect(t, !plan.ok, "an active session cannot start again")
	testing.expect_value(t, plan.err, "already recording")
	testing.expect_value(t, plan.fps, 0)
	testing.expect_value(t, plan.max_height, 0)
}

@(test)
test_stop_plan_mic_only_uses_mono_channels :: proc(t: ^testing.T) {
	plan := stop_plan(stop_input())
	testing.expect_value(t, plan.max_samples, 144000)
	testing.expect_value(t, plan.channels, u16(1))
	testing.expect(t, !plan.use_system_mix, "no system audio means no mix")
	testing.expect(t, plan.has_audio, "captured mic samples are audio")
	testing.expect_value(t, plan.note, "")
}

@(test)
test_stop_plan_system_audio_uses_system_channels :: proc(t: ^testing.T) {
	input := stop_input()
	input.system_samples = 2000
	input.system_aligned_samples = 2000
	plan := stop_plan(input)

	testing.expect_value(t, plan.max_samples, 288000)
	testing.expect_value(t, plan.channels, u16(2))
	testing.expect(t, plan.use_system_mix, "system audio enables the mix")
	testing.expect(t, plan.has_audio, "the mixed buffer is audio")
	testing.expect_value(t, plan.note, "")
}

@(test)
test_stop_plan_one_sample_is_not_audio :: proc(t: ^testing.T) {
	sample_counts := [?]int{0, 1}
	for samples in sample_counts {
		input := stop_input()
		input.mic_samples = samples
		input.mic_aligned_samples = samples
		plan := stop_plan(input)
		testing.expectf(t, !plan.has_audio, "%d mic samples planned as audio", samples)
	}
}

@(test)
test_stop_plan_mix_length_follows_longer_source :: proc(t: ^testing.T) {
	input := stop_input()
	input.mic_aligned_samples = 10
	input.system_samples = 400
	input.system_aligned_samples = 400
	plan := stop_plan(input)

	testing.expect(t, plan.use_system_mix, "system audio enables the mix")
	testing.expect_value(t, plan.channels, u16(2))
	testing.expect_value(t, plan.max_samples, 288000)
}

@(test)
test_stop_plan_note_precedence :: proc(t: ^testing.T) {
	capture := stop_input()
	capture.capture_error = "capture stopped"
	testing.expect_value(t, stop_plan(capture).note, "capture stopped")

	mic := stop_input()
	mic.mic_samples = mic.mic_limit
	testing.expect_value(t, stop_plan(mic).note, MIC_LIMIT_NOTE)

	system := stop_input()
	system.system_samples = system.system_limit
	testing.expect_value(t, stop_plan(system).note, SYSTEM_LIMIT_NOTE)

	both_limited := stop_input()
	both_limited.mic_samples = both_limited.mic_limit
	both_limited.system_samples = both_limited.system_limit
	testing.expect_value(t, stop_plan(both_limited).note, SYSTEM_LIMIT_NOTE)

	all_notes := stop_input()
	all_notes.capture_error = "capture stopped"
	all_notes.mic_samples = all_notes.mic_limit
	all_notes.system_samples = all_notes.system_limit
	testing.expect_value(t, stop_plan(all_notes).note, SYSTEM_LIMIT_NOTE)

	capture_and_mic := stop_input()
	capture_and_mic.capture_error = "capture stopped"
	capture_and_mic.mic_samples = capture_and_mic.mic_limit
	testing.expect_value(t, stop_plan(capture_and_mic).note, MIC_LIMIT_NOTE)
}

@(test)
test_stop_plan_note_text_matches_the_ui :: proc(t: ^testing.T) {
	testing.expect_value(t, MIC_LIMIT_NOTE, "microphone stopped at the 10-minute buffer limit")
	testing.expect_value(t, SYSTEM_LIMIT_NOTE, "system audio stopped at the 10-minute buffer limit")
}

@(test)
test_stop_plan_zero_encoded_frames_has_no_audio :: proc(t: ^testing.T) {
	input := stop_input()
	input.encoded_frames = 0
	input.mic_samples = 0
	input.mic_aligned_samples = 0
	plan := stop_plan(input)

	testing.expect_value(t, plan.max_samples, 0)
	testing.expect(t, !plan.has_audio, "no frames and no samples is silent")
}

@(test)
test_stop_plan_zero_max_samples_keeps_every_sample :: proc(t: ^testing.T) {
	input := stop_input()
	input.encoded_frames = 0
	plan := stop_plan(input)

	testing.expect_value(t, plan.max_samples, 0)
	testing.expect(t, plan.has_audio, "an uncapped trim keeps the samples")
}

@(test)
test_trimmed_samples :: proc(t: ^testing.T) {
	testing.expect_value(t, trimmed_samples(100, 0), 100)
	testing.expect_value(t, trimmed_samples(100, -1), 100)
	testing.expect_value(t, trimmed_samples(100, 40), 40)
	testing.expect_value(t, trimmed_samples(100, 400), 100)
	testing.expect_value(t, trimmed_samples(0, 0), 0)
	testing.expect_value(t, trimmed_samples(0, 400), 0)
}

@(test)
test_start_note_prefers_the_system_error :: proc(t: ^testing.T) {
	testing.expect_value(t, start_note("mic unavailable", ""), "mic unavailable")
	testing.expect_value(t, start_note("", "system unavailable"), "system unavailable")
	testing.expect_value(t, start_note("mic unavailable", "system unavailable"), "system unavailable")
	testing.expect_value(t, start_note("", ""), "")
}
