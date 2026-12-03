package ppm

import "core:testing"

@(test)
test_parse_ppm_header_reads_size_and_offset :: proc(t: ^testing.T) {
	data := []u8{'P', '6', '\n', '3', '2', '0', ' ', '1', '8', '0', '\n', '2', '5', '5', '\n', 1, 2, 3}
	header, state := parse_ppm_header(data[:13])
	testing.expect(t, state == .Need_More, "a header without its terminator needs more data")
	header, state = parse_ppm_header(data)
	testing.expect(t, state == .Ok, "a complete header parses")
	testing.expect(t, header.width == 320 && header.height == 180, "the size parses")
	testing.expect(t, header.offset == 15, "the body starts after the maxval whitespace")
}

@(test)
test_parse_ppm_header_accepts_comments_and_split_reads :: proc(t: ^testing.T) {
	data := []u8{'P', '6', '\n', '#', 'c', 'o', 'm', 'm', 'e', 'n', 't', '\n', '6', '4', '\t', '4', '8', '\n', '2', '5', '5', '\r'}
	for length in 0 ..< len(data) {
		_, state := parse_ppm_header(data[:length])
		testing.expectf(t, state == .Need_More, "prefix %d is incomplete", length)
	}
	header, state := parse_ppm_header(data)
	testing.expect(t, state == .Ok, "comments and tabs are accepted")
	testing.expect(t, header.width == 64 && header.height == 48, "the size parses")
}

@(test)
test_parse_ppm_header_rejects_bad_input :: proc(t: ^testing.T) {
	magic := []u8{'P', '5', '\n', '1', ' ', '1', '\n', '2', '5', '5', '\n'}
	_, state := parse_ppm_header(magic)
	testing.expect(t, state == .Bad, "a non-P6 magic is rejected")

	maxval := []u8{'P', '6', '\n', '1', ' ', '1', '\n', '6', '5', '5', '3', '5', '\n'}
	_, state = parse_ppm_header(maxval)
	testing.expect(t, state == .Bad, "a non-255 maxval is rejected")

	empty := []u8{'P', '6', '\n'}
	_, state = parse_ppm_header(empty)
	testing.expect(t, state == .Need_More, "a short header needs more data")
}

@(test)
test_pack_argb_sets_alpha_and_channel_order :: proc(t: ^testing.T) {
	rgb := []u8{0x10, 0x20, 0x30, 0xFF, 0x00, 0x00}
	dst: [2]u32
	pack_argb(dst[:], rgb)
	testing.expect(t, dst[0] == 0xFF102030, "RGB packs into ARGB")
	testing.expect(t, dst[1] == 0xFFFF0000, "red keeps its channel")
}

@(test)
test_argb_mean_reports_channels_and_luma :: proc(t: ^testing.T) {
	pixels := [4]u32{0xFFFFFFFF, 0xFF000000, 0xFF000000, 0xFF000000}
	mean := argb_mean(pixels[:])
	testing.expect(t, abs(mean.r - 0.25) < 1e-9, "one white pixel in four has a quarter mean red")
	testing.expect(t, abs(mean.g - 0.25) < 1e-9, "green matches red")
	testing.expect(t, abs(mean.b - 0.25) < 1e-9, "blue matches red")
	testing.expect(t, abs(mean.luma - 0.25) < 1e-9, "a neutral mean has an equal luma")
}

@(test)
test_argb_mean_weights_luma_by_channel :: proc(t: ^testing.T) {
	pixels := [1]u32{0xFF00FF00}
	mean := argb_mean(pixels[:])
	testing.expect(t, abs(mean.g - 1) < 1e-9, "pure green is full green")
	testing.expect(t, abs(mean.luma - 0.7152) < 1e-9, "luma uses the green weight")
}

@(test)
test_argb_mean_of_nothing_is_zero :: proc(t: ^testing.T) {
	mean := argb_mean(nil)
	testing.expect(t, mean.r == 0 && mean.g == 0 && mean.b == 0 && mean.luma == 0, "no pixels have no mean")
}

@(test)
test_argb_rmse_is_zero_for_identical_frames :: proc(t: ^testing.T) {
	pixels := [3]u32{0xFF102030, 0xFF405060, 0xFF708090}
	testing.expect(t, argb_rmse(pixels[:], pixels[:]) == 0, "an identical frame has no error")
}

@(test)
test_argb_rmse_of_black_and_white_is_one :: proc(t: ^testing.T) {
	black := [2]u32{0xFF000000, 0xFF000000}
	white := [2]u32{0xFFFFFFFF, 0xFFFFFFFF}
	testing.expect(t, abs(argb_rmse(black[:], white[:]) - 1) < 1e-9, "the maximum difference is one")
}

@(test)
test_argb_rmse_uses_the_common_pixels :: proc(t: ^testing.T) {
	black := [2]u32{0xFF000000, 0xFF000000}
	white := [1]u32{0xFFFFFFFF}
	testing.expect(t, abs(argb_rmse(black[:], white[:]) - 1) < 1e-9, "only the common pixels count")
	testing.expect(t, argb_rmse(nil, nil) == 1, "an empty comparison reports the maximum error")
}

@(test)
test_argb_resample_crop_maps_a_corner_crop :: proc(t: ^testing.T) {
	src := [16]u32{
		0xFF000000, 0xFF000001, 0xFF000002, 0xFF000003,
		0xFF000010, 0xFF000011, 0xFF000012, 0xFF000013,
		0xFF000020, 0xFF000021, 0xFF000022, 0xFF000023,
		0xFF000030, 0xFF000031, 0xFF000032, 0xFF000033,
	}
	dst: [16]u32
	testing.expect(t, argb_resample_crop(dst[:], src[:], 4, 4, {2, 2, 2, 2}), "a corner crop resamples")
	testing.expect_value(t, dst[0], u32(0xFF000022))
	testing.expect_value(t, dst[3], u32(0xFF000023))
	testing.expect_value(t, dst[12], u32(0xFF000032))
	testing.expect_value(t, dst[15], u32(0xFF000033))
	testing.expect(t, !argb_resample_crop(dst[:], src[:], 4, 4, {0, 0, 0, 2}), "an empty crop is rejected")
	testing.expect(t, !argb_resample_crop(dst[:2], src[:4], 4, 4, {0, 0, 2, 2}), "a small buffer is rejected")

	wide: [16]u32
	testing.expect(t, argb_resample_crop(wide[:], src[:], 4, 4, {0, 0, 2, 1}), "a non-square crop resamples")
	testing.expect_value(t, wide[0], u32(0xFF000000))
	testing.expect_value(t, wide[2], u32(0xFF000001))
	testing.expect_value(t, wide[4], u32(0xFF000000))
	testing.expect_value(t, wide[7], u32(0xFF000001))
}

@(test)
test_argb_rmse_blocks_absorbs_a_boundary_shift :: proc(t: ^testing.T) {
	width, height := 4, 2
	left := [8]u32{0xFF000000, 0xFF000000, 0xFFFFFFFF, 0xFFFFFFFF, 0xFF000000, 0xFF000000, 0xFFFFFFFF, 0xFFFFFFFF}
	shifted := [8]u32{0xFF000000, 0xFFFFFFFF, 0xFFFFFFFF, 0xFFFFFFFF, 0xFF000000, 0xFFFFFFFF, 0xFFFFFFFF, 0xFFFFFFFF}
	testing.expect(t, argb_rmse_blocks(left[:], left[:], width, height, 4) == 0, "identical frames have no block error")
	testing.expect(
		t,
		argb_rmse_blocks(left[:], shifted[:], width, height, 4) < argb_rmse(left[:], shifted[:]),
		"a block mean is less sensitive to an edge shift than a per-pixel comparison",
	)
	testing.expect(t, argb_rmse_blocks(nil, nil, width, height, 4) == 1, "no pixels report the maximum error")
	testing.expect(t, argb_rmse_blocks(left[:], shifted[:], width, height, 0) >= 0, "a zero block clamps to one pixel")
}
