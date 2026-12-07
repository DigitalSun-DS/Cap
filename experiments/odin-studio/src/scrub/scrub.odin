package scrub

import "core:math"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"

import "base:runtime"

import "../media"
import "../preview_policy"

SUITE_PATH :: "src/scrub"

CACHE_LIMIT :: 48
CACHE_BYTES :: 64 * 1024 * 1024
PREFETCH_FRAMES :: 8
CATCHUP_FRAMES :: 24
READ_LIMIT :: 4096

Hooks :: struct {
	thread_init:     proc() -> (bool, string),
	thread_shutdown: proc(),
	texture_create:  proc(width, height: int) -> rawptr,
	texture_destroy: proc(texture: rawptr, key: u64),
}

// A frame holds either CPU pixels or a GPU texture. `texture`/`key` belong to
// the cache entry; `key` is the BUI image key, released through
// Hooks.texture_destroy on eviction after the overlay has moved on.
Frame :: struct {
	pixels:  []u32,
	texture: rawptr,
	key:     u64,
	width:   int,
	height:  int,
}

Stats :: struct {
	requests:      int,
	restarts:      int,
	seeks:         int,
	reads:         int,
	has_session:   bool,
	hardware:      bool,
	has_backend:   bool,
	last_hardware: bool,
	last_error:    media.Error,
	retained:           int,
	retention_failures: int,
	ring_bytes:         int,
}

Key :: struct {
	source: int,
	frame:  int,
	out_w:  int,
}

key_of :: proc(source, frame, out_w: int) -> Key {
	return {source = source, frame = frame, out_w = max(out_w, 0)}
}

Entry :: struct {
	key:   Key,
	frame: Frame,
	used:  u64,
}

Request :: struct {
	path:   string,
	source: int,
	at:     f64,
	fps:    f64,
	out_w:  int,
	frame:  int,
}

Session :: struct {
	active:     bool,
	killed:     bool,
	path:       string,
	source:     int,
	rate:       f64,
	request_w:  int,
	width:      int,
	height:     int,
	next_frame: int,
	hardware:   bool,
	gpu:        bool,
	prefetch:   int,
	buffer:     []u32,
	retained:           int,
	retention_failures: int,
	ring_bytes:         int,
}

Service :: struct {
	source:       media.Source,
	hooks:        Hooks,
	mutex:        sync.Mutex,
	request_cond: sync.Cond,
	ready_cond:   sync.Cond,
	thread:       ^thread.Thread,
	running:      b32,
	stop:         b32,
	requests:     int,
	restarts:     int,
	seeks:        int,
	reads:        int,
	clock:        u64,
	cache:        [dynamic]Entry,
	cache_bytes:  int,
	session:      Session,
	generation:   u64,
	texture_key:  u64,
	request:       Request,
	has_request:   bool,
	close_pending: bool,
	last_key:      Key,
	has_last_key:  bool,
	opened_any:    bool,
	last_hardware: bool,
	ready_key:     Key,
	ready_at:     f64,
	ready:        bool,
	pinned:       Key,
	has_pin:      bool,
	last_error:   media.Error,
}

init :: proc(service: ^Service, source: media.Source, hooks := Hooks{}) {
	service.source = source
	service.hooks = hooks
}

is_running :: proc(service: ^Service) -> bool {
	return bool(sync.atomic_load(&service.running))
}

live_sessions :: proc(service: ^Service) -> int {
	sync.lock(&service.mutex)
	defer sync.unlock(&service.mutex)
	if service.session.active {
		return 1
	}
	return 0
}

start :: proc(service: ^Service) -> bool {
	if is_running(service) {
		return true
	}
	sync.atomic_store(&service.stop, false)
	sync.atomic_store(&service.running, true)
	service.thread = thread.create(worker)
	if service.thread == nil {
		sync.atomic_store(&service.running, false)
		return false
	}
	service.thread.data = rawptr(service)
	thread.start(service.thread)
	return true
}

shutdown :: proc(service: ^Service) {
	if is_running(service) {
		sync.atomic_store(&service.stop, true)
		sync.lock(&service.mutex)
		stop_session_locked(service)
		sync.cond_broadcast(&service.request_cond)
		sync.cond_broadcast(&service.ready_cond)
		sync.unlock(&service.mutex)
		if service.thread != nil {
			thread.join(service.thread)
			thread.destroy(service.thread)
			service.thread = nil
		}
	}
	close_session(service)
	sync.lock(&service.mutex)
	if service.has_request {
		delete(service.request.path)
		service.request = {}
		service.has_request = false
	}
	clear_cache(service)
	service.ready = false
	service.has_pin = false
	service.pinned = {}
	service.has_last_key = false
	service.last_key = {}
	service.generation += 1
	sync.unlock(&service.mutex)
	sync.atomic_store(&service.running, false)
}

request :: proc(service: ^Service, source: int, path: string, at, fps: f64, out_w: int) {
	if path == "" || source < 0 {
		return
	}
	frame := preview_policy.frame_index(at, fps)
	key := key_of(source, frame, out_w)

	sync.lock(&service.mutex)
	if service.has_last_key && service.last_key == key {
		sync.unlock(&service.mutex)
		return
	}
	if service.has_request {
		delete(service.request.path)
	}
	service.last_key = key
	service.has_last_key = true
	service.request = Request {
		path   = strings.clone(path),
		source = source,
		at     = at,
		fps    = fps,
		out_w  = out_w,
		frame  = frame,
	}
	service.has_request = true
	sync.cond_signal(&service.request_cond)
	sync.unlock(&service.mutex)
}

step :: proc(service: ^Service) -> bool {
	req_value: Request
	generation: u64
	has := false
	sync.lock(&service.mutex)
	close_pending := service.close_pending
	service.close_pending = false
	if service.has_request {
		req_value = service.request
		generation = service.generation
		service.request = {}
		service.has_request = false
		service.requests += 1
		has = true
	}
	sync.unlock(&service.mutex)
	if close_pending {
		close_session(service)
	}
	if !has {
		return false
	}
	defer finish_step(service)
	defer delete(req_value.path)
	req := req_value
	rate := preview_policy.rate(req.fps)

	sync.lock(&service.mutex)
	if entry := cache_find(service, req.source, req.frame, req.out_w); entry != nil {
		mark_ready(service, req, entry)
		sync.unlock(&service.mutex)
		return true
	}
	state := session_state(&service.session)
	sync.unlock(&service.mutex)
	if !session_serves(state, req.path, req.source, rate, req.out_w, req.frame) {
		close_session(service)
		if !open_session(service, req.path, req.source, rate, req.out_w, req.frame, generation) {
			return true
		}
	}
	for attempt in 0 ..< 2 {
		if deliver(service, req, rate) == .Done {
			return true
		}
		if attempt + 1 >= 2 {
			return true
		}
		if !open_session(service, req.path, req.source, rate, req.out_w, req.frame, generation) {
			return true
		}
	}
	return true
}

finish_step :: proc(service: ^Service) {
	sync.lock(&service.mutex)
	// The worker owns the reader here, so refreshing the retention counters is
	// safe; they are published under the mutex for stats().
	if service.session.active && service.source.info != nil {
		info := service.source.info(service.source.data)
		service.session.retained = info.retained
		service.session.retention_failures = info.retention_failures
		service.session.ring_bytes = info.ring_bytes
	}
	if !service.ready && !service.has_request {
		service.has_last_key = false
		service.last_key = {}
	}
	sync.unlock(&service.mutex)
}

take :: proc(service: ^Service) -> (frame: Frame, source: int, at: f64, ok: bool) {
	sync.lock(&service.mutex)
	defer sync.unlock(&service.mutex)
	return take_locked(service, service.ready_key.source, false, false)
}

take_source :: proc(service: ^Service, source: int) -> (frame: Frame, at: f64, ok: bool) {
	sync.lock(&service.mutex)
	defer sync.unlock(&service.mutex)
	frame_value, _, frame_at, taken := take_locked(service, source, true, false)
	if !taken {
		return {}, 0, false
	}
	return frame_value, frame_at, true
}

// The single overlay consumer replaces its pin atomically: a frame it is still
// drawing stays pinned until the replacement is ready, and no window exists
// where the texture it draws is evictable.
take_source_replace :: proc(service: ^Service, source: int) -> (frame: Frame, at: f64, ok: bool) {
	sync.lock(&service.mutex)
	defer sync.unlock(&service.mutex)
	frame_value, _, frame_at, taken := take_locked(service, source, true, true)
	if !taken {
		return {}, 0, false
	}
	return frame_value, frame_at, true
}

take_locked :: proc(service: ^Service, source: int, filter, replace: bool) -> (Frame, int, f64, bool) {
	if !service.ready || (service.has_pin && !replace) {
		return {}, 0, 0, false
	}
	if filter && service.ready_key.source != source {
		return {}, 0, 0, false
	}
	for &entry in service.cache {
		if entry.key != service.ready_key {
			continue
		}
		entry.used = service.clock
		service.clock += 1
		service.ready = false
		service.pinned = entry.key
		service.has_pin = true
		service.has_last_key = false
		service.last_key = {}
		return entry.frame, entry.key.source, service.ready_at, true
	}
	service.ready = false
	return {}, 0, 0, false
}

release :: proc(service: ^Service) {
	sync.lock(&service.mutex)
	service.has_pin = false
	service.pinned = {}
	sync.unlock(&service.mutex)
}

wait :: proc(service: ^Service, timeout: time.Duration) -> bool {
	if !is_running(service) {
		return false
	}
	sync.lock(&service.mutex)
	defer sync.unlock(&service.mutex)
	if service.ready {
		return true
	}
	deadline := time.now()
	for !service.ready {
		remaining := timeout - time.since(deadline)
		if remaining <= 0 {
			return false
		}
		_ = sync.cond_wait_with_timeout(&service.ready_cond, &service.mutex, remaining)
	}
	return true
}

invalidate_all :: proc(service: ^Service) {
	sync.lock(&service.mutex)
	defer sync.unlock(&service.mutex)
	service.generation += 1
	stop_session_locked(service)
	clear_cache(service)
	if service.has_request {
		delete(service.request.path)
		service.request = {}
		service.has_request = false
	}
	service.ready = false
	service.has_pin = false
	service.pinned = {}
	service.has_last_key = false
	service.last_key = {}
}

stats :: proc(service: ^Service) -> Stats {
	sync.lock(&service.mutex)
	defer sync.unlock(&service.mutex)
	return {
		requests    = service.requests,
		restarts    = service.restarts,
		seeks       = service.seeks,
		reads       = service.reads,
		has_session = service.session.active,
		hardware    = service.session.hardware,
		has_backend   = service.opened_any,
		last_hardware = service.last_hardware,
		last_error    = service.last_error,
		retained           = service.session.retained,
		retention_failures = service.session.retention_failures,
		ring_bytes         = service.session.ring_bytes,
	}
}

worker :: proc(t: ^thread.Thread) {
	context = runtime.default_context()
	service := cast(^Service)t.data
	if service == nil {
		return
	}

	thread_ready := false
	if service.hooks.thread_init != nil {
		ok, err := service.hooks.thread_init()
		if ok {
			thread_ready = true
		} else if err != "" {
			delete(err)
		}
	}
	defer if thread_ready && service.hooks.thread_shutdown != nil {
		service.hooks.thread_shutdown()
	}

	for !bool(sync.atomic_load(&service.stop)) {
		sync.lock(&service.mutex)
		for !service.has_request && !service.close_pending && !bool(sync.atomic_load(&service.stop)) {
			sync.cond_wait(&service.request_cond, &service.mutex)
		}
		stopped := bool(sync.atomic_load(&service.stop))
		sync.unlock(&service.mutex)
		if stopped {
			break
		}
		_ = step(service)
	}
	close_session(service)
	// Cache textures belong to this thread's device; release them here, before
	// the thread_shutdown hook tears the device down.
	sync.lock(&service.mutex)
	service.ready = false
	service.has_pin = false
	clear_cache(service)
	sync.unlock(&service.mutex)
}

open_source :: proc(service: ^Service, path: string, out_w: int) -> (bool, media.Error) {
	if service.source.open == nil {
		return false, media.make_error("no preview source")
	}
	return service.source.open(service.source.data, path, u32(out_w))
}

source_info :: proc(service: ^Service) -> media.Info {
	if service.source.info == nil {
		return {}
	}
	return service.source.info(service.source.data)
}

source_read :: proc(service: ^Service, dst: []u32) -> (pts, dur: i64, ok: bool) {
	if service.source.read == nil {
		return 0, 0, false
	}
	return service.source.read(service.source.data, dst)
}

source_read_at :: proc(service: ^Service, seconds: f64, dst: []u32) -> (pts, dur: i64, ok: bool) {
	if service.source.read_at == nil {
		return 0, 0, false
	}
	return service.source.read_at(service.source.data, seconds, dst)
}

source_read_at_texture :: proc(
	service: ^Service,
	seconds: f64,
	texture: rawptr,
) -> (
	pts, dur: i64,
	ok: bool,
) {
	if service.source.read_at_texture == nil {
		return 0, 0, false
	}
	return service.source.read_at_texture(service.source.data, seconds, nil, texture)
}

source_eof :: proc(service: ^Service) -> bool {
	if service.source.eof == nil {
		return false
	}
	return service.source.eof(service.source.data)
}

session_state :: proc(session: ^Session) -> Session_State {
	return {
		active         = session.active,
		killed         = session.killed,
		hardware       = session.hardware,
		path           = session.path,
		source         = session.source,
		rate           = session.rate,
		out_w          = session.request_w,
		next_frame     = session.next_frame,
		catchup_frames = CATCHUP_FRAMES,
	}
}

open_session :: proc(
	service: ^Service,
	path: string,
	source: int,
	rate: f64,
	out_w: int,
	frame: int,
	generation: u64,
) -> bool {
	opened, open_err := false, media.Error{}
	if service.source.open_at != nil {
		start := max(f64(frame) / rate - 0.001, 0)
		opened, open_err = service.source.open_at(service.source.data, path, u32(out_w), start)
	} else {
		opened, open_err = open_source(service, path, out_w)
	}
	sync.lock(&service.mutex)
	service.last_error = open_err
	sync.unlock(&service.mutex)
	if !opened {
		return false
	}
	info := source_info(service)
	if info.out_w <= 0 || info.out_h <= 0 {
		set_last_error(service, media.make_error("preview source returned no frame size"))
		media.close_source(&service.source)
		return false
	}
	gpu := info.hardware &&
		service.source.read_at_texture != nil &&
		service.hooks.texture_create != nil &&
		service.hooks.texture_destroy != nil
	buffer: []u32
	if !gpu {
		count := info.out_w * info.out_h
		buffer = make([]u32, count)
		if buffer == nil {
			set_last_error(service, media.make_error("could not allocate the scrub frame buffer"))
			media.close_source(&service.source)
			return false
		}
	}
	session := Session {
		active     = true,
		path       = strings.clone(path),
		source     = source,
		rate       = rate,
		request_w  = out_w,
		width      = info.out_w,
		height     = info.out_h,
		next_frame = frame,
		hardware   = info.hardware,
		gpu        = gpu,
		prefetch   = info.hardware ? 0 : PREFETCH_FRAMES,
		buffer     = buffer,
	}
	sync.lock(&service.mutex)
	if service.generation != generation {
		sync.unlock(&service.mutex)
		media.close_source(&service.source)
		delete(session.path)
		delete(session.buffer)
		return false
	}
	service.session = session
	service.restarts += 1
	sync.unlock(&service.mutex)

	start := max(f64(frame) / rate - 0.001, 0)
	if service.source.open_at == nil && !gpu && !(info.hardware && service.source.read_at != nil) {
		if !source_seek(service, start) {
			set_last_error(service, media.make_error("could not position the scrub source"))
			close_session(service)
			return false
		}
	}
	sync.lock(&service.mutex)
	service.opened_any = true
	service.last_hardware = info.hardware
	service.session.next_frame = frame
	sync.unlock(&service.mutex)
	return true
}

set_last_error :: proc(service: ^Service, err: media.Error) {
	sync.lock(&service.mutex)
	service.last_error = err
	sync.unlock(&service.mutex)
}

source_seek :: proc(service: ^Service, seconds: f64) -> bool {
	if service.source.seek == nil {
		return false
	}
	if !service.source.seek(service.source.data, max(seconds, 0)) {
		return false
	}
	sync.lock(&service.mutex)
	service.seeks += 1
	sync.unlock(&service.mutex)
	return true
}

close_session :: proc(service: ^Service) {
	sync.lock(&service.mutex)
	session := service.session
	service.session = {}
	sync.unlock(&service.mutex)
	if session.active || session.path != "" || session.buffer != nil {
		media.close_source(&service.source)
	}
	if session.path != "" {
		delete(session.path)
	}
	delete(session.buffer)
}

stop_session_locked :: proc(service: ^Service) {
	if !service.session.active {
		return
	}
	if !service.session.killed {
		service.session.killed = true
	}
	service.close_pending = true
	sync.cond_broadcast(&service.request_cond)
}

Deliver_Result :: enum {
	Done,
	Restart,
}

deliver :: proc(service: ^Service, req: Request, rate: f64) -> Deliver_Result {
	sync.lock(&service.mutex)
	next_frame := service.session.next_frame
	hardware := service.session.hardware
	gpu := service.session.gpu
	sync.unlock(&service.mutex)
	if gpu {
		return deliver_at_texture(service, req, rate)
	}
	if hardware && service.source.read_at != nil {
		return deliver_at(service, req, rate)
	}
	if req.frame < next_frame || req.frame > next_frame + CATCHUP_FRAMES {
		if !source_seek(service, max(f64(req.frame) / rate - 0.001, 0)) {
			close_session(service)
			return .Done
		}
		sync.lock(&service.mutex)
		service.session.next_frame = req.frame
		sync.unlock(&service.mutex)
	}

	last := -1
	prefetched := 0
	backoff := false
	for _ in 0 ..< READ_LIMIT {
		sync.lock(&service.mutex)
		superseded := service.has_request
		killed := service.session.killed
		generation := service.generation
		buffer := service.session.buffer
		prefetch_limit := service.session.prefetch
		width := service.session.width
		height := service.session.height
		sync.unlock(&service.mutex)
		if superseded {
			mark_cached_ready(service, req, last)
			return .Done
		}
		if killed || buffer == nil {
			return .Done
		}

		pts, _, ok := source_read(service, buffer)
		if !ok {
			info := source_info(service)
			if info.out_w > 0 &&
			   (info.out_w != width || info.out_h != height || info.hardware != hardware) {
				close_session(service)
				return .Restart
			}
			eof := source_eof(service)
			if eof && last < 0 && !backoff && req.frame > 0 {
				backoff = true
				if source_seek(service, max(f64(req.frame - 1) / rate - 0.001, 0)) {
					sync.lock(&service.mutex)
					service.session.next_frame = req.frame - 1
					sync.unlock(&service.mutex)
					continue
				}
			}
			if eof && last >= 0 {
				sync.lock(&service.mutex)
				if entry := cache_find(service, req.source, last, req.out_w); entry != nil {
					mark_ready(service, req, entry)
				}
				sync.unlock(&service.mutex)
			}
			close_session(service)
			return .Done
		}
		info := source_info(service)
		if info.out_w != width || info.out_h != height || info.hardware != hardware {
			close_session(service)
			return .Restart
		}
		label := int(math.round(f64(pts) / 1e7 * rate))
		if label <= last {
			continue
		}
		last = label

		pixels := make([]u32, len(buffer))
		if pixels == nil {
			close_session(service)
			return .Done
		}
		copy(pixels, buffer)

		sync.lock(&service.mutex)
		service.reads += 1
		if generation == service.generation && !service.session.killed {
			cache_add(service, req.source, label, req.out_w, Frame {
				pixels = pixels,
				width  = width,
				height = height,
			})
			service.session.next_frame = label + 1
			if label == req.frame {
				if entry := cache_find(service, req.source, req.frame, req.out_w); entry != nil {
					mark_ready(service, req, entry)
				}
			}
		} else {
			delete(pixels)
		}
		sync.unlock(&service.mutex)

		if label >= req.frame {
			prefetched += 1
			if prefetched > prefetch_limit {
				return .Done
			}
		}
	}
	return .Done
}

deliver_at :: proc(service: ^Service, req: Request, rate: f64) -> Deliver_Result {
	last := -1
	backoff := false
	target := (f64(req.frame) + 0.5) / rate
	for _ in 0 ..< 8 {
		sync.lock(&service.mutex)
		superseded := service.has_request
		killed := service.session.killed
		generation := service.generation
		buffer := service.session.buffer
		width := service.session.width
		height := service.session.height
		hardware := service.session.hardware
		sync.unlock(&service.mutex)
		if superseded {
			mark_cached_ready(service, req, last)
			return .Done
		}
		if killed || buffer == nil {
			return .Done
		}

		pts, _, ok := source_read_at(service, target, buffer)
		if !ok {
			info := source_info(service)
			if info.out_w > 0 &&
			   (info.out_w != width || info.out_h != height || info.hardware != hardware) {
				close_session(service)
				return .Restart
			}
			eof := source_eof(service)
			if eof && last < 0 && !backoff && req.frame > 0 {
				backoff = true
				target = (f64(req.frame - 1) + 0.5) / rate
				continue
			}
			if eof && last >= 0 {
				mark_cached_ready(service, req, last)
			}
			close_session(service)
			return .Done
		}
		info := source_info(service)
		if info.out_w != width || info.out_h != height || info.hardware != hardware {
			close_session(service)
			return .Restart
		}
		label := int(math.round(f64(pts) / 1e7 * rate))
		if label <= last {
			mark_cached_ready(service, req, last)
			return .Done
		}
		last = label

		pixels := make([]u32, len(buffer))
		if pixels == nil {
			close_session(service)
			return .Done
		}
		copy(pixels, buffer)

		delivered := false
		sync.lock(&service.mutex)
		service.reads += 1
		if generation == service.generation && !service.session.killed {
			cache_add(service, req.source, label, req.out_w, Frame {
				pixels = pixels,
				width  = width,
				height = height,
			})
			service.session.next_frame = label + 1
			if label >= req.frame {
				if entry := cache_find(service, req.source, label, req.out_w); entry != nil {
					mark_ready(service, req, entry)
					delivered = true
				}
			}
		} else {
			delete(pixels)
		}
		sync.unlock(&service.mutex)
		if delivered {
			return .Done
		}
		target = (f64(label + 1) + 0.5) / rate
	}
	return .Done
}

deliver_at_texture :: proc(service: ^Service, req: Request, rate: f64) -> Deliver_Result {
	last := -1
	backoff := false
	target := (f64(req.frame) + 0.5) / rate
	for _ in 0 ..< 8 {
		sync.lock(&service.mutex)
		superseded := service.has_request
		killed := service.session.killed
		generation := service.generation
		width := service.session.width
		height := service.session.height
		hardware := service.session.hardware
		sync.unlock(&service.mutex)
		if superseded {
			mark_cached_ready(service, req, last)
			return .Done
		}
		if killed || width <= 0 || height <= 0 {
			return .Done
		}

		key := alloc_texture_key(service)
		texture := service.hooks.texture_create(width, height)
		if texture == nil {
			set_last_error(service, media.make_error("could not create the scrub GPU texture"))
			close_session(service)
			return .Done
		}
		pts, _, ok := source_read_at_texture(service, target, texture)
		if !ok {
			release_frame(service, Frame{texture = texture, key = key, width = width, height = height})
			info := source_info(service)
			if info.out_w > 0 &&
			   (info.out_w != width || info.out_h != height || info.hardware != hardware) {
				close_session(service)
				return .Restart
			}
			eof := source_eof(service)
			if eof && last < 0 && !backoff && req.frame > 0 {
				backoff = true
				target = (f64(req.frame - 1) + 0.5) / rate
				continue
			}
			if eof && last >= 0 {
				mark_cached_ready(service, req, last)
			}
			if !eof {
				set_last_error(service, media.make_error("the scrub source could not produce a GPU frame"))
			}
			close_session(service)
			return .Done
		}
		info := source_info(service)
		if info.out_w != width || info.out_h != height || info.hardware != hardware {
			release_frame(service, Frame{texture = texture, key = key, width = width, height = height})
			close_session(service)
			return .Restart
		}
		label := int(math.round(f64(pts) / 1e7 * rate))
		if label <= last {
			release_frame(service, Frame{texture = texture, key = key, width = width, height = height})
			mark_cached_ready(service, req, last)
			return .Done
		}
		last = label

		frame := Frame{texture = texture, key = key, width = width, height = height}
		delivered := false
		sync.lock(&service.mutex)
		service.reads += 1
		if generation == service.generation && !service.session.killed {
			cache_add(service, req.source, label, req.out_w, frame)
			service.session.next_frame = label + 1
			if label >= req.frame {
				if entry := cache_find(service, req.source, label, req.out_w); entry != nil {
					mark_ready(service, req, entry)
					delivered = true
				}
			}
		} else {
			release_frame(service, frame)
		}
		sync.unlock(&service.mutex)
		if delivered {
			return .Done
		}
		target = (f64(label + 1) + 0.5) / rate
	}
	return .Done
}

alloc_texture_key :: proc(service: ^Service) -> u64 {
	sync.lock(&service.mutex)
	service.texture_key += 1
	key := service.texture_key
	sync.unlock(&service.mutex)
	return key
}

release_frame :: proc(service: ^Service, frame: Frame) {
	if frame.texture != nil && service.hooks.texture_destroy != nil {
		service.hooks.texture_destroy(frame.texture, frame.key)
	}
	delete(frame.pixels)
}

mark_cached_ready :: proc(service: ^Service, req: Request, label: int) {
	if label < 0 {
		return
	}
	sync.lock(&service.mutex)
	if entry := cache_find(service, req.source, label, req.out_w); entry != nil {
		mark_ready(service, req, entry)
	}
	sync.unlock(&service.mutex)
}

mark_ready :: proc(service: ^Service, req: Request, entry: ^Entry) {
	service.ready_key = entry.key
	service.ready_at = req.at
	if entry.key.frame != req.frame {
		service.ready_at = frame_time(entry.key.frame, req.fps)
	}
	service.ready = true
	sync.cond_signal(&service.ready_cond)
}

// Mid-frame so `preview_policy.frame_index` maps it back to `frame` despite truncation.
frame_time :: proc(frame: int, fps: f64) -> f64 {
	return (f64(frame) + 0.5) / preview_policy.rate(fps)
}

cache_find :: proc(service: ^Service, source, frame, out_w: int) -> ^Entry {
	key := key_of(source, frame, out_w)
	for &entry in service.cache {
		if entry.key == key {
			entry.used = service.clock
			service.clock += 1
			return &entry
		}
	}
	return nil
}

cache_victim :: proc(used: []u64, pinned: []bool) -> int {
	count := min(len(used), len(pinned))
	victim := -1
	for index in 0 ..< count {
		if pinned[index] {
			continue
		}
		if victim < 0 || used[index] < used[victim] {
			victim = index
		}
	}
	return victim
}

cache_add :: proc(service: ^Service, source, frame, out_w: int, value: Frame) {
	key := key_of(source, frame, out_w)
	for &entry in service.cache {
		if entry.key == key {
			release_frame(service, value)
			entry.used = service.clock
			service.clock += 1
			return
		}
	}
	append(&service.cache, Entry{key = key, frame = value, used = service.clock})
	service.cache_bytes += frame_bytes(value)
	service.clock += 1
	for len(service.cache) > CACHE_LIMIT || service.cache_bytes > CACHE_BYTES {
		if !cache_evict_one(service, key) {
			break
		}
	}
}

frame_bytes :: proc(frame: Frame) -> int {
	if frame.texture != nil {
		return frame.width * frame.height * size_of(u32)
	}
	return len(frame.pixels) * size_of(u32)
}

cache_evict_one :: proc(service: ^Service, keep: Key) -> bool {
	count := min(len(service.cache), CACHE_LIMIT + 1)
	used: [CACHE_LIMIT + 1]u64
	pinned: [CACHE_LIMIT + 1]bool
	for entry, index in service.cache[:count] {
		used[index] = entry.used
		pinned[index] =
			entry.key == keep ||
			(service.has_pin && entry.key == service.pinned) ||
			(service.ready && entry.key == service.ready_key)
	}
	oldest := cache_victim(used[:count], pinned[:count])
	if oldest < 0 {
		return false
	}
	service.cache_bytes -= frame_bytes(service.cache[oldest].frame)
	release_frame(service, service.cache[oldest].frame)
	ordered_remove(&service.cache, oldest)
	return true
}

clear_cache :: proc(service: ^Service) {
	for &entry in service.cache {
		release_frame(service, entry.frame)
	}
	delete(service.cache)
	service.cache = nil
	service.cache_bytes = 0
}
