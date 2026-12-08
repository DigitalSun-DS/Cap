package playback_engine

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"

import "../frame_budget"
import "../media"
import "../model"
import "../player_state"
import "../preview_policy"

SUITE_PATH :: "src/playback_engine"

SLOTS :: player_state.SLOTS
STAT_SAMPLE_CAP :: 8192
NO_SEEK_TARGET :: f64(-1e30)

Hooks :: struct {
	thread_init:     proc() -> (bool, string),
	thread_shutdown: proc(),
	// A preview frame texture on the decoder's GPU device, and its key for the
	// renderer. nil when the platform has no GPU preview path.
	texture_create:  proc(width, height: int) -> rawptr,
	texture_destroy: proc(texture: rawptr, key: u64),
}

Reader_Info :: media.Info
Reader :: media.Source

reader_close :: proc(reader: ^Reader) {
	media.close_source(reader)
	reader^ = {}
}

Slot :: struct {
	argb:  [dynamic]u32,
	pts:   f64,
	dur:   f64,
	seq:   u64,
	w:     int,
	h:     int,
	texture:       rawptr,
	texture_key:   u64,
	texture_w:     int,
	texture_h:     int,
	texture_valid: bool,
	texture_reserved: int,
}

Stats :: struct {
	frames:    u64,
	drops:     u64,
	seeks:     u64,
	resizes:   int,
	late:      u64,
	queue_max: int,
	decode:    [4]f64,
	interval:  [4]f64,
	lag:       [4]f64,
}

Pump_Result :: enum {
	Idle,
	Opened,
	Seeked,
	Queued,
	Skipped,
	Failed,
	Switched,
}

Engine :: struct {
	mutex:      sync.Mutex,
	cond:       sync.Cond,
	stage_cond: sync.Cond,

	config:        model.Playback_Config,
	stage_enabled: bool,
	hooks:         Hooks,

	worker_thread: ^thread.Thread,
	stage_thread:  ^thread.Thread,
	running:       b32,
	stop:          b32,
	stage_stop:    b32,

	generation:           u64,
	request_open:         bool,
	request_path:         string,
	request_seek:         bool,
	request_switch:       bool,
	request_switch_path:  string,
	request_switch_width: int,
	request_target:       f64,
	request_speed:        f64,

	playing:        bool,
	paused_target:  f64,
	clock:          f64,
	smooth_pts:     f64,
	smooth_tick:    f64,
	smooth_valid:   bool,
	frame_duration: f64,
	seek_pending:   bool,
	source_error:   bool,
	source_eof:     bool,

	source_path: string,
	target_path: string,
	source_open: bool,
	opening:     bool,
	out_w:       int,
	out_h:       int,
	requested_w: int,
	fps:         f64,
	reader:      Reader,

	slots: [SLOTS]Slot,
	queue: player_state.Queue,
	texture_next_key: u64,

	presented_pts:   f64,
	presented_valid: bool,
	presented_stale: bool,
	present_seq:     u64,
	last_present:    f64,
	has_present:     bool,

	stat_frames:    u64,
	stat_drops:     u64,
	stat_seeks:     u64,
	stat_resizes:   int,
	stat_late:      u64,
	stats_active:   bool,
	read_failures:  int,
	seek_target:    f64,
	stat_decode:    [dynamic]f64,
	stat_interval:  [dynamic]f64,
	stat_lag:       [dynamic]f64,
	stat_queue_max: int,

	budget:       ^frame_budget.Shared,
	local_budget: frame_budget.Shared,

	staged_reader: Reader,
	staged_owned:  bool,
	staged_path:   string,
	staged_target: f64,
	staged_out_w:  int,
	staged_out_h:  int,
	staged_fps:    f64,
	staged_argb:   [dynamic]u32,
	staged_pts:    f64,
	staged_dur:    f64,
	staged_ready:  bool,

	stage_cancel:         bool,
	stage_request:        bool,
	stage_request_path:   string,
	stage_request_target: f64,
	stage_request_width:  int,
}

init :: proc(
	engine: ^Engine,
	config: model.Playback_Config,
	stage: bool,
	active: Reader,
	staged: Reader,
	hooks: Hooks,
	budget: ^frame_budget.Shared = nil,
) {
	engine.config = config
	engine.stage_enabled = stage
	engine.hooks = hooks
	engine.reader = active
	engine.staged_reader = staged
	engine.queue = player_state.init()
	engine.fps = 60
	if budget != nil {
		engine.budget = budget
	} else {
		engine.local_budget = frame_budget.shared_init_default()
	}
	reserve(&engine.stat_decode, 8192)
	reserve(&engine.stat_interval, 8192)
	reserve(&engine.stat_lag, 8192)
}

// A nil budget means the engine's own ledger. Never store &local_budget in
// engine.budget: a copied Engine would then point at the old copy.
budget_of :: proc(engine: ^Engine) -> ^frame_budget.Shared {
	if engine.budget != nil {
		return engine.budget
	}
	return &engine.local_budget
}

// ---------------------------------------------------------------------------
// Threads

worker_entry :: proc(t: ^thread.Thread) {
	engine := cast(^Engine)t.data
	if engine == nil {
		return
	}
	hook_ok := true
	if engine.hooks.thread_init != nil {
		ok, err := engine.hooks.thread_init()
		if !ok {
			fmt.eprintln("playback_engine: worker thread init failed:", err)
			delete(err)
			hook_ok = false
		}
	}
	defer if hook_ok && engine.hooks.thread_shutdown != nil {
		engine.hooks.thread_shutdown()
	}
	for !bool(sync.atomic_load(&engine.stop)) {
		_ = pump(engine, true)
	}
	// thread_shutdown may release MF/D3D, so the reader must be closed on this
	// thread before that hook runs.
	reader_close(&engine.reader)
}

stage_entry :: proc(t: ^thread.Thread) {
	engine := cast(^Engine)t.data
	if engine == nil {
		return
	}
	hook_ok := true
	if engine.hooks.thread_init != nil {
		ok, err := engine.hooks.thread_init()
		if !ok {
			fmt.eprintln("playback_engine: stage thread init failed:", err)
			delete(err)
			hook_ok = false
		}
	}
	defer if hook_ok && engine.hooks.thread_shutdown != nil {
		engine.hooks.thread_shutdown()
	}
	for !bool(sync.atomic_load(&engine.stage_stop)) {
		_ = stage_pump(engine, true)
	}
	if engine.staged_owned {
		reader_close(&engine.staged_reader)
		engine.staged_owned = false
	}
}

ensure_workers :: proc(engine: ^Engine) {
	if bool(sync.atomic_load(&engine.running)) {
		return
	}
	worker := thread.create(worker_entry)
	if worker == nil {
		sync.lock(&engine.mutex)
		engine.source_error = true
		sync.unlock(&engine.mutex)
		return
	}
	worker.data = rawptr(engine)
	thread.start(worker)
	engine.worker_thread = worker
	if engine.stage_enabled {
		stage := thread.create(stage_entry)
		if stage == nil {
			engine.stage_enabled = false
		} else {
			stage.data = rawptr(engine)
			thread.start(stage)
			engine.stage_thread = stage
		}
	}
	sync.atomic_store(&engine.running, true)
}

start :: proc(engine: ^Engine) {
	ensure_workers(engine)
}

shutdown :: proc(engine: ^Engine) {
	if bool(sync.atomic_load(&engine.running)) {
		sync.atomic_store(&engine.stop, true)
		sync.lock(&engine.mutex)
		sync.cond_broadcast(&engine.cond)
		sync.unlock(&engine.mutex)
		if engine.worker_thread != nil {
			thread.join(engine.worker_thread)
			thread.destroy(engine.worker_thread)
			engine.worker_thread = nil
		}
		// The stage thread owns the parked reader a finishing switch leaves in
		// staged_reader, so it must still be alive when the worker is joined.
		sync.atomic_store(&engine.stage_stop, true)
		sync.lock(&engine.mutex)
		sync.cond_broadcast(&engine.stage_cond)
		sync.unlock(&engine.mutex)
		if engine.stage_thread != nil {
			thread.join(engine.stage_thread)
			thread.destroy(engine.stage_thread)
			engine.stage_thread = nil
		}
		sync.atomic_store(&engine.running, false)
	}
	reader_close(&engine.reader)
	reader_close(&engine.staged_reader)
	for index in 0 ..< SLOTS {
		if engine.slots[index].texture != nil && engine.hooks.texture_destroy != nil {
			engine.hooks.texture_destroy(
				engine.slots[index].texture,
				engine.slots[index].texture_key,
			)
		}
		if engine.slots[index].texture_reserved > 0 {
			frame_budget.shared_release(budget_of(engine), .Program, engine.slots[index].texture_reserved)
			engine.slots[index].texture_reserved = 0
		}
		delete(engine.slots[index].argb)
	}
	free_owned(engine)
	delete(engine.staged_argb)
	delete(engine.stat_decode)
	delete(engine.stat_interval)
	delete(engine.stat_lag)
	engine^ = {}
	engine.queue = player_state.init()
}

free_owned :: proc(engine: ^Engine) {
	if engine.request_path != "" {
		delete(engine.request_path)
	}
	if engine.request_switch_path != "" {
		delete(engine.request_switch_path)
	}
	if engine.source_path != "" {
		delete(engine.source_path)
	}
	if engine.target_path != "" {
		delete(engine.target_path)
	}
	if engine.staged_path != "" {
		delete(engine.staged_path)
	}
	if engine.stage_request_path != "" {
		delete(engine.stage_request_path)
	}
}

// ---------------------------------------------------------------------------
// Control surface

clear_locked :: proc(engine: ^Engine) {
	player_state.clear_queued(&engine.queue)
}

release_presenting_locked :: proc(engine: ^Engine) {
	player_state.release_presenting(&engine.queue)
}

request_open_locked :: proc(engine: ^Engine, path: string, target: f64, speed: f64, drop_presented := true) {
	if engine.request_path != "" {
		delete(engine.request_path)
	}
	if engine.target_path != "" {
		delete(engine.target_path)
		engine.target_path = ""
	}
	engine.target_path = strings.clone(path)
	engine.request_path = strings.clone(path)
	engine.request_open = true
	engine.request_seek = false
	engine.request_switch = false
	if engine.request_switch_path != "" {
		delete(engine.request_switch_path)
		engine.request_switch_path = ""
	}
	engine.request_target = target
	engine.request_speed = speed
	engine.generation += 1
	engine.seek_pending = true
	engine.source_open = false
	engine.source_eof = false
	engine.opening = false
	if drop_presented {
		engine.presented_valid = false
		release_presenting_locked(engine)
	}
	engine.presented_stale = true
	clear_locked(engine)
}

request_seek_locked :: proc(engine: ^Engine, target: f64) {
	engine.request_seek = true
	engine.request_target = target
	engine.generation += 1
	engine.seek_pending = true
	engine.source_eof = false
	engine.presented_stale = true
	engine.stat_seeks += 1
	clear_locked(engine)
}

play :: proc(engine: ^Engine, path: string, source_time: f64, speed: f64, out_w: int) {
	sync.lock(&engine.mutex)
	engine.playing = true
	engine.source_error = false
	engine.paused_target = source_time
	engine.clock = source_time
	engine.smooth_valid = false
	path_changed := engine.target_path != path
	resized := out_w > 0 && engine.requested_w > 0 && out_w != engine.requested_w
	if path_changed || resized {
		request_open_locked(engine, path, source_time, speed)
		engine.out_w = out_w
		engine.requested_w = out_w
	} else if !engine.source_open {
		engine.request_target = source_time
		engine.request_speed = speed
		if engine.opening {
			engine.request_seek = true
			engine.seek_pending = true
		} else if !engine.request_open {
			request_open_locked(engine, path, source_time, speed)
			engine.out_w = out_w
			engine.requested_w = out_w
		}
	} else {
		request_seek_locked(engine, source_time)
	}
	sync.cond_broadcast(&engine.cond)
	sync.unlock(&engine.mutex)
	stage_cancel(engine)
}

live_readers :: proc(engine: ^Engine) -> int {
	sync.lock(&engine.mutex)
	defer sync.unlock(&engine.mutex)
	count := 0
	if engine.source_open {
		count += 1
	}
	if engine.staged_ready {
		count += 1
	}
	return count
}

clear :: proc(engine: ^Engine) {
	sync.lock(&engine.mutex)
	engine.playing = false
	engine.source_open = false
	engine.source_eof = false
	engine.opening = false
	engine.presented_valid = false
	engine.presented_stale = true
	engine.generation += 1
	release_presenting_locked(engine)
	clear_locked(engine)
	if engine.request_path != "" {
		delete(engine.request_path)
		engine.request_path = ""
	}
	if engine.target_path != "" {
		delete(engine.target_path)
		engine.target_path = ""
	}
	engine.request_open = false
	engine.request_seek = false
	engine.request_switch = false
	if engine.request_switch_path != "" {
		delete(engine.request_switch_path)
		engine.request_switch_path = ""
	}
	sync.cond_broadcast(&engine.cond)
	sync.unlock(&engine.mutex)
	stage_cancel(engine)
}

pause :: proc(engine: ^Engine) {
	sync.lock(&engine.mutex)
	engine.playing = false
	engine.paused_target = engine.presented_stale ? engine.request_target : engine.presented_pts
	engine.seek_pending = false
	engine.smooth_valid = false
	engine.generation += 1
	clear_locked(engine)
	sync.cond_broadcast(&engine.cond)
	sync.unlock(&engine.mutex)
	stage_cancel(engine)
}

show :: proc(engine: ^Engine, path: string, source_time: f64, out_w: int) {
	sync.lock(&engine.mutex)
	engine.playing = false
	engine.source_error = false
	engine.paused_target = source_time
	engine.clock = source_time
	engine.smooth_valid = false
	path_changed := engine.target_path != path
	resized := out_w > 0 && engine.requested_w > 0 && out_w != engine.requested_w
	if path_changed || resized {
		request_open_locked(engine, path, source_time, 1, path_changed)
		engine.out_w = out_w
		engine.requested_w = out_w
	} else if !engine.source_open {
		engine.request_target = source_time
		if engine.opening {
			engine.request_seek = true
			engine.seek_pending = true
		} else if !engine.request_open {
			request_open_locked(engine, path, source_time, 1)
			engine.out_w = out_w
			engine.requested_w = out_w
		}
	} else if present_queued_locked(engine, source_time) {
		// A held frame step walks the prefetch instead of seeking per repeat.
	} else if engine.presented_stale ||
	   !engine.presented_valid ||
	   !model.frame_contains(engine.presented_pts, engine.frame_duration, source_time) {
		if engine.presented_valid && source_time < engine.presented_pts {
			// Land a rewind a few frames behind the target so the next repeats
			// walk the decoded window instead of seeking once per frame.
			frame := max(engine.frame_duration, 1 / max(engine.fps, f64(1)))
			// Read-ahead is SLOTS - 1; leave room for one straddling frame so
			// the target itself still lands in the decoded window.
			rewind := max(source_time - f64(SLOTS - 3) * frame, 0)
			if !engine.seek_pending || engine.request_target > rewind {
				request_seek_locked(engine, rewind)
			}
		} else {
			request_seek_locked(engine, source_time)
		}
	}
	sync.cond_broadcast(&engine.cond)
	sync.unlock(&engine.mutex)
	stage_cancel(engine)
}

// Re-opens the current source at a new preview width when the drawn pane
// changed enough to matter. Position and speed carry over, so a window resize
// cannot leave the preview upscaling an old decode.
resize_width :: proc(engine: ^Engine, out_w: int, force := false) -> bool {
	sync.lock(&engine.mutex)
	defer sync.unlock(&engine.mutex)
	if out_w <= 0 || engine.target_path == "" || engine.request_switch {
		return false
	}
	if force {
		if out_w == engine.requested_w {
			return false
		}
	} else if !preview_policy.width_step(engine.requested_w, out_w, 8) {
		return false
	}
	path := strings.clone(engine.target_path)
	defer delete(path)
	engine.requested_w = out_w
	engine.stat_resizes += 1
	speed := engine.request_speed > 0 ? engine.request_speed : 1
	request_open_locked(engine, path, engine.clock, speed, false)
	sync.cond_broadcast(&engine.cond)
	return true
}

// ---------------------------------------------------------------------------
// Selection

select :: proc(engine: ^Engine, now: f64) -> bool {
	sync.lock(&engine.mutex)
	defer sync.unlock(&engine.mutex)
	return select_locked(engine, now)
}

select_locked :: proc(engine: ^Engine, now: f64) -> bool {
	if engine.queue.len == 0 {
		return false
	}
	if !engine.playing && engine.seek_pending {
		if _, found := queue_find_locked(engine, engine.clock); !found {
			// Wait for the seek to decode the frame covering the clock instead
			// of presenting a neighbour and discarding the rewind window.
			return false
		}
	}
	pts: [SLOTS]f64
	durations: [SLOTS]f64
	for index in 0 ..< engine.queue.len {
		slot_index := engine.queue.order[(engine.queue.head + index) % SLOTS]
		slot := &engine.slots[slot_index]
		pts[index] = slot.pts
		if !engine.playing {
			durations[index] = slot.dur > 0 ? slot.dur : 1 / max(engine.fps, f64(1))
		}
	}
	selection := model.playback_select(
		pts[:engine.queue.len],
		engine.clock,
		engine.playing,
		engine.frame_duration,
		{
			pts = engine.presented_pts,
			duration = engine.frame_duration,
			valid = engine.presented_valid && !engine.presented_stale,
		},
		engine.config,
		!engine.playing ? durations[:engine.queue.len] : nil,
	)
	index: int
	drained: int
	applied: bool
	if !engine.playing && selection.chosen >= 0 {
		index, applied = player_state.take_at(&engine.queue, selection.dropped + selection.chosen)
		if applied {
			player_state.release_presenting(&engine.queue)
			engine.queue.presenting = index
		}
	} else {
		index, drained, applied = player_state.apply_selection(
			&engine.queue,
			selection.dropped,
			selection.chosen,
		)
	}
	engine.stat_drops += u64(drained)
	if !applied {
		if !engine.playing && engine.presented_valid && !engine.presented_stale &&
		   model.frame_contains(engine.presented_pts, engine.frame_duration, engine.clock) {
			engine.seek_pending = false
		}
		return false
	}
	slot := &engine.slots[index]
	engine.present_seq += 1
	slot.seq = engine.present_seq
	engine.presented_pts = slot.pts
	engine.presented_valid = true
	engine.presented_stale = false
	engine.seek_pending = false
	engine.frame_duration = slot.dur > 0 ? slot.dur : 1 / max(engine.fps, f64(1))
	engine.stat_frames += 1

	if engine.has_present && engine.stats_active {
		stat_append(&engine.stat_interval, (now - engine.last_present) * 1000)
	}
	engine.last_present = now
	engine.has_present = true
	lag := (engine.clock - slot.pts) * 1000
	if engine.stats_active {
		stat_append(&engine.stat_lag, lag)
	}
	if lag > engine.config.late_seconds * 1000 {
		engine.stat_late += 1
	}
	sync.cond_broadcast(&engine.cond)
	return true
}

queue_find_locked :: proc(engine: ^Engine, at: f64) -> (index: int, found: bool) {
	fps := max(engine.fps, f64(1))
	for entry in 0 ..< engine.queue.len {
		slot := &engine.slots[engine.queue.order[(engine.queue.head + entry) % SLOTS]]
		duration := slot.dur > 0 ? slot.dur : 1 / fps
		if model.frame_contains(slot.pts, duration, at) {
			return entry, true
		}
	}
	return -1, false
}

// Presents the queued frame covering `at`. A forward step keeps the frames
// after it and a rewind keeps the ones before it too, so a held frame step
// consumes the decoded window instead of seeking once per repeat.
present_queued_locked :: proc(engine: ^Engine, at: f64) -> bool {
	index, found := queue_find_locked(engine, at)
	if !found {
		return false
	}
	slot := &engine.slots[engine.queue.order[(engine.queue.head + index) % SLOTS]]
	duration := slot.dur > 0 ? slot.dur : 1 / max(engine.fps, f64(1))
	presented: int
	drained: int
	applied: bool
	if engine.presented_valid && at < engine.presented_pts {
		// Rewind: keep the frames behind the target for the next steps.
		presented, applied = player_state.take_at(&engine.queue, index)
		if applied {
			player_state.release_presenting(&engine.queue)
			engine.queue.presenting = presented
		}
	} else {
		presented, drained, applied = player_state.apply_selection(&engine.queue, index, 0)
	}
	if !applied {
		return false
	}
	engine.stat_drops += u64(drained)
	engine.present_seq += 1
	chosen := &engine.slots[presented]
	chosen.seq = engine.present_seq
	engine.presented_pts = chosen.pts
	engine.presented_valid = true
	engine.presented_stale = false
	engine.seek_pending = false
	engine.frame_duration = duration
	engine.stat_frames += 1
	return true
}

update :: proc(engine: ^Engine, now: f64, path: string, target: f64, speed: f64, reset_clock: bool) -> bool {
	sync.lock(&engine.mutex)
	defer sync.unlock(&engine.mutex)

	selected := false
	if engine.playing {
		if reset_clock || !engine.smooth_valid || engine.target_path != path {
			engine.smooth_pts = target
			engine.smooth_tick = now
			engine.smooth_valid = true
		} else {
			delta := now - engine.smooth_tick
			engine.smooth_tick = now
			smooth := model.Playback_Clock{pts = engine.smooth_pts, valid = true}
			model.playback_clock_step(&smooth, delta, target, speed, engine.config)
			engine.smooth_pts = smooth.pts
		}
		follow_locked(engine, path, target, speed)
		engine.clock = engine.smooth_pts
		selected = select_locked(engine, now)
	} else {
		engine.smooth_valid = false
		engine.clock = engine.paused_target
		selected = select_locked(engine, now)
	}
	return selected
}

follow_locked :: proc(engine: ^Engine, path: string, target: f64, speed: f64) {
	if engine.request_switch {
		return
	}
	if !engine.source_open || engine.source_path != path {
		if !engine.source_open && (engine.opening || engine.request_open) {
			return
		}
		request_open_locked(engine, path, target, speed)
		sync.cond_broadcast(&engine.cond)
		return
	}
	engine.paused_target = target
	if speed != engine.request_speed {
		engine.request_speed = speed
	}
	newest := f64(-1e30)
	if engine.presented_valid && !engine.presented_stale {
		newest = engine.presented_pts
	}
	if engine.queue.len > 0 {
		last, _ := player_state.newest(&engine.queue)
		newest = max(newest, engine.slots[last].pts)
	}
	if newest > -1e29 {
		late := model.playback_is_late(target, newest, 0, engine.config)
		rewind := engine.presented_valid && !engine.presented_stale &&
			model.playback_is_rewind(target, engine.presented_pts, engine.config)
		if late || rewind {
			request_seek_locked(engine, target)
			sync.cond_broadcast(&engine.cond)
		}
	}
}

presented :: proc(engine: ^Engine) -> (argb: []u32, w, h: int, seq: u64, ok: bool) {
	sync.lock(&engine.mutex)
	defer sync.unlock(&engine.mutex)
	if !engine.presented_valid || engine.queue.presenting < 0 {
		return nil, 0, 0, 0, false
	}
	slot := &engine.slots[engine.queue.presenting]
	if len(slot.argb) == 0 {
		return nil, 0, 0, 0, false
	}
	return slot.argb[:], slot.w, slot.h, slot.seq, true
}

presented_texture :: proc(engine: ^Engine) -> (texture: rawptr, key: u64, w, h: int, ok: bool) {
	sync.lock(&engine.mutex)
	defer sync.unlock(&engine.mutex)
	if !engine.presented_valid || engine.queue.presenting < 0 {
		return nil, 0, 0, 0, false
	}
	slot := &engine.slots[engine.queue.presenting]
	if !slot.texture_valid || slot.texture == nil ||
	   slot.texture_w != slot.w || slot.texture_h != slot.h {
		return nil, 0, 0, 0, false
	}
	return slot.texture, slot.texture_key, slot.w, slot.h, true
}

presented_time :: proc(engine: ^Engine) -> f64 {
	sync.lock(&engine.mutex)
	defer sync.unlock(&engine.mutex)
	return engine.presented_pts
}

has_frame :: proc(engine: ^Engine) -> bool {
	sync.lock(&engine.mutex)
	defer sync.unlock(&engine.mutex)
	return engine.presented_valid
}

playing :: proc(engine: ^Engine) -> bool {
	sync.lock(&engine.mutex)
	defer sync.unlock(&engine.mutex)
	return engine.playing
}

failed :: proc(engine: ^Engine) -> bool {
	sync.lock(&engine.mutex)
	defer sync.unlock(&engine.mutex)
	return engine.source_error
}

// ---------------------------------------------------------------------------
// Staging

staged_ready :: proc(engine: ^Engine, path: string, target: f64) -> bool {
	sync.lock(&engine.mutex)
	defer sync.unlock(&engine.mutex)
	return player_state.stage_matches(
		engine.staged_ready,
		engine.staged_path,
		path,
		engine.staged_target,
		target,
		player_state.STAGE_TOLERANCE,
	)
}

stage :: proc(engine: ^Engine, path: string, target: f64, out_w: int) {
	if !engine.stage_enabled || path == "" {
		return
	}
	width := out_w
	sync.lock(&engine.mutex)
	if engine.staged_out_w == width && player_state.stage_matches(
		engine.staged_ready,
		engine.staged_path,
		path,
		engine.staged_target,
		target,
		player_state.STAGE_TOLERANCE,
	) {
		sync.unlock(&engine.mutex)
		return
	}
	sync.unlock(&engine.mutex)

	sync.lock(&engine.mutex)
	if engine.stage_request_width == width && player_state.stage_matches(
		engine.stage_request,
		engine.stage_request_path,
		path,
		engine.stage_request_target,
		target,
		player_state.STAGE_TOLERANCE,
	) {
		sync.unlock(&engine.mutex)
		return
	}
	if engine.stage_request_path != "" {
		delete(engine.stage_request_path)
	}
	engine.stage_request_path = strings.clone(path)
	engine.stage_request_target = target
	engine.stage_request_width = width
	engine.stage_request = true
	engine.stage_cancel = false
	sync.cond_broadcast(&engine.stage_cond)
	sync.unlock(&engine.mutex)
}

stage_cancel :: proc(engine: ^Engine) {
	sync.lock(&engine.mutex)
	if engine.stage_request_path != "" {
		delete(engine.stage_request_path)
		engine.stage_request_path = ""
	}
	engine.stage_request = false
	engine.stage_cancel = true
	engine.staged_ready = false
	sync.cond_broadcast(&engine.stage_cond)
	sync.unlock(&engine.mutex)
}

switch_to :: proc(engine: ^Engine, path: string, source_time: f64, speed: f64, out_w: int) -> bool {
	sync.lock(&engine.mutex)
	if engine.staged_out_w != out_w {
		sync.unlock(&engine.mutex)
		return false
	}
	if !player_state.stage_matches(
		engine.staged_ready,
		engine.staged_path,
		path,
		engine.staged_target,
		source_time,
		player_state.STAGE_TOLERANCE,
	) {
		sync.unlock(&engine.mutex)
		return false
	}
	if engine.request_switch_path != "" {
		delete(engine.request_switch_path)
	}
	engine.request_switch_path = strings.clone(path)
	engine.request_switch_width = out_w
	engine.request_switch = true
	engine.requested_w = out_w
	engine.request_open = false
	engine.request_seek = false
	engine.request_target = source_time
	engine.request_speed = speed
	engine.playing = true
	engine.paused_target = source_time
	engine.clock = source_time
	engine.smooth_pts = source_time
	engine.smooth_valid = false
	engine.seek_pending = true
	engine.source_eof = false
	engine.presented_stale = true
	engine.generation += 1
	clear_locked(engine)
	sync.cond_broadcast(&engine.cond)
	sync.unlock(&engine.mutex)
	return true
}

// ---------------------------------------------------------------------------
// Worker pump

// The worker parks only when there is nothing left to read: no pending
// request, a finished source, a full prefetch, or no open reader. A paused
// player still refills its prefetch, so a held frame step never falls back to
// a seek once the queue drains.
pump_waiting_locked :: proc(engine: ^Engine) -> bool {
	if engine.request_open || engine.request_seek || engine.request_switch {
		return false
	}
	return engine.source_eof || engine.queue.len >= SLOTS - 1 || !engine.source_open
}

pump :: proc(engine: ^Engine, blocking: bool) -> Pump_Result {
	sync.lock(&engine.mutex)

	for blocking && !bool(sync.atomic_load(&engine.stop)) && pump_waiting_locked(engine) {
		sync.cond_wait(&engine.cond, &engine.mutex)
	}
	if bool(sync.atomic_load(&engine.stop)) {
		sync.unlock(&engine.mutex)
		return .Idle
	}

	if engine.request_switch {
		engine.request_switch = false
		engine.request_open = false
		engine.request_seek = false
		engine.source_eof = false
		engine.read_failures = 0
		engine.opening = false
		switch_path := engine.request_switch_path
		engine.request_switch_path = ""
		if engine.staged_ready {
			old_reader := engine.reader
			engine.reader = engine.staged_reader
			// The parked handle is closed by the next stage_pump or at stage
			// shutdown, so the old active adapter is never released twice.
			engine.staged_reader = old_reader
			engine.staged_owned = true
			if engine.source_path != "" {
				delete(engine.source_path)
			}
			engine.source_path = engine.staged_path
			engine.staged_path = ""
			if engine.target_path != "" {
				delete(engine.target_path)
				engine.target_path = ""
			}
			if engine.source_path != "" {
				engine.target_path = strings.clone(engine.source_path)
			}
			engine.out_w = engine.staged_out_w
			engine.out_h = engine.staged_out_h
			engine.requested_w = engine.staged_out_w
			engine.fps = engine.staged_fps
			for index in 0 ..< SLOTS {
				if index == engine.queue.presenting {
					continue
				}
				resize(&engine.slots[index].argb, engine.out_w * engine.out_h)
			}
			if slot_index, has_slot := player_state.take_free(&engine.queue); has_slot {
				slot_argb := engine.slots[slot_index].argb
				engine.slots[slot_index].argb = engine.staged_argb
				engine.staged_argb = slot_argb
				slot := &engine.slots[slot_index]
				slot.pts = engine.staged_pts
				slot.dur = engine.staged_dur
				slot.w = engine.out_w
				slot.h = engine.out_h
				slot.seq = 0
				_ = player_state.push(&engine.queue, slot_index)
				engine.frame_duration = slot.dur > 0 ? slot.dur : 1 / max(engine.fps, f64(1))
			}
			engine.staged_ready = false
			engine.staged_pts = 0
			engine.staged_dur = 0
			engine.seek_target = NO_SEEK_TARGET
			engine.seek_pending = false
			engine.source_open = true
			engine.source_error = false
			engine.stat_seeks += 1
			sync.cond_broadcast(&engine.cond)
			sync.unlock(&engine.mutex)
			if switch_path != "" {
				delete(switch_path)
			}
			return .Switched
		}
		engine.request_open = true
		if engine.request_path != "" {
			delete(engine.request_path)
			engine.request_path = ""
		}
		if engine.target_path != "" {
			delete(engine.target_path)
			engine.target_path = ""
		}
		if switch_path != "" {
			engine.target_path = strings.clone(switch_path)
		}
		engine.request_path = switch_path
		engine.requested_w = engine.request_switch_width
		sync.cond_broadcast(&engine.cond)
		sync.unlock(&engine.mutex)
		return .Idle
	}

	gen := engine.generation
	open_requested := engine.request_open
	seek_requested := engine.request_seek
	target := engine.request_target
	width := engine.requested_w > 0 ? engine.requested_w : engine.out_w
	path: string
	if open_requested {
		path = engine.request_path
		engine.request_path = ""
		engine.request_open = false
		engine.request_seek = false
		engine.source_eof = false
		engine.opening = true
		engine.read_failures = 0
	} else if seek_requested {
		engine.request_seek = false
		engine.source_eof = false
		engine.read_failures = 0
	} else if engine.queue.free_len == 0 || engine.queue.len >= SLOTS - 1 {
		sync.unlock(&engine.mutex)
		return .Idle
	}
	slot_index, has_slot := player_state.take_free(&engine.queue)
	sync.unlock(&engine.mutex)
	if !has_slot {
		sync.lock(&engine.mutex)
		engine.opening = false
		sync.unlock(&engine.mutex)
		if path != "" {
			delete(path)
		}
		return .Idle
	}

	if open_requested {
		media.close_source(&engine.reader)
		if width <= 0 {
			width = preview_policy.PREVIEW_WIDTH
		}
		opened, open_err := open_reader(engine, path, u32(width))
		if !opened {
			if text := media.error_text(&open_err); text != "" {
				fmt.eprintln("playback_engine: cannot open preview source:", text)
			}
			delete(path)
			sync.lock(&engine.mutex)
			engine.opening = false
			engine.seek_pending = false
			engine.source_error = true
			_ = player_state.release(&engine.queue, slot_index)
			sync.unlock(&engine.mutex)
			return .Failed
		}
		info := reader_info(engine)
		sync.lock(&engine.mutex)
		if engine.generation != gen {
			engine.opening = false
			sync.unlock(&engine.mutex)
			media.close_source(&engine.reader)
			delete(path)
			sync.lock(&engine.mutex)
			_ = player_state.release(&engine.queue, slot_index)
			sync.unlock(&engine.mutex)
			return .Idle
		}
		if engine.source_path != "" {
			delete(engine.source_path)
		}
		engine.source_path = path
		engine.source_open = true
		engine.opening = false
		engine.source_error = false
		engine.out_w = info.out_w
		engine.out_h = info.out_h
		engine.fps = info.fps > 0 ? info.fps : 30
		for index in 0 ..< SLOTS {
			if index == engine.queue.presenting {
				continue
			}
			resize(&engine.slots[index].argb, engine.out_w * engine.out_h)
			engine.slots[index].seq = 0
		}
		sync.unlock(&engine.mutex)
	}

	if open_requested || seek_requested {
		if !seek_reader(engine, max(target - engine.config.start_backoff, 0)) {
			sync.lock(&engine.mutex)
			engine.seek_target = NO_SEEK_TARGET
			engine.seek_pending = false
			_ = player_state.release(&engine.queue, slot_index)
			sync.unlock(&engine.mutex)
			return .Failed
		}
		sync.lock(&engine.mutex)
		engine.seek_target = target
		sync.unlock(&engine.mutex)
	}

	sync.lock(&engine.mutex)
	preview_w := engine.out_w
	preview_h := engine.out_h
	sync.unlock(&engine.mutex)
	read_start := time.tick_now()
	prepare_slot_texture(engine, &engine.slots[slot_index], preview_w, preview_h)
	pts, dur, read_ok := read_reader(engine, &engine.slots[slot_index])
	elapsed_ms := time.duration_milliseconds(time.tick_since(read_start))
	if !read_ok {
		info := reader_info(engine)
		if info.out_w > 0 && info.out_h > 0 &&
		   (info.out_w != engine.out_w || info.out_h != engine.out_h) {
			sync.lock(&engine.mutex)
			engine.out_w = info.out_w
			engine.out_h = info.out_h
			engine.fps = info.fps > 0 ? info.fps : engine.fps
			for index in 0 ..< SLOTS {
				if index == engine.queue.presenting {
					continue
				}
				resize(&engine.slots[index].argb, engine.out_w * engine.out_h)
				engine.slots[index].seq = 0
			}
			engine.read_failures = 0
			_ = player_state.release(&engine.queue, slot_index)
			sync.unlock(&engine.mutex)
			return .Idle
		}
		sync.lock(&engine.mutex)
		engine.source_eof = true
		engine.seek_pending = false
		engine.read_failures += 1
		if engine.read_failures >= 8 {
			engine.source_error = true
		}
		_ = player_state.release(&engine.queue, slot_index)
		sync.unlock(&engine.mutex)
		return .Failed
	}
	record_decode(engine, elapsed_ms)

	pts_seconds := f64(pts) / 1e7
	info := reader_info(engine)
	sync.lock(&engine.mutex)
	frame_seconds := dur > 0 ? f64(dur) / 1e7 : 1 / max(engine.fps, f64(1))
	if engine.seek_target != NO_SEEK_TARGET &&
	   pts_seconds + frame_seconds <= engine.seek_target {
		_ = player_state.release(&engine.queue, slot_index)
		sync.unlock(&engine.mutex)
		return .Skipped
	}
	engine.seek_target = NO_SEEK_TARGET
	if engine.generation != gen {
		_ = player_state.release(&engine.queue, slot_index)
		sync.unlock(&engine.mutex)
		return .Idle
	}
	if info.out_w > 0 && info.out_h > 0 &&
	   (info.out_w != engine.out_w || info.out_h != engine.out_h) {
		engine.out_w = info.out_w
		engine.out_h = info.out_h
		engine.fps = info.fps > 0 ? info.fps : engine.fps
		for index in 0 ..< SLOTS {
			if index == slot_index || index == engine.queue.presenting {
				continue
			}
			resize(&engine.slots[index].argb, engine.out_w * engine.out_h)
			engine.slots[index].seq = 0
		}
	}
	engine.read_failures = 0
	slot := &engine.slots[slot_index]
	slot.pts = pts_seconds
	slot.dur = dur > 0 ? f64(dur) / 1e7 : 1 / max(engine.fps, f64(1))
	slot.w = engine.out_w
	slot.h = engine.out_h
	_ = player_state.push(&engine.queue, slot_index)
	engine.stat_queue_max = max(engine.stat_queue_max, engine.queue.len)
	sync.cond_broadcast(&engine.cond)
	sync.unlock(&engine.mutex)
	if open_requested {
		return .Opened
	}
	if seek_requested {
		return .Seeked
	}
	return .Queued
}

// ---------------------------------------------------------------------------
// Stage pump

stage_pump :: proc(engine: ^Engine, blocking: bool) -> bool {
	sync.lock(&engine.mutex)
	for blocking && !bool(sync.atomic_load(&engine.stage_stop)) && !engine.stage_request &&
	   !engine.stage_cancel {
		sync.cond_wait(&engine.stage_cond, &engine.mutex)
	}
	if bool(sync.atomic_load(&engine.stage_stop)) {
		sync.unlock(&engine.mutex)
		return false
	}
	engine.stage_cancel = false
	has_request := engine.stage_request
	engine.stage_request = false
	path := engine.stage_request_path
	engine.stage_request_path = ""
	target := engine.stage_request_target
	width := engine.stage_request_width
	staged := engine.staged_reader
	engine.staged_owned = false
	old_argb := engine.staged_argb
	engine.staged_argb = nil
	if engine.staged_path != "" {
		delete(engine.staged_path)
		engine.staged_path = ""
	}
	engine.staged_ready = false
	sync.unlock(&engine.mutex)
	media.close_source(&staged)

	if !has_request {
		delete(old_argb)
		if path != "" {
			delete(path)
		}
		return false
	}

	opened, open_err := staged.open(staged.data, path, u32(max(width, 2)))
	if !opened {
		if text := media.error_text(&open_err); text != "" {
			fmt.eprintln("playback_engine: cannot stage preview source:", text)
		}
		media.close_source(&staged)
		delete(old_argb)
		delete(path)
		return false
	}
	info := staged.info(staged.data)
	out_w := info.out_w
	out_h := info.out_h
	fps := info.fps > 0 ? info.fps : 30
	resize(&old_argb, out_w * out_h)
	seek_ok := staged.seek(staged.data, max(target - engine.config.start_backoff, 0))
	frame_pts := 0.0
	frame_dur := 0.0
	frame_ok := false
	if seek_ok {
		for _ in 0 ..< 240 {
			pts, dur, read_ok := staged.read(staged.data, old_argb[:])
			if !read_ok {
				break
			}
			seconds := f64(pts) / 1e7
			frame_seconds := dur > 0 ? f64(dur) / 1e7 : 1 / max(fps, f64(1))
			if seconds + frame_seconds <= target {
				continue
			}
			frame_pts = seconds
			frame_dur = dur > 0 ? f64(dur) / 1e7 : 1 / max(fps, f64(1))
			frame_ok = true
			break
		}
	}
	if !frame_ok {
		media.close_source(&staged)
		delete(old_argb)
		delete(path)
		return false
	}

	sync.lock(&engine.mutex)
	if bool(sync.atomic_load(&engine.stage_stop)) {
		sync.unlock(&engine.mutex)
		media.close_source(&staged)
		delete(old_argb)
		delete(path)
		return false
	}
	engine.staged_reader = staged
	engine.staged_owned = true
	engine.staged_path = strings.clone(path)
	engine.staged_target = target
	engine.staged_out_w = out_w
	engine.staged_out_h = out_h
	engine.staged_fps = fps
	engine.staged_argb = old_argb
	engine.staged_pts = frame_pts
	engine.staged_dur = frame_dur
	engine.staged_ready = true
	sync.cond_broadcast(&engine.cond)
	sync.unlock(&engine.mutex)
	delete(path)
	return true
}

// ---------------------------------------------------------------------------
// Reader plumbing

open_reader :: proc(engine: ^Engine, path: string, out_w: u32) -> (bool, media.Error) {
	if engine.reader.open == nil {
		return false, media.make_error("no reader backend")
	}
	return engine.reader.open(engine.reader.data, path, out_w)
}

reader_info :: proc(engine: ^Engine) -> Reader_Info {
	if engine.reader.info == nil {
		return {}
	}
	return engine.reader.info(engine.reader.data)
}

seek_reader :: proc(engine: ^Engine, seconds: f64) -> bool {
	if engine.reader.seek == nil {
		return false
	}
	return engine.reader.seek(engine.reader.data, seconds)
}

read_reader :: proc(engine: ^Engine, slot: ^Slot) -> (pts, dur: i64, ok: bool) {
	if engine.hooks.texture_create != nil {
		if slot.texture == nil || engine.reader.read_texture == nil {
			slot.texture_valid = false
			return 0, 0, false
		}
		pts, dur, ok = engine.reader.read_texture(engine.reader.data, slot.argb[:], slot.texture)
		slot.texture_valid = ok
		return
	}
	slot.texture_valid = false
	if engine.reader.read == nil {
		return 0, 0, false
	}
	return engine.reader.read(engine.reader.data, slot.argb[:])
}

prepare_slot_texture :: proc(engine: ^Engine, slot: ^Slot, out_w, out_h: int) {
	if engine.hooks.texture_create == nil {
		return
	}
	if slot.texture != nil && slot.texture_w == out_w && slot.texture_h == out_h {
		return
	}
	if slot.texture != nil {
		if engine.hooks.texture_destroy != nil {
			engine.hooks.texture_destroy(slot.texture, slot.texture_key)
		}
		slot.texture = nil
		if slot.texture_reserved > 0 {
			frame_budget.shared_release(budget_of(engine), .Program, slot.texture_reserved)
			slot.texture_reserved = 0
		}
	}
	slot.texture = engine.hooks.texture_create(out_w, out_h)
	slot.texture_valid = false
	if slot.texture == nil {
		return
	}
	bytes := max(out_w, 0) * max(out_h, 0) * size_of(u32)
	_ = frame_budget.shared_reserve(budget_of(engine), .Program, bytes)
	slot.texture_reserved = bytes
	engine.texture_next_key += 1
	slot.texture_key = engine.texture_next_key
	slot.texture_w = out_w
	slot.texture_h = out_h
}

// ---------------------------------------------------------------------------
// Stats

reset_stats :: proc(engine: ^Engine) {
	sync.lock(&engine.mutex)
	defer sync.unlock(&engine.mutex)
	engine.stat_frames = 0
	engine.stat_drops = 0
	engine.stat_seeks = 0
	engine.stat_resizes = 0
	engine.stat_late = 0
	engine.stat_queue_max = 0
	engine.has_present = false
	engine.stats_active = true
	resize(&engine.stat_decode, 0)
	resize(&engine.stat_interval, 0)
	resize(&engine.stat_lag, 0)
}

record_decode :: proc(engine: ^Engine, ms: f64) {
	sync.lock(&engine.mutex)
	defer sync.unlock(&engine.mutex)
	if !engine.stats_active {
		return
	}
	stat_append(&engine.stat_decode, ms)
}

stat_append :: proc(series: ^[dynamic]f64, value: f64) {
	if len(series^) < STAT_SAMPLE_CAP {
		append(series, value)
	}
}

@(private="package")
percentile_sorted :: proc(sorted: []f64, fraction: f64) -> f64 {
	if len(sorted) == 0 {
		return 0
	}
	index := int(fraction * f64(len(sorted) - 1) + 0.5)
	return sorted[clamp(index, 0, len(sorted) - 1)]
}

@(private="package")
percentile :: proc(values: []f64, fraction: f64) -> f64 {
	if len(values) == 0 {
		return 0
	}
	copied := make([]f64, len(values), context.temp_allocator)
	defer delete(copied, context.temp_allocator)
	copy(copied, values)
	slice.sort(copied)
	return percentile_sorted(copied, fraction)
}

stats :: proc(engine: ^Engine) -> Stats {
	sync.lock(&engine.mutex)
	result: Stats
	result.frames = engine.stat_frames
	result.drops = engine.stat_drops
	result.seeks = engine.stat_seeks
	result.resizes = engine.stat_resizes
	result.late = engine.stat_late
	result.queue_max = engine.stat_queue_max
	decode_samples := make([]f64, len(engine.stat_decode), context.temp_allocator)
	copy(decode_samples, engine.stat_decode[:])
	interval_samples := make([]f64, len(engine.stat_interval), context.temp_allocator)
	copy(interval_samples, engine.stat_interval[:])
	lag_samples := make([]f64, len(engine.stat_lag), context.temp_allocator)
	copy(lag_samples, engine.stat_lag[:])
	sync.unlock(&engine.mutex)
	defer delete(decode_samples, context.temp_allocator)
	defer delete(interval_samples, context.temp_allocator)
	defer delete(lag_samples, context.temp_allocator)
	slice.sort(decode_samples)
	slice.sort(interval_samples)
	slice.sort(lag_samples)
	for index in 0 ..< 4 {
		fraction := index == 0 ? 0.50 : (index == 1 ? 0.95 : (index == 2 ? 0.99 : 1.0))
		result.decode[index] = percentile_sorted(decode_samples, fraction)
		result.interval[index] = percentile_sorted(interval_samples, fraction)
		result.lag[index] = percentile_sorted(lag_samples, fraction)
	}
	return result
}

interval_percentile :: proc(engine: ^Engine, fraction: f64) -> f64 {
	sync.lock(&engine.mutex)
	samples := make([]f64, len(engine.stat_interval), context.temp_allocator)
	copy(samples, engine.stat_interval[:])
	sync.unlock(&engine.mutex)
	defer delete(samples, context.temp_allocator)
	slice.sort(samples)
	return percentile_sorted(samples, fraction)
}

frames_per_second :: proc(engine: ^Engine) -> f64 {
	sync.lock(&engine.mutex)
	defer sync.unlock(&engine.mutex)
	return engine.fps
}

frame_seconds :: proc(engine: ^Engine) -> f64 {
	sync.lock(&engine.mutex)
	defer sync.unlock(&engine.mutex)
	return engine.frame_duration
}

seek_pending :: proc(engine: ^Engine) -> bool {
	sync.lock(&engine.mutex)
	defer sync.unlock(&engine.mutex)
	return engine.seek_pending
}

paused_target :: proc(engine: ^Engine) -> f64 {
	sync.lock(&engine.mutex)
	defer sync.unlock(&engine.mutex)
	return engine.paused_target
}

presented_valid :: proc(engine: ^Engine) -> bool {
	sync.lock(&engine.mutex)
	defer sync.unlock(&engine.mutex)
	return engine.presented_valid
}

presented_stale :: proc(engine: ^Engine) -> bool {
	sync.lock(&engine.mutex)
	defer sync.unlock(&engine.mutex)
	return engine.presented_stale
}

clock_time :: proc(engine: ^Engine) -> f64 {
	sync.lock(&engine.mutex)
	defer sync.unlock(&engine.mutex)
	return engine.clock
}
