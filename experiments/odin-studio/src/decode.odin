package main

import "core:c"
import "core:fmt"
import "core:math"
import "core:os"
import "core:os/os2"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"

import "base:runtime"

import "bui"
import "recorder"

SCRUB_FRAME_WIDTH :: 640
SCRUB_CACHE_LIMIT :: 48
SCRUB_BATCH_FRAMES :: 24

Decode_Cache_Entry :: struct {
	key:  string,
	ib:   ^bui.BKImBuf,
	used: int,
}

Decoded_Frame :: struct {
	frame: int,
	ib:    ^bui.BKImBuf,
}

Decode_Service :: struct {
	mutex:          sync.Mutex,
	ready_cond:     sync.Cond,
	request_cond:   sync.Cond,
	thread:         ^thread.Thread,
	running:        b32,
	stop:           b32,
	requests:       int,
	batches:        int,
	cache:          [dynamic]Decode_Cache_Entry,
	dir:            string,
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

scrub_rate :: proc(fps: f64) -> f64 {
	if math.is_nan(fps) || math.is_inf(fps) || fps < 1 || fps > 240 {
		return 30
	}
	return fps
}

scrub_frame_index :: proc(at: f64, fps: f64) -> int {
	if math.is_nan(at) || math.is_inf(at) || at <= 0 {
		return 0
	}
	return int(at * scrub_rate(fps))
}

decode_key :: proc(source: int, frame: int) -> string {
	return fmt.aprintf("%d:%d", source, frame)
}

decode_cache_find :: proc(source: int, frame: int) -> ^bui.BKImBuf {
	key := decode_key(source, frame)
	defer delete(key)
	for &entry in decode.cache {
		if entry.key == key {
			return entry.ib
		}
	}
	return nil
}

decode_cache_add :: proc(source: int, frame: int, ib: ^bui.BKImBuf, used: int) {
	key := decode_key(source, frame)
	for &entry in decode.cache {
		if entry.key == key {
			delete(key)
			bui.BK_imbuf_free(ib)
			return
		}
	}
	append(&decode.cache, Decode_Cache_Entry{key = key, ib = ib, used = used})
	if len(decode.cache) <= SCRUB_CACHE_LIMIT {
		return
	}
	oldest := -1
	for entry, index in decode.cache {
		if entry.ib == decode.front || entry.ib == decode.ready_ib {
			continue
		}
		if oldest < 0 || entry.used < decode.cache[oldest].used {
			oldest = index
		}
	}
	if oldest >= 0 {
		bui.BK_imbuf_free(decode.cache[oldest].ib)
		delete(decode.cache[oldest].key)
		ordered_remove(&decode.cache, oldest)
	}
}

decode_mark_ready :: proc(service: ^Decode_Service, source: int, at: f64, gen: u64, ib: ^bui.BKImBuf) {
	service.ready_ib = ib
	service.ready_time = at
	service.ready_source = source
	service.ready_gen = gen
	service.ready = true
	sync.cond_signal(&service.ready_cond)
}

decode_run_batch :: proc(
	service: ^Decode_Service,
	source: int,
	path: string,
	frame: int,
	fps: f64,
	gen: u64,
) -> bool {
	first := max(frame - 3, 0)
	rate := scrub_rate(fps)
	start_seconds: [32]u8
	start_text := fmt.bprintf(start_seconds[:], "%.6f", f64(first) / rate)
	fps_text: [32]u8
	fps_arg := fmt.bprintf(fps_text[:], "%.6f", rate)
	service.batches += 1
	batch_dir := fmt.aprintf("%s\\batch-%06d", service.dir, service.batches)
	defer delete(batch_dir)
	if err := os.make_directory(batch_dir); err != nil {
		service.batches -= 1
		return false
	}

	scale_filter := fmt.aprintf("fps=%s,scale=%d:-2", fps_arg, SCRUB_FRAME_WIDTH)
	pattern := fmt.aprintf("%s\\f-%%d.jpg", batch_dir)
	count_arg := fmt.aprintf("%d", SCRUB_BATCH_FRAMES)
	args := []string{
		recorder.ffmpeg_path(),
		"-hide_banner",
		"-loglevel", "error",
		"-copyts",
		"-ss", start_text,
		"-i", path,
		"-frames:v", count_arg,
		"-an", "-sn", "-dn",
		"-vf", scale_filter,
		"-frame_pts", "1",
		"-f", "image2",
		"-q:v", "4",
		"-y", pattern,
	}
	state, stdout, stderr, run_err := os2.process_exec({command = args}, context.allocator)
	delete(count_arg)
	delete(scale_filter)
	delete(pattern)
	delete(stdout)
	delete(stderr)
	if run_err != nil || !state.exited || state.exit_code != 0 {
		return false
	}

	files, dir_err := os2.read_all_directory_by_path(batch_dir, context.temp_allocator)
	if dir_err != nil {
		return false
	}

	decoded: [dynamic]Decoded_Frame
	defer {
		for &item in decoded {
			if item.ib != nil {
				bui.BK_imbuf_free(item.ib)
			}
		}
		delete(decoded)
	}

	for file in files {
		if file.type != .Regular {
			continue
		}
		name := file.name
		if !strings.has_prefix(name, "f-") || !strings.has_suffix(name, ".jpg") {
			continue
		}
		number_text := name[2:len(name) - 4]
		number, parsed := strconv.parse_int(number_text)
		if !parsed {
			continue
		}
		path_text, _ := strings.clone_to_cstring(file.fullpath, context.temp_allocator)
		ib := bui.BK_imbuf_load(path_text, SCRUB_FRAME_WIDTH, 0)
		if ib == nil {
			continue
		}
		append(&decoded, Decoded_Frame{frame = number, ib = ib})
	}
	for file in files {
		if file.type == .Regular {
			_ = os.remove(file.fullpath)
		}
	}
	_ = os.remove(batch_dir)
	if len(decoded) == 0 {
		return false
	}

	sync.lock(&service.mutex)
	defer sync.unlock(&service.mutex)
	if service.request_gen != gen || bool(sync.atomic_load(&service.stop)) {
		return false
	}
	for &item in decoded {
		decode_cache_add(source, item.frame, item.ib, service.requests)
		item.ib = nil
	}
	if ib := decode_cache_find(source, frame); ib != nil {
		decode_mark_ready(service, source, f64(frame) / rate, gen, ib)
		return true
	}
	return false
}

decode_run_single :: proc(
	service: ^Decode_Service,
	source: int,
	path: string,
	frame: int,
	fps: f64,
	gen: u64,
) -> bool {
	seconds: [32]u8
	rate := scrub_rate(fps)
	time_text := fmt.bprintf(seconds[:], "%.6f", max(f64(frame) / rate - 0.5 / rate, 0))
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
	delete(stderr)
	ib: ^bui.BKImBuf
	if run_err == nil && state.exited && state.exit_code == 0 && len(stdout) > 0 {
		ib = bui.BK_imbuf_decode(raw_data(stdout), c.size_t(len(stdout)), SCRUB_FRAME_WIDTH, 0)
	}
	delete(stdout)
	if ib == nil {
		return false
	}

	sync.lock(&service.mutex)
	defer sync.unlock(&service.mutex)
	if service.request_gen != gen || bool(sync.atomic_load(&service.stop)) {
		bui.BK_imbuf_free(ib)
		return false
	}
	decode_cache_add(source, frame, ib, service.requests)
	if entry := decode_cache_find(source, frame); entry != nil {
		decode_mark_ready(service, source, f64(frame) / rate, gen, entry)
		return true
	}
	return false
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
		for !service.has_request && !bool(sync.atomic_load(&service.stop)) {
			sync.cond_wait(&service.request_cond, &service.mutex)
		}
		if bool(sync.atomic_load(&service.stop)) {
			sync.unlock(&service.mutex)
			break
		}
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
			continue
		}

		cached := false
		sync.lock(&service.mutex)
		if ib := decode_cache_find(source, frame); ib != nil {
			decode_mark_ready(service, source, at, gen, ib)
			cached = true
		}
		sync.unlock(&service.mutex)
		if cached {
			delete(path)
			continue
		}

		if !decode_run_batch(service, source, path, frame, fps, gen) {
			_ = decode_run_single(service, source, path, frame, fps, gen)
		}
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
	decode.dir = fmt.aprintf("%s\\cap-odin-scrub-%d", temp, time.time_to_unix_nano(time.now()))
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
	sync.lock(&decode.mutex)
	sync.cond_broadcast(&decode.request_cond)
	sync.unlock(&decode.mutex)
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
	decode_clear_cache()
	decode.ready_ib = nil
	decode.front = nil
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

decode_clear_cache :: proc() {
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
	sync.cond_signal(&decode.request_cond)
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

decode_wait :: proc(timeout: time.Duration) -> bool {
	if !bool(sync.atomic_load(&decode.running)) {
		return false
	}
	sync.lock(&decode.mutex)
	defer sync.unlock(&decode.mutex)
	if bool(decode.ready) {
		return true
	}
	deadline := time.now()
	for !bool(decode.ready) {
		remaining := timeout - time.since(deadline)
		if remaining <= 0 {
			return false
		}
		_ = sync.cond_wait_with_timeout(&decode.ready_cond, &decode.mutex, remaining)
	}
	return true
}

decode_invalidate :: proc(source: int) {
	sync.lock(&decode.mutex)
	defer sync.unlock(&decode.mutex)
	if source < 0 {
		decode_clear_cache()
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
	times := [4]f64{0.0, 0.25, 0.75, 1.25}
	for at in times {
		started := time.now()
		decode_request(0, path, at, 30)
		deadline := time.now()
		found := false
		for time.since(deadline) < 8 * time.Second {
			if !decode_wait(8 * time.Second) {
				break
			}
			ib, _, frame_at, ok := decode_take()
			if ok {
				width, height: c.int
				_ = bui.BK_imbuf_size(ib, &width, &height)
				elapsed := time.duration_milliseconds(time.since(started))
				fmt.println("decode-test frame", at, "at", frame_at, "size", width, height, "ms", elapsed)
				found = width > 0 && height > 0
				break
			}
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
		if !decode_wait(2 * time.Second) {
			break
		}
		if _, _, _, ok := decode_take(); ok {
			elapsed := time.duration_milliseconds(time.since(started))
			fmt.println("decode-test cache ms", elapsed)
			fmt.println("decode-test ok")
			return
		}
	}
	fmt.eprintln("decode-test: cache miss")
}
