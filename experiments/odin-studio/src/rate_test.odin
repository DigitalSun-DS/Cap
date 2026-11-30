package main

import "core:fmt"
import "core:time"

import "bui"
import "harness"
import "model"

rate_test_active: bool
rate_test_started: bool
rate_test_start: time.Time
rate_test_ref_time: time.Time
rate_test_ref_video: f64
rate_test_ref_valid: bool
rate_test_samples: int
rate_test_calls_start: u64

run_video_rate_test :: proc(win: ^bui.BKWindow, path: string, speed: f64) {
	harness.test_begin("rate", .Hardware)
	if path == "" {
		harness.test_abort("needs --open <video>")
		return
	}
	if !player_wait_gpu(win, 5000) {
		harness.test_abort("GPU renderer did not become ready")
		return
	}
	editor_load(path)
	if !player_wait_media(win, 5000) {
		harness.test_abort("could not load the video")
		return
	}
	editor.selected = 0
	editor_set_speed(speed_preset_index(speed))
	clip := editor.timeline.clips[0]
	fmt.println("rate-test speed", model.clip_speed(clip), "duration", editor_duration())
	editor_play_from(0)
	fmt.println("rate-test start video", player_presented_time(), "playhead", editor.playhead)

	rate_test_active = true
	rate_test_started = false
	rate_test_start = time.now()
	rate_test_ref_time = {}
	rate_test_ref_video = 0
	rate_test_ref_valid = false
	rate_test_calls_start = player.frame_calls
	rate_test_samples = 0
	bui.BK_window_timer(win, 100)
	bui.BK_window_run()
}

rate_test_tick :: proc(win: ^bui.BKWindow) -> bool {
	if !rate_test_active {
		return false
	}
	elapsed := time.since(rate_test_start)
	video_time := player_presented_time()
	if player_has_frame() {
		rate_test_started = true
	}
	if elapsed >= time.Duration(rate_test_samples + 1) * 500 * time.Millisecond {
		rate_test_samples += 1
		if !rate_test_ref_valid && rate_test_started {
			rate_test_ref_time = time.now()
			rate_test_ref_video = video_time
			rate_test_ref_valid = true
		}
		fmt.println(
			"rate-test t",
			f64(elapsed) / f64(time.Second),
			"video",
			video_time,
			"playhead",
			editor.playhead,
			"frame",
			player_has_frame(),
		)
	}
	if (rate_test_started && !editor.transport.playing) || elapsed >= 5 * time.Second {
		rate_test_active = false
		editor_pause()
		if (!rate_test_started || !player_has_frame()) &&
		   harness.window_not_drawing(
				player.frame_calls - rate_test_calls_start,
				f64(elapsed) / f64(time.Second),
				0,
		   ) {
			fmt.println("rate-test skip: the window did not draw")
			harness.test_skip("window not drawing (occluded or throttled desktop)")
			bui.BK_window_quit()
			return true
		}
		speed := model.clip_speed(editor.timeline.clips[0])
		wall_s := rate_test_ref_valid ? time.duration_seconds(time.since(rate_test_ref_time)) : 0
		expected_s := speed * wall_s
		rate_ratio := 0.0
		if rate_test_ref_valid && expected_s > 0.001 {
			rate_ratio = (video_time - rate_test_ref_video) / expected_s
		}
		harness.test_metric("samples", f64(rate_test_samples))
		harness.test_metric("video_s", video_time)
		harness.test_metric("playhead_s", editor.playhead)
		harness.test_metric("speed", speed)
		harness.test_metric("wall_s", wall_s)
		harness.test_metric("expected_s", expected_s)
		harness.test_metric("rate_ratio", rate_ratio)
		if !rate_test_ref_valid {
			_ = harness.test_fail("the rate window did not measure")
		}
		if !rate_test_started || !player_has_frame() {
			_ = harness.test_fail("playback did not present a frame")
		}
		fmt.println("rate-test done")
		harness.test_end()
		bui.BK_window_quit()
		return true
	}
	if win != nil {
		bui.BK_window_timer(win, 100)
	}
	return true
}
