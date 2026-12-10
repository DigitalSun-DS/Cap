package media

import "core:fmt"
import "core:strings"

SUITE_PATH :: "src/media"

ERROR_MESSAGE_MAX :: 240
FALLBACK_MAX :: 4

Error :: struct {
	present: bool,
	length:  int,
	message: [ERROR_MESSAGE_MAX]u8,
}

Info :: struct {
	out_w, out_h: int,
	fps:          f64,
	hardware:     bool,
	// Reader-owned retention counters, refreshed while a session is open.
	retained:           int,
	retention_failures: int,
	ring_bytes:         int,
	// Per-request instrumentation. `reader_seeks` is the decoder's own
	// SetCurrentPosition count, distinct from the scrub service's seek count.
	// The counters are cumulative for the open reader and reset on reopen.
	reader_seeks:   int,
	decoded_frames: int,
	retain_serves:  int,
	retain_misses:  int,
	// Backward-miss attribution: the three buckets are mutually exclusive and
	// sum to retain_misses; the held count is the GOP frames still retained.
	retain_miss_first_gop:   int,
	retain_miss_gop_evicted: int,
	retain_miss_unknown_gop: int,
	retain_miss_gop_held:    int,
	seek_ns:        i64,
	read_ns:        i64,
	retain_copy_ns: i64,
	retain_lock_ns: i64,
	// GPU-timed attribution of the retention copies: the copy's own GPU
	// duration versus CPU time blocked in the call, split by serve/push, plus
	// the query bookkeeping of the diagnostic timer.
	retain_serve_copy_ns: i64,
	retain_push_copy_ns:  i64,
	retain_gpu_ns:        i64,
	retain_timing_resolved: int,
	retain_timing_pending:  int,
	retain_timing_dropped:  int,
	retain_timing_disjoint: int,
	blit_ns:        i64,
}

Source :: struct {
	data:    rawptr,
	open:    proc(data: rawptr, path: string, out_w: u32) -> (ok: bool, err: Error),
	open_at: proc(data: rawptr, path: string, out_w: u32, seconds: f64) -> (ok: bool, err: Error),
	info:    proc(data: rawptr) -> Info,
	seek:    proc(data: rawptr, seconds: f64) -> bool,
	read:    proc(data: rawptr, dst: []u32) -> (pts, dur: i64, ok: bool),
	read_at: proc(data: rawptr, seconds: f64, dst: []u32) -> (pts, dur: i64, ok: bool),
	// Reads the next frame into a caller-owned GPU texture (a native handle,
	// opaque here) instead of `dst`. nil, or `ok = false`, when the source
	// cannot: the caller then reads `dst` on the CPU.
	read_texture:    proc(data: rawptr, dst: []u32, texture: rawptr) -> (pts, dur: i64, ok: bool),
	read_at_texture: proc(data: rawptr, seconds: f64, dst: []u32, texture: rawptr) -> (pts, dur: i64, ok: bool),
	// Optional: the exclusive end of the GOP containing `at` (100ns ticks),
	// from the keyframe index. ok=false when the end is not known.
	gop_end: proc(data: rawptr, at: i64) -> (end: i64, ok: bool),
	// Optional: decode and retain frames forward from the current position
	// without producing a cache frame. `cancel` is checked before every frame,
	// so a newer request waits at most one decode.
	retain_forward: proc(
		data: rawptr,
		request: i64,
		budget: int,
		cancel: proc(userdata: rawptr) -> bool,
		cancel_userdata: rawptr,
	),
	// Optional: the previous GOP's span around `at` (100ns ticks): its start and
	// exclusive end. ok=false when no previous span is known.
	gop_prev: proc(data: rawptr, at: i64) -> (start, end: i64, ok: bool),
	// Optional: free frames the retention window can still hold as prefetch
	// right now. Zero (or nil) denies speculative lookback: without capacity
	// info it could only displace the serve head.
	prefetch_free: proc(user: rawptr) -> int,
	// Optional: decode and retain the previous GOP as best-effort prefetch.
	// Repeated calls for one span continue it; `cancel` is checked before every
	// frame.
	retain_backward: proc(
		data: rawptr,
		span_start, span_end: i64,
		budget: int,
		cancel: proc(userdata: rawptr) -> bool,
		cancel_userdata: rawptr,
	),
	eof:     proc(data: rawptr) -> bool,
	close:   proc(data: rawptr),
}

make_error :: proc(format: string, args: ..any) -> Error {
	err := Error{present = true}
	text := fmt.bprintf(err.message[:], format, ..args)
	err.length = len(text)
	return err
}

error_text :: proc(err: ^Error) -> string {
	if err == nil || !err.present || err.length <= 0 {
		return ""
	}
	return string(err.message[:err.length])
}

close_source :: proc(source: ^Source) {
	if source.close != nil {
		source.close(source.data)
	}
}

DISABLED_MAX :: 4

Fallback :: struct {
	sources:       [FALLBACK_MAX]Source,
	count:         int,
	active:        int,
	disabled:      [DISABLED_MAX]u64,
	disabled_next: int,
	path:          string,
	out_w:         int,
	last_seek:     f64,
	has_seek:      bool,
	last_error:    Error,
}

new_fallback :: proc(sources: []Source) -> Fallback {
	fallback := Fallback {
		active = -1,
	}
	fallback.count = min(len(sources), FALLBACK_MAX)
	for index in 0 ..< fallback.count {
		fallback.sources[index] = sources[index]
	}
	return fallback
}

source :: proc(fallback: ^Fallback) -> Source {
	return {
		data = rawptr(fallback),
		open = fallback_open,
		open_at = fallback_open_at,
		info = fallback_info,
		seek = fallback_seek,
		read = fallback_read,
		read_at = fallback_read_at,
		read_texture = fallback_read_texture,
		read_at_texture = fallback_read_at_texture,
		eof = fallback_eof,
		close = fallback_close,
	}
}

path_hash :: proc(path: string) -> u64 {
	hash := u64(0xcbf29ce484222325)
	for byte in path {
		hash = (hash ~ u64(byte)) * 0x100000001b3
	}
	return hash
}

disabled_for :: proc(fallback: ^Fallback, hash: u64) -> bool {
	for value in fallback.disabled {
		if value != 0 && value == hash {
			return true
		}
	}
	return false
}

remember_disabled :: proc(fallback: ^Fallback, hash: u64) {
	for value in fallback.disabled {
		if value == hash {
			return
		}
	}
	fallback.disabled[fallback.disabled_next % DISABLED_MAX] = hash
	fallback.disabled_next = (fallback.disabled_next + 1) % DISABLED_MAX
}

fallback_close :: proc(data: rawptr) {
	fallback := cast(^Fallback)data
	if fallback == nil {
		return
	}
	if fallback.active >= 0 && fallback.active < fallback.count {
		if close := fallback.sources[fallback.active].close; close != nil {
			close(fallback.sources[fallback.active].data)
		}
	}
	fallback.active = -1
	if fallback.path != "" {
		delete(fallback.path)
		fallback.path = ""
	}
	fallback.out_w = 0
	fallback.last_seek = 0
	fallback.has_seek = false
}

fallback_open :: proc(data: rawptr, path: string, out_w: u32) -> (bool, Error) {
	return fallback_open_at_position(data, path, out_w, 0, false)
}

fallback_open_at :: proc(data: rawptr, path: string, out_w: u32, seconds: f64) -> (bool, Error) {
	return fallback_open_at_position(data, path, out_w, seconds, true)
}

fallback_open_at_position :: proc(
	data: rawptr,
	path: string,
	out_w: u32,
	seconds: f64,
	seek: bool,
) -> (bool, Error) {
	fallback := cast(^Fallback)data
	if fallback == nil {
		return false, make_error("no preview source")
	}
	fallback_close(data)
	fallback.last_error = {}
	fallback.path = strings.clone(path)
	fallback.out_w = int(out_w)
	fallback.last_seek = seconds
	fallback.has_seek = seek

	first := 0
	if fallback.count > 1 && disabled_for(fallback, path_hash(path)) {
		first = 1
	}
	for index in first ..< fallback.count {
		candidate := fallback.sources[index]
		opened, err := false, Error{}
		if seek && candidate.open_at != nil {
			opened, err = candidate.open_at(candidate.data, path, out_w, seconds)
		} else if candidate.open != nil {
			opened, err = candidate.open(candidate.data, path, out_w)
			if opened && seek {
				if candidate.seek == nil || !candidate.seek(candidate.data, seconds) {
					opened = false
					err = make_error("could not seek %s", path)
				}
			}
		} else {
			continue
		}
		if opened {
			fallback.active = index
			return true, {}
		}
		if candidate.close != nil {
			candidate.close(candidate.data)
		}
		fallback.last_error = err
		if index == 0 && fallback.count > 1 {
			remember_disabled(fallback, path_hash(path))
		}
	}
	if !fallback.last_error.present {
		fallback.last_error = make_error("no preview source could open %s", path)
	}
	if fallback.path != "" {
		delete(fallback.path)
		fallback.path = ""
	}
	return false, fallback.last_error
}

try_next :: proc(fallback: ^Fallback) -> bool {
	if fallback.path == "" {
		return false
	}
	start := fallback.active + 1
	if fallback.active < 0 {
		start = 0
	}
	if start >= fallback.count {
		return false
	}
	if fallback.active >= 0 {
		if close := fallback.sources[fallback.active].close; close != nil {
			close(fallback.sources[fallback.active].data)
		}
	}
	fallback.active = -1
	for index in start ..< fallback.count {
		candidate := fallback.sources[index]
		if candidate.open == nil {
			continue
		}
		opened, err := candidate.open(candidate.data, fallback.path, u32(fallback.out_w))
		if !opened {
			if candidate.close != nil {
				candidate.close(candidate.data)
			}
			fallback.last_error = err
			continue
		}
		if fallback.has_seek {
			if candidate.seek == nil ||
			   !candidate.seek(candidate.data, fallback.last_seek) {
				if candidate.close != nil {
					candidate.close(candidate.data)
				}
				continue
			}
		}
		fallback.active = index
		return true
	}
	return false
}

fallback_info :: proc(data: rawptr) -> Info {
	fallback := cast(^Fallback)data
	if fallback == nil || fallback.active < 0 || fallback.active >= fallback.count {
		return {}
	}
	if info := fallback.sources[fallback.active].info; info != nil {
		return info(fallback.sources[fallback.active].data)
	}
	return {}
}

fallback_seek :: proc(data: rawptr, seconds: f64) -> bool {
	fallback := cast(^Fallback)data
	if fallback == nil || fallback.active < 0 || fallback.active >= fallback.count {
		return false
	}
	fallback.last_seek = seconds
	fallback.has_seek = true
	if seek := fallback.sources[fallback.active].seek; seek != nil {
		return seek(fallback.sources[fallback.active].data, seconds)
	}
	return false
}

fallback_read :: proc(data: rawptr, dst: []u32) -> (pts, dur: i64, ok: bool) {
	fallback := cast(^Fallback)data
	if fallback == nil || fallback.active < 0 || fallback.active >= fallback.count {
		return 0, 0, false
	}
	if read := fallback.sources[fallback.active].read; read != nil {
		pts, dur, ok = read(fallback.sources[fallback.active].data, dst)
		if ok {
			return
		}
		if eof := fallback.sources[fallback.active].eof; eof != nil &&
		   eof(fallback.sources[fallback.active].data) {
			return 0, 0, false
		}
	}
	if fallback.active == 0 && fallback.count > 1 && fallback.path != "" {
		remember_disabled(fallback, path_hash(fallback.path))
	}
	if !try_next(fallback) {
		return 0, 0, false
	}
	if read := fallback.sources[fallback.active].read; read != nil {
		return read(fallback.sources[fallback.active].data, dst)
	}
	return 0, 0, false
}

fallback_read_at :: proc(data: rawptr, seconds: f64, dst: []u32) -> (pts, dur: i64, ok: bool) {
	fallback := cast(^Fallback)data
	if fallback == nil || fallback.active < 0 || fallback.active >= fallback.count {
		return 0, 0, false
	}
	fallback.last_seek = seconds
	fallback.has_seek = true
	if read_at := fallback.sources[fallback.active].read_at; read_at != nil {
		pts, dur, ok = read_at(fallback.sources[fallback.active].data, seconds, dst)
		if ok {
			return
		}
		if eof := fallback.sources[fallback.active].eof; eof != nil &&
		   eof(fallback.sources[fallback.active].data) {
			return 0, 0, false
		}
	} else {
		return 0, 0, false
	}
	if fallback.active == 0 && fallback.count > 1 && fallback.path != "" {
		remember_disabled(fallback, path_hash(fallback.path))
	}
	if !try_next(fallback) {
		return 0, 0, false
	}
	if read_at := fallback.sources[fallback.active].read_at; read_at != nil {
		return read_at(fallback.sources[fallback.active].data, seconds, dst)
	}
	return 0, 0, false
}

fallback_read_texture :: proc(data: rawptr, dst: []u32, texture: rawptr) -> (pts, dur: i64, ok: bool) {
	fallback := cast(^Fallback)data
	if fallback == nil || fallback.active < 0 || fallback.active >= fallback.count {
		return 0, 0, false
	}
	if read := fallback.sources[fallback.active].read_texture; read != nil {
		return read(fallback.sources[fallback.active].data, dst, texture)
	}
	return 0, 0, false
}

fallback_read_at_texture :: proc(
	data: rawptr,
	seconds: f64,
	dst: []u32,
	texture: rawptr,
) -> (pts, dur: i64, ok: bool) {
	fallback := cast(^Fallback)data
	if fallback == nil || fallback.active < 0 || fallback.active >= fallback.count {
		return 0, 0, false
	}
	fallback.last_seek = seconds
	fallback.has_seek = true
	if read := fallback.sources[fallback.active].read_at_texture; read != nil {
		return read(fallback.sources[fallback.active].data, seconds, dst, texture)
	}
	return 0, 0, false
}

fallback_eof :: proc(data: rawptr) -> bool {
	fallback := cast(^Fallback)data
	if fallback == nil || fallback.active < 0 || fallback.active >= fallback.count {
		return false
	}
	if eof := fallback.sources[fallback.active].eof; eof != nil {
		return eof(fallback.sources[fallback.active].data)
	}
	return false
}
