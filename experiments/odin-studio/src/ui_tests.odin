package main

import "core:fmt"
import "core:os/os2"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:time"

import "bui"
import "composite"
import "editor_state"
import "effect"
import "harness"
import "preview_policy"
import "proc_metrics"
import "project_io"
import "proxy_gpu"
import "proxy_gpu/policy"
import "scene"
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
	{"shot-composite", run_shot_test},
	{"shot-zoom", run_shot_test},
	{"render", run_render_test},
	{"commands", ui_commands_test},
	{"lifecycle", ui_lifecycle_test},
	{"lifecycle-multi", run_lifecycle_multi_test},
	{"proxy-gen", run_proxy_gen_test},
	{"ui", ui_dispatch_test},
	{"export-ui", ui_export_test},
	{"player", ui_player_test},
	{"player-cut", ui_player_test},
	{"player-transition", ui_player_test},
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
	if args.name == "shot-composite" {
		if track, ok := editor_program_track(); ok {
			for &clip in editor.timeline.tracks[track].clips {
				clip.effect = effect.grade_ref({exposure = 0.25, contrast = 1.2, saturation = 0.9})
			}
		}
	}
	shot_path := harness.test_path("shot.png")
	defer delete(shot_path)
	deadline := time.now()
	for !player_has_frame() && time.duration_seconds(time.since(deadline)) < 2 {
		player_update()
		time.sleep(10 * time.Millisecond)
	}
	render_shot(1180, 760, strings.clone_to_cstring(shot_path, context.temp_allocator))
	player_stats_reset()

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
		if args.name == "shot-composite" {
			probe_fps := 30.0
			if editor.active_source >= 0 && editor.active_source < len(editor.timeline.sources) {
				probe_fps = f64(editor.timeline.sources[editor.active_source].fps)
			}
			probe_frame := 1 / preview_policy.rate(probe_fps)
			probe_time := editor_duration() * 0.5
			found_probe := false
			for attempt in 0 ..< 64 {
				if found_probe {
					break
				}
				base := f64(attempt) * probe_frame
				candidates := [2]f64 {
					min(probe_time + base, max(editor_duration() - probe_frame, 0)),
					max(probe_time - base, 0),
				}
				for candidate in candidates {
					target := candidate + 0.75 * probe_frame
					probed, ok := scene.frame_at(&editor.timeline, target)
					if !ok {
						continue
					}
					if probed.count >= 2 {
						probe_time = target
						found_probe = true
						break
					}
				}
			}
			_ = harness.test_require(
				found_probe,
				"shot-composite: no output time with >= 2 layers to sample covers at (duration %.3f)",
				editor_duration(),
			)
			if found_probe {
				editor_show_time(probe_time, true)
				probe_deadline := time.now()
				for (player_seek_pending() || !player_has_frame()) &&
				    time.since(probe_deadline) < 2 * time.Second {
					player_update()
					time.sleep(5 * time.Millisecond)
				}
			}
			// Poll real pool state, not a settling interval: the upper layer
			// must have resolved before the offscreen draw samples the graph.
			covers_deadline := time.now()
			for !player_covers_ready() && time.since(covers_deadline) < 2 * time.Second {
				timeline_frame(nil, editor.timeline_node)
				time.sleep(2 * time.Millisecond)
			}
			_ = harness.test_require(
				player_covers_ready(),
				"shot-composite: covers not ready at probe time %.3f (cover_count=%d budget=%d missing=%d)",
				probe_time,
				player.cover_count,
				composite.stats(&player.compositor).budget_composite_bytes,
				player.cover_missing,
			)
			player_publish_composite(false)
			// Half-opacity upper layer so the program layer is drawn too, which
			// is what makes a broken override or program grade observable.
			for index in 0 ..< player.spec.frame.count {
				if player.spec.frame.layers[index].track != player.frame_program {
					player.spec.frame.layers[index].opacity = 0.5
				}
			}
		}
		scrub_path := harness.test_path("scrub-shot.png")
		defer delete(scrub_path)
		render_shot(1180, 760, strings.clone_to_cstring(scrub_path, context.temp_allocator))
		harness.test_metric("resize_reopens", f64(player_stats().resizes))
		harness.test_metric("scrub_zoom_draws", f64(editor.scrub_zoom_draws))
		harness.test_metric("scrub_zoom_src_min", editor.scrub_zoom_src_min)
		harness.test_metric("scrub_layers", f64(editor.scrub_layers_max))
		harness.test_metric("scrub_composed_frames", f64(editor.scrub_composed_frames))
		harness.test_metric("scrub_composite_draws", f64(editor.scrub_composite_draws))
		harness.test_metric("scrub_effect_draws", f64(editor.scrub_effect_draws))
		harness.test_metric("scrub_program_draws", f64(editor.scrub_program_draws))
		harness.test_metric("scrub_program_effect_draws", f64(editor.scrub_program_effect_draws))
		harness.test_metric("scrub_program_override", f64(editor.scrub_program_override))
		harness.test_metric("scrub_fallbacks", f64(editor.scrub_fallbacks))
		composite_stats := composite.stats(&player.compositor)
		layer_serves := 0
		for index in 0 ..< composite.FOLLOWERS {
			layer_serves += composite_stats.serves[index]
		}
		harness.test_metric("scrub_layer_serves", f64(layer_serves))
		harness.test_metric("scrub_cancels", f64(composite_stats.cancels))
		harness.test_metric("composite_budget_bytes", f64(composite_stats.budget_composite_bytes))
		harness.test_metric("scrub_missing_layers", f64(player.cover_missing))
		harness.test_require(
			composite_stats.cancels <= steps,
			"cancels stay within one per drag step",
		)
		editor_end_scrub()
		for _ in 0 ..< 100 {
			timeline_frame(nil, editor.timeline_node)
			if !editor.scrub_release {
				break
			}
			time.sleep(5 * time.Millisecond)
		}

		fps := 30.0
		if editor.active_source >= 0 && editor.active_source < len(editor.timeline.sources) {
			fps = f64(editor.timeline.sources[editor.active_source].fps)
		}
		rate := preview_policy.rate(fps)
		frame := 1 / rate
		probe_time := editor_duration() * 0.5
		found_probe := false
		for attempt in 0 ..< 64 {
			if found_probe {
				break
			}
			base := f64(attempt) * frame
			candidates := [2]f64 {
				min(probe_time + base, max(editor_duration() - frame, 0)),
				max(probe_time - base, 0),
			}
			for candidate in candidates {
				target := candidate + 0.75 * frame
				probed, ok := scene.frame_at(&editor.timeline, target)
				if !ok {
					continue
				}
				if _, has := editor_preview_layer(probed); has {
					probe_time = target
					found_probe = true
					break
				}
			}
		}
		editor.playhead = probe_time
		editor_add_zoom()
		editor_show_time(editor.playhead, true)
		zoom_deadline := time.now()
		for (player_seek_pending() || !player_has_frame()) &&
		    time.since(zoom_deadline) < 2 * time.Second {
			player_update()
			time.sleep(5 * time.Millisecond)
		}
		editor.timeline_draw_w = 1000
		layout := editor_layout()
		width := timeline_node_width()
		track_w := width - layout.header_width - editor_state.TIMELINE_INSET * 2
		left := layout.header_width + editor_state.TIMELINE_INSET
		scrub_x := left + editor_state.x_at(editor_view(), probe_time, track_w)
		editor_begin_scrub(scrub_x)
		editor_scrub_to(scrub_x)
		scrub_layer_time := f64(0)
		has_scrub_layer := false
		if probed, ok := scene.frame_at(&editor.timeline, editor.scrub_time); ok {
			if layer, has := editor_preview_layer(probed); has {
				scrub_layer_time = layer.source_time
				has_scrub_layer = true
			}
		}
		exact_deadline := time.now()
		had_exact := false
		for time.since(exact_deadline) < 2 * time.Second {
			player_update()
			timeline_frame(nil, editor.timeline_node)
			if has_scrub_layer && editor_scrub_exact_current(scrub_layer_time) {
				had_exact = true
				break
			}
			time.sleep(2 * time.Millisecond)
		}
		overlay_time := editor.scrub_exact_time
		editor_end_scrub()
		for _ in 0 ..< 100 {
			player_update()
			timeline_frame(nil, editor.timeline_node)
			if !editor.scrub_release {
				break
			}
			time.sleep(5 * time.Millisecond)
		}
		at_hide := player_presented_time()
		editor.timeline_draw_w = 0
		_ = harness.test_require(had_exact, "the scrub overlay produced an exact frame")
		if had_exact {
			same_frame := at_hide <= overlay_time + 0.001 && overlay_time < at_hide + frame
			harness.test_metric("release_frame_delta", (at_hide - overlay_time) * rate)
			_ = harness.test_require(
				same_frame,
				"the release presents the frame the scrub overlay showed",
			)
		}
		harness.test_metric("scrub_zoom_after", player.zoom_active ? 1 : 0)
		_ = harness.test_require(
			player.zoom_active,
			"a scrub release re-resolves the zoom under the playhead",
		)
	}
	harness.test_end()
}

run_proxy_gen_test :: proc(args: ^testargs.Args, _: ^bui.BKWindow) {
	harness.test_begin("proxy-gen", .Hardware)
	if args.open_path == "" {
		harness.test_abort("needs --open <video> (the tiny fixture)")
		return
	}
	data, read_err := os2.read_entire_file_from_path(args.open_path, context.allocator)
	if read_err != nil {
		harness.test_abort("could not read the fixture %s: %v", args.open_path, read_err)
		return
	}
	defer delete(data)
	base := harness.test_dir()
	defer delete(base)
	dir := fmt.aprintf("%s/proxy-gen-%d", base, time.time_to_unix_nano(time.now()))
	defer delete(dir)
	if mkdir_err := os2.make_directory_all(dir); mkdir_err != nil {
		harness.test_abort("could not create the proxy-gen dir %s: %v", dir, mkdir_err)
		return
	}
	defer os2.remove_all(dir)
	copy_path := filepath.join([]string{dir, filepath.base(args.open_path)}) or_else ""
	if copy_path == "" {
		harness.test_abort("could not build the proxy-gen copy path in %s", dir)
		return
	}
	defer delete(copy_path)
	if write_err := os2.write_entire_file(copy_path, data); write_err != nil {
		harness.test_abort("could not copy the fixture to %s: %v", copy_path, write_err)
		return
	}
	editor_load_recording(copy_path)
	deadline := time.now()
	for time.since(deadline) < 30 * time.Second {
		proxy_job_update()
		player_update()
		if editor.active_source >= 0 && editor.active_source < len(editor.timeline.sources) &&
		   editor.timeline.sources[editor.active_source].proxy_path != "" &&
		   !player_seek_pending() && player_has_frame() {
			break
		}
		time.sleep(2 * time.Millisecond)
	}
	has_source := editor.active_source >= 0 && editor.active_source < len(editor.timeline.sources)
	source_proxy := has_source ? editor.timeline.sources[editor.active_source].proxy_path : ""
	stamp, stamp_ok := project_io.read_proxy_stamp(copy_path)
	decision := project_io.Proxy_State.Missing
	if stamp_ok {
		decision = project_io.proxy_decision(
			copy_path,
			stamp.proxy_width,
			policy.proxy_encoder_name(proxy_gpu.configured_encoder()),
		)
	}
	expected := project_io.proxy_path(copy_path, context.temp_allocator)
	defer delete(expected, context.temp_allocator)
	has_frame := player_has_frame()
	seek_pending := player_seek_pending()
	ready := has_source && stamp_ok && source_proxy != "" && source_proxy == expected &&
		decision == .Ready && has_frame && !seek_pending
	harness.test_metric("proxy_ready", ready ? 1 : 0)
	_ = harness.test_require(has_source, "proxy-gen: no active source after loading %s", copy_path)
	_ = harness.test_require(
		source_proxy != "",
		"proxy-gen: stuck with an empty proxy_path (no proxy generated or applied)",
	)
	_ = harness.test_require(
		source_proxy == expected,
		"proxy-gen: stuck with proxy_path %s, expected %s",
		source_proxy,
		expected,
	)
	_ = harness.test_require(stamp_ok, "proxy-gen: stuck with no proxy stamp for %s", copy_path)
	_ = harness.test_require(
		decision == .Ready,
		"proxy-gen: stuck with proxy_decision %v for %s (want Ready at width %d)",
		decision,
		copy_path,
		stamp.proxy_width,
	)
	_ = harness.test_require(has_frame, "proxy-gen: stuck with no presented frame")
	_ = harness.test_require(
		!seek_pending,
		"proxy-gen: stuck with seek pending after the proxy switch (proxy_path=%s has_frame=%v)",
		source_proxy,
		has_frame,
	)
	editor_unload()
	harness.test_end()
}

