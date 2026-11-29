package main

import "core:c"
import "core:fmt"
import "core:strings"
import "core:time"

import stbi "vendor:stb/image"

import "bui"
import "harness"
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
	{"commands", ui_commands_test},
	{"player", ui_player_test},
	{"player-cut", ui_player_test},
	{"player-seek", ui_player_seek_test},
	{"av-sync", ui_av_sync_test},
	{"av-sync-cut", ui_av_sync_test},
	{"rate", ui_rate_test},
}

ui_commands_test :: proc(args: ^testargs.Args, _: ^bui.BKWindow) {
	run_commands_test(args)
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
	harness.test_begin("shot", .Hardware)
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
		steps := 60
		accepted := 0
		last_exact := f64(-1)
		started := time.now()
		editor_begin_scrub(w * 0.1)
		for step in 0 ..< steps {
			editor_scrub_to(w * (0.1 + 0.8 * f32(step) / f32(steps - 1)))
			for _ in 0 ..< 12 {
				timeline_frame(nil, editor.timeline_node)
				if editor.scrub_exact && editor.scrub_exact_time != last_exact {
					accepted += 1
					last_exact = editor.scrub_exact_time
					break
				}
				time.sleep(2 * time.Millisecond)
			}
		}
		elapsed := time.duration_milliseconds(time.since(started))
		stats := decode_stats()
		harness.test_metric("drag_accepted", f64(accepted))
		harness.test_metric("drag_steps", f64(steps))
		harness.test_metric("drag_ms", elapsed)
		harness.test_metric("restarts", f64(stats.restarts))
		harness.test_metric("requests", f64(stats.requests))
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
		editor_end_scrub()
		for _ in 0 ..< 100 {
			timeline_frame(nil, editor.timeline_node)
			if !editor.scrub_release {
				break
			}
			time.sleep(5 * time.Millisecond)
		}
	}
	harness.test_end()
}

render_shot :: proc(width, height: c.int, path: cstring) {
	raster := bui.BUI_raster_create(width, height)
	if raster == nil {
		fmt.eprintln("raster create failed")
		return
	}
	bui.BK_render(app.ctx, raster, width, height, 1)

	w := int(bui.BUI_raster_width(raster))
	h := int(bui.BUI_raster_height(raster))
	src := bui.BUI_raster_pixels(raster)
	out := make([]u8, w * h * 4)
	defer delete(out)

	bg: [4]f32
	bui.BK_theme_color("region_bg", &bg[0])
	for y in 0 ..< h {
		for x in 0 ..< w {
			p := src[y * w + x]
			a := u32((p >> 24) & 0xff)
			if a == 0 {
				a = 255
			}
			r := u32((p >> 16) & 0xff)
			g := u32((p >> 8) & 0xff)
			b := u32(p & 0xff)
			inv := 255 - a
			i := (y * w + x) * 4
			out[i + 0] = u8(min(r + u32(bg[0] * 255) * inv / 255, 255))
			out[i + 1] = u8(min(g + u32(bg[1] * 255) * inv / 255, 255))
			out[i + 2] = u8(min(b + u32(bg[2] * 255) * inv / 255, 255))
			out[i + 3] = 255
		}
	}

	ok := stbi.write_png(path, c.int(w), c.int(h), 4, raw_data(out), c.int(w * 4))
	bui.BUI_raster_free(raster)
	fmt.println("shot", string(path), "ok", ok)
}
