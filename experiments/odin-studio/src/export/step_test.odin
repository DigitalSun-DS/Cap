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
