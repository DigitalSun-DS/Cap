package export_gpu

import "core:c"
import "core:fmt"
import "core:os"
import "core:strings"

import stbi "vendor:stb/image"

import "../export"
import "../model"
import "../render"
import "../render_gpu"
import "../scene"

Still_Options :: struct {
	preference: render.Preference,
	fps_n:      u32,
	fps_d:      u32,
}

// render_frame writes the still a full export would produce at `seconds`: the
// same scene frame, zoom view, layer decodes and render plan, at the project
// output size, read back from the render target. Hardware only.
render_frame :: proc(
	timeline: ^model.Timeline,
	output: string,
	seconds: f64,
	control: ^export.Render_Control,
	options := Still_Options{},
) -> (
	ok: bool,
	err: string,
) {
	if output == "" {
		return false, fmt.aprintf("output path is empty")
	}
	prepared, prepared_ok, prepared_err := prepare_plan(timeline)
	defer destroy_prepared(&prepared)
	if !prepared_ok {
		return false, prepared_err
	}

	device, device_err := open_device(options.preference)
	if device_err != "" {
		return false, fmt.aprintf("%s", device_err)
	}
	defer render_gpu.close(device)

	readers := make([]Reader_Slot, len(timeline.sources))
	defer delete(readers)
	defer destroy_readers(readers)

	output_info, output_ok, output_err := prepare_output(
		prepared.resolved,
		prepared.program_source_index,
		readers,
		0,
		options.fps_n,
		options.fps_d,
	)
	if !output_ok {
		return false, output_err
	}
	count := export.frame_count(prepared.duration, output_info.fps_n, output_info.fps_d)
	if !export.still_renderable(count) {
		return false, fmt.aprintf("the timeline has no frames")
	}
	moment := export.snap_frame_time(seconds, prepared.duration, output_info.fps_n, output_info.fps_d)

	layer_slots: [scene.MAX_LAYERS]Layer_Slots
	defer destroy_layers(device, &layer_slots)
	zoom_cache: scene.Zoom_Cache
	defer scene.zoom_cache_destroy(&zoom_cache)
	target, rendered, render_err := render_output_frame(
		timeline,
		&prepared.plan,
		prepared.resolved,
		device,
		readers,
		&layer_slots,
		&zoom_cache,
		moment,
		output_info.width,
		output_info.height,
	)
	if !rendered {
		return false, render_err
	}
	defer render_gpu.release(device, target)
	rgba, read_ok := render_gpu.read_rgba(device, target)
	if !read_ok {
		return false, fmt.aprintf("could not read the rendered frame at %.3fs", moment)
	}
	defer delete(rgba)

	staging := fmt.aprintf("%s.partial.png", output)
	defer delete(staging)
	_ = os.remove(staging)
	completed := false
	defer {
		if !completed {
			_ = os.remove(staging)
		}
	}
	if !write_png(
		rgba,
		target.width,
		target.height,
		strings.clone_to_cstring(staging, context.temp_allocator),
	) {
		return false, fmt.aprintf("could not write %s", staging)
	}
	if export.control_cancelled(control) {
		return false, fmt.aprintf("render cancelled")
	}
	if size := os.file_size_from_path(staging); size <= 0 {
		return false, fmt.aprintf("the rendered frame wrote an empty file at %s", staging)
	}
	if rename_err := os.rename(staging, output); rename_err != nil {
		return false, fmt.aprintf("could not move the frame into place: %v", rename_err)
	}
	completed = true
	export.control_set_progress(control, 1)
	return true, ""
}

// The render package stays tier-0 pure (no vendor imports), so the host owns
// the PNG encoding of its own readback.
@(private)
write_png :: proc(pixels: []u8, width, height: int, path: cstring) -> bool {
	if pixels == nil || width <= 0 || height <= 0 {
		return false
	}
	if len(pixels) < width * height * 4 {
		return false
	}
	return stbi.write_png(
		path,
		c.int(width),
		c.int(height),
		4,
		raw_data(pixels),
		c.int(width * 4),
	) != 0
}
