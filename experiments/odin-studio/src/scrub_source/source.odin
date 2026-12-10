package scrub_source

import d3d11 "vendor:directx/d3d11"

import "../media"
import "../mf"

Cell :: struct {
	mf: mf.Reader,
}

mf_open :: proc(data: rawptr, path: string, out_w: u32) -> (bool, media.Error) {
	reader := cast(^mf.Reader)data
	// ARGB32 keeps the decoder output B8G8R8A8, matching the caller texture so
	// the retention window can serve with a lossless 1:1 copy instead of a
	// video-processor blit.
	opened, err := mf.open_subtype(reader, path, out_w, mf.MFVideoFormat_ARGB32, decoder_pool = true)
	reader.retention_enabled = opened
	if !opened {
		if err == "" {
			return false, media.make_error("Media Foundation rejected the source")
		}
		result := media.make_error("%s", err)
		delete(err)
		return false, result
	}
	return true, {}
}

mf_info :: proc(data: rawptr) -> media.Info {
	info := mf.info(cast(^mf.Reader)data)
	fps := info.Fps_D > 0 ? f64(info.Fps_N) / f64(info.Fps_D) : 30
	return {
		out_w = int(info.Out_W),
		out_h = int(info.Out_H),
		fps = fps,
		hardware = true,
		retained = info.Retained,
		retention_failures = info.Retention_Failures,
		ring_bytes = info.Ring_Bytes,
		reader_seeks = info.Seeks,
		decoded_frames = info.Decoded_Frames,
		retain_serves = info.Retain_Serves,
		retain_misses = info.Retain_Misses,
		retain_miss_first_gop = info.Retain_Miss_First_Gop,
		retain_miss_gop_evicted = info.Retain_Miss_Gop_Evicted,
		retain_miss_unknown_gop = info.Retain_Miss_Unknown_Gop,
		retain_miss_gop_held = info.Retain_Miss_Gop_Held,
		seek_ns = info.Seek_Ns,
		read_ns = info.Read_Ns,
		retain_copy_ns = info.Retain_Copy_Ns,
		retain_lock_ns = info.Retain_Lock_Ns,
		retain_serve_copy_ns = info.Retain_Serve_Copy_Ns,
		retain_push_copy_ns = info.Retain_Push_Copy_Ns,
		retain_gpu_ns = info.Retain_Gpu_Ns,
		retain_timing_resolved = info.Retain_Timing_Resolved,
		retain_timing_pending = info.Retain_Timing_Pending,
		retain_timing_dropped = info.Retain_Timing_Dropped,
		retain_timing_disjoint = info.Retain_Timing_Disjoint,
		blit_ns = info.Blit_Ns,
	}
}

mf_seek :: proc(data: rawptr, seconds: f64) -> bool {
	return mf.seek(cast(^mf.Reader)data, seconds)
}

mf_read_texture :: proc(data: rawptr, _: []u32, texture: rawptr) -> (pts, dur: i64, ok: bool) {
	return mf.read_next_texture(cast(^mf.Reader)data, texture)
}

mf_read_at_texture :: proc(
	data: rawptr,
	seconds: f64,
	_: []u32,
	texture: rawptr,
) -> (
	pts, dur: i64,
	ok: bool,
) {
	reader := cast(^mf.Reader)data
	return mf.read_frame_into(
		reader,
		seconds,
		cast(^d3d11.ITexture2D)texture,
		reader.out_w,
		reader.out_h,
	)
}

mf_eof :: proc(data: rawptr) -> bool {
	reader := cast(^mf.Reader)data
	return reader.eos && !reader.error
}

mf_gop_end :: proc(data: rawptr, at: i64) -> (end: i64, ok: bool) {
	return mf.gop_end(cast(^mf.Reader)data, at)
}

mf_retain_forward :: proc(
	data: rawptr,
	request: i64,
	budget: int,
	cancel: proc(userdata: rawptr) -> bool,
	cancel_userdata: rawptr,
) {
	_ = mf.retain_forward(cast(^mf.Reader)data, request, budget, cancel, cancel_userdata)
}

mf_gop_prev :: proc(data: rawptr, at: i64) -> (start, end: i64, ok: bool) {
	return mf.gop_prev(cast(^mf.Reader)data, at)
}

mf_prefetch_free :: proc(data: rawptr) -> int {
	return mf.prefetch_free(cast(^mf.Reader)data)
}

mf_retain_backward :: proc(
	data: rawptr,
	span_start, span_end: i64,
	budget: int,
	cancel: proc(userdata: rawptr) -> bool,
	cancel_userdata: rawptr,
) {
	_ = mf.retain_backward(
		cast(^mf.Reader)data,
		span_start,
		span_end,
		budget,
		cancel,
		cancel_userdata,
	)
}

mf_close :: proc(data: rawptr) {
	mf.close(cast(^mf.Reader)data)
}

// No CPU `read`/`read_at` ports: the scrub service must take the GPU texture
// path, so a missing texture hook fails to produce a frame instead of silently
// decoding on the CPU.
reader_source :: proc(reader: ^mf.Reader) -> media.Source {
	return {
		data = rawptr(reader),
		open = mf_open,
		info = mf_info,
		seek = mf_seek,
		read_texture = mf_read_texture,
		read_at_texture = mf_read_at_texture,
		gop_end = mf_gop_end,
		retain_forward = mf_retain_forward,
		gop_prev = mf_gop_prev,
		prefetch_free = mf_prefetch_free,
		retain_backward = mf_retain_backward,
		eof = mf_eof,
		close = mf_close,
	}
}

thread_init :: proc() -> (bool, string) {
	mf.set_context_class(.Scrub)
	return mf.thread_init()
}

thread_shutdown :: proc() {
	mf.thread_shutdown()
}

cell_source :: proc(cell: ^Cell) -> media.Source {
	return reader_source(&cell.mf)
}
