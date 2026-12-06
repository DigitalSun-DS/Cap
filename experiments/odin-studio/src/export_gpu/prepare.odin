package export_gpu

import "core:fmt"

import "../export"
import "../mf"
import "../model"
import "../render"
import "../render_gpu"
import "../scene"

// The export loop and the still renderer must share plan/source selection,
// output size, fps reduction and the zoom view; only the destination differs.
Prepared_Plan :: struct {
	plan:                 export.Render_Plan,
	resolved:             []model.Timeline_Source,
	program_source_index: int,
	duration:             f64,
	has_audio:            bool,
}

prepare_plan :: proc(timeline: ^model.Timeline) -> (prepared: Prepared_Plan, ok: bool, err: string) {
	if timeline == nil || len(timeline.tracks) == 0 || len(timeline.sources) == 0 {
		return {}, false, fmt.aprintf("the timeline is empty")
	}
	program_track := export.first_visible_media_track(timeline)
	if program_track < 0 {
		return {}, false, fmt.aprintf("the timeline has no visible media track")
	}
	track := model.timeline_track(timeline, program_track)
	if track == nil || len(track.clips) == 0 {
		return {}, false, fmt.aprintf("the timeline has no visible media track")
	}
	duration := export.timeline_visible_duration(timeline)
	if duration <= 0 {
		return {}, false, fmt.aprintf("the timeline has no duration")
	}
	program_source_index := track.clips[0].source
	if program_source_index < 0 || program_source_index >= len(timeline.sources) {
		return {}, false, fmt.aprintf("the program clip references a missing source")
	}
	if timeline.sources[program_source_index].path == "" {
		return {}, false, fmt.aprintf("the program source has no path")
	}

	plan, plan_ok := export.plan_build(timeline)
	if !plan_ok {
		return {}, false, fmt.aprintf("the timeline has no exportable plan")
	}
	resolved, resolve_ok, resolve_err := export.plan_resolve_sources(&plan, timeline.sources[:])
	if !resolve_ok {
		export.plan_destroy(&plan)
		return {}, false, resolve_err
	}
	return Prepared_Plan {
		plan = plan,
		resolved = resolved,
		program_source_index = program_source_index,
		duration = duration,
		has_audio = export.plan_has_audio(&plan, resolved[:]),
	}, true, ""
}

destroy_prepared :: proc(prepared: ^Prepared_Plan) {
	if prepared == nil {
		return
	}
	export.plan_destroy(&prepared.plan)
	delete(prepared.resolved)
	prepared^ = {}
}

Output_Info :: struct {
	width, height: int,
	fps_n, fps_d:  u32,
}

prepare_output :: proc(
	resolved: []model.Timeline_Source,
	program_source_index: int,
	readers: []Reader_Slot,
	width_override: u32,
	fps_n_in, fps_d_in: u32,
	height_override: u32 = 0,
) -> (info: Output_Info, ok: bool, err: string) {
	program_info, reader_ok, reader_err := ensure_reader(readers, resolved, program_source_index)
	if !reader_ok {
		return {}, false, reader_err
	}
	width := int(width_override)
	height := 0
	// Height wins over width: the panel picks a height and the width follows the program aspect.
	if height_override > 0 {
		width, height = export.output_size_for_height(
			int(program_info.Out_W),
			int(program_info.Out_H),
			int(height_override),
		)
	} else if width == 0 {
		width, height = export.output_size(int(program_info.Out_W), int(program_info.Out_H))
	} else {
		width = even_round(width)
		if program_info.Out_W > 0 {
			height = int(f64(width) * f64(program_info.Out_H) / f64(program_info.Out_W) + 0.5) & ~int(1)
		}
		height = max(height, 2)
	}
	if width <= 0 || height <= 0 {
		return {}, false, fmt.aprintf("the program source has no video size")
	}

	fps_n, fps_d := fps_n_in, fps_d_in
	if fps_n == 0 || fps_d == 0 {
		if program_info.Fps_N > 0 && program_info.Fps_D > 0 {
			fps_n = program_info.Fps_N
			fps_d = program_info.Fps_D
		} else if program_source_index >= 0 && program_source_index < len(resolved) &&
		   resolved[program_source_index].fps > 0 {
			fps_n = u32(resolved[program_source_index].fps)
			fps_d = 1
		}
	}
	if fps_n == 0 || fps_d == 0 {
		return {}, false, fmt.aprintf("the program source has no frame rate")
	}
	rate := gcd(fps_n, fps_d)
	if rate == 0 {
		return {}, false, fmt.aprintf("the frame rate is invalid")
	}
	return {
		width = width,
		height = height,
		fps_n = fps_n / rate,
		fps_d = fps_d / rate,
	}, true, ""
}

// render_output_frame decodes one output time into the render core. A gap (no
// layer at this time) is a background fill, matching the export host, which
// ignores frame_at's ok for the same reason.
render_output_frame :: proc(
	timeline: ^model.Timeline,
	plan: ^export.Render_Plan,
	resolved: []model.Timeline_Source,
	device: ^render_gpu.Device,
	readers: []Reader_Slot,
	layer_slots: ^[scene.MAX_LAYERS]Layer_Slot,
	zoom_cache: ^scene.Zoom_Cache,
	moment: f64,
	width, height: int,
) -> (target: render_gpu.Target, ok: bool, err: string) {
	frame, _ := scene.frame_at(timeline, moment)
	program, has_program := scene.layer_for_track(frame, plan.program_track)
	zoom := scene.zoom_view_for(timeline, frame, program, has_program, moment, zoom_cache)
	count := clamp(frame.count, 0, scene.MAX_LAYERS)
	render_sources: [scene.MAX_LAYERS]render.Source
	gpu_sources: [scene.MAX_LAYERS]render_gpu.Source
	for layer_index in render.opaque_index(frame) ..< count {
		layer := frame.layers[layer_index]
		source := timeline.sources[layer.source]
		info, has_reader, layer_reader_err := ensure_reader(readers, resolved, layer.source)
		if !has_reader {
			return {}, false, layer_reader_err
		}
		slot := &layer_slots[layer_index]
		texture_ok, texture_err := ensure_layer_texture(device, slot, layer.source, source.path, info)
		if !texture_ok {
			return {}, false, texture_err
		}
		_, _, read_ok := mf.read_frame_into(
			&readers[layer.source].reader,
			layer.source_time,
			slot.texture,
			slot.width,
			slot.height,
		)
		if !read_ok {
			return {}, false, fmt.aprintf("could not decode %s at %.3f", source.path, layer.source_time)
		}
		render_sources[layer_index] = {
			width  = int(slot.width),
			height = int(slot.height),
			valid  = true,
			opaque = true,
		}
		gpu_sources[layer_index] = slot.view
	}
	graph, built := render.build(
		{
			frame = frame,
			sources = render_sources[:count],
			zoom = zoom,
			width = width,
			height = height,
			background = [4]f32{0, 0, 0, 1},
		},
	)
	if !built {
		return {}, false, fmt.aprintf("the render graph did not build at %.3fs", moment)
	}
	rendered_target, rendered := render_gpu.render_frame(device, graph, gpu_sources[:count])
	if !rendered {
		return {}, false, fmt.aprintf("the render frame failed at %.3fs", moment)
	}
	return rendered_target, true, ""
}
