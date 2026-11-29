package render_check

SUITE_PATH :: "src/render_check"

CHANNELS :: 4
CHANGED_COLOR :: [CHANNELS]u8{255, 0, 0, 255}
UNCHANGED_COLOR :: [CHANNELS]u8{24, 24, 24, 255}

Diff :: struct {
	changed:     int,
	total:       int,
	changed_pct: f64,
	max_delta:   u8,
	mean_delta:  f64,
}

compare :: proc(baseline, actual: []u8, width, height: int, tolerance: u8) -> (diff: Diff, ok: bool) {
	if !valid_input(baseline, actual, width, height) {
		return {}, false
	}
	diff.total = width * height
	sum: int
	for pixel in 0 ..< diff.total {
		largest, pixel_sum := pixel_delta(baseline, actual, pixel * CHANNELS)
		sum += pixel_sum
		diff.max_delta = max(diff.max_delta, largest)
		if largest > tolerance {
			diff.changed += 1
		}
	}
	diff.changed_pct = f64(diff.changed) / f64(diff.total) * 100
	diff.mean_delta = f64(sum) / f64(diff.total * CHANNELS)
	return diff, true
}

diff_image :: proc(
	baseline, actual: []u8,
	width, height: int,
	tolerance: u8,
) -> (pixels: []u8, ok: bool) {
	if !valid_input(baseline, actual, width, height) {
		return nil, false
	}
	total := width * height
	pixels = make([]u8, total * CHANNELS, context.allocator)
	for pixel in 0 ..< total {
		offset := pixel * CHANNELS
		largest, _ := pixel_delta(baseline, actual, offset)
		color := UNCHANGED_COLOR
		if largest > tolerance {
			color = CHANGED_COLOR
		}
		copy(pixels[offset:offset + CHANNELS], color[:])
	}
	return pixels, true
}

valid_input :: proc(baseline, actual: []u8, width, height: int) -> bool {
	if width <= 0 || height <= 0 {
		return false
	}
	length := width * height * CHANNELS
	return len(baseline) == length && len(actual) == length
}

pixel_delta :: proc(baseline, actual: []u8, offset: int) -> (largest: u8, sum: int) {
	for channel in 0 ..< CHANNELS {
		delta := abs(int(baseline[offset + channel]) - int(actual[offset + channel]))
		largest = max(largest, u8(delta))
		sum += delta
	}
	return
}
