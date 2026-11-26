package main

import "core:fmt"
import "core:math"
import "core:os"
import "core:os/os2"
import "core:sync"
import "core:thread"
import "core:time"

import "base:runtime"

import "recorder"

SCRUB_FRAME_WIDTH :: 640
SCRUB_CACHE_LIMIT :: 192

Decode_Cache_Entry :: struct {
	key:  string,
	path: string,
	used: int,
}

Decode_Service :: struct {
	mutex:         sync.Mutex,
	thread:        ^thread.Thread,
	running:       b32,
	stop:          b32,
	dir:           string,
	counter:       int,
	requests:      int,
	cache:         [dynamic]Decode_Cache_Entry,
	request_path:  string,
	request_time:  f64,
	request_fps:   f64,
	request_frame: int,
	request_gen:   u64,
	request_source: int,
	has_request:   bool,
	last_key:      string,
	ready_path:    string,
	ready_time:    f64,
	ready_source:  int,
	ready_gen:     u64,
	ready:         b32,
}

decode: Decode_Service

scrub_frame_index :: proc(at: f64, fps: f64) -> int {
	if math.is_nan(at) || math.is_inf(at) || at <= 0 {
		return 0
	}
	rate := fps
	if math.is_nan(rate) || math.is_inf(rate) || rate < 1 || rate > 240 {
		rate = 30
	}
	return int(at * rate + 0.5)
}

decode_key :: proc(source: int, frame: int) -> string {
	return fmt.aprintf("%d:%d", source, frame)
}

decode_worker :: proc(t: ^thread.Thread) {
	context = runtime.default_context()
	service := cast(^Decode_Service)t.data
	if service == nil {
		return
	}

	for !bool(sync.atomic_load(&service.stop)) {
		path := ""
		at := 0.0
		fps := 30.0
		source := -1
		frame := 0
		gen: u64
		has := false

		sync.lock(&service.mutex)
		if service.has_request {
			path = service.request_path
			service.request_path = ""
			at = service.request_time
			fps = service.request_fps
			source = service.request_source
			frame = service.request_frame
			gen = service.request_gen
			has = true
			service.has_request = false
			service.requests += 1
		}
		sync.unlock(&service.mutex)

		if !has {
			time.sleep(2 * time.Millisecond)
			continue
		}

		key := decode_key(source, frame)
		cached := ""
		sync.lock(&service.mutex)
		for &entry in service.cache {
			if entry.key == key {
				entry.used = service.requests
				if service.request_gen == gen {
					service.ready_path = entry.path
					service.ready_time = at
					service.ready_source = source
					service.ready_gen = gen
					service.ready = true
				}
				cached = entry.path
				break
			}
		}
		sync.unlock(&service.mutex)
		delete(key)
		if cached != "" {
			continue
		}

		service.counter += 1
		file := fmt.aprintf("%s\\frame-%06d.jpg", service.dir, service.counter)
		seconds: [32]u8
		time_text := fmt.bprintf(seconds[:], "%.6f", max(at, 0))
		scale_filter := fmt.aprintf("scale=%d:-2", SCRUB_FRAME_WIDTH)
		args := []string{
			recorder.ffmpeg_path(),
			"-hide_banner",
			"-loglevel", "error",
			"-ss", time_text,
			"-i", path,
			"-frames:v", "1",
			"-vf", scale_filter,
			"-q:v", "4",
			"-y", file,
		}
		state, _, stderr, run_err := os2.process_exec({command = args}, context.allocator)
		delete(scale_filter)
		defer delete(stderr)

		ok := run_err == nil && state.exited && state.exit_code == 0 && os.exists(file)
		if !ok {
			_ = os.remove(file)
			delete(file)
			delete(path)
			continue
		}

		sync.lock(&service.mutex)
		if service.request_gen == gen && !bool(sync.atomic_load(&service.stop)) {
			entry := Decode_Cache_Entry {
				key  = decode_key(source, frame),
				path = file,
				used = service.requests,
			}
			append(&service.cache, entry)
			if len(service.cache) > SCRUB_CACHE_LIMIT {
				oldest := 0
				for cached_entry, index in service.cache {
					if cached_entry.used < service.cache[oldest].used {
						oldest = index
					}
				}
				_ = os.remove(service.cache[oldest].path)
				delete(service.cache[oldest].key)
				delete(service.cache[oldest].path)
				ordered_remove(&service.cache, oldest)
			}
			service.ready_path = file
			service.ready_time = at
			service.ready_source = source
			service.ready_gen = gen
			service.ready = true
		} else {
			_ = os.remove(file)
			delete(file)
		}
		sync.unlock(&service.mutex)
		delete(path)
	}
}

decode_start :: proc() {
	if bool(sync.atomic_load(&decode.running)) {
		return
	}
	temp, temp_err := os2.temp_directory(context.allocator)
	if temp_err != nil {
		return
	}
	defer delete(temp)
	decode.dir = fmt.aprintf("%s\\cap-odin-decode-%d", temp, time.time_to_unix_nano(time.now()))
	if err := os.make_directory(decode.dir); err != nil {
		delete(decode.dir)
		decode.dir = ""
		return
	}
	decode.stop = false
	sync.atomic_store(&decode.running, true)
	decode.thread = thread.create(decode_worker)
	if decode.thread == nil {
		sync.atomic_store(&decode.running, false)
		_ = os2.remove_all(decode.dir)
		delete(decode.dir)
		decode.dir = ""
		return
	}
	decode.thread.data = rawptr(&decode)
	thread.start(decode.thread)
}

decode_stop :: proc() {
	if !bool(sync.atomic_load(&decode.running)) {
		return
	}
	sync.atomic_store(&decode.stop, true)
	if decode.thread != nil {
		thread.join(decode.thread)
		thread.destroy(decode.thread)
		decode.thread = nil
	}
	sync.lock(&decode.mutex)
	if decode.request_path != "" {
		delete(decode.request_path)
		decode.request_path = ""
	}
	if decode.last_key != "" {
		delete(decode.last_key)
		decode.last_key = ""
	}
	for &entry in decode.cache {
		delete(entry.key)
		delete(entry.path)
	}
	delete(decode.cache)
	decode.cache = nil
	decode.ready_path = ""
	decode.has_request = false
	decode.ready = false
	sync.unlock(&decode.mutex)
	if decode.dir != "" {
		_ = os2.remove_all(decode.dir)
		delete(decode.dir)
		decode.dir = ""
	}
	sync.atomic_store(&decode.running, false)
}

decode_request :: proc(source: int, path: string, at: f64, fps: f64) {
	if path == "" || source < 0 {
		return
	}
	if !bool(sync.atomic_load(&decode.running)) {
		decode_start()
		if !bool(sync.atomic_load(&decode.running)) {
			return
		}
	}
	frame := scrub_frame_index(at, fps)
	key := decode_key(source, frame)

	sync.lock(&decode.mutex)
	if decode.last_key != "" && decode.last_key == key {
		sync.unlock(&decode.mutex)
		delete(key)
		return
	}
	previous := decode.last_key
	decode.last_key = key
	if decode.request_path != "" {
		delete(decode.request_path)
	}
	decode.request_path = fmt.aprintf("%s", path)
	decode.request_time = at
	decode.request_fps = fps
	decode.request_frame = frame
	decode.request_source = source
	decode.request_gen += 1
	decode.request_gen = max(decode.request_gen, 1)
	decode.has_request = true
	sync.unlock(&decode.mutex)
	if previous != "" {
		delete(previous)
	}
}

decode_take :: proc(buf: []u8) -> (cstring, int, f64, bool) {
	if !bool(sync.atomic_load(&decode.running)) {
		return nil, -1, 0, false
	}
	sync.lock(&decode.mutex)
	defer sync.unlock(&decode.mutex)
	if !bool(decode.ready) || decode.ready_path == "" {
		return nil, -1, 0, false
	}
	decode.ready = false
	text := decode.ready_path
	if len(text) + 1 > len(buf) {
		return nil, -1, 0, false
	}
	copy(buf[:len(text)], text)
	buf[len(text)] = 0
	return cstring(raw_data(buf)), decode.ready_source, decode.ready_time, true
}

decode_invalidate :: proc(source: int) {
	sync.lock(&decode.mutex)
	defer sync.unlock(&decode.mutex)
	for index := len(decode.cache) - 1; index >= 0; index -= 1 {
		entry := decode.cache[index]
		matches := source < 0
		if !matches {
			prefix := fmt.aprintf("%d:", source)
			matches = len(entry.key) >= len(prefix) && entry.key[:len(prefix)] == prefix
			delete(prefix)
		}
		if matches {
			_ = os.remove(entry.path)
			delete(entry.key)
			delete(entry.path)
			ordered_remove(&decode.cache, index)
		}
	}
	if source < 0 {
		decode.ready = false
		decode.ready_path = ""
		decode.request_gen += 1
		decode.has_request = false
		if decode.request_path != "" {
			delete(decode.request_path)
			decode.request_path = ""
		}
		if decode.last_key != "" {
			delete(decode.last_key)
			decode.last_key = ""
		}
	}
}

decode_test :: proc(path: string) {
	if path == "" {
		fmt.eprintln("decode-test: no input")
		return
	}
	decode_start()
	defer decode_stop()
	buf: [1024]u8
	times := [3]f64{0.0, 0.25, 0.75}
	for at in times {
		started := time.now()
		decode_request(0, path, at, 30)
		deadline := time.now()
		found := false
		for time.since(deadline) < 8 * time.Second {
			frame, _, frame_at, ok := decode_take(buf[:])
			if ok {
				size := os.file_size_from_path(string(frame))
				elapsed := time.duration_milliseconds(time.since(started))
				fmt.println("decode-test frame", at, "at", frame_at, "size", size, "ms", elapsed)
				found = size > 0
				break
			}
			time.sleep(5 * time.Millisecond)
		}
		if !found {
			fmt.eprintln("decode-test: timed out")
			return
		}
	}

	started := time.now()
	decode_request(0, path, 0.25, 30)
	deadline := time.now()
	for time.since(deadline) < 2 * time.Second {
		if _, _, _, ok := decode_take(buf[:]); ok {
			elapsed := time.duration_milliseconds(time.since(started))
			fmt.println("decode-test cache ms", elapsed)
			fmt.println("decode-test ok")
			return
		}
		time.sleep(5 * time.Millisecond)
	}
	fmt.eprintln("decode-test: cache miss")
}
