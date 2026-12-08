package main

import "core:fmt"
import "core:time"

import win32 "core:sys/windows"

import "bui"
import "harness"
import "playback_engine"
import "testargs"
import "thumbs"

foreign import kernel32 "system:kernel32.lib"
foreign kernel32 {
	@(link_name = "GetProcessHandleCount")
	get_process_handle_count :: proc "system" (process: win32.HANDLE, count: ^win32.DWORD) -> win32.BOOL ---
}

LIFECYCLE_WARMUP :: 6
LIFECYCLE_CYCLES :: 8

LIFECYCLE_MULTI_CYCLES :: 2
LIFECYCLE_MULTI_OPEN_MS :: 3000

LIFECYCLE_HANDLE_POLL_MS :: 10
LIFECYCLE_HANDLE_STABLE_MS :: 250
LIFECYCLE_HANDLE_DEADLINE_MS :: 3000

lifecycle_handles :: proc() -> int {
	count: win32.DWORD
	if !bool(get_process_handle_count(win32.GetCurrentProcess(), &count)) {
		return -1
	}
	return int(count)
}

// Decoder teardown finishes on worker threads after unload, so the count right
// after editor_unload is not the steady state. Wait for the decode worker to be
// idle and the handle count to stop changing; the criterion is the state, the
// sleeps are only the polling interval.
lifecycle_handles_settled :: proc(deadline: time.Duration) -> int {
	last := lifecycle_handles()
	stable := time.now()
	started := time.now()
	for time.since(started) < deadline {
		time.sleep(LIFECYCLE_HANDLE_POLL_MS * time.Millisecond)
		now := lifecycle_handles()
		if now != last || decode_live_sessions() != 0 {
			last = now
			stable = time.now()
			continue
		}
		if time.since(stable) >= LIFECYCLE_HANDLE_STABLE_MS * time.Millisecond {
			return now
		}
	}
	return last
}

lifecycle_leaks :: proc() -> int {
	leaks := lifecycle_media_count() + decode_live_sessions() + thumbs.thumbs_live_count()
	readers := player_live_readers()
	if readers > playback_engine.SLOTS {
		leaks += readers - playback_engine.SLOTS
	}
	leaks += player_composite_readers()
	return leaks
}

lifecycle_wait_quiet :: proc() -> int {
	started := time.now()
	leaks := lifecycle_leaks()
	for time.since(started) < time.Second {
		if leaks == 0 {
			return 0
		}
		time.sleep(10 * time.Millisecond)
		leaks = lifecycle_leaks()
	}
	if leaks != 0 {
		fmt.printf(
			"lifecycle: leaks media=%d player=%d scrub=%d thumbs=%d\n",
			lifecycle_media_count(),
			player_live_readers(),
			decode_live_sessions(),
			thumbs.thumbs_live_count(),
		)
	}
	return leaks
}

// A headless row never runs BUI's window loop, so nothing polls the image
// loader after BK_video_free orphans a cache entry. Poll until the cache settles:
// no decode pending and the entry count has stopped falling.
lifecycle_reap :: proc() -> bui.BKImageStats {
	stats: bui.BKImageStats
	bui.BK_image_stats(&stats)
	previous := stats.entries
	started := time.now()
	for time.since(started) < time.Second {
		_ = bui.BK_image_poll()
		bui.BK_image_stats(&stats)
		if stats.pending == 0 && stats.entries >= previous {
			return stats
		}
		previous = stats.entries
		time.sleep(2 * time.Millisecond)
	}
	return stats
}

lifecycle_media_count :: proc() -> int {
	count := 0
	for media in editor.media {
		if media != nil {
			count += 1
		}
	}
	return count
}

lifecycle_open :: proc(args: ^testargs.Args) -> bool {
	if args.open_project != "" {
		editor_open_project(args.open_project)
	} else {
		editor_load(args.open_path)
	}
	return commands_wait_for_timeline()
}

run_lifecycle_test :: proc(args: ^testargs.Args) {
	harness.test_begin("lifecycle", .Software)
	if args.open_project == "" && args.open_path == "" {
		harness.test_abort("needs --open <video> or --open-project <project>")
		return
	}
	if !lifecycle_open(args) {
		harness.test_abort("the first open did not load a timeline")
		return
	}
	editor_unload()
	_ = lifecycle_reap()

	loaded := 1
	for _ in 0 ..< LIFECYCLE_WARMUP {
		if lifecycle_open(args) {
			loaded += 1
		}
		editor_unload()
		_ = lifecycle_reap()
		if leaks := lifecycle_wait_quiet(); leaks != 0 {
			fmt.printf("lifecycle: warmup leaked %d resources\n", leaks)
		}
	}
	baseline := lifecycle_handles_settled(LIFECYCLE_HANDLE_DEADLINE_MS * time.Millisecond)

	worst_leaks := lifecycle_wait_quiet()
	stats: bui.BKImageStats
	samples: [LIFECYCLE_CYCLES]int
	for cycle in 0 ..< LIFECYCLE_CYCLES {
		if lifecycle_open(args) {
			loaded += 1
		}
		editor_unload()
		stats = lifecycle_reap()
		leaks := lifecycle_wait_quiet()
		worst_leaks = max(worst_leaks, leaks)
		if leaks != 0 {
			fmt.printf("lifecycle: cycle leaked %d resources\n", leaks)
		}
		samples[cycle] = lifecycle_handles_settled(LIFECYCLE_HANDLE_DEADLINE_MS * time.Millisecond)
	}

	end := samples[LIFECYCLE_CYCLES - 1]
	steady := max(
		samples[LIFECYCLE_CYCLES - 1] - samples[LIFECYCLE_CYCLES - 2],
		samples[LIFECYCLE_CYCLES - 2] - samples[LIFECYCLE_CYCLES - 3],
	)
	min_step := samples[1] - samples[0]
	for step in 1 ..< LIFECYCLE_CYCLES {
		min_step = min(min_step, samples[step] - samples[step - 1])
	}
	expected := 1 + LIFECYCLE_WARMUP + LIFECYCLE_CYCLES
	harness.test_metric("cycles", f64(LIFECYCLE_CYCLES))
	harness.test_metric("loaded", f64(loaded))
	harness.test_metric("live_leaks", f64(worst_leaks))
	harness.test_metric("handles_start", f64(baseline))
	harness.test_metric("handles_end", f64(end))
	harness.test_metric("handle_delta", f64(end - baseline))
	harness.test_metric("handle_steady", f64(steady))
	harness.test_metric("handle_min_step", f64(min_step))
	for sample, cycle in samples {
		harness.test_metric(fmt.tprintf("handle_cycle_%d", cycle), f64(sample))
	}
	for step in 1 ..< LIFECYCLE_CYCLES {
		harness.test_metric(fmt.tprintf("handle_step_%d", step), f64(samples[step] - samples[step - 1]))
	}
	harness.test_metric("image_entries", f64(stats.entries))
	harness.test_metric("image_bytes", f64(stats.bytes))
	_ = harness.test_require(loaded == expected, "every open cycle must load a timeline")
	harness.test_end()
}

// The windowless lifecycle never plays, so it never opens a composite reader.
// This windowed cycle plays the two-media-track project until a pooled reader
// opens, unloads, and requires the pool to release it.
run_lifecycle_multi_test :: proc(args: ^testargs.Args, win: ^bui.BKWindow) {
	harness.test_begin("lifecycle-multi", .Hardware)
	if args.open_project == "" {
		harness.test_abort("needs --open-project <project>")
		bui.BK_window_quit()
		return
	}
	if !player_wait_gpu(win, 5000) {
		harness.test_skip("GPU renderer did not become ready")
		bui.BK_window_quit()
		return
	}
	cycles := 0
	peak := 0
	worst_leaks := 0
	for _ in 0 ..< LIFECYCLE_MULTI_CYCLES {
		editor_open_project(args.open_project)
		if !player_wait_media(win, 5000) {
			_ = harness.test_fail("the project did not load")
			break
		}
		editor_play_from(0, true)
		started := time.now()
		for time.duration_milliseconds(time.since(started)) < LIFECYCLE_MULTI_OPEN_MS {
			player_update()
			peak = max(peak, player_composite_readers())
			if peak > 0 {
				break
			}
			time.sleep(2 * time.Millisecond)
		}
		editor_pause()
		editor_unload()
		cycles += 1
		worst_leaks = max(worst_leaks, lifecycle_wait_quiet())
	}

	harness.test_metric("cycles", f64(cycles))
	harness.test_metric("peak_composite_readers", f64(peak))
	harness.test_metric("composite_readers", f64(player_composite_readers()))
	harness.test_metric("live_leaks", f64(worst_leaks))
	_ = harness.test_require(cycles == LIFECYCLE_MULTI_CYCLES, "every cycle must load and unload the project")
	_ = harness.test_require(peak > 0, "the compositor never opened a reader")
	_ = harness.test_require(player_composite_readers() == 0, "unload did not release the compositor readers")
	_ = harness.test_require(worst_leaks == 0, "a cycle leaked resources")
	harness.test_end()
	bui.BK_window_quit()
}
