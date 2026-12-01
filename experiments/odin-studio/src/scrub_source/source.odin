package scrub_source

import "core:fmt"

import d3d11 "vendor:directx/d3d11"

import "../media"
import "../mf"

Cell :: struct {
	mf: mf.Reader,
}

// CAP_SCRUB_DECODER is a diagnostic switch from when scrub could pick FFmpeg.
// Exact frames are Media Foundation only now; naming ffmpeg is reported, not
// obeyed, so the environment can never turn a software decoder into preview.
configure :: proc(scrub_decoder: string) {
	if scrub_decoder == "ffmpeg" {
		fmt.eprintln(
			"scrub: CAP_SCRUB_DECODER=ffmpeg is diagnostic-only; exact frames use Media Foundation",
		)
	}
}

mf_open :: proc(data: rawptr, path: string, out_w: u32) -> (bool, media.Error) {
	reader := cast(^mf.Reader)data
	opened, err := mf.open(reader, path, out_w)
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
		eof = mf_eof,
		close = mf_close,
	}
}

thread_init :: proc() -> (bool, string) {
	return mf.thread_init()
}

thread_shutdown :: proc() {
	mf.thread_shutdown()
}

cell_source :: proc(cell: ^Cell) -> media.Source {
	return reader_source(&cell.mf)
}
