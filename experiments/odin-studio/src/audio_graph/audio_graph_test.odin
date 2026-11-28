package audio_graph

import "core:math"
import "core:testing"

expect_text :: proc(t: ^testing.T, actual, expected, label: string) {
	testing.expectf(t, actual == expected, "%s: got %q, want %q", label, actual, expected)
}

expect_factors :: proc(t: ^testing.T, speed: f64, want: []f64) {
	out: [8]f64
	count := atempo_factors(speed, out[:])
	testing.expectf(t, count == len(want), "speed %v: got %d factors, want %d", speed, count, len(want))
	if count != len(want) {
		return
	}
	for value, index in want {
		testing.expectf(t, out[index] == value, "speed %v factor %d: got %v, want %v", speed, index, out[index], value)
	}
}

@(test)
test_atempo_factors_match_the_chained_rule :: proc(t: ^testing.T) {
	expect_factors(t, 0.25, []f64{0.5, 0.5})
	expect_factors(t, 0.5, []f64{0.5})
	expect_factors(t, 1, []f64{})
	expect_factors(t, 1.5, []f64{1.5})
	expect_factors(t, 2, []f64{2})
	expect_factors(t, 3, []f64{2, 1.5})
	expect_factors(t, 8, []f64{2, 2, 2})
}

@(test)
test_atempo_factors_multiply_to_speed :: proc(t: ^testing.T) {
	for speed in ([]f64{0.25, 0.5, 1.5, 2, 3, 8}) {
		out: [8]f64
		count := atempo_factors(speed, out[:])
		testing.expect(t, count > 0, "a valid speed produces factors")
		product := 1.0
		for factor in out[:count] {
			product *= factor
		}
		testing.expectf(t, abs(product - speed) <= 1e-9, "speed %v: factors multiply to %v", speed, product)
	}
}

@(test)
test_atempo_factors_reject_invalid_speeds :: proc(t: ^testing.T) {
	out: [8]f64
	for speed in ([]f64{0, -1, 1, 1.00001, math.nan_f64(), math.inf_f64(1)}) {
		testing.expectf(t, atempo_factors(speed, out[:]) == 0, "speed %v produces no factors", speed)
	}
}

@(test)
test_atempo_factors_require_output_room :: proc(t: ^testing.T) {
	testing.expect(t, atempo_factors(4, nil) == 0, "an empty slice rejects the factors")
	out: [2]f64
	testing.expect(t, atempo_factors(8, out[:]) == 0, "a short slice rejects the factors")
	testing.expect(t, atempo_factors(0.25, out[:]) == 2, "a two factor speed fits")
}

@(test)
test_filter_formats_atempo_tokens :: proc(t: ^testing.T) {
	slow := filter(0.25)
	defer delete(slow)
	expect_text(t, slow, "atempo=0.5,atempo=0.5", "slow speed")

	normal := filter(1)
	defer delete(normal)
	expect_text(t, normal, "", "normal speed")

	fast := filter(3)
	defer delete(fast)
	expect_text(t, fast, "atempo=2,atempo=1.500000", "fast speed")

	invalid := filter(0)
	defer delete(invalid)
	expect_text(t, invalid, "", "invalid speed")
}

@(test)
test_graph_single_track_applies_gain_and_delay :: proc(t: ^testing.T) {
	tracks := []Track{{path = "a.mp4", span = 2, delay = 0.25, gain = 0.5}}
	text := graph(tracks, []int{0}, "", 2)
	defer delete(text)
	expect_text(
		t,
		text,
		"[0:a]aformat=sample_fmts=fltp:sample_rates=48000:channel_layouts=stereo,volume=0.500000,adelay=250|250,apad=whole_dur=2.000000,atrim=0:2.000000[mix]",
		"single track",
	)
}

@(test)
test_graph_single_track_omits_unity_gain_and_guards_delay :: proc(t: ^testing.T) {
	unity := []Track{{path = "a.mp4", span = 1, delay = 0.0014, gain = 1}}
	text := graph(unity, []int{0}, "", 1)
	expect_text(
		t,
		text,
		"[0:a]aformat=sample_fmts=fltp:sample_rates=48000:channel_layouts=stereo,adelay=1|1,apad=whole_dur=1.000000,atrim=0:1.000000[mix]",
		"unity gain and rounded delay",
	)
	delete(text)

	tiny := []Track{{path = "a.mp4", span = 1, delay = 0.0004, gain = 1}}
	text = graph(tiny, []int{0}, "", 1)
	defer delete(text)
	expect_text(
		t,
		text,
		"[0:a]aformat=sample_fmts=fltp:sample_rates=48000:channel_layouts=stereo,apad=whole_dur=1.000000,atrim=0:1.000000[mix]",
		"delay below the threshold is dropped",
	)
}

@(test)
test_graph_multiple_tracks_mixes_labelled_inputs :: proc(t: ^testing.T) {
	tracks := []Track {
		{path = "a.mp4", span = 3, delay = 0.1, gain = 0.5},
		{path = "b.mp4", span = 3, gain = 1},
	}
	text := graph(tracks, []int{0, 1}, "atempo=2", 3)
	defer delete(text)
	expect_text(
		t,
		text,
		"[0:a]aformat=sample_fmts=fltp:sample_rates=48000:channel_layouts=stereo,atempo=2,volume=0.500000,adelay=100|100[a0];[1:a]aformat=sample_fmts=fltp:sample_rates=48000:channel_layouts=stereo,atempo=2[a1];[a0][a1]amix=inputs=2:duration=longest:dropout_transition=0:normalize=0,apad=whole_dur=3.000000,atrim=0:3.000000[mix]",
		"multi track",
	)
}
