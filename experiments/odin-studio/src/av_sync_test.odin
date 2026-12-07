package main

import "core:c"
import "core:fmt"
import "core:strings"
import "core:time"

import "bui"
import "harness"
import "model"
import "scene"

AV_SYNC_AUDIO_LIMIT_MS :: 50.0
AV_SYNC_VIDEO_LIMIT_MS :: 50.0
AV_SYNC_PAUSE_HOLD_SECONDS :: 0.7
AV_SYNC_PAUSE_SETTLE_SECONDS :: 0.3
AV_SYNC_CUT_SETTLE_SECONDS :: 0.75
AV_SYNC_CUT_ARM_SECONDS :: 0.08
AV_SYNC_VIDEO_SETTLE_SECONDS :: 0.5
AV_SYNC_MIN_MEASURE_SECONDS :: 0.2

AV_Sync_Phase :: enum {
	Idle,
	Play,
	Pause_Hold,
	Pause_Measure,
	Cut_Play,
	Done,
}

av_sync_active: bool
av_sync_pending_start: bool
av_sync_perf: bool
av_sync_phase: AV_Sync_Phase
av_sync_seconds: f64
av_sync_started: time.Time
av_sync_phase_started: time.Time
av_sync_last_report: time.Time
av_sync_timer_id: c.int = -1

av_sync_paused_playhead: f64
av_sync_pause_window: f64
av_sync_pause_attempted: bool
av_sync_pause_measured: bool

av_sync_audio_seen: bool
av_sync_audio_anchored: bool
av_sync_audio_anchor_time: time.Time
av_sync_audio_anchor_position: f64
av_sync_measure_started: time.Time
av_sync_video_anchor: time.Time
av_sync_last_clip: int
av_sync_calls_start: u64

av_sync_play_audio_ms: f64
av_sync_play_video_ms: f64
av_sync_play_attempted: bool
av_sync_play_measured: bool
av_sync_pause_audio_ms: f64
av_sync_pause_video_ms: f64
av_sync_cut_audio_ms: f64
av_sync_cut_video_ms: f64
av_sync_cut_gap_ms: f64
av_sync_cut_measured: bool
av_sync_fail: string

av_sync_cut_valid: bool
av_sync_cut_clip: int
av_sync_cut_boundary: f64
av_sync_cut_armed: bool
av_sync_cut_arm_time: time.Time
av_sync_cut_change: time.Time
av_sync_cut_gap_start: time.Time
av_sync_cut_gap_end: time.Time

av_sync_duration :: proc(seconds: f64) -> time.Duration {
	return time.Duration(seconds * f64(time.Second))
}

av_sync_set_fail :: proc(reason: string) {
	if av_sync_fail == "" {
		av_sync_fail = reason
	}
}

run_video_sync_test :: proc(
	win: ^bui.BKWindow,
	path, project_path: string,
	seconds: f64,
	perf: bool,
	name := "av-sync",
) {
	av_sync_perf = perf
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
	av_sync_active = true
	av_sync_pending_start = true
	av_sync_seconds = max(seconds, 1)
	av_sync_phase = .Idle
	bui.BK_window_timer(win, 100)
	bui.BK_window_run()
}

av_sync_reset_results :: proc() {
	av_sync_play_audio_ms = 0
	av_sync_play_video_ms = 0
	av_sync_pause_audio_ms = 0
	av_sync_pause_video_ms = 0
	av_sync_cut_audio_ms = 0
	av_sync_cut_video_ms = 0
	av_sync_cut_gap_ms = 0
	av_sync_play_attempted = false
	av_sync_play_measured = false
	av_sync_pause_attempted = false
	av_sync_pause_measured = false
	av_sync_cut_measured = false
	av_sync_audio_seen = false
	av_sync_fail = ""
}

av_sync_begin_phase :: proc(phase: AV_Sync_Phase, now: time.Time) {
	av_sync_phase = phase
	if phase == .Play {
		av_sync_play_attempted = true
	}
	av_sync_phase_started = now
	av_sync_audio_anchored = false
	av_sync_audio_anchor_time = {}
	av_sync_audio_anchor_position = 0
	av_sync_measure_started = {}
	av_sync_video_anchor = now
	av_sync_last_clip = editor.active_clip
}

av_sync_anchor_audio :: proc(now: time.Time) {
	av_sync_audio_anchored = true
	av_sync_audio_anchor_time = now
	av_sync_audio_anchor_position = preview_audio_position()
	#partial switch av_sync_phase {
	case .Play:
		av_sync_measure_started = now
	case .Pause_Measure:
		av_sync_measure_started = time.time_add(now, av_sync_duration(AV_SYNC_PAUSE_SETTLE_SECONDS))
	case .Cut_Play:
		settle := time.time_add(av_sync_cut_change, av_sync_duration(AV_SYNC_CUT_SETTLE_SECONDS))
		if av_sync_cut_change == (time.Time{}) || time.diff(now, settle) > 0 {
			settle = time.time_add(now, av_sync_duration(0.1))
		}
		av_sync_measure_started = settle
	}
}

av_sync_sample :: proc(now: time.Time, audio_ms, video_ms: ^f64) -> bool {
	if !av_sync_audio_anchored && preview_audio_active() {
		av_sync_anchor_audio(now)
	}
	if av_sync_measure_started == (time.Time{}) || time.since(av_sync_measure_started) < 0 {
		return false
	}

	measured := false
	if av_sync_audio_anchored && preview_audio_active() {
		elapsed := time.duration_seconds(time.since(av_sync_audio_anchor_time))
		position := preview_audio_position() - av_sync_audio_anchor_position
		audio_ms^ = max(audio_ms^, abs(position - elapsed) * 1000)
		measured = true
	}
	if program := editor_program_track_ptr(); program != nil &&
	   editor.active_clip >= 0 && editor.active_clip < len(program.clips) &&
	   player_has_frame() &&
	   time.duration_seconds(time.since(av_sync_video_anchor)) >= AV_SYNC_VIDEO_SETTLE_SECONDS {
		if frame, ok := scene.frame_at(&editor.timeline, editor.playhead); ok {
			if layer, visible := editor_program_layer(frame); visible && layer.clip == editor.active_clip {
				video_ms^ = max(video_ms^, abs(player_presented_time() - layer.source_time) * 1000)
			}
		}
	}
	return measured
}

av_sync_handle_clip_change :: proc(now: time.Time) {
	if av_sync_last_clip == editor.active_clip {
		return
	}
	av_sync_last_clip = editor.active_clip
	av_sync_video_anchor = now
	#partial switch av_sync_phase {
	case .Play:
		if preview_audio_active() {
			av_sync_anchor_audio(now)
		} else {
			av_sync_audio_anchored = false
			av_sync_measure_started = {}
		}
	case .Pause_Measure:
		av_sync_audio_anchored = false
		av_sync_measure_started = {}
	}
}

av_sync_find_cut :: proc() -> bool {
	track := editor_program_track_ptr()
	if track == nil {
		return false
	}
	clips := track.clips
	for clip, index in clips {
		if index == 0 {
			continue
		}
		previous := clips[index - 1]
		if previous.source == clip.source {
			continue
		}
		if previous.source < 0 || previous.source >= len(editor.timeline.sources) ||
		   clip.source < 0 || clip.source >= len(editor.timeline.sources) {
			continue
		}
		if strings.equal_fold(
			editor.timeline.sources[previous.source].path,
			editor.timeline.sources[clip.source].path,
		) {
			continue
		}
		av_sync_cut_clip = index
		av_sync_cut_boundary = model.track_clip_start(track, index)
		return true
	}
	return false
}

av_sync_pause_window_seconds :: proc() -> f64 {
	left := av_sync_seconds - time.duration_seconds(time.since(av_sync_started))
	if !av_sync_cut_valid {
		return max(left, AV_SYNC_MIN_MEASURE_SECONDS)
	}
	window := clamp(av_sync_seconds * 0.2, 1.0, 3.0)
	reserve := av_sync_seconds * 0.4
	limit := max(left - reserve, AV_SYNC_MIN_MEASURE_SECONDS)
	return min(window, limit)
}

av_sync_start_cut :: proc(win: ^bui.BKWindow) {
	lead := clamp(av_sync_seconds * 0.15, 1.0, 1.5)
	left := av_sync_seconds - time.duration_seconds(time.since(av_sync_started))
	if left < lead + AV_SYNC_CUT_SETTLE_SECONDS + AV_SYNC_MIN_MEASURE_SECONDS {
		av_sync_finish(win, "the budget ended before the cut phase")
		return
	}
	start := max(av_sync_cut_boundary - lead, 0)
	fmt.printf(
		"av-sync-test cut clip=%d boundary=%.3f lead=%.2f\n",
		av_sync_cut_clip,
		av_sync_cut_boundary,
		lead,
	)
	editor_pause()
	editor_play_from(start, true)
	av_sync_begin_phase(.Cut_Play, time.now())
	av_sync_cut_armed = false
	av_sync_cut_arm_time = {}
	av_sync_cut_change = {}
	av_sync_cut_gap_start = {}
	av_sync_cut_gap_end = {}
}

av_sync_finish :: proc(win: ^bui.BKWindow, reason: string) {
	if !av_sync_active {
		return
	}
	av_sync_active = false
	av_sync_phase = .Done
	av_sync_cancel_timer(win)
	av_sync_set_fail(reason)
	if av_sync_perf {
		if av_sync_play_audio_ms > AV_SYNC_AUDIO_LIMIT_MS ||
		   av_sync_pause_audio_ms > AV_SYNC_AUDIO_LIMIT_MS ||
		   av_sync_cut_audio_ms > AV_SYNC_AUDIO_LIMIT_MS {
			av_sync_set_fail("audio clock drift above the limit")
		}
		if av_sync_play_video_ms > AV_SYNC_VIDEO_LIMIT_MS ||
		   av_sync_pause_video_ms > AV_SYNC_VIDEO_LIMIT_MS ||
		   av_sync_cut_video_ms > AV_SYNC_VIDEO_LIMIT_MS {
			av_sync_set_fail("video follow error above the limit")
		}
	}
	if av_sync_pause_attempted && !av_sync_pause_measured {
		av_sync_set_fail("the pause phase did not measure after the settle window")
	}
	if av_sync_play_attempted && !av_sync_play_measured {
		av_sync_set_fail("the play phase did not measure after the settle window")
	}
	if av_sync_cut_valid {
		if av_sync_cut_change == (time.Time{}) {
			av_sync_set_fail("the cut phase did not reach the source boundary")
		} else if av_sync_cut_gap_end == (time.Time{}) {
			av_sync_set_fail("the cut phase did not restart audio")
		} else if !av_sync_cut_measured {
			av_sync_set_fail("the cut phase did not measure after the settle window")
		}
	} else {
		fmt.println("av-sync-test cut phase skipped: no source-changing cut in the timeline")
	}
	if av_sync_fail != "" && !av_sync_perf && av_sync_started != (time.Time{}) {
		elapsed := time.duration_seconds(time.since(av_sync_started))
		if harness.window_not_drawing(player.frame_calls - av_sync_calls_start, elapsed, 0) {
			fmt.println("av-sync-test skip: the window did not draw")
			harness.test_skip("window not drawing (occluded or throttled desktop)")
			bui.BK_window_quit()
			return
		}
	}
	editor_pause()
	fmt.printf(
		"av-sync-test audioClockMs=%.1f videoFollowMs=%.1f pauseAudioMs=%.1f pauseVideoMs=%.1f cutAudioMs=%.1f cutVideoMs=%.1f cutGapMs=%.1f audioLimit=%.0f videoLimit=%.0f\n",
		av_sync_play_audio_ms,
		av_sync_play_video_ms,
		av_sync_pause_audio_ms,
		av_sync_pause_video_ms,
		av_sync_cut_audio_ms,
		av_sync_cut_video_ms,
		av_sync_cut_gap_ms,
		AV_SYNC_AUDIO_LIMIT_MS,
		AV_SYNC_VIDEO_LIMIT_MS,
	)
	harness.test_metric("play_audio_ms", av_sync_play_audio_ms)
	harness.test_metric("play_video_ms", av_sync_play_video_ms)
	harness.test_metric("pause_audio_ms", av_sync_pause_audio_ms)
	harness.test_metric("pause_video_ms", av_sync_pause_video_ms)
	harness.test_metric("cut_audio_ms", av_sync_cut_audio_ms)
	harness.test_metric("cut_video_ms", av_sync_cut_video_ms)
	harness.test_metric("cut_gap_ms", av_sync_cut_gap_ms)
	harness.test_metric("cut_valid", av_sync_cut_valid ? 1 : 0)
	if av_sync_fail != "" {
		_ = harness.test_fail("%s", av_sync_fail)
		fmt.printf("av-sync-test fail: %s\n", av_sync_fail)
	} else {
		fmt.println("av-sync-test ok")
	}
	harness.test_end()
	bui.BK_window_quit()
}

av_sync_report_progress :: proc(now: time.Time) {
	if time.since(av_sync_last_report) < 500 * time.Millisecond {
		return
	}
	av_sync_last_report = now
	fmt.println(
		"av-sync-test t",
		time.duration_seconds(time.since(av_sync_started)),
		"phase",
		av_sync_phase,
		"playhead",
		editor.playhead,
		"audio",
		preview_audio_position(),
		"video",
		player_presented_time(),
		"frame",
		player_has_frame(),
	)
}

av_sync_cancel_timer :: proc(win: ^bui.BKWindow) {
	target := win != nil ? win : player.win
	if target != nil && av_sync_timer_id >= 0 {
		bui.BK_window_cancel_timer(target, av_sync_timer_id)
	}
	av_sync_timer_id = -1
}

av_sync_wait_timer :: proc(win: ^bui.BKWindow) {
	if win == nil {
		return
	}
	if av_sync_timer_id >= 0 {
		bui.BK_window_cancel_timer(win, av_sync_timer_id)
	}
	av_sync_timer_id = bui.BK_window_timer(win, 25)
}

av_sync_tick :: proc(win: ^bui.BKWindow) -> bool {
	if !av_sync_active {
		return false
	}
	now := time.now()

	if av_sync_pending_start {
		av_sync_pending_start = false
		av_sync_reset_results()
		av_sync_cut_valid = av_sync_find_cut()
		editor_play_from(0, true)
		av_sync_started = time.now()
		av_sync_calls_start = player.frame_calls
		av_sync_begin_phase(.Play, av_sync_started)
		if win != nil {
			av_sync_wait_timer(win)
		}
		return true
	}

	av_sync_report_progress(now)

	if !editor.transport.playing && av_sync_phase != .Pause_Hold {
		av_sync_finish(win, "")
		return true
	}

	#partial switch av_sync_phase {
	case .Play:
		av_sync_handle_clip_change(now)
		if preview_audio_active() {
			av_sync_audio_seen = true
		}
		if av_sync_sample(now, &av_sync_play_audio_ms, &av_sync_play_video_ms) {
			av_sync_play_measured = true
		}
		if !av_sync_audio_seen && time.since(av_sync_started) > time.Second {
			av_sync_finish(win, "the source has no usable audio")
			return true
		}
		play_window := clamp(av_sync_seconds * 0.2, 1.0, 2.5)
		if time.since(av_sync_phase_started) >= av_sync_duration(play_window) {
			editor_pause()
			av_sync_paused_playhead = editor.playhead
			av_sync_begin_phase(.Pause_Hold, time.now())
		}
	case .Pause_Hold:
		if time.since(av_sync_phase_started) >= av_sync_duration(AV_SYNC_PAUSE_HOLD_SECONDS) {
			editor_play_from(av_sync_paused_playhead, true)
			av_sync_pause_attempted = true
			av_sync_pause_window = av_sync_pause_window_seconds()
			av_sync_begin_phase(.Pause_Measure, time.now())
		}
	case .Pause_Measure:
		av_sync_handle_clip_change(now)
		if av_sync_sample(now, &av_sync_pause_audio_ms, &av_sync_pause_video_ms) {
			av_sync_pause_measured = true
		}
		if time.since(av_sync_phase_started) >= av_sync_duration(av_sync_pause_window) {
			if av_sync_cut_valid {
				av_sync_start_cut(win)
				if !av_sync_active {
					return true
				}
			} else {
				av_sync_finish(win, "")
				return true
			}
		}
	case .Cut_Play:
		if av_sync_cut_change == (time.Time{}) {
			if editor.active_clip < av_sync_cut_clip {
				if !av_sync_cut_armed &&
				   editor.playhead >= av_sync_cut_boundary - AV_SYNC_CUT_ARM_SECONDS {
					av_sync_cut_armed = true
					av_sync_cut_arm_time = now
				}
			} else if editor.active_clip >= av_sync_cut_clip {
				av_sync_cut_change = now
				av_sync_cut_gap_start = av_sync_cut_armed ? av_sync_cut_arm_time : now
				av_sync_video_anchor = now
				if preview_audio_active() {
					av_sync_cut_gap_end = now
					av_sync_cut_gap_ms =
						time.duration_seconds(time.since(av_sync_cut_gap_start)) * 1000
				}
			}
		} else {
			if av_sync_cut_gap_end == (time.Time{}) && preview_audio_active() {
				av_sync_cut_gap_end = now
				av_sync_cut_gap_ms =
					time.duration_seconds(time.since(av_sync_cut_gap_start)) * 1000
			}
			if av_sync_sample(now, &av_sync_cut_audio_ms, &av_sync_cut_video_ms) {
				av_sync_cut_measured = true
			}
		}
		if time.since(av_sync_started) >= av_sync_duration(av_sync_seconds) {
			av_sync_finish(win, "")
			return true
		}
	case:
	}
	if win != nil {
		av_sync_wait_timer(win)
	}
	return true
}
