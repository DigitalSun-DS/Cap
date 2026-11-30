package harness

import "core:fmt"
import "core:strings"

import "../testargs"

Thresholds :: struct {
	mf_drag_p95_ms:                 f64,
	ffmpeg_drag_p95_ms:             f64,
	player_max_drops:               f64,
	player_interval_p99_ms:         f64,
	player_lag_p95_ms:              f64,
	player_seek_tolerance_seconds:  f64,
	av_sync_audio_limit_ms:         f64,
	av_sync_video_limit_ms:         f64,
	scrub_seek_gate_ms:             f64,
	export_max_wall_seconds:        f64,
	bench_steps:                    int,
	bench_steps_perf:               int,
	bench_step_frames:              int,
	smoke_timeout_seconds:          f64,
	decode_timeout_seconds:         f64,
	decode_compare_timeout_seconds: f64,
	scrub_timeout_seconds:          f64,
	player_timeout_base_seconds:    f64,
	av_sync_timeout_base_seconds:   f64,
	player_seek_timeout_seconds:    f64,
	export_timeout_seconds:         f64,
}

DEFAULT_THRESHOLDS :: Thresholds {
	mf_drag_p95_ms                 = 26.0,
	ffmpeg_drag_p95_ms             = 50.0,
	player_max_drops               = 0,
	player_interval_p99_ms         = 33.0,
	player_lag_p95_ms              = 33.0,
	player_seek_tolerance_seconds  = 0.1,
	av_sync_audio_limit_ms         = 50.0,
	av_sync_video_limit_ms         = 50.0,
	scrub_seek_gate_ms             = 0.0,
	export_max_wall_seconds        = 30.0,
	bench_steps                    = 30,
	bench_steps_perf               = 60,
	bench_step_frames              = 4,
	smoke_timeout_seconds          = 60,
	decode_timeout_seconds         = 120,
	decode_compare_timeout_seconds = 180,
	scrub_timeout_seconds          = 300,
	player_timeout_base_seconds    = 90,
	av_sync_timeout_base_seconds   = 90,
	player_seek_timeout_seconds    = 90,
	export_timeout_seconds         = 300,
}

threshold_value :: proc(key: string, args: ^testargs.Args) -> (value: f64, ok: bool) {
	defaults := testargs.defaults()
	values := args
	if values == nil {
		values = &defaults
	}
	switch key {
	case "MfDragP95Ms":
		return DEFAULT_THRESHOLDS.mf_drag_p95_ms, true
	case "FfmpegDragP95Ms":
		return DEFAULT_THRESHOLDS.ffmpeg_drag_p95_ms, true
	case "PlayerMaxDrops":
		return DEFAULT_THRESHOLDS.player_max_drops, true
	case "PlayerIntervalP99Ms":
		return DEFAULT_THRESHOLDS.player_interval_p99_ms, true
	case "PlayerLagP95Ms":
		return DEFAULT_THRESHOLDS.player_lag_p95_ms, true
	case "PlayerSeekDeltaMs":
		return DEFAULT_THRESHOLDS.player_seek_tolerance_seconds * 1000, true
	case "AvSyncAudioLimitMs":
		return DEFAULT_THRESHOLDS.av_sync_audio_limit_ms, true
	case "AvSyncVideoLimitMs":
		return DEFAULT_THRESHOLDS.av_sync_video_limit_ms, true
	case "ScrubSeekGateMs":
		return DEFAULT_THRESHOLDS.scrub_seek_gate_ms, true
	case "ExportMaxWallSeconds":
		return DEFAULT_THRESHOLDS.export_max_wall_seconds, true
	case "BenchSteps":
		return f64(DEFAULT_THRESHOLDS.bench_steps), true
	case "BenchStepsPerf":
		return f64(DEFAULT_THRESHOLDS.bench_steps_perf), true
	case "BenchStepFrames":
		return f64(DEFAULT_THRESHOLDS.bench_step_frames), true
	case "PlayerSeconds":
		return values.player_seconds, true
	case "AvSyncSeconds":
		return values.av_sync_seconds, true
	case "PlayerTimeoutSeconds":
		return DEFAULT_THRESHOLDS.player_timeout_base_seconds + values.player_seconds, true
	case "AvSyncTimeoutSeconds":
		return DEFAULT_THRESHOLDS.av_sync_timeout_base_seconds + values.av_sync_seconds, true
	case "SmokeTimeoutSeconds":
		return DEFAULT_THRESHOLDS.smoke_timeout_seconds, true
	case "DecodeTimeoutSeconds":
		return DEFAULT_THRESHOLDS.decode_timeout_seconds, true
	case "DecodeCompareTimeoutSeconds":
		return DEFAULT_THRESHOLDS.decode_compare_timeout_seconds, true
	case "ScrubTimeoutSeconds":
		return DEFAULT_THRESHOLDS.scrub_timeout_seconds, true
	case "PlayerSeekTimeoutSeconds":
		return DEFAULT_THRESHOLDS.player_seek_timeout_seconds, true
	case "ExportTimeoutSeconds":
		return DEFAULT_THRESHOLDS.export_timeout_seconds, true
	}
	return 0, false
}

expand_list_text :: proc(text: string, args: ^testargs.Args) -> (expanded: string, ok: bool) {
	if text == "" {
		return "", true
	}
	builder := strings.builder_make(context.temp_allocator)
	defer strings.builder_destroy(&builder)

	rest := text
	for {
		open := strings.index_byte(rest, '{')
		if open < 0 {
			strings.write_string(&builder, rest)
			break
		}
		strings.write_string(&builder, rest[:open])
		close := strings.index_byte(rest[open:], '}')
		if close < 0 {
			return "", false
		}
		key := rest[open + 1:open + close]
		value, found := threshold_value(key, args)
		if !found {
			return "", false
		}
		fmt.sbprintf(&builder, "%g", value)
		rest = rest[open + close + 1:]
	}
	return strings.clone(strings.to_string(builder), context.temp_allocator), true
}

expand_gate_list :: proc(spec: string, args: ^testargs.Args) -> (gates: []Gate, ok: bool) {
	expanded, expanded_ok := expand_list_text(spec, args)
	if !expanded_ok {
		return nil, false
	}
	result := make([dynamic]Gate, 0, 8, context.temp_allocator)
	rest := expanded
	for len(rest) > 0 {
		split := strings.index_byte(rest, ';')
		item := rest
		if split >= 0 {
			item = rest[:split]
			rest = rest[split + 1:]
		} else {
			rest = ""
		}
		item = strings.trim_space(item)
		if item == "" {
			continue
		}
		optional := strings.has_prefix(item, "?")
		if optional {
			item = item[1:]
		}
		gate, parsed := parse_gate(item)
		if !parsed {
			return nil, false
		}
		if optional && ((gate.has_max && gate.max <= 0) || (gate.has_min && gate.min <= 0)) {
			continue
		}
		append(&result, gate)
	}
	return result[:], true
}
