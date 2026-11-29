package media_ffmpeg

import "core:fmt"
import "core:strings"
import "core:time"

import "../child"
import "../ffmpeg"
import "../media"
import "../preview_policy"

SUITE_PATH :: "src/media_ffmpeg"

READ_CHUNK :: 256 * 1024

Ppm_State :: enum {
	Ok,
	Need_More,
	Bad,
}

Ppm_Header :: struct {
	width, height: int,
	offset:        int,
}

Session :: struct {
	child:      child.Child,
	path:       string,
	out_w:      int,
	out_h:      int,
	rate:       f64,
	next_frame: i64,
	buffer:     [dynamic]u8,
	error:      media.Error,
}

is_ppm_space :: proc(byte: u8) -> bool {
	return byte == ' ' || byte == '\t' || byte == '\r' || byte == '\n'
}

skip_ppm_space :: proc(data: []u8, index: ^int) -> Ppm_State {
	for {
		if index^ >= len(data) {
			return .Need_More
		}
		byte := data[index^]
		if is_ppm_space(byte) {
			index^ += 1
			continue
		}
		if byte == '#' {
			for index^ < len(data) && data[index^] != '\n' {
				index^ += 1
			}
			if index^ >= len(data) {
				return .Need_More
			}
			continue
		}
		return .Ok
	}
}

parse_ppm_int :: proc(data: []u8, index: ^int, value: ^int) -> Ppm_State {
	if index^ >= len(data) {
		return .Need_More
	}
	start := index^
	result := 0
	for index^ < len(data) && data[index^] >= '0' && data[index^] <= '9' {
		result = result * 10 + int(data[index^] - '0')
		index^ += 1
	}
	if index^ == start {
		return .Bad
	}
	if index^ >= len(data) {
		return .Need_More
	}
	value^ = result
	return .Ok
}

parse_ppm_header :: proc(data: []u8) -> (header: Ppm_Header, state: Ppm_State) {
	if len(data) < 2 {
		return {}, .Need_More
	}
	if data[0] != 'P' || data[1] != '6' {
		return {}, .Bad
	}
	index := 2
	state = skip_ppm_space(data, &index)
	if state != .Ok {
		return {}, state
	}
	state = parse_ppm_int(data, &index, &header.width)
	if state != .Ok {
		return {}, state
	}
	state = skip_ppm_space(data, &index)
	if state != .Ok {
		return {}, state
	}
	state = parse_ppm_int(data, &index, &header.height)
	if state != .Ok {
		return {}, state
	}
	state = skip_ppm_space(data, &index)
	if state != .Ok {
		return {}, state
	}
	maxval := 0
	state = parse_ppm_int(data, &index, &maxval)
	if state != .Ok {
		return {}, state
	}
	if maxval != 255 {
		return {}, .Bad
	}
	if index >= len(data) {
		return {}, .Need_More
	}
	if !is_ppm_space(data[index]) {
		return {}, .Bad
	}
	index += 1
	if header.width <= 0 || header.height <= 0 {
		return {}, .Bad
	}
	header.offset = index
	return header, .Ok
}

pack_argb :: proc(dst: []u32, rgb: []u8) {
	count := min(len(dst), len(rgb) / 3)
	for index in 0 ..< count {
		base := index * 3
		dst[index] = 0xFF000000 |
			u32(rgb[base]) << 16 |
			u32(rgb[base + 1]) << 8 |
			u32(rgb[base + 2])
	}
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

read_more :: proc(session: ^Session) -> bool {
	if session.child.stdout == nil {
		return false
	}
	chunk: [READ_CHUNK]u8
	misses := 0
	for {
		// Another child can inherit the write end, so end on the child's exit
		// instead of waiting for EOF; see src/child.
		has_data, exited := child.poll(&session.child)
		if has_data {
			count, _ := child.read(&session.child, chunk[:])
			if count > 0 {
				append(&session.buffer, ..chunk[:count])
				return true
			}
		}
		if exited {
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

read_frame :: proc(session: ^Session, dst: []u32) -> (width, height: int, ok: bool) {
	for {
		header, state := parse_ppm_header(session.buffer[:])
		switch state {
		case .Bad:
			session.error = media.make_error("FFmpeg source: invalid PPM frame")
			return 0, 0, false
		case .Need_More:
			if !read_more(session) {
				return 0, 0, false
			}
			continue
		case .Ok:
			size := header.width * header.height * 3
			total := header.offset + size
			if len(session.buffer) < total {
				if !read_more(session) {
					return 0, 0, false
				}
				continue
			}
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
				pack_argb(dst, rgb)
			}
			trim_buffer(session, total)
			return header.width, header.height, true
		}
	}
}

spawn :: proc(session: ^Session, seconds: f64) -> bool {
	child.kill(&session.child)
	if session.child.process.handle != 0 {
		_, _ = child.wait(&session.child, 2 * time.Second)
	}
	child.close(&session.child)
	resize(&session.buffer, 0)
	session.error = {}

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
	spawned, started, spawn_err := child.spawn(args)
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
	if !spawn(session, 0) {
		error := session.error
		session_close(session)
		return false, error
	}
	width, height, ok := read_frame(session, nil)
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
	session.path = ""
	session.out_w = 0
	session.out_h = 0
	session.rate = 0
	session.next_frame = 0
	session.error = {}
}

source_open :: proc(data: rawptr, path: string, out_w: u32) -> (bool, media.Error) {
	return session_open(cast(^Session)data, path, int(out_w))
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

source_close :: proc(data: rawptr) {
	session_close(cast(^Session)data)
}

source :: proc(session: ^Session) -> media.Source {
	return {
		data = rawptr(session),
		open = source_open,
		info = source_info,
		seek = source_seek,
		read = source_read,
		close = source_close,
	}
}
