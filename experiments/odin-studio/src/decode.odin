package main

import "core:c"
import "core:fmt"
import "core:math"
import "core:os/os2"
import "core:sync"
import "core:thread"
import "core:time"

import "base:runtime"

import "bui"
import "recorder"

SCRUB_FRAME_WIDTH :: 640
SCRUB_CACHE_LIMIT :: 24

Decode_Cache_Entry :: struct {
	key:  string,
	ib:   ^bui.BKImBuf,
	used: int,
}

Decode_Service :: struct {
	mutex:          sync.Mutex,
	thread:         ^thread.Thread,
	running:        b32,
	stop:           b32,
	requests:       int,
	cache:          [dynamic]Decode_Cache_Entry,
	request_path:   string,
	request_time:   f64,
	request_fps:    f64,
	request_frame:  int,
	request_gen:    u64,
	request_source: int,
	has_request:    bool,
	last_key:       string,
	ready_ib:       ^bui.BKImBuf,
	ready_time:     f64,
	ready_source:   int,
	ready_gen:      u64,
	ready:          b32,
	front:          ^bui.BKImBuf,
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
		cached := false
		sync.lock(&service.mutex)
		for &entry in service.cache {
			if entry.key == key {
				entry.used = service.requests
				if service.request_gen == gen {
					service.ready_ib = entry.ib
					service.ready_time = at
					service.ready_source = source
					service.ready_gen = gen
					service.ready = true
				}
				cached = true
				break
			}
		}
		sync.unlock(&service.mutex)
		delete(key)
		if cached {
			delete(path)
			continue
		}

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
			"-an", "-sn", "-dn",
			"-vf", scale_filter,
			"-f", "image2pipe",
			"-vcodec", "mjpeg",
			"-q:v", "4",
			"-",
		}
		state, stdout, stderr, run_err := os2.process_exec({command = args}, context.allocator)
		delete(scale_filter)
		defer delete(stderr)
		defer delete(path)

		ib: ^bui.BKImBuf
		if run_err == nil && state.exited && state.exit_code == 0 && len(stdout) > 0 {
			ib = bui.BK_imbuf_decode(raw_data(stdout), c.size_t(len(stdout)), SCRUB_FRAME_WIDTH, 0)
		}
		delete(stdout)
		if ib == nil {
			continue
		}

		sync.lock(&service.mutex)
		if service.request_gen == gen && !bool(sync.atomic_load(&service.stop)) {
			entry := Decode_Cache_Entry {
				key  = decode_key(source, frame),
				ib   = ib,
				used = service.requests,
			}
			append(&service.cache, entry)
			if len(service.cache) > SCRUB_CACHE_LIMIT {
				oldest := -1
				for cached_entry, index in service.cache {
					if cached_entry.ib == service.front || cached_entry.ib == service.ready_ib {
						continue
					}
					if oldest < 0 || cached_entry.used < service.cache[oldest].used {
						oldest = index
					}
				}
				if oldest >= 0 {
					bui.BK_imbuf_free(service.cache[oldest].ib)
					delete(service.cache[oldest].key)
					ordered_remove(&service.cache, oldest)
				}
			}
			service.ready_ib = ib
			service.ready_time = at
			service.ready_source = source
			service.ready_gen = gen
			service.ready = true
		} else {
			bui.BK_imbuf_free(ib)
		}
		sync.unlock(&service.mutex)
	}
}

decode_start :: proc() {
	if bool(sync.atomic_load(&decode.running)) {
		return
	}
	decode.stop = false
	sync.atomic_store(&decode.running, true)
	decode.thread = thread.create(decode_worker)
	if decode.thread == nil {
		sync.atomic_store(&decode.running, false)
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
	clear_cache()
	decode.ready_ib = nil
	decode.front = nil
	decode.has_request = false
	decode.ready = false
	sync.unlock(&decode.mutex)
	sync.atomic_store(&decode.running, false)
}

clear_cache :: proc() {
	for &entry in decode.cache {
		bui.BK_imbuf_free(entry.ib)
		delete(entry.key)
	}
	delete(decode.cache)
	decode.cache = nil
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

decode_take :: proc() -> (ib: ^bui.BKImBuf, source: int, at: f64, ok: bool) {
	if !bool(sync.atomic_load(&decode.running)) {
		return
	}
	sync.lock(&decode.mutex)
	defer sync.unlock(&decode.mutex)
	if !bool(decode.ready) || decode.ready_ib == nil {
		return
	}
	decode.ready = false
	decode.front = decode.ready_ib
	return decode.ready_ib, decode.ready_source, decode.ready_time, true
}

decode_invalidate :: proc(source: int) {
	sync.lock(&decode.mutex)
	defer sync.unlock(&decode.mutex)
	if source < 0 {
		clear_cache()
		decode.ready_ib = nil
		decode.front = nil
		decode.ready = false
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
		return
	}
	for index := len(decode.cache) - 1; index >= 0; index -= 1 {
		entry := decode.cache[index]
		prefix := fmt.aprintf("%d:", source)
		matches := len(entry.key) >= len(prefix) && entry.key[:len(prefix)] == prefix
		delete(prefix)
		if matches && entry.ib != decode.front {
			bui.BK_imbuf_free(entry.ib)
			delete(entry.key)
			ordered_remove(&decode.cache, index)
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
	times := [3]f64{0.0, 0.25, 0.75}
	for at in times {
		started := time.now()
		decode_request(0, path, at, 30)
		deadline := time.now()
		found := false
		for time.since(deadline) < 8 * time.Second {
			ib, _, frame_at, ok := decode_take()
			if ok {
				width, height: c.int
				_ = bui.BK_imbuf_size(ib, &width, &height)
				elapsed := time.duration_milliseconds(time.since(started))
				fmt.println("decode-test frame", at, "at", frame_at, "size", width, height, "ms", elapsed)
				found = width > 0 && height > 0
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
		if _, _, _, ok := decode_take(); ok {
			elapsed := time.duration_milliseconds(time.since(started))
			fmt.println("decode-test cache ms", elapsed)
			fmt.println("decode-test ok")
			return
		}
		time.sleep(5 * time.Millisecond)
	}
	fmt.eprintln("decode-test: cache miss")
}
