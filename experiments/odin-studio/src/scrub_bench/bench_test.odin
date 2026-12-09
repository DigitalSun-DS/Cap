package scrub_bench

import "core:slice"
import "core:strings"
import "core:testing"

@(test)
test_classify_request_classes :: proc(t: ^testing.T) {
	testing.expect_value(t, classify(100, 104, 4), Request_Class.Forward_Small)
	testing.expect_value(t, classify(100, 101, 4), Request_Class.Forward_Small)
	testing.expect_value(t, classify(100, 105, 4), Request_Class.Jump)
	testing.expect_value(t, classify(100, 96, 4), Request_Class.Backward_Small)
	testing.expect_value(t, classify(100, 99, 4), Request_Class.Backward_Small)
	testing.expect_value(t, classify(100, 95, 4), Request_Class.Jump)
	testing.expect_value(t, classify(100, 100, 4), Request_Class.Jump)
	testing.expect_value(t, classify(0, 300, 4), Request_Class.Jump)
	testing.expect_value(t, classify(100, 104, 0), Request_Class.Jump)
}

@(test)
test_metric_names_are_unique_and_follow_the_pattern :: proc(t: ^testing.T) {
	inst: Instrument
	seen := make(map[string]bool)
	defer delete(seen)
	for class in Request_Class {
		for field in Metric_Field {
			name := metric_name(&inst, class, field)
			testing.expectf(t, !seen[name], "duplicate metric name %q", name)
			seen[name] = true
			testing.expectf(
				t,
				strings.has_prefix(name, CLASS_PREFIX[class]),
				"%q does not start with class prefix %q",
				name,
				CLASS_PREFIX[class],
			)
			testing.expectf(
				t,
				strings.has_suffix(name, METRIC_SUFFIX[field]),
				"%q does not end with field suffix %q",
				name,
				METRIC_SUFFIX[field],
			)
		}
	}
	testing.expect_value(t, len(seen), CLASS_COUNT * METRIC_FIELD_COUNT)
}

@(test)
test_delta_counts_a_reopen_from_zero :: proc(t: ^testing.T) {
	testing.expect_value(t, delta(12, 5), 7)
	testing.expect_value(t, delta(3, 9), 3)
	testing.expect_value(t, delta(i64(500), i64(200)), i64(300))
	testing.expect_value(t, delta(i64(50), i64(900)), i64(50))
	// A generation change counts the new session's value even when it is larger.
	testing.expect_value(t, reset_delta(100, 5, true), 100)
	testing.expect_value(t, reset_delta(7, 5, false), 2)
}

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
test_region_origin_leaves_room_for_the_direction :: proc(t: ^testing.T) {
	last_frame := 299
	frames := 40
	testing.expect_value(t, region_origin(last_frame, frames, 0.02, .Forward), 5)
	testing.expect_value(t, region_origin(last_frame, frames, 0.02, .Backward), 40)
	testing.expect_value(t, region_origin(last_frame, frames, 0.5, .Backward), 149)
}

@(test)
test_drag_frame_steps_with_the_direction :: proc(t: ^testing.T) {
	testing.expect_value(t, drag_frame(100, 1, 4, .Forward), 104)
	testing.expect_value(t, drag_frame(100, 3, 4, .Forward), 112)
	testing.expect_value(t, drag_frame(100, 1, 4, .Backward), 96)
	testing.expect_value(t, drag_frame(100, 3, 4, .Backward), 88)
}

@(test)
test_frame_ready_tolerance :: proc(t: ^testing.T) {
	testing.expect(t, frame_ready(0, 0, 1), "the requested frame is ready")
	testing.expect(t, frame_ready(0, 1, 1), "one frame of overshoot is ready")
	testing.expect(t, !frame_ready(0, 2, 1), "two frames of overshoot is not")
	testing.expect(t, frame_ready(0, 5, WARMUP_TOLERANCE_FRAMES), "a nonzero start PTS warms up")
	testing.expect(t, !frame_ready(0, WARMUP_TOLERANCE_FRAMES + 1, WARMUP_TOLERANCE_FRAMES), "a far frame is not near")
	testing.expect(t, !frame_ready(10, 9, 1), "a frame before the request is not ready")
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

@(test)
test_pace_schedule_waits_and_coalesces :: proc(t: ^testing.T) {
	ms := i64(1_000_000)
	schedule := Pace_Schedule {
		interval_ns = 8 * ms,
		start_ns    = 100 * ms,
	}

	decision, ok := pace_decide(&schedule, 100 * ms, 10)
	testing.expect(t, ok, "the first slot is scheduled")
	testing.expect_value(t, decision.slot, 0)
	testing.expect_value(t, decision.wait_ns, i64(0))
	testing.expect_value(t, decision.skipped, 0)

	decision, ok = pace_decide(&schedule, 104 * ms, 10)
	testing.expect(t, ok)
	testing.expect_value(t, decision.slot, 1)
	testing.expect_value(t, decision.wait_ns, 4 * ms)
	testing.expect_value(t, decision.skipped, 0)

	decision, ok = pace_decide(&schedule, 140 * ms, 10)
	testing.expect(t, ok)
	testing.expect_value(t, decision.slot, 5)
	testing.expect_value(t, decision.wait_ns, i64(0))
	testing.expect_value(t, decision.skipped, 3)

	decision, ok = pace_decide(&schedule, 500 * ms, 10)
	testing.expect(t, ok)
	testing.expect_value(t, decision.slot, 9)
	testing.expect_value(t, decision.skipped, 3)
	_, ok = pace_decide(&schedule, 500 * ms, 10)
	testing.expect(t, !ok, "every slot has been issued")
}

@(test)
test_pace_disabled_issues_every_slot :: proc(t: ^testing.T) {
	schedule := Pace_Schedule{}
	for expected in 0 ..< 3 {
		decision, ok := pace_decide(&schedule, 1_000, 3)
		testing.expect(t, ok)
		testing.expect_value(t, decision.slot, expected)
		testing.expect_value(t, decision.wait_ns, i64(0))
		testing.expect_value(t, decision.skipped, 0)
	}
	_, ok := pace_decide(&schedule, 1_000, 3)
	testing.expect(t, !ok)
}
