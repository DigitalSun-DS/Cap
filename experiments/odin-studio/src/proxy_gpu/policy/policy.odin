package policy

import "core:fmt"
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

// Measured 45.813 dB on this synthetic source (2026-12-10); the floor is
// that measurement minus 3 dB.
PROXY_PSNR_FLOOR_DB_X264 :: f64(42.8)

PROXY_X264_PRESET :: "veryfast"
PROXY_X264_CRF :: 18

Proxy_Encoder :: enum {
	X264,
	MF,
}

@(private)
normalized_proxy_encoder_name :: proc(name: string) -> string {
	return strings.to_lower(strings.trim_space(name), context.temp_allocator)
}

parse_proxy_encoder :: proc(name: string) -> Proxy_Encoder {
	switch normalized_proxy_encoder_name(name) {
	case "mf", "h264_mf":
		return .MF
	case "x264", "libx264":
		return .X264
	}
	return .X264
}

proxy_encoder_recognized :: proc(value: string) -> bool {
	switch normalized_proxy_encoder_name(value) {
	case "", "mf", "h264_mf", "x264", "libx264":
		return true
	}
	return false
}

proxy_encoder_name :: proc(enc: Proxy_Encoder) -> string {
	switch enc {
	case .MF:
		return "mf"
	case .X264:
		return "x264"
	}
	return "x264"
}

proxy_encoder_name_for :: proc(value: string) -> string {
	return proxy_encoder_name(parse_proxy_encoder(value))
}

libx264_missing :: proc(stderr: string) -> bool {
	lowered := strings.to_lower(stderr, context.temp_allocator)
	return strings.contains(lowered, "unknown encoder") ||
		strings.contains(lowered, "encoder 'libx264' not found")
}

free_owned_argv :: proc(argv: []string) {
	for arg in argv {
		delete(arg)
	}
	delete(argv)
}

@(private)
clone_arg :: proc(value: string) -> string {
	return strings.clone(value)
}

x264_proxy_args :: proc(ffmpeg, source, staging: string, w, h: int) -> []string {
	argv := make([]string, 22)
	argv[0] = clone_arg(ffmpeg)
	argv[1] = clone_arg("-y")
	argv[2] = clone_arg("-v")
	argv[3] = clone_arg("error")
	argv[4] = clone_arg("-progress")
	argv[5] = clone_arg("pipe:2")
	argv[6] = clone_arg("-i")
	argv[7] = clone_arg(source)
	argv[8] = clone_arg("-an")
	argv[9] = clone_arg("-vf")
	argv[10] = fmt.aprintf("scale=%d:%d", w, h)
	argv[11] = clone_arg("-c:v")
	argv[12] = clone_arg("libx264")
	argv[13] = clone_arg("-preset")
	argv[14] = clone_arg(PROXY_X264_PRESET)
	argv[15] = clone_arg("-crf")
	argv[16] = fmt.aprintf("%d", PROXY_X264_CRF)
	argv[17] = clone_arg("-g")
	argv[18] = clone_arg("1")
	argv[19] = clone_arg("-pix_fmt")
	argv[20] = clone_arg("yuv420p")
	argv[21] = clone_arg(staging)
	return argv
}

media_duration_args :: proc(ffprobe, source: string) -> []string {
	argv := make([]string, 8)
	argv[0] = clone_arg(ffprobe)
	argv[1] = clone_arg("-v")
	argv[2] = clone_arg("error")
	argv[3] = clone_arg("-show_entries")
	argv[4] = clone_arg("format=duration")
	argv[5] = clone_arg("-of")
	argv[6] = clone_arg("csv=p=0")
	argv[7] = clone_arg(source)
	return argv
}

@(private)
progress_int_value :: proc(line, prefix: string) -> (value: int, ok: bool) {
	text := strings.trim_space(line)
	if !strings.has_prefix(text, prefix) {
		return 0, false
	}
	token := strings.trim_space(text[len(prefix):])
	if token == "" {
		return 0, false
	}
	parsed, parsed_ok := strconv.parse_int(token)
	if !parsed_ok || parsed < 0 {
		return 0, false
	}
	return parsed, true
}

progress_frame :: proc(line: string) -> (frame: int, ok: bool) {
	return progress_int_value(line, "frame=")
}

progress_out_time_ms :: proc(line: string) -> (ms: int, ok: bool) {
	return progress_int_value(line, "out_time_ms=")
}

progress_out_us :: proc(line: string) -> (us: int, ok: bool) {
	if value, value_ok := progress_int_value(line, "out_time_us="); value_ok {
		return value, true
	}
	return progress_int_value(line, "out_time_ms=")
}

parse_duration_s :: proc(text: string) -> (value: f64, ok: bool) {
	trimmed := strings.trim_space(text)
	if trimmed == "" {
		return 0, false
	}
	end := strings.index_any(trimmed, " \t\r\n")
	token := trimmed if end < 0 else trimmed[:end]
	if token == "" || token == "N/A" {
		return 0, false
	}
	parsed, parsed_ok := strconv.parse_f64(token)
	if !parsed_ok || parsed < 0 {
		return 0, false
	}
	return parsed, true
}

keyframe_counts :: proc(output: string) -> (total, keyframes: int) {
	for line in strings.split(output, "\n", context.temp_allocator) {
		value := strings.trim_space(line)
		if value == "" {
			continue
		}
		total += 1
		if strings.trim_right(value, ",") == "1" {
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
