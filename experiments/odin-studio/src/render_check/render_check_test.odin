package render_check

import "core:testing"

@(test)
test_compare_identical_buffers_is_clean :: proc(t: ^testing.T) {
	pixels := []u8{
		10, 20, 30, 255,
		40, 50, 60, 255,
		70, 80, 90, 255,
		100, 110, 120, 255,
	}
	diff, ok := compare(pixels, pixels, 2, 2, 0)
	testing.expect(t, ok, "equal buffers compare")
	testing.expect(t, diff.changed == 0, "nothing changes")
	testing.expect(t, diff.total == 4, "every pixel counts")
	testing.expect(t, diff.changed_pct == 0, "no pixels changed")
	testing.expect(t, diff.max_delta == 0, "no channel differs")
	testing.expect(t, diff.mean_delta == 0, "the mean delta is zero")
}

@(test)
test_compare_tolerance_boundary_is_inclusive :: proc(t: ^testing.T) {
	baseline := []u8{
		0, 0, 0, 255,
		0, 0, 0, 255,
	}
	actual := []u8{
		10, 10, 10, 245,
		11, 0, 0, 255,
	}
	diff, ok := compare(baseline, actual, 2, 1, 10)
	testing.expect(t, ok, "differing images still compare")
	testing.expect(t, diff.changed == 1, "a delta at the tolerance is unchanged")
	testing.expect(t, diff.max_delta == 11, "the image maximum is the largest channel delta")
	testing.expect(t, abs(diff.mean_delta - 6.375) < 1e-9, "the mean covers every channel")
}

@(test)
test_compare_reports_metrics_on_a_tiny_image :: proc(t: ^testing.T) {
	baseline := []u8{
		10, 20, 30, 40,
		50, 60, 70, 80,
		90, 100, 110, 120,
		130, 140, 150, 160,
	}
	actual := []u8{
		10, 20, 30, 40,
		55, 65, 75, 85,
		90, 100, 110, 120,
		140, 150, 160, 170,
	}
	diff, ok := compare(baseline, actual, 2, 2, 0)
	testing.expect(t, ok, "the sizes match")
	testing.expect(t, diff.changed == 2, "two pixels exceed a zero tolerance")
	testing.expect(t, diff.total == 4, "the image has four pixels")
	testing.expect(t, diff.changed_pct == 50, "half the pixels changed")
	testing.expect(t, diff.max_delta == 10, "the largest single channel delta wins")
	testing.expect(t, abs(diff.mean_delta - 3.75) < 1e-9, "the mean delta is per channel")
}

@(test)
test_compare_rejects_bad_input :: proc(t: ^testing.T) {
	full := []u8{
		0, 0, 0, 255,
		0, 0, 0, 255,
		0, 0, 0, 255,
		0, 0, 0, 255,
	}
	short := []u8{0, 0, 0, 255}

	diff, ok := compare(full, short, 2, 2, 0)
	testing.expect(t, !ok, "a short actual buffer is rejected")
	testing.expect(t, diff == Diff{}, "a rejected comparison reports nothing")

	_, ok = compare(short, full, 2, 2, 0)
	testing.expect(t, !ok, "a short baseline buffer is rejected")

	_, ok = compare(nil, nil, 2, 2, 0)
	testing.expect(t, !ok, "missing buffers are rejected")

	_, ok = compare(full, full, 0, 2, 0)
	testing.expect(t, !ok, "a zero width is rejected")

	_, ok = compare(full, full, 2, 0, 0)
	testing.expect(t, !ok, "a zero height is rejected")

	_, ok = compare(full, full, -1, 2, 0)
	testing.expect(t, !ok, "a negative width is rejected")
}

@(test)
test_diff_image_rejects_bad_input_without_allocating :: proc(t: ^testing.T) {
	full := []u8{
		0, 0, 0, 255,
		0, 0, 0, 255,
		0, 0, 0, 255,
		0, 0, 0, 255,
	}
	short := []u8{0, 0, 0, 255}

	pixels, ok := diff_image(full, short, 2, 2, 0)
	testing.expect(t, !ok, "a short buffer is rejected")
	testing.expect(t, pixels == nil, "no image is allocated")

	pixels, ok = diff_image(nil, nil, 0, 2, 0)
	testing.expect(t, !ok, "a zero width is rejected")
	testing.expect(t, pixels == nil, "no image is allocated")

	pixels, ok = diff_image(nil, nil, 2, 0, 0)
	testing.expect(t, !ok, "a zero height is rejected")
	testing.expect(t, pixels == nil, "no image is allocated")
}

@(test)
test_diff_image_marks_only_changed_pixels :: proc(t: ^testing.T) {
	baseline := []u8{
		10, 10, 10, 255,
		20, 20, 20, 255,
		30, 30, 30, 255,
		40, 40, 40, 255,
	}
	actual := []u8{
		10, 10, 10, 255,
		20, 20, 20, 255,
		40, 40, 40, 255,
		45, 45, 45, 255,
	}
	pixels, ok := diff_image(baseline, actual, 2, 2, 5)
	testing.expect(t, ok, "the sizes match")
	defer delete(pixels, context.allocator)

	testing.expect(t, len(pixels) == len(baseline), "the image keeps its size")
	testing.expect(t, pixels[0] == 24 && pixels[1] == 24 && pixels[2] == 24 && pixels[3] == 255, "an equal pixel is dark gray")
	testing.expect(t, pixels[4] == 24 && pixels[5] == 24 && pixels[6] == 24 && pixels[7] == 255, "an equal pixel past the first is dark gray")
	testing.expect(t, pixels[8] == 255 && pixels[9] == 0 && pixels[10] == 0 && pixels[11] == 255, "a changed pixel is red")
	testing.expect(t, pixels[12] == 24 && pixels[13] == 24 && pixels[14] == 24 && pixels[15] == 255, "a pixel at the tolerance is unchanged")
}

@(test)
test_evaluate_passes_identical_buffers :: proc(t: ^testing.T) {
	pixels := []u8{
		10, 20, 30, 255,
		40, 50, 60, 255,
	}
	verdict := evaluate(pixels, pixels, 2, 1)
	testing.expect(t, verdict.ok, "equal buffers compare")
	testing.expect(t, verdict.pass, "an identical image passes")
	testing.expect(t, verdict.diff.changed_pct == 0, "nothing changed")
}

@(test)
test_evaluate_fails_a_pixel_fraction_over_the_limit :: proc(t: ^testing.T) {
	baseline := []u8{255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255}
	actual := []u8{246, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255}
	verdict := evaluate(baseline, actual, 4, 1)
	testing.expect(t, verdict.ok, "the buffers compare")
	testing.expect(t, verdict.diff.changed_pct == 25, "one of four pixels changed")
	testing.expect(t, verdict.diff.max_delta == 9, "the delta is under the channel limit")
	testing.expect(t, !verdict.pass, "a quarter of the image is over the pixel limit")
}

@(test)
test_evaluate_fails_a_delta_over_the_limit_below_the_pixel_limit :: proc(t: ^testing.T) {
	width := 300
	baseline := make([]u8, width * CHANNELS)
	actual := make([]u8, width * CHANNELS)
	defer delete(baseline)
	defer delete(actual)
	for index in 0 ..< width {
		baseline[index * CHANNELS + 3] = 255
		actual[index * CHANNELS + 3] = 255
	}
	actual[0] = 200
	verdict := evaluate(baseline, actual, width, 1)
	testing.expect(t, verdict.ok, "the buffers compare")
	testing.expect(t, verdict.diff.changed_pct < PCT_LIMIT, "one pixel in 300 is under the pixel limit")
	testing.expect(t, verdict.diff.max_delta == 200, "the channel delta is reported")
	testing.expect(t, !verdict.pass, "a single large delta still fails")
}

@(test)
test_evaluate_rejects_mismatched_buffers :: proc(t: ^testing.T) {
	verdict := evaluate(nil, nil, 2, 2)
	testing.expect(t, !verdict.ok, "missing buffers compare false")
	testing.expect(t, !verdict.pass, "a rejected comparison never passes")
}
