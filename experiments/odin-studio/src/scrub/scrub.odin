package scrub

import "core:math"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"

import "base:runtime"

import "../frame_budget"
import "../media"
import "../preview_policy"

SUITE_PATH :: "src/scrub"

CACHE_LIMIT :: 48
CACHE_BYTES :: 64 * 1024 * 1024
// Evicted textures stay in the release queue until the next drain. The budget
// keeps counting them until they are destroyed, so the cache needs this
// headroom or the live entries would shrink by one handoff.
RELEASE_HANDOFF :: 32 * 1024 * 1024
PREFETCH_FRAMES :: 8
// Backward lookback prefetch budget; tunable at runtime for A/B comparisons.
// The measured A/B was negative at both widths, so the unset default is off.
lookback_frames := 0
// Consecutive backward idle opportunities at which no newer request was pending
// before a lookback starts. 0 lets the first one run. The configured value comes
// from options; 1 is the package fallback for tools and tests.
lookback_idle := 1
CATCHUP_FRAMES :: 24
READ_LIMIT :: 4096
// The editor accepts one frame of overshoot from a seek, so a served frame
// within this distance of the request is a hit, not a miss.
MISS_TOLERANCE_FRAMES :: 1

// The backward lookback budget is clamped to [0, 256]; zero disables it.
configure_lookback :: proc(frames: int) {
	lookback_frames = clamp(frames, 0, 256)
}

// The idle threshold is clamped to [0, 32]. Zero starts a lookback on the first
// idle opportunity.
configure_lookback_idle :: proc(opportunities: int) {
	lookback_idle = clamp(opportunities, 0, 32)
}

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
	pixels:   []u32,
	texture:  rawptr,
	key:      u64,
	width:    int,
	height:   int,
	// Bytes this frame holds in the shared budget; 0 when it was never
	// reserved. Queued textures release it only when they are destroyed.
	reserved: int,
	// Reserved as speculative forward prefetch, so it is released under the
	// Prefetch class and denied before a requested frame.
	prefetch: bool,
}

Stats :: struct {
	requests:      int,
	restarts:      int,
	completed:     int,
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
	// `seeks` above counts the service's source seeks; `reader_seeks` is the
	// decoder's SetCurrentPosition count. The rest are per-request costs
	// mirrored from the open reader (cumulative, reset on reopen).
	reader_seeks:       int,
	decoded_frames:     int,
	retain_serves:      int,
	retain_misses:      int,
	retain_miss_first_gop:   int,
	retain_miss_gop_evicted: int,
	retain_miss_unknown_gop: int,
	retain_miss_gop_held:    int,
	seek_ns:            i64,
	read_ns:            i64,
	retain_copy_ns:     i64,
	retain_lock_ns:     i64,
	retain_serve_copy_ns: i64,
	retain_push_copy_ns:  i64,
	retain_gpu_ns:        i64,
	retain_timing_resolved: int,
	retain_timing_pending:  int,
	retain_timing_dropped:  int,
	retain_timing_disjoint: int,
	blit_ns:            i64,
	cache_entries:      int,
	cache_bytes:        int,
	cache_peak_bytes:   int,
	misses:             int,
	ui_block_max_ms:    f64,
	// budget_bytes includes queued textures until they are destroyed;
	// budget_denied counts frames dropped because eviction could only queue, so
	// it is reported thrash, not a gate.
	budget_bytes:       int,
	budget_limit:       int,
	budget_trims:       int,
	budget_denied:      int,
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
	// The request time and rate that produced this entry. `at` is the raw
	// request time only when `exact`; otherwise it is the frame's own time.
	at:    f64,
	fps:   f64,
	exact: bool,
}

Request :: struct {
	path:      string,
	source:    int,
	at:        f64,
	fps:       f64,
	out_w:     int,
	frame:     int,
	direction: preview_policy.Scrub_Direction,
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
	reader_seeks:       int,
	decoded_frames:     int,
	retain_serves:      int,
	retain_misses:      int,
	retain_miss_first_gop:   int,
	retain_miss_gop_evicted: int,
	retain_miss_unknown_gop: int,
	retain_miss_gop_held:    int,
	seek_ns:            i64,
	read_ns:            i64,
	retain_copy_ns:     i64,
	retain_lock_ns:     i64,
	retain_serve_copy_ns: i64,
	retain_push_copy_ns:  i64,
	retain_gpu_ns:        i64,
	retain_timing_resolved: int,
	retain_timing_pending:  int,
	retain_timing_dropped:  int,
	retain_timing_disjoint: int,
	blit_ns:            i64,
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
	// Monotonic count of processed requests whose reader counters are already
	// published. The bench waits on it instead of racing finish_step.
	completed:    int,
	seeks:        int,
	reads:        int,
	clock:        u64,
	cache:        [dynamic]Entry,
	cache_bytes:  int,
	// The part of cache_bytes reserved under the Prefetch class.
	prefetch_bytes: int,
	cache_peak_bytes: int,
	budget:       ^frame_budget.Shared,
	local_budget: frame_budget.Shared,
	budget_trims: int,
	budget_denied: int,
	release_queue: [dynamic]Frame,
	queued_bytes: int,
	session:      Session,
	generation:   u64,
	texture_key:  u64,
	request:       Request,
	has_request:   bool,
	// Consecutive backward idle opportunities at which no newer request was
	// pending: evidence the worker is keeping up with the pace, not a
	// since-request idle time (a request is dequeued before it is served).
	quiet_streak:  int,
	// Snapshot of the lookback tuning taken at init, so a worker never reads
	// the mutable package globals mid-request.
	lookback_frames: int,
	lookback_idle:   int,
	close_pending: bool,
	last_key:      Key,
	has_last_key:  bool,
	latest_at:     f64,
	latest_frame:  int,
	latest_w:      int,
	latest_source: int,
	has_latest:    bool,
	misses:        int,
	ui_block_max_ns: i64,
	opened_any:    bool,
	last_hardware: bool,
	ready_key:     Key,
	ready:        bool,
	pinned:       Key,
	has_pin:      bool,
	last_error:   media.Error,
}

init :: proc(
	service: ^Service,
	source: media.Source,
	hooks := Hooks{},
	budget: ^frame_budget.Shared = nil,
) {
	service.source = source
	service.hooks = hooks
	service.cache_peak_bytes = 0
	service.misses = 0
	service.ui_block_max_ns = 0
	if budget != nil {
		service.budget = budget
	} else {
		config := frame_budget.default_config()
		config.limit = CACHE_BYTES + RELEASE_HANDOFF
		config.caps[frame_budget.Priority.Scrub] = CACHE_BYTES + RELEASE_HANDOFF
		service.local_budget = frame_budget.shared_init(config)
	}
	service.budget_trims = 0
	service.budget_denied = 0
	service.prefetch_bytes = 0
	service.lookback_frames = lookback_frames
	service.lookback_idle = lookback_idle
}

// A nil budget means the service's own ledger. Never store &local_budget in
// service.budget: a copied Service would then point at the old copy.
budget_of :: proc(service: ^Service) -> ^frame_budget.Shared {
	if service.budget != nil {
		return service.budget
	}
	return &service.local_budget
}

// Returns the whole cache's reservation, split by class, and clears the
// counters. Queued textures are not included: drain_release owns theirs.
release_cache_budget :: proc(service: ^Service) {
	frame_budget.shared_release(
		budget_of(service),
		.Scrub,
		service.cache_bytes - service.prefetch_bytes,
	)
	if service.prefetch_bytes > 0 {
		frame_budget.shared_release(budget_of(service), .Prefetch, service.prefetch_bytes)
	}
	service.cache_bytes = 0
	service.prefetch_bytes = 0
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
	entries := service.cache
	service.cache = nil
	release_cache_budget(service)
	service.ready = false
	service.has_pin = false
	service.pinned = {}
	service.has_last_key = false
	service.last_key = {}
	service.has_latest = false
	service.generation += 1
	sync.unlock(&service.mutex)
	release_entries(service, entries)
	drain_release(service)
	delete(service.release_queue)
	service.release_queue = nil
	service.queued_bytes = 0
	sync.atomic_store(&service.running, false)
}

request :: proc(
	service: ^Service,
	source: int,
	path: string,
	at, fps: f64,
	out_w: int,
	direction: preview_policy.Scrub_Direction = .None,
) {
	if path == "" || source < 0 {
		return
	}
	frame := preview_policy.frame_index(at, fps)
	key := key_of(source, frame, out_w)

	started := time.now()
	sync.lock(&service.mutex)
	service.latest_at = at
	service.latest_frame = frame
	service.latest_w = out_w
	service.latest_source = source
	service.has_latest = true
	if service.has_last_key && service.last_key == key {
		service.ui_block_max_ns = max(service.ui_block_max_ns, i64(time.since(started)))
		sync.unlock(&service.mutex)
		return
	}
	if service.has_request {
		delete(service.request.path)
	}
	service.last_key = key
	service.has_last_key = true
	service.request = Request {
		path      = strings.clone(path),
		source    = source,
		at        = at,
		fps       = fps,
		out_w     = out_w,
		frame     = frame,
		direction = direction,
	}
	service.has_request = true
	service.ui_block_max_ns = max(service.ui_block_max_ns, i64(time.since(started)))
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
		mark_ready(service, entry)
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
	active := service.session.active
	sync.unlock(&service.mutex)
	info := media.Info{}
	if active && service.source.info != nil {
		// The worker owns the reader here, so refreshing the retention counters
		// is safe outside the mutex; they are published under it for stats().
		info = service.source.info(service.source.data)
	}
	sync.lock(&service.mutex)
	if active && service.session.active {
		service.session.retained = info.retained
		service.session.retention_failures = info.retention_failures
		service.session.ring_bytes = info.ring_bytes
		service.session.reader_seeks = info.reader_seeks
		service.session.decoded_frames = info.decoded_frames
		service.session.retain_serves = info.retain_serves
		service.session.retain_misses = info.retain_misses
		service.session.retain_miss_first_gop = info.retain_miss_first_gop
		service.session.retain_miss_gop_evicted = info.retain_miss_gop_evicted
		service.session.retain_miss_unknown_gop = info.retain_miss_unknown_gop
		service.session.retain_miss_gop_held = info.retain_miss_gop_held
		service.session.seek_ns = info.seek_ns
		service.session.read_ns = info.read_ns
		service.session.retain_copy_ns = info.retain_copy_ns
		service.session.retain_lock_ns = info.retain_lock_ns
		service.session.retain_serve_copy_ns = info.retain_serve_copy_ns
		service.session.retain_push_copy_ns = info.retain_push_copy_ns
		service.session.retain_gpu_ns = info.retain_gpu_ns
		service.session.retain_timing_resolved = info.retain_timing_resolved
		service.session.retain_timing_pending = info.retain_timing_pending
		service.session.retain_timing_dropped = info.retain_timing_dropped
		service.session.retain_timing_disjoint = info.retain_timing_disjoint
		service.session.blit_ns = info.blit_ns
	}
	if !service.ready && !service.has_request {
		service.has_last_key = false
		service.last_key = {}
	}
	service.completed += 1
	sync.unlock(&service.mutex)
}

take :: proc(service: ^Service) -> (frame: Frame, source: int, at: f64, ok: bool) {
	started := time.now()
	sync.lock(&service.mutex)
	frame, source, at, ok = take_locked(service, service.ready_key.source, false, false)
	service.ui_block_max_ns = max(service.ui_block_max_ns, i64(time.since(started)))
	sync.unlock(&service.mutex)
	return
}

take_source :: proc(service: ^Service, source: int) -> (frame: Frame, at: f64, ok: bool) {
	started := time.now()
	sync.lock(&service.mutex)
	frame, _, at, ok = take_locked(service, source, true, false)
	service.ui_block_max_ns = max(service.ui_block_max_ns, i64(time.since(started)))
	sync.unlock(&service.mutex)
	return
}

// The single overlay consumer replaces its pin atomically: a frame it is still
// drawing stays pinned until the replacement is ready, and no window exists
// where the texture it draws is evictable.
take_source_replace :: proc(service: ^Service, source: int) -> (frame: Frame, at: f64, ok: bool) {
	started := time.now()
	sync.lock(&service.mutex)
	frame_value, _, frame_at, taken := take_locked(service, source, true, true)
	service.ui_block_max_ns = max(service.ui_block_max_ns, i64(time.since(started)))
	sync.unlock(&service.mutex)
	if !taken {
		return {}, 0, false
	}
	return frame_value, frame_at, true
}

take_locked :: proc(service: ^Service, source: int, filter, replace: bool) -> (Frame, int, f64, bool) {
	if !service.ready || (service.has_pin && !replace) {
		return {}, 0, 0, false
	}
	target_source := source
	if !filter {
		target_source = service.ready_key.source
	}
	best := -1
	target_frame := 0
	target_w := 0
	if service.has_latest {
		target_frame = service.latest_frame
		target_w = service.latest_w
	}
	for &entry, index in service.cache {
		if entry.key.source != target_source {
			continue
		}
		if service.has_latest &&
		   entry.key.source == service.latest_source &&
		   entry.key.out_w != target_w {
			continue
		}
		if best < 0 || closer_frame(entry.key.frame, service.cache[best].key.frame, target_frame) {
			best = index
		}
	}
	// A resize must not hide a frame that is already ready for this source: fall
	// back to the ready entry when the width filter rejected everything.
	if best < 0 && service.ready_key.source == target_source {
		for &entry, index in service.cache {
			if entry.key == service.ready_key {
				best = index
				break
			}
		}
	}
	if best < 0 {
		return {}, 0, 0, false
	}
	entry := &service.cache[best]
	entry.used = service.clock
	service.clock += 1
	service.ready = false
	service.pinned = entry.key
	service.has_pin = true
	service.has_last_key = false
	service.last_key = {}
	at := entry.exact ? entry.at : frame_time(entry.key.frame, entry.fps)
	exact := service.has_latest &&
		entry.key.source == service.latest_source &&
		entry.key.frame == service.latest_frame &&
		entry.key.out_w == service.latest_w
	if exact {
		at = service.latest_at
	} else if service.has_latest && entry.key.source == service.latest_source &&
	   abs(entry.key.frame - service.latest_frame) > MISS_TOLERANCE_FRAMES {
		service.misses += 1
	}
	return entry.frame, entry.key.source, at, true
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
	started := time.now()
	sync.lock(&service.mutex)
	service.generation += 1
	stop_session_locked(service)
	entries := service.cache
	service.cache = nil
	release_cache_budget(service)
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
	service.has_latest = false
	sync.unlock(&service.mutex)
	release_entries(service, entries)
	drain_release(service)
	// The release of the detached textures is part of the UI-facing cost this
	// call reports, so it belongs in the measurement.
	sync.lock(&service.mutex)
	service.ui_block_max_ns = max(service.ui_block_max_ns, i64(time.since(started)))
	sync.unlock(&service.mutex)
}

stats :: proc(service: ^Service) -> Stats {
	sync.lock(&service.mutex)
	defer sync.unlock(&service.mutex)
	return {
		requests    = service.requests,
		restarts    = service.restarts,
		completed   = service.completed,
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
		reader_seeks       = service.session.reader_seeks,
		decoded_frames     = service.session.decoded_frames,
		retain_serves      = service.session.retain_serves,
		retain_misses      = service.session.retain_misses,
		retain_miss_first_gop   = service.session.retain_miss_first_gop,
		retain_miss_gop_evicted = service.session.retain_miss_gop_evicted,
		retain_miss_unknown_gop = service.session.retain_miss_unknown_gop,
		retain_miss_gop_held    = service.session.retain_miss_gop_held,
		seek_ns            = service.session.seek_ns,
		read_ns            = service.session.read_ns,
		retain_copy_ns     = service.session.retain_copy_ns,
		retain_lock_ns     = service.session.retain_lock_ns,
		retain_serve_copy_ns = service.session.retain_serve_copy_ns,
		retain_push_copy_ns  = service.session.retain_push_copy_ns,
		retain_gpu_ns        = service.session.retain_gpu_ns,
		retain_timing_resolved = service.session.retain_timing_resolved,
		retain_timing_pending  = service.session.retain_timing_pending,
		retain_timing_dropped  = service.session.retain_timing_dropped,
		retain_timing_disjoint = service.session.retain_timing_disjoint,
		blit_ns            = service.session.blit_ns,
		cache_entries      = len(service.cache),
		cache_bytes        = service.cache_bytes,
		cache_peak_bytes   = service.cache_peak_bytes,
		misses             = service.misses,
		ui_block_max_ms    = f64(service.ui_block_max_ns) / 1e6,
		budget_bytes       = frame_budget.shared_usage(budget_of(service), .Scrub),
		budget_limit       = frame_budget.shared_limit(budget_of(service)),
		budget_trims       = service.budget_trims,
		budget_denied      = service.budget_denied,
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
	entries := service.cache
	service.cache = nil
	release_cache_budget(service)
	sync.unlock(&service.mutex)
	release_entries(service, entries)
	drain_release(service)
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

source_gop_end :: proc(service: ^Service, at: i64) -> (end: i64, ok: bool) {
	if service.source.gop_end == nil {
		return 0, false
	}
	return service.source.gop_end(service.source.data, at)
}

source_retain_forward :: proc(
	service: ^Service,
	request: i64,
	budget: int,
	cancel: proc(userdata: rawptr) -> bool,
	cancel_userdata: rawptr,
) {
	if service.source.retain_forward == nil {
		return
	}
	service.source.retain_forward(
		service.source.data,
		request,
		budget,
		cancel,
		cancel_userdata,
	)
}

source_gop_prev :: proc(service: ^Service, at: i64) -> (start, end: i64, ok: bool) {
	if service.source.gop_prev == nil {
		return 0, 0, false
	}
	return service.source.gop_prev(service.source.data, at)
}

source_retain_backward :: proc(
	service: ^Service,
	span_start, span_end: i64,
	budget: int,
	cancel: proc(userdata: rawptr) -> bool,
	cancel_userdata: rawptr,
) {
	if service.source.retain_backward == nil {
		return
	}
	service.source.retain_backward(
		service.source.data,
		span_start,
		span_end,
		budget,
		cancel,
		cancel_userdata,
	)
}

// The idle prefetch's cancellation check: a newer request, a closing session or
// an invalidated source stops it before the next frame decode.
scrub_prefetch_cancel :: proc(userdata: rawptr) -> bool {
	service := cast(^Service)userdata
	sync.lock(&service.mutex)
	defer sync.unlock(&service.mutex)
	return service.has_request || service.close_pending || service.session.killed
}

// After delivery and the texture prefetch, fill the retention window forward
// inside the request's GOP. It neither blits nor seeks, so it cannot reopen the
// decoder, and the pure policy decides how many frames are worth reading. Only
// a forward request does it; a backward or undirected one does none.
idle_retain_forward :: proc(service: ^Service, req: Request, rate: f64) {
	if service.source.retain_forward == nil || service.source.gop_end == nil || rate <= 0 {
		return
	}
	if req.direction != .Forward {
		return
	}
	request_ts := i64(req.at * 1e7 + 0.5)
	end_ts, has_end := source_gop_end(service, request_ts)
	gop_end := int(math.round(f64(end_ts) / 1e7 * rate))
	sync.lock(&service.mutex)
	superseded := service.has_request
	sync.unlock(&service.mutex)
	frames := idle_forward_frames(
		req.frame,
		gop_end,
		has_end,
		false,
		superseded,
		PREFETCH_FRAMES,
		PREFETCH_FRAMES,
	)
	if frames <= 0 {
		return
	}
	source_retain_forward(service, request_ts, frames, scrub_prefetch_cancel, service)
}

// After delivery and the texture prefetch, fill the retention window backward
// into the previous GOP. The request must be near that GOP's end, the idle
// streak must reach its threshold, and the window must report free prefetch
// frames; the pure policy decides the rest. Only a backward request does it; a
// forward or undirected one does none.
idle_retain_backward :: proc(service: ^Service, req: Request, rate: f64) {
	if service.source.retain_backward == nil || service.source.gop_prev == nil || rate <= 0 {
		return
	}
	if req.direction != .Backward {
		return
	}
	request_ts := i64(req.at * 1e7 + 0.5)
	start_ts, end_ts, has_span := source_gop_prev(service, request_ts)
	start_frame := int(math.round(f64(start_ts) / 1e7 * rate))
	end_frame := int(math.round(f64(end_ts) / 1e7 * rate))
	sync.lock(&service.mutex)
	superseded := service.has_request
	// The quiet streak counts consecutive backward idle opportunities at which
	// no newer request was pending. A pending request resets it. Readiness uses
	// the streak before this opportunity, so the default threshold 1 keeps the
	// first one from starting lookback; a quiet opportunity extends it.
	if superseded {
		service.quiet_streak = 0
	}
	streak := service.quiet_streak
	if !superseded {
		service.quiet_streak += 1
	}
	sync.unlock(&service.mutex)
	if superseded || !lookback_ready(streak, service.lookback_idle) {
		return
	}
	// Speculative work needs capacity info: a nil port or a zero report is
	// denied, so the lookback can never displace the serve head.
	free_frames := 0
	capacity_port := service.source.prefetch_free
	if capacity_port != nil {
		free_frames = capacity_port(service.source.data)
	}
	budget := lookback_budget(free_frames, service.lookback_frames)
	if budget <= 0 {
		return
	}
	frames := idle_backward_frames(
		req.frame,
		start_frame,
		end_frame,
		has_span,
		has_span,
		end_frame - start_frame,
		false,
		service.lookback_frames,
		budget,
	)
	if frames <= 0 {
		return
	}
	source_retain_backward(service, start_ts, end_ts, frames, scrub_prefetch_cancel, service)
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
					mark_ready(service, entry)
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

		cache_store(
			service,
			req,
			label,
			Frame{pixels = pixels, width = width, height = height},
			generation,
			.Exact,
		)
		drain_release(service)

		if label >= req.frame {
			prefetched += 1
			if req.direction != .Forward || prefetched > prefetch_limit {
				idle_retain_forward(service, req, rate)
				idle_retain_backward(service, req, rate)
				return .Done
			}
		}
	}
	idle_retain_forward(service, req, rate)
	idle_retain_backward(service, req, rate)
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
		cache_store(
			service,
			req,
			label,
			Frame{pixels = pixels, width = width, height = height},
			generation,
			.At_Or_After,
			&delivered,
		)
		drain_release(service)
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
	prefetched := 0
	delivered := false
	target := (f64(req.frame) + 0.5) / rate
	prefetch_limit := PREFETCH_FRAMES
	for _ in 0 ..< 8 + prefetch_limit {
		sync.lock(&service.mutex)
		superseded := service.has_request
		killed := service.session.killed
		generation := service.generation
		width := service.session.width
		height := service.session.height
		hardware := service.session.hardware
		sync.unlock(&service.mutex)
		if superseded {
			if !delivered {
				mark_cached_ready(service, req, last)
			}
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
				if delivered {
					return .Done
				}
				close_session(service)
				return .Restart
			}
			if delivered {
				return .Done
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
			if delivered {
				return .Done
			}
			close_session(service)
			return .Restart
		}
		label := int(math.round(f64(pts) / 1e7 * rate))
		if label <= last {
			release_frame(service, Frame{texture = texture, key = key, width = width, height = height})
			if !delivered {
				mark_cached_ready(service, req, last)
			}
			return .Done
		}
		last = label

		frame := Frame{texture = texture, key = key, width = width, height = height}
		cache_store(service, req, label, frame, generation, .At_Or_After, &delivered)
		drain_release(service)
		if delivered {
			prefetched += 1
			if req.direction != .Forward || prefetched > prefetch_limit {
				idle_retain_forward(service, req, rate)
				idle_retain_backward(service, req, rate)
				return .Done
			}
		}
		target = (f64(label + 1) + 0.5) / rate
	}
	idle_retain_forward(service, req, rate)
	idle_retain_backward(service, req, rate)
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

// Texture destruction is not safe under the service mutex: queue it and let the
// caller drain the queue after unlocking. CPU pixels are plain heap frees.
// The caller holds service.mutex; the queue is only touched under it.
release_frame_locked :: proc(service: ^Service, frame: Frame) {
	if frame.texture != nil && service.hooks.texture_destroy != nil {
		append(&service.release_queue, frame)
		service.queued_bytes += frame_bytes(frame)
		service.cache_peak_bytes = max(
			service.cache_peak_bytes,
			service.cache_bytes + service.queued_bytes,
		)
		return
	}
	release_frame(service, frame)
}

// Pops frames under the mutex in batches, then destroys them outside the lock.
// Two drainers can never take the same frame, and the UI thread only contends
// with one short critical section per batch.
drain_release :: proc(service: ^Service) {
	batch: [16]Frame
	for {
		sync.lock(&service.mutex)
		count := min(len(service.release_queue), len(batch))
		if count == 0 {
			sync.unlock(&service.mutex)
			return
		}
		for index in 0 ..< count {
			batch[index] = pop(&service.release_queue)
			service.queued_bytes -= frame_bytes(batch[index])
		}
		sync.unlock(&service.mutex)
		for index in 0 ..< count {
			release_frame(service, batch[index])
			if batch[index].reserved > 0 {
				class := batch[index].prefetch ? frame_budget.Priority.Prefetch : .Scrub
				frame_budget.shared_release(budget_of(service), class, batch[index].reserved)
			}
		}
	}
}

mark_cached_ready :: proc(service: ^Service, req: Request, label: int) {
	if label < 0 {
		return
	}
	sync.lock(&service.mutex)
	if entry := cache_find(service, req.source, label, req.out_w); entry != nil {
		mark_ready(service, entry)
	}
	sync.unlock(&service.mutex)
}

mark_ready :: proc(service: ^Service, entry: ^Entry) {
	service.ready_key = entry.key
	service.ready = true
	sync.cond_signal(&service.ready_cond)
}

// Mid-frame so `preview_policy.frame_index` maps it back to `frame` despite truncation.
frame_time :: proc(frame: int, fps: f64) -> f64 {
	return (f64(frame) + 0.5) / preview_policy.rate(fps)
}

// The time a cached frame describes: the exact request time when the frame is
// the one that request asked for, otherwise the frame's own mid-frame time at
// the producing rate.
entry_time :: proc(req: Request, frame: int) -> f64 {
	if frame == req.frame {
		return req.at
	}
	return frame_time(frame, req.fps)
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

cache_add :: proc(service: ^Service, req: Request, frame: int, value: Frame) -> bool {
	key := key_of(req.source, frame, req.out_w)
	at := entry_time(req, frame)
	exact := frame == req.frame
	for &entry in service.cache {
		if entry.key == key {
			release_frame_locked(service, value)
			entry.used = service.clock
			entry.at = at
			entry.fps = req.fps
			entry.exact = exact
			service.clock += 1
			return true
		}
	}
	bytes := frame_bytes(value)
	class := frame_budget.Priority.Scrub
	if frame > req.frame {
		class = .Prefetch
	}
	for {
		if frame_budget.shared_reserve(budget_of(service), class, bytes).admitted {
			break
		}
		if class == .Prefetch {
			// Best effort: recycle an older prefetch entry, never the frame the
			// user asked for, and drop this one if none is left.
			freed, ok := cache_evict_one(service, key, only_prefetch = true)
			if !ok || freed == 0 {
				return false
			}
			service.budget_trims += 1
			continue
		}
		freed, ok := cache_evict_one(service, key)
		if !ok {
			return false
		}
		if freed == 0 {
			// The victim is queued for the UI thread; only drain_release can
			// return its bytes. The caller drains and retries.
			return false
		}
		service.budget_trims += 1
	}
	cached := value
	cached.reserved = bytes
	cached.prefetch = class == .Prefetch
	if cached.prefetch {
		service.prefetch_bytes += bytes
	}
	append(&service.cache, Entry{
		key = key,
		frame = cached,
		used = service.clock,
		at = at,
		fps = req.fps,
		exact = exact,
	})
	service.cache_bytes += bytes
	service.clock += 1
	service.cache_peak_bytes = max(service.cache_peak_bytes, service.cache_bytes + service.queued_bytes)
	for len(service.cache) > CACHE_LIMIT || service.cache_bytes > CACHE_BYTES {
		if _, ok := cache_evict_one(service, key); !ok {
			break
		}
	}
	return true
}

Store_Ready :: enum {
	Exact,
	At_Or_After,
}

// Stores one decoded frame, draining the release queue and retrying once when a
// queued victim has to be destroyed first. A second denial is reported.
cache_store :: proc(
	service: ^Service,
	req: Request,
	label: int,
	frame: Frame,
	generation: u64,
	ready: Store_Ready,
	delivered: ^bool = nil,
) {
	sync.lock(&service.mutex)
	service.reads += 1
	if generation != service.generation || service.session.killed {
		release_frame_locked(service, frame)
		sync.unlock(&service.mutex)
		drain_release(service)
		return
	}
	admitted := cache_add(service, req, label, frame)
	if admitted {
		cache_store_finish(service, req, label, ready, delivered)
	}
	sync.unlock(&service.mutex)
	drain_release(service)
	if admitted {
		return
	}
	sync.lock(&service.mutex)
	if generation == service.generation && !service.session.killed &&
	   cache_add(service, req, label, frame) {
		cache_store_finish(service, req, label, ready, delivered)
	} else {
		release_frame_locked(service, frame)
		service.budget_denied += 1
	}
	sync.unlock(&service.mutex)
	drain_release(service)
}

cache_store_finish :: proc(
	service: ^Service,
	req: Request,
	label: int,
	ready: Store_Ready,
	delivered: ^bool,
) {
	service.session.next_frame = label + 1
	if delivered != nil && delivered^ {
		return
	}
	ready_now := ready == .Exact ? label == req.frame : label >= req.frame
	if !ready_now {
		return
	}
	if entry := cache_find(service, req.source, label, req.out_w); entry != nil {
		mark_ready(service, entry)
		if delivered != nil {
			delivered^ = true
		}
	}
}

frame_bytes :: proc(frame: Frame) -> int {
	if frame.texture != nil {
		if frame.width <= 0 || frame.height <= 0 {
			return 0
		}
		pixels := frame.width
		if pixels > max(int) / frame.height {
			return max(int)
		}
		pixels *= frame.height
		if pixels > max(int) / size_of(u32) {
			return max(int)
		}
		return pixels * size_of(u32)
	}
	return len(frame.pixels) * size_of(u32)
}

cache_evict_one :: proc(service: ^Service, keep: Key, only_prefetch := false) -> (freed: int, ok: bool) {
	count := min(len(service.cache), CACHE_LIMIT + 1)
	used: [CACHE_LIMIT + 1]u64
	pinned: [CACHE_LIMIT + 1]bool
	for entry, index in service.cache[:count] {
		used[index] = entry.used
		pinned[index] =
			entry.key == keep ||
			(only_prefetch && !entry.frame.prefetch) ||
			(service.has_pin && entry.key == service.pinned) ||
			(service.ready && entry.key == service.ready_key)
	}
	oldest := cache_victim(used[:count], pinned[:count])
	if oldest < 0 {
		return 0, false
	}
	bytes := frame_bytes(service.cache[oldest].frame)
	service.cache_bytes -= bytes
	frame := service.cache[oldest].frame
	if frame.prefetch {
		service.prefetch_bytes = max(service.prefetch_bytes - bytes, 0)
	}
	queued := frame.texture != nil && service.hooks.texture_destroy != nil
	release_frame_locked(service, frame)
	if queued {
		// The bytes stay reserved until drain_release destroys the texture.
		ordered_remove(&service.cache, oldest)
		return 0, true
	}
	class := frame.prefetch ? frame_budget.Priority.Prefetch : .Scrub
	frame_budget.shared_release(budget_of(service), class, bytes)
	ordered_remove(&service.cache, oldest)
	return bytes, true
}

release_entries :: proc(service: ^Service, entries: [dynamic]Entry) {
	for &entry in entries {
		release_frame(service, entry.frame)
	}
	delete(entries)
}

clear_cache :: proc(service: ^Service) {
	entries := service.cache
	service.cache = nil
	release_cache_budget(service)
	release_entries(service, entries)
	drain_release(service)
}
