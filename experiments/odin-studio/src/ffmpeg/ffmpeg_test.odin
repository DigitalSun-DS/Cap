package ffmpeg

import "core:testing"

expect_contains :: proc(t: ^testing.T, args: []string, value, label: string) {
	for arg in args {
		if arg == value {
			return
		}
	}
	testing.expectf(t, false, "%s: missing %s", label, value)
}

@(test)
test_configure_overrides_tool_paths :: proc(t: ^testing.T) {
	configure("C:/tools/ffmpeg.exe", "C:/tools/ffprobe.exe", "x264")
	defer configure("", "", "")

	testing.expect(t, ffmpeg_path() == "C:/tools/ffmpeg.exe", "the configured ffmpeg path wins")
	testing.expect(t, ffprobe_path() == "C:/tools/ffprobe.exe", "the configured ffprobe path wins")
}

@(test)
test_encoder_names_round_trip :: proc(t: ^testing.T) {
	testing.expect(t, encoder_kind_from_name("nvenc") == .NVENC, "nvenc name")
	testing.expect(t, encoder_kind_from_name("h264_qsv") == .QSV, "qsv codec name")
	testing.expect(t, encoder_kind_from_name("AMF") == .AMF, "amf name is case insensitive")
	testing.expect(t, encoder_kind_from_name("h264_mf") == .MF, "mf codec name")
	testing.expect(t, encoder_kind_from_name("libx264") == .X264, "x264 codec name")
	testing.expect(t, encoder_kind_from_name("nope") == .Auto, "unknown name is auto")
}

@(test)
test_capture_encoder_kind_allows_hardware_only :: proc(t: ^testing.T) {
	for kind in ([]Encoder_Kind{.NVENC, .QSV, .AMF}) {
		testing.expectf(t, capture_encoder_kind(kind), "%s is a capture encoder", encoder_kind_name(kind))
	}
	for kind in ([]Encoder_Kind{.Auto, .MF, .X264}) {
		testing.expectf(t, !capture_encoder_kind(kind), "%s is not a capture encoder", encoder_kind_name(kind))
	}
}

@(test)
test_capture_override_names_reject_software :: proc(t: ^testing.T) {
	for name in ([]string{"nvenc", "h264_nvenc", "qsv", "h264_qsv", "amf", "h264_amf"}) {
		testing.expectf(t, capture_encoder_kind(encoder_kind_from_name(name)), "%q is a capture override", name)
	}
	for name in ([]string{"x264", "libx264", "mf", "h264_mf", "auto", "nope"}) {
		testing.expectf(t, !capture_encoder_kind(encoder_kind_from_name(name)), "%q is not a capture override", name)
	}
}

@(test)
test_encoder_codec_names :: proc(t: ^testing.T) {
	testing.expect(t, encoder_codec_name(.NVENC) == "h264_nvenc", "nvenc codec")
	testing.expect(t, encoder_codec_name(.QSV) == "h264_qsv", "qsv codec")
	testing.expect(t, encoder_codec_name(.AMF) == "h264_amf", "amf codec")
	testing.expect(t, encoder_codec_name(.MF) == "h264_mf", "mf codec")
	testing.expect(t, encoder_codec_name(.X264) == "libx264", "x264 codec")
	testing.expect(t, encoder_codec_name(.Auto) == "libx264", "auto falls back to x264")
}

@(test)
test_export_args_select_codec :: proc(t: ^testing.T) {
	expect_contains(t, encoder_export_args(.NVENC), "h264_nvenc", "nvenc args")
	expect_contains(t, encoder_export_args(.QSV), "h264_qsv", "qsv args")
	expect_contains(t, encoder_export_args(.AMF), "h264_amf", "amf args")
	expect_contains(t, encoder_export_args(.MF), "h264_mf", "mf args")
	expect_contains(t, encoder_export_args(.X264), "libx264", "x264 args")
	expect_contains(t, encoder_export_args(.Auto), "libx264", "auto args")
}

@(test)
test_bitrate_args_own_their_strings :: proc(t: ^testing.T) {
	args := encoder_export_bitrate_args(.NVENC, 6_000_000)
	defer encoder_export_args_destroy(&args)
	expect_contains(t, args.values[:], "h264_nvenc", "nvenc bitrate args")
	expect_contains(t, args.values[:], "6000000", "target bitrate")
	expect_contains(t, args.values[:], "9000000", "max bitrate")
	expect_contains(t, args.values[:], "12000000", "buffer size")
	testing.expect(t, len(args.owned) == 3, "the formatted strings are owned")
}

@(test)
test_bitrate_args_clamp_the_floor :: proc(t: ^testing.T) {
	args := encoder_export_bitrate_args(.X264, 1)
	defer encoder_export_args_destroy(&args)
	expect_contains(t, args.values[:], "100000", "the minimum bitrate")
}

@(test)
test_parse_rate_accepts_fractions_and_numbers :: proc(t: ^testing.T) {
	rate, ok := parse_rate("30000/1001")
	testing.expect(t, ok, "a fraction is accepted")
	testing.expectf(t, abs(rate - 30000.0 / 1001.0) < 1e-6, "fraction value: got %v", rate)

	rate, ok = parse_rate(" 60 ")
	testing.expect(t, ok, "a plain number is accepted")
	testing.expectf(t, abs(rate - 60) < 1e-6, "number value: got %v", rate)

	for text in ([]string{"0/1", "1/0", "abc", "-1", ""}) {
		_, invalid := parse_rate(text)
		testing.expectf(t, !invalid, "%q is rejected", text)
	}
}

@(test)
test_first_line_trims_the_report :: proc(t: ^testing.T) {
	report := "  1.5  \nsecond\n"
	empty := ""
	testing.expect(t, first_line(transmute([]byte) report) == "1.5", "the first line is trimmed")
	testing.expect(t, first_line(transmute([]byte) empty) == "", "an empty report has no line")
}
