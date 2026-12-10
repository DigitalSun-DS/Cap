package policy

import "core:strconv"
import "core:strings"

SUITE_PATH :: "src/proxy_gpu/policy"

PROXY_BITRATE_MIN :: u32(2_000_000)
PROXY_BITRATE_MAX :: u32(120_000_000)

proxy_bitrate :: proc(width, height: int, fps_n, fps_d: u32) -> u32 {
	if width <= 0 || height <= 0 || fps_n == 0 || fps_d == 0 {
		return PROXY_BITRATE_MIN
	}
	value := u64(width) * u64(height) * u64(fps_n) / (u64(fps_d) * 4)
	if value < u64(PROXY_BITRATE_MIN) {
		return PROXY_BITRATE_MIN
	}
	if value > u64(PROXY_BITRATE_MAX) {
		return PROXY_BITRATE_MAX
	}
	return u32(value)
}

// Measured 33.415 dB on this synthetic source (2026-12-10); the floor is
// that measurement minus 3 dB.
PROXY_PSNR_FLOOR_DB :: f64(30.4)

keyframe_counts :: proc(output: string) -> (total, keyframes: int) {
	for line in strings.split(output, "\n", context.temp_allocator) {
		value := strings.trim_space(line)
		if value == "" {
			continue
		}
		total += 1
		if value == "1" {
			keyframes += 1
		}
	}
	return total, keyframes
}

Psnr_Status :: enum u8 {
	Ok,
	Missing,
	Malformed,
}

psnr_average :: proc(output: string) -> (value: f64, token: string, status: Psnr_Status) {
	index := strings.index(output, "average:")
	if index < 0 {
		return 0, "", .Missing
	}
	rest := strings.trim_left_space(output[index + len("average:"):])
	if strings.has_prefix(rest, "inf") {
		return 999.0, "inf", .Ok
	}
	end := strings.index(rest, " ")
	token = rest if end < 0 else rest[:end]
	parsed_value, parsed := strconv.parse_f64(token)
	if !parsed {
		return 0, token, .Malformed
	}
	return parsed_value, token, .Ok
}
