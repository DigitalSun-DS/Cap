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
