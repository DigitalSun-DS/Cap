package scrub_bench

import "core:slice"
import "core:testing"

@(test)
test_percentile :: proc(t: ^testing.T) {
	values := []f64{1, 2, 3, 4, 5}
	testing.expect_value(t, percentile(values, 0), 1)
	testing.expect_value(t, percentile(values, 0.5), 3)
	testing.expect_value(t, percentile(values, 0.95), 5)
	testing.expect_value(t, percentile(values, 1), 5)
	testing.expect_value(t, percentile(values[:1], 0.5), 1)
	testing.expect_value(t, percentile(nil, 0.5), 0)
}

@(test)
test_expected_requests :: proc(t: ^testing.T) {
	testing.expect_value(t, expected_requests(0), 6)
	testing.expect_value(t, expected_requests(30), 156)
	testing.expect_value(t, expected_requests(60), 306)
	testing.expect_value(t, expected_requests(30), len(REGION_FRACTIONS) * 31 + 1)
}

@(test)
test_seek_distribution_uses_percentile :: proc(t: ^testing.T) {
	seeks := [len(REGION_FRACTIONS)]f64{40, 10, 30, 20, 50}
	slice.sort(seeks[:])
	testing.expect_value(t, percentile(seeks[:], 0.5), 30)
	testing.expect_value(t, percentile(seeks[:], 0.99), 50)
	testing.expect_value(t, seeks[0], 10)
}

@(test)
test_drag_frames :: proc(t: ^testing.T) {
	testing.expect_value(t, drag_frames(30, 4), 120)
	testing.expect_value(t, drag_frames(10, 4), 40)
	testing.expect_value(t, drag_frames(1, 1), 1)
}

@(test)
test_drag_fits :: proc(t: ^testing.T) {
	testing.expect(t, drag_fits(299, 120), "a short drag fits a long source")
	testing.expect(t, drag_fits(120, 120), "a drag exactly as long as the source fits")
	testing.expect(t, !drag_fits(119, 120), "a drag one frame too long does not fit")
}

@(test)
test_region_start :: proc(t: ^testing.T) {
	testing.expect_value(t, region_start(299, 40, 0.02), 5)
	testing.expect_value(t, region_start(299, 40, 0.17), 50)
	testing.expect_value(t, region_start(299, 40, 0.5), 149)
	testing.expect_value(t, region_start(299, 40, 0.83), 248)
	testing.expect_value(t, region_start(299, 40, 0.98), 259)
}

@(test)
test_region_starts_leave_room_for_the_drag :: proc(t: ^testing.T) {
	last_frame := 1000
	frames := 64
	for fraction in REGION_FRACTIONS {
		start := region_start(last_frame, frames, fraction)
		testing.expectf(t, start >= 0, "fraction %v starts before the source", fraction)
		testing.expectf(t, start + frames <= last_frame, "fraction %v runs past the source", fraction)
	}
}

@(test)
test_output_height :: proc(t: ^testing.T) {
	testing.expect_value(t, output_height(640, 1920, 1080), 360)
	testing.expect_value(t, output_height(720, 1920, 1080), 404)
	testing.expect_value(t, output_height(720, 1080, 1920), 1280)
	testing.expect_value(t, output_height(641, 1920, 1080), 360)
	testing.expect_value(t, output_height(0, 1920, 1080), 0)
	testing.expect_value(t, output_height(640, 0, 1080), 0)
	testing.expect_value(t, output_height(640, 1920, 0), 0)
}

@(test)
test_output_size_prefers_the_measured_frame :: proc(t: ^testing.T) {
	measured := Frame_Size{1280, 720}
	testing.expect_value(t, output_size(measured, 640, 1920, 1080), measured)
	testing.expect_value(t, output_size(Frame_Size{}, 640, 1920, 1080), Frame_Size{640, 360})
	testing.expect_value(t, output_size(Frame_Size{640, 0}, 640, 1920, 1080), Frame_Size{640, 360})
	testing.expect_value(t, output_size(Frame_Size{}, 720, 1080, 1920), Frame_Size{720, 1280})
}
