package export_gpu

import "core:fmt"
import "core:os"
import "core:time"

import d3d11 "vendor:directx/d3d11"

import "../export"
import "../frame_budget"
import "../mf"
import "../model"
import "../render"
import "../render_gpu"
import "../scene"

Options :: struct {
	width:          u32,
	height:         u32,
	fps_n:          u32,
	fps_d:          u32,
	bitrate:        u32,
	bits_per_pixel: f64,
	preference:     render.Preference,
}

Result :: struct {
	frames:          int,
	bytes:           i64,
	width:           u32,
	height:          u32,
	audio_frames:    i64,
	effects:         int,
	peak_readers:    int,
	reader_opens:    int,
	reader_evictions: int,
	reader_cap:      int,
}

DEFAULT_BITRATE :: u32(8_000_000)

// Export and the still renderer share the adapter policy: the discrete device,
// no software fallback. render_gpu.open also enforces D3D11 feature level 11_0
// and rejects a software adapter.
open_device :: proc(preference: render.Preference) -> (device: ^render_gpu.Device, err: string) {
	chosen := preference
	if chosen == .Auto {
		chosen = .Discrete
	}
	mf.set_context_class(.Export)
	return render_gpu.open(chosen)
}

Reader_Slot :: struct {
	opened:   bool,
	reserved: int,
	reader:   mf.Reader,
}

EXPORT_READER_BYTES :: 4 << 20

// Capacity is concurrent frame demand, not the timeline source count: one
// primary reader per drawn layer plus one outgoing reader per active
// transition. The pure LRU table in `export` decides slots; this host owns the
// Media Foundation handles behind them.
EXPORT_READER_CAP :: export.READER_POOL_MAX

Reader_Set :: struct {
	slots:  [EXPORT_READER_CAP]Reader_Slot,
	pool:   export.Reader_Pool,
	budget: ^frame_budget.Shared,
}

init_reader_set :: proc(readers: ^Reader_Set) {
	export.reader_pool_init(&readers.pool, EXPORT_READER_CAP)
}

Layer_Slot :: struct {
	source:  int,
	width:   u32,
	height:  u32,
	texture: ^d3d11.ITexture2D,
	adopted: bool,
	view:    render_gpu.Source,
}

// The primary (incoming) and outgoing halves of a layer. They are separate
// slots so a crossfade can decode both without one source key evicting the
// other, even when both sides reference the same media.
Layer_Slots :: struct {
	primary: Layer_Slot,
	from:    Layer_Slot,
}

run :: proc(
	timeline: ^model.Timeline,
	output: string,
	control: ^export.Render_Control,
	options := Options{},
	budget: ^frame_budget.Shared = nil,
) -> (
	result: Result,
	ok: bool,
	err: string,
) {
	if output == "" {
		return {}, false, fmt.aprintf("output path is empty")
	}
	prepared, prepared_ok, prepared_err := prepare_plan(timeline)
	defer destroy_prepared(&prepared)
	if !prepared_ok {
		return {}, false, prepared_err
	}
	duration := prepared.duration
	has_audio := prepared.has_audio

	preference := options.preference
	device, device_err := open_device(preference)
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

	readers: Reader_Set
	init_reader_set(&readers)
	readers.budget = budget
	defer destroy_readers(&readers)

	output_info, output_ok, output_err := prepare_output(
		prepared.resolved,
		prepared.program_source_index,
		&readers,
		options.width,
		options.fps_n,
		options.fps_d,
		options.height,
	)
	if !output_ok {
		return {}, false, output_err
	}
	width := output_info.width
	height := output_info.height
	fps_n := output_info.fps_n
	fps_d := output_info.fps_d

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
		audio, audio_ok, audio_err = export.audio_pcm_open(&prepared.plan, prepared.resolved[:], staging)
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

	layer_slots: [scene.MAX_LAYERS]Layer_Slots
	defer destroy_layers(device, &layer_slots)

	zoom_cache: scene.Zoom_Cache
	defer scene.zoom_cache_destroy(&zoom_cache)

	for index in 0 ..< count {
		if export.control_cancelled(control) {
			return {}, false, fmt.aprintf("export cancelled")
		}
		moment := export.frame_time(index, fps_n, fps_d)
		rendered, rendered_ok, render_err := render_output_frame(
			timeline,
			&prepared.plan,
			prepared.resolved,
			device,
			&readers,
			&layer_slots,
			&zoom_cache,
			moment,
			width,
			height,
		)
		if !rendered_ok {
			return {}, false, render_err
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
	result.effects = render_gpu.stats(device).effects
	result.peak_readers = readers.pool.peak
	result.reader_opens = readers.pool.opens
	result.reader_evictions = readers.pool.evictions
	result.reader_cap = readers.pool.capacity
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

// ensure_reader pins one source for the current frame and returns its slot. A
// pool miss opens lazily (which may seek); a full pool first closes the least
// recently used idle reader, never the one this frame is reading.
ensure_reader :: proc(
	readers: ^Reader_Set,
	sources: []model.Timeline_Source,
	index: int,
) -> (
	slot: ^Reader_Slot,
	info: mf.Info,
	ok: bool,
	err: string,
) {
	if index < 0 || index >= len(sources) {
		return nil, {}, false, fmt.aprintf("a layer references a missing source")
	}
	source := sources[index]
	if source.path == "" {
		return nil, {}, false, fmt.aprintf("a layer source has no path")
	}
	if source.width <= 0 || source.height <= 0 {
		return nil, {}, false, fmt.aprintf("source %s has no video size", source.path)
	}
	acquired, has_slot := export.reader_pool_acquire(&readers.pool, index)
	if !has_slot {
		return nil, {}, false, fmt.aprintf(
			"frame reader demand exceeded the %d-reader pool",
			readers.pool.capacity,
		)
	}
	slot = &readers.slots[acquired.slot]
	if acquired.kind == .Evict_Open {
		close_reader(readers, slot)
	}
	if !slot.opened {
		if readers.budget != nil {
			if !frame_budget.shared_reserve(readers.budget, .Export, EXPORT_READER_BYTES).admitted {
				export.reader_pool_abort(&readers.pool, acquired.slot)
				return nil, {}, false, fmt.aprintf("frame budget exhausted for an export reader")
			}
		}
		opened, open_err := mf.open(&slot.reader, source.path, u32(source.width))
		if !opened {
			export.reader_pool_abort(&readers.pool, acquired.slot)
			if readers.budget != nil {
				frame_budget.shared_release(readers.budget, .Export, EXPORT_READER_BYTES)
			}
			return nil, {}, false, fmt.aprintf("%s", open_err)
		}
		slot.opened = true
		slot.reserved = readers.budget != nil ? EXPORT_READER_BYTES : 0
		export.reader_pool_opened(&readers.pool)
	}
	return slot, mf.info(&slot.reader), true, ""
}

close_reader :: proc(readers: ^Reader_Set, slot: ^Reader_Slot) {
	if slot.opened {
		mf.close(&slot.reader)
		slot.opened = false
	}
	if slot.reserved > 0 {
		frame_budget.shared_release(readers.budget, .Export, slot.reserved)
		slot.reserved = 0
	}
	slot.reader = {}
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

destroy_layers :: proc(device: ^render_gpu.Device, slots: ^[scene.MAX_LAYERS]Layer_Slots) {
	for index in 0 ..< scene.MAX_LAYERS {
		destroy_layer(device, &slots[index].primary)
		destroy_layer(device, &slots[index].from)
	}
}

destroy_readers :: proc(readers: ^Reader_Set) {
	for &slot in readers.slots {
		close_reader(readers, &slot)
	}
	export.reader_pool_clear(&readers.pool)
}

// end_reader_frame closes readers that fell out of the warm window. It runs
// after the frame's render, so no reader is closed while it is being read.
end_reader_frame :: proc(readers: ^Reader_Set) {
	trim := export.reader_pool_end_frame(&readers.pool)
	for index in 0 ..< trim.count {
		close_reader(readers, &readers.slots[trim.slots[index]])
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
