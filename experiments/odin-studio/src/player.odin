package main

import "core:c"
import "core:fmt"
import "core:time"

import "base:runtime"

import "bui"
import "editor_state"
import "media"
import "media_ffmpeg"
import "mf"
import "model"
import "playback_engine"

PLAYER_STREAM :: u64(0x9E37_79B9_7F4A_7C15)

playback_config := model.DEFAULT_PLAYBACK_CONFIG
preview_width_cap: int
cut_timing_enabled: bool
cut_timing_known: bool
cut_timing_origin: time.Tick
cut_timing_origin_set: bool
player_stage_enabled: bool = true

player_configure :: proc(playback: model.Playback_Config, preview_width: int, stage: bool, cut_timing: bool) {
	playback_config = playback
	preview_width_cap = preview_width
	player_stage_enabled = stage
	cut_timing_enabled = cut_timing
	cut_timing_known = true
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
	mf:       mf.Reader,
	ffmpeg:   media_ffmpeg.Session,
	fallback: media.Fallback,
	reader:   playback_engine.Reader,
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
	reader_cells: [2]^Player_Cell,
	initialized: bool,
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
		fmt.eprintln("preview: Media Foundation unavailable, using FFmpeg:", err)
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
		fmt.eprintln("preview: Media Foundation cannot decode the source, using FFmpeg")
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
		eof = mf_reader_eof,
		close = mf_reader_close,
	}
}

player_cell_reader :: proc(cell: ^Player_Cell) -> playback_engine.Reader {
	cell.fallback = media.new_fallback(
		[]media.Source{mf_reader(&cell.mf), media_ffmpeg.source(&cell.ffmpeg)},
	)
	cell.reader = media.source(&cell.fallback)
	return cell.reader
}

mf_thread_init :: proc() -> (bool, string) {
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
	for index in 0 ..< 2 {
		cell := new(Player_Cell)
		_ = player_cell_reader(cell)
		player.reader_cells[index] = cell
	}
	playback_engine.init(
		&player.engine,
		playback_config,
		preview_width_cap,
		player_stage_enabled,
		player.reader_cells[0].reader,
		player.reader_cells[1].reader,
		{thread_init = mf_thread_init, thread_shutdown = mf_thread_shutdown},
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
}

player_shutdown :: proc() {
	if player.initialized {
		playback_engine.shutdown(&player.engine)
	}
	for index in 0 ..< 2 {
		if cell := player.reader_cells[index]; cell != nil {
			media_ffmpeg.session_close(&cell.ffmpeg)
			free(cell)
			player.reader_cells[index] = nil
		}
	}
	player.node = nil
	player.win = nil
	player.initialized = false
	player.render_valid = false
	player.render_period = 0
}

// ---------------------------------------------------------------------------
// Control

player_play :: proc(path: string, source_time: f64, speed: f64, src_w, src_h: int) {
	if !player.initialized {
		return
	}
	player_start()
	playback_engine.play(&player.engine, path, source_time, speed, src_w, src_h)
	if player.node != nil {
		if player.win != nil && playback_engine.playing(&player.engine) {
			bui.BK_window_request_frame(player.win, 1)
		}
		bui.BK_custom_request_frame(player.node, 0)
		bui.BK_node_invalidate(player.node)
	}
}

player_pause :: proc() {
	if !player.initialized {
		return
	}
	playback_engine.pause(&player.engine)
}

player_show :: proc(path: string, source_time: f64, src_w, src_h: int) {
	if !player.initialized {
		return
	}
	player_start()
	playback_engine.show(&player.engine, path, source_time, src_w, src_h)
	if player.node != nil {
		bui.BK_custom_request_frame(player.node, 0)
		bui.BK_node_invalidate(player.node)
	}
	if player.win != nil {
		bui.BK_window_timer(player.win, 16)
	}
}

player_switch :: proc(path: string, source_time: f64, speed: f64, src_w, src_h: int) -> bool {
	if !player.initialized {
		return false
	}
	switched := playback_engine.switch_to(&player.engine, path, source_time, speed, src_w, src_h)
	if switched && player.node != nil {
		bui.BK_custom_request_frame(player.node, 0)
		bui.BK_node_invalidate(player.node)
	}
	return switched
}

player_stage :: proc(path: string, target: f64, src_w, src_h: int) {
	if !player.initialized {
		return
	}
	playback_engine.stage(&player.engine, path, target, src_w, src_h)
}

player_stage_cancel :: proc() {
	if !player.initialized {
		return
	}
	playback_engine.stage_cancel(&player.engine)
}

player_clear :: proc() {
	if !player.initialized {
		return
	}
	playback_engine.clear(&player.engine)
}

player_live_readers :: proc() -> int {
	if !player.initialized {
		return 0
	}
	return playback_engine.live_readers(&player.engine)
}

player_staged_ready :: proc(path: string, target: f64) -> bool {
	if !player.initialized {
		return false
	}
	return playback_engine.staged_ready(&player.engine, path, target)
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

player_update :: proc() {
	if !player.initialized {
		return
	}
	if player.frame_calls % 120 == 0 {
		diag_log(
			"player_update playing=%v valid=%v stale=%v presented=%.3f clock=%.3f audioPending=%v audioActive=%v",
			player_playing(),
			playback_engine.presented_valid(&player.engine),
			playback_engine.presented_stale(&player.engine),
			player_presented_time(),
			playback_engine.clock_time(&player.engine),
			editor.transport.pending_audio_start,
			preview_audio_active(),
		)
	}
	if player_error() {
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
		editor_sync_playhead()
		path := ""
		target := 0.0
		speed := 1.0
		if editor_player_target(&path, &target, &speed) {
			selected = playback_engine.update(
				&player.engine,
				now,
				path,
				target,
				speed,
				editor.transport.pending_audio_start,
			)
		}
	} else {
		selected = playback_engine.update(&player.engine, now, "", 0, 1, false)
	}
	if selected && player.node != nil {
		bui.BK_node_invalidate(player.node)
	}
	if playing {
		if editor.transport.pending_audio_start && preview_audio_eof() &&
		   preview_audio_buffered_seconds() <= 0 {
			editor_state.transport_audio_began(&editor.transport)
		}
		if editor.transport.pending_audio_start {
			elapsed := editor_state.transport_elapsed(&editor.transport, time.now())
			ready := playback_engine.audio_start_due(
				player_has_frame(),
				player_presented_time(),
				playback_engine.paused_target(&player.engine),
				preview_audio_buffered_seconds(),
				elapsed,
				preview_audio_eof(),
				playback_engine.AUDIO_START,
			)
			if ready {
				if preview_audio_start_at(editor.playhead) ||
				   elapsed > playback_engine.AUDIO_START.max_wait {
					editor_state.transport_audio_began(&editor.transport)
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
	argb, width, height, seq, ok := playback_engine.presented(&player.engine)
	if !ok || len(argb) == 0 || width <= 0 || height <= 0 {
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

	aspect := f32(width) / f32(height)
	draw_w := w
	draw_h := w / aspect
	if draw_h > h {
		draw_h = h
		draw_w = h * aspect
	}
	x := f32(rect[0]) + (w - draw_w) * 0.5
	y := f32(rect[1]) + (h - draw_h) * 0.5
	pixmap := bui.BuiPixmap {
		px = cast([^]u32)raw_data(argb),
		w = c.int(width),
		h = c.int(height),
		key = seq,
		format = bui.BUI_PIXMAP_ARGB,
		stream = PLAYER_STREAM,
	}
	bui.BUI_raster_image(r, x, y, draw_w, draw_h, &pixmap, nil, 1, 0)
}
