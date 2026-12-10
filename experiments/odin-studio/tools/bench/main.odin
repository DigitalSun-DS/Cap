package main

import "core:fmt"
import "core:os"
import "core:strings"

import "../../src/cli"
import "../../src/ffmpeg"
import "../../src/harness"
import "../../src/mf"
import "../../src/options"
import "../../src/preview_policy"
import "../../src/scrub"
import "../../src/scrub_bench"
import "../../src/scrub_source"

bench_texture_destroy :: proc(texture: rawptr, _: u64) {
	mf.frame_texture_destroy(texture)
}

is_proxy_path :: proc(path: string) -> bool {
	return len(path) >= len(".proxy.mp4") && strings.equal_fold(path[len(path) - len(".proxy.mp4"):], ".proxy.mp4")
}

main :: proc() {
	defer harness.test_finish_process()

	opts := options.from_env()
	defer options.destroy(&opts)
	ffmpeg.configure(opts.ffmpeg, opts.ffprobe, opts.encoder)
	mf.configure_adapter(opts.mf_adapter)
	mf.configure_scrub_nv12(opts.scrub_nv12)

	parsed := cli.parse(os.args)
	if parsed.unknown != "" {
		fmt.eprintfln("bench: unknown argument %s", parsed.unknown)
		os.exit(2)
	}
	if !harness.set_gates(parsed.args.gates[:parsed.args.gate_count]) {
		os.exit(2)
	}
	args := parsed.args
	direction := scrub_bench.Direction.Forward
	if args.bench_direction == .Backward {
		direction = .Backward
	}
	name := args.name
	if name == "" {
		name = "scrub"
	}
	if direction == .Backward && name == "scrub" {
		name = "scrub-back"
	}
	if name != "scrub" && name != "scrub-back" && name != "scrub-capture" && name != "scrub-capture-paced" {
		fmt.eprintfln("bench: unsupported case %s", name)
		os.exit(2)
	}
	harness.test_begin(name, .Hardware)
	if args.open_path == "" {
		harness.test_abort("pass --open <video>")
		return
	}
	duration, width, height, fps, _, probe_err := ffmpeg.probe_media(args.open_path)
	if probe_err != "" {
		harness.test_abort("probe: %s", probe_err)
		return
	}
	if duration <= 0 || fps <= 0 {
		harness.test_abort("the source needs a duration and frame rate")
		return
	}
	if !is_proxy_path(args.open_path) {
		harness.test_abort("scrub bench opened a non-proxy source %s; route it through the fixture proxy (scripts/fixtures.ps1 -ProxiesOnly)", args.open_path)
		return
	}
	harness.test_metric("proxy_ready", 1)

	last_frame := int(duration * f64(fps)) - 1
	frames := scrub_bench.drag_frames(args.bench_steps, args.bench_step_frames)
	if !scrub_bench.drag_fits(last_frame, frames) {
		harness.test_abort("a %d-frame drag does not fit in this %.2fs source", frames, duration)
		return
	}

	cell := new(scrub_source.Cell)
	defer free(cell)
	service: scrub.Service
	scrub.init(
		&service,
		scrub_source.cell_source(cell),
		scrub.Hooks {
			thread_init     = scrub_source.thread_init,
			thread_shutdown = scrub_source.thread_shutdown,
			texture_create  = mf.frame_texture_create,
			texture_destroy = bench_texture_destroy,
		},
	)
	defer scrub.shutdown(&service)
	if !scrub.start(&service) {
		harness.test_abort("the scrub service did not start")
		return
	}

	out_w := preview_policy.width_for(int(width), int(height), opts.preview_width)
	scrub_bench.run(
		&service,
		args.open_path,
		duration,
		int(width),
		int(height),
		f64(fps),
		last_frame,
		out_w,
		args.bench_steps,
		args.bench_step_frames,
		direction,
		args.bench_pace_ms,
	)
}
