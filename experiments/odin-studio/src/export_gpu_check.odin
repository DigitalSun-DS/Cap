package main

import "core:fmt"
import "core:os"
import "core:thread"
import "core:time"

import "export"
import "export_gpu"
import "ffmpeg"
import "harness"
import "headless"
import "mf"
import "model"
import "options"
import "ppm"
import "scene"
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
	if duration < 1.8 {
		harness.test_abort("the fixture must be at least 1.8 s for the zoom sample")
		return .Done
	}

	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	program_track, zoom_added := export_gpu_test_timeline(
		&timeline,
		args.open_path,
		duration,
		width,
		height,
		fps,
		has_audio,
	)
	if !zoom_added {
		harness.test_abort("could not add the zoom region")
		return .Done
	}

	output := harness.test_path("export-gpu.mp4")
	defer delete(output)
	staging := fmt.aprintf("%s.partial.mp4", output)
	defer delete(staging)
	cancel_output := harness.test_path("export-gpu-cancel.mp4")
	defer delete(cancel_output)
	cancel_staging := fmt.aprintf("%s.partial.mp4", cancel_output)
	defer delete(cancel_staging)
	live_output := harness.test_path("export-gpu-live-cancel.mp4")
	defer delete(live_output)
	live_staging := fmt.aprintf("%s.partial.mp4", live_output)
	defer delete(live_staging)
	live_filter := fmt.aprintf("%s.audio.filter.txt", live_staging)
	defer delete(live_filter)
	_ = os.remove(output)
	_ = os.remove(staging)
	_ = os.remove(cancel_output)
	_ = os.remove(cancel_staging)
	_ = os.remove(live_output)
	_ = os.remove(live_staging)
	_ = os.remove(live_filter)

	before := mf.user_count()
	opts := options.from_env()
	defer options.destroy(&opts)
	gpu_options := export_gpu.Options{bits_per_pixel = opts.export_bpp}
	result, ran, run_err := export_gpu.run(&timeline, output, nil, gpu_options, frame_budget_get())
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
	_, cancel_ran, cancel_err := export_gpu.run(&timeline, cancel_output, &cancel_control, gpu_options, frame_budget_get())
	after_cancel := mf.user_count()
	if cancel_err != "" {
		delete(cancel_err)
	}

	// A cancel after the first frame cancels a running export with a live
	// audio child, which the pre-cancelled control above never reaches.
	live_control: export.Render_Control
	cancel_thread := thread.create(cancel_after_first_frame)
	if cancel_thread == nil {
		harness.test_fail("could not start the live-cancel thread")
	} else {
		cancel_thread.data = &live_control
		thread.start(cancel_thread)
	}
	_, live_ran, live_err := export_gpu.run(&timeline, live_output, &live_control, gpu_options, frame_budget_get())
	if cancel_thread != nil {
		thread.join(cancel_thread)
		thread.destroy(cancel_thread)
	}
	if live_err != "" {
		delete(live_err)
	}
	after_live_cancel := mf.user_count()

	harness.test_metric("frames", f64(result.frames))
	harness.test_metric("audio_frames", f64(result.audio_frames))
	harness.test_metric("file_bytes", f64(result.bytes))
	harness.test_metric("mf_users", f64(after_cancel - before))
	harness.test_metric("peak_readers", f64(result.peak_readers))
	harness.test_metric("reader_opens", f64(result.reader_opens))
	harness.test_metric("reader_evictions", f64(result.reader_evictions))
	harness.test_metric("reader_cap", f64(result.reader_cap))
	_ = harness.test_require(after_normal == before, "the export host released its Media Foundation user")
	_ = harness.test_require(after_cancel == after_normal, "the cancelled export released its Media Foundation user")

	staged := !os.exists(staging)
	harness.test_metric("staged_clean", staged ? 1 : 0)
	_ = harness.test_require(staged, "the export left a staging file behind")

	cancel_clean := !os.exists(cancel_output) && !os.exists(cancel_staging)
	harness.test_metric("cancel_clean", cancel_clean ? 1 : 0)
	_ = harness.test_require(!cancel_ran, "the cancelled export returned success")
	_ = harness.test_require(cancel_clean, "the cancelled export left a file behind")

	live_cancel_clean := !os.exists(live_output) && !os.exists(live_staging) && !os.exists(live_filter)
	harness.test_metric("live_cancel_clean", live_cancel_clean ? 1 : 0)
	_ = harness.test_require(!live_ran, "the live-cancelled export returned success")
	_ = harness.test_require(live_cancel_clean, "the live-cancelled export left a file behind")
	_ = harness.test_require(after_live_cancel == after_normal, "the live-cancelled export released its Media Foundation user")

	measured_duration, rmse, out_luma, zoom_rmse, zoom_src_min, verified, verify_err := export_gpu_verify(
		output,
		args.open_path,
		result.width,
		&timeline,
		program_track,
	)
	harness.test_metric("duration_s", measured_duration)
	harness.test_metric("rmse", rmse)
	harness.test_metric("out_luma", out_luma)
	harness.test_metric("zoom_rmse", zoom_rmse)
	harness.test_metric("zoom_src_min", zoom_src_min)
	if !verified {
		harness.test_fail("verify: %s", verify_err)
		if verify_err != "" {
			delete(verify_err)
		}
	}
	audio_db, audio_s, audio_ok := headless.audio_rms_db(output)
	harness.test_metric("audio_db", audio_db)
	harness.test_metric("audio_s", audio_s)
	if !audio_ok {
		harness.test_fail("the export has no decodable audio stream")
	}
	fmt.printf(
		"export-gpu frames=%d duration_s=%.3f rmse=%.4f luma=%.3f zoom_rmse=%.4f zoom_src_min=%.3f audio_db=%.2f audio_s=%.2f cancel_clean=%v bytes=%d peak_readers=%d reader_opens=%d reader_evictions=%d\n",
		result.frames,
		measured_duration,
		rmse,
		out_luma,
		zoom_rmse,
		zoom_src_min,
		audio_db,
		audio_s,
		cancel_clean,
		result.bytes,
		result.peak_readers,
		result.reader_opens,
		result.reader_evictions,
	)
	harness.test_end()
	return .Done
}

EXPORT_ZOOM_SAMPLE :: 1.5

// The multi-track project carries two media and two audio tracks plus a 2x
// glide zoom active over 0.2-1.8 s. Both content samples fall inside the zoom,
// so the row compares the encoded picture with the preview-policy
// render of the same project and output time.
export_zoom_runner :: proc(args: ^testargs.Args) -> harness.Runner_Result {
	harness.test_begin("export-zoom", .Hardware)
	if args.open_project == "" {
		harness.test_abort("pass --open-project <multi-track-project.capodin.json>")
		return .Done
	}
	timeline, project_name, loaded, load_err := model.project_load(args.open_project)
	defer model.timeline_clear(&timeline)
	defer delete(project_name)
	if !harness.test_require(loaded, "project: %s", load_err) {
		harness.test_end()
		return .Done
	}
	plan, plan_ok := export.plan_build(&timeline)
	defer export.plan_destroy(&plan)
	if !harness.test_require(plan_ok, "the multi-track project has no export plan") {
		harness.test_end()
		return .Done
	}

	output := harness.test_path("export-zoom.mp4")
	defer delete(output)
	_ = os.remove(output)

	before := mf.user_count()
	opts := options.from_env()
	defer options.destroy(&opts)
	result, ran, run_err := export_gpu.run(
		&timeline,
		output,
		nil,
		export_gpu.Options{bits_per_pixel = opts.export_bpp},
		frame_budget_get(),
	)
	after := mf.user_count()
	if !ran {
		harness.test_fail("gpu export: %s", run_err)
		if run_err != "" {
			delete(run_err)
		}
		harness.test_end()
		return .Done
	}

	duration, _, _, _, _, probe_err := ffmpeg.probe_media(output)
	if probe_err != "" {
		harness.test_fail("probe output: %s", probe_err)
		delete(probe_err)
		harness.test_end()
		return .Done
	}
	layers, zoom_src_min := export_zoom_shape(&timeline, plan.program_track, EXPORT_ZOOM_SAMPLE)
	rmse, zoom_rmse, _, _, out_w, out_h, verified, verify_err := export_parity_verify(
		output,
		&timeline,
		plan.program_track,
		result.width,
	)
	audio_db, audio_s, audio_ok := headless.audio_rms_db(output)

	harness.test_metric("frames", f64(result.frames))
	harness.test_metric("duration_s", duration)
	harness.test_metric("rmse", rmse)
	harness.test_metric("zoom_rmse", zoom_rmse)
	harness.test_metric("zoom_src_min", zoom_src_min)
	harness.test_metric("layers", f64(layers))
	harness.test_metric("effects", f64(result.effects))
	harness.test_metric("audio_db", audio_db)
	harness.test_metric("audio_s", audio_s)
	harness.test_metric("mf_users", f64(after - before))
	harness.test_metric("file_bytes", f64(result.bytes))
	harness.test_metric("peak_readers", f64(result.peak_readers))
	harness.test_metric("reader_opens", f64(result.reader_opens))
	harness.test_metric("reader_evictions", f64(result.reader_evictions))
	harness.test_metric("reader_cap", f64(result.reader_cap))
	_ = harness.test_require(after == before, "the export host released its Media Foundation user")
	if !verified {
		harness.test_fail("verify: %s", verify_err)
		if verify_err != "" {
			delete(verify_err)
		}
	}
	if !audio_ok {
		harness.test_fail("the export has no decodable audio stream")
	}
	fmt.printf(
		"export-zoom frames=%d duration_s=%.3f rmse=%.4f zoom_rmse=%.4f zoom_src_min=%.3f layers=%d effects=%d audio_db=%.2f audio_s=%.2f size=%dx%d bytes=%d peak_readers=%d reader_opens=%d reader_evictions=%d\n",
		result.frames,
		duration,
		rmse,
		zoom_rmse,
		zoom_src_min,
		layers,
		result.effects,
		audio_db,
		audio_s,
		out_w,
		out_h,
		result.bytes,
		result.peak_readers,
		result.reader_opens,
		result.reader_evictions,
	)
	harness.test_end()
	return .Done
}

export_zoom_shape :: proc(
	timeline: ^model.Timeline,
	program_track: int,
	at: f64,
) -> (
	layers: int,
	zoom_src_min: f64,
) {
	cache: scene.Zoom_Cache
	defer scene.zoom_cache_destroy(&cache)
	spec := scene.draw_spec(
		timeline,
		at,
		program_track,
		&cache,
		0,
		0,
		0,
		0,
	)
	if !spec.valid {
		return 0, 1
	}
	return spec.frame.count, export_zoom_src_min(spec)
}

export_zoom_src_min :: proc(spec: scene.Draw_Spec) -> f64 {
	if !spec.crop_active {
		return 1
	}
	return f64(spec.crop[2]) * f64(spec.crop[3])
}

// The export test timeline: one media track spanning the fixture plus the 2x
// instant zoom region the content checks sample at 1.5 s.
export_gpu_test_timeline :: proc(
	timeline: ^model.Timeline,
	open_path: string,
	duration: f64,
	width, height: int,
	fps: int,
	has_audio: bool,
) -> (program_track: int, zoom_added: bool) {
	source := model.timeline_add_source(
		timeline,
		open_path,
		duration,
		f64(width),
		f64(height),
		fps,
		model.audio_state_from_probe(has_audio),
	)
	track := model.timeline_add_track(timeline, .Media)
	_ = model.track_add_clip(model.timeline_track(timeline, track), source, 0, duration, 1)
	program_track, _ = scene.program_track(timeline)
	_, zoom_added = model.timeline_zoom_add(
		timeline,
		model.Zoom_Region{start = 1.2, end = 1.8, amount = 2, instant = true},
	)
	return
}

// Cancels once the export has written its first frame, so the audio child is
// already running when the cancel lands.
cancel_after_first_frame :: proc(t: ^thread.Thread) {
	control := cast(^export.Render_Control)t.data
	deadline := time.tick_now()
	for export.control_progress(control) <= 0 {
		if time.tick_since(deadline) > 5 * time.Second {
			break
		}
		time.sleep(1 * time.Millisecond)
	}
	export.control_cancel(control)
}

export_gpu_verify :: proc(
	output, source_path: string,
	width: u32,
	timeline: ^model.Timeline,
	program_track: int,
) -> (
	duration: f64,
	rmse: f64,
	out_luma: f64,
	zoom_rmse: f64,
	zoom_src_min: f64,
	ok: bool,
	err: string,
) {
	mf.set_context_class(.Export)
	init_ok, init_err := mf.thread_init()
	if !init_ok {
		if init_err == "" {
			init_err = fmt.aprintf("the verification decoder is unavailable")
		}
		return 0, 1, 0, 1, 1, false, init_err
	}
	defer mf.thread_shutdown()

	out_reader: mf.Reader
	opened, open_err := mf.open(&out_reader, output, width)
	if !opened {
		return 0, 1, 0, 1, 1, false, fmt.aprintf("%s", open_err)
	}
	defer mf.close(&out_reader)
	out_info := mf.info(&out_reader)
	duration = out_info.Duration
	out_w := int(out_info.Out_W)
	out_h := int(out_info.Out_H)
	if out_w <= 0 || out_h <= 0 {
		return duration, 1, 0, 1, 1, false, fmt.aprintf("the export has no video size")
	}
	out_pixels := make([]u32, out_w * out_h)
	defer delete(out_pixels)
	out_pts, _, read := mf.read_frame_argb(&out_reader, 1.0, out_pixels)
	if !read {
		return duration, 1, 0, 1, 1, false, fmt.aprintf("could not decode the export at 1.0s")
	}
	out_luma = export_gpu_mean_luma(out_pixels)

	src_reader: mf.Reader
	src_opened, src_err := mf.open(&src_reader, source_path, width)
	if !src_opened {
		return duration, 1, out_luma, 1, 1, false, fmt.aprintf("%s", src_err)
	}
	defer mf.close(&src_reader)
	src_info := mf.info(&src_reader)
	if src_info.Out_W != out_info.Out_W || src_info.Out_H != out_info.Out_H {
		return duration, 1, out_luma, 1, 1, false, fmt.aprintf(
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
		return duration, 1, out_luma, 1, 1, false, fmt.aprintf("could not decode the source at the output frame time")
	}
	rmse = ppm.argb_rmse(out_pixels, src_pixels)

	zoom_out_pixels := make([]u32, out_w * out_h)
	defer delete(zoom_out_pixels)
	zoom_pts, _, zoom_read := mf.read_frame_argb(&out_reader, 1.5, zoom_out_pixels)
	if !zoom_read {
		return duration, rmse, out_luma, 1, 1, false, fmt.aprintf("could not decode the export at 1.5s")
	}
	zoom_time := f64(zoom_pts) / 1e7
	zoom_src_pixels := make([]u32, out_w * out_h)
	defer delete(zoom_src_pixels)
	if _, _, zoom_src_read := mf.read_frame_argb(&src_reader, zoom_time, zoom_src_pixels); !zoom_src_read {
		return duration, rmse, out_luma, 1, 1, false, fmt.aprintf("could not decode the source at 1.5s")
	}

	cache: scene.Zoom_Cache
	defer scene.zoom_cache_destroy(&cache)
	spec := scene.draw_spec(
		timeline,
		zoom_time,
		program_track,
		&cache,
		out_w,
		out_h,
		0,
		0,
	)
	if !spec.valid {
		return duration, rmse, out_luma, 1, 1, false, fmt.aprintf("the timeline has no frame at the zoom sample")
	}
	zoom_src_min = export_zoom_src_min(spec)
	rect := scene.crop_source_rect(spec.crop, spec.crop_active, out_w, out_h)

	expected := make([]u32, out_w * out_h)
	defer delete(expected)
	if !ppm.argb_resample_crop(
		expected,
		zoom_src_pixels,
		out_w,
		out_h,
		[4]int{int(rect[0] + 0.5), int(rect[1] + 0.5), int(rect[2] + 0.5), int(rect[3] + 0.5)},
	) {
		return duration, rmse, out_luma, 1, zoom_src_min, false, fmt.aprintf("could not sample the source through the zoom rect")
	}
	zoom_rmse = ppm.argb_rmse_blocks(zoom_out_pixels, expected, out_w, out_h, 4)
	return duration, rmse, out_luma, zoom_rmse, zoom_src_min, true, ""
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
