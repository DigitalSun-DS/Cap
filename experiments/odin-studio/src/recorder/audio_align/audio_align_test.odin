package audio_align

import "core:testing"

@(test)
test_audio_align_positive_lead_pads_with_silence :: proc(t: ^testing.T) {
	samples := []i16{100, -200, 300, -400}
	aligned, allocated := audio_align(samples, 1, 2)
	defer delete(aligned)

	testing.expect(t, allocated, "a positive lead must allocate")
	testing.expectf(t, len(aligned) == 6, "aligned length %d, want 6", len(aligned))
	testing.expectf(
		t,
		aligned[0] == 0 && aligned[1] == 0,
		"the lead must be silence, got %d, %d",
		aligned[0],
		aligned[1],
	)
	for sample, i in samples {
		testing.expectf(t, aligned[2 + i] == sample, "sample %d moved", i)
	}
}

@(test)
test_audio_align_negative_lead_trims_without_allocating :: proc(t: ^testing.T) {
	samples := []i16{1, 2, 3, 4, 5, 6}
	aligned, allocated := audio_align(samples, -1, 2)

	testing.expect(t, !allocated, "a negative lead must not allocate")
	testing.expectf(t, len(aligned) == 4, "aligned length %d, want 4", len(aligned))
	for value, i in aligned {
		testing.expectf(t, value == samples[2 + i], "sample %d is %d", i, value)
	}
	testing.expect(
		t,
		raw_data(aligned) == raw_data(samples[2:]),
		"the trimmed slice must view the original samples",
	)
}

@(test)
test_audio_align_zero_lead_is_a_no_op :: proc(t: ^testing.T) {
	samples := []i16{7, 8, 9}
	aligned, allocated := audio_align(samples, 0, 2)

	testing.expect(t, !allocated, "a zero lead must not allocate")
	testing.expect_value(t, len(aligned), len(samples))
	testing.expect(t, raw_data(aligned) == raw_data(samples), "the samples must be returned as-is")
	testing.expect(t, aligned[1] == 8, "the samples must not move")
}

@(test)
test_audio_align_lead_beyond_samples_trims_to_empty :: proc(t: ^testing.T) {
	samples := []i16{1, 2, 3}
	aligned, allocated := audio_align(samples, -5, 1)

	testing.expect(t, !allocated, "over-trimming must not allocate")
	testing.expect_value(t, len(aligned), 0)
}

@(test)
test_audio_lead_frames_converts_nanoseconds_at_48k :: proc(t: ^testing.T) {
	testing.expect_value(t, audio_lead_frames(500_000_000, 0), 24000)
	testing.expect_value(t, audio_lead_frames(1_000_000_000, 100_000_000), 43200)
	testing.expect_value(t, audio_lead_frames(1_000, 0), 0)
}

@(test)
test_audio_lead_frames_zero_offset_is_zero :: proc(t: ^testing.T) {
	testing.expect_value(t, audio_lead_frames(0, 0), 0)
	testing.expect_value(t, audio_lead_frames(0, 1_000_000_000), 0)
}

@(test)
test_audio_start_ms_subtracts_pre_roll :: proc(t: ^testing.T) {
	testing.expect_value(t, audio_start_ms(250_000_000, 50_000_000), 200.0)
}

@(test)
test_audio_start_ms_zero_offset_is_zero :: proc(t: ^testing.T) {
	testing.expect_value(t, audio_start_ms(0, 0), 0.0)
	testing.expect_value(t, audio_start_ms(0, 50_000_000), 0.0)
}

@(test)
test_mix_mic_system_averages_overlapping_frames :: proc(t: ^testing.T) {
	mic := []i16{100}
	system := []i16{1000, 2000, 3000, 4000}
	mixed := mix_mic_system(mic, system)
	defer delete(mixed)

	expected := [?]i16{550, 1050, 3000, 4000}
	testing.expect_value(t, len(mixed), len(expected))
	for want, i in expected {
		testing.expectf(t, mixed[i] == want, "sample %d is %d, want %d", i, mixed[i], want)
	}
}
