package main

import "core:fmt"
import "core:math"
import "core:slice"
import "core:time"

import "export"

BENCH_REGION_FRACTIONS := [5]f64{0.02, 0.17, 0.5, 0.83, 0.98}

bench_percentile :: proc(values: []f64, fraction: f64) -> f64 {
	if len(values) == 0 {
		return 0
	}
	index := int(fraction * f64(len(values) - 1) + 0.5)
	return values[clamp(index, 0, len(values) - 1)]
}

bench_wait_frame :: proc(
	path: string,
	frame: int,
	fps: f64,
	last_frame: int,
	out_w: int,
) -> (milliseconds: f64, ok: bool) {
	started := time.now()
	expected := f64(frame) / fps
	request_at := min(expected + 0.5 / fps, f64(last_frame) / fps)
	decode_request(0, path, request_at, fps, out_w)
	deadline := time.now()
	for time.since(deadline) < 20 * time.Second {
		if !decode_wait(20 * time.Second) {
			break
		}
		_, source, ready_at, ready := decode_take()
		if ready && source == 0 && abs(ready_at - expected) <= 0.75 / fps {
			return time.duration_milliseconds(time.since(started)), true
		}
	}
	fmt.eprintln("bench_wait_frame missed", frame, "at", expected)
	return 0, false
}

run_scrub_benchmark :: proc(path: string, steps: int, step_frames: int) {
	if path == "" {
		fmt.eprintln("scrub-benchmark: pass --open <video>")
		return
	}
	duration, width, height, fps, _, probe_err := export.probe_media(path)
	if probe_err != "" {
		fmt.eprintln("scrub-benchmark probe:", probe_err)
		return
	}
	if duration <= 0 || fps <= 0 {
		fmt.eprintln("scrub-benchmark: the source needs a duration and frame rate")
		return
	}

	last_frame := int(duration * f64(fps)) - 1
	fps_f := f64(fps)
	drag_frames := steps * step_frames
	if drag_frames > last_frame {
		fmt.eprintf(
			"scrub-benchmark: a %d-frame drag does not fit in this %.2fs source\n",
			drag_frames,
			duration,
		)
		return
	}

	decode_start()
	defer decode_stop()
	out_w := preview_width_for(int(width), int(height))
	if _, warm := bench_wait_frame(path, 0, fps_f, last_frame, out_w); !warm {
		fmt.eprintln("scrub-benchmark: the first frame did not decode")
		return
	}

	fmt.printf(
		"scrub-benchmark input %dx%d %dfps duration=%.3f steps=%d stepFrames=%d\n",
		width,
		height,
		fps,
		duration,
		steps,
		step_frames,
	)

	drag: [dynamic]f64
	defer delete(drag)
	for fraction in BENCH_REGION_FRACTIONS {
		start := min(int(f64(last_frame) * fraction), last_frame - drag_frames)
		seek_ms, seek_ok := bench_wait_frame(path, start, fps_f, last_frame, out_w)
		if !seek_ok {
			fmt.eprintln("scrub-benchmark: a region seek did not decode")
			return
		}
		region: [dynamic]f64
		defer delete(region)
		for step in 1 ..= steps {
			frame := start + step * step_frames
			ms, ok := bench_wait_frame(path, frame, fps_f, last_frame, out_w)
			if !ok {
				fmt.eprintln("scrub-benchmark: drag frame did not decode", "frame", frame, "step", step)
				return
			}
			append(&region, ms)
			append(&drag, ms)
		}
		slice.sort(region[:])
		fmt.printf(
			"scrub-benchmark region at=%.3f seekMs=%.1f medianMs=%.2f p95Ms=%.1f\n",
			f64(start) / fps_f,
			seek_ms,
			bench_percentile(region[:], 0.5),
			bench_percentile(region[:], 0.95),
		)
	}

	slice.sort(drag[:])
	stats := decode_stats()
	fmt.printf(
		"scrub-benchmark dragMedianMs=%.2f dragP95Ms=%.1f requests=%d restarts=%d seeks=%d decoder=%s\n",
		bench_percentile(drag[:], 0.5),
		bench_percentile(drag[:], 0.95),
		stats.requests,
		stats.restarts,
		stats.seeks,
		stats.backend,
	)
}
