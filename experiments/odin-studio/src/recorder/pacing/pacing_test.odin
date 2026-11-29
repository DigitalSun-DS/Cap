package pacing

import "core:testing"
import "core:time"

@(test)
test_frames_for_span_rounds_to_nearest :: proc(t: ^testing.T) {
	testing.expect_value(t, frames_for_span(time.Second, 30), 30)
	testing.expect_value(t, frames_for_span(time.Second, 60), 60)
	testing.expect_value(t, frames_for_span(time.Second, 120), 120)
	testing.expect_value(t, frames_for_span(33_000_000, 30), 1)
	testing.expect_value(t, frames_for_span(16_000_000, 30), 0)
}

@(test)
test_frames_for_span_one_frame_is_one_frame :: proc(t: ^testing.T) {
	rates := [?]int{24, 30, 60, 120}
	for fps in rates {
		frames := frames_for_span(time.Second / time.Duration(fps), fps)
		testing.expectf(t, frames == 1, "one %d fps frame spans %d frames", fps, frames)
	}
}

@(test)
test_frames_for_span_zero_span_is_zero :: proc(t: ^testing.T) {
	testing.expect_value(t, frames_for_span(0, 60), 0)
}

@(test)
test_frames_for_span_non_positive_fps_does_not_divide_by_zero :: proc(t: ^testing.T) {
	testing.expect_value(t, frames_for_span(time.Second, 0), 1)
	testing.expect_value(t, frames_for_span(time.Second, -60), 1)
}

@(test)
test_tick_due_on_time_is_not_due :: proc(t: ^testing.T) {
	due, next := tick_due(99, 0, 100)
	testing.expect(t, !due, "a tick before the interval must not be due")
	testing.expect_value(t, next, i64(0))
}

@(test)
test_tick_due_late_tick_advances_one_interval :: proc(t: ^testing.T) {
	due, next := tick_due(150, 0, 100)
	testing.expect(t, due, "a tick past the interval must be due")
	testing.expect_value(t, next, i64(100))
}

@(test)
test_tick_due_exact_interval_advances_one_interval :: proc(t: ^testing.T) {
	due, next := tick_due(100, 0, 100)
	testing.expect(t, due, "a tick exactly one interval late must be due")
	testing.expect_value(t, next, i64(100))
}

@(test)
test_tick_due_very_late_tick_reanchors_to_now :: proc(t: ^testing.T) {
	due, next := tick_due(350, 0, 100)
	testing.expect(t, due, "a very late tick must be due")
	testing.expect_value(t, next, i64(350))
}

@(test)
test_tick_due_reanchors_at_two_intervals :: proc(t: ^testing.T) {
	due, next := tick_due(200, 0, 100)
	testing.expect(t, due, "a tick two intervals late must be due")
	testing.expect_value(t, next, i64(200))
}

@(test)
test_tick_due_zero_interval_is_always_due :: proc(t: ^testing.T) {
	due, next := tick_due(5, 0, 0)
	testing.expect(t, due, "a zero interval must be due")
	testing.expect_value(t, next, i64(5))
}
