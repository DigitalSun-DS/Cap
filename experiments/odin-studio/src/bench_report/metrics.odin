package bench_report

import "core:fmt"
import "core:strings"

import "../harness"

SUITE_PATH :: "src/bench_report"

Metric_Direction :: enum u8 {
	Lower,
	Higher,
	None,
}

Metric_Scale :: enum u8 {
	Percent,
	Tail,
	Absolute,
}

Metric_Spec :: struct {
	name:          string,
	direction:     Metric_Direction,
	scale:         Metric_Scale,
	tolerance_pct: f64,
	floor:         f64,
	absolute_value: bool,
}

METRICS := [?]Metric_Spec {
	{name = "drag_p50_ms", direction = .Lower, scale = .Percent},
	{name = "drag_p95_ms", direction = .Lower, scale = .Tail},
	{name = "back_small_p95_ms", direction = .Lower, scale = .Tail},
	{name = "jump_p95_ms", direction = .Lower, scale = .Tail},
	{name = "fwd_small_p95_ms", direction = .Lower, scale = .Tail},
	{name = "drag_p99_ms", direction = .Lower, scale = .Tail},
	{name = "drag_max_ms", direction = .Lower, scale = .Tail, floor = 5},
	{name = "drag_back_mean_ms", direction = .Lower, scale = .Percent},
	{name = "drag_back_misses", direction = .None},
	{name = "drag_back_stall_ms", direction = .None},
	{name = "cache_entries", direction = .None},
	{name = "cache_bytes", direction = .None},
	{name = "cache_peak_bytes", direction = .None},
	{name = "scrub_misses", direction = .Lower, scale = .Absolute, floor = 1},
	{name = "back_small_misses", direction = .Lower, scale = .Absolute, floor = 1},
	{name = "jump_misses", direction = .Lower, scale = .Absolute, floor = 1},
	{name = "fwd_small_misses", direction = .Lower, scale = .Absolute, floor = 1},
	{name = "ui_block_max_ms", direction = .Lower, scale = .Tail, floor = 1},
	{name = "max_seek_ms", direction = .Lower, scale = .Tail, floor = 20},
	{name = "seek_median_ms", direction = .Lower, scale = .Tail, floor = 20},
	{name = "first_seek_ms", direction = .Lower, scale = .Tail, floor = 20},
	{name = "drag_ms", direction = .Lower, scale = .Percent},
	{name = "drag_latency_median_ms", direction = .Lower, scale = .Percent},
	{name = "drag_latency_min_ms", direction = .Lower, scale = .Percent},
	{name = "drag_latency_p95_ms", direction = .Lower, scale = .Tail},
	{name = "drag_latency_max_ms", direction = .Lower, scale = .Tail},
	{name = "drag_updates_per_s", direction = .Higher, scale = .Percent},
	{name = "drag_accepted", direction = .Higher, scale = .Absolute},
	{name = "cache_ms", direction = .Lower, scale = .Percent},
	{name = "wall_s", direction = .Lower, scale = .Percent},
	{name = "cpu_s", direction = .Lower, scale = .Percent, floor = 0.05},
	{name = "peak_rss_mb", direction = .Lower, scale = .Percent},
	{name = "export_seconds", direction = .Lower, scale = .Percent},
	{name = "interval_p50_ms", direction = .Lower, scale = .Percent},
	{name = "interval_p99_ms", direction = .Lower, scale = .Tail},
	{name = "interval_max_ms", direction = .Lower, scale = .Tail},
	{name = "lag_p50_ms", direction = .Lower, scale = .Percent, absolute_value = true},
	{name = "lag_p95_ms", direction = .Lower, scale = .Tail, floor = 5, absolute_value = true},
	{name = "lag_max_ms", direction = .Lower, scale = .Tail, floor = 5, absolute_value = true},
	{name = "delta_ms", direction = .Lower, scale = .Absolute, floor = 50},
	{name = "cut_gap_ms", direction = .Lower, scale = .Percent, floor = 10},
	{name = "play_audio_ms", direction = .Lower, scale = .Percent, floor = 10},
	{name = "play_video_ms", direction = .Lower, scale = .Percent, floor = 10},
	{name = "pause_audio_ms", direction = .Lower, scale = .Percent, floor = 10},
	{name = "pause_video_ms", direction = .Lower, scale = .Percent, floor = 10},
	{name = "cut_audio_ms", direction = .Lower, scale = .Percent, floor = 10},
	{name = "cut_video_ms", direction = .Lower, scale = .Percent, floor = 10},
	{name = "max_clock_error_ms", direction = .Lower, scale = .Percent, floor = 5},
	{name = "gpu_wait_ms", direction = .Lower, scale = .Percent},
	{name = "ctx_program_wait_max_ms", direction = .Lower, scale = .Tail, floor = 1},
	{name = "ctx_program_waits", direction = .None},
	{name = "ctx_program_grants", direction = .None},
	{name = "ctx_composite_wait_max_ms", direction = .None},
	{name = "ctx_scrub_wait_max_ms", direction = .None},
	{name = "ctx_export_wait_max_ms", direction = .None},
	{name = "budget_bytes", direction = .None},
	{name = "budget_limit", direction = .None},
	{name = "budget_trims", direction = .None},
	{name = "budget_denied", direction = .None},
	{name = "budget_program_bytes", direction = .None},
	{name = "budget_composite_bytes", direction = .None},
	{name = "budget_scrub_bytes", direction = .None},
	{name = "budget_export_bytes", direction = .None},
	{name = "budget_total_bytes", direction = .None},
	{name = "gpu_draws", direction = .None},
	{name = "fps", direction = .Higher, scale = .Percent, tolerance_pct = 5},
	{name = "fps_ratio", direction = .Higher, scale = .Percent, tolerance_pct = 3},
	{name = "rate_ratio", direction = .Higher, scale = .Percent, tolerance_pct = 3},
	{name = "presents", direction = .Higher, scale = .Percent, tolerance_pct = 10},
	{name = "frames", direction = .Higher, scale = .Percent, tolerance_pct = 10},
	{name = "read_frames", direction = .Higher, scale = .Percent, tolerance_pct = 10},
	{name = "cached", direction = .Higher, scale = .Percent, tolerance_pct = 20},
	{name = "prepared", direction = .Higher, scale = .Absolute},
	{name = "activated", direction = .Higher, scale = .Absolute},
	{name = "captured", direction = .Higher, scale = .Percent, tolerance_pct = 10},
	{name = "encoded", direction = .Higher, scale = .Percent, tolerance_pct = 10},
	{name = "position_s", direction = .Higher, scale = .Percent, tolerance_pct = 5},
	{name = "buffered_s", direction = .Higher, scale = .Percent, tolerance_pct = 20},
	{name = "cut_valid", direction = .Higher, scale = .Absolute},
	{name = "gpu", direction = .Higher, scale = .Absolute},
	{name = "drops", direction = .Lower, scale = .Absolute, floor = 5},
	{name = "resize_reopens", direction = .Lower, scale = .Absolute},
	{name = "base_drops", direction = .Lower, scale = .Absolute},
	{name = "drop_pct", direction = .Lower, scale = .Percent, floor = 3},
	{name = "live_leaks", direction = .Lower, scale = .Absolute},
	{name = "handle_delta", direction = .Lower, scale = .Absolute, floor = 2},
	{name = "rmse", direction = .Lower, scale = .Absolute, floor = 1},
	{name = "rmse_src", direction = .Lower, scale = .Absolute, floor = 0.01},
	{name = "audio_db", direction = .Higher, scale = .Absolute, floor = 2},
	{name = "out_luma", direction = .None},
	{name = "ab_diff", direction = .None},
	{name = "allowance", direction = .None},
	{name = "file_bytes", direction = .None},
	{name = "bitrate_mbps", direction = .None},
	{name = "export_bytes", direction = .None},
	{name = "requests", direction = .None},
	{name = "restarts", direction = .None},
	{name = "seeks", direction = .None},
	{name = "reads", direction = .None},
	{name = "fallback_reads", direction = .None},
	{name = "expected_fps", direction = .None},
	{name = "expected_s", direction = .None},
	{name = "target_s", direction = .None},
	{name = "presented_s", direction = .None},
	{name = "video_s", direction = .None},
	{name = "playhead_s", direction = .None},
	{name = "active_clip", direction = .None},
	{name = "clips", direction = .None},
	{name = "sources", direction = .None},
	{name = "width", direction = .None},
	{name = "height", direction = .None},
	{name = "source_width", direction = .None},
	{name = "source_height", direction = .None},
	{name = "source_fps", direction = .None},
	{name = "out_width", direction = .None},
	{name = "out_height", direction = .None},
	{name = "steps", direction = .None},
	{name = "step_frames", direction = .None},
	{name = "backend_mf", direction = .None},
	{name = "backend_ffmpeg", direction = .None},
	{name = "proxy_ready", direction = .None},
	{name = "duration_s", direction = .None},
	{name = "audio_s", direction = .None},
	{name = "layers", direction = .None},
	{name = "dropped_layers", direction = .None},
	{name = "pads_audio", direction = .None},
	{name = "media_tracks", direction = .None},
	{name = "program_track", direction = .None},
	{name = "media_duration_s", direction = .None},
	{name = "audio", direction = .None},
	{name = "bytes", direction = .None},
	{name = "wav_bytes", direction = .None},
	{name = "samples", direction = .None},
	{name = "nonzero", direction = .None},
	{name = "keepalive", direction = .None},
	{name = "displays", direction = .None},
	{name = "windows", direction = .None},
	{name = "playback", direction = .None},
	{name = "capture", direction = .None},
	{name = "cycles", direction = .None},
	{name = "loaded", direction = .None},
	{name = "handles_start", direction = .None},
	{name = "handles_end", direction = .None},
	{name = "progress_peak", direction = .None},
	{name = "total_frames", direction = .None},
	{name = "last_pts", direction = .None},
	{name = "replay_frames", direction = .None},
	{name = "replay_seeks", direction = .None},
	{name = "base_frames", direction = .None},
	{name = "base_repeats", direction = .None},
	{name = "stall_frames", direction = .None},
	{name = "stall_repeats", direction = .None},
	{name = "stall_drops", direction = .None},
	{name = "stall_captured", direction = .None},
	{name = "count", direction = .None},
	{name = "speed", direction = .None},
	{name = "drag_steps", direction = .None},
}

metric_spec :: proc(name: string) -> (spec: Metric_Spec, found: bool) {
	for candidate in METRICS {
		if candidate.name == name {
			return candidate, true
		}
	}
	return {name = name, direction = .None, scale = .Percent}, false
}

direction_name :: proc(direction: Metric_Direction) -> string {
	switch direction {
	case .Lower:
		return "lower"
	case .Higher:
		return "higher"
	case .None:
		return "none"
	}
	return "none"
}

scale_name :: proc(scale: Metric_Scale) -> string {
	switch scale {
	case .Percent:
		return "percent"
	case .Tail:
		return "tail"
	case .Absolute:
		return "absolute"
	}
	return "percent"
}

metrics_text :: proc() -> string {
	builder := strings.builder_make(context.temp_allocator)
	strings.write_byte(&builder, '[')
	for spec, index in METRICS {
		if index > 0 {
			strings.write_byte(&builder, ',')
		}
		strings.write_string(&builder, "{\"name\":")
		harness.json_escape(&builder, spec.name)
		strings.write_string(&builder, ",\"direction\":")
		harness.json_escape(&builder, direction_name(spec.direction))
		strings.write_string(&builder, ",\"scale\":")
		harness.json_escape(&builder, scale_name(spec.scale))
		strings.write_string(&builder, ",\"tolerance_pct\":")
		fmt.sbprintf(&builder, "%g", spec.tolerance_pct)
		strings.write_string(&builder, ",\"floor\":")
		fmt.sbprintf(&builder, "%g", spec.floor)
		strings.write_string(&builder, ",\"absolute_value\":")
		strings.write_string(&builder, spec.absolute_value ? "true" : "false")
		strings.write_byte(&builder, '}')
	}
	strings.write_byte(&builder, ']')
	return strings.to_string(builder)
}
