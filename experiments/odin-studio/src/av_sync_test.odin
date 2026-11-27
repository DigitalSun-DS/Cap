package main

import "core:fmt"
import "core:math"
import "core:time"

import "bui"

AV_SYNC_AUDIO_LIMIT_MS :: 50.0
AV_SYNC_VIDEO_LIMIT_MS :: 50.0

av_sync_active: bool
av_sync_pending_start: bool
av_sync_started: time.Time
av_sync_audio_started: time.Time
av_sync_audio_start_position: f64
av_sync_last_report: time.Time
av_sync_max_audio_ms: f64
av_sync_max_video_ms: f64
av_sync_had_audio: bool
av_sync_last_clip: int
av_sync_video_anchor: time.Time
av_sync_seconds: f64

run_video_sync_test :: proc(
	win: ^bui.BKWindow,
	path, project_path: string,
	seconds: f64,
) {
	if path == "" && project_path == "" {
		fmt.println("av-sync-test needs --open <video> or --open-project <project>")
		bui.BK_window_quit()
		return
	}
	if !player_wait_gpu(win, 5000) {
		fmt.println("av-sync-test: GPU renderer did not become ready")
		bui.BK_window_quit()
		return
	}
	if project_path != "" {
		editor_open_project(project_path)
	} else {
		editor_load(path)
	}
	time.sleep(500 * time.Millisecond)
	if len(editor.timeline.clips) == 0 || editor.video == nil {
		fmt.println("av-sync-test could not load the media")
		bui.BK_window_quit()
		return
	}
	av_sync_active = true
	av_sync_pending_start = true
	av_sync_seconds = max(seconds, 1)
	bui.BK_window_timer(win, 100)
	bui.BK_window_run()
}

av_sync_tick :: proc(win: ^bui.BKWindow) -> bool {
	if !av_sync_active {
		return false
	}
	if av_sync_pending_start {
		av_sync_pending_start = false
		editor_play_from(0, true)
		av_sync_started = time.now()
		av_sync_last_report = {}
		av_sync_max_audio_ms = 0
		av_sync_max_video_ms = 0
		av_sync_had_audio = false
		av_sync_last_clip = -1
		av_sync_video_anchor = {}
		return true
	}
	now := time.now()
	if editor.active_clip != av_sync_last_clip {
		av_sync_last_clip = editor.active_clip
		av_sync_video_anchor = now
		if preview_audio_active() {
			av_sync_had_audio = true
			av_sync_audio_started = now
			av_sync_audio_start_position = preview_audio_position()
		}
	}
	if !av_sync_had_audio && preview_audio_active() {
		av_sync_had_audio = true
		av_sync_audio_started = now
		av_sync_audio_start_position = preview_audio_position()
	}
	if !av_sync_had_audio && time.since(av_sync_started) > time.Second {
		av_sync_active = false
		editor_pause()
		fmt.println("av-sync-test: the source has no usable audio")
		bui.BK_window_quit()
		return true
	}

	if editor.playing && av_sync_had_audio && preview_audio_active() &&
	   editor.active_clip >= 0 && editor.active_clip < len(editor.timeline.clips) {
		clip := editor.timeline.clips[editor.active_clip]
		clip_start := timeline_clip_start(&editor.timeline, editor.active_clip)
		expected := clip.source_in + (editor.playhead - clip_start) * clip_speed(clip)
		video_time := player_presented_time()
		audio_elapsed := time.duration_seconds(time.since(av_sync_audio_started))
		audio_position := preview_audio_position() - av_sync_audio_start_position
		av_sync_max_audio_ms = max(av_sync_max_audio_ms, abs(audio_position - audio_elapsed) * 1000)
		if player_has_frame() && time.since(av_sync_video_anchor) > 500 * time.Millisecond {
			av_sync_max_video_ms = max(av_sync_max_video_ms, abs(video_time - expected) * 1000)
		}
	}

	if time.since(av_sync_last_report) > 500 * time.Millisecond {
		av_sync_last_report = now
		video_time := player_presented_time()
		fmt.println(
			"av-sync-test t",
			time.duration_seconds(time.since(av_sync_started)),
			"playhead",
			editor.playhead,
			"audio",
			preview_audio_position(),
			"video",
			video_time,
			"frame",
			player_has_frame(),
		)
	}

	if time.since(av_sync_started) >= time.Duration(av_sync_seconds * f64(time.Second)) ||
	   !editor.playing {
		av_sync_active = false
		editor_pause()
		fmt.printf(
			"av-sync-test audioClockMs=%.1f videoFollowMs=%.1f audioLimit=%.0f videoLimit=%.0f\n",
			av_sync_max_audio_ms,
			av_sync_max_video_ms,
			AV_SYNC_AUDIO_LIMIT_MS,
			AV_SYNC_VIDEO_LIMIT_MS,
		)
		if av_sync_max_audio_ms <= AV_SYNC_AUDIO_LIMIT_MS &&
		   av_sync_max_video_ms <= AV_SYNC_VIDEO_LIMIT_MS {
			fmt.println("av-sync-test ok")
		} else {
			fmt.eprintln("av-sync-test: drift above the limit")
		}
		bui.BK_window_quit()
		return true
	}
	return true
}
