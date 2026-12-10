package main

import "core:c"
import "core:fmt"
import "core:time"

import "base:runtime"

import "bui"
import "composite"
import "media"
import "mf"
import "model"
import "playback_engine"
import "preview_policy"
import "preview_transition"
import "render"
import "render_gpu"
import "scene"



playback_config := model.DEFAULT_PLAYBACK_CONFIG
preview_width_cap: int
preview_quality: preview_policy.Quality = .Full
preview_quality_active: preview_policy.Quality = .Full
cut_timing_enabled: bool
cut_timing_known: bool
cut_timing_origin: time.Tick
cut_timing_origin_set: bool
player_stage_enabled: bool = true
player_error_shown: bool

player_configure :: proc(
	playback: model.Playback_Config,
	preview_width: int,
	quality: preview_policy.Quality,
	stage: bool,
	cut_timing: bool,
) {
	playback_config = playback
	preview_width_cap = preview_width
	preview_quality = quality
	player_stage_enabled = stage
	cut_timing_enabled = cut_timing
	cut_timing_known = true
}

player_set_preview_quality :: proc(quality: preview_policy.Quality) {
	preview_quality = quality
}

player_preview_width :: proc(src_w, src_h: int) -> int {
	box_w, box_h := editor_preview_box()
	width := preview_policy.preview_width(
		src_w,
		src_h,
		preview_width_cap,
		box_w,
		box_h,
		preview_quality_active,
	)
	return preview_policy.zoom_ceiling_width(
		width,
		src_w,
		scene.timeline_max_zoom(&editor.timeline),
		preview_quality_active,
	)
}

player_preview_source :: proc(path: string) -> (proxy: string, w, h: int, ok: bool) {
	for &source in editor.timeline.sources {
		if source.path == path {
			if source.proxy_path == "" {
				return "", 0, 0, false
			}
			return source.proxy_path, source.proxy_w, source.proxy_h, true
		}
	}
	return "", 0, 0, false
}

player_proxy_unavailable :: proc(path: string) {
	if player_error_shown {
		return
	}
	player_error_shown = true
	if proxy_job_active() && proxy_job.source_path == path {
		set_status("Generating a proxy preview for this source…")
		return
	}
	set_status("This source needs a proxy preview that is not available")
}

cut_timing_on :: proc() -> bool {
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

Player_Cell :: struct {
	mf:     mf.Reader,
	reader: playback_engine.Reader,
}

// The scrub overlay decodes the program frame outside the player's queue, so a
// draw can substitute it for the program layer's texture while the rest of the
// composed graph (upper layers, effects, zoom) stays the one player path.
Program_Override :: struct {
	texture: rawptr,
	width:   int,
	height:  int,
}

Composed_Stats :: struct {
	layers:               int,
	composite_draws:      int,
	effect_draws:         int,
	program_draws:        int,
	program_effect_draws: int,
	program_override:     int,
}

// Why a composed draw did not produce a target. The scrub overlay reports the
// real reason instead of always blaming the GPU.
Composed_Failure :: enum u8 {
	None,
	No_Device,
	No_Source,
	No_Graph,
	No_Render,
}

Player :: struct {
	node: ^bui.BKNode,
	win:  ^bui.BKWindow,
	engine: playback_engine.Engine,
	tick_origin: time.Tick,
	tick_origin_set: bool,
	render_last: f64,
	render_valid: bool,
	render_period: f64,
	frame_calls: u64,
	draw_calls: u64,
	gpu_draws: u64,
	layer_draws: u64,
	layer_draws_max: int,
	composite_draws: u64,
	effect_draws: u64,
	composed_frames: u64,
	composed_fallbacks: u64,
	layer_plan_max: int,
	reader_cells: [2]^Player_Cell,
	compositor: composite.Service,
	composite_cells: [composite.FOLLOWERS]^Player_Cell,
	spec:           scene.Draw_Spec,
	spec_output:     f64,
	published_frame: scene.Frame,
	published_scrub: bool,
	last_composed:   Composed_Stats,
	composed_failure: Composed_Failure,
	frame_program:   int,
	cover_count:     int,
	cover_missing:   int,
	cover_keys:      [composite.FOLLOWERS]composite.Layer_Key,
	program_layer:  scene.Layer,
	program_valid:  bool,
	zoom_cache:     scene.Zoom_Cache,
	zoom_active:    bool,
	zoom_scale_max: f64,
	zoom_centre_min: f64,
	zoom_centre_max: f64,
	zoom_draws: u64,
	zoom_src_min: f64,
	composite_error_shown: bool,
	pin_error_shown: bool,
	render_device: ^render_gpu.Device,
	render_target: render_gpu.Target,
	render_target_valid: bool,
	render_key: u64,
	transition: preview_transition.State,
	transition_capture: render_gpu.Capture,
	render_error_shown: bool,
	render_error_pending: bool,
	initialized: bool,
	hold_clock: bool,
	opened_without_box: bool,
	last_box_w: int,
	last_box_h: int,
}

player: Player

Player_Stats :: playback_engine.Stats

Player_Class: bui.BKCustomClass

// ---------------------------------------------------------------------------
// Media Foundation reader adapter

mf_reader_open :: proc(data: rawptr, path: string, out_w: u32) -> (bool, media.Error) {
	reader := cast(^mf.Reader)data
	opened, err := mf.open(reader, path, out_w)
	if !opened {
		if err == "" {
			return false, media.make_error("Media Foundation rejected the source")
		}
		fmt.eprintln("preview: Media Foundation unavailable:", err)
		result := media.make_error("%s", err)
		delete(err)
		return false, result
	}
	info := mf.info(reader)
	width := int(info.Out_W)
	height := int(info.Out_H)
	if width <= 0 || height <= 0 {
		mf.close(reader)
		return false, media.make_error("Media Foundation returned no frame size")
	}
	probe := make([]u32, width * height)
	defer delete(probe)
	if _, _, ok := mf.read_next_argb(reader, probe); !ok || reader.unsupported {
		fmt.eprintln("preview: Media Foundation cannot decode the source")
		mf.close(reader)
		return false, media.make_error("Media Foundation cannot decode %s", path)
	}
	return true, {}
}

mf_reader_info :: proc(data: rawptr) -> media.Info {
	info := mf.info(cast(^mf.Reader)data)
	fps := info.Fps_D > 0 ? f64(info.Fps_N) / f64(info.Fps_D) : 30
	return {
		out_w = int(info.Out_W),
		out_h = int(info.Out_H),
		fps = fps,
		hardware = true,
	}
}

mf_reader_seek :: proc(data: rawptr, seconds: f64) -> bool {
	return mf.seek(cast(^mf.Reader)data, seconds)
}

mf_reader_read :: proc(data: rawptr, dst: []u32) -> (pts, dur: i64, ok: bool) {
	return mf.read_next_argb(cast(^mf.Reader)data, dst)
}

mf_reader_read_texture :: proc(data: rawptr, _: []u32, texture: rawptr) -> (pts, dur: i64, ok: bool) {
	return mf.read_next_texture(cast(^mf.Reader)data, texture)
}

mf_reader_read_at_texture :: proc(
	data: rawptr,
	seconds: f64,
	_: []u32,
	texture: rawptr,
) -> (
	pts, dur: i64,
	ok: bool,
) {
	return mf.read_frame_texture(cast(^mf.Reader)data, seconds, texture)
}

mf_texture_create :: proc(width, height: int) -> rawptr {
	return mf.frame_texture_create(width, height)
}

mf_texture_destroy :: proc(texture: rawptr, key: u64) {
	render_gpu.forget_texture(player.render_device, texture)
	bui.BUI_image_forget(key)
	mf.frame_texture_destroy(texture)
}

composite_texture_create :: proc(_: rawptr, width, height: int) -> rawptr {
	return mf.frame_texture_create(width, height)
}

composite_texture_destroy :: proc(_: rawptr, texture: rawptr, _: u64) {
	render_gpu.forget_texture(player.render_device, texture)
	mf.frame_texture_destroy(texture)
}

mf_reader_close :: proc(data: rawptr) {
	mf.close(cast(^mf.Reader)data)
}

mf_reader_eof :: proc(data: rawptr) -> bool {
	reader := cast(^mf.Reader)data
	return reader.eos && !reader.error
}

mf_reader :: proc(cell: ^mf.Reader) -> media.Source {
	return {
		data = rawptr(cell),
		open = mf_reader_open,
		info = mf_reader_info,
		seek = mf_reader_seek,
		read = mf_reader_read,
		read_texture = mf_reader_read_texture,
		read_at_texture = mf_reader_read_at_texture,
		eof = mf_reader_eof,
		close = mf_reader_close,
	}
}

player_cell_reader :: proc(cell: ^Player_Cell) -> playback_engine.Reader {
	cell.reader = mf_reader(&cell.mf)
	return cell.reader
}

mf_thread_init :: proc() -> (bool, string) {
	mf.set_context_class(.Program)
	return mf.thread_init()
}

mf_composite_thread_init :: proc() -> (bool, string) {
	mf.set_context_class(.Composite)
	return mf.thread_init()
}

mf_thread_shutdown :: proc() {
	mf.thread_shutdown()
}

// ---------------------------------------------------------------------------
// Lifecycle

player_init :: proc(win: ^bui.BKWindow) {
	if player.initialized {
		player.win = win
		return
	}
	player.win = win
	player.tick_origin = time.tick_now()
	player.tick_origin_set = true
	player.zoom_centre_min = 1
	player.zoom_src_min = 1
	for index in 0 ..< 2 {
		cell := new(Player_Cell)
		_ = player_cell_reader(cell)
		player.reader_cells[index] = cell
	}
	budget := frame_budget_get()
	playback_engine.init(
		&player.engine,
		playback_config,
		player_stage_enabled,
		player.reader_cells[0].reader,
		player.reader_cells[1].reader,
		{
			thread_init = mf_thread_init,
			thread_shutdown = mf_thread_shutdown,
			texture_create = mf_texture_create,
			texture_destroy = mf_texture_destroy,
		},
		budget,
	)
	readers: [composite.FOLLOWERS]media.Source
	for index in 0 ..< composite.FOLLOWERS {
		cell := new(Player_Cell)
		_ = player_cell_reader(cell)
		player.composite_cells[index] = cell
		readers[index] = cell.reader
	}
	composite.init(
		&player.compositor,
		readers,
		{
			thread_init = mf_composite_thread_init,
			thread_shutdown = mf_thread_shutdown,
			texture_create = composite_texture_create,
			texture_destroy = composite_texture_destroy,
		},
		budget,
	)
	player.initialized = true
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
	if !player.initialized {
		return
	}
	playback_engine.start(&player.engine)
	_ = composite.start(&player.compositor)
}

player_shutdown :: proc() {
	if player.initialized {
		playback_engine.shutdown(&player.engine)
		composite.shutdown(&player.compositor)
	}
	player_shutdown_render()
	for index in 0 ..< 2 {
		if cell := player.reader_cells[index]; cell != nil {
			free(cell)
			player.reader_cells[index] = nil
		}
	}
	for index in 0 ..< composite.FOLLOWERS {
		if cell := player.composite_cells[index]; cell != nil {
			free(cell)
			player.composite_cells[index] = nil
		}
	}
	player.node = nil
	player.win = nil
	player.initialized = false
	scene.zoom_cache_destroy(&player.zoom_cache)
	player.zoom_active = false
	player.spec = {}
	player.render_valid = false
	player.render_period = 0
	player.program_valid = false
	player_error_shown = false
	player.composite_error_shown = false
	player.pin_error_shown = false
	player.opened_without_box = false
	player.last_box_w = 0
	player.last_box_h = 0
}

player_shutdown_render :: proc() {
	if player.render_key != 0 {
		bui.BUI_image_forget(player.render_key)
		player.render_key = 0
	}
	if player.render_device != nil {
		if player.render_target_valid {
			render_gpu.release(player.render_device, player.render_target)
		}
		player.render_target = {}
		player.render_target_valid = false
		player_end_transition()
		render_gpu.close(player.render_device)
		player.render_device = nil
	}
	player.render_error_shown = false
}

// ---------------------------------------------------------------------------
// Control

player_play :: proc(path: string, source_time: f64, speed: f64) -> bool {
	if !player.initialized {
		return false
	}
	player_error_shown = false
	proxy, proxy_w, proxy_h, proxy_ok := player_preview_source(path)
	if !proxy_ok {
		player_proxy_unavailable(path)
		return false
	}
	player_end_transition()
	player_start()
	preview_quality_active = preview_quality
	player_resolve_playhead_zoom()
	box_w, box_h := editor_preview_box()
	player.opened_without_box = box_w <= 0 || box_h <= 0
	playback_engine.play(&player.engine, proxy, source_time, speed, player_preview_width(proxy_w, proxy_h))
	if player.node != nil {
		if player.win != nil && playback_engine.playing(&player.engine) {
			bui.BK_window_request_frame(player.win, 1)
		}
		bui.BK_custom_request_frame(player.node, 0)
		bui.BK_node_invalidate(player.node)
	}
	return true
}

player_pause :: proc() {
	if !player.initialized {
		return
	}
	player_end_transition()
	playback_engine.pause(&player.engine)
}

player_show :: proc(path: string, source_time: f64) -> bool {
	if !player.initialized {
		return false
	}
	player_error_shown = false
	proxy, proxy_w, proxy_h, proxy_ok := player_preview_source(path)
	if !proxy_ok {
		player_proxy_unavailable(path)
		return false
	}
	player_end_transition()
	player_start()
	preview_quality_active = preview_quality
	player_resolve_playhead_zoom()
	box_w, box_h := editor_preview_box()
	player.opened_without_box = box_w <= 0 || box_h <= 0
	playback_engine.show(&player.engine, proxy, source_time, player_preview_width(proxy_w, proxy_h))
	if player.node != nil {
		bui.BK_custom_request_frame(player.node, 0)
		bui.BK_node_invalidate(player.node)
	}
	if player.win != nil {
		bui.BK_window_timer(player.win, 16)
	}
	return true
}

player_switch :: proc(path: string, source_time: f64, speed: f64) -> bool {
	if !player.initialized {
		return false
	}
	player_error_shown = false
	proxy, proxy_w, proxy_h, proxy_ok := player_preview_source(path)
	if !proxy_ok {
		player_proxy_unavailable(path)
		return false
	}
	preview_quality_active = preview_quality
	player_resolve_playhead_zoom()
	switched := playback_engine.switch_to(&player.engine, proxy, source_time, speed, player_preview_width(proxy_w, proxy_h))
	if switched && player.node != nil {
		bui.BK_custom_request_frame(player.node, 0)
		bui.BK_node_invalidate(player.node)
	}
	return switched
}

player_stage :: proc(path: string, target: f64) {
	if !player.initialized {
		return
	}
	proxy, proxy_w, proxy_h, proxy_ok := player_preview_source(path)
	if !proxy_ok {
		player_proxy_unavailable(path)
		return
	}
	preview_quality_active = preview_quality
	player_resolve_playhead_zoom()
	playback_engine.stage(&player.engine, proxy, target, player_preview_width(proxy_w, proxy_h))
}

player_clear :: proc() {
	if !player.initialized {
		return
	}
	player_end_transition()
	player_error_shown = false
	playback_engine.clear(&player.engine)
	composite.release_all(&player.compositor)
	player.published_scrub = false
	player.published_frame = {}
	player.cover_count = 0
	player.cover_missing = 0
	player_drop_zoom()
	player.opened_without_box = false
	player.last_box_w = 0
	player.last_box_h = 0
}

player_live_readers :: proc() -> int {
	if !player.initialized {
		return 0
	}
	return playback_engine.live_readers(&player.engine)
}

player_composite_readers :: proc() -> int {
	if !player.initialized {
		return 0
	}
	return composite.stats(&player.compositor).readers
}

player_composite_reads :: proc() -> int {
	if !player.initialized {
		return 0
	}
	return composite.stats(&player.compositor).reads
}

player_staged_ready :: proc(path: string, target: f64) -> bool {
	if !player.initialized {
		return false
	}
	proxy, _, _, proxy_ok := player_preview_source(path)
	if !proxy_ok {
		player_proxy_unavailable(path)
		return false
	}
	return playback_engine.staged_ready(&player.engine, proxy, target)
}

player_presented_time :: proc() -> f64 {
	if !player.initialized {
		return 0
	}
	return playback_engine.presented_time(&player.engine)
}

player_has_frame :: proc() -> bool {
	if !player.initialized {
		return false
	}
	return playback_engine.has_frame(&player.engine)
}

player_error :: proc() -> bool {
	if !player.initialized {
		return false
	}
	return playback_engine.failed(&player.engine)
}

player_playing :: proc() -> bool {
	if !player.initialized {
		return false
	}
	return playback_engine.playing(&player.engine)
}

player_seek_pending :: proc() -> bool {
	if !player.initialized {
		return false
	}
	return playback_engine.seek_pending(&player.engine)
}

player_stats_reset :: proc() {
	if !player.initialized {
		return
	}
	playback_engine.reset_stats(&player.engine)
	composite.reset_stats(&player.compositor)
	player.layer_draws = 0
	player.layer_draws_max = 0
	player.composite_draws = 0
	player.effect_draws = 0
	player.composed_frames = 0
	player.composed_fallbacks = 0
	player.layer_plan_max = 0
	player.zoom_scale_max = 0
	player.zoom_centre_min = 1
	player.zoom_centre_max = 0
	player.zoom_draws = 0
	player.zoom_src_min = 1
	preview_transition.reset_stats(&player.transition)
}

// Resets only the composite counters, so a scrub's serves and cancels measure
// the drag and not the preview frames before it.
player_composite_stats_reset :: proc() {
	if player.initialized {
		composite.reset_stats(&player.compositor)
	}
}

player_stats :: proc() -> Player_Stats {
	if !player.initialized {
		return {}
	}
	return playback_engine.stats(&player.engine)
}

player_interval_percentile :: proc(fraction: f64) -> f64 {
	if !player.initialized {
		return 0
	}
	return playback_engine.interval_percentile(&player.engine, fraction)
}

player_fps :: proc() -> f64 {
	if !player.initialized {
		return 0
	}
	return playback_engine.frames_per_second(&player.engine)
}

player_frame_seconds :: proc() -> f64 {
	if !player.initialized {
		return 0
	}
	return playback_engine.frame_seconds(&player.engine)
}

player_render_period :: proc() -> f64 {
	return player.render_period
}

// ---------------------------------------------------------------------------
// Frame update

player_now :: proc() -> f64 {
	if !player.tick_origin_set {
		player.tick_origin = time.tick_now()
		player.tick_origin_set = true
	}
	return time.duration_seconds(time.tick_since(player.tick_origin))
}

player_target :: proc() -> f64 {
	return playback_engine.paused_target(&player.engine)
}

player_hold_clock :: proc(hold: bool) {
	player.hold_clock = hold
}

player_update :: proc() {
	if !player.initialized {
		return
	}
	if player.render_error_pending {
		player.render_error_pending = false
		set_status("Preview compositing needs a hardware GPU render core")
	}
	if player.frame_calls % 120 == 0 {
		diag_log(
			"player_update playing=%v valid=%v stale=%v presented=%.3f clock=%.3f audioPending=%v audioActive=%v",
			player_playing(),
			playback_engine.presented_valid(&player.engine),
			playback_engine.presented_stale(&player.engine),
			player_presented_time(),
			playback_engine.clock_time(&player.engine),
			player.hold_clock,
			preview_audio_active(),
		)
	}
	if player_error() {
		if !player_error_shown {
			player_error_shown = true
			set_status("This source needs a hardware decoder that is not available")
		}
		return
	}
	playing := player_playing()
	now := player_now()
	if playing {
		if player.render_valid {
			delta := now - player.render_last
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
	} else {
		player.render_valid = false
	}

	selected := false
	if playing {
		if layer, has_layer := editor_player_layer(); has_layer {
			source := &editor.timeline.sources[layer.source]
			proxy, _, _, proxy_ok := player_preview_source(source.path)
			if !proxy_ok {
				player_proxy_unavailable(source.path)
				return
			}
			selected = playback_engine.update(
				&player.engine,
				now,
				proxy,
				layer.source_time,
				layer.speed,
				player.hold_clock,
			)
			player.program_layer = layer
			player.program_valid = true
		} else {
			player.program_valid = false
		}
	} else {
		player.program_valid = false
		selected = playback_engine.update(&player.engine, now, "", 0, 1, false)
	}
	player_publish_composite(playing)
	box_w, box_h := editor_preview_box()
	box_changed := box_w != player.last_box_w || box_h != player.last_box_h
	player.last_box_w = box_w
	player.last_box_h = box_h
	player_retarget_width(!playing && !box_changed)
	if selected && player.node != nil {
		bui.BK_node_invalidate(player.node)
	}
}

// Lines the other visible media tracks up with the frame the program decoder
// presents, so every layer draws the same output time.
player_publish_composite :: proc(playing: bool) {
	composite.collect_retired(&player.compositor)
	scrubbing := editor.scrub_shown || editor.scrubbing
	output := editor.playhead
	if scrubbing {
		output = editor.scrub_time
	} else if playing && player.program_valid &&
	   playback_engine.presented_valid(&player.engine) &&
	   !playback_engine.presented_stale(&player.engine) {
		if mapped, ok := scene.layer_output_time(
			&editor.timeline,
			player.program_layer,
			playback_engine.presented_time(&player.engine),
		); ok {
			output = mapped
		}
	}
	program_track := -1
	if scrubbing {
		if track, ok := scene.program_track(&editor.timeline); ok {
			program_track = track
		}
	} else if program, program_found := editor_player_layer(); program_found {
		program_track = program.track
	}
	spec: scene.Draw_Spec
	if scrubbing {
		spec = scene.draw_spec(
			&editor.timeline,
			output,
			program_track,
			&editor.scrub_zoom,
			0,
			0,
			0,
			0,
		)
	} else {
		spec = player_resolve_zoom(output, program_track)
	}
	if !spec.valid {
		player.spec.valid = false
		player.published_scrub = false
		player.cover_count = 0
		if !scrubbing {
			player_drop_zoom()
		}
		composite.update(&player.compositor, nil)
		return
	}
	// A scrub republishes the same output every tick. Keep the already
	// published spec (and any test adjustment to it) while the timeline frame
	// is unchanged; only the pool is serviced again.
	if scrubbing && player.published_scrub && player.spec.valid &&
	   player.spec_output == output && player.published_frame == spec.frame {
		player_publish_covers(player.published_frame, program_track, true)
		return
	}
	player.spec = spec
	player.spec_output = output
	player.published_frame = spec.frame
	player.published_scrub = scrubbing
	player_publish_covers(spec.frame, program_track, scrubbing)
}

player_publish_covers :: proc(frame: scene.Frame, program_track: int, nearest_first: bool) {
	covers: [composite.FOLLOWERS]composite.Cover
	missing := 0
	count := composite.plan(
		&editor.timeline,
		frame,
		program_track,
		&covers,
		nearest_first,
		&missing,
	)
	for &cover in covers[:count] {
		cover.out_w = player_preview_width(cover.src_w, cover.src_h)
	}
	composite.update(&player.compositor, covers[:count])
	player.cover_count = count
	player.cover_missing = missing
	for index in 0 ..< count {
		player.cover_keys[index] = covers[index].key
	}
	player.frame_program = program_track
	player.layer_plan_max = max(player.layer_plan_max, frame.count)
	if _, failed := composite.failed(&player.compositor); failed && !player.composite_error_shown {
		player.composite_error_shown = true
		set_status("An upper video track needs a hardware decoder that is not available")
	}
	if composite.pin_exhausted(&player.compositor) && !player.pin_error_shown {
		player.pin_error_shown = true
		set_status("An upper video track could not be pinned for preview; a composite texture was not released")
	}
}

// True when every upper layer the published scrub frame planned has a resolved
// composite texture. Tests and the scrub wait loop poll this instead of a
// settling sleep. It reads the covers the plan actually returned, so it stays
// truthful when the frame has more drawable layers than the pool.
player_covers_ready :: proc() -> bool {
	if !player.spec.valid || player.cover_count == 0 {
		return false
	}
	for index in 0 ..< player.cover_count {
		decoded, has_layer := composite.layer(&player.compositor, player.cover_keys[index])
		if has_layer {
			composite.unpin(&player.compositor, decoded.pin)
		}
		if !has_layer {
			return false
		}
	}
	return true
}

// Resolves one draw spec at the published output time. The cache key is the
// program layer plus the region, so the per-frame resolver is allocation-free
// after the first build. The raw view is kept for stats; `draw_spec` gates the
// crop on the active-zoom threshold.
player_resolve_zoom :: proc(output: f64, program_track: int) -> scene.Draw_Spec {
	spec := scene.draw_spec(
		&editor.timeline,
		output,
		program_track,
		&player.zoom_cache,
		0,
		0,
		0,
		0,
	)
	player.zoom_active = scene.zoom_is_active(spec.zoom)
	if player.zoom_active {
		player.zoom_scale_max = max(player.zoom_scale_max, spec.zoom.scale)
		player.zoom_centre_min = min(player.zoom_centre_min, spec.zoom.centre.x)
		player.zoom_centre_max = max(player.zoom_centre_max, spec.zoom.centre.x)
	}
	return spec
}

// Drops the resolved zoom only; the published frame, its validity and the draw
// sizes survive so the next draw can still use them.
player_drop_zoom :: proc() {
	scene.zoom_cache_destroy(&player.zoom_cache)
	player.zoom_active = false
	player.spec.zoom = scene.zoom_identity()
	player.spec.crop, player.spec.crop_active = scene.normalized_crop(player.spec.zoom)
}

// Keeps the draw zoom in step with the playhead without replacing the frame the
// composite published (the two can differ while the program frame is anchored).
player_resolve_playhead_zoom :: proc() {
	if editor.scrubbing {
		return
	}
	program_track := -1
	if program, has_program_found := editor_player_layer(); has_program_found {
		program_track = program.track
	}
	spec := player_resolve_zoom(editor.playhead, program_track)
	if !spec.valid {
		player_drop_zoom()
		return
	}
	player.spec.zoom = spec.zoom
	player.spec.crop = spec.crop
	player.spec.crop_active = spec.crop_active
}

player_retarget_width :: proc(force: bool) {
	if editor.scrubbing || editor.scrub_shown {
		return
	}
	layer, has_layer := editor_player_layer()
	if !has_layer {
		return
	}
	source := &editor.timeline.sources[layer.source]
	_, proxy_w, proxy_h, proxy_ok := player_preview_source(source.path)
	if !proxy_ok {
		return
	}
	box_w, box_h := editor_preview_box()
	layout_settled := player.opened_without_box && box_w > 0 && box_h > 0
	wanted := player_preview_width(proxy_w, proxy_h)
	if playback_engine.resize_width(&player.engine, wanted, force || layout_settled) {
		preview_quality_active = preview_quality
		if box_w > 0 && box_h > 0 {
			player.opened_without_box = false
		}
		if !player_playing() && player.win != nil {
			bui.BK_window_timer(player.win, 16)
		}
	} else if layout_settled {
		player.opened_without_box = false
	}
}

// A live region edit changes the resolved view but not the decoded frame, so a
// frame request is enough to redraw the same texture through the new crop. The
// cache key rebuilds the clusters only when the layer or region changed.
player_zoom_changed :: proc() {
	if !player.initialized {
		return
	}
	player_resolve_playhead_zoom()
	player_retarget_width(!player_playing())
	if player.node != nil {
		bui.BK_custom_request_frame(player.node, 0)
		bui.BK_node_invalidate(player.node)
	}
}

// The scrub drops the zoom while its overlay covers the preview, so the release
// resolves the region at the playhead synchronously: a frame request alone
// would reveal one unzoomed player frame before the redraw.
player_zoom_refresh :: proc() {
	if !player.initialized || player.node == nil {
		return
	}
	player_resolve_playhead_zoom()
	player_retarget_width(!player_playing())
	bui.BK_node_invalidate(player.node)
}

player_node_frame :: proc "c" (_: rawptr, node: ^bui.BKNode) {
	context = runtime.default_context()
	player.frame_calls += 1
	player_update()
	if player_error() {
		return
	}
	if player_playing() {
		if player.win != nil {
			bui.BK_window_request_frame(player.win, 1)
		}
		bui.BK_custom_request_frame(node, 0)
	}
}

player_node_draw :: proc "c" (_: rawptr, node: ^bui.BKNode, r: ^bui.BuiRaster, _: [^]c.int) {
	context = runtime.default_context()
	player.draw_calls += 1
	if editor_scrub_frame_ready() {
		return
	}
	rect: [4]c.int
	bui.BK_node_rect(node, &rect[0])
	if rect[2] <= 0 || rect[3] <= 0 {
		return
	}
	if player_draw_composed(r, rect) {
		return
	}
	if player.spec.valid {
		player.composed_fallbacks += 1
	}
	black := [4]f32{0, 0, 0, 1}
	bui.BUI_raster_fill_rect(r, f32(rect[0]), f32(rect[1]), f32(rect[2]), f32(rect[3]), &black[0])
}

// Captures the outgoing frame once at a cut. The transition's outgoing side is
// frozen at the previous clip's last frame, so one retained copy serves the
// whole window and normal playback never copies.
player_begin_transition :: proc(output: f64) {
	frame, frame_ok := scene.frame_at(&editor.timeline, output)
	if !frame_ok {
		return
	}
	layer, has_layer := editor_program_layer(frame)
	if !has_layer || !layer.transition.active {
		return
	}
	player_end_transition()
	device := player_ensure_render_device()
	if device == nil {
		return
	}
	presented, _, width, height, ready := playback_engine.presented_texture(&player.engine)
	if !ready {
		return
	}
	capture, captured := render_gpu.capture_create(device, presented, width, height)
	if !captured {
		return
	}
	player.transition_capture = capture
	preview_transition.begin(&player.transition, layer, output)
}

// Drops the capture on stop, seek, source change, window end or shutdown.
player_end_transition :: proc() {
	preview_transition.end(&player.transition)
	if player.transition_capture.valid {
		render_gpu.capture_destroy(player.render_device, &player.transition_capture)
	}
	player.transition_capture = {}
}

// The composed path keeps one pool target between frames: the previous target
// is released only after the new frame rendered into a different slot, so a pool
// reuse can never overwrite a texture BUI is still sampling.
player_draw_composed :: proc(
	r: ^bui.BuiRaster,
	rect: [4]c.int,
	program_override := Program_Override{},
) -> bool {
	player.composed_failure = .None
	spec := player.spec
	program_track := player.frame_program
	output := player.spec_output
	if !spec.valid {
		if program_override.texture == nil {
			if _, _, w, h, gpu_ok := playback_engine.presented_texture(&player.engine); !gpu_ok || w <= 0 || h <= 0 {
				player.composed_failure = .No_Source
				return false
			}
		}
		spec.valid = true
		spec.frame = scene.Frame{count = 1}
		program_track, _ = editor_program_track()
		if program_track < 0 {
			program_track = 0
		}
		spec.frame.layers[0] = scene.Layer{track = program_track, opacity = 1}
	}
	if spec.frame.count <= 0 {
		player.composed_failure = .No_Source
		return false
	}
	device := player_ensure_render_device()
	if device == nil {
		player.composed_failure = .No_Device
		return false
	}
	usable: [scene.MAX_LAYERS]bool
	preview_transition.resolve(&player.transition, spec.frame, output, usable[:])
	if !player.transition.held && player.transition_capture.valid {
		render_gpu.capture_destroy(device, &player.transition_capture)
	}
	count := clamp(spec.frame.count, 0, scene.MAX_LAYERS)
	for index in 0 ..< count {
		if spec.frame.layers[index].transition.active && !usable[index] {
			spec.frame.layers[index].transition = {}
		}
	}
	gpu_sources: [scene.MAX_LAYERS]render_gpu.Layer_Sources
	plan_sources: [scene.MAX_LAYERS]render.Source
	pins: [scene.MAX_LAYERS]composite.Pin
	src_w, src_h, has_source, override_used, pin_count := player_composed_sources(
		device,
		spec.frame,
		program_track,
		program_override,
		gpu_sources[:],
		plan_sources[:],
		pins[:],
	)
	// Every path below (failed build, failed render, early return) releases the
	// composite textures it sampled.
	defer {
		for index in 0 ..< pin_count {
			composite.unpin(&player.compositor, pins[index])
		}
	}
	if !has_source {
		player.composed_failure = .No_Source
		return false
	}
	out_w, out_h := preview_policy.preview_target_size(int(rect[2]), int(rect[3]), src_w, src_h)
	spec.width = out_w
	spec.height = out_h
	spec.composite_width = src_w
	spec.composite_height = src_h
	graph, built := render.build(
		{
			spec = spec,
			sources = plan_sources[:count],
			background = {0, 0, 0, 1},
		},
	)
	if !built {
		player.composed_failure = .No_Graph
		return false
	}
	target, composed := render_gpu.render_frame(device, graph, gpu_sources[:count])
	if !composed {
		player.composed_failure = .No_Render
		return false
	}
	if player.render_key != 0 {
		bui.BUI_image_forget(player.render_key)
		player.render_key = 0
	}
	if player.render_target_valid {
		render_gpu.release(device, player.render_target)
		player.render_target_valid = false
	}
	player.render_target = target
	player.render_target_valid = true
	player.render_key = target.key
	player_record_composed(graph, spec.frame, program_track)
	player.last_composed.program_override = override_used ? 1 : 0
	black := [4]f32{0, 0, 0, 1}
	bui.BUI_raster_fill_rect(r, f32(rect[0]), f32(rect[1]), f32(rect[2]), f32(rect[3]), &black[0])
	pixmap := bui.BuiPixmap {
		px = cast([^]u32)target.texture,
		w = c.int(target.width),
		h = c.int(target.height),
		key = target.key,
		format = bui.BUI_PIXMAP_TEXTURE,
	}
	player_draw_pixmap(r, rect, &pixmap, 1)
	return true
}

composed_failure_text :: proc(failure: Composed_Failure) -> string {
	switch failure {
	case .None:
		return ""
	case .No_Device:
		return "Scrub compositing needs a hardware GPU render core"
	case .No_Source:
		return "Scrub compositing has no drawable program source"
	case .No_Graph:
		return "Scrub compositing could not build the render plan"
	case .No_Render:
		return "Scrub compositing could not render the frame"
	}
	return ""
}

// Builds the per-layer source list for the graph. Adoption is per frame: a
// cached SRV is keyed by the decoder texture pointer, so no source outlives the
// draw that adopted it.
player_composed_sources :: proc(
	device: ^render_gpu.Device,
	frame: scene.Frame,
	program_track: int,
	program_override: Program_Override,
	gpu_sources: []render_gpu.Layer_Sources,
	plan_sources: []render.Source,
	pins: []composite.Pin,
) -> (width, height: int, ok: bool, override_used: bool, pin_count: int) {
	count := clamp(frame.count, 0, scene.MAX_LAYERS)
	for index in 0 ..< count {
		layer := frame.layers[index]
		texture: rawptr
		tex_w, tex_h: int
		if layer.track == program_track {
			if program_override.texture != nil {
				texture = program_override.texture
				tex_w = program_override.width
				tex_h = program_override.height
			} else if presented, _, w, h, gpu_ok := playback_engine.presented_texture(&player.engine); gpu_ok {
				texture = presented
				tex_w = w
				tex_h = h
			}
		} else if decoded, has_layer := composite.layer(&player.compositor, composite.layer_key(layer)); has_layer {
			texture = decoded.texture
			tex_w = decoded.width
			tex_h = decoded.height
			// `count` is clamped to len(pins), so there is always room.
			pins[pin_count] = decoded.pin
			pin_count += 1
		}
		plan_sources[index] = {width = tex_w, height = tex_h, valid = false, opaque = true}
		gpu_sources[index] = {}
		if texture == nil || tex_w <= 0 || tex_h <= 0 {
			continue
		}
		if source, adopted := render_gpu.adopt_texture(device, texture, tex_w, tex_h); adopted {
			gpu_sources[index].primary = source
			plan_sources[index].valid = true
			if layer.track == program_track && program_override.texture != nil {
				override_used = true
			}
		}
		if layer.transition.active {
			gpu_sources[index].from = render_gpu.capture_source(device, player.transition_capture)
		}
	}
	anchor := render.composite_anchor(frame, program_track, plan_sources[:count])
	if anchor < 0 {
		return 0, 0, false, override_used, pin_count
	}
	return plan_sources[anchor].width, plan_sources[anchor].height, true, override_used, pin_count
}

player_ensure_render_device :: proc() -> ^render_gpu.Device {
	if player.render_device != nil {
		return player.render_device
	}
	if player.render_error_shown {
		return nil
	}
	mf.set_context_class(.Program)
	device, err := render_gpu.open(.Auto)
	if device == nil {
		player.render_error_shown = true
		player.render_error_pending = true
		fmt.eprintln("preview: composed rendering unavailable:", err)
		return nil
	}
	player.render_device = device
	return device
}

player_record_composed :: proc(graph: render.Graph, frame: scene.Frame, program_track: int) {
	draws := 0
	composite_draws := 0
	effect_draws := 0
	program_draws := 0
	program_effect_draws := 0
	drawn: [scene.MAX_LAYERS]bool
	for index in 0 ..< graph.count {
		pass := graph.passes[index]
		switch pass.kind {
		case .Draw:
			draws += 1
			if pass.layer >= 0 && pass.layer < frame.count {
				drawn[pass.layer] = true
				if frame.layers[pass.layer].track == program_track {
					program_draws += 1
					if pass.effect.id != .None {
						program_effect_draws += 1
					}
				} else {
					composite_draws += 1
				}
			}
			if pass.effect.id != .None {
				effect_draws += 1
			}
		case .Crop:
			if pass.src != render.FULL_RECT {
				player.zoom_src_min = min(player.zoom_src_min, f64(pass.src.w) * f64(pass.src.h))
				player.zoom_draws += 1
			}
		case .Fill, .Mix:
		}
	}
	drawn_layers := 0
	for present in drawn {
		if present {
			drawn_layers += 1
		}
	}
	player.last_composed = {
		layers               = drawn_layers,
		composite_draws      = composite_draws,
		effect_draws         = effect_draws,
		program_draws        = program_draws,
		program_effect_draws = program_effect_draws,
	}
	player.gpu_draws += 1
	player.composed_frames += 1
	player.composite_draws += u64(composite_draws)
	player.effect_draws += u64(effect_draws)
	player.layer_draws += u64(draws)
	player.layer_draws_max = max(player.layer_draws_max, draws)
}

player_draw_pixmap :: proc(r: ^bui.BuiRaster, rect: [4]c.int, pixmap: ^bui.BuiPixmap, opacity: f32) {
	if rect[2] <= 0 || rect[3] <= 0 || pixmap.w <= 0 || pixmap.h <= 0 {
		return
	}
	x, y, w, h := preview_policy.contain_rect(
		f32(rect[0]),
		f32(rect[1]),
		f32(rect[2]),
		f32(rect[3]),
		int(pixmap.w),
		int(pixmap.h),
	)
	if w <= 0 || h <= 0 {
		return
	}
	flags := 0
	if int(w) == int(pixmap.w) && int(h) == int(pixmap.h) {
		flags = bui.BUI_IMAGE_NEAREST
	}
	bui.BUI_raster_image(r, x, y, w, h, pixmap, nil, opacity, c.int(flags))
}
