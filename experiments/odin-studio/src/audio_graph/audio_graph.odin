package audio_graph

import "core:fmt"
import "core:math"
import "core:strings"

SUITE_PATH :: "src/audio_graph"

RATE :: 48000

Track :: struct {
	path:  string,
	start: f64,
	span:  f64,
	delay: f64,
	gain:  f32,
}

atempo_factors :: proc(speed: f64, out: []f64) -> int {
	if math.is_nan(speed) || math.is_inf(speed) || speed <= 0 || abs(speed - 1) <= 1e-4 {
		return 0
	}
	count := 0
	add :: proc(out: []f64, count: ^int, value: f64) -> bool {
		if count^ >= len(out) {
			return false
		}
		out[count^] = value
		count^ += 1
		return true
	}
	remaining := speed
	// FFmpeg's atempo only accepts factors in 0.5..2.0, so chained factors cover other speeds.
	for remaining < 0.5 {
		if !add(out, &count, 0.5) {
			return 0
		}
		remaining /= 0.5
	}
	for remaining > 2.0 {
		if !add(out, &count, 2.0) {
			return 0
		}
		remaining /= 2.0
	}
	if abs(remaining - 1.0) > 0.0001 {
		if !add(out, &count, remaining) {
			return 0
		}
	}
	return count
}

filter :: proc(speed: f64) -> string {
	factors: [64]f64
	count := atempo_factors(speed, factors[:])
	if count == 0 {
		return ""
	}
	builder := strings.builder_make()
	for factor, index in factors[:count] {
		if index > 0 {
			strings.write_byte(&builder, ',')
		}
		if factor == 2 {
			strings.write_string(&builder, "atempo=2")
		} else if factor == 0.5 {
			strings.write_string(&builder, "atempo=0.5")
		} else {
			fmt.sbprintf(&builder, "atempo=%.6f", factor)
		}
	}
	return strings.to_string(builder)
}

graph :: proc(tracks: []Track, indices: []int, tempo: string, output_span: f64) -> string {
	builder := strings.builder_make()
	for input_index, track_index in indices {
		track := tracks[track_index]
		fmt.sbprintf(
			&builder,
			"[%d:a]aformat=sample_fmts=fltp:sample_rates=%d:channel_layouts=stereo",
			input_index,
			RATE,
		)
		if tempo != "" {
			strings.write_byte(&builder, ',')
			strings.write_string(&builder, tempo)
		}
		if track.gain > 0 && abs(f64(track.gain) - 1) > 0.0001 {
			fmt.sbprintf(&builder, ",volume=%.6f", track.gain)
		}
		if track.delay > 0.0005 {
			delay_ms := max(int(math.round(track.delay * 1000)), 1)
			fmt.sbprintf(&builder, ",adelay=%d|%d", delay_ms, delay_ms)
		}
		if len(indices) > 1 {
			fmt.sbprintf(&builder, "[a%d];", input_index)
		}
	}
	if len(indices) > 1 {
		for input_index in 0 ..< len(indices) {
			fmt.sbprintf(&builder, "[a%d]", input_index)
		}
		fmt.sbprintf(&builder, "amix=inputs=%d:duration=longest:dropout_transition=0:normalize=0,", len(indices))
		fmt.sbprintf(&builder, "apad=whole_dur=%.6f,atrim=0:%.6f[mix]", output_span, output_span)
	} else {
		fmt.sbprintf(&builder, ",apad=whole_dur=%.6f,atrim=0:%.6f[mix]", output_span, output_span)
	}
	return strings.to_string(builder)
}
