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
	harness.test_begin(args.name, .Hardware)
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	program_track := -1
	if args.open_project != "" {
		loaded, project_name, loaded_ok, load_err := model.project_load(args.open_project)
		defer delete(project_name)
		if !harness.test_require(loaded_ok, "project: %s", load_err) {
			harness.test_end()
			return .Done
		}
		timeline = loaded
		if model.timeline_duration(&timeline) < 1.8 {
			harness.test_abort("the fixture must be at least 1.8 s for the zoom sample")
			return .Done
		}
		track, has_program := scene.program_track(&timeline)
		if !has_program {
			harness.test_abort("the project has no visible media track")
			return .Done
		}
		program_track = track
	} else if args.open_path != "" {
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
		zoom_added: bool
		program_track, zoom_added = export_gpu_test_timeline(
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
	} else {
		harness.test_abort("pass --open <video> or --open-project <project>")
		return .Done
	}

	output := harness.test_path("export-parity.mp4")
	defer delete(output)
	_ = os.remove(output)

	before := mf.user_count()
	result, ran, run_err := export_gpu.run(&timeline, output, nil, {}, frame_budget_get())
	if !ran {
		harness.test_fail("gpu export: %s", run_err)
		if run_err != "" {
			delete(run_err)
		}
		harness.test_end()
		return .Done
	}

	parity, zoom_parity, decode_w, decode_h, out_w, out_h, verified, verify_err := export_parity_verify(
		output,
		&timeline,
		program_track,
		result.width,
	)
	after := mf.user_count()
	harness.test_metric("frames", f64(result.frames))
	harness.test_metric("decode_w", f64(decode_w))
	harness.test_metric("decode_h", f64(decode_h))
	harness.test_metric("out_w", f64(out_w))
	harness.test_metric("out_h", f64(out_h))
	harness.test_metric("parity_rmse", parity)
	harness.test_metric("zoom_parity_rmse", zoom_parity)
	harness.test_metric("mf_users", f64(after - before))
	harness.test_metric("peak_readers", f64(result.peak_readers))
	harness.test_metric("reader_opens", f64(result.reader_opens))
	harness.test_metric("reader_evictions", f64(result.reader_evictions))
	harness.test_metric("reader_cap", f64(result.reader_cap))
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
	decode_w: int,
	decode_h: int,
	out_w: int,
	out_h: int,
	ok: bool,
	err: string,
) {
	mf.set_context_class(.Export)
	init_ok, init_err := mf.thread_init()
	if !init_ok {
		if init_err == "" {
			init_err = fmt.aprintf("the parity decoder is unavailable")
		}
		return 1, 1, 0, 0, 0, 0, false, init_err
	}
	defer mf.thread_shutdown()

	out_reader: mf.Reader
	opened, open_err := mf.open(&out_reader, output, width)
	if !opened {
		return 1, 1, 0, 0, 0, 0, false, open_err
	}
	defer mf.close(&out_reader)
	out_info := mf.info(&out_reader)
	decode_w = int(out_info.Out_W)
	decode_h = int(out_info.Out_H)
	out_w = int(out_info.Src_W)
	out_h = int(out_info.Src_H)
	if decode_w <= 0 || decode_h <= 0 {
		return 1, 1, decode_w, decode_h, out_w, out_h, false, fmt.aprintf("the export has no video size")
	}
	if decode_w != int(width) {
		return 1, 1, decode_w, decode_h, out_w, out_h, false, fmt.aprintf(
			"the export decodes to %d px but was rendered at %d",
			decode_w,
			width,
		)
	}

	exported := make([]u32, decode_w * decode_h)
	defer delete(exported)
	pts, _, read := mf.read_frame_argb(&out_reader, 1.0, exported)
	if !read {
		return 1, 1, decode_w, decode_h, out_w, out_h, false, fmt.aprintf("could not decode the export at 1.0s")
	}
	parity_value, parity_ok, parity_err := export_parity_compare(
		timeline,
		f64(pts) / 1e7,
		program_track,
		exported,
		decode_w,
		decode_h,
	)
	parity = parity_value
	if !parity_ok {
		return parity, 1, decode_w, decode_h, out_w, out_h, false, parity_err
	}

	zoom_exported := make([]u32, decode_w * decode_h)
	defer delete(zoom_exported)
	zoom_pts, _, zoom_read := mf.read_frame_argb(&out_reader, 1.5, zoom_exported)
	if !zoom_read {
		return parity, 1, decode_w, decode_h, out_w, out_h, false, fmt.aprintf("could not decode the export at 1.5s")
	}
	zoom_value, zoom_ok, zoom_err := export_parity_compare(
		timeline,
		f64(zoom_pts) / 1e7,
		program_track,
		zoom_exported,
		decode_w,
		decode_h,
	)
	zoom_parity = zoom_value
	if !zoom_ok {
		return parity, zoom_parity, decode_w, decode_h, out_w, out_h, false, zoom_err
	}
	return parity, zoom_parity, decode_w, decode_h, out_w, out_h, true, ""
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

// The parity host keys each decode by layer index and keeps the incoming and
// outgoing halves apart, so a crossfade never overwrites one side's texture
// with the other's even when both read the same media.
Parity_Source :: struct {
	reader:  mf.Reader,
	opened:  bool,
	texture: ^d3d11.ITexture2D,
	adopted: bool,
	view:    render_gpu.Source,
}

Parity_Sources :: struct {
	primary: Parity_Source,
	from:    Parity_Source,
}

parity_source_destroy :: proc(device: ^render_gpu.Device, source: ^Parity_Source) {
	if source.texture != nil {
		if source.adopted {
			render_gpu.forget_texture(device, rawptr(source.texture))
		}
		mf.destroy_output_texture(source.texture)
	}
	if source.opened {
		mf.close(&source.reader)
	}
	source^ = {}
}

parity_source_decode :: proc(
	device: ^render_gpu.Device,
	slot: ^Parity_Source,
	source: model.Timeline_Source,
	at: f64,
) -> (
	ok: bool,
	err: string,
) {
	open_ok, open_err := mf.open(&slot.reader, source.path, u32(source.width))
	if !open_ok {
		return false, open_err
	}
	slot.opened = true
	info := mf.info(&slot.reader)
	texture, created := mf.create_output_texture(info.Out_W, info.Out_H)
	if !created {
		return false, fmt.aprintf("could not create a decoder texture for %s", source.path)
	}
	slot.texture = texture
	view, adopted := render_gpu.adopt_texture(
		device,
		rawptr(texture),
		int(info.Out_W),
		int(info.Out_H),
	)
	if !adopted {
		return false, fmt.aprintf("could not adopt the decoder texture for %s", source.path)
	}
	slot.adopted = true
	slot.view = view
	_, _, read_ok := mf.read_frame_into(&slot.reader, at, texture, info.Out_W, info.Out_H)
	if !read_ok {
		return false, fmt.aprintf("could not decode %s at %.3f", source.path, at)
	}
	return true, ""
}

// Renders one output time the way the player does: the same scene frame, zoom
// view and render plan as `player_resolve_zoom`/`player_draw_composed`, with
// every layer decoded from its source at the layer source time the composite
// pool reads.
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

	zoom_cache: scene.Zoom_Cache
	defer scene.zoom_cache_destroy(&zoom_cache)
	spec := scene.draw_spec(
		timeline,
		output,
		program_track,
		&zoom_cache,
		width,
		height,
		0,
		0,
	)
	if !spec.valid || spec.frame.count <= 0 {
		return nil, false, fmt.aprintf("the timeline has no frame at %.3fs", output)
	}
	count := clamp(spec.frame.count, 0, scene.MAX_LAYERS)

	sources: [scene.MAX_LAYERS]Parity_Sources
	defer {
		for index in 0 ..< scene.MAX_LAYERS {
			parity_source_destroy(device, &sources[index].primary)
			parity_source_destroy(device, &sources[index].from)
		}
	}

	gpu_sources: [scene.MAX_LAYERS]render_gpu.Layer_Sources
	plan_sources: [scene.MAX_LAYERS]render.Source
	for index in 0 ..< count {
		layer := spec.frame.layers[index]
		if layer.source < 0 || layer.source >= len(timeline.sources) {
			continue
		}
		source := timeline.sources[layer.source]
		if source.path == "" || source.width <= 0 || source.height <= 0 {
			continue
		}
		slots := &sources[index]
		decoded, decode_err := parity_source_decode(device, &slots.primary, source, layer.source_time)
		if !decoded {
			return nil, false, decode_err
		}
		plan_sources[index] = {
			width  = slots.primary.view.width,
			height = slots.primary.view.height,
			valid  = true,
			opaque = true,
		}
		gpu_sources[index].primary = slots.primary.view
		if layer.transition.active {
			from_index := layer.transition.from_source
			if from_index < 0 || from_index >= len(timeline.sources) {
				return nil, false, fmt.aprintf(
					"a transition at %.3fs references a missing source",
					output,
				)
			}
			from_source := timeline.sources[from_index]
			if from_source.path == "" || from_source.width <= 0 || from_source.height <= 0 {
				return nil, false, fmt.aprintf(
					"a transition at %.3fs references a source with no video",
					output,
				)
			}
			from_decoded, from_err := parity_source_decode(
				device,
				&slots.from,
				from_source,
				layer.transition.from_source_time,
			)
			if !from_decoded {
				return nil, false, from_err
			}
			gpu_sources[index].from = slots.from.view
		}
	}

	render.apply_composite_anchor(&spec, spec.frame, program_track, plan_sources[:count])
	graph, built := render.build(
		{
			spec = spec,
			sources = plan_sources[:count],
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
