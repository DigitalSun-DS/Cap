package main

import "core:fmt"
import "core:os"

import d3d11 "vendor:directx/d3d11"

import "export_gpu"
import "ffmpeg"
import "harness"
import "mf"
import "model"
import "ppm"
import "render"
import "render_gpu"
import "scene"
import "testargs"

// Gates the encoded picture against the preview path instead of the source:
// the export renders on the discrete adapter, the parity frame renders on the
// display adapter through the same plan the player uses.
export_parity_runner :: proc(args: ^testargs.Args) -> harness.Runner_Result {
	harness.test_begin("export-parity", .Hardware)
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

	output := harness.test_path("export-parity.mp4")
	defer delete(output)
	_ = os.remove(output)

	before := mf.user_count()
	result, ran, run_err := export_gpu.run(&timeline, output, nil)
	if !ran {
		harness.test_fail("gpu export: %s", run_err)
		if run_err != "" {
			delete(run_err)
		}
		harness.test_end()
		return .Done
	}

	parity, zoom_parity, out_w, out_h, verified, verify_err := export_parity_verify(
		output,
		&timeline,
		program_track,
		result.width,
	)
	after := mf.user_count()
	harness.test_metric("frames", f64(result.frames))
	harness.test_metric("parity_rmse", parity)
	harness.test_metric("zoom_parity_rmse", zoom_parity)
	harness.test_metric("mf_users", f64(after - before))
	if !verified {
		harness.test_fail("parity: %s", verify_err)
		if verify_err != "" {
			delete(verify_err)
		}
	}
	fmt.printf(
		"export-parity frames=%d parity_rmse=%.4f zoom_parity_rmse=%.4f size=%dx%d\n",
		result.frames,
		parity,
		zoom_parity,
		out_w,
		out_h,
	)
	harness.test_end()
	return .Done
}

export_parity_verify :: proc(
	output: string,
	timeline: ^model.Timeline,
	program_track: int,
	width: u32,
) -> (
	parity: f64,
	zoom_parity: f64,
	out_w: int,
	out_h: int,
	ok: bool,
	err: string,
) {
	init_ok, init_err := mf.thread_init()
	if !init_ok {
		if init_err == "" {
			init_err = fmt.aprintf("the parity decoder is unavailable")
		}
		return 1, 1, 0, 0, false, init_err
	}
	defer mf.thread_shutdown()

	out_reader: mf.Reader
	opened, open_err := mf.open(&out_reader, output, width)
	if !opened {
		return 1, 1, 0, 0, false, open_err
	}
	defer mf.close(&out_reader)
	out_info := mf.info(&out_reader)
	out_w = int(out_info.Out_W)
	out_h = int(out_info.Out_H)
	if out_w <= 0 || out_h <= 0 {
		return 1, 1, out_w, out_h, false, fmt.aprintf("the export has no video size")
	}
	if out_w != int(width) {
		return 1, 1, out_w, out_h, false, fmt.aprintf(
			"the export decodes to %d px but was rendered at %d",
			out_w,
			width,
		)
	}

	exported := make([]u32, out_w * out_h)
	defer delete(exported)
	pts, _, read := mf.read_frame_argb(&out_reader, 1.0, exported)
	if !read {
		return 1, 1, out_w, out_h, false, fmt.aprintf("could not decode the export at 1.0s")
	}
	parity_value, parity_ok, parity_err := export_parity_compare(
		timeline,
		f64(pts) / 1e7,
		program_track,
		exported,
		out_w,
		out_h,
	)
	parity = parity_value
	if !parity_ok {
		return parity, 1, out_w, out_h, false, parity_err
	}

	zoom_exported := make([]u32, out_w * out_h)
	defer delete(zoom_exported)
	zoom_pts, _, zoom_read := mf.read_frame_argb(&out_reader, 1.5, zoom_exported)
	if !zoom_read {
		return parity, 1, out_w, out_h, false, fmt.aprintf("could not decode the export at 1.5s")
	}
	zoom_value, zoom_ok, zoom_err := export_parity_compare(
		timeline,
		f64(zoom_pts) / 1e7,
		program_track,
		zoom_exported,
		out_w,
		out_h,
	)
	zoom_parity = zoom_value
	if !zoom_ok {
		return parity, zoom_parity, out_w, out_h, false, zoom_err
	}
	return parity, zoom_parity, out_w, out_h, true, ""
}

export_parity_compare :: proc(
	timeline: ^model.Timeline,
	output: f64,
	program_track: int,
	exported: []u32,
	width, height: int,
) -> (rmse: f64, ok: bool, err: string) {
	preview, rendered, render_err := export_parity_preview(
		timeline,
		output,
		program_track,
		width,
		height,
	)
	if !rendered {
		return 1, false, render_err
	}
	defer delete(preview)
	return ppm.argb_rmse(exported, preview), true, ""
}

// Renders one output time the way the player does: the same scene frame, zoom
// view and render plan as `player_resolve_zoom`/`player_draw_composed`, with
// every layer decoded from its source at the layer source time the composite
// pool reads (the fixture is one media track, so this is the program layer).
export_parity_preview :: proc(
	timeline: ^model.Timeline,
	output: f64,
	program_track: int,
	width, height: int,
) -> (pixels: []u32, ok: bool, err: string) {
	device, device_err := render_gpu.open(.Auto)
	if device == nil {
		return nil, false, device_err
	}
	defer render_gpu.close(device)

	frame, has_frame := scene.frame_at(timeline, output)
	if !has_frame || frame.count <= 0 {
		return nil, false, fmt.aprintf("the timeline has no frame at %.3fs", output)
	}
	count := clamp(frame.count, 0, scene.MAX_LAYERS)
	program, has_program := scene.layer_for_track(frame, program_track)
	zoom_cache: scene.Zoom_Cache
	defer scene.zoom_cache_destroy(&zoom_cache)
	zoom := scene.zoom_view_for(timeline, frame, program, has_program, output, &zoom_cache)
	if !scene.zoom_is_active(zoom) {
		zoom = scene.zoom_identity()
	}

	readers: [scene.MAX_LAYERS]mf.Reader
	opened: [scene.MAX_LAYERS]bool
	textures: [scene.MAX_LAYERS]^d3d11.ITexture2D
	adopted: [scene.MAX_LAYERS]bool
	defer {
		for index in 0 ..< scene.MAX_LAYERS {
			if textures[index] != nil {
				if adopted[index] {
					render_gpu.forget_texture(device, rawptr(textures[index]))
				}
				mf.destroy_output_texture(textures[index])
			}
			if opened[index] {
				mf.close(&readers[index])
			}
		}
	}

	gpu_sources: [scene.MAX_LAYERS]render_gpu.Source
	plan_sources: [scene.MAX_LAYERS]render.Source
	for index in 0 ..< count {
		layer := frame.layers[index]
		if layer.source < 0 || layer.source >= len(timeline.sources) {
			continue
		}
		source := timeline.sources[layer.source]
		if source.path == "" || source.width <= 0 || source.height <= 0 {
			continue
		}
		open_ok, open_err := mf.open(&readers[index], source.path, u32(source.width))
		if !open_ok {
			return nil, false, open_err
		}
		opened[index] = true
		info := mf.info(&readers[index])
		texture, created := mf.create_output_texture(info.Out_W, info.Out_H)
		if !created {
			return nil, false, fmt.aprintf(
				"could not create a decoder texture for %s",
				source.path,
			)
		}
		textures[index] = texture
		view, adopted_ok := render_gpu.adopt_texture(
			device,
			rawptr(texture),
			int(info.Out_W),
			int(info.Out_H),
		)
		if !adopted_ok {
			return nil, false, fmt.aprintf(
				"could not adopt the decoder texture for %s",
				source.path,
			)
		}
		adopted[index] = true
		_, _, read_ok := mf.read_frame_into(
			&readers[index],
			layer.source_time,
			texture,
			info.Out_W,
			info.Out_H,
		)
		if !read_ok {
			return nil, false, fmt.aprintf(
				"could not decode %s at %.3f",
				source.path,
				layer.source_time,
			)
		}
		plan_sources[index] = {
			width  = int(info.Out_W),
			height = int(info.Out_H),
			valid  = true,
			opaque = true,
		}
		gpu_sources[index] = view
	}

	graph, built := render.build(
		{
			frame = frame,
			sources = plan_sources[:count],
			zoom = zoom,
			width = width,
			height = height,
			background = [4]f32{0, 0, 0, 1},
		},
	)
	if !built {
		return nil, false, fmt.aprintf("the preview render graph did not build at %.3fs", output)
	}
	target, rendered := render_gpu.render_frame(device, graph, gpu_sources[:count])
	if !rendered {
		return nil, false, fmt.aprintf("the preview render frame failed at %.3fs", output)
	}
	defer render_gpu.release(device, target)
	rgba, read_ok := render_gpu.read_rgba(device, target)
	if !read_ok {
		return nil, false, fmt.aprintf("could not read the preview render at %.3fs", output)
	}
	defer delete(rgba)
	pixels = make([]u32, width * height)
	for index in 0 ..< width * height {
		pixels[index] =
			(u32(rgba[index * 4 + 3]) << 24) |
			(u32(rgba[index * 4 + 0]) << 16) |
			(u32(rgba[index * 4 + 1]) << 8) |
			u32(rgba[index * 4 + 2])
	}
	return pixels, true, ""
}
