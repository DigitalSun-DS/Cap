package format

import "core:testing"

@(test)
test_frame_index_at_integer_rate :: proc(t: ^testing.T) {
	testing.expectf(t, frame_index(30, 1, 0) == 0, "zero ticks is frame 0")
	testing.expectf(t, frame_index(30, 1, TICKS_PER_SECOND) == 30, "one second is frame 30")
	testing.expectf(t, frame_index(30, 1, TICKS_PER_SECOND * 3 / 2) == 45, "1.5 s is frame 45")
	testing.expectf(
		t,
		frame_index(30, 1, 166_666) == 0,
		"just below the half-frame boundary stays on frame 0",
	)
	testing.expectf(
		t,
		frame_index(30, 1, 166_667) == 1,
		"the half-frame boundary rounds to frame 1",
	)
	testing.expectf(t, frame_index(0, 0, TICKS_PER_SECOND) == 1, "a zero rate is treated as 1/1")
}

@(test)
test_frame_index_at_ntsc_rates :: proc(t: ^testing.T) {
	testing.expectf(t, frame_index(30000, 1001, 0) == 0, "30000/1001 starts at frame 0")
	testing.expectf(
		t,
		frame_index(30000, 1001, TICKS_PER_SECOND) == 30,
		"one second of 30000/1001 is frame 30",
	)
	testing.expectf(
		t,
		frame_index(30000, 1001, TICKS_PER_SECOND * 1001 / 1000) == 30,
		"1001 ms of 30000/1001 is frame 30",
	)
	testing.expectf(
		t,
		frame_index(30000, 1001, TICKS_PER_SECOND * 2 * 1001 / 1000) == 60,
		"2002 ms of 30000/1001 is frame 60",
	)
	testing.expectf(
		t,
		frame_index(30000, 1001, 166_833) == 0,
		"30000/1001 just below the half-frame boundary stays on frame 0",
	)
	testing.expectf(
		t,
		frame_index(30000, 1001, 166_834) == 1,
		"30000/1001 at the half-frame boundary rounds to frame 1",
	)

	testing.expectf(t, frame_index(24000, 1001, 0) == 0, "24000/1001 starts at frame 0")
	testing.expectf(
		t,
		frame_index(24000, 1001, TICKS_PER_SECOND) == 24,
		"one second of 24000/1001 is frame 24",
	)
	testing.expectf(
		t,
		frame_index(24000, 1001, TICKS_PER_SECOND * 1001 / 1000) == 24,
		"1001 ms of 24000/1001 is frame 24",
	)
	testing.expectf(
		t,
		frame_index(24000, 1001, TICKS_PER_SECOND * 2 * 1001 / 1000) == 48,
		"2002 ms of 24000/1001 is frame 48",
	)
	testing.expectf(
		t,
		frame_index(24000, 1001, 208_541) == 0,
		"24000/1001 just below the half-frame boundary stays on frame 0",
	)
	testing.expectf(
		t,
		frame_index(24000, 1001, 208_542) == 1,
		"24000/1001 at the half-frame boundary rounds to frame 1",
	)
}

@(test)
test_output_size_keeps_square_pixels :: proc(t: ^testing.T) {
	width, height := output_size(1280, 1280, 720, 1, 1)
	testing.expectf(
		t,
		width == 1280 && height == 720,
		"a 1280x720 source keeps its size, got %dx%d",
		width,
		height,
	)

	width, height = output_size(640, 1920, 1080, 1, 1)
	testing.expectf(
		t,
		width == 640 && height == 360,
		"640 from 1920x1080 is 640x360, got %dx%d",
		width,
		height,
	)
}

@(test)
test_output_size_applies_pixel_aspect_ratio :: proc(t: ^testing.T) {
	width, height := output_size(640, 720, 480, 32, 27)
	testing.expectf(
		t,
		width == 640 && height == 360,
		"a 32/27 PAR widens the image, got %dx%d",
		width,
		height,
	)

	width, height = output_size(640, 720, 480, 4, 3)
	testing.expectf(t, width == 640 && height == 320, "a 4/3 PAR computes 320, got %dx%d", width, height)

	width, height = output_size(640, 720, 480, 3, 4)
	testing.expectf(
		t,
		width == 640 && height == 568,
		"the inverse PAR doubles the height and stays even, got %dx%d",
		width,
		height,
	)
}

@(test)
test_output_size_forces_even_height :: proc(t: ^testing.T) {
	width, height := output_size(640, 720, 480, 1, 1)
	testing.expectf(
		t,
		width == 640 && height == 426,
		"an odd 427 height is reduced to 426, got %dx%d",
		width,
		height,
	)

	width, height = output_size(641, 1920, 1080, 1, 1)
	testing.expectf(
		t,
		width == 641 && height == 360,
		"an odd width is kept and an odd 361 height becomes 360, got %dx%d",
		width,
		height,
	)
}

@(test)
test_output_size_handles_tiny_and_zero_inputs :: proc(t: ^testing.T) {
	width, height := output_size(0, 0, 0, 0, 0)
	testing.expectf(
		t,
		width == 2 && height == 2,
		"all-zero inputs return 2x2 without dividing by zero, got %dx%d",
		width,
		height,
	)

	width, height = output_size(1, 0, 0, 0, 0)
	testing.expectf(t, width == 2 && height == 2, "a 1-pixel request returns 2x2, got %dx%d", width, height)

	width, height = output_size(1, 0, 100, 0, 0)
	testing.expectf(
		t,
		width == 2 && height == 200,
		"a zero source width is treated as 1, got %dx%d",
		width,
		height,
	)

	width, height = output_size(2, 720, 480, 1, 0)
	testing.expectf(
		t,
		width == 2 && height == 2,
		"a zero PAR denominator is treated as 1, got %dx%d",
		width,
		height,
	)
}

@(test)
test_size_matches_packed_frame_size :: proc(t: ^testing.T) {
	packed := (u64(1280) << 32) | u64(720)
	testing.expectf(t, size_matches(packed, 1280, 720), "a matching packed size passes")
	testing.expectf(t, !size_matches(packed, 640, 360), "a smaller request fails")
	testing.expectf(t, !size_matches(packed, 720, 1280), "swapped dimensions fail")
	testing.expectf(t, size_matches(0, 0, 0), "an all-zero packed size matches a zero request")
}

@(test)
test_pack_rgb24_row_order :: proc(t: ^testing.T) {
	src := []u8 {
		0x10, 0x20, 0x30, 0xFF,
		0x40, 0x50, 0x60, 0xFF,
		0x70, 0x80, 0x90, 0xFF,
	}
	dst: [9]u8
	pack_rgb24_row(dst[:], raw_data(src), 3)
	expected := []u8{0x30, 0x20, 0x10, 0x60, 0x50, 0x40, 0x90, 0x80, 0x70}
	for value, index in expected {
		testing.expectf(t, dst[index] == value, "byte %d is 0x%x, want 0x%x", index, dst[index], value)
	}
}

@(test)
test_pack_argb_row_sets_alpha_and_order :: proc(t: ^testing.T) {
	src := []u8 {
		0x10, 0x20, 0x30, 0xFF,
		0x40, 0x50, 0x60, 0xFF,
		0x70, 0x80, 0x90, 0xFF,
	}
	dst: [3]u32
	pack_argb_row(dst[:], raw_data(src), 3)
	testing.expectf(t, dst[0] == 0xFF30_2010, "pixel 0 is 0xFF302010, got 0x%x", dst[0])
	testing.expectf(t, dst[1] == 0xFF60_5040, "pixel 1 is 0xFF605040, got 0x%x", dst[1])
	testing.expectf(t, dst[2] == 0xFF90_8070, "pixel 2 is 0xFF908070, got 0x%x", dst[2])
}

@(test)
test_rotation_supported_only_for_upright :: proc(t: ^testing.T) {
	testing.expectf(t, rotation_supported(0), "0 degrees is supported")
	testing.expectf(t, !rotation_supported(90), "90 degrees is rejected")
	testing.expectf(t, !rotation_supported(180), "180 degrees is rejected")
	testing.expectf(t, !rotation_supported(270), "270 degrees is rejected")
}
