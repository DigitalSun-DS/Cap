package main

import "core:fmt"
import "core:time"

import win32 "core:sys/windows"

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
LIFECYCLE_CYCLES :: 4

lifecycle_handles :: proc() -> int {
	count: win32.DWORD
	if !bool(get_process_handle_count(win32.GetCurrentProcess(), &count)) {
		return -1
	}
	return int(count)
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

	loaded := 1
	for _ in 0 ..< LIFECYCLE_WARMUP {
		if lifecycle_open(args) {
			loaded += 1
		}
		editor_unload()
		if leaks := lifecycle_wait_quiet(); leaks != 0 {
			fmt.printf("lifecycle: warmup leaked %d resources\n", leaks)
		}
	}
	baseline := lifecycle_handles()

	worst_leaks := lifecycle_wait_quiet()
	for _ in 0 ..< LIFECYCLE_CYCLES {
		if lifecycle_open(args) {
			loaded += 1
		}
		editor_unload()
		leaks := lifecycle_wait_quiet()
		worst_leaks = max(worst_leaks, leaks)
		if leaks != 0 {
			fmt.printf("lifecycle: cycle leaked %d resources\n", leaks)
		}
	}

	end := lifecycle_handles()
	expected := 1 + LIFECYCLE_WARMUP + LIFECYCLE_CYCLES
	harness.test_metric("cycles", f64(LIFECYCLE_CYCLES))
	harness.test_metric("loaded", f64(loaded))
	harness.test_metric("live_leaks", f64(worst_leaks))
	harness.test_metric("handles_start", f64(baseline))
	harness.test_metric("handles_end", f64(end))
	harness.test_metric("handle_delta", f64(end - baseline))
	_ = harness.test_require(loaded == expected, "every open cycle must load a timeline")
	harness.test_end()
}
