package main

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:time"

import "bui"
import "editor_state"
import "harness"
import "proc_metrics"
import "scrub_bench"
import "testargs"

Ui_Dispatch :: enum u8 {
	Not_Found,
	Needs_Window,
	Done,
}

Ui_Runner :: proc(args: ^testargs.Args, win: ^bui.BKWindow)

Ui_Runner_Entry :: struct {
	name: string,
	run:  Ui_Runner,
}

UI_RUNNERS := [?]Ui_Runner_Entry {
	{"smoke", run_smoke_test},
	{"shot", run_shot_test},
	{"shot-zoom", run_shot_test},
	{"render", run_render_test},
	{"commands", ui_commands_test},
	{"lifecycle", ui_lifecycle_test},
	{"lifecycle-multi", run_lifecycle_multi_test},
	{"ui", ui_dispatch_test},
	{"export-ui", ui_export_test},
	{"player", ui_player_test},
	{"player-cut", ui_player_test},
	{"player-multi", ui_player_test},
	{"player-zoom", ui_player_test},
	{"player-seek", ui_player_seek_test},
	{"av-sync", ui_av_sync_test},
	{"av-sync-cut", ui_av_sync_test},
	{"rate", ui_rate_test},
}

ui_commands_test :: proc(args: ^testargs.Args, _: ^bui.BKWindow) {
	run_commands_test(args)
}

ui_lifecycle_test :: proc(args: ^testargs.Args, _: ^bui.BKWindow) {
	run_lifecycle_test(args)
}

ui_dispatch_test :: proc(args: ^testargs.Args, _: ^bui.BKWindow) {
	run_ui_dispatch_test(args)
}

ui_export_test :: proc(args: ^testargs.Args, _: ^bui.BKWindow) {
	run_export_ui_test(args)
}

run_ui_test :: proc(name: string, args: ^testargs.Args, win: ^bui.BKWindow) -> Ui_Dispatch {
	if name == "" {
		return .Not_Found
	}
	for entry in UI_RUNNERS {
		if entry.name != name {
			continue
		}
		if ui_test_needs_window(entry.name) && win == nil {
			return .Needs_Window
		}
		entry.run(args, win)
		return .Done
	}
	return .Not_Found
}

ui_test_exists :: proc(name: string) -> bool {
	for entry in UI_RUNNERS {
		if entry.name == name {
			return true
		}
	}
	return false
}

ui_test_needs_window :: proc(name: string) -> bool {
	config, _ := harness.config_for(name)
	return config.window
}

run_smoke_test :: proc(args: ^testargs.Args, win: ^bui.BKWindow) {
	harness.test_begin("smoke", .Hardware)
	started := time.now()
	bui.BK_window_render_now(win)
	gpu_ready := player_wait_gpu(win, 5000)
	wait_ms := time.duration_milliseconds(time.since(started))
	harness.test_metric("gpu", gpu_ready ? 1 : 0)
	harness.test_metric("gpu_wait_ms", wait_ms)
	harness.test_metric("frames", f64(bui.BK_window_frames(win)))
	_ = harness.test_require(gpu_ready, "the GPU renderer did not attach within %d ms", 5000)
	fmt.printf(
		"smoke ok: native window created and rendered, gpu=%v after %.0f ms\n",
		gpu_ready,
		wait_ms,
	)
	harness.test_end()
}

ui_player_test :: proc(args: ^testargs.Args, win: ^bui.BKWindow) {
	run_player_test(win, args.open_path, args.open_project, args.player_seconds, args.perf, args.name)
}

ui_player_seek_test :: proc(args: ^testargs.Args, win: ^bui.BKWindow) {
	run_player_seek_test(win, args.open_path, args.open_project, args.player_seek)
}

ui_av_sync_test :: proc(args: ^testargs.Args, win: ^bui.BKWindow) {
	run_video_sync_test(win, args.open_path, args.open_project, args.av_sync_seconds, args.perf, args.name)
}

ui_rate_test :: proc(args: ^testargs.Args, win: ^bui.BKWindow) {
	run_video_rate_test(win, args.open_path, args.rate_speed)
}

run_shot_test :: proc(args: ^testargs.Args, win: ^bui.BKWindow) {
	harness.test_begin(args.name, .Hardware)
	if args.open_project == "" && args.open_path == "" {
		harness.test_abort("needs --open <video> or --open-project <project>")
		return
	}
	if args.open_project != "" {
		editor_open_project(args.open_project)
	} else if args.open_path != "" {
		editor_load(args.open_path)
	}
	shot_path := harness.test_path("shot.png")
	defer delete(shot_path)
	deadline := time.now()
	for !player_has_frame() && time.duration_seconds(time.since(deadline)) < 2 {
		player_update()
		time.sleep(10 * time.Millisecond)
	}
	render_shot(1180, 760, strings.clone_to_cstring(shot_path, context.temp_allocator))

	if editor.timeline_draw_w > 0 {
		w := f32(editor.timeline_draw_w)
		header := editor_state.HEADER_WIDTH
		content := max(w - header, 1)
		steps := 60
		accepted := 0
		last_exact := f64(-1)
		started := time.now()
		latencies := make([dynamic]f64, 0, steps, context.temp_allocator)
		defer delete(latencies)
		editor_begin_scrub(header + content * 0.1)
		for step in 0 ..< steps {
			step_started := time.now()
			editor_scrub_to(header + content * (0.1 + 0.8 * f32(step) / f32(steps - 1)))
			for _ in 0 ..< 12 {
				timeline_frame(nil, editor.timeline_node)
				if editor.scrub_exact && editor.scrub_exact_time != last_exact {
					accepted += 1
					last_exact = editor.scrub_exact_time
					append(&latencies, time.duration_milliseconds(time.since(step_started)))
					break
				}
				time.sleep(2 * time.Millisecond)
			}
		}
		elapsed := time.duration_milliseconds(time.since(started))
		stats := decode_stats()
		slice.sort(latencies[:])
		latency_median := scrub_bench.percentile(latencies[:], 0.5)
		latency_p95 := scrub_bench.percentile(latencies[:], 0.95)
		latency_min := 0.0
		latency_max := 0.0
		if len(latencies) > 0 {
			latency_min = latencies[0]
			latency_max = latencies[len(latencies) - 1]
		}
		harness.test_metric("drag_accepted", f64(accepted))
		harness.test_metric("drag_steps", f64(steps))
		harness.test_metric("drag_ms", elapsed)
		harness.test_metric("drag_latency_min_ms", latency_min)
		harness.test_metric("drag_latency_median_ms", latency_median)
		harness.test_metric("drag_latency_p95_ms", latency_p95)
		harness.test_metric("drag_latency_max_ms", latency_max)
		harness.test_metric("drag_updates_per_s", f64(accepted) / max(elapsed / 1000, 0.001))
		harness.test_metric("restarts", f64(stats.restarts))
		harness.test_metric("requests", f64(stats.requests))
		harness.test_metric("peak_rss_mb", proc_metrics.peak_rss_mb())
		harness.test_metric("cpu_s", proc_metrics.cpu_seconds())
		harness.test_require(accepted > 0, "the scrub drag produced no exact frames")
		fmt.println(
			"verify drag accepted", accepted, "of", steps,
			"ms", elapsed,
			"restarts", stats.restarts,
			"requests", stats.requests,
			"backend", stats.backend,
		)
		scrub_path := harness.test_path("scrub-shot.png")
		defer delete(scrub_path)
		render_shot(1180, 760, strings.clone_to_cstring(scrub_path, context.temp_allocator))
		harness.test_metric("scrub_zoom_draws", f64(editor.scrub_zoom_draws))
		harness.test_metric("scrub_zoom_src_min", editor.scrub_zoom_src_min)
		editor_end_scrub()
		for _ in 0 ..< 100 {
			timeline_frame(nil, editor.timeline_node)
			if !editor.scrub_release {
				break
			}
			time.sleep(5 * time.Millisecond)
		}

		// A scrub drops the player zoom while its overlay is up; releasing it
		// must re-resolve the region under the playhead.
		editor.playhead = 2
		editor_add_zoom()
		editor_show_time(editor.playhead, true)
		zoom_deadline := time.now()
		for !player_has_frame() && time.since(zoom_deadline) < 2 * time.Second {
			player_update()
			time.sleep(10 * time.Millisecond)
		}
		for _ in 0 ..< 5 {
			player_update()
			timeline_frame(nil, editor.timeline_node)
		}
		editor.timeline_draw_w = 1000
		layout := editor_layout()
		width := timeline_node_width()
		track_w := width - layout.header_width - editor_state.TIMELINE_INSET * 2
		left := layout.header_width + editor_state.TIMELINE_INSET
		scrub_x := left + editor_state.x_at(editor_view(), 2, track_w)
		editor_begin_scrub(scrub_x)
		editor_scrub_to(scrub_x)
		for _ in 0 ..< 5 {
			player_update()
			timeline_frame(nil, editor.timeline_node)
		}
		editor_end_scrub()
		for _ in 0 ..< 100 {
			player_update()
			timeline_frame(nil, editor.timeline_node)
			if !editor.scrub_release {
				break
			}
			time.sleep(5 * time.Millisecond)
		}
		player_update()
		editor.timeline_draw_w = 0
		harness.test_metric("scrub_zoom_after", player.zoom_active ? 1 : 0)
		_ = harness.test_require(
			player.zoom_active,
			"a scrub release re-resolves the zoom under the playhead",
		)
	}
	harness.test_end()
}

