package preview_policy

import "core:math"
import "core:testing"

expect_near :: proc(t: ^testing.T, actual, expected: f64, label: string) {
	testing.expectf(t, abs(actual - expected) < 1e-9, "%s: got %v, want %v", label, actual, expected)
}

expect_equal :: proc(t: ^testing.T, actual, expected: int, label: string) {
	testing.expectf(t, actual == expected, "%s: got %d, want %d", label, actual, expected)
}

expect_bool :: proc(t: ^testing.T, actual, expected: bool, label: string) {
	testing.expectf(t, actual == expected, "%s: got %v, want %v", label, actual, expected)
}

@(test)
test_width_for_landscape_cap :: proc(t: ^testing.T) {
	expect_equal(t, width_for(1920, 1080, 0), 1280, "1080p fills the 1280 width")
	expect_equal(t, width_for(1920, 1080, 800), 800, "an explicit cap wins when the height fits")
	expect_equal(t, width_for(3840, 2160, 0), 1280, "a 4K source is downscaled")
}

@(test)
test_width_for_portrait_height_cap :: proc(t: ^testing.T) {
	expect_equal(t, width_for(1080, 1920, 0), 404, "a portrait source is bounded by the 720 height")
	expect_equal(t, width_for(1080, 1920, 640), 404, "the height cap still wins over a smaller width cap")
	expect_equal(t, width_for(1000, 3000, 0), 240, "a tall source scales down by height")
}

@(test)
test_width_for_zero_source :: proc(t: ^testing.T) {
	expect_equal(t, width_for(0, 0, 0), 1280, "unknown dimensions keep the default width")
	expect_equal(t, width_for(0, 1080, 0), 1280, "a zero width skips the height cap")
	expect_equal(t, width_for(1920, 0, 0), 1280, "a zero height skips the height cap")
}

@(test)
test_width_for_odd_width_evened :: proc(t: ^testing.T) {
	expect_equal(t, width_for(0, 0, 641), 640, "an odd cap is rounded down")
	expect_equal(t, width_for(1081, 1920, 0), 404, "odd scaling still yields an even width")
}

@(test)
test_width_for_cap_zero :: proc(t: ^testing.T) {
	expect_equal(t, width_for(1920, 1080, 0), PREVIEW_WIDTH, "cap 0 uses the default width")
	expect_equal(t, width_for(0, 0, -16), PREVIEW_WIDTH, "a negative cap uses the default width")
	expect_equal(t, width_for(0, 0, 1), 2, "the width never drops below 2")
}

@(test)
test_width_for_never_upscales :: proc(t: ^testing.T) {
	expect_equal(t, width_for(640, 360, 0), 640, "a small source keeps its width")
	expect_equal(t, width_for(320, 180, 1280), 320, "a cap above the source does not upscale")
}

@(test)
test_proxy_width_scales_with_zoom :: proc(t: ^testing.T) {
	expect_equal(t, proxy_width(1920, 1080, 1), 1280, "a 1080p source at 1x keeps the preview width")
	expect_equal(t, proxy_width(1920, 1080, 2), 1920, "a 1080p source at 2x is capped at the source width")
	expect_equal(t, proxy_width(3840, 2160, 1), 1280, "a 4K source at 1x keeps the preview width")
	expect_equal(t, proxy_width(3840, 2160, 2), 2560, "a 4K source at 2x reaches the proxy cap")
	expect_equal(t, proxy_width(3840, 2160, 4), 2560, "a 4K source at 4x stays at the proxy cap")
	expect_equal(t, proxy_width(320, 180, 1), 320, "a tiny source at 1x keeps its width")
	expect_equal(t, proxy_width(320, 180, 2), 320, "a tiny source at 2x is not upscaled")
}

@(test)
test_proxy_height_scales_by_aspect :: proc(t: ^testing.T) {
	expect_equal(t, proxy_height(1920, 1080, 1280), 720, "a 1080p source at half width keeps the aspect")
	expect_equal(t, proxy_height(1920, 1080, 1920), 1080, "the source width keeps the source height")
	expect_equal(t, proxy_height(1080, 1920, 720), 1280, "a portrait source scales by width")
	expect_equal(t, proxy_height(320, 180, 320), 180, "a tiny source keeps its height")
}

@(test)
test_proxy_height_even_and_minimum :: proc(t: ^testing.T) {
	expect_equal(t, proxy_height(1920, 1080, 1279), 718, "an odd scaled height rounds down to even")
	expect_equal(t, proxy_height(1920, 1080, 2), 2, "the height never drops below 2")
}

@(test)
test_proxy_height_degenerate_dimensions :: proc(t: ^testing.T) {
	expect_equal(t, proxy_height(0, 1080, 1280), 2, "a zero source width keeps the minimum height")
	expect_equal(t, proxy_height(1920, 0, 1280), 2, "a zero source height keeps the minimum height")
	expect_equal(t, proxy_height(1920, 1080, 0), 2, "a zero proxy width keeps the minimum height")
}

@(test)
test_proxy_width_degenerate_dimensions :: proc(t: ^testing.T) {
	expect_equal(t, proxy_width(0, 0, 1), 1280, "unknown dimensions at 1x keep the default width")
	expect_equal(t, proxy_width(0, 0, 2), 2560, "unknown dimensions at 2x reach the proxy cap")
	expect_equal(t, proxy_width(0, 1080, 2), 2560, "a zero source width skips the source and height caps")
	expect_equal(t, proxy_width(1920, 0, 2), 1920, "a zero source height skips the height cap")
	expect_equal(t, proxy_width(1920, 1080, 0), 1280, "a zero zoom keeps the preview width")
	expect_equal(t, proxy_width(1920, 1080, math.nan_f64()), 1280, "a nan zoom keeps the preview width")
}

@(test)
test_quality_presets :: proc(t: ^testing.T) {
	expect_equal(t, preview_width(1920, 1080, 0, 0, 0, .Full), 1280, "an unset pane keeps the 720p height cap")
	expect_equal(t, preview_width(1920, 1080, 0, 0, 0, .Half), 960, "half is half the source")
	expect_equal(t, preview_width(1920, 1080, 0, 0, 0, .Quarter), 480, "quarter is a quarter of the source")
	expect_equal(t, preview_width(1920, 1080, 0, 742, 418, .Full), 742, "the pane caps the decode")
	expect_equal(t, preview_width(1920, 1080, 0, 742, 418, .Half), 742, "the pane caps half too")
	expect_equal(t, preview_width(1920, 1080, 640, 0, 0, .Full), 640, "the explicit cap still wins")
	expect_equal(t, preview_width(640, 360, 0, 0, 0, .Full), 640, "a small source is not upscaled")
	expect_equal(t, preview_width(0, 0, 0, 0, 0, .Half), 640, "unknown dimensions scale the default width")
	expect_equal(t, quality_index(quality_from_name("half")), 1, "a name maps to its preset")
	expect_equal(t, quality_index(quality_from_name("nonsense")), 2, "an unknown name falls back to full")
	expect_equal(t, quality_index(quality_from_index(7)), 2, "an oversized index clamps")
}

@(test)
test_scrub_width_no_box :: proc(t: ^testing.T) {
	expect_equal(t, scrub_width(1920, 1080, 0, 0, 0), width_for(1920, 1080, 0), "no box uses the preview width")
	expect_equal(t, scrub_width(1080, 1920, 640, 0, 0), width_for(1080, 1920, 640), "a zero box width keeps the preview width")
	expect_equal(t, scrub_width(1920, 1080, 800, 1920, 0), width_for(1920, 1080, 800), "a zero box height keeps the preview width")
}

@(test)
test_scrub_width_narrow_box :: proc(t: ^testing.T) {
	expect_equal(t, scrub_width(1920, 1080, 0, 200, 200), SCRUB_MIN_WIDTH, "a narrow box clamps up to the scrub minimum")
	expect_equal(t, scrub_width(1920, 1080, 800, 100, 100), SCRUB_MIN_WIDTH, "the minimum wins over a narrow box with a smaller cap")
	expect_equal(t, scrub_width(1080, 1920, 0, 340, 800), 340, "a box with positive room keeps the contained width")
}

@(test)
test_scrub_width_wide_box :: proc(t: ^testing.T) {
	expect_equal(t, scrub_width(1920, 1080, 800, 4000, 4000), 800, "a box wider than the preview keeps the cap width")
	expect_equal(t, scrub_width(1920, 1080, 0, 4000, 1000), 1280, "a box wider than 1280 keeps the default width")
	expect_equal(t, scrub_width(1920, 1080, 0, 4000, 200), 354, "a wide box with a low height bounds the width")
}

@(test)
test_scrub_width_even_rounding :: proc(t: ^testing.T) {
	expect_equal(t, scrub_width(0, 0, 641, 0, 0), 640, "an odd cap is rounded down without a box")
	expect_equal(t, scrub_width(1920, 1080, 0, 641, 4000), 640, "an odd contained width is rounded down")
	expect_equal(t, scrub_width(0, 0, 1, 0, 0), 2, "the scrub width never drops below 2")
}

@(test)
test_scrub_width_invalid_dimensions :: proc(t: ^testing.T) {
	expect_equal(t, scrub_width(0, 0, 0, 400, 400), 1280, "unknown source dimensions skip the box")
	expect_equal(t, scrub_width(0, 1080, 0, 400, 400), 1280, "a zero source width skips the box")
	expect_equal(t, scrub_width(1920, 0, 0, 400, 400), 1280, "a zero source height skips the box")
	expect_equal(t, scrub_width(-1920, 1080, 0, 400, 400), 1280, "a negative source width skips the box")
	expect_equal(t, scrub_width(1920, 1080, 0, -400, 400), 1280, "a negative box width skips the box")
	expect_equal(t, scrub_width(1920, 1080, 0, 400, -400), 1280, "a negative box height skips the box")
}

@(test)
test_zoom_width :: proc(t: ^testing.T) {
	expect_equal(t, zoom_width(800, 1920, 1), 800, "identity keeps the pane width")
	expect_equal(t, zoom_width(800, 1920, 0.5), 1600, "a 2x zoom doubles the decode")
	expect_equal(t, zoom_width(800, 1920, 0.25), 1920, "the source caps a 4x zoom")
	expect_equal(t, zoom_width(800, 0, 0.75), 1200, "the magnification rounds up to a half step")
	expect_equal(t, zoom_width(800, 1920, 0.9), 1200, "a small zoom still rounds up")
	expect_equal(t, zoom_width(800, 1920, 0), 800, "an empty viewport keeps the pane width")
	expect_equal(t, zoom_width(800, 1920, 1.5), 800, "an oversized viewport keeps the pane width")
}

@(test)
test_scrub_width_zoom :: proc(t: ^testing.T) {
	expect_equal(t, scrub_width(1920, 1080, 0, 0, 0, 1), scrub_width(1920, 1080, 0, 0, 0), "viewport 1 is unchanged")
	expect_equal(t, scrub_width(1920, 1080, 0, 0, 0, 0), scrub_width(1920, 1080, 0, 0, 0), "viewport 0 is unchanged")
	expect_equal(t, scrub_width(1920, 1080, 0, 0, 0, 1.5), scrub_width(1920, 1080, 0, 0, 0), "an oversized viewport is unchanged")
	expect_equal(t, scrub_width(1920, 1080, 800, 0, 0, 0.5), 1600, "a 2x zoom doubles the base width")
	expect_equal(t, scrub_width(1920, 1080, 0, 0, 0, 0.5), 1920, "a 2x zoom is capped at the source width")
	expect_equal(t, scrub_width(1920, 1080, 0, 742, 500, 0.5), 1484, "the box base width is zoomed")
	expect_equal(t, scrub_width(1920, 1080, 800, 0, 0, 0.25), 1920, "a 4x zoom is capped at the source width")
}

@(test)
test_preview_target_size_matches_contain_rect :: proc(t: ^testing.T) {
	cases := [][4]int{
		{742, 500, 1920, 1080},
		{1180, 760, 1920, 1080},
		{1440, 900, 1920, 1080},
		{1440, 900, 1080, 1920},
		{800, 800, 1920, 1080},
		{741, 419, 742, 418},
		{1000, 1000, 4096, 2160},
		{333, 777, 1000, 3000},
	}
	for c in cases {
		w, h := preview_target_size(c[0], c[1], c[2], c[3])
		testing.expectf(t, w >= 1 && h >= 1, "%v: positive target %dx%d", c, w, h)
		_, _, dw, dh := contain_rect(0, 0, f32(c[0]), f32(c[1]), w, h)
		testing.expectf(t, dw == f32(w), "%v: width round-trips %v vs %d", c, dw, w)
		testing.expectf(t, dh == f32(h), "%v: height round-trips %v vs %d", c, dh, h)
	}
}

@(test)
test_preview_target_size_edges :: proc(t: ^testing.T) {
	w, h := preview_target_size(742, 500, 1920, 1080)
	expect_equal(t, w, 742, "a wide source fills the box width")
	expect_equal(t, h, 417, "the height follows the aspect")
	w, h = preview_target_size(0, 0, 1920, 1080)
	expect_equal(t, w, 1920, "an empty box keeps the source width")
	expect_equal(t, h, 1080, "an empty box keeps the source height")
	w, h = preview_target_size(742, 500, 0, 1080)
	expect_equal(t, w, 742, "an unknown source keeps the box width")
	expect_equal(t, h, 500, "an unknown source keeps the box height")
	w, h = preview_target_size(-10, -10, 0, 0)
	expect_equal(t, w, 0, "a negative box clamps to zero")
	expect_equal(t, h, 0, "a negative box clamps to zero")
}

@(test)
test_width_step :: proc(t: ^testing.T) {
	expect_bool(t, width_step(0, 640), true, "the first request steps")
	expect_bool(t, width_step(320, 320), false, "the same width does not step")
	expect_bool(t, width_step(320, 380), false, "a small growth does not step")
	expect_bool(t, width_step(320, 440), true, "a quarter growth steps")
	expect_bool(t, width_step(1280, 1100), false, "a small shrink does not step")
	expect_bool(t, width_step(1280, 960), true, "a quarter shrink steps")
	expect_bool(t, width_step(640, 0), true, "a zero request steps")
	expect_bool(t, width_step(1280, 1400, 8), false, "the fine step ignores a small growth")
	expect_bool(t, width_step(1280, 1500, 8), true, "the fine step catches a moderate growth")
}

@(test)
test_contain_rect_exact_fit :: proc(t: ^testing.T) {
	x, y, w, h := contain_rect(0, 0, 1920, 1080, 1920, 1080)
	expect_near(t, f64(x), 0, "an exact fit starts at x")
	expect_near(t, f64(y), 0, "an exact fit starts at y")
	expect_near(t, f64(w), 1920, "an exact fit keeps the width")
	expect_near(t, f64(h), 1080, "an exact fit keeps the height")
}

@(test)
test_contain_rect_letterbox :: proc(t: ^testing.T) {
	x, y, w, h := contain_rect(10, 20, 800, 400, 1920, 1080)
	expect_near(t, f64(w), 711, "a wide source is width-capped by the box height")
	expect_near(t, f64(h), 400, "a wide source fills the box height")
	expect_near(t, f64(x), 55, "the horizontal remainder is centered")
	expect_near(t, f64(y), 20, "no vertical remainder")
}

@(test)
test_contain_rect_pillarbox :: proc(t: ^testing.T) {
	x, y, w, h := contain_rect(0, 0, 800, 800, 1920, 1080)
	expect_near(t, f64(x), 0, "no horizontal remainder")
	expect_near(t, f64(y), 175, "the vertical remainder is centered")
	expect_near(t, f64(w), 800, "a wide source fills the box width")
	expect_near(t, f64(h), 450, "the height follows the aspect")
}

@(test)
test_contain_rect_snaps_to_pixels :: proc(t: ^testing.T) {
	_, y, _, h := contain_rect(0, 0, 742, 419, 742, 418)
	expect_near(t, f64(y), 1, "a half-pixel offset snaps to a whole pixel")
	expect_near(t, f64(h), 418, "a 1:1 source keeps its height")
	x, _, w, _ := contain_rect(0, 0, 741, 418, 742, 418)
	expect_near(t, f64(x), 0, "a one-pixel difference keeps the origin")
	expect_near(t, f64(w), 741, "the drawn width follows the box")
}

@(test)
test_contain_rect_invalid :: proc(t: ^testing.T) {
	x, y, w, h := contain_rect(0, 0, 800, 400, 0, 1080)
	expect_near(t, f64(x), 0, "a zero source width has no origin")
	expect_near(t, f64(y), 0, "a zero source width has no origin")
	expect_near(t, f64(w), 0, "a zero source width has no width")
	expect_near(t, f64(h), 0, "a zero source width has no height")
}

@(test)
test_rate :: proc(t: ^testing.T) {
	expect_near(t, rate(math.nan_f64()), 30, "nan fps falls back to 30")
	expect_near(t, rate(math.inf_f64(1)), 30, "infinite fps falls back to 30")
	expect_near(t, rate(0), 30, "zero fps falls back to 30")
	expect_near(t, rate(0.5), 30, "sub-1 fps falls back to 30")
	expect_near(t, rate(1000), 30, "over-240 fps falls back to 30")
	expect_near(t, rate(240), 240, "240 fps is accepted")
	expect_near(t, rate(59.94), 59.94, "a normal fps is preserved")
}

@(test)
test_frame_index :: proc(t: ^testing.T) {
	expect_equal(t, frame_index(math.nan_f64(), 30), 0, "nan time maps to frame 0")
	expect_equal(t, frame_index(math.inf_f64(1), 30), 0, "infinite time maps to frame 0")
	expect_equal(t, frame_index(0, 30), 0, "zero time maps to frame 0")
	expect_equal(t, frame_index(-2, 30), 0, "negative time maps to frame 0")
	expect_equal(t, frame_index(1, 30), 30, "one second at 30 fps")
	expect_equal(t, frame_index(0.5, 59.94), 29, "a fractional frame is truncated")
	expect_equal(t, frame_index(10, 30), 300, "ten seconds at 30 fps")
	expect_equal(t, frame_index(0.02, 1000), 0, "an invalid fps uses the 30 fallback")
}

@(test)
test_scrub_direction_follows_the_delta :: proc(t: ^testing.T) {
	testing.expect(t, scrub_direction(4, 5) == .Forward, "a later time is forward")
	testing.expect(t, scrub_direction(5, 4) == .Backward, "an earlier time is backward")
	testing.expect(t, scrub_direction(5, 5) == .None, "an unchanged time has no direction")
	testing.expect(t, scrub_direction(0, 0) == .None, "the start has no direction")
}

@(test)
test_zoom_ceiling_width_guards :: proc(t: ^testing.T) {
	expect_equal(t, zoom_ceiling_width(742, 1920, 1), 742, "identity keeps the width")
	expect_equal(t, zoom_ceiling_width(742, 1920, 0.5), 742, "a sub-1 amount keeps the width")
	expect_equal(t, zoom_ceiling_width(742, 1920, math.nan_f64()), 742, "nan keeps the width")
	expect_equal(t, zoom_ceiling_width(742, 1920, math.inf_f64(1)), 742, "inf keeps the width")
	expect_equal(t, zoom_ceiling_width(0, 1920, 2), 0, "an empty width stays empty")
}

@(test)
test_zoom_ceiling_width_scales_and_caps :: proc(t: ^testing.T) {
	expect_equal(t, zoom_ceiling_width(742, 1920, 2.0), 1484, "a 2x ceiling doubles the width")
	expect_equal(t, zoom_ceiling_width(742, 1920, 3.0), 1920, "the source caps the ceiling")
	expect_equal(t, zoom_ceiling_width(742, 1920, 2.0, .Half), 960, "half caps at half the source")
	expect_equal(t, zoom_ceiling_width(742, 1920, 2.0, .Quarter), 480, "quarter caps at a quarter")
	expect_equal(t, zoom_ceiling_width(742, 0, 2.0), 1484, "an unknown source skips the cap")
}

@(test)
test_zoom_ceiling_width_even_and_minimum :: proc(t: ^testing.T) {
	expect_equal(t, zoom_ceiling_width(743, 1920, 1.5), 1114, "an odd product rounds down")
	expect_equal(t, zoom_ceiling_width(1, 1920, 1.1), 2, "the width never drops below 2")
}
