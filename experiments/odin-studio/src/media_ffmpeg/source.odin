package media_ffmpeg

import "core:fmt"
import "core:os/os2"
import "core:strings"
import "core:time"

import "../child"
import "../ffmpeg"
import "../media"
import "../ppm"
import "../preview_policy"

SUITE_PATH :: "src/media_ffmpeg"

READ_CHUNK :: 256 * 1024
STDERR_TAIL_MAX :: 2048

Session :: struct {
	child:      child.Child,
	path:       string,
	out_w:      int,
	out_h:      int,
	rate:       f64,
	next_frame: i64,
	buffer:     [dynamic]u8,
	stderr:     [dynamic]u8,
	error:      media.Error,
	eof:        bool,
}

frame_pts :: proc(frame: i64, rate: f64) -> i64 {
	if rate <= 0 {
		return 0
	}
	return i64(f64(frame) * 1e7 / rate)
}

frame_duration :: proc(rate: f64) -> i64 {
	if rate <= 0 {
		return 0
	}
	return i64(1e7 / rate)
}

@(private)
drain_stderr :: proc(session: ^Session) {
	if session.child.stderr == nil {
		return
	}
	buf: [4096]u8
	for {
		has, _ := os2.pipe_has_data(session.child.stderr)
		if !has {
			return
		}
		count, _ := os2.read(session.child.stderr, buf[:])
		if count <= 0 {
			return
		}
		_, _ = append(&session.stderr, ..buf[:count])
		if overflow := len(session.stderr) - STDERR_TAIL_MAX; overflow > 0 {
			copy(session.stderr[:], session.stderr[overflow:])
			resize(&session.stderr, STDERR_TAIL_MAX)
		}
	}
}

@(private)
exit_error :: proc(state: os2.Process_State, stderr: []byte) -> media.Error {
	if state.exit_code == 0 {
		return {}
	}
	failure := ffmpeg.process_failure("ffmpeg", state.exit_code, stderr)
	defer delete(failure)
	return media.make_error("FFmpeg source: %s", failure)
}

@(private)
finish_stream :: proc(session: ^Session) {
	drain_stderr(session)
	state, wait_err := child.wait(&session.child, 0)
	if wait_err != nil {
		session.error = media.make_error("FFmpeg source: could not reap ffmpeg: %v", wait_err)
		return
	}
	if !state.exited {
		session.error = media.make_error("FFmpeg source: the stream ended before ffmpeg exited")
		return
	}
	failure := exit_error(state, session.stderr[:])
	if failure.present {
		session.error = failure
		return
	}
	session.eof = true
}

read_more :: proc(session: ^Session) -> bool {
	if session.error.present || session.child.stdout == nil {
		return false
	}
	chunk: [READ_CHUNK]u8
	misses := 0
	for {
		drain_stderr(session)
		// A descendant of the child can keep the write end open, so end the
		// stream on the child's exit; see src/child.
		has_data, exited := child.poll(&session.child)
		if has_data {
			count, _ := child.read(&session.child, chunk[:])
			if count > 0 {
				append(&session.buffer, ..chunk[:count])
				return true
			}
		}
		if exited {
			finish_stream(session)
			return false
		}
		if misses < 64 {
			time.sleep(0)
			misses += 1
		} else {
			time.sleep(1 * time.Millisecond)
		}
	}
}

trim_buffer :: proc(session: ^Session, count: int) {
	if count <= 0 {
		return
	}
	remaining := max(len(session.buffer) - count, 0)
	copy(session.buffer[:remaining], session.buffer[count:])
	resize(&session.buffer, remaining)
}

frame_header :: proc(session: ^Session) -> (header: ppm.Ppm_Header, ok: bool) {
	for {
		value, state := ppm.parse_ppm_header(session.buffer[:])
		switch state {
		case .Bad:
			session.error = media.make_error("FFmpeg source: invalid PPM frame")
			return {}, false
		case .Need_More:
			if !read_more(session) {
				return {}, false
			}
			continue
		case .Ok:
			total := value.offset + value.width * value.height * 3
			if len(session.buffer) < total {
				if !read_more(session) {
					return {}, false
				}
				continue
			}
			return value, true
		}
	}
}

peek_frame :: proc(session: ^Session) -> (width, height: int, ok: bool) {
	header, found := frame_header(session)
	if !found {
		return 0, 0, false
	}
	return header.width, header.height, true
}

read_frame :: proc(session: ^Session, dst: []u32) -> (width, height: int, ok: bool) {
	header, found := frame_header(session)
	if !found {
		return 0, 0, false
	}
	total := header.offset + header.width * header.height * 3
	rgb := session.buffer[header.offset:total]
	if len(dst) > 0 {
		if len(dst) < header.width * header.height {
			session.error = media.make_error(
				"FFmpeg source: frame %dx%d does not fit the reader buffer",
				header.width,
				header.height,
			)
			return 0, 0, false
		}
		ppm.pack_argb(dst, rgb)
	}
	trim_buffer(session, total)
	return header.width, header.height, true
}

spawn :: proc(session: ^Session, seconds: f64) -> bool {
	child.kill(&session.child)
	if session.child.process.handle != 0 {
		_, _ = child.wait(&session.child, 2 * time.Second)
	}
	child.close(&session.child)
	resize(&session.buffer, 0)
	resize(&session.stderr, 0)
	session.error = {}
	session.eof = false

	start_seconds := max(seconds, 0)
	start_buf: [32]u8
	start_text := fmt.bprintf(start_buf[:], "%.6f", start_seconds)
	rate_buf: [32]u8
	rate_text := fmt.bprintf(rate_buf[:], "%.6f", session.rate)
	filter_buf: [96]u8
	filter := fmt.bprintf(filter_buf[:], "fps=%s,scale=%d:-2", rate_text, session.out_w)
	args := []string{
		ffmpeg.ffmpeg_path(),
		"-hide_banner",
		"-loglevel", "error",
		"-threads", "4",
		"-ss", start_text,
		"-i", session.path,
		"-an", "-sn", "-dn",
		"-vf", filter,
		"-f", "image2pipe",
		"-vcodec", "ppm",
		"-",
	}
	spawned, started, spawn_err := child.spawn_stderr(args)
	if !started {
		session.error = media.make_error("FFmpeg source: %s", spawn_err)
		delete(spawn_err)
		return false
	}
	session.child = spawned
	session.next_frame = i64(start_seconds * session.rate + 0.5)
	return true
}

session_open :: proc(session: ^Session, path: string, out_w: int) -> (bool, media.Error) {
	return session_open_at(session, path, out_w, 0)
}

session_open_at :: proc(session: ^Session, path: string, out_w: int, seconds: f64) -> (bool, media.Error) {
	session_close(session)
	_, _, fps, probe_err := ffmpeg.probe_video(path)
	if probe_err != "" {
		err := media.make_error("ffprobe: %s", probe_err)
		delete(probe_err)
		return false, err
	}
	rate := f64(fps)
	if rate < 1 || rate > 240 {
		rate = 30
	}
	session.rate = preview_policy.rate(rate)
	session.out_w = max(out_w &~ 1, 2)
	session.path = strings.clone(path)
	if !spawn(session, max(seconds, 0)) {
		error := session.error
		session_close(session)
		return false, error
	}
	width, height, ok := peek_frame(session)
	if !ok || width <= 0 || height <= 0 {
		error := session.error.present ? session.error : media.make_error(
			"FFmpeg source: no frames in %s",
			path,
		)
		session_close(session)
		return false, error
	}
	session.out_w = width
	session.out_h = height
	return true, {}
}

session_info :: proc(session: ^Session) -> media.Info {
	return {
		out_w = session.out_w,
		out_h = session.out_h,
		fps = session.rate,
	}
}

session_seek :: proc(session: ^Session, seconds: f64) -> bool {
	if session.path == "" {
		return false
	}
	return spawn(session, seconds)
}

session_read :: proc(session: ^Session, dst: []u32) -> (pts, dur: i64, ok: bool) {
	width, height, frame_ok := read_frame(session, dst)
	if !frame_ok {
		return 0, 0, false
	}
	if width != session.out_w || height != session.out_h {
		session.error = media.make_error(
			"FFmpeg source: frame size changed from %dx%d to %dx%d",
			session.out_w,
			session.out_h,
			width,
			height,
		)
		return 0, 0, false
	}
	pts = frame_pts(session.next_frame, session.rate)
	dur = frame_duration(session.rate)
	session.next_frame += 1
	return pts, dur, true
}

session_read_at :: proc(session: ^Session, seconds: f64, dst: []u32) -> (pts, dur: i64, ok: bool) {
	if session.rate <= 0 {
		return 0, 0, false
	}
	start := max(seconds - 0.5 / session.rate - 0.001, 0)
	if !session_seek(session, start) {
		return 0, 0, false
	}
	return session_read(session, dst)
}

session_close :: proc(session: ^Session) {
	child.kill(&session.child)
	if session.child.process.handle != 0 {
		_, _ = child.wait(&session.child, 2 * time.Second)
	}
	child.close(&session.child)
	if session.path != "" {
		delete(session.path)
	}
	delete(session.buffer)
	session.buffer = nil
	delete(session.stderr)
	session.stderr = nil
	session.path = ""
	session.out_w = 0
	session.out_h = 0
	session.rate = 0
	session.next_frame = 0
	session.error = {}
	session.eof = false
}

source_open :: proc(data: rawptr, path: string, out_w: u32) -> (bool, media.Error) {
	return session_open(cast(^Session)data, path, int(out_w))
}

source_open_at :: proc(data: rawptr, path: string, out_w: u32, seconds: f64) -> (bool, media.Error) {
	return session_open_at(cast(^Session)data, path, int(out_w), seconds)
}

source_info :: proc(data: rawptr) -> media.Info {
	return session_info(cast(^Session)data)
}

source_seek :: proc(data: rawptr, seconds: f64) -> bool {
	return session_seek(cast(^Session)data, seconds)
}

source_read :: proc(data: rawptr, dst: []u32) -> (pts, dur: i64, ok: bool) {
	return session_read(cast(^Session)data, dst)
}

source_read_at :: proc(data: rawptr, seconds: f64, dst: []u32) -> (pts, dur: i64, ok: bool) {
	return session_read_at(cast(^Session)data, seconds, dst)
}

source_eof :: proc(data: rawptr) -> bool {
	session := cast(^Session)data
	return session.eof && !session.error.present
}

source_close :: proc(data: rawptr) {
	session_close(cast(^Session)data)
}

source :: proc(session: ^Session) -> media.Source {
	return {
		data = rawptr(session),
		open = source_open,
		open_at = source_open_at,
		info = source_info,
		seek = source_seek,
		read = source_read,
		read_at = source_read_at,
		eof = source_eof,
		close = source_close,
	}
}
