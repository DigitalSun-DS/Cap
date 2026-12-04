package export_gpu

import "core:fmt"
import "core:os"
import "core:time"

import d3d11 "vendor:directx/d3d11"

import "../export"
import "../mf"
import "../model"
import "../render"
import "../render_gpu"
import "../scene"

Options :: struct {
	width:          u32,
	fps_n:          u32,
	fps_d:          u32,
	bitrate:        u32,
	bits_per_pixel: f64,
	preference:     render.Preference,
}

Result :: struct {
	frames:       int,
	bytes:        i64,
	width:        u32,
	height:       u32,
	audio_frames: i64,
}

DEFAULT_BITRATE :: u32(8_000_000)

Reader_Slot :: struct {
	opened: bool,
	reader: mf.Reader,
}

Layer_Slot :: struct {
	source:  int,
	width:   u32,
	height:  u32,
	texture: ^d3d11.ITexture2D,
	adopted: bool,
	view:    render_gpu.Source,
}

run :: proc(
	timeline: ^model.Timeline,
	output: string,
	control: ^export.Render_Control,
	options := Options{},
) -> (
	result: Result,
	ok: bool,
	err: string,
) {
	if output == "" {
		return {}, false, fmt.aprintf("output path is empty")
	}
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
	program_source := timeline.sources[program_source_index]
	if program_source.path == "" {
		return {}, false, fmt.aprintf("the program source has no path")
	}

	plan, plan_ok := export.plan_build(timeline)
	defer export.plan_destroy(&plan)
	if !plan_ok {
		return {}, false, fmt.aprintf("the timeline has no exportable plan")
	}
	resolved, resolve_ok, resolve_err := export.plan_resolve_sources(&plan, timeline.sources[:])
	if !resolve_ok {
		return {}, false, resolve_err
	}
	defer delete(resolved)
	has_audio := export.plan_has_audio(&plan, resolved[:])

	preference := options.preference
	if preference == .Auto {
		preference = .Discrete
	}
	device, device_err := render_gpu.open(preference)
	if device_err != "" {
		return {}, false, fmt.aprintf("%s", device_err)
	}
	// Readers and textures are released before close: it may shut Media
	// Foundation down with the shared device.
	defer render_gpu.close(device)

	adapter := render_gpu.adapter_info(device)
	choices, choices_err := mf.encoder_choices(
		mf.MFT_CATEGORY_VIDEO_ENCODER,
		mf.MFT_ENUM_FLAG_ALL,
		mf.MFT_REGISTER_TYPE_INFO{guidMajorType = mf.MFMediaType_Video, guidSubtype = mf.MFVideoFormat_NV12},
		mf.MFT_REGISTER_TYPE_INFO{guidMajorType = mf.MFMediaType_Video, guidSubtype = mf.MFVideoFormat_H264},
		adapter.luid,
	)
	if choices_err != "" {
		return {}, false, fmt.aprintf("%s", choices_err)
	}
	hardware := mf.count_hardware(choices[:])
	mf.encoder_choices_destroy(&choices)
	if hardware == 0 {
		return {}, false, fmt.aprintf(
			"no hardware H.264 encoder on adapter %s (luid %d:%d)",
			adapter.name,
			adapter.luid.HighPart,
			adapter.luid.LowPart,
		)
	}

	readers := make([]Reader_Slot, len(timeline.sources))
	defer delete(readers)
	defer destroy_readers(readers)

	program_info, reader_ok, reader_err := ensure_reader(readers, resolved, program_source_index)
	if !reader_ok {
		return {}, false, reader_err
	}

	width := int(options.width)
	if width == 0 {
		width = int(program_info.Out_W)
	}
	width = even_round(width)
	height := int(program_info.Out_H)
	if program_info.Out_W > 0 {
		height = int(f64(width) * f64(program_info.Out_H) / f64(program_info.Out_W) + 0.5) & ~int(1)
	}
	height = max(height, 2)
	if width <= 0 {
		return {}, false, fmt.aprintf("the program source has no video size")
	}

	fps_n, fps_d := options.fps_n, options.fps_d
	if fps_n == 0 || fps_d == 0 {
		if program_info.Fps_N > 0 && program_info.Fps_D > 0 {
			fps_n = program_info.Fps_N
			fps_d = program_info.Fps_D
		} else if program_source.fps > 0 {
			fps_n = u32(f64(program_source.fps) * 1000.0 + 0.5)
			fps_d = 1000
		}
	}
	if fps_n == 0 || fps_d == 0 {
		return {}, false, fmt.aprintf("the program source has no frame rate")
	}
	rate := gcd(fps_n, fps_d)
	if rate == 0 {
		return {}, false, fmt.aprintf("the frame rate is invalid")
	}
	fps_n /= rate
	fps_d /= rate

	count := export.frame_count(duration, fps_n, fps_d)
	if count <= 0 {
		return {}, false, fmt.aprintf("the timeline has no frames")
	}
	frame_duration := export.frame_duration_100ns(fps_n, fps_d)
	if frame_duration <= 0 {
		return {}, false, fmt.aprintf("the frame rate is invalid")
	}

	bitrate := options.bitrate
	if bitrate == 0 {
		bitrate = DEFAULT_BITRATE
	}
	if options.bits_per_pixel > 0 {
		target := int(f64(width * height) * (f64(fps_n) / f64(fps_d)) * options.bits_per_pixel)
		if target > 0 {
			bitrate = u32(target)
		}
	}

	staging := fmt.aprintf("%s.partial.mp4", output)
	defer delete(staging)
	_ = os.remove(staging)
	completed := false
	defer {
		if !completed {
			_ = os.remove(staging)
		}
	}

	writer: mf.Writer
	writer_ok, writer_err := mf.writer_open(
		&writer,
		staging,
		u32(width),
		u32(height),
		fps_n,
		fps_d,
		bitrate,
		has_audio,
	)
	if !writer_ok {
		return {}, false, fmt.aprintf("%s", writer_err)
	}
	defer mf.writer_close(&writer)

	target: mf.Nv12_Target
	target_ok, target_err := mf.nv12_target_init(
		&target,
		u32(width),
		u32(height),
		u32(width),
		u32(height),
		fps_n,
		fps_d,
	)
	if !target_ok {
		return {}, false, fmt.aprintf("%s", target_err)
	}
	defer mf.nv12_target_destroy(&target)

	audio: export.Audio_PCM
	feed: Audio_Feed
	if has_audio {
		if export.control_cancelled(control) {
			return {}, false, fmt.aprintf("export cancelled")
		}
		audio_ok: bool
		audio_err: string
		audio, audio_ok, audio_err = export.audio_pcm_open(&plan, resolved[:], staging)
		if !audio_ok {
			return {}, false, audio_err
		}
	}
	defer if has_audio {
		if !feed.done {
			export.audio_pcm_kill(&audio)
		}
		export.audio_pcm_close(&audio)
	}

	layer_slots: [scene.MAX_LAYERS]Layer_Slot
	defer destroy_layers(device, &layer_slots)
	render_sources: [scene.MAX_LAYERS]render.Source
	gpu_sources: [scene.MAX_LAYERS]render_gpu.Source

	zoom_cache: scene.Zoom_Cache
	defer scene.zoom_cache_destroy(&zoom_cache)

	for index in 0 ..< count {
		if export.control_cancelled(control) {
			return {}, false, fmt.aprintf("export cancelled")
		}
		moment := export.frame_time(index, fps_n, fps_d)
		frame, _ := scene.frame_at(timeline, moment)
		program, has_program := scene.layer_for_track(frame, plan.program_track)
		zoom := scene.zoom_view_for(timeline, frame, program, has_program, moment, &zoom_cache)
		for layer_index in 0 ..< frame.count {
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
				return {}, false, fmt.aprintf(
					"could not decode %s at %.3f",
					source.path,
					layer.source_time,
				)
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
				sources = render_sources[:frame.count],
				zoom = zoom,
				width = width,
				height = height,
				background = [4]f32{0, 0, 0, 1},
			},
		)
		if !built {
			return {}, false, fmt.aprintf("the render graph did not build at frame %d", index)
		}
		rendered, has_frame := render_gpu.render_frame(device, graph, gpu_sources[:frame.count])
		if !has_frame {
			return {}, false, fmt.aprintf("the render frame failed at frame %d", index)
		}
		nv12, converted := mf.nv12_target_convert(
			&target,
			cast(^d3d11.ITexture2D)rendered.texture,
			nil,
		)
		if !converted {
			render_gpu.release(device, rendered)
			return {}, false, fmt.aprintf("the RGB to NV12 conversion failed at frame %d", index)
		}
		pts := i64(export.frame_time(index, fps_n, fps_d) * 1e7 + 0.5)
		if !mf.writer_write_video(&writer, nv12, pts, frame_duration) {
			render_gpu.release(device, rendered)
			return {}, false, fmt.aprintf("the hardware encoder rejected frame %d", index)
		}
		render_gpu.release(device, rendered)
		if has_audio && !pump_audio(&writer, &audio, &feed) {
			return {}, false, fmt.aprintf("the hardware encoder rejected the audio mix")
		}
		export.control_set_progress(control, f64(index+1)/f64(count))
	}

	if has_audio {
		drained, drain_err := drain_audio(&writer, &audio, &feed, control)
		if !drained {
			return {}, false, drain_err
		}
	}

	if finalize_ok, finalize_err := mf.writer_finalize(&writer); !finalize_ok {
		return {}, false, fmt.aprintf("%s", finalize_err)
	}
	mf.writer_close(&writer)
	if size := os.file_size_from_path(staging); size <= 0 {
		return {}, false, fmt.aprintf("the GPU export wrote an empty file at %s", staging)
	}
	if export.control_cancelled(control) {
		return {}, false, fmt.aprintf("export cancelled")
	}
	if rename_err := os.rename(staging, output); rename_err != nil {
		return {}, false, fmt.aprintf("could not move the export into place: %v", rename_err)
	}
	completed = true

	result.frames = count
	result.width = u32(width)
	result.height = u32(height)
	result.audio_frames = feed.frames
	if size := os.file_size_from_path(output); size > 0 {
		result.bytes = size
	}
	return result, true, ""
}

// The host keeps the feed's completion flag beside the pure splitter, which
// owns the carry and the PTS math (src/export/audio_feed.odin).
Audio_Feed :: struct {
	using split: export.Audio_Feed,
	done:        bool,
}

write_audio_spans :: proc(writer: ^mf.Writer, spans: []export.Audio_Span) -> bool {
	for span in spans {
		if !mf.writer_write_audio(writer, span.pcm, span.pts, span.dur) {
			return false
		}
	}
	return true
}

write_audio_chunk :: proc(writer: ^mf.Writer, feed: ^Audio_Feed, chunk: []u8) -> bool {
	merged: [export.AUDIO_PCM_BYTES_PER_FRAME]u8
	spans, count := export.audio_feed_chunk(&feed.split, chunk, merged[:])
	return write_audio_spans(writer, spans[:count])
}

// Non-blocking per-frame pump: the child fills its pipe while frames render,
// so the host drains what is ready instead of waiting on the mix.
pump_audio :: proc(writer: ^mf.Writer, pcm: ^export.Audio_PCM, feed: ^Audio_Feed) -> bool {
	buf: [16384]u8
	for _ in 0 ..< 64 {
		if feed.done {
			return true
		}
		has_data, exited := export.audio_pcm_poll(pcm)
		if has_data {
			n, _ := export.audio_pcm_read(pcm, buf[:])
			if !write_audio_chunk(writer, feed, buf[:n]) {
				return false
			}
		}
		if exited {
			feed.done = true
		} else if !has_data {
			return true
		}
	}
	return true
}

drain_audio :: proc(
	writer: ^mf.Writer,
	pcm: ^export.Audio_PCM,
	feed: ^Audio_Feed,
	control: ^export.Render_Control,
) -> (
	ok: bool,
	err: string,
) {
	buf: [16384]u8
	deadline := time.tick_now()
	for !feed.done {
		if export.control_cancelled(control) {
			return false, fmt.aprintf("export cancelled")
		}
		has_data, exited := export.audio_pcm_poll(pcm)
		if has_data {
			n, _ := export.audio_pcm_read(pcm, buf[:])
			if !write_audio_chunk(writer, feed, buf[:n]) {
				return false, fmt.aprintf("the hardware encoder rejected the audio mix")
			}
		}
		if exited {
			feed.done = true
			break
		}
		if !has_data {
			if time.tick_since(deadline) > 60 * time.Second {
				return false, fmt.aprintf("the audio mix did not finish")
			}
			time.sleep(1 * time.Millisecond)
		}
	}
	if span, has_tail := export.audio_feed_flush(&feed.split); has_tail {
		if !mf.writer_write_audio(writer, span.pcm, span.pts, span.dur) {
			return false, fmt.aprintf("the hardware encoder rejected the last audio frame")
		}
	}
	exited, code := export.audio_pcm_wait(pcm)
	if !exited {
		return false, fmt.aprintf("the audio mix did not exit")
	}
	if code != 0 {
		return false, fmt.aprintf("the audio mix exited with code %d", code)
	}
	return true, ""
}

ensure_reader :: proc(
	readers: []Reader_Slot,
	sources: []model.Timeline_Source,
	index: int,
) -> (
	info: mf.Info,
	ok: bool,
	err: string,
) {
	if index < 0 || index >= len(readers) || index >= len(sources) {
		return {}, false, fmt.aprintf("a layer references a missing source")
	}
	slot := &readers[index]
	source := sources[index]
	if source.path == "" {
		return {}, false, fmt.aprintf("a layer source has no path")
	}
	if source.width <= 0 || source.height <= 0 {
		return {}, false, fmt.aprintf("source %s has no video size", source.path)
	}
	if !slot.opened {
		opened, open_err := mf.open(&slot.reader, source.path, u32(source.width))
		if !opened {
			return {}, false, fmt.aprintf("%s", open_err)
		}
		slot.opened = true
	}
	return mf.info(&slot.reader), true, ""
}

ensure_layer_texture :: proc(
	device: ^render_gpu.Device,
	slot: ^Layer_Slot,
	source_index: int,
	path: string,
	info: mf.Info,
) -> (
	ok: bool,
	err: string,
) {
	if slot.texture != nil &&
	   slot.source == source_index &&
	   slot.width == info.Out_W &&
	   slot.height == info.Out_H {
		return true, ""
	}
	destroy_layer(device, slot)
	texture, created := mf.create_output_texture(info.Out_W, info.Out_H)
	if !created {
		return false, fmt.aprintf("could not create a decoder texture for %s", path)
	}
	view, adopted := render_gpu.adopt_texture(device, rawptr(texture), int(info.Out_W), int(info.Out_H))
	if !adopted {
		mf.destroy_output_texture(texture)
		return false, fmt.aprintf("could not adopt the decoder texture for %s", path)
	}
	slot^ = {
		source  = source_index,
		width   = info.Out_W,
		height  = info.Out_H,
		texture = texture,
		adopted = true,
		view    = view,
	}
	return true, ""
}

destroy_layer :: proc(device: ^render_gpu.Device, slot: ^Layer_Slot) {
	if slot.texture != nil {
		if slot.adopted {
			render_gpu.forget_texture(device, rawptr(slot.texture))
		}
		mf.destroy_output_texture(slot.texture)
	}
	slot^ = {}
}

destroy_layers :: proc(device: ^render_gpu.Device, slots: ^[scene.MAX_LAYERS]Layer_Slot) {
	for index in 0 ..< scene.MAX_LAYERS {
		destroy_layer(device, &slots[index])
	}
}

destroy_readers :: proc(readers: []Reader_Slot) {
	for &slot in readers {
		if slot.opened {
			mf.close(&slot.reader)
			slot.opened = false
		}
	}
}

even_round :: proc(value: int) -> int {
	if value <= 0 {
		return 0
	}
	return (value + 1) & ~int(1)
}

gcd :: proc(a, b: u32) -> u32 {
	x := a
	y := b
	for y != 0 {
		next := x % y
		x = y
		y = next
	}
	return x
}
