package main

import "ffmpeg"
import "harness"
import "preview_policy"
import "scrub_bench"

run_scrub_benchmark :: proc(path: string, steps: int, step_frames: int) {
	harness.test_begin("scrub", .Hardware)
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
	)
}
