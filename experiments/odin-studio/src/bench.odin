package main

import "core:strings"

import "ffmpeg"
import "harness"
import "preview_policy"
import "scrub_bench"
import "testargs"

is_proxy_path :: proc(path: string) -> bool {
	return len(path) >= len(".proxy.mp4") && strings.equal_fold(path[len(path) - len(".proxy.mp4"):], ".proxy.mp4")
}

bench_direction :: proc(direction: testargs.Bench_Direction) -> scrub_bench.Direction {
	return direction == .Backward ? .Backward : .Forward
}

run_scrub_benchmark :: proc(
	path: string,
	steps: int,
	step_frames: int,
	direction: scrub_bench.Direction,
	pace_ms: f64,
) {
	// The backward case keeps its own record name so a -Save can never merge
	// backward metrics into the forward scrub/bench baseline.
	harness.test_begin(direction == .Backward ? "scrub-back" : "scrub", .Hardware)
	if path == "" {
		harness.test_abort("pass --open <video>")
		return
	}
	duration, width, height, fps, _, probe_err := ffmpeg.probe_media(path)
	if probe_err != "" {
		harness.test_abort("probe: %s", probe_err)
		return
	}
	if duration <= 0 || fps <= 0 {
		harness.test_abort("the source needs a duration and frame rate")
		return
	}
	if !is_proxy_path(path) {
		harness.test_abort("scrub bench opened a non-proxy source %s; route it through the fixture proxy (scripts/fixtures.ps1 -ProxiesOnly)", path)
		return
	}
	harness.test_metric("proxy_ready", 1)

	last_frame := int(duration * f64(fps)) - 1
	frames := scrub_bench.drag_frames(steps, step_frames)
	if !scrub_bench.drag_fits(last_frame, frames) {
		harness.test_abort("a %d-frame drag does not fit in this %.2fs source", frames, duration)
		return
	}

	decode_start()
	defer decode_stop()
	out_w := preview_policy.width_for(int(width), int(height), preview_width_cap)
	scrub_bench.run(
		&decode_scrub,
		path,
		duration,
		int(width),
		int(height),
		f64(fps),
		last_frame,
		out_w,
		steps,
		step_frames,
		direction,
		pace_ms,
	)
}
