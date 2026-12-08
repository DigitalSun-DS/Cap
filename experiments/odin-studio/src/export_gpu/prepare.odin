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
	program_track, has_program := scene.program_track(timeline)
	if !has_program {
		return {}, false, fmt.aprintf("the timeline has no visible media track")
	}
	track := model.timeline_track(timeline, program_track)
	if track == nil {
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
	readers: ^Reader_Set,
	width_override: u32,
	fps_n_in, fps_d_in: u32,
	height_override: u32 = 0,
) -> (info: Output_Info, ok: bool, err: string) {
	// The program reader is a one-shot metadata acquire before the frame loop;
	// wrapping it keeps the pool's busy flags and frame counter consistent.
	export.reader_pool_begin_frame(&readers.pool)
	defer end_reader_frame(readers)
	_, program_info, reader_ok, reader_err := ensure_reader(readers, resolved, program_source_index)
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
	readers: ^Reader_Set,
	layer_slots: ^[scene.MAX_LAYERS]Layer_Slots,
	zoom_cache: ^scene.Zoom_Cache,
	moment: f64,
	width, height: int,
) -> (target: render_gpu.Target, ok: bool, err: string) {
	export.reader_pool_begin_frame(&readers.pool)
	defer end_reader_frame(readers)
	spec := scene.draw_spec(
		timeline,
		moment,
		plan.program_track,
		zoom_cache,
		width,
		height,
		0,
		0,
	)
	count := clamp(spec.frame.count, 0, scene.MAX_LAYERS)
	render_sources: [scene.MAX_LAYERS]render.Source
	gpu_sources: [scene.MAX_LAYERS]render_gpu.Layer_Sources
	for layer_index in render.opaque_index(spec.frame) ..< count {
		layer := spec.frame.layers[layer_index]
		source := timeline.sources[layer.source]
		primary, info, has_reader, layer_reader_err := ensure_reader(readers, resolved, layer.source)
		if !has_reader {
			return {}, false, layer_reader_err
		}
		slots := &layer_slots[layer_index]
		texture_ok, texture_err := ensure_layer_texture(
			device,
			&slots.primary,
			layer.source,
			source.path,
			info,
		)
		if !texture_ok {
			return {}, false, texture_err
		}
		_, _, read_ok := mf.read_frame_into(
			&primary.reader,
			layer.source_time,
			slots.primary.texture,
			slots.primary.width,
			slots.primary.height,
		)
		if !read_ok {
			return {}, false, fmt.aprintf("could not decode %s at %.3f", source.path, layer.source_time)
		}
		render_sources[layer_index] = {
			width  = int(slots.primary.width),
			height = int(slots.primary.height),
			valid  = true,
			opaque = true,
		}
		gpu_sources[layer_index].primary = slots.primary.view
		if layer.transition.active {
			from_index := layer.transition.from_source
			if from_index < 0 || from_index >= len(timeline.sources) {
				return {}, false, fmt.aprintf(
					"a transition at %.3fs references a missing source",
					moment,
				)
			}
			from_source := timeline.sources[from_index]
			from_slot, from_info, from_reader_ok, from_reader_err := ensure_reader(readers, resolved, from_index)
			if !from_reader_ok {
				return {}, false, from_reader_err
			}
			from_texture_ok, from_texture_err := ensure_layer_texture(
				device,
				&slots.from,
				from_index,
				from_source.path,
				from_info,
			)
			if !from_texture_ok {
				return {}, false, from_texture_err
			}
			_, _, from_read_ok := mf.read_frame_into(
				&from_slot.reader,
				layer.transition.from_source_time,
				slots.from.texture,
				slots.from.width,
				slots.from.height,
			)
			if !from_read_ok {
				return {}, false, fmt.aprintf(
					"could not decode %s at %.3f",
					from_source.path,
					layer.transition.from_source_time,
				)
			}
			gpu_sources[layer_index].from = slots.from.view
		}
	}
	render.apply_composite_anchor(&spec, spec.frame, plan.program_track, render_sources[:count])
	graph, built := render.build(
		{
			spec = spec,
			sources = render_sources[:count],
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
