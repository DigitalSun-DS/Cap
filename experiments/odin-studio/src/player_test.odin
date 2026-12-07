package main

import "core:fmt"
import "core:time"

import "bui"
import "editor_state"
import "harness"
import "proc_metrics"
import "scene"

player_test_active: bool
player_test_measuring: bool
player_test_perf: bool
player_test_started: time.Time
player_test_measure_start: time.Time
player_test_last_report: time.Time
player_test_seconds: f64
player_test_calls_start: u64
player_test_audio_start: f64
player_test_audio_started: time.Time

run_player_seek_test :: proc(
	win: ^bui.BKWindow,
	path, project_path: string,
	seconds: f64,
) {
	harness.test_begin("player-seek", .Hardware)
	if path == "" && project_path == "" {
		harness.test_abort("needs --open <video> or --open-project <project>")
		bui.BK_window_quit()
		return
	}
	if !player_wait_gpu(win, 5000) {
		harness.test_abort("GPU renderer did not become ready")
		bui.BK_window_quit()
		return
	}
	if project_path != "" {
		editor_open_project(project_path)
	} else {
		editor_load(path)
	}
	if !player_wait_media(win, 5000) {
		harness.test_abort("could not load the media")
		bui.BK_window_quit()
		return
	}
	target := clamp(seconds, 0, max(editor_duration() - 0.1, 0))
	editor_show_time(target, true)
	expected := 0.0
	if frame, frame_ok := scene.frame_at(&editor.timeline, target); frame_ok {
		if layer, layer_ok := scene.layer_for_track(frame, editor.track); layer_ok {
			expected = layer.source_time
		}
	}
	start := time.now()
	for time.duration_seconds(time.since(start)) < 2 {
		player_update()
		if player_has_frame() && abs(player_presented_time() - expected) < 0.1 {
			break
		}
		time.sleep(10 * time.Millisecond)
	}
	presented := player_presented_time()
	ok := player_has_frame() && abs(presented - expected) < 0.1 && !player_error()
	fmt.printf(
		"player-seek-test target=%.3f expected=%.3f presented=%.3f frame=%v error=%v\n",
		target,
		expected,
		presented,
		player_has_frame(),
		player_error(),
	)
	harness.test_metric("target_s", target)
	harness.test_metric("expected_s", expected)
	harness.test_metric("presented_s", presented)
	harness.test_metric("delta_ms", abs(presented - expected) * 1000)
	if ok && target > 0.5 && editor_duration() >= 2 {
		player_stats_reset()
		editor_play_from(0, true)
		replay_start := time.now()
		for time.since(replay_start) < 1500 * time.Millisecond {
			player_update()
			time.sleep(10 * time.Millisecond)
		}
		stats := player_stats()
		replay_presented := player_presented_time()
		replay_ok := editor.transport.playing && stats.frames > 0 && stats.seeks <= 5 &&
			replay_presented < target - 0.5 && !player_error()
		harness.test_metric("replay_frames", f64(stats.frames))
		harness.test_metric("replay_seeks", f64(stats.seeks))
		fmt.printf(
			"player-seek-test replay frames=%d seeks=%d presented=%.3f playhead=%.3f\n",
			stats.frames,
			stats.seeks,
			replay_presented,
			editor.playhead,
		)
		editor_pause()
		if !replay_ok {
			_ = harness.test_fail("replay seek storm after a backward start")
			ok = false
		}
	}
	if ok {
		forward := probe_held_steps(30, 1, 0.5, "forward")
		if forward.stale > 0 || forward.seeks > 0 {
			_ = harness.test_fail(
				"held forward step stale=%d seeks=%d",
				forward.stale,
				forward.seeks,
			)
			ok = false
		}
		back := probe_held_steps(20, -1, 1.2, "backward")
		if !back.settled || back.moves < 20 || back.updates < 10 {
			_ = harness.test_fail(
				"held backward step moves=%d updates=%d settled=%v",
				back.moves,
				back.updates,
				back.settled,
			)
			ok = false
		}
	}
	if ok {
		fmt.println("player-seek-test ok")
	} else {
		_ = harness.test_fail("did not settle on the requested frame")
	}
	harness.test_end()
	bui.BK_window_quit()
}

Probe_Result :: struct {
	stale:   int,
	updates: int,
	moves:   int,
	seeks:   u64,
	drops:   u64,
	settled: bool,
}

// A held arrow key is one step every ~33 ms while the UI keeps ticking.
// `stale` counts steps that moved away from a frame that was never shown,
// `updates` counts distinct frames the preview actually showed, and `moves`
// counts repeats that moved the playhead: the cursor must not stutter.
probe_held_steps :: proc(steps: int, direction: int, start: f64, label: string) -> Probe_Result {
	REPEAT_MS :: 33
	UI_TICK_MS :: 8
	WARMUP :: 10
	result: Probe_Result
	editor_pause()
	editor_show_time(start, true)
	settle := time.now()
	for time.since(settle) < 2 * time.Second {
		player_update()
		timeline_frame(nil, editor.timeline_node)
		if player_has_frame() && !player_seek_pending() {
			break
		}
		time.sleep(UI_TICK_MS * time.Millisecond)
	}
	fps := max(editor_frame_rate(), 1)
	frame_dur := 1 / fps
	ticks := max(REPEAT_MS / UI_TICK_MS, 1)
	shown := f64(-1)
	for step in 1 ..= WARMUP + steps {
		before := editor.playhead
		presented := probe_shown_time()
		kind := direction > 0 ? editor_state.Action_Kind.Step_Forward : .Step_Backward
		_ = editor_execute_action({kind = kind, frames = direction, handled = true}, nil)
		measured := step > WARMUP
		if measured && editor.playhead != before {
			result.moves += 1
			if before < presented - 1e-6 || before >= presented + frame_dur - 1e-6 {
				result.stale += 1
			}
		}
		for _ in 0 ..< ticks {
			player_update()
			timeline_frame(nil, editor.timeline_node)
			current := probe_shown_time()
			if measured && current >= 0 && current != shown {
				result.updates += 1
				shown = current
			}
			time.sleep(UI_TICK_MS * time.Millisecond)
		}
		if step == WARMUP {
			player_stats_reset()
			shown = probe_shown_time()
		}
	}
	final := editor.playhead
	settle = time.now()
	for time.since(settle) < 2 * time.Second {
		player_update()
		timeline_frame(nil, editor.timeline_node)
		presented := probe_shown_time()
		if final >= presented - 1e-6 && final < presented + frame_dur - 1e-6 {
			result.settled = true
			break
		}
		time.sleep(UI_TICK_MS * time.Millisecond)
	}
	stats := player_stats()
	result.seeks = stats.seeks
	result.drops = stats.drops
	harness.test_metric(fmt.tprintf("step_%s_stale", label), f64(result.stale))
	harness.test_metric(fmt.tprintf("step_%s_updates", label), f64(result.updates))
	harness.test_metric(fmt.tprintf("step_%s_moves", label), f64(result.moves))
	harness.test_metric(fmt.tprintf("step_%s_seeks", label), f64(result.seeks))
	harness.test_metric(fmt.tprintf("step_%s_settled", label), result.settled ? 1 : 0)
	fmt.printf(
		"player-seek-test held %s steps=%d moves=%d updates=%d stale=%d seeks=%d settled=%v drops=%d playhead=%.3f\n",
		label,
		steps,
		result.moves,
		result.updates,
		result.stale,
		result.seeks,
		result.settled,
		result.drops,
		editor.playhead,
	)
	return result
}

probe_shown_time :: proc() -> f64 {
	if editor.scrub_shown {
		// The overlay draws the last exact frame; an inexact one is unknown.
		return editor.scrub_exact ? editor.scrub_exact_time : -1
	}
	return player_presented_time()
}

player_wait_gpu :: proc(win: ^bui.BKWindow, timeout_ms: int) -> bool {
	return window_wait_gpu(win, timeout_ms)
}

player_media_ready :: proc() -> bool {
	return editor_clip_count() > 0 && editor.video != nil
}

player_ready :: proc() -> bool {
	return player_media_ready() && player_has_frame()
}

player_wait_media :: proc(win: ^bui.BKWindow, timeout_ms: int) -> bool {
	start := time.now()
	for time.duration_milliseconds(time.since(start)) < f64(timeout_ms) {
		if player_ready() {
			return true
		}
		player_update()
		_ = bui.BK_window_pump()
		bui.BK_window_render_now(win)
		time.sleep(2 * time.Millisecond)
	}
	return player_ready()
}

run_player_test :: proc(
	win: ^bui.BKWindow,
	path, project_path: string,
	seconds: f64,
	perf: bool,
	name := "player",
) {
	player_test_perf = perf && name != "player-cut" && name != "player-multi"
	harness.test_begin(name, .Hardware)
	if path == "" && project_path == "" {
		harness.test_abort("needs --open <video> or --open-project <project>")
		bui.BK_window_quit()
		return
	}
	if !player_wait_gpu(win, 5000) {
		harness.test_abort("GPU renderer did not become ready")
		bui.BK_window_quit()
		return
	}
	if project_path != "" {
		editor_open_project(project_path)
	} else {
		editor_load(path)
	}
	if !player_wait_media(win, 5000) {
		harness.test_abort("could not load the media")
		bui.BK_window_quit()
		return
	}
	decode_start()
	editor_play_from(0, true)
	player_test_active = true
	player_test_measuring = false
	player_test_started = time.now()
	player_test_last_report = {}
	player_test_seconds = max(seconds, 1)
	bui.BK_window_timer(win, 100)
	bui.BK_window_run()
}

player_test_tick :: proc(win: ^bui.BKWindow) -> bool {
	if !player_test_active {
		return false
	}
	now := time.now()
	elapsed := time.duration_seconds(time.since(player_test_started))
	if !player_test_measuring && elapsed >= 0.6 {
		player_test_measuring = true
		player_test_measure_start = now
		player_test_last_report = now
		player_test_calls_start = player.frame_calls
		player_stats_reset()
		editor.playhead_moves = 0
		if preview_audio_active() {
			player_test_audio_start = preview_audio_position()
			player_test_audio_started = now
		}
	}
	if elapsed >= player_test_seconds || !editor.transport.playing {
		player_test_active = false
		editor_pause()
		measured := max(time.duration_seconds(time.since(player_test_measure_start)), 0.001)
		stats := player_stats()
		calls := player.frame_calls - player_test_calls_start
		if !player_test_perf && harness.window_not_drawing(calls, measured, stats.frames) {
			fmt.eprintln("player-test: the window did not draw; treating it as an environment skip")
			harness.test_skip("window not drawing (occluded or throttled desktop)")
			bui.BK_window_quit()
			return true
		}
		fps := f64(stats.frames) / measured
		audio_ms := 0.0
		if preview_audio_active() && player_test_audio_started != (time.Time{}) {
			audio_elapsed := time.duration_seconds(time.since(player_test_audio_started))
			audio_position := preview_audio_position() - player_test_audio_start
			audio_ms = abs(audio_position - audio_elapsed) * 1000
		}
		fmt.printf(
			"player-test frames=%d fps=%.1f calls=%d draws=%d gpuDraws=%d layers=%d/%d layerDraws=%d compositeReads=%d intervalMs=%.1f/%.1f/%.1f/%.1f p10=%.1f p25=%.1f p75=%.1f p90=%.1f decodeMs=%.1f/%.1f/%.1f/%.1f lagMs=%.1f/%.1f/%.1f/%.1f drops=%d seeks=%d late=%d audioClockMs=%.1f error=%v srcFps=%.2f frameDur=%.1f renderPeriod=%.2f playhead=%.3f audioPending=%v audioActive=%v audioPos=%.3f\n",
			stats.frames,
			fps,
			player.frame_calls,
			player.draw_calls,
			player.gpu_draws,
			player.layer_plan_max,
			player.layer_draws_max,
			player.layer_draws,
			player_composite_reads(),
			stats.interval[0],
			stats.interval[1],
			stats.interval[2],
			stats.interval[3],
			player_interval_percentile(0.10),
			player_interval_percentile(0.25),
			player_interval_percentile(0.75),
			player_interval_percentile(0.90),
			stats.decode[0],
			stats.decode[1],
			stats.decode[2],
			stats.decode[3],
			stats.lag[0],
			stats.lag[1],
			stats.lag[2],
			stats.lag[3],
			stats.drops,
			stats.seeks,
			stats.late,
			audio_ms,
			player_error(),
			player_fps(),
			player_frame_seconds() * 1000,
			player_render_period() * 1000,
			editor.playhead,
			editor.transport.pending_audio_start,
			preview_audio_active(),
			preview_audio_position(),
		)
		expected_fps := 60.0
		clips := editor_track_clips()
		if editor.active_clip >= 0 && editor.active_clip < len(clips) {
			clip := clips[editor.active_clip]
			if clip.source >= 0 && clip.source < len(editor.timeline.sources) {
				source_fps := editor.timeline.sources[clip.source].fps
				if source_fps > 0 {
					expected_fps = f64(source_fps)
				}
			}
		}
		interval_limit := harness.DEFAULT_THRESHOLDS.player_interval_p99_ms
		lag_limit := harness.DEFAULT_THRESHOLDS.player_lag_p95_ms
		fmt.printf("player-test expectedFps=%.1f\n", expected_fps)
		passed := stats.frames > 0 && !player_error()
		if player_test_perf {
			passed = passed &&
				fps >= expected_fps * 0.98 &&
				stats.interval[2] <= interval_limit &&
				stats.lag[1] <= lag_limit &&
				stats.drops == 0
		}
		fps_ratio := 0.0
		if expected_fps > 0 {
			fps_ratio = fps / expected_fps * 100
		}
		presented := f64(stats.frames)
		dropped := f64(stats.drops)
		drop_pct := dropped / max(presented + dropped, 1) * 100
		harness.test_metric("fps", fps)
		harness.test_metric("expected_fps", expected_fps)
		harness.test_metric("fps_ratio", fps_ratio)
		harness.test_metric("frames", presented)
		harness.test_metric("gpu_draws", f64(player.gpu_draws))
		harness.test_metric("layers", f64(player.layer_plan_max))
		harness.test_metric("layer_draws", f64(player.layer_draws))
		harness.test_metric("layer_draws_max", f64(player.layer_draws_max))
		harness.test_metric("composite_draws", f64(player.composite_draws))
		harness.test_metric("effect_draws", f64(player.effect_draws))
		harness.test_metric("composed_frames", f64(player.composed_frames))
		harness.test_metric("composed_fallbacks", f64(player.composed_fallbacks))
		harness.test_metric("transition_mixed", f64(player.transition.stats.mixed))
		harness.test_metric("transition_missing", f64(player.transition.stats.missing))
		harness.test_metric("zoom_scale_max", player.zoom_scale_max)
		harness.test_metric("zoom_travel", max(player.zoom_centre_max - player.zoom_centre_min, 0))
		harness.test_metric("zoom_draws", f64(player.zoom_draws))
		harness.test_metric("zoom_src_min", player.zoom_src_min)
		harness.test_metric("playhead_moves", f64(editor.playhead_moves))
		composite_reads := player_composite_reads()
		harness.test_metric("composite_reads", f64(composite_reads))
		harness.test_metric("composite_reads_per_frame", f64(composite_reads) / max(presented, 1))
		harness.test_metric("drops", dropped)
		harness.test_metric("drop_pct", drop_pct)
		harness.test_metric("resize_reopens", f64(stats.resizes))
		harness.test_metric("interval_p50_ms", stats.interval[0])
		harness.test_metric("interval_p99_ms", stats.interval[2])
		harness.test_metric("interval_max_ms", stats.interval[3])
		harness.test_metric("lag_p50_ms", stats.lag[0])
		harness.test_metric("lag_p95_ms", stats.lag[1])
		harness.test_metric("lag_max_ms", stats.lag[3])
		harness.test_metric("active_clip", f64(editor.active_clip))
		harness.test_metric("clips", f64(editor_clip_count()))
		harness.test_metric("peak_rss_mb", proc_metrics.peak_rss_mb())
		harness.test_metric("cpu_s", proc_metrics.cpu_seconds())
		if passed {
			fmt.println("player-test ok")
		} else if player_test_perf {
			_ = harness.test_fail(
				"below the preview acceptance bar: fps %.1f/%.1f drops %d intervalP99 %.1f/%.1f lagP95 %.1f",
				fps,
				expected_fps,
				stats.drops,
				stats.interval[2],
				interval_limit,
				stats.lag[1],
			)
			fmt.eprintln("player-test: below the preview acceptance bar")
		} else {
			_ = harness.test_fail("playback presented no frames")
			fmt.eprintln("player-test: playback presented no frames")
		}
		harness.test_end()
		bui.BK_window_quit()
		return true
	}
	if win != nil {
		bui.BK_window_timer(win, 100)
	}
	return true
}
