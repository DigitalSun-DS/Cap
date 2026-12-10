package policy

import "core:testing"

@(test)
test_proxy_bitrate_quarter_bit_per_pixel_frame_clamped :: proc(t: ^testing.T) {
	testing.expect_value(t, proxy_bitrate(320, 180, 30, 1), PROXY_BITRATE_MIN)
	testing.expect_value(t, proxy_bitrate(1920, 1080, 60, 1), u32(31_104_000))
	testing.expect_value(t, proxy_bitrate(1920, 1080, 30000, 1001), u32(15_536_463))
	testing.expect_value(t, proxy_bitrate(3840, 2160, 240, 1), PROXY_BITRATE_MAX)
	testing.expect_value(t, proxy_bitrate(0, 180, 30, 1), PROXY_BITRATE_MIN)
	testing.expect_value(t, proxy_bitrate(320, 180, 0, 1), PROXY_BITRATE_MIN)
	testing.expect_value(t, proxy_bitrate(320, 180, 30, 0), PROXY_BITRATE_MIN)
	testing.expect_value(t, proxy_bitrate(-1920, 1080, 60, 1), PROXY_BITRATE_MIN)
	testing.expect_value(t, proxy_bitrate(1920, -1080, 60, 1), PROXY_BITRATE_MIN)
}

@(test)
test_keyframe_counts_reads_ffprobe_csv_flags :: proc(t: ^testing.T) {
	total, keyframes := keyframe_counts("1\n0\n0\n0\n1\n")
	testing.expectf(t, total == 5 && keyframes == 2, "long-GOP flags, got %d of %d", keyframes, total)

	total, keyframes = keyframe_counts("1\n1\n1\n")
	testing.expectf(t, total == 3 && keyframes == 3, "all-intra flags, got %d of %d", keyframes, total)

	total, keyframes = keyframe_counts(" 1 \r\n\n0\n  \n1")
	testing.expectf(t, total == 3 && keyframes == 2, "blank lines are skipped, got %d of %d", keyframes, total)

	total, keyframes = keyframe_counts("")
	testing.expectf(t, total == 0 && keyframes == 0, "empty output counts nothing, got %d of %d", keyframes, total)

	total, keyframes = keyframe_counts("yes\ntrue\n")
	testing.expectf(t, total == 2 && keyframes == 0, "only a literal 1 is a keyframe, got %d of %d", keyframes, total)

	total, keyframes = keyframe_counts("1,\n1\n0\n")
	testing.expectf(t, total == 3 && keyframes == 2, "a trailing csv comma still counts as a keyframe, got %d of %d", keyframes, total)
}

@(test)
test_psnr_average_reads_ffmpeg_summary :: proc(t: ^testing.T) {
	output := "[Parsed_psnr_2 @ 000001f0] PSNR y:33.42 u:40.10 v:41.00 average:33.415 min:30.10 max:36.20\n"
	value, token, status := psnr_average(output)
	testing.expectf(t, status == .Ok && value == 33.415, "summary average, got %v (%v)", value, status)

	value, token, status = psnr_average("PSNR y:inf u:inf v:inf average:inf min:inf max:inf")
	testing.expectf(t, status == .Ok && value == 999.0, "an infinite average maps to 999, got %v (%v)", value, status)

	value, token, status = psnr_average("average:33.415")
	testing.expectf(
		t,
		status == .Ok && value == 33.415 && token == "33.415",
		"an average at end of output parses, got %v %q (%v)",
		value,
		token,
		status,
	)

	value, _, status = psnr_average("no psnr summary here")
	testing.expectf(t, status == .Missing && value == 0, "a missing average is Missing, got %v (%v)", value, status)

	value, token, status = psnr_average("average:abc min:1.0")
	testing.expectf(
		t,
		status == .Malformed && value == 0 && token == "abc",
		"a malformed average is Malformed, got %v %q (%v)",
		value,
		token,
		status,
	)
}

@(test)
test_parse_proxy_encoder_defaults_to_x264_unless_mf_named :: proc(t: ^testing.T) {
	testing.expect_value(t, parse_proxy_encoder(""), Proxy_Encoder.X264)
	testing.expect_value(t, parse_proxy_encoder("x264"), Proxy_Encoder.X264)
	testing.expect_value(t, parse_proxy_encoder("libx264"), Proxy_Encoder.X264)
	testing.expect_value(t, parse_proxy_encoder("X264"), Proxy_Encoder.X264)
	testing.expect_value(t, parse_proxy_encoder("LIBX264"), Proxy_Encoder.X264)
	testing.expect_value(t, parse_proxy_encoder("mf"), Proxy_Encoder.MF)
	testing.expect_value(t, parse_proxy_encoder("h264_mf"), Proxy_Encoder.MF)
	testing.expect_value(t, parse_proxy_encoder("MF"), Proxy_Encoder.MF)
	testing.expect_value(t, parse_proxy_encoder("H264_MF"), Proxy_Encoder.MF)
	testing.expect_value(t, parse_proxy_encoder("nvenc"), Proxy_Encoder.X264)
	testing.expect_value(t, parse_proxy_encoder("unknown-encoder"), Proxy_Encoder.X264)
	testing.expect_value(t, parse_proxy_encoder("  mf  "), Proxy_Encoder.MF)
}

@(test)
test_proxy_encoder_name_is_stable :: proc(t: ^testing.T) {
	testing.expect_value(t, proxy_encoder_name(.X264), "x264")
	testing.expect_value(t, proxy_encoder_name(.MF), "mf")
}

@(test)
test_proxy_encoder_x264_is_the_zero_value :: proc(t: ^testing.T) {
	zero: Proxy_Encoder
	testing.expect_value(t, zero, Proxy_Encoder.X264)
	testing.expectf(t, Proxy_Encoder.MF != Proxy_Encoder.X264, "MF must differ from the X264 zero value")
}

@(test)
test_proxy_encoder_recognized_table :: proc(t: ^testing.T) {
	testing.expect(t, proxy_encoder_recognized(""), "empty is the recognized default")
	testing.expect(t, proxy_encoder_recognized("mf"), "mf")
	testing.expect(t, proxy_encoder_recognized("h264_mf"), "h264_mf")
	testing.expect(t, proxy_encoder_recognized("x264"), "x264")
	testing.expect(t, proxy_encoder_recognized("libx264"), "libx264")
	testing.expect(t, proxy_encoder_recognized(" MF "), "trimmed uppercase mf")
	testing.expect(t, proxy_encoder_recognized("X264"), "uppercase x264")
	testing.expect(t, proxy_encoder_recognized("  "), "blank trims to the empty default")
	testing.expectf(t, !proxy_encoder_recognized("nvenc"), "nvenc is not a proxy encoder name")
	testing.expectf(t, !proxy_encoder_recognized("h264_nvenc"), "h264_nvenc is not recognized")
	testing.expectf(t, !proxy_encoder_recognized("unknown-encoder"), "unknown names are not recognized")
}

@(test)
test_proxy_encoder_name_for_normalizes_like_parse :: proc(t: ^testing.T) {
	testing.expect_value(t, proxy_encoder_name_for(""), "x264")
	testing.expect_value(t, proxy_encoder_name_for("mf"), "mf")
	testing.expect_value(t, proxy_encoder_name_for("garbage"), "x264")
	testing.expect_value(t, proxy_encoder_name_for("H264_MF"), "mf")
	testing.expect_value(t, proxy_encoder_name_for("libx264"), "x264")
	testing.expect_value(t, proxy_encoder_name_for("  mf  "), "mf")
}

@(test)
test_libx264_missing_matches_ffmpeg_absence_wording :: proc(t: ^testing.T) {
	testing.expect(t, libx264_missing("Unknown encoder 'libx264'"), "unknown encoder wording")
	testing.expect(t, libx264_missing("Encoder 'libx264' not found"), "encoder not found wording")
	testing.expect(t, libx264_missing("unknown encoder 'libx264'"), "lowercase unknown encoder")
	testing.expect(t, libx264_missing("ENCODER 'LIBX264' NOT FOUND"), "uppercase not-found wording")
	testing.expect(t, libx264_missing("... Unknown Encoder 'libx264' ..."), "embedded wording")
	testing.expectf(t, !libx264_missing(""), "empty output is not absence")
	testing.expectf(t, !libx264_missing("some other encode error"), "unrelated failure is not absence")
	testing.expectf(t, !libx264_missing("Encoder 'aac' not found"), "a different missing encoder is not libx264 absence")
}

@(test)
test_x264_proxy_args_matches_measured_leg :: proc(t: ^testing.T) {
	argv := x264_proxy_args("ffmpeg", "source.mp4", "staging.mp4", 320, 180)
	defer free_owned_argv(argv)
	expected := []string {
		"ffmpeg",
		"-y",
		"-v",
		"error",
		"-progress",
		"pipe:2",
		"-i",
		"source.mp4",
		"-an",
		"-vf",
		"scale=320:180",
		"-c:v",
		"libx264",
		"-preset",
		"veryfast",
		"-crf",
		"18",
		"-g",
		"1",
		"-pix_fmt",
		"yuv420p",
		"staging.mp4",
	}
	if len(argv) != len(expected) {
		testing.expectf(t, false, "argv length %d != %d (%v)", len(argv), len(expected), argv)
		return
	}
	for want, index in expected {
		testing.expectf(t, argv[index] == want, "argv[%d]=%q want %q", index, argv[index], want)
	}
	testing.expect_value(t, PROXY_X264_PRESET, "veryfast")
	testing.expect_value(t, PROXY_X264_CRF, 18)
}

@(test)
test_media_duration_args_matches_ffprobe_probe :: proc(t: ^testing.T) {
	argv := media_duration_args("ffprobe", "source.mp4")
	defer free_owned_argv(argv)
	expected := []string {
		"ffprobe",
		"-v",
		"error",
		"-show_entries",
		"format=duration",
		"-of",
		"csv=p=0",
		"source.mp4",
	}
	if len(argv) != len(expected) {
		testing.expectf(t, false, "argv length %d != %d (%v)", len(argv), len(expected), argv)
		return
	}
	for want, index in expected {
		testing.expectf(t, argv[index] == want, "argv[%d]=%q want %q", index, argv[index], want)
	}
}

@(test)
test_progress_parsers_read_ffmpeg_progress_lines :: proc(t: ^testing.T) {
	frame, ok := progress_frame("frame=42")
	testing.expectf(t, ok && frame == 42, "frame line, got %d (%v)", frame, ok)

	frame, ok = progress_frame("  frame=7\r")
	testing.expectf(t, ok && frame == 7, "frame line with ws, got %d (%v)", frame, ok)

	_, ok = progress_frame("frame=")
	testing.expectf(t, !ok, "empty frame value is malformed")
	_, ok = progress_frame("frame=abc")
	testing.expectf(t, !ok, "non-numeric frame is malformed")
	_, ok = progress_frame("frame=-3")
	testing.expectf(t, !ok, "negative frame is malformed")
	_, ok = progress_frame("fps=30")
	testing.expectf(t, !ok, "unrelated line is not a frame")
	_, ok = progress_frame("")
	testing.expectf(t, !ok, "empty line is not a frame")

	ms, ms_ok := progress_out_time_ms("out_time_ms=966732")
	testing.expectf(t, ms_ok && ms == 966732, "out_time_ms line, got %d (%v)", ms, ms_ok)

	ms, ms_ok = progress_out_time_ms("out_time=00:00:00.966732")
	testing.expectf(t, !ms_ok && ms == 0, "out_time text is not out_time_ms, got %d (%v)", ms, ms_ok)
	_, ms_ok = progress_out_time_ms("out_time_ms=")
	testing.expectf(t, !ms_ok, "empty out_time_ms is malformed")
	_, ms_ok = progress_out_time_ms("out_time_ms=1.5")
	testing.expectf(t, !ms_ok, "fractional out_time_ms is malformed")
	_, ms_ok = progress_out_time_ms("out_time_ms=-1")
	testing.expectf(t, !ms_ok, "negative out_time_ms is malformed")
}

@(test)
test_progress_out_us_reads_both_time_prefixes :: proc(t: ^testing.T) {
	us, ok := progress_out_us("out_time_us=966732")
	testing.expectf(t, ok && us == 966732, "out_time_us line, got %d (%v)", us, ok)

	us, ok = progress_out_us("out_time_ms=966732")
	testing.expectf(t, ok && us == 966732, "out_time_ms line reads as microseconds, got %d (%v)", us, ok)

	us, ok = progress_out_us("  out_time_us=7\r")
	testing.expectf(t, ok && us == 7, "out_time_us with ws, got %d (%v)", us, ok)

	_, ok = progress_out_us("out_time_us=")
	testing.expectf(t, !ok, "empty out_time_us is malformed")
	_, ok = progress_out_us("out_time_us=1.5")
	testing.expectf(t, !ok, "fractional out_time_us is malformed")
	_, ok = progress_out_us("out_time_us=-1")
	testing.expectf(t, !ok, "negative out_time_us is malformed")
	_, ok = progress_out_us("out_time_ms=abc")
	testing.expectf(t, !ok, "non-numeric out_time_ms is malformed")
	_, ok = progress_out_us("out_time=00:00:00.966732")
	testing.expectf(t, !ok, "out_time text is neither prefix")
	_, ok = progress_out_us("frame=42")
	testing.expectf(t, !ok, "frame line is not a time line")
	_, ok = progress_out_us("")
	testing.expectf(t, !ok, "empty line is not a time line")
}

@(test)
test_parse_duration_s_reads_first_token :: proc(t: ^testing.T) {
	value, ok := parse_duration_s("1.000000\n")
	testing.expectf(t, ok && value == 1.0, "trailing newline, got %v (%v)", value, ok)

	value, ok = parse_duration_s(" 12.5 \r\n")
	testing.expectf(t, ok && value == 12.5, "surrounding ws, got %v (%v)", value, ok)

	value, ok = parse_duration_s("3.25 extra garbage\n")
	testing.expectf(t, ok && value == 3.25, "first token wins, got %v (%v)", value, ok)

	_, ok = parse_duration_s("")
	testing.expectf(t, !ok, "empty is malformed")
	_, ok = parse_duration_s("   \n")
	testing.expectf(t, !ok, "blank is malformed")
	_, ok = parse_duration_s("N/A\n")
	testing.expectf(t, !ok, "N/A is malformed")
	_, ok = parse_duration_s("abc\n")
	testing.expectf(t, !ok, "garbage is malformed")
	_, ok = parse_duration_s("-2.0\n")
	testing.expectf(t, !ok, "negative duration is malformed")
}
