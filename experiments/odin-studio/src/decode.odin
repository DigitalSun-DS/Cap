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
import "export"
import "ffmpeg"
import "harness"
import "mf"

SCRUB_CACHE_LIMIT :: 48
SCRUB_PREFETCH_FRAMES :: 8
SCRUB_MF_PREFETCH_FRAMES :: 0
SCRUB_CATCHUP_FRAMES :: 24

Decode_Backend :: enum {
	FFmpeg,
	MF,
}

Decode_Cache_Entry :: struct {
	key:  string,
	ib:   ^bui.BKImBuf,
	used: int,
}

Decode_Session :: struct {
	backend:     Decode_Backend,
	path:        string,
	source:      int,
	rate:        f64,
	out_w:       int,
	next_frame:  int,
	process:     os2.Process,
	pipe:        ^os2.File,
	buffer:      [dynamic]u8,
	mf:          mf.Reader,
	mf_out_w:    u32,
	mf_out_h:    u32,
	ppm_header:  string,
	ppm:         [dynamic]u8,
	active:      bool,
	killed:      bool,
}

Decode_Service :: struct {
	mutex:          sync.Mutex,
	ready_cond:     sync.Cond,
	request_cond:   sync.Cond,
	thread:         ^thread.Thread,
	running:        b32,
	stop:           b32,
	requests:       int,
	restarts:       int,
	clock:          int,
	cache:          [dynamic]Decode_Cache_Entry,
	session:        Decode_Session,
	generation:     u64,
	request_path:   string,
	request_time:   f64,
	request_fps:    f64,
	request_width:  int,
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
	displayed:      ^bui.BKImBuf,
	mf_unavailable:        b32,
	mf_disabled_path_hash: u64,
}

decode: Decode_Service

decode_path_hash :: proc(path: string) -> u64 {
	hash := u64(0xcbf29ce484222325)
	for byte in path {
		hash = (hash ~ u64(byte)) * 0x100000001b3
	}
	return hash
}

decode_mf_disabled_for :: proc(path: string) -> bool {
	return bool(sync.atomic_load(&decode.mf_unavailable)) ||
		sync.atomic_load(&decode.mf_disabled_path_hash) == decode_path_hash(path)
}

decode_disable_mf :: proc(path: string) {
	sync.atomic_store(&decode.mf_disabled_path_hash, decode_path_hash(path))
}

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
			entry.used = decode.clock
			decode.clock += 1
			return entry.ib
		}
	}
	return nil
}

decode_cache_add :: proc(source: int, frame: int, ib: ^bui.BKImBuf) {
	key := decode_key(source, frame)
	for &entry in decode.cache {
		if entry.key == key {
			delete(key)
			bui.BK_imbuf_free(ib)
			return
		}
	}
	append(&decode.cache, Decode_Cache_Entry{key = key, ib = ib, used = decode.clock})
	decode.clock += 1
	if len(decode.cache) <= SCRUB_CACHE_LIMIT {
		return
	}
	oldest := -1
	for entry, index in decode.cache {
		if entry.ib == decode.front || entry.ib == decode.ready_ib || entry.ib == decode.displayed {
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

decode_session_can_serve :: proc(
	session: ^Decode_Session,
	path: string,
	source: int,
	rate: f64,
	out_w: int,
	frame: int,
) -> bool {
	if !session.active || session.killed {
		return false
	}
	if session.path != path || session.source != source || session.rate != rate || session.out_w != out_w {
		return false
	}
	if session.backend == .MF {
		return true
	}
	return frame >= session.next_frame && frame <= session.next_frame + SCRUB_CATCHUP_FRAMES
}

decode_session_stop_locked :: proc(service: ^Decode_Service) {
	if !service.session.active || service.session.killed {
		return
	}
	service.session.killed = true
	if service.session.backend == .FFmpeg {
		_ = os2.process_kill(service.session.process)
	}
}

decode_session_detach :: proc(service: ^Decode_Service) -> Decode_Session {
	sync.lock(&service.mutex)
	session := service.session
	service.session = {}
	sync.unlock(&service.mutex)
	return session
}

decode_session_close :: proc(service: ^Decode_Service) {
	session := decode_session_detach(service)
	if session.pipe == nil && session.process.handle == 0 && session.path == "" {
		return
	}
	if session.backend == .MF {
		mf.close(&session.mf)
		if session.ppm_header != "" {
			delete(session.ppm_header)
		}
		delete(session.ppm)
	} else {
		if session.pipe != nil {
			_ = os2.close(session.pipe)
		}
		if session.process.handle != 0 {
			_ = os2.process_kill(session.process)
			_, _ = os2.process_wait(session.process)
			_ = os2.process_close(session.process)
		}
	}
	if session.path != "" {
		delete(session.path)
	}
	delete(session.buffer)
}

decode_session_start_ffmpeg :: proc(
	service: ^Decode_Service,
	path: string,
	source: int,
	rate: f64,
	out_w: int,
	frame: int,
) -> bool {
	start_seconds: [32]u8
	// Accurate seek can round a start exactly on the last frame PTS past it.
	start_time := max(f64(frame) / rate - 0.001, 0)
	start_text := fmt.bprintf(start_seconds[:], "%.6f", start_time)
	rate_seconds: [32]u8
	rate_text := fmt.bprintf(rate_seconds[:], "%.6f", rate)
	filter := fmt.aprintf(
		"fps=%s,scale=%d:%d:force_original_aspect_ratio=decrease",
		rate_text,
		out_w,
		PLAYER_MAX_HEIGHT,
	)
	defer delete(filter)
	args := []string{
		ffmpeg.ffmpeg_path(),
		"-hide_banner",
		"-loglevel", "error",
		"-threads", "4",
		"-ss", start_text,
		"-i", path,
		"-an", "-sn", "-dn",
		"-vf", filter,
		"-f", "image2pipe",
		"-vcodec", "mjpeg",
		"-q:v", "4",
		"-",
	}

	read_end, write_end, pipe_err := os2.pipe()
	if pipe_err != nil {
		return false
	}
	process: os2.Process
	{
		defer os2.close(write_end)
		process, pipe_err = os2.process_start({command = args, stdout = write_end})
	}
	if pipe_err != nil {
		_ = os2.close(read_end)
		return false
	}

	session := Decode_Session {
		backend    = .FFmpeg,
		path       = fmt.aprintf("%s", path),
		source     = source,
		rate       = rate,
		out_w      = out_w,
		next_frame = frame,
		process    = process,
		pipe       = read_end,
		active     = true,
	}
	sync.lock(&service.mutex)
	if bool(sync.atomic_load(&service.stop)) {
		sync.unlock(&service.mutex)
		_ = os2.close(read_end)
		_ = os2.process_kill(process)
		_, _ = os2.process_wait(process)
		_ = os2.process_close(process)
		delete(session.path)
		return false
	}
	service.session = session
	service.restarts += 1
	sync.unlock(&service.mutex)
	return true
}

scrub_force_ffmpeg: bool

decode_configure :: proc(scrub_decoder: string) {
	scrub_force_ffmpeg = scrub_decoder == "ffmpeg"
}

decode_want_mf :: proc() -> bool {
	return !scrub_force_ffmpeg
}

decode_session_start_mf :: proc(
	service: ^Decode_Service,
	path: string,
	source: int,
	rate: f64,
	out_w: int,
	frame: int,
) -> bool {
	session := Decode_Session {
		backend    = .MF,
		path       = fmt.aprintf("%s", path),
		source     = source,
		rate       = rate,
		out_w      = out_w,
		next_frame = frame,
		active     = true,
	}
	opened, open_err := mf.open(&session.mf, path, u32(out_w))
	if !opened {
		if open_err != "" {
			fmt.eprintln("scrub decoder: Media Foundation unavailable, using FFmpeg:", open_err)
			delete(open_err)
		}
		decode_disable_mf(path)
		delete(session.path)
		return false
	}

	info := mf.info(&session.mf)
	session.mf_out_w = info.Out_W
	session.mf_out_h = info.Out_H
	if session.mf_out_w == 0 || session.mf_out_h == 0 {
		fmt.eprintln("scrub decoder: Media Foundation returned no output size, using FFmpeg")
		mf.close(&session.mf)
		decode_disable_mf(path)
		delete(session.path)
		return false
	}

	session.ppm_header = fmt.aprintf(
		"P6\n%d %d\n255\n",
		session.mf_out_w,
		session.mf_out_h,
	)
	resize(
		&session.ppm,
		len(session.ppm_header) + int(session.mf_out_w) * int(session.mf_out_h) * 3,
	)

	sync.lock(&service.mutex)
	if bool(sync.atomic_load(&service.stop)) {
		sync.unlock(&service.mutex)
		mf.close(&session.mf)
		delete(session.ppm_header)
		delete(session.ppm)
		delete(session.path)
		return false
	}
	service.session = session
	service.restarts += 1
	sync.unlock(&service.mutex)
	return true
}

decode_session_start :: proc(
	service: ^Decode_Service,
	path: string,
	source: int,
	rate: f64,
	out_w: int,
	frame: int,
) -> bool {
	if decode_want_mf() && !decode_mf_disabled_for(path) {
		if decode_session_start_mf(service, path, source, rate, out_w, frame) {
			return true
		}
	}
	return decode_session_start_ffmpeg(service, path, source, rate, out_w, frame)
}

decode_buffer_read :: proc(session: ^Decode_Session) -> bool {
	if session.pipe == nil {
		return false
	}
	chunk: [64 * 1024]u8
	n, _ := os2.read(session.pipe, chunk[:])
	if n > 0 {
		old := len(session.buffer)
		resize(&session.buffer, old + n)
		copy(session.buffer[old:], chunk[:n])
	}
	return n > 0
}

decode_buffer_trim :: proc(session: ^Decode_Session, count: int) {
	if count <= 0 {
		return
	}
	remaining := max(len(session.buffer) - count, 0)
	for index := 0; index < remaining; index += 1 {
		session.buffer[index] = session.buffer[count + index]
	}
	resize(&session.buffer, remaining)
}

decode_next_jpeg :: proc(session: ^Decode_Session) -> ([]u8, bool) {
	for {
		buffer := session.buffer[:]
		start := -1
		for index := 0; index + 1 < len(buffer); index += 1 {
			if buffer[index] == 0xFF && buffer[index + 1] == 0xD8 {
				start = index
				break
			}
		}
		if start < 0 {
			if len(buffer) > 0 && buffer[len(buffer) - 1] == 0xFF {
				buffer[0] = 0xFF
				resize(&session.buffer, 1)
			} else {
				resize(&session.buffer, 0)
			}
			if !decode_buffer_read(session) {
				return nil, false
			}
			continue
		}
		if start > 0 {
			decode_buffer_trim(session, start)
			buffer = session.buffer[:]
		}
		end := -1
		for index := 2; index + 1 < len(buffer); index += 1 {
			if buffer[index] == 0xFF && buffer[index + 1] == 0xD9 {
				end = index
				break
			}
		}
		if end >= 0 {
			return buffer[:end + 2], true
		}
		if !decode_buffer_read(session) {
			return nil, false
		}
	}
}

decode_mf_imbuf :: proc(session: ^Decode_Session, rgb: []u8) -> ^bui.BKImBuf {
	total := len(session.ppm_header) + len(rgb)
	resize(&session.ppm, total)
	copy(session.ppm[:len(session.ppm_header)], session.ppm_header)
	copy(session.ppm[len(session.ppm_header):], rgb)
	return bui.BK_imbuf_decode(
		raw_data(session.ppm),
		c.size_t(total),
		c.int(session.mf_out_w),
		c.int(session.mf_out_h),
	)
}

decode_mf_deliver :: proc(
	service: ^Decode_Service,
	source: int,
	frame: int,
	at: f64,
	gen: u64,
) -> bool {
	session := &service.session
	rate := session.rate
	rgb, _, ok := mf.read_frame(&session.mf, f64(frame) / rate)
	if !ok {
		return false
	}
	ib := decode_mf_imbuf(session, rgb)
	if ib == nil {
		return false
	}

	sync.lock(&service.mutex)
	if service.session.killed {
		sync.unlock(&service.mutex)
		bui.BK_imbuf_free(ib)
		return true
	}
	decode_cache_add(source, frame, ib)
	if entry := decode_cache_find(source, frame); entry != nil {
		decode_mark_ready(service, source, at, gen, entry)
	}
	sync.unlock(&service.mutex)

	last := frame
	for prefetched := 0; prefetched < SCRUB_MF_PREFETCH_FRAMES; prefetched += 1 {
		sync.lock(&service.mutex)
		stop_prefetch := service.has_request || service.session.killed
		sync.unlock(&service.mutex)
		if stop_prefetch {
			break
		}

		next := last + 1
		next_rgb, next_ts, next_ok := mf.read_frame(&session.mf, f64(next) / rate)
		if !next_ok {
			break
		}
		label := int(math.round(f64(next_ts) / 1e7 * rate))
		if label <= last {
			break
		}
		next_ib := decode_mf_imbuf(session, next_rgb)
		if next_ib == nil {
			break
		}

		sync.lock(&service.mutex)
		if service.session.killed || service.request_gen != gen {
			sync.unlock(&service.mutex)
			bui.BK_imbuf_free(next_ib)
			break
		}
		decode_cache_add(source, label, next_ib)
		sync.unlock(&service.mutex)
		last = label
	}
	return true
}

decode_worker :: proc(t: ^thread.Thread) {
	context = runtime.default_context()
	service := cast(^Decode_Service)t.data
	if service == nil {
		return
	}

	mf_thread := false
	if decode_want_mf() && !bool(sync.atomic_load(&service.mf_unavailable)) {
		if ok, err := mf.thread_init(); ok {
			mf_thread = true
		} else {
			fmt.eprintln("scrub decoder: Media Foundation unavailable, using FFmpeg:", err)
			delete(err)
			sync.atomic_store(&service.mf_unavailable, true)
		}
	}
	defer if mf_thread {
		mf.thread_shutdown()
	}

	for !bool(sync.atomic_load(&service.stop)) {
		path := ""
		at := 0.0
		fps := 30.0
		source := -1
		frame := 0
		out_w := 0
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
			out_w = service.request_width
			gen = service.request_gen
			has = true
			service.has_request = false
			service.requests += 1
		}
		sync.unlock(&service.mutex)
		if !has {
			continue
		}
		rate := scrub_rate(fps)

		sync.lock(&service.mutex)
		cached := false
		if ib := decode_cache_find(source, frame); ib != nil {
			decode_mark_ready(service, source, at, gen, ib)
			cached = true
		}
		serve := decode_session_can_serve(&service.session, path, source, rate, out_w, frame)
		sync.unlock(&service.mutex)
		if cached {
			delete(path)
			continue
		}
		if !serve {
			decode_session_close(service)
			if !decode_session_start(service, path, source, rate, out_w, frame) {
				delete(path)
				continue
			}
		}

		if service.session.backend == .MF {
			if decode_mf_deliver(service, source, frame, at, gen) {
				delete(path)
				continue
			}
			if !service.session.mf.unsupported {
				fmt.eprintln("scrub decoder: Media Foundation read failed, using FFmpeg")
			}
			decode_disable_mf(path)
			decode_session_close(service)
			if !decode_session_start_ffmpeg(service, path, source, rate, out_w, frame) {
				delete(path)
				continue
			}
		}

		close_session := false
		delivered := false
		prefetched := 0
		for !bool(sync.atomic_load(&service.stop)) {
			sync.lock(&service.mutex)
			superseded := service.has_request
			killed := service.session.killed
			next_frame := service.session.next_frame
			cache_gen := service.generation
			sync.unlock(&service.mutex)
			if superseded {
				break
			}
			if killed || (!delivered && frame < next_frame) ||
			   next_frame > frame + SCRUB_CATCHUP_FRAMES {
				close_session = true
				break
			}

			jpeg, ok := decode_next_jpeg(&service.session)
			if !ok {
				close_session = true
				break
			}
			ib := bui.BK_imbuf_decode(
				raw_data(jpeg),
				c.size_t(len(jpeg)),
				c.int(service.session.out_w),
				0,
			)
			decode_buffer_trim(&service.session, len(jpeg))
			if ib == nil {
				continue
			}

			sync.lock(&service.mutex)
			if service.generation == cache_gen && !service.session.killed {
				decode_cache_add(source, next_frame, ib)
				service.session.next_frame = next_frame + 1
				if next_frame == frame {
					if entry := decode_cache_find(source, frame); entry != nil {
						decode_mark_ready(service, source, at, gen, entry)
					}
					delivered = true
				}
			} else {
				bui.BK_imbuf_free(ib)
			}
			sync.unlock(&service.mutex)

			if next_frame >= frame {
				prefetched += 1
				if prefetched > SCRUB_PREFETCH_FRAMES {
					break
				}
			}
		}
		if close_session {
			decode_session_close(service)
		}
		delete(path)
	}

	decode_session_close(service)
}

Decode_Stats :: struct {
	requests: int,
	restarts: int,
	seeks:    int,
	backend:  string,
}

decode_stats :: proc() -> Decode_Stats {
	sync.lock(&decode.mutex)
	defer sync.unlock(&decode.mutex)
	stats := Decode_Stats {
		requests = decode.requests,
		restarts = decode.restarts,
	}
	if decode.session.active {
		if decode.session.backend == .MF {
			mf_info := mf.info(&decode.session.mf)
			stats.seeks = mf_info.Seeks
			stats.backend = "mf"
		} else {
			stats.backend = "ffmpeg"
		}
	} else if bool(sync.atomic_load(&decode.mf_unavailable)) ||
	   sync.atomic_load(&decode.mf_disabled_path_hash) != 0 {
		stats.backend = "ffmpeg"
	} else {
		stats.backend = "none"
	}
	return stats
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
	sync.lock(&decode.mutex)
	decode_session_stop_locked(&decode)
	sync.cond_broadcast(&decode.request_cond)
	sync.cond_broadcast(&decode.ready_cond)
	sync.unlock(&decode.mutex)
	if decode.thread != nil {
		thread.join(decode.thread)
		thread.destroy(decode.thread)
		decode.thread = nil
	}
	decode_session_close(&decode)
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
	decode.displayed = nil
	decode.has_request = false
	decode.ready = false
	sync.unlock(&decode.mutex)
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

decode_request :: proc(source: int, path: string, at: f64, fps: f64, out_w: int) {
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
	cached := decode_cache_find(source, frame) != nil
	if !cached && decode.session.active && !decode.session.killed &&
	   decode.session.backend == .FFmpeg {
		if !decode_session_can_serve(&decode.session, path, source, scrub_rate(fps), out_w, frame) {
			decode_session_stop_locked(&decode)
		}
	}
	previous := decode.last_key
	decode.last_key = key
	if decode.request_path != "" {
		delete(decode.request_path)
	}
	decode.request_path = fmt.aprintf("%s", path)
	decode.request_time = at
	decode.request_fps = fps
	decode.request_width = out_w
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

decode_take_source :: proc(source: int) -> (ib: ^bui.BKImBuf, at: f64, ok: bool) {
	if !bool(sync.atomic_load(&decode.running)) {
		return
	}
	sync.lock(&decode.mutex)
	defer sync.unlock(&decode.mutex)
	if !bool(decode.ready) || decode.ready_ib == nil || decode.ready_source != source {
		return
	}
	decode.ready = false
	decode.front = decode.ready_ib
	return decode.ready_ib, decode.ready_time, true
}

decode_display :: proc(ib: ^bui.BKImBuf) {
	sync.lock(&decode.mutex)
	decode.displayed = ib
	sync.unlock(&decode.mutex)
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
	decode.generation += 1
	decode_session_stop_locked(&decode)
	if source < 0 {
		decode_clear_cache()
		decode.ready_ib = nil
		decode.front = nil
		decode.displayed = nil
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
		if matches && entry.ib != decode.front && entry.ib != decode.displayed {
			bui.BK_imbuf_free(entry.ib)
			delete(entry.key)
			ordered_remove(&decode.cache, index)
		}
	}
}

decode_test :: proc(path: string) {
	harness.test_begin("decode", .Hardware)
	if path == "" {
		harness.test_abort("no input")
		return
	}
	decode_start()
	defer decode_stop()
	_, src_w, src_h, _, _, _ := export.probe_media(path)
	width := preview_width_for(src_w, src_h)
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
			width, height: c.int
			_ = bui.BK_imbuf_size(ib, &width, &height)
			elapsed := time.duration_milliseconds(time.since(started))
			fmt.println("decode-test frame", at, "at", frame_at, "size", width, height, "ms", elapsed)
			found = width > 0 && height > 0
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
