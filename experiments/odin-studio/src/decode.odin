package main

import "core:c"
import "core:fmt"
import "core:sync"
import "core:time"

import "bui"
import "ffmpeg"
import "harness"
import "media"
import "media_ffmpeg"
import "mf"
import "preview_policy"
import "scrub"

Decode_Cell :: struct {
	mf:       mf.Reader,
	ffmpeg:   media_ffmpeg.Session,
	fallback: media.Fallback,
}

decode_scrub: scrub.Service
decode_cell: ^Decode_Cell
decode_running: b32
decode_current_ib: ^bui.BKImBuf

scrub_rate :: preview_policy.rate
scrub_frame_index :: preview_policy.frame_index

mf_scrub_open :: proc(data: rawptr, path: string, out_w: u32) -> (bool, media.Error) {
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

mf_scrub_info :: proc(data: rawptr) -> media.Info {
	info := mf.info(cast(^mf.Reader)data)
	fps := info.Fps_D > 0 ? f64(info.Fps_N) / f64(info.Fps_D) : 30
	return {
		out_w = int(info.Out_W),
		out_h = int(info.Out_H),
		fps = fps,
		hardware = true,
	}
}

mf_scrub_seek :: proc(data: rawptr, seconds: f64) -> bool {
	return mf.seek(cast(^mf.Reader)data, seconds)
}

mf_scrub_read :: proc(data: rawptr, dst: []u32) -> (pts, dur: i64, ok: bool) {
	return mf.read_next_argb(cast(^mf.Reader)data, dst)
}

mf_scrub_read_at :: proc(data: rawptr, seconds: f64, dst: []u32) -> (pts, dur: i64, ok: bool) {
	return mf.read_frame_argb(cast(^mf.Reader)data, seconds, dst)
}

mf_scrub_eof :: proc(data: rawptr) -> bool {
	reader := cast(^mf.Reader)data
	return reader.eos && !reader.error
}

mf_scrub_close :: proc(data: rawptr) {
	mf.close(cast(^mf.Reader)data)
}

mf_scrub_source :: proc(reader: ^mf.Reader) -> media.Source {
	return {
		data = rawptr(reader),
		open = mf_scrub_open,
		info = mf_scrub_info,
		seek = mf_scrub_seek,
		read = mf_scrub_read,
		read_at = mf_scrub_read_at,
		eof = mf_scrub_eof,
		close = mf_scrub_close,
	}
}

scrub_thread_init :: proc() -> (bool, string) {
	if !decode_want_mf() {
		return false, ""
	}
	return mf.thread_init()
}

scrub_thread_shutdown :: proc() {
	mf.thread_shutdown()
}

scrub_force_ffmpeg: bool

decode_configure :: proc(scrub_decoder: string) {
	scrub_force_ffmpeg = scrub_decoder == "ffmpeg"
}

decode_want_mf :: proc() -> bool {
	return !scrub_force_ffmpeg
}

decode_cell_source :: proc(cell: ^Decode_Cell) -> media.Source {
	sources: [2]media.Source
	count := 0
	if decode_want_mf() {
		sources[count] = mf_scrub_source(&cell.mf)
		count += 1
	}
	sources[count] = media_ffmpeg.source(&cell.ffmpeg)
	count += 1
	cell.fallback = media.new_fallback(sources[:count])
	return media.source(&cell.fallback)
}

decode_start :: proc() {
	if bool(sync.atomic_load(&decode_running)) {
		return
	}
	if decode_cell == nil {
		cell := new(Decode_Cell)
		decode_cell = cell
		scrub.init(
			&decode_scrub,
			decode_cell_source(cell),
			scrub.Hooks{thread_init = scrub_thread_init, thread_shutdown = scrub_thread_shutdown},
		)
	}
	_ = scrub.start(&decode_scrub)
	if scrub.is_running(&decode_scrub) {
		sync.atomic_store(&decode_running, true)
	}
}

decode_release_frame :: proc() {
	if decode_current_ib != nil {
		bui.BK_imbuf_free(decode_current_ib)
		decode_current_ib = nil
	}
}

decode_stop :: proc() {
	if !bool(sync.atomic_load(&decode_running)) {
		return
	}
	scrub.shutdown(&decode_scrub)
	decode_release_frame()
	sync.atomic_store(&decode_running, false)
}

decode_request :: proc(source: int, path: string, at, fps: f64, out_w: int) {
	if path == "" || source < 0 {
		return
	}
	decode_start()
	if !bool(sync.atomic_load(&decode_running)) {
		return
	}
	scrub.request(&decode_scrub, source, path, at, fps, out_w)
}

Decode_Stats :: struct {
	requests: int,
	restarts: int,
	seeks:    int,
	backend:  string,
}

decode_stats :: proc() -> Decode_Stats {
	stats := scrub.stats(&decode_scrub)
	result := Decode_Stats {
		requests = stats.requests,
		restarts = stats.restarts,
		seeks = stats.seeks,
	}
	if stats.has_session {
		result.backend = stats.hardware ? "mf" : "ffmpeg"
	} else if stats.has_backend {
		result.backend = stats.last_hardware ? "mf" : "ffmpeg"
	} else {
		result.backend = "none"
	}
	return result
}

decode_imbuf :: proc(frame: scrub.Frame, previous: ^^bui.BKImBuf) -> ^bui.BKImBuf {
	if len(frame.pixels) == 0 || frame.width <= 0 || frame.height <= 0 {
		return nil
	}
	ib := bui.BK_imbuf_from_argb(raw_data(frame.pixels), c.int(frame.width), c.int(frame.height))
	if ib == nil {
		return nil
	}
	if previous != nil && previous^ != nil {
		bui.BK_imbuf_free(previous^)
	}
	if previous != nil {
		previous^ = ib
	}
	return ib
}

decode_take :: proc() -> (ib: ^bui.BKImBuf, source: int, at: f64, ok: bool) {
	if !bool(sync.atomic_load(&decode_running)) {
		return
	}
	frame, frame_source, frame_at, taken := scrub.take(&decode_scrub)
	if !taken {
		return
	}
	ib = decode_imbuf(frame, &decode_current_ib)
	scrub.release(&decode_scrub)
	if ib == nil {
		return
	}
	return ib, frame_source, frame_at, true
}

decode_take_source :: proc(source: int) -> (ib: ^bui.BKImBuf, at: f64, ok: bool) {
	if !bool(sync.atomic_load(&decode_running)) {
		return
	}
	frame, frame_at, taken := scrub.take_source(&decode_scrub, source)
	if !taken {
		return
	}
	ib = decode_imbuf(frame, &decode_current_ib)
	scrub.release(&decode_scrub)
	if ib == nil {
		return
	}
	return ib, frame_at, true
}

decode_wait :: proc(timeout: time.Duration) -> bool {
	if !bool(sync.atomic_load(&decode_running)) {
		return false
	}
	return scrub.wait(&decode_scrub, timeout)
}

decode_invalidate :: proc(source: int) {
	scrub.invalidate(&decode_scrub, source)
}

decode_live_sessions :: proc() -> int {
	return scrub.live_sessions(&decode_scrub)
}

decode_test :: proc(path: string) {
	harness.test_begin("decode", .Hardware)
	if path == "" {
		harness.test_abort("no input")
		return
	}
	decode_start()
	defer decode_stop()
	_, src_w, src_h, _, _, _ := ffmpeg.probe_media(path)
	width := preview_policy.width_for(src_w, src_h, preview_width_cap)
	times := [7]f64{0.0, 0.1, 0.2, 0.3, 0.4, 10.0, 0.2}
	frames := 0
	for at in times {
		started := time.now()
		decode_request(0, path, at, 30, width)
		deadline := time.now()
		found := false
		for time.since(deadline) < 8 * time.Second {
			if !decode_wait(8 * time.Second) {
				break
			}
			ib, _, frame_at, ok := decode_take()
			if !ok {
				continue
			}
			if scrub_frame_index(frame_at, 30) != scrub_frame_index(at, 30) {
				continue
			}
			width_px, height_px: c.int
			_ = bui.BK_imbuf_size(ib, &width_px, &height_px)
			elapsed := time.duration_milliseconds(time.since(started))
			fmt.println("decode-test frame", at, "at", frame_at, "size", width_px, height_px, "ms", elapsed)
			found = width_px > 0 && height_px > 0
			if found {
				frames += 1
			}
			break
		}
		if !found {
			harness.test_abort("timed out at %.2f s", at)
			return
		}
	}

	started := time.now()
	decode_request(0, path, 0.1, 30, width)
	deadline := time.now()
	for time.since(deadline) < 2 * time.Second {
		if !decode_wait(2 * time.Second) {
			break
		}
		if _, _, _, ok := decode_take(); ok {
			elapsed := time.duration_milliseconds(time.since(started))
			stats := decode_stats()
			harness.test_metric("frames", f64(frames))
			harness.test_metric("cache_ms", elapsed)
			harness.test_metric("restarts", f64(stats.restarts))
			harness.test_metric("seeks", f64(stats.seeks))
			fmt.println("decode-test cache ms", elapsed)
			fmt.println(
				"decode-test decoder",
				stats.backend,
				"restarts",
				stats.restarts,
				"seeks",
				stats.seeks,
			)
			fmt.println("decode-test ok")
			harness.test_end()
			return
		}
	}
	harness.test_abort("cache miss")
}
