package thumbs

import "core:fmt"
import "core:os"
import "core:os/os2"
import "core:path/filepath"
import "core:sync"
import "core:thread"
import "core:time"

import "base:runtime"

import "../child"
import "../ffmpeg"

THUMB_WIDTH :: 480

Thumb_Set :: struct {
	dir:         string,
	path:        string,
	duration:    f64,
	fps:         f64,
	count:       int,
	done:        b32,
	failed:      b32,
	cancel:      b32,
	thread:      ^thread.Thread,
	process:     os2.Process,
	has_process: bool,
	mutex:       sync.Mutex,
	live_counted: bool,
}

thumbs_live: i32

thumbs_live_count :: proc() -> int {
	return int(sync.atomic_load(&thumbs_live))
}

thumbs_ready :: proc(set: ^Thumb_Set) -> bool {
	return bool(sync.atomic_load(&set.done)) && !bool(set.failed) && set.count > 0
}

thumbs_wait :: proc(set: ^Thumb_Set, timeout: time.Duration) -> bool {
	started := time.now()
	for !bool(sync.atomic_load(&set.done)) {
		if time.since(started) > timeout {
			return false
		}
		time.sleep(2 * time.Millisecond)
	}
	return true
}

thumbs_path :: proc(set: ^Thumb_Set, index: int, buf: []u8) -> cstring {
	if set.dir == "" {
		return nil
	}
	text := fmt.bprintf(buf[:len(buf) - 1], "%s\\thumb-%05d.jpg", set.dir, index + 1)
	buf[len(text)] = 0
	return cstring(&buf[0])
}

thumbs_path_at :: proc(set: ^Thumb_Set, at: f64, buf: []u8) -> (cstring, int) {
	if !thumbs_ready(set) {
		return nil, -1
	}
	index := int(max(at, 0) * set.fps)
	index = clamp(index, 0, set.count - 1)
	return thumbs_path(set, index, buf), index
}

thumbs_worker :: proc(t: ^thread.Thread) {
	context = runtime.default_context()
	set := cast(^Thumb_Set)t.data
	if set == nil {
		return
	}

	pattern := filepath.join([]string{set.dir, "thumb-%05d.jpg"}) or_else ""
	vf := fmt.aprintf("fps=%.3f,scale=%d:-2", set.fps, THUMB_WIDTH)
	defer delete(vf)
	defer delete(pattern)
	if pattern == "" {
		set.failed = true
		sync.atomic_store(&set.done, true)
		return
	}

	args := []string{
		ffmpeg.ffmpeg_path(),
		"-hide_banner",
		"-loglevel", "error",
		"-i", set.path,
		"-vf", vf,
		"-q:v", "4",
		"-y", pattern,
	}

	process, start_err := child.start_desc({command = args})
	if start_err != nil {
		set.failed = true
		sync.atomic_store(&set.done, true)
		return
	}

	sync.lock(&set.mutex)
	set.process = process
	set.has_process = true
	cancelled := bool(sync.atomic_load(&set.cancel))
	sync.unlock(&set.mutex)
	if cancelled {
		_ = os2.process_kill(process)
	}

	state, wait_err := os2.process_wait(process)
	_ = os2.process_close(process)
	sync.lock(&set.mutex)
	set.has_process = false
	sync.unlock(&set.mutex)

	if wait_err != nil || !state.exited || state.exit_code != 0 {
		set.failed = true
		sync.atomic_store(&set.done, true)
		return
	}

	count := 0
	buf: [512]u8
	for index := 0; ; index += 1 {
		path := thumbs_path(set, index, buf[:])
		if path == nil || !os.exists(string(path)) {
			break
		}
		count = index + 1
	}
	set.count = count
	if count == 0 {
		set.failed = true
	}
	sync.atomic_store(&set.done, true)
}

thumbs_stop :: proc(set: ^Thumb_Set) {
	if set.dir == "" && set.thread == nil && set.path == "" {
		return
	}
	sync.atomic_store(&set.cancel, true)

	sync.lock(&set.mutex)
	if set.has_process {
		_ = os2.process_kill(set.process)
	}
	sync.unlock(&set.mutex)

	if set.thread != nil {
		thread.join(set.thread)
		thread.destroy(set.thread)
		set.thread = nil
	}

	if set.dir != "" {
		_ = os2.remove_all(set.dir)
		delete(set.dir)
	}
	if set.path != "" {
		delete(set.path)
	}
	if set.live_counted {
		_ = sync.atomic_sub(&thumbs_live, 1)
		set.live_counted = false
	}
	set^ = {}
}

thumbs_start :: proc(set: ^Thumb_Set, path: string, duration: f64) {
	thumbs_stop(set)
	if path == "" || duration <= 0 {
		return
	}

	temp, temp_err := os2.temp_directory(context.allocator)
	if temp_err != nil {
		return
	}
	defer delete(temp)

	set.path = fmt.aprintf("%s", path)
	set.duration = duration
	set.fps = clamp(600.0 / max(duration, 1.0), 1.0, 4.0)
	set.dir = fmt.aprintf(
		"%s\\cap-odin-thumbs-%d",
		temp,
		time.time_to_unix_nano(time.now()),
	)
	if err := os.make_directory(set.dir); err != nil {
		delete(set.dir)
		set.dir = ""
		return
	}

	set.thread = thread.create(thumbs_worker)
	set.thread.data = rawptr(set)
	thread.start(set.thread)
	if !set.live_counted {
		_ = sync.atomic_add(&thumbs_live, 1)
		set.live_counted = true
	}
}
