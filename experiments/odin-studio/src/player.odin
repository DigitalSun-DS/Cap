package main

import "core:c"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"

import "base:runtime"

import "bui"
import "mf"

PLAYER_SLOTS :: 5
PLAYER_WIDTH :: 1280
PLAYER_MAX_HEIGHT :: 720
PLAYER_STREAM :: u64(0x9E37_79B9_7F4A_7C15)

playback_config := DEFAULT_PLAYBACK_CONFIG

playback_config_number :: proc(name: string, fallback: f64) -> f64 {
	value := os.get_env(name)
	if value == "" {
		return fallback
	}
	defer delete(value)
	parsed, ok := strconv.parse_f64(value)
	if !ok || parsed < 0 {
		return fallback
	}
	return parsed
}

playback_config_load :: proc() {
	playback_config = DEFAULT_PLAYBACK_CONFIG
	playback_config.lead_seconds =
		playback_config_number("CAP_PLAYER_LEAD_MS", playback_config.lead_seconds * 1000) / 1000
	playback_config.stale_frames =
		playback_config_number("CAP_PLAYER_STALE_FRAMES", playback_config.stale_frames)
	playback_config.snap_seconds =
		playback_config_number("CAP_PLAYER_SNAP_MS", playback_config.snap_seconds * 1000) / 1000
	playback_config.correction =
		playback_config_number("CAP_PLAYER_CORRECTION", playback_config.correction)
	playback_config.late_seconds =
		playback_config_number("CAP_PLAYER_LATE_MS", playback_config.late_seconds * 1000) / 1000
	playback_config.rewind_seconds =
		playback_config_number("CAP_PLAYER_REWIND_MS", playback_config.rewind_seconds * 1000) / 1000
	playback_config.start_backoff =
		playback_config_number("CAP_PLAYER_START_BACKOFF_MS", playback_config.start_backoff * 1000) / 1000
}

cut_timing_known: bool
cut_timing_enabled: bool
cut_timing_origin: time.Tick
cut_timing_origin_set: bool

cut_timing_on :: proc() -> bool {
	if !cut_timing_known {
		value := os.get_env("CAP_CUT_TIMING")
		cut_timing_enabled = value != "" && value != "0"
		if value != "" {
			delete(value)
		}
		cut_timing_known = true
	}
	return cut_timing_enabled
}

cut_timing_now :: proc() -> f64 {
	now := time.tick_now()
	if !cut_timing_origin_set {
		cut_timing_origin = now
		cut_timing_origin_set = true
	}
	return time.duration_milliseconds(time.tick_since(cut_timing_origin))
}

cut_timing_mark :: proc(format: string, args: ..any) {
	if !cut_timing_on() {
		return
	}
	fmt.eprintf("cut-timing %8.2f ms ", cut_timing_now())
	fmt.eprintf(format, ..args)
	fmt.eprintln()
}

cut_timing_span :: proc(label: string, start: time.Tick) {
	if !cut_timing_on() {
		return
	}
	elapsed := time.duration_milliseconds(time.tick_since(start))
	fmt.eprintf("cut-timing %8.2f ms %s %.2f ms\n", cut_timing_now(), label, elapsed)
}

Player_Slot :: struct {
	argb: [dynamic]u32,
	pts:  f64,
	dur:  f64,
	seq:  u64,
	w:    int,
	h:    int,
}

Player :: struct {
	node: ^bui.BKNode,
	win:  ^bui.BKWindow,

	mutex: sync.Mutex,
	cond:  sync.Cond,
	worker_thread: ^thread.Thread,
	running: b32,
	stop:    b32,

	generation:    u64,
	request_open:  bool,
	request_path:  string,
	request_seek:  bool,
	request_switch: bool,
	request_switch_path: string,
	request_switch_width: int,
	request_target: f64,
	request_speed: f64,

	playing:       bool,
	paused_target: f64,
	clock:         f64,
	smooth_pts:    f64,
	smooth_tick:   time.Tick,
	smooth_valid:  bool,
	render_last:   time.Tick,
	render_valid:  bool,
	render_period: f64,
	frame_duration: f64,
	seek_pending:  bool,
	source_error:  b32,
	source_eof:    bool,

	source_path: string,
	target_path: string,
	source_open: bool,
	opening:     bool,
	out_w:       int,
	out_h:       int,
	fps:         f64,
	reader:      mf.Reader,

	slots:      [PLAYER_SLOTS]Player_Slot,
	queue:      [PLAYER_SLOTS]int,
	q_head:     int,
	q_len:      int,
	free_slots: [PLAYER_SLOTS]int,
	free_len:   int,
	presenting: int,

	presented_pts:   f64,
	presented_valid: bool,
	presented_stale: bool,
	present_seq:     u64,
	last_present:    time.Tick,
	has_present:     bool,
	probe_await_present: bool,

	stat_frames:    u64,
	stat_drops:     u64,
	stat_seeks:     u64,
	stat_late:      u64,
	stats_active:   bool,
	read_failures:  int,
	skip_until:     f64,
	stat_decode:    [dynamic]f64,
	stat_interval:  [dynamic]f64,
	stat_lag:       [dynamic]f64,
	stat_queue_max: int,
	frame_calls:    u64,
	draw_calls:     u64,

	staged_reader: mf.Reader,
	staged_path:   string,
	staged_target: f64,
	staged_out_w:  int,
	staged_out_h:  int,
	staged_fps:    f64,
	staged_argb:   [dynamic]u32,
	staged_pts:    f64,
	staged_dur:    f64,
	staged_ready:  bool,

	stage_thread:      ^thread.Thread,
	stage_mutex:       sync.Mutex,
	stage_cond:        sync.Cond,
	stage_stop:        bool,
	stage_cancel:      bool,
	stage_request:     bool,
	stage_request_path: string,
	stage_request_target: f64,
	stage_request_width: int,
}

player: Player

Player_Class: bui.BKCustomClass

Player_Stats :: struct {
	frames:    u64,
	drops:     u64,
	seeks:     u64,
	late:      u64,
	queue_max: int,
	decode:    [4]f64,
	interval:  [4]f64,
	lag:       [4]f64,
}

player_init :: proc(win: ^bui.BKWindow) {
	playback_config_load()
	_ = cut_timing_on()
	_ = cut_timing_now()
	player.win = win
	player.fps = 60
	player.presenting = -1
	reserve(&player.stat_decode, 8192)
	reserve(&player.stat_interval, 8192)
	reserve(&player.stat_lag, 8192)
	for i in 0 ..< PLAYER_SLOTS {
		player.free_slots[i] = i
	}
	player.free_len = PLAYER_SLOTS
}

player_attach :: proc(node: ^bui.BKNode) {
	player.node = node
	Player_Class = bui.BKCustomClass {
		frame = player_node_frame,
		draw = player_node_draw,
		natural_w = 640,
		natural_h = 360,
	}
	_ = bui.BK_custom_set(node, &Player_Class, rawptr(&player))
}

player_start :: proc() {
	if bool(sync.atomic_load(&player.running)) {
		return
	}
	player.stop = false
	sync.atomic_store(&player.running, true)
	player.worker_thread = thread.create(player_worker)
	if player.worker_thread == nil {
		sync.atomic_store(&player.running, false)
		player.source_error = true
		return
	}
	player.worker_thread.data = rawptr(&player)
	thread.start(player.worker_thread)
	if player.stage_thread == nil {
		player.stage_stop = false
		player.stage_thread = thread.create(player_stage_worker)
		if player.stage_thread != nil {
			player.stage_thread.data = rawptr(&player)
			thread.start(player.stage_thread)
		}
	}
}

player_shutdown :: proc() {
	if bool(sync.atomic_load(&player.running)) {
		sync.atomic_store(&player.stop, true)
		sync.lock(&player.mutex)
		sync.cond_broadcast(&player.cond)
		sync.unlock(&player.mutex)
		if player.worker_thread != nil {
			thread.join(player.worker_thread)
			thread.destroy(player.worker_thread)
			player.worker_thread = nil
		}
		sync.atomic_store(&player.running, false)
	}
	if player.stage_thread != nil {
		sync.lock(&player.stage_mutex)
		player.stage_stop = true
		sync.cond_broadcast(&player.stage_cond)
		sync.unlock(&player.stage_mutex)
		thread.join(player.stage_thread)
		thread.destroy(player.stage_thread)
		player.stage_thread = nil
	}
	mf.close(&player.reader)
	mf.close(&player.staged_reader)
	for i in 0 ..< PLAYER_SLOTS {
		delete(player.slots[i].argb)
	}
	if player.request_path != "" {
		delete(player.request_path)
	}
	if player.request_switch_path != "" {
		delete(player.request_switch_path)
	}
	if player.source_path != "" {
		delete(player.source_path)
	}
	if player.target_path != "" {
		delete(player.target_path)
	}
	if player.staged_path != "" {
		delete(player.staged_path)
	}
	if player.stage_request_path != "" {
		delete(player.stage_request_path)
	}
	delete(player.staged_argb)
	delete(player.stat_decode)
	delete(player.stat_interval)
	delete(player.stat_lag)
	player = {}
	player.presenting = -1
}

player_width_env_known: bool
player_width_env: int

preview_width_for :: proc(src_w, src_h: int) -> int {
	if !player_width_env_known {
		player_width_env_known = true
		if value := os.get_env("CAP_PREVIEW_WIDTH"); value != "" {
			defer delete(value)
			if parsed, ok := strconv.parse_int(value); ok && parsed > 0 {
				player_width_env = int(parsed)
			}
		}
	}
	width := PLAYER_WIDTH
	if player_width_env > 0 {
		width = player_width_env
	}
	if src_w > 0 && src_h > 0 {
		height := width * src_h / src_w
		if height > PLAYER_MAX_HEIGHT {
			width = src_w * PLAYER_MAX_HEIGHT / src_h
		}
	}
	return max(width &~ 1, 2)
}

player_clear_locked :: proc() {
	for i in 0 ..< player.q_len {
		index := player.queue[(player.q_head + i) % PLAYER_SLOTS]
		player.free_slots[player.free_len] = index
		player.free_len += 1
	}
	player.q_len = 0
}

player_release_presenting_locked :: proc() {
	if player.presenting >= 0 {
		player.free_slots[player.free_len] = player.presenting
		player.free_len += 1
		player.presenting = -1
	}
}

player_clear :: proc() {
	sync.lock(&player.mutex)
	player.playing = false
	player.source_open = false
	player.source_eof = false
	player.opening = false
	player.presented_valid = false
	player.presented_stale = true
	player.generation += 1
	player_release_presenting_locked()
	player_clear_locked()
	if player.request_path != "" {
		delete(player.request_path)
		player.request_path = ""
	}
	if player.target_path != "" {
		delete(player.target_path)
		player.target_path = ""
	}
	player.request_open = false
	player.request_seek = false
	player.request_switch = false
	if player.request_switch_path != "" {
		delete(player.request_switch_path)
		player.request_switch_path = ""
	}
	sync.cond_broadcast(&player.cond)
	sync.unlock(&player.mutex)
	player_stage_cancel()
}

player_request_open_locked :: proc(path: string, target: f64, speed: f64) {
	if player.request_path != "" {
		delete(player.request_path)
	}
	if player.target_path != "" {
		delete(player.target_path)
		player.target_path = ""
	}
	player.target_path = strings.clone(path)
	player.request_path = strings.clone(path)
	player.request_open = true
	player.request_seek = false
	player.request_switch = false
	if player.request_switch_path != "" {
		delete(player.request_switch_path)
		player.request_switch_path = ""
	}
	player.request_target = target
	player.request_speed = speed
	player.generation += 1
	player.seek_pending = true
	player.source_open = false
	player.source_eof = false
	player.opening = false
	player.presented_valid = false
	player.presented_stale = true
	player.probe_await_present = true
	player_release_presenting_locked()
	player_clear_locked()
}

player_request_seek_locked :: proc(target: f64) {
	cut_timing_mark(
		"player.seek_request target=%.3f presented=%.3f clock=%.3f",
		target,
		player.presented_pts,
		player.clock,
	)
	player.request_seek = true
	player.request_target = target
	player.generation += 1
	player.seek_pending = true
	player.source_eof = false
	player.presented_stale = true
	player_clear_locked()
}

player_play :: proc(path: string, source_time: f64, speed: f64, src_w, src_h: int) {
	diag_mark_stage(.Player_Play)
	diag_log("player_play path=%s target=%.3f speed=%.3f", path, source_time, speed)
	player_start()
	sync.lock(&player.mutex)
	diag_log("player_play lock acquired")
	player.playing = true
	player.paused_target = source_time
	player.clock = source_time
	player.smooth_valid = false
	player.render_valid = false
	player.render_period = 0
	sync.atomic_store(&player.source_error, false)
	path_changed := player.target_path != path
	if path_changed {
		cut_timing_mark("player.request_open target=%.3f", source_time)
		player_request_open_locked(path, source_time, speed)
		player.out_w = preview_width_for(src_w, src_h)
	} else if !player.source_open {
		player.request_target = source_time
		player.request_speed = speed
		if player.opening {
			player.request_seek = true
			player.seek_pending = true
		} else if !player.request_open {
			cut_timing_mark("player.request_open_repeat target=%.3f", source_time)
			player_request_open_locked(path, source_time, speed)
			player.out_w = preview_width_for(src_w, src_h)
		}
	} else {
		cut_timing_mark("player.request_seek target=%.3f", source_time)
		player_request_seek_locked(source_time)
	}
	sync.cond_broadcast(&player.cond)
	sync.unlock(&player.mutex)
	player_stage_cancel()
	if player.node != nil {
		if player.win != nil && player.playing {
			bui.BK_window_request_frame(player.win, 1)
		}
		bui.BK_custom_request_frame(player.node, 0)
		bui.BK_node_invalidate(player.node)
	}
	diag_log("player_play done playing=%v", player.playing)
}

player_pause :: proc() {
	diag_mark_stage(.Player_Pause)
	diag_log("player_pause entry")
	sync.lock(&player.mutex)
	diag_log("player_pause lock acquired")
	player.playing = false
	player.paused_target = player.presented_stale ? player.request_target : player.presented_pts
	player.seek_pending = false
	player.smooth_valid = false
	player.generation += 1
	player_clear_locked()
	sync.cond_broadcast(&player.cond)
	sync.unlock(&player.mutex)
	player_stage_cancel()
	diag_log("player_pause done")
}

player_show :: proc(path: string, source_time: f64, src_w, src_h: int) {
	player_start()
	sync.lock(&player.mutex)
	player.playing = false
	player.paused_target = source_time
	player.clock = source_time
	player.smooth_valid = false
	player.render_valid = false
	player.render_period = 0
	sync.atomic_store(&player.source_error, false)
	path_changed := player.target_path != path
	if path_changed {
		player_request_open_locked(path, source_time, 1)
		player.out_w = preview_width_for(src_w, src_h)
	} else if !player.source_open {
		player.request_target = source_time
		if player.opening {
			player.request_seek = true
			player.seek_pending = true
		} else if !player.request_open {
			player_request_open_locked(path, source_time, 1)
			player.out_w = preview_width_for(src_w, src_h)
		}
	} else if player.presented_stale ||
	   abs(source_time - player.presented_pts) > max(player.frame_duration, 0.002) {
		player_request_seek_locked(source_time)
	}
	sync.cond_broadcast(&player.cond)
	sync.unlock(&player.mutex)
	player_stage_cancel()
	if player.node != nil {
		bui.BK_custom_request_frame(player.node, 0)
		bui.BK_node_invalidate(player.node)
	}
	if player.win != nil {
		bui.BK_window_timer(player.win, 16)
	}
}

player_presented_time :: proc() -> f64 {
	return player.presented_pts
}

player_has_frame :: proc() -> bool {
	return player.presented_valid
}

player_error :: proc() -> bool {
	return bool(sync.atomic_load(&player.source_error))
}

player_playing :: proc() -> bool {
	return player.playing
}

player_stats_reset :: proc() {
	sync.lock(&player.mutex)
	defer sync.unlock(&player.mutex)
	player.stat_frames = 0
	player.stat_drops = 0
	player.stat_seeks = 0
	player.stat_late = 0
	player.stat_queue_max = 0
	player.has_present = false
	player.stats_active = true
	resize(&player.stat_decode, 0)
	resize(&player.stat_interval, 0)
	resize(&player.stat_lag, 0)
}

player_percentile :: proc(values: []f64, fraction: f64) -> f64 {
	if len(values) == 0 {
		return 0
	}
	copy := make([]f64, len(values))
	defer delete(copy)
	copy_slice(copy, values)
	for i in 1 ..< len(copy) {
		value := copy[i]
		j := i - 1
		for j >= 0 && copy[j] > value {
			copy[j + 1] = copy[j]
			j -= 1
		}
		copy[j + 1] = value
	}
	index := int(fraction * f64(len(copy) - 1) + 0.5)
	return copy[clamp(index, 0, len(copy) - 1)]
}

copy_slice :: proc(dst, src: []f64) {
	for value, i in src {
		dst[i] = value
	}
}

player_stats :: proc() -> Player_Stats {
	sync.lock(&player.mutex)
	defer sync.unlock(&player.mutex)
	stats: Player_Stats
	stats.frames = player.stat_frames
	stats.drops = player.stat_drops
	stats.seeks = player.stat_seeks
	stats.late = player.stat_late
	stats.queue_max = player.stat_queue_max
	for i in 0 ..< 4 {
		fraction := i == 0 ? 0.50 : (i == 1 ? 0.95 : (i == 2 ? 0.99 : 1.0))
		stats.decode[i] = player_percentile(player.stat_decode[:], fraction)
		stats.interval[i] = player_percentile(player.stat_interval[:], fraction)
		stats.lag[i] = player_percentile(player.stat_lag[:], fraction)
	}
	return stats
}

player_record_decode :: proc(ms: f64) {
	if !player.stats_active {
		return
	}
	sync.lock(&player.mutex)
	append(&player.stat_decode, ms)
	sync.unlock(&player.mutex)
}

player_select :: proc(clock: f64, playing: bool) -> bool {
	sync.lock(&player.mutex)
	defer sync.unlock(&player.mutex)

	drops_before := player.stat_drops
	if player.q_len == 0 {
		return false
	}
	pts: [PLAYER_SLOTS]f64
	for i in 0 ..< player.q_len {
		index := player.queue[(player.q_head + i) % PLAYER_SLOTS]
		pts[i] = player.slots[index].pts
	}
	selection := playback_select(
		pts[:player.q_len],
		clock,
		playing,
		player.frame_duration,
		player.presented_valid,
		playback_config,
	)
	for _ in 0 ..< selection.dropped {
		index := player.queue[player.q_head]
		player.free_slots[player.free_len] = index
		player.free_len += 1
		player.q_head = (player.q_head + 1) % PLAYER_SLOTS
		player.q_len -= 1
		player.stat_drops += 1
	}
	chosen := selection.chosen
	if chosen < 0 || chosen >= player.q_len {
		return false
	}

	old := player.presenting
	for i in 0 ..< chosen {
		index := player.queue[(player.q_head + i) % PLAYER_SLOTS]
		player.free_slots[player.free_len] = index
		player.free_len += 1
		player.stat_drops += 1
	}
	index := player.queue[(player.q_head + chosen) % PLAYER_SLOTS]
	player.q_head = (player.q_head + chosen + 1) % PLAYER_SLOTS
	player.q_len -= chosen + 1
	if old >= 0 {
		player.free_slots[player.free_len] = old
		player.free_len += 1
	}
	player.presenting = index
	slot := &player.slots[index]
	player.present_seq += 1
	slot.seq = player.present_seq
	player.presented_pts = slot.pts
	player.presented_valid = true
	player.presented_stale = false
	player.seek_pending = false
	player.frame_duration = slot.dur > 0 ? slot.dur : 1.0 / 60.0
	player.stat_frames += 1
	if player.probe_await_present {
		player.probe_await_present = false
		cut_timing_mark("player.first_presented pts=%.3f clock=%.3f", slot.pts, clock)
	}

	now := time.tick_now()
	if player.has_present && player.stats_active {
		interval := time.duration_milliseconds(time.tick_since(player.last_present))
		append(&player.stat_interval, interval)
	}
	player.last_present = now
	player.has_present = true
	lag := (clock - slot.pts) * 1000
	if player.stats_active {
		append(&player.stat_lag, lag)
	}
	if lag > playback_config.late_seconds * 1000 {
		player.stat_late += 1
	}
	if player.stat_drops - drops_before > 1 {
		cut_timing_mark(
			"player.drop_burst n=%d clock=%.3f presented=%.3f next=%.3f",
			player.stat_drops - drops_before,
			clock,
			slot.pts,
			player.q_len > 0 ? player.slots[player.queue[player.q_head]].pts : 0,
		)
	}
	sync.cond_broadcast(&player.cond)
	return true
}

player_follow :: proc(path: string, target: f64, speed: f64) {
	sync.lock(&player.mutex)
	defer sync.unlock(&player.mutex)

	if player.request_switch {
		return
	}
	if !player.source_open || player.source_path != path {
		if !player.source_open && (player.opening || player.request_open) {
			return
		}
		player_request_open_locked(path, target, speed)
		sync.cond_broadcast(&player.cond)
		return
	}
	player.paused_target = target
	if speed != player.request_speed {
		player.request_speed = speed
	}

	newest := f64(-1e30)
	// The last frame survives a seek on screen; only a frame from the current
	// reader position may drive rewind, or the reader re-seeks every frame.
	if player.presented_valid && !player.presented_stale {
		newest = player.presented_pts
	}
	if player.q_len > 0 {
		last := player.queue[(player.q_head + player.q_len - 1) % PLAYER_SLOTS]
		newest = max(newest, player.slots[last].pts)
	}
	if newest > -1e29 {
		late := playback_is_late(target, newest, 0, playback_config)
		rewind := player.presented_valid && !player.presented_stale &&
			playback_is_rewind(target, player.presented_pts, playback_config)
		if late || rewind {
			player_request_seek_locked(target)
			player.stat_seeks += 1
			sync.cond_broadcast(&player.cond)
		}
	}
}

player_staged_ready :: proc(path: string, target: f64) -> bool {
	sync.lock(&player.mutex)
	defer sync.unlock(&player.mutex)
	return player.staged_ready &&
		player.staged_path == path &&
		abs(player.staged_target - target) < 0.05
}

player_stage_enabled: bool = true
player_stage_env_known: bool

player_stage :: proc(path: string, target: f64, src_w, src_h: int) {
	if !player_stage_env_known {
		player_stage_env_known = true
		if value := os.get_env("CAP_PLAYER_STAGE"); value != "" {
			defer delete(value)
			player_stage_enabled = value != "0"
		}
	}
	if !player_stage_enabled || path == "" || player.stage_thread == nil {
		return
	}
	width := preview_width_for(src_w, src_h)
	sync.lock(&player.mutex)
	if player.staged_ready && player.staged_path == path &&
	   abs(player.staged_target - target) < 0.05 {
		sync.unlock(&player.mutex)
		return
	}
	sync.unlock(&player.mutex)

	sync.lock(&player.stage_mutex)
	if player.stage_request && player.stage_request_path == path &&
	   abs(player.stage_request_target - target) < 0.05 {
		sync.unlock(&player.stage_mutex)
		return
	}
	if player.stage_request_path != "" {
		delete(player.stage_request_path)
	}
	player.stage_request_path = strings.clone(path)
	player.stage_request_target = target
	player.stage_request_width = width
	player.stage_request = true
	player.stage_cancel = false
	sync.cond_broadcast(&player.stage_cond)
	sync.unlock(&player.stage_mutex)
	cut_timing_mark("player.stage target=%.3f", target)
}

player_stage_cancel :: proc() {
	if player.stage_thread == nil {
		return
	}
	sync.lock(&player.stage_mutex)
	if player.stage_request_path != "" {
		delete(player.stage_request_path)
		player.stage_request_path = ""
	}
	player.stage_request = false
	player.stage_cancel = true
	sync.cond_broadcast(&player.stage_cond)
	sync.unlock(&player.stage_mutex)

	sync.lock(&player.mutex)
	player.staged_ready = false
	sync.unlock(&player.mutex)
}

player_switch :: proc(path: string, source_time: f64, speed: f64, src_w, src_h: int) -> bool {
	sync.lock(&player.mutex)
	if !player.staged_ready || player.staged_path != path ||
	   abs(player.staged_target - source_time) > 0.05 {
		sync.unlock(&player.mutex)
		return false
	}
	if player.request_switch_path != "" {
		delete(player.request_switch_path)
	}
	player.request_switch_path = strings.clone(path)
	player.request_switch_width = preview_width_for(src_w, src_h)
	player.request_switch = true
	player.request_open = false
	player.request_seek = false
	player.request_target = source_time
	player.request_speed = speed
	player.playing = true
	player.paused_target = source_time
	player.clock = source_time
	player.smooth_pts = source_time
	player.smooth_valid = false
	player.seek_pending = true
	player.source_eof = false
	player.presented_stale = true
	player.generation += 1
	player_clear_locked()
	sync.cond_broadcast(&player.cond)
	sync.unlock(&player.mutex)
	cut_timing_mark("player.request_switch target=%.3f", source_time)
	if player.node != nil {
		bui.BK_custom_request_frame(player.node, 0)
		bui.BK_node_invalidate(player.node)
	}
	return true
}

player_stage_worker :: proc(t: ^thread.Thread) {
	context = runtime.default_context()
	p := cast(^Player)t.data
	if p == nil {
		return
	}
	ok, err := mf.thread_init()
	if !ok {
		fmt.eprintln("player: preview staging unavailable:", err)
		diag_log("player_stage_worker MF unavailable: %s", err)
		delete(err)
		return
	}
	defer mf.thread_shutdown()
	diag_log("player_stage_worker started")

	for {
		sync.lock(&p.stage_mutex)
		for !p.stage_stop && !p.stage_request && !p.stage_cancel {
			sync.cond_wait(&p.stage_cond, &p.stage_mutex)
		}
		if p.stage_stop {
			sync.unlock(&p.stage_mutex)
			break
		}
		p.stage_cancel = false
		has_request := p.stage_request
		p.stage_request = false
		path := p.stage_request_path
		p.stage_request_path = ""
		target := p.stage_request_target
		width := p.stage_request_width
		sync.unlock(&p.stage_mutex)

		sync.lock(&p.mutex)
		old_reader := p.staged_reader
		p.staged_reader = {}
		old_argb := p.staged_argb
		p.staged_argb = nil
		if p.staged_path != "" {
			delete(p.staged_path)
			p.staged_path = ""
		}
		p.staged_ready = false
		sync.unlock(&p.mutex)
		mf.close(&old_reader)

		if !has_request {
			delete(old_argb)
			delete(path)
			continue
		}

		local: mf.Reader
		opened, open_err := mf.open(&local, path, u32(max(width, 2)))
		if !opened {
			diag_log("player_stage_worker open failed: %s", open_err)
			if open_err != "" {
				delete(open_err)
			}
			mf.close(&local)
			delete(old_argb)
			delete(path)
			continue
		}
		info := mf.info(&local)
		out_w := int(info.Out_W)
		out_h := int(info.Out_H)
		fps := info.Fps_D > 0 ? f64(info.Fps_N) / f64(info.Fps_D) : 30
		resize(&old_argb, out_w * out_h)
		seek_ok := mf.seek(&local, max(target - playback_config.start_backoff, 0))
		half_frame := 0.5 / max(fps, f64(1))
		skip_until := target - min(playback_config.start_backoff, half_frame)
		frame_pts := 0.0
		frame_dur := 0.0
		frame_ok := false
		if seek_ok {
			for _ in 0 ..< 240 {
				pts, dur, read_ok := mf.read_next_argb(&local, old_argb[:])
				if !read_ok {
					break
				}
				seconds := f64(pts) / 1e7
				if seconds < skip_until {
					continue
				}
				frame_pts = seconds
				frame_dur = dur > 0 ? f64(dur) / 1e7 : 1 / max(fps, f64(1))
				frame_ok = true
				break
			}
		}
		if !frame_ok {
			diag_log("player_stage_worker could not read a frame from %s", path)
			mf.close(&local)
			delete(old_argb)
			delete(path)
			continue
		}

		sync.lock(&p.mutex)
		p.staged_reader = local
		p.staged_path = strings.clone(path)
		p.staged_target = target
		p.staged_out_w = out_w
		p.staged_out_h = out_h
		p.staged_fps = fps
		p.staged_argb = old_argb
		p.staged_pts = frame_pts
		p.staged_dur = frame_dur
		p.staged_ready = true
		drops := p.stat_drops
		sync.unlock(&p.mutex)
		cut_timing_mark("player.staged target=%.3f pts=%.3f drops=%d", target, frame_pts, drops)
		delete(path)
	}

	sync.lock(&p.mutex)
	mf.close(&p.staged_reader)
	if p.staged_path != "" {
		delete(p.staged_path)
		p.staged_path = ""
	}
	p.staged_ready = false
	sync.unlock(&p.mutex)
	diag_log("player_stage_worker stopped")
}

player_node_frame :: proc "c" (_: rawptr, node: ^bui.BKNode) {
	context = runtime.default_context()
	player.frame_calls += 1
	player_update()
	if player_error() {
		return
	}
	if player.playing {
		if player.win != nil {
			bui.BK_window_request_frame(player.win, 1)
		}
		bui.BK_custom_request_frame(node, 0)
	}
}

player_node_draw :: proc "c" (_: rawptr, node: ^bui.BKNode, r: ^bui.BuiRaster, _: [^]c.int) {
	context = runtime.default_context()
	player.draw_calls += 1
	if !player.presented_valid || player.presenting < 0 {
		return
	}
	slot := &player.slots[player.presenting]
	if len(slot.argb) == 0 {
		return
	}
	rect: [4]c.int
	bui.BK_node_rect(node, &rect[0])
	if editor.scrub_shown {
		return
	}
	w := f32(rect[2])
	h := f32(rect[3])
	if w <= 0 || h <= 0 {
		return
	}
	black := [4]f32{0, 0, 0, 1}
	bui.BUI_raster_fill_rect(r, f32(rect[0]), f32(rect[1]), w, h, &black[0])

	aspect := f32(slot.w) / f32(slot.h)
	if slot.w <= 0 || slot.h <= 0 {
		return
	}
	draw_w := w
	draw_h := w / aspect
	if draw_h > h {
		draw_h = h
		draw_w = h * aspect
	}
	x := f32(rect[0]) + (w - draw_w) * 0.5
	y := f32(rect[1]) + (h - draw_h) * 0.5
	pixmap := bui.BuiPixmap {
		px = cast([^]u32)raw_data(slot.argb),
		w = c.int(slot.w),
		h = c.int(slot.h),
		key = slot.seq,
		format = bui.BUI_PIXMAP_ARGB,
		stream = PLAYER_STREAM,
	}
	bui.BUI_raster_image(r, x, y, draw_w, draw_h, &pixmap, nil, 1, 0)
}

player_update :: proc() {
	if player.frame_calls % 120 == 0 {
		diag_log(
			"player_update playing=%v valid=%v stale=%v presented=%.3f q=%d clock=%.3f audioPending=%v audioActive=%v",
			player.playing,
			player.presented_valid,
			player.presented_stale,
			player.presented_pts,
			player.q_len,
			player.clock,
			editor.audio_pending_start,
			preview_audio_active(),
		)
	}
	if player.playing && player.frame_calls % 120 == 0 {
		diag_window_state(player.win)
	}
	if player_error() {
		player.seek_pending = false
		return
	}
	selected := false
	if player.playing {
		editor_sync_playhead()
		path := ""
		target := 0.0
		speed := 1.0
		now := time.tick_now()
		if player.render_valid {
			delta := time.duration_seconds(time.tick_since(player.render_last))
			if delta > 0.0005 && delta < 0.1 {
				if player.render_period <= 0 {
					player.render_period = delta
				} else {
					player.render_period = player.render_period * 0.9 + delta * 0.1
				}
			}
		}
		player.render_last = now
		player.render_valid = true
		if editor_player_target(&path, &target, &speed) {
			if editor.audio_pending_start {
				player.smooth_pts = target
				player.smooth_tick = now
				player.smooth_valid = true
			} else if !player.smooth_valid || player.target_path != path {
				player.smooth_pts = target
				player.smooth_tick = now
				player.smooth_valid = true
			} else {
				delta := time.duration_seconds(time.tick_since(player.smooth_tick))
				player.smooth_tick = now
				smooth := Playback_Clock{pts = player.smooth_pts, valid = true}
				playback_clock_step(&smooth, delta, target, speed, playback_config)
				player.smooth_pts = smooth.pts
			}
			player_follow(path, target, speed)
			player.clock = player.smooth_pts
			selected = player_select(player.clock, true)
		}
	} else {
		player.smooth_valid = false
		player.clock = player.paused_target
		selected = player_select(player.clock, false)
	}
	if selected {
		bui.BK_node_invalidate(player.node)
	}
	if player.playing {
		if editor.audio_pending_start && preview_audio_eof() && preview_audio_buffered_seconds() <= 0 {
			editor.audio_pending_start = false
		}
		if editor.audio_pending_start {
			elapsed := time.since(editor.play_started)
			ready := player.presented_valid &&
				abs(player.presented_pts - player.paused_target) < 0.15 &&
				(preview_audio_buffered_seconds() >= PREVIEW_AUDIO_PREBUFFER || preview_audio_eof())
			if (ready && elapsed > 50 * time.Millisecond) ||
			   elapsed > 500 * time.Millisecond {
				if preview_audio_start_at(editor.playhead) || elapsed > 500 * time.Millisecond {
					editor.audio_pending_start = false
				}
			}
		}
		if time.since(editor.last_label) > 100 * time.Millisecond {
			editor_update_labels()
		}
		if time.since(editor.last_timeline) > 16 * time.Millisecond {
			editor.last_timeline = time.now()
			if editor.timeline_node != nil {
				bui.BK_node_invalidate(editor.timeline_node)
			}
		}
	}
}

player_worker :: proc(t: ^thread.Thread) {
	context = runtime.default_context()
	p := cast(^Player)t.data
	if p == nil {
		return
	}
	ok, err := mf.thread_init()
	if !ok {
		fmt.eprintln("player: Media Foundation unavailable:", err)
		diag_log("player_worker MF unavailable: %s", err)
		delete(err)
		sync.atomic_store(&p.source_error, true)
		return
	}
	defer mf.thread_shutdown()
	diag_log("player_worker started")

	for !bool(sync.atomic_load(&p.stop)) {
		sync.lock(&p.mutex)

		for !bool(sync.atomic_load(&p.stop)) && !p.request_open && !p.request_seek &&
		   !p.request_switch &&
		   (p.source_eof || p.q_len >= PLAYER_SLOTS - 1 || (!p.playing && !p.seek_pending)) {
			sync.cond_wait(&p.cond, &p.mutex)
		}
		if bool(sync.atomic_load(&p.stop)) {
			sync.unlock(&p.mutex)
			break
		}

		gen := p.generation
		open_requested := p.request_open
		seek_requested := p.request_seek
		switch_requested := p.request_switch
		path := ""
		target := p.request_target
		width := p.out_w
		if switch_requested {
			p.request_switch = false
			p.request_open = false
			p.request_seek = false
			p.source_eof = false
			p.read_failures = 0
			p.opening = false
			switch_path := p.request_switch_path
			p.request_switch_path = ""
			if p.staged_ready {
				// The staged reader and its decoded frame are handed to this
				// worker; the stage thread only publishes and never touches them
				// again until the next request.
				old_reader := p.reader
				p.reader = p.staged_reader
				p.staged_reader = {}
				if p.source_path != "" {
					delete(p.source_path)
				}
				p.source_path = p.staged_path
				p.staged_path = ""
				p.out_w = p.staged_out_w
				p.out_h = p.staged_out_h
				p.fps = p.staged_fps
				for i in 0 ..< PLAYER_SLOTS {
					resize(&p.slots[i].argb, p.out_w * p.out_h)
				}
				slot_index := -1
				if p.free_len > 0 {
					slot_index = p.free_slots[p.free_len - 1]
					p.free_len -= 1
				}
				if slot_index >= 0 {
					slot_argb := p.slots[slot_index].argb
					p.slots[slot_index].argb = p.staged_argb
					p.staged_argb = slot_argb
					slot := &p.slots[slot_index]
					slot.pts = p.staged_pts
					slot.dur = p.staged_dur
					slot.w = p.out_w
					slot.h = p.out_h
					slot.seq = 0
					p.queue[(p.q_head + p.q_len) % PLAYER_SLOTS] = slot_index
					p.q_len += 1
					p.frame_duration = slot.dur > 0 ? slot.dur : 1 / max(p.fps, f64(1))
				}
				p.staged_ready = false
				p.staged_pts = 0
				p.staged_dur = 0
				p.skip_until = -1e30
				p.seek_pending = false
				p.source_open = true
				sync.atomic_store(&p.source_error, false)
				p.stat_seeks += 1
				queued := p.q_len
				drops := p.stat_drops
				sync.cond_broadcast(&p.cond)
				sync.unlock(&p.mutex)
				mf.close(&old_reader)
				delete(switch_path)
				cut_timing_mark("player.switched queued=%d drops=%d", queued, drops)
				continue
			}
			p.request_open = true
			p.request_path = switch_path
			p.out_w = p.request_switch_width
			sync.cond_broadcast(&p.cond)
			sync.unlock(&p.mutex)
			cut_timing_mark("player.switch_fallback")
			continue
		}
		if open_requested {
			path = p.request_path
			p.request_path = ""
			p.request_open = false
			p.request_seek = false
			p.source_eof = false
			p.opening = true
			p.read_failures = 0
		} else if seek_requested {
			p.request_seek = false
			p.source_eof = false
			p.read_failures = 0
		} else if p.free_len == 0 || p.q_len >= PLAYER_SLOTS - 1 {
			sync.unlock(&p.mutex)
			continue
		}
		slot_index := p.free_slots[p.free_len - 1]
		p.free_len -= 1
		sync.unlock(&p.mutex)

		if open_requested {
			diag_log("player_worker open %s", path)
			close_start := time.tick_now()
			mf.close(&p.reader)
			cut_timing_span("player.close", close_start)
			if width <= 0 {
				width = PLAYER_WIDTH
			}
			open_start := time.tick_now()
			opened, open_err := mf.open(&p.reader, path, u32(width))
			cut_timing_span("player.open", open_start)
			diag_log(
				"player_worker open %v in %.1f ms",
				opened,
				time.duration_milliseconds(time.tick_since(open_start)),
			)
			if !opened {
				if open_err != "" {
					fmt.eprintln("player: cannot open preview source:", open_err)
					delete(open_err)
				}
				delete(path)
				sync.lock(&p.mutex)
				p.opening = false
				sync.atomic_store(&p.source_error, true)
				p.free_slots[p.free_len] = slot_index
				p.free_len += 1
				sync.unlock(&p.mutex)
				continue
			}
			info := mf.info(&p.reader)
			sync.lock(&p.mutex)
			if p.generation != gen {
				p.opening = false
				sync.unlock(&p.mutex)
				mf.close(&p.reader)
				delete(path)
				sync.lock(&p.mutex)
				p.free_slots[p.free_len] = slot_index
				p.free_len += 1
				sync.unlock(&p.mutex)
				continue
			}
			if p.source_path != "" {
				delete(p.source_path)
			}
			p.source_path = strings.clone(path)
			delete(path)
			p.source_open = true
			p.opening = false
			sync.atomic_store(&p.source_error, false)
			p.out_w = int(info.Out_W)
			p.out_h = int(info.Out_H)
			p.fps = info.Fps_D > 0 ? f64(info.Fps_N) / f64(info.Fps_D) : 30
			for i in 0 ..< PLAYER_SLOTS {
				resize(&p.slots[i].argb, p.out_w * p.out_h)
				p.slots[i].seq = 0
			}
			sync.unlock(&p.mutex)
		}

		if open_requested || seek_requested {
			diag_log("player_worker seek %.3f", target)
			seek_start := time.tick_now()
			seeked := mf.seek(&p.reader, max(target - playback_config.start_backoff, 0))
			cut_timing_span("player.seek", seek_start)
			diag_log(
				"player_worker seek %v in %.1f ms",
				seeked,
				time.duration_milliseconds(time.tick_since(seek_start)),
			)
			if !seeked {
				sync.lock(&p.mutex)
				p.skip_until = -1e30
				p.seek_pending = false
				p.free_slots[p.free_len] = slot_index
				p.free_len += 1
				sync.unlock(&p.mutex)
				continue
			}
			half_frame := 0.5 / max(p.fps, f64(1))
			p.skip_until = target - min(playback_config.start_backoff, half_frame)
		}

		first_after_control := open_requested || seek_requested
		start := time.tick_now()
		pts, dur, read_ok := mf.read_next_argb(&p.reader, p.slots[slot_index].argb[:])
		elapsed_ms := time.duration_milliseconds(time.tick_since(start))
		if elapsed_ms > 60 || !read_ok {
			diag_log(
				"player_worker read ok=%v in %.1f ms pts=%.3f",
				read_ok,
				elapsed_ms,
				f64(pts)/1e7,
			)
		}
		if first_after_control {
			if read_ok {
				cut_timing_mark("player.first_read %.2f ms pts=%.3f", elapsed_ms, f64(pts)/1e7)
			} else {
				cut_timing_mark("player.first_read_failed %.2f ms", elapsed_ms)
			}
		}
		if !read_ok {
			sync.lock(&p.mutex)
			p.source_eof = true
			p.seek_pending = false
			p.read_failures += 1
			if p.read_failures >= 8 {
				sync.atomic_store(&p.source_error, true)
			}
			p.free_slots[p.free_len] = slot_index
			p.free_len += 1
			sync.unlock(&p.mutex)
			time.sleep(2 * time.Millisecond)
			continue
		}
		player_record_decode(elapsed_ms)
		p.read_failures = 0

		pts_seconds := f64(pts) / 1e7
		if pts_seconds < p.skip_until {
			sync.lock(&p.mutex)
			p.free_slots[p.free_len] = slot_index
			p.free_len += 1
			sync.unlock(&p.mutex)
			continue
		}
		p.skip_until = -1e30

		sync.lock(&p.mutex)
		if p.generation != gen {
			p.free_slots[p.free_len] = slot_index
			p.free_len += 1
			sync.unlock(&p.mutex)
			continue
		}
		slot := &p.slots[slot_index]
		slot.pts = pts_seconds
		slot.dur = dur > 0 ? f64(dur) / 1e7 : 1 / max(p.fps, f64(1))
		slot.w = p.out_w
		slot.h = p.out_h
		p.queue[(p.q_head + p.q_len) % PLAYER_SLOTS] = slot_index
		p.q_len += 1
		if first_after_control {
			cut_timing_mark("player.first_queued pts=%.3f", pts_seconds)
		}
		p.stat_queue_max = max(p.stat_queue_max, p.q_len)
		sync.cond_broadcast(&p.cond)
		sync.unlock(&p.mutex)
	}
}
