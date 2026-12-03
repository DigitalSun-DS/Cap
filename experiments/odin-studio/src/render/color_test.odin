package render

import "core:testing"

@(test)
test_bt709_limited_black_and_white :: proc(t: ^testing.T) {
	black := yuv8(rgb_to_yuv_bt709(0, 0, 0, .Limited))
	white := yuv8(rgb_to_yuv_bt709(1, 1, 1, .Limited))
	testing.expect(t, black == [3]u8{16, 128, 128}, "limited black is 16/128/128")
	testing.expect(t, white == [3]u8{235, 128, 128}, "limited white is 235/128/128")
}

@(test)
test_bt709_limited_red :: proc(t: ^testing.T) {
	red := yuv8(rgb_to_yuv_bt709(1, 0, 0, .Limited))
	testing.expect(t, red[0] == 63, "limited red luma is 63")
	testing.expect(t, red[1] == 102, "limited red Cb is 102")
	testing.expect(t, red[2] == 240, "limited red Cr is 240")
}

@(test)
test_bt709_full_primaries :: proc(t: ^testing.T) {
	testing.expect(t, yuv8(rgb_to_yuv_bt709(1, 1, 1, .Full)) == [3]u8{255, 128, 128}, "full white")
	testing.expect(t, yuv8(rgb_to_yuv_bt709(0, 0, 0, .Full)) == [3]u8{0, 128, 128}, "full black")
	testing.expect(t, yuv8(rgb_to_yuv_bt709(1, 0, 0, .Full)) == [3]u8{54, 98, 255}, "full red")
}

@(test)
test_bt709_round_trips_full_range :: proc(t: ^testing.T) {
	colors := [][3]f32{{0.2, 0.4, 0.8}, {0.9, 0.1, 0.3}, {0.05, 0.95, 0.5}}
	for color in colors {
		yuv := rgb_to_yuv_bt709(color[0], color[1], color[2], .Full)
		rgb := yuv_to_rgb_bt709(yuv, .Full)
		testing.expectf(
			t,
			abs(rgb[0] - color[0]) < 1e-5 && abs(rgb[1] - color[1]) < 1e-5 && abs(rgb[2] - color[2]) < 1e-5,
			"%v round trips",
			color,
		)
	}
}

@(test)
test_bt709_round_trips_limited_range :: proc(t: ^testing.T) {
	color := [3]f32{0.2, 0.4, 0.8}
	yuv := rgb_to_yuv_bt709(color[0], color[1], color[2], .Limited)
	rgb := yuv_to_rgb_bt709(yuv, .Limited)
	testing.expectf(
		t,
		abs(rgb[0] - color[0]) < 1e-5 && abs(rgb[1] - color[1]) < 1e-5 && abs(rgb[2] - color[2]) < 1e-5,
		"limited range round trips",
	)
}

@(test)
test_quantize8_clamps_and_rounds :: proc(t: ^testing.T) {
	testing.expect(t, quantize8(-1) == 0, "negative clamps to zero")
	testing.expect(t, quantize8(2) == 255, "above one clamps to 255")
	testing.expect(t, quantize8(0) == 0, "zero is zero")
	testing.expect(t, quantize8(1) == 255, "one is 255")
	testing.expect(t, quantize8(0.5) == 128, "half rounds to 128")
}

@(test)
test_chroma_sample_siting :: proc(t: ^testing.T) {
	center := chroma_sample(4, 6, .Center)
	left := chroma_sample(4, 6, .Left)
	testing.expect(t, center == Chroma_Sample{4.5, 6.5}, "center siting samples the block center")
	testing.expect(t, left == Chroma_Sample{4, 6.5}, "left siting co-sites horizontally")
	testing.expect(t, DEFAULT_CHROMA_SITING == .Center, "the default is center siting")
}
