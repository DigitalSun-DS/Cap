package export

import "core:math"
import "core:testing"

@(test)
test_frame_count_rounds_to_the_nearest_frame :: proc(t: ^testing.T) {
	testing.expect_value(t, frame_count(2, 30, 1), 60)
	testing.expect_value(t, frame_count(3, 30, 1), 90)
	testing.expect_value(t, frame_count(1, 60, 1), 60)
	testing.expect_value(t, frame_count(2, 30000, 1001), 60)
}

@(test)
test_frame_count_rejects_empty_inputs :: proc(t: ^testing.T) {
	testing.expect_value(t, frame_count(0, 30, 1), 0)
	testing.expect_value(t, frame_count(-1, 30, 1), 0)
	testing.expect_value(t, frame_count(2, 0, 1), 0)
	testing.expect_value(t, frame_count(2, 30, 0), 0)
}

@(test)
test_frame_count_rejects_a_non_finite_duration :: proc(t: ^testing.T) {
	testing.expect_value(t, frame_count(math.nan_f64(), 30, 1), 0)
	testing.expect_value(t, frame_count(math.inf_f64(1), 30, 1), 0)
}

@(test)
test_frame_count_caps_a_pathological_timeline :: proc(t: ^testing.T) {
	testing.expect_value(t, frame_count(1e12, 30, 1), MAX_EXPORT_FRAMES)
}

@(test)
test_frame_time_is_the_inverse_grid :: proc(t: ^testing.T) {
	testing.expect_value(t, frame_time(0, 30, 1), 0)
	testing.expect(t, abs(frame_time(1, 30, 1) - 1.0 / 30.0) < 1e-9, "frame 1 is one frame in")
	testing.expect(t, abs(frame_time(59, 30, 1) - 59.0 / 30.0) < 1e-9, "the last frame stays inside the duration")
	testing.expect(t, abs(frame_time(30, 30000, 1001) - 1.001) < 1e-9, "a drop-frame grid advances by 1001/30000")
	testing.expect(t, frame_time(5, 0, 1) == 0, "no fps has no time")
}

@(test)
test_frame_duration_matches_the_grid :: proc(t: ^testing.T) {
	testing.expect_value(t, frame_duration_100ns(30, 1), i64(333333))
	testing.expect_value(t, frame_duration_100ns(30000, 1001), i64(333667))
	testing.expect_value(t, frame_duration_100ns(0, 1), i64(0))
}

@(test)
test_still_renderable_rejects_only_an_empty_export :: proc(t: ^testing.T) {
	testing.expect(t, !still_renderable(0), "no export frames is not renderable")
	testing.expect(t, still_renderable(1), "one export frame is renderable")
	testing.expect(t, still_renderable(60), "a full timeline is renderable")
}

@(test)
test_snap_frame_time_floors_to_the_containing_frame :: proc(t: ^testing.T) {
	testing.expect(t, abs(snap_frame_time(1.01, 2, 30, 1) - 1.0) < 1e-9, "a time inside a frame floors to that frame")
	testing.expect(t, abs(snap_frame_time(1.02, 2, 30, 1) - 1.0) < 1e-9, "a frame does not round up to the next grid point")
	testing.expect(t, abs(snap_frame_time(0.9999, 2, 30, 1) - 29.0 / 30.0) < 1e-9, "a time just before a boundary stays on the lower frame")
	testing.expect(t, abs(snap_frame_time(1.0, 2, 30, 1) - 1.0) < 1e-9, "an exact boundary stays on its own frame")
	testing.expect(t, abs(snap_frame_time(1.0 / 30.0, 2, 30, 1) - 1.0 / 30.0) < 1e-9, "the first boundary is exact")
	testing.expect(t, abs(snap_frame_time(1.9999, 2, 30, 1) - 59.0 / 30.0) < 1e-9, "the last inside time clamps to the last frame")
	testing.expect(t, abs(snap_frame_time(5, 2, 30, 1) - 59.0 / 30.0) < 1e-9, "a time past the end clamps to the last frame")
	testing.expect(t, abs(snap_frame_time(1e300, 2, 30, 1) - 59.0 / 30.0) < 1e-9, "a huge time clamps without overflow")
	testing.expect(t, snap_frame_time(-1, 2, 30, 1) == 0, "a negative time is the first frame")
	testing.expect(t, snap_frame_time(math.nan_f64(), 2, 30, 1) == 0, "a non-finite time is the first frame")
	testing.expect(t, snap_frame_time(1, 0, 30, 1) == 0, "an empty timeline has no frame")
}

@(test)
test_output_size_rounds_even_and_keeps_the_aspect :: proc(t: ^testing.T) {
	width, height := output_size(320, 180)
	testing.expect_value(t, width, 320)
	testing.expect_value(t, height, 180)

	width, height = output_size(1919, 1079)
	testing.expect_value(t, width, 1920)
	testing.expect_value(t, height, 1080)

	width, height = output_size(0, 180)
	testing.expect_value(t, width, 0)
	testing.expect_value(t, height, 0)
}

@(test)
test_output_size_for_height_keeps_the_source_aspect :: proc(t: ^testing.T) {
	width, height := output_size_for_height(1920, 1080, 720)
	testing.expect_value(t, width, 1280)
	testing.expect_value(t, height, 720)

	width, height = output_size_for_height(1920, 1080, 1080)
	testing.expect_value(t, width, 1920)
	testing.expect_value(t, height, 1080)

	width, height = output_size_for_height(1920, 1080, 2160)
	testing.expect_value(t, width, 3840)
	testing.expect_value(t, height, 2160)

	width, height = output_size_for_height(320, 180, 180)
	testing.expect_value(t, width, 320)
	testing.expect_value(t, height, 180)

	width, height = output_size_for_height(1919, 1079, 1080)
	testing.expect_value(t, width, 1920)
	testing.expect_value(t, height, 1080)
}

@(test)
test_output_size_for_height_rounds_even_and_clamps :: proc(t: ^testing.T) {
	width, height := output_size_for_height(1080, 1920, 720)
	testing.expect_value(t, width, 404)
	testing.expect_value(t, height, 720)

	width, height = output_size_for_height(1920, 1080, 721)
	testing.expect_value(t, width, 1284)
	testing.expect_value(t, height, 722)

	width, height = output_size_for_height(1920, 1080, 1)
	testing.expect_value(t, width, 4)
	testing.expect_value(t, height, 2)
}

@(test)
test_output_size_for_height_falls_back_to_source :: proc(t: ^testing.T) {
	width, height := output_size_for_height(1920, 1080, 0)
	testing.expect_value(t, width, 1920)
	testing.expect_value(t, height, 1080)

	width, height = output_size_for_height(1920, 1080, -5)
	testing.expect_value(t, width, 1920)
	testing.expect_value(t, height, 1080)

	width, height = output_size_for_height(0, 180, 720)
	testing.expect_value(t, width, 0)
	testing.expect_value(t, height, 0)

	width, height = output_size_for_height(320, 0, 720)
	testing.expect_value(t, width, 0)
	testing.expect_value(t, height, 0)
}
