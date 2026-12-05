package scrub_bench

import "core:fmt"
import "core:slice"
import "core:time"

import "../harness"
import "../preview_policy"
import "../scrub"

SUITE_PATH :: "src/scrub_bench"

REGION_FRACTIONS := [5]f64{0.02, 0.17, 0.5, 0.83, 0.98}

percentile :: proc(values: []f64, fraction: f64) -> f64 {
	if len(values) == 0 {
		return 0
	}
	index := int(fraction * f64(len(values) - 1) + 0.5)
	return values[clamp(index, 0, len(values) - 1)]
}

drag_frames :: proc(steps, step_frames: int) -> int {
	return steps * step_frames
}

expected_requests :: proc(steps: int) -> int {
	return len(REGION_FRACTIONS) * (steps + 1) + 1
}

drag_fits :: proc(last_frame, frames: int) -> bool {
	return frames <= last_frame
}

region_start :: proc(last_frame, frames: int, fraction: f64) -> int {
	return min(int(f64(last_frame) * fraction), last_frame - frames)
}

Frame_Size :: struct {
	width:  int,
	height: int,
}

output_height :: proc(width, src_w, src_h: int) -> int {
	if width <= 0 || src_w <= 0 || src_h <= 0 {
		return 0
	}
	return max(((width * src_h) / src_w) &~ 1, 2)
}

output_size :: proc(measured: Frame_Size, out_w, src_w, src_h: int) -> Frame_Size {
	if measured.width > 0 && measured.height > 0 {
		return measured
	}
	return {out_w, output_height(out_w, src_w, src_h)}
}

backend_name :: proc(stats: scrub.Stats) -> string {
	if stats.has_session {
		return stats.hardware ? "mf" : "ffmpeg"
	}
	if stats.has_backend {
		return stats.last_hardware ? "mf" : "ffmpeg"
	}
	return "none"
}

wait_frame :: proc(
	service: ^scrub.Service,
	path: string,
	frame: int,
	fps: f64,
	last_frame: int,
	out_w: int,
) -> (milliseconds: f64, size: Frame_Size, ok: bool) {
	started := time.now()
	expected := f64(frame) / fps
	request_at := min(expected + 0.5 / fps, f64(last_frame) / fps)
	scrub.request(service, 0, path, request_at, fps, out_w)
	deadline := time.now()
	for time.since(deadline) < 20 * time.Second {
		if !scrub.wait(service, 20 * time.Second) {
			break
		}
		taken, source, ready_at, ready := scrub.take(service)
		// MF may return the first sample after the target; one frame of overshoot is still that seek.
		ready_frame := preview_policy.frame_index(ready_at, fps)
		if ready && source == 0 && ready_frame >= frame && ready_frame <= frame + 1 {
			elapsed := time.duration_milliseconds(time.since(started))
			size = {taken.width, taken.height}
			scrub.release(service)
			return elapsed, size, true
		}
		scrub.release(service)
	}
	fmt.eprintln("bench_wait_frame missed", frame, "at", expected)
	return 0, {}, false
}

run :: proc(
	service: ^scrub.Service,
	path: string,
	duration: f64,
	width: int,
	height: int,
	fps: f64,
	last_frame: int,
	out_w: int,
	steps: int,
	step_frames: int,
) {
	rate := preview_policy.rate(fps)
	frames := drag_frames(steps, step_frames)
	if !drag_fits(last_frame, frames) {
		harness.test_abort("a %d-frame drag does not fit in this %.2fs source", frames, duration)
		return
	}
	_, measured_size, warm := wait_frame(service, path, 0, rate, last_frame, out_w)
	if !warm {
		harness.test_abort("the first frame did not decode")
		return
	}
	out := output_size(measured_size, out_w, width, height)

	fmt.printf(
		"scrub-benchmark input %dx%d %dfps duration=%.3f steps=%d stepFrames=%d outW=%d outH=%d\n",
		width,
		height,
		int(rate),
		duration,
		steps,
		step_frames,
		out.width,
		out.height,
	)

	drag: [dynamic]f64
	defer delete(drag)
	seek_times: [len(REGION_FRACTIONS)]f64
	max_seek := 0.0
	for fraction, region_index in REGION_FRACTIONS {
		start := region_start(last_frame, frames, fraction)
		seek_ms, _, seek_ok := wait_frame(service, path, start, rate, last_frame, out_w)
		if !seek_ok {
			harness.test_abort("a region seek did not decode")
			return
		}
		seek_times[region_index] = seek_ms
		max_seek = max(max_seek, seek_ms)
		region: [dynamic]f64
		defer delete(region)
		for step in 1 ..= steps {
			frame := start + step * step_frames
			ms, _, ok := wait_frame(service, path, frame, rate, last_frame, out_w)
			if !ok {
				harness.test_abort("drag frame %d (step %d) did not decode", frame, step)
				return
			}
			append(&region, ms)
			append(&drag, ms)
		}
		slice.sort(region[:])
		fmt.printf(
			"scrub-benchmark region at=%.3f seekMs=%.1f medianMs=%.2f p95Ms=%.1f\n",
			f64(start) / rate,
			seek_ms,
			percentile(region[:], 0.5),
			percentile(region[:], 0.95),
		)
	}

	first_seek := seek_times[0]
	slice.sort(seek_times[:])
	seek_median := percentile(seek_times[:], 0.5)
	slice.sort(drag[:])
	drag_max := 0.0
	if len(drag) > 0 {
		drag_max = drag[len(drag) - 1]
	}
	stats := scrub.stats(service)
	backend := backend_name(stats)
	median := percentile(drag[:], 0.5)
	p95 := percentile(drag[:], 0.95)
	_ = harness.test_require(
		stats.requests >= expected_requests(steps),
		"the drag issued %d requests, expected at least %d",
		stats.requests,
		expected_requests(steps),
	)
	_ = harness.test_require(
		backend != "none",
		"no decoder backend served the drag (requests=%d seeks=%d)",
		stats.requests,
		stats.seeks,
	)
	_ = harness.test_require(
		out.width > 0 && out.height > 0,
		"the drag produced an empty output size %dx%d",
		out.width,
		out.height,
	)
	harness.test_metric("drag_p95_ms", p95)
	harness.test_metric("drag_p50_ms", percentile(drag[:], 0.5))
	harness.test_metric("drag_p99_ms", percentile(drag[:], 0.99))
	harness.test_metric("drag_max_ms", drag_max)
	harness.test_metric("seek_median_ms", seek_median)
	harness.test_metric("first_seek_ms", first_seek)
	harness.test_metric("max_seek_ms", max_seek)
	harness.test_metric("requests", f64(stats.requests))
	harness.test_metric("restarts", f64(stats.restarts))
	harness.test_metric("seeks", f64(stats.seeks))
	harness.test_metric("backend_mf", backend == "mf" ? 1 : 0)
	harness.test_metric("backend_ffmpeg", backend == "ffmpeg" ? 1 : 0)
	harness.test_metric("source_width", f64(width))
	harness.test_metric("source_height", f64(height))
	harness.test_metric("source_fps", fps)
	harness.test_metric("out_width", f64(out.width))
	harness.test_metric("out_height", f64(out.height))
	harness.test_metric("steps", f64(steps))
	harness.test_metric("step_frames", f64(step_frames))
	fmt.printf(
		"scrub-benchmark dragMedianMs=%.2f dragP95Ms=%.1f requests=%d restarts=%d seeks=%d decoder=%s\n",
		median,
		p95,
		stats.requests,
		stats.restarts,
		stats.seeks,
		backend,
	)
	harness.test_end()
}
