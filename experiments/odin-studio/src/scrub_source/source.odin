package scrub_source

import "core:fmt"

import "../media"
import "../media_ffmpeg"
import "../mf"

Cell :: struct {
	mf:       mf.Reader,
	ffmpeg:   media_ffmpeg.Session,
	fallback: media.Fallback,
}

force_ffmpeg: bool

configure :: proc(scrub_decoder: string) {
	force_ffmpeg = scrub_decoder == "ffmpeg"
}

want_mf :: proc() -> bool {
	return !force_ffmpeg
}

mf_open :: proc(data: rawptr, path: string, out_w: u32) -> (bool, media.Error) {
	reader := cast(^mf.Reader)data
	opened, err := mf.open(reader, path, out_w)
	if !opened {
		if err == "" {
			return false, media.make_error("Media Foundation rejected the source")
		}
		fmt.eprintln("scrub decoder: Media Foundation unavailable, using FFmpeg:", err)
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

mf_read :: proc(data: rawptr, dst: []u32) -> (pts, dur: i64, ok: bool) {
	return mf.read_next_argb(cast(^mf.Reader)data, dst)
}

mf_read_at :: proc(data: rawptr, seconds: f64, dst: []u32) -> (pts, dur: i64, ok: bool) {
	return mf.read_frame_argb(cast(^mf.Reader)data, seconds, dst)
}

mf_eof :: proc(data: rawptr) -> bool {
	reader := cast(^mf.Reader)data
	return reader.eos && !reader.error
}

mf_close :: proc(data: rawptr) {
	mf.close(cast(^mf.Reader)data)
}

reader_source :: proc(reader: ^mf.Reader) -> media.Source {
	return {
		data = rawptr(reader),
		open = mf_open,
		info = mf_info,
		seek = mf_seek,
		read = mf_read,
		read_at = mf_read_at,
		eof = mf_eof,
		close = mf_close,
	}
}

thread_init :: proc() -> (bool, string) {
	if !want_mf() {
		return false, ""
	}
	return mf.thread_init()
}

thread_shutdown :: proc() {
	mf.thread_shutdown()
}

cell_source :: proc(cell: ^Cell) -> media.Source {
	sources: [2]media.Source
	count := 0
	if want_mf() {
		sources[count] = reader_source(&cell.mf)
		count += 1
	}
	sources[count] = media_ffmpeg.source(&cell.ffmpeg)
	count += 1
	cell.fallback = media.new_fallback(sources[:count])
	return media.source(&cell.fallback)
}
