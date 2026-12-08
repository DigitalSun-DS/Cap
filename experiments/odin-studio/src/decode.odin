package main

import "core:fmt"
import "core:sync"
import "core:time"
import d3d11 "vendor:directx/d3d11"

import "ffmpeg"
import "frame_budget"
import "harness"
import "media"
import "mf"
import "preview_policy"
import "scrub"
import "scrub_source"

decode_scrub: scrub.Service
decode_cell: ^scrub_source.Cell
decode_running: b32

frame_budget_shared: frame_budget.Shared
frame_budget_once: sync.Once

frame_budget_create :: proc() {
	frame_budget_shared = frame_budget.shared_init_default()
}

// One process-wide budget. Owners reserve from it; tests keep their own
// instance so tier-0 packages stay isolated.
frame_budget_get :: proc() -> ^frame_budget.Shared {
	sync.once_do(&frame_budget_once, frame_budget_create)
	return &frame_budget_shared
}

scrub_rate :: preview_policy.rate
scrub_frame_index :: preview_policy.frame_index

decode_start :: proc() {
	if bool(sync.atomic_load(&decode_running)) {
		return
	}
	mf.context_stats_reset()
	if decode_cell == nil {
		cell := new(scrub_source.Cell)
		decode_cell = cell
		scrub.init(
			&decode_scrub,
			scrub_source.cell_source(cell),
			scrub.Hooks {
				thread_init = scrub_source.thread_init,
				thread_shutdown = scrub_source.thread_shutdown,
				texture_create = mf_texture_create,
				texture_destroy = mf_texture_destroy,
			},
			frame_budget_get(),
		)
	}
	_ = scrub.start(&decode_scrub)
	if scrub.is_running(&decode_scrub) {
		sync.atomic_store(&decode_running, true)
	}
}

decode_release_frame :: proc() {
	if !bool(sync.atomic_load(&decode_running)) {
		return
	}
	scrub.release(&decode_scrub)
}

decode_stop :: proc() {
	if !bool(sync.atomic_load(&decode_running)) {
		return
	}
	editor.scrub_texture = nil
	editor.scrub_key = 0
	editor.scrub_frame_w = 0
	editor.scrub_frame_h = 0
	decode_release_frame()
	scrub.shutdown(&decode_scrub)
	sync.atomic_store(&decode_running, false)
}

decode_request :: proc(
	source: int,
	path: string,
	at, fps: f64,
	out_w: int,
	direction: preview_policy.Scrub_Direction = .None,
) {
	if path == "" || source < 0 {
		return
	}
	decode_start()
	if !bool(sync.atomic_load(&decode_running)) {
		return
	}
	scrub.request(&decode_scrub, source, path, at, fps, out_w, direction)
}

Decode_Stats :: struct {
	requests:   int,
	restarts:   int,
	seeks:      int,
	backend:    string,
	last_error: media.Error,
}

decode_stats :: proc() -> Decode_Stats {
	stats := scrub.stats(&decode_scrub)
	result := Decode_Stats {
		requests = stats.requests,
		restarts = stats.restarts,
		seeks = stats.seeks,
		last_error = stats.last_error,
	}
	if stats.has_session {
		result.backend = stats.hardware ? "mf" : "none"
	} else if stats.has_backend {
		result.backend = stats.last_hardware ? "mf" : "none"
	} else {
		result.backend = "none"
	}
	return result
}

decode_frame_argb :: proc(frame: scrub.Frame) -> ([]u32, bool) {
	if frame.width <= 0 || frame.height <= 0 {
		return nil, false
	}
	count := frame.width * frame.height
	pixels := make([]u32, count)
	if pixels == nil {
		return nil, false
	}
	if frame.texture != nil {
		if decode_cell == nil ||
		   !mf.output_texture_argb(
			   &decode_cell.mf,
			   cast(^d3d11.ITexture2D)frame.texture,
			   u32(frame.width),
			   u32(frame.height),
			   pixels,
		   ) {
			delete(pixels)
			return nil, false
		}
		return pixels, true
	}
	if len(frame.pixels) < count {
		delete(pixels)
		return nil, false
	}
	copy(pixels, frame.pixels)
	return pixels, true
}

decode_take :: proc() -> (frame: scrub.Frame, source: int, at: f64, ok: bool) {
	if !bool(sync.atomic_load(&decode_running)) {
		return
	}
	return scrub.take(&decode_scrub)
}

decode_take_source :: proc(source: int) -> (frame: scrub.Frame, at: f64, ok: bool) {
	if !bool(sync.atomic_load(&decode_running)) {
		return
	}
	frame_value, frame_at, taken := scrub.take_source_replace(&decode_scrub, source)
	if !taken {
		return
	}
	if frame_value.texture == nil {
		scrub.release(&decode_scrub)
		return {}, 0, false
	}
	return frame_value, frame_at, true
}

decode_wait :: proc(timeout: time.Duration) -> bool {
	if !bool(sync.atomic_load(&decode_running)) {
		return false
	}
	return scrub.wait(&decode_scrub, timeout)
}

decode_invalidate :: proc() {
	scrub.invalidate_all(&decode_scrub)
}

decode_live_sessions :: proc() -> int {
	return scrub.live_sessions(&decode_scrub)
}

decode_test :: proc(path: string) {
	harness.test_begin("decode", .Hardware)
	if path == "" {
		harness.test_abort("no input")
		return
	}
	decode_start()
	defer decode_stop()
	_, src_w, src_h, _, _, _ := ffmpeg.probe_media(path)
	width := preview_policy.width_for(src_w, src_h, preview_width_cap)
	times := [7]f64{0.0, 0.1, 0.2, 0.3, 0.4, 10.0, 0.2}
	frames := 0
	for at in times {
		started := time.now()
		decode_request(0, path, at, 30, width)
		deadline := time.now()
		found := false
		for time.since(deadline) < 8 * time.Second {
			if !decode_wait(8 * time.Second) {
				break
			}
			frame, _, frame_at, ok := decode_take()
			if !ok {
				continue
			}
			if scrub_frame_index(frame_at, 30) < scrub_frame_index(at, 30) {
				decode_release_frame()
				continue
			}
			pixels, pixels_ok := decode_frame_argb(frame)
			decode_release_frame()
			if !pixels_ok {
				harness.test_abort("the scrub frame at %.2f s has no readable pixels", at)
				return
			}
			elapsed := time.duration_milliseconds(time.since(started))
			fmt.println(
				"decode-test frame",
				at,
				"at",
				frame_at,
				"size",
				frame.width,
				frame.height,
				"ms",
				elapsed,
			)
			found = frame.width > 0 && frame.height > 0 && len(pixels) == frame.width * frame.height
			delete(pixels)
			if found {
				frames += 1
			}
			break
		}
		if !found {
			stats := decode_stats()
			if text := media.error_text(&stats.last_error); text != "" {
				fmt.eprintln("decode-test:", text)
			}
			harness.test_abort("timed out at %.2f s", at)
			return
		}
	}

	started := time.now()
	decode_request(0, path, 0.1, 30, width)
	deadline := time.now()
	for time.since(deadline) < 2 * time.Second {
		if !decode_wait(2 * time.Second) {
			break
		}
		if frame, _, _, ok := decode_take(); ok {
			pixels, pixels_ok := decode_frame_argb(frame)
			decode_release_frame()
			if !pixels_ok {
				harness.test_abort("the cached scrub frame has no readable pixels")
				return
			}
			delete(pixels)
			elapsed := time.duration_milliseconds(time.since(started))
			stats := decode_stats()
			ctx := mf.context_stats()
			scrub_stats := scrub.stats(&decode_scrub)
			harness.test_metric("frames", f64(frames))
			harness.test_metric("cache_ms", elapsed)
			harness.test_metric("restarts", f64(stats.restarts))
			harness.test_metric("seeks", f64(stats.seeks))
			harness.test_metric("ctx_program_wait_max_ms", ctx.program.wait_max_ms)
			harness.test_metric("ctx_program_waits", f64(ctx.program.waits))
			harness.test_metric("ctx_program_grants", f64(ctx.program.grants))
			harness.test_metric("ctx_composite_wait_max_ms", ctx.composite.wait_max_ms)
			harness.test_metric("ctx_scrub_wait_max_ms", ctx.scrub.wait_max_ms)
			harness.test_metric("ctx_export_wait_max_ms", ctx.export.wait_max_ms)
			harness.test_metric("budget_bytes", f64(scrub_stats.budget_bytes))
			harness.test_metric("budget_limit", f64(scrub_stats.budget_limit))
			harness.test_metric("budget_trims", f64(scrub_stats.budget_trims))
			harness.test_metric("budget_denied", f64(scrub_stats.budget_denied))
			shared := frame_budget_get()
			harness.test_metric("budget_program_bytes", f64(frame_budget.shared_usage(shared, .Program)))
			harness.test_metric("budget_composite_bytes", f64(frame_budget.shared_usage(shared, .Composite)))
			harness.test_metric("budget_scrub_bytes", f64(frame_budget.shared_usage(shared, .Scrub)))
			harness.test_metric("budget_export_bytes", f64(frame_budget.shared_usage(shared, .Export)))
			harness.test_metric("budget_total_bytes", f64(frame_budget.shared_total(shared)))
			fmt.println("decode-test cache ms", elapsed)
			fmt.println(
				"decode-test decoder",
				stats.backend,
				"restarts",
				stats.restarts,
				"seeks",
				stats.seeks,
			)
			fmt.println("decode-test ok")
			decode_sharpness_sweep(path, src_w, src_h)
			harness.test_end()
			return
		}
	}
	harness.test_abort("cache miss")
}
