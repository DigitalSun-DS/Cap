package main

import "core:fmt"
import "core:os"

import "export"
import "export_gpu"
import "ffmpeg"
import "harness"
import "mf"
import "model"
import "ppm"
import "testargs"

export_gpu_runner :: proc(args: ^testargs.Args) -> harness.Runner_Result {
	harness.test_begin("export-gpu", .Hardware)
	if args.open_path == "" {
		harness.test_abort("pass --open <video>")
		return .Done
	}
	duration, width, height, fps, has_audio, probe_err := ffmpeg.probe_media(args.open_path)
	if probe_err != "" {
		harness.test_abort("probe: %s", probe_err)
		delete(probe_err)
		return .Done
	}
	if duration <= 0 || width <= 0 || height <= 0 || fps <= 0 {
		harness.test_abort("the fixture has no video")
		return .Done
	}

	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	source := model.timeline_add_source(
		&timeline,
		args.open_path,
		duration,
		f64(width),
		f64(height),
		fps,
		model.audio_state_from_probe(has_audio),
	)
	track := model.timeline_add_track(&timeline, .Media)
	_ = model.track_add_clip(model.timeline_track(&timeline, track), source, 0, duration, 1)

	output := harness.test_path("export-gpu.mp4")
	defer delete(output)
	staging := fmt.aprintf("%s.partial.mp4", output)
	defer delete(staging)
	cancel_output := harness.test_path("export-gpu-cancel.mp4")
	defer delete(cancel_output)
	cancel_staging := fmt.aprintf("%s.partial.mp4", cancel_output)
	defer delete(cancel_staging)
	_ = os.remove(output)
	_ = os.remove(staging)
	_ = os.remove(cancel_output)
	_ = os.remove(cancel_staging)

	before := mf.user_count()
	result, ran, run_err := export_gpu.run(&timeline, output, nil)
	after_normal := mf.user_count()
	if !ran {
		harness.test_fail("gpu export: %s", run_err)
		if run_err != "" {
			delete(run_err)
		}
		harness.test_end()
		return .Done
	}

	cancel_control: export.Render_Control
	export.control_cancel(&cancel_control)
	_, cancel_ran, cancel_err := export_gpu.run(&timeline, cancel_output, &cancel_control)
	after_cancel := mf.user_count()
	if cancel_err != "" {
		delete(cancel_err)
	}

	harness.test_metric("frames", f64(result.frames))
	harness.test_metric("file_bytes", f64(result.bytes))
	harness.test_metric("mf_users", f64(after_cancel - before))
	_ = harness.test_require(after_normal == before, "the export host released its Media Foundation user")
	_ = harness.test_require(after_cancel == after_normal, "the cancelled export released its Media Foundation user")

	staged := !os.exists(staging)
	harness.test_metric("staged_clean", staged ? 1 : 0)
	_ = harness.test_require(staged, "the export left a staging file behind")

	cancel_clean := !os.exists(cancel_output) && !os.exists(cancel_staging)
	harness.test_metric("cancel_clean", cancel_clean ? 1 : 0)
	_ = harness.test_require(!cancel_ran, "the cancelled export returned success")
	_ = harness.test_require(cancel_clean, "the cancelled export left a file behind")

	measured_duration, rmse, out_luma, verified, verify_err := export_gpu_verify(
		output,
		args.open_path,
		result.width,
	)
	harness.test_metric("duration_s", measured_duration)
	harness.test_metric("rmse", rmse)
	harness.test_metric("out_luma", out_luma)
	if !verified {
		harness.test_fail("verify: %s", verify_err)
		if verify_err != "" {
			delete(verify_err)
		}
	}
	fmt.printf(
		"export-gpu frames=%d duration_s=%.3f rmse=%.4f luma=%.3f cancel_clean=%v bytes=%d\n",
		result.frames,
		measured_duration,
		rmse,
		out_luma,
		cancel_clean,
		result.bytes,
	)
	harness.test_end()
	return .Done
}

export_gpu_verify :: proc(output, source_path: string, width: u32) -> (
	duration: f64,
	rmse: f64,
	out_luma: f64,
	ok: bool,
	err: string,
) {
	init_ok, init_err := mf.thread_init()
	if !init_ok {
		if init_err == "" {
			init_err = fmt.aprintf("the verification decoder is unavailable")
		}
		return 0, 1, 0, false, init_err
	}
	defer mf.thread_shutdown()

	out_reader: mf.Reader
	opened, open_err := mf.open(&out_reader, output, width)
	if !opened {
		return 0, 1, 0, false, fmt.aprintf("%s", open_err)
	}
	defer mf.close(&out_reader)
	out_info := mf.info(&out_reader)
	duration = out_info.Duration
	out_w := int(out_info.Out_W)
	out_h := int(out_info.Out_H)
	if out_w <= 0 || out_h <= 0 {
		return duration, 1, 0, false, fmt.aprintf("the export has no video size")
	}
	out_pixels := make([]u32, out_w * out_h)
	defer delete(out_pixels)
	out_pts, _, read := mf.read_frame_argb(&out_reader, 1.0, out_pixels)
	if !read {
		return duration, 1, 0, false, fmt.aprintf("could not decode the export at 1.0s")
	}
	out_luma = export_gpu_mean_luma(out_pixels)

	src_reader: mf.Reader
	src_opened, src_err := mf.open(&src_reader, source_path, width)
	if !src_opened {
		return duration, 1, out_luma, false, fmt.aprintf("%s", src_err)
	}
	defer mf.close(&src_reader)
	src_info := mf.info(&src_reader)
	if src_info.Out_W != out_info.Out_W || src_info.Out_H != out_info.Out_H {
		return duration, 1, out_luma, false, fmt.aprintf(
			"the output is %dx%d but the source decodes to %dx%d",
			out_info.Out_W,
			out_info.Out_H,
			src_info.Out_W,
			src_info.Out_H,
		)
	}
	src_pixels := make([]u32, out_w * out_h)
	defer delete(src_pixels)
	source_time := f64(out_pts) / 1e7
	if _, _, src_read := mf.read_frame_argb(&src_reader, source_time, src_pixels); !src_read {
		return duration, 1, out_luma, false, fmt.aprintf("could not decode the source at the output frame time")
	}

	return duration, ppm.argb_rmse(out_pixels, src_pixels), out_luma, true, ""
}

export_gpu_mean_luma :: proc(pixels: []u32) -> f64 {
	if len(pixels) == 0 {
		return 0
	}
	total := 0.0
	for pixel in pixels {
		r := f64((pixel >> 16) & 0xFF)
		g := f64((pixel >> 8) & 0xFF)
		b := f64(pixel & 0xFF)
		total += 0.2126*r + 0.7152*g + 0.0722*b
	}
	return total / f64(len(pixels)) / 255.0
}
