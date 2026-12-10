package main

import "core:fmt"
import "core:strings"

import "composite"
import "harness"
import "media"
import "mf"
import "model"
import "preview_policy"
import "project_io"
import "proxy_gpu"
import "proxy_gpu/policy"
import "scene"

COMPOSITE_SAMPLE :: 0.5
COMPOSITE_STEP :: 0.1

// Drives the pool over two real MF readers at one output time, then a later
// target. It runs on this thread so the read, the key swap and the reader
// release are deterministic; the worker's concurrency has its own unit test.
run_composite_test :: proc(project_path: string) {
	harness.test_begin("composite-pool", .Hardware)
	if project_path == "" {
		harness.test_abort("pass --open-project <.capodin.json>")
		return
	}
	timeline, name, loaded, load_err := model.project_load(project_path)
	defer model.timeline_clear(&timeline)
	defer delete(name)
	if !harness.test_require(loaded, "project: %s", load_err) {
		harness.test_end()
		return
	}

	for &source in timeline.sources {
		if source.proxy_path != "" {
			delete(source.proxy_path)
			source.proxy_path = ""
		}
		ready := false
		if source.width > 0 && source.height > 0 && source.path != "" {
			wanted_w := preview_policy.proxy_width(
				source.width,
				source.height,
				scene.timeline_max_zoom(&timeline),
			)
			if project_io.proxy_decision(
				source.path,
				wanted_w,
				policy.proxy_encoder_name(proxy_gpu.configured_encoder()),
			) == .Ready {
				if stamp, stamp_ok := project_io.read_proxy_stamp(source.path); stamp_ok && stamp.proxy_width > 0 {
					source.proxy_path = project_io.proxy_path(source.path)
					source.proxy_w = stamp.proxy_width
					source.proxy_h = preview_policy.proxy_height(source.width, source.height, stamp.proxy_width)
					ready = true
				}
			}
		}
		if !ready {
			source.proxy_path = strings.clone(source.path)
			source.proxy_w = source.width
			source.proxy_h = source.height
		}
	}

	ok, init_err := mf.thread_init()
	if !ok {
		if init_err != "" {
			fmt.eprintln("composite-test:", init_err)
			delete(init_err)
		}
		harness.test_skip("Media Foundation DXVA is unavailable")
		return
	}
	defer mf.thread_shutdown()

	cells: [composite.FOLLOWERS]^Player_Cell
	readers: [composite.FOLLOWERS]media.Source
	for index in 0 ..< composite.FOLLOWERS {
		cell := new(Player_Cell)
		cells[index] = cell
		_ = player_cell_reader(cell)
		readers[index] = cell.reader
	}
	service: composite.Service
	composite.init(
		&service,
		readers,
		{
			thread_init = mf_composite_thread_init,
			thread_shutdown = mf_thread_shutdown,
			texture_create = composite_texture_create,
			texture_destroy = composite_texture_destroy,
		},
	)
	defer {
		composite.shutdown(&service)
		for cell in cells {
			free(cell)
		}
	}

	frame, has_frame := scene.frame_at(&timeline, COMPOSITE_SAMPLE)
	covers: [composite.FOLLOWERS]composite.Cover
	count := 0
	if has_frame {
		count = composite.plan(&timeline, frame, -1, &covers)
	}
	if !harness.test_require(has_frame && count == 2, "the project needs two media layers at %.2f s", COMPOSITE_SAMPLE) {
		harness.test_end()
		return
	}

	zoom_scale := 0.0
	zoom_travel := 0.0
	if region, _, has_region := scene.zoom_region_at(&timeline, COMPOSITE_SAMPLE); has_region {
		zoom := scene.zoom_timeline_build(&timeline, frame.layers[0], region)
		defer scene.zoom_timeline_destroy(&zoom)
		min_centre, max_centre := 1.0, 0.0
		span := max(region.end - region.start, 0.001)
		for step in 0 ..< 7 {
			view := scene.zoom_at(zoom, region.start + span * (0.2 + f64(step) * 0.1))
			zoom_scale = max(zoom_scale, view.scale)
			min_centre = min(min_centre, view.centre.x)
			max_centre = max(max_centre, view.centre.x)
		}
		zoom_travel = max(max_centre - min_centre, 0)
	}

	composite.update(&service, covers[:count])
	composite.pump(&service)
	before: [composite.FOLLOWERS]u64
	valid := 0
	for index in 0 ..< count {
		layer, has_layer := composite.layer(&service, covers[index].key)
		if has_layer && layer.texture != nil && layer.width > 0 && layer.height > 0 {
			valid += 1
		}
		before[index] = layer.key
		if has_layer {
			composite.unpin(&service, layer.pin)
		}
	}
	reads_before := composite.stats(&service).reads

	next_frame, has_next := scene.frame_at(&timeline, COMPOSITE_SAMPLE + COMPOSITE_STEP)
	next_covers: [composite.FOLLOWERS]composite.Cover
	next_count := 0
	if has_next {
		next_count = composite.plan(&timeline, next_frame, -1, &next_covers)
	}
	if harness.test_require(has_next && next_count == count, "the project keeps two media layers at %.2f s", COMPOSITE_SAMPLE + COMPOSITE_STEP) {
		composite.update(&service, next_covers[:next_count])
		composite.pump(&service)
	}
	swaps := 0
	textures: [composite.FOLLOWERS]rawptr
	for index in 0 ..< next_count {
		layer, has_layer := composite.layer(&service, next_covers[index].key)
		if !has_layer {
			continue
		}
		if layer.key != before[index] {
			swaps += 1
		}
		textures[index] = layer.texture
		composite.unpin(&service, layer.pin)
	}
	pool_stats := composite.stats(&service)
	reads_after := pool_stats.reads

	composite.shutdown(&service)
	after_stats := composite.stats(&service)
	readers_after := after_stats.readers

	harness.test_metric("layers", f64(count))
	harness.test_metric("valid", f64(valid))
	harness.test_metric("reads_before", f64(reads_before))
	harness.test_metric("reads_after", f64(reads_after))
	distinct_textures := 0
	if textures[0] != nil {
		distinct_textures += 1
	}
	if textures[1] != nil && textures[1] != textures[0] {
		distinct_textures += 1
	}
	harness.test_metric("key_swaps", f64(swaps))
	harness.test_metric("distinct", f64(distinct_textures))
	harness.test_metric("layer_serves", f64(pool_stats.serves[0] + pool_stats.serves[1]))
	harness.test_metric("cancels", f64(pool_stats.cancels))
	harness.test_metric("budget_bytes", f64(pool_stats.budget_composite_bytes))
	harness.test_metric("budget_after", f64(after_stats.budget_composite_bytes))
	harness.test_metric("zoom_scale", zoom_scale)
	harness.test_metric("zoom_travel", zoom_travel)
	harness.test_metric("readers", f64(readers_after))
	ctx := mf.context_stats()
	harness.test_metric("ctx_program_wait_max_ms", ctx.program.wait_max_ms)
	harness.test_metric("ctx_composite_wait_max_ms", ctx.composite.wait_max_ms)
	harness.test_metric("ctx_scrub_wait_max_ms", ctx.scrub.wait_max_ms)
	harness.test_metric("ctx_export_wait_max_ms", ctx.export.wait_max_ms)
	fmt.printf(
		"composite-test layers=%d valid=%d reads=%d/%d swaps=%d readers=%d\n",
		count,
		valid,
		reads_before,
		reads_after,
		swaps,
		readers_after,
	)
	_ = harness.test_require(valid == count, "every layer presented a texture")
	_ = harness.test_require(reads_before == count && reads_after == count * 2, "the pool read each target once")
	_ = harness.test_require(swaps == count, "every layer swapped to its other texture")
	_ = harness.test_require(distinct_textures == count, "the two layers use distinct textures")
	_ = harness.test_require(zoom_scale >= 1.5, "the project resolves a zoomed source view")
	_ = harness.test_require(zoom_travel >= 0.1, "the zoom anchor follows the recorded cursor")
	_ = harness.test_require(readers_after == 0, "shutdown released both readers")
	_ = harness.test_require(pool_stats.serves[0] == 2 && pool_stats.serves[1] == 2, "each slot served both targets")
	_ = harness.test_require(pool_stats.cancels == 0, "the row is single-threaded, so nothing is cancelled")
	_ = harness.test_require(
		pool_stats.slot_budget_bytes[0] + pool_stats.slot_budget_bytes[1] == pool_stats.budget_composite_bytes,
		"the slot reservations are the composite ledger",
	)
	_ = harness.test_require(after_stats.budget_composite_bytes == 0, "shutdown returned the budget")
	harness.test_end()
}
