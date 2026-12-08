package scrub_bench

import "core:fmt"
import "core:slice"
import "core:time"

import "../harness"
import "../preview_policy"
import "../scrub"

SUITE_PATH :: "src/scrub_bench"

REGION_FRACTIONS := [5]f64{0.02, 0.17, 0.5, 0.83, 0.98}

// A drag sample at or above this latency is a retention miss (a seek and a
// window refill) rather than a hit. The backward distribution is bimodal, so
// the miss count and mean make p95 readable as "one miss" instead of a
// regression.
MISS_MS :: 50.0

// A source whose first PTS is not zero (for example a stream starting on
// frame 5) still warms up: the first decodable frame is accepted when it is
// within this many frames of the requested start.
WARMUP_TOLERANCE_FRAMES :: 60

Direction :: enum u8 {
	Forward,
	Backward,
}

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

// Where a region's drag begins. A backward drag needs `frames` of room below it.
region_origin :: proc(last_frame, frames: int, fraction: f64, direction: Direction) -> int {
	start := region_start(last_frame, frames, fraction)
	if direction == .Backward {
		return max(start, frames)
	}
	return start
}

drag_frame :: proc(start, step, step_frames: int, direction: Direction) -> int {
	delta := step * step_frames
	return direction == .Backward ? start - delta : start + delta
}

direction_name :: proc(direction: Direction) -> string {
	return direction == .Backward ? "backward" : "forward"
}

policy_direction :: proc(direction: Direction) -> preview_policy.Scrub_Direction {
	return direction == .Backward ? .Backward : .Forward
}

frame_ready :: proc(requested, ready, tolerance: int) -> bool {
	return ready >= requested && ready <= requested + max(tolerance, 0)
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
	tolerance := 1,
	direction: preview_policy.Scrub_Direction = .None,
) -> (
	milliseconds: f64,
	size: Frame_Size,
	ready_frame: int,
	ok: bool,
) {
	started := time.now()
	expected := f64(frame) / fps
	request_at := min(expected + 0.5 / fps, f64(last_frame) / fps)
	scrub.request(service, 0, path, request_at, fps, out_w, direction)
	deadline := time.now()
	for time.since(deadline) < 20 * time.Second {
		if !scrub.wait(service, 20 * time.Second) {
			break
		}
		taken, source, ready_at, ready := scrub.take(service)
		// MF may return the first sample after the target; one frame of overshoot
		// is still that seek. Warmup widens the tolerance for a nonzero start PTS.
		actual := preview_policy.frame_index(ready_at, fps)
		if ready && source == 0 && frame_ready(frame, actual, tolerance) {
			elapsed := time.duration_milliseconds(time.since(started))
			size = {taken.width, taken.height}
			scrub.release(service)
			return elapsed, size, actual, true
		}
		scrub.release(service)
	}
	fmt.eprintln("bench_wait_frame missed", frame, "at", expected)
	return 0, {}, 0, false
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
	direction: Direction,
) {
	rate := preview_policy.rate(fps)
	frames := drag_frames(steps, step_frames)
	if !drag_fits(last_frame, frames) {
		harness.test_abort("a %d-frame drag does not fit in this %.2fs source", frames, duration)
		return
	}
	_, measured_size, origin, warm := wait_frame(
		service,
		path,
		0,
		rate,
		last_frame,
		out_w,
		WARMUP_TOLERANCE_FRAMES,
	)
	if !warm {
		harness.test_abort("the first frame did not decode")
		return
	}
	// A nonzero first PTS is the only reason to widen the warmup tolerance.
	// Anchor on that frame and keep every later request strict; a source that
	// starts at zero keeps the exact previous frame numbering.
	base := 0
	if origin > 1 {
		if _, _, _, anchored := wait_frame(service, path, origin, rate, last_frame, out_w); !anchored {
			harness.test_abort("the first frame did not decode")
			return
		}
		base = origin
	}
	usable_last := last_frame - base
	if !drag_fits(usable_last, frames) {
		harness.test_abort("a %d-frame drag does not fit after the start offset", frames)
		return
	}
	out := output_size(measured_size, out_w, width, height)

	fmt.printf(
		"scrub-benchmark input %dx%d %dfps duration=%.3f steps=%d stepFrames=%d direction=%s outW=%d outH=%d\n",
		width,
		height,
		int(rate),
		duration,
		steps,
		step_frames,
		direction_name(direction),
		out.width,
		out.height,
	)

	drag: [dynamic]f64
	defer delete(drag)
	seek_times: [len(REGION_FRACTIONS)]f64
	max_seek := 0.0
	for fraction, region_index in REGION_FRACTIONS {
		start := region_origin(usable_last, frames, fraction, direction) + base
		seek_ms, _, _, seek_ok := wait_frame(service, path, start, rate, last_frame, out_w)
		if !seek_ok {
			harness.test_abort("a region seek did not decode")
			return
		}
		seek_times[region_index] = seek_ms
		max_seek = max(max_seek, seek_ms)
		region: [dynamic]f64
		defer delete(region)
		for step in 1 ..= steps {
			frame := drag_frame(start, step, step_frames, direction)
			ms, _, _, ok := wait_frame(service, path, frame, rate, last_frame, out_w, 1, policy_direction(direction))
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
	if direction == .Backward {
		harness.test_metric("bench_backward", 1)
		harness.test_metric("drag_back_p95_ms", p95)
		harness.test_metric("drag_back_p50_ms", percentile(drag[:], 0.5))
		harness.test_metric("drag_back_p99_ms", percentile(drag[:], 0.99))
		harness.test_metric("drag_back_max_ms", drag_max)
		harness.test_metric("seek_back_median_ms", seek_median)
		harness.test_metric("first_seek_back_ms", first_seek)
		harness.test_metric("max_seek_back_ms", max_seek)
		misses := 0
		stall := 0.0
		total := 0.0
		for ms in drag {
			total += ms
			if ms >= MISS_MS {
				misses += 1
				stall += ms
			}
		}
		mean := 0.0
		if len(drag) > 0 {
			mean = total / f64(len(drag))
		}
		harness.test_metric("drag_back_misses", f64(misses))
		harness.test_metric("drag_back_mean_ms", mean)
		harness.test_metric("drag_back_stall_ms", stall)
	} else {
		harness.test_metric("drag_p95_ms", p95)
		harness.test_metric("drag_p50_ms", percentile(drag[:], 0.5))
		harness.test_metric("drag_p99_ms", percentile(drag[:], 0.99))
		harness.test_metric("drag_max_ms", drag_max)
		harness.test_metric("seek_median_ms", seek_median)
		harness.test_metric("first_seek_ms", first_seek)
		harness.test_metric("max_seek_ms", max_seek)
	}
	harness.test_metric("requests", f64(stats.requests))
	harness.test_metric("restarts", f64(stats.restarts))
	harness.test_metric("seeks", f64(stats.seeks))
	harness.test_metric("retained", f64(stats.retained))
	harness.test_metric("retention_failures", f64(stats.retention_failures))
	harness.test_metric("ring_peak_bytes", f64(stats.ring_bytes))
	harness.test_metric("cache_entries", f64(stats.cache_entries))
	harness.test_metric("cache_bytes", f64(stats.cache_bytes))
	harness.test_metric("cache_peak_bytes", f64(stats.cache_peak_bytes))
	harness.test_metric("scrub_misses", f64(stats.misses))
	harness.test_metric("ui_block_max_ms", stats.ui_block_max_ms)
	harness.test_metric("budget_bytes", f64(stats.budget_bytes))
	harness.test_metric("budget_limit", f64(stats.budget_limit))
	harness.test_metric("budget_trims", f64(stats.budget_trims))
	harness.test_metric("budget_denied", f64(stats.budget_denied))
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
		"scrub-benchmark direction=%s dragMedianMs=%.2f dragP95Ms=%.1f requests=%d restarts=%d seeks=%d decoder=%s\n",
		direction_name(direction),
		median,
		p95,
		stats.requests,
		stats.restarts,
		stats.seeks,
		backend,
	)
	harness.test_end()
}
