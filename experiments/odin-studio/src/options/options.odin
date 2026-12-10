package options

import "core:os"
import "core:strconv"
import "core:strings"

import "../mf/window"
import "../model"

SUITE_PATH :: "src/options"

// One batched immediate-context turn records at most this many retention
// copies; `mf.configure_copy_batch` owns the clamp, so the parsed value is
// passed through unchanged.
//
// Default 1 disables batching: a batch spanning reads lost the device under a
// rapid bidirectional drag at K>=6 (GTX 1050 Ti), and measured slower than the
// synchronous path (`scrub-capture` p95 186 ms vs 92 ms, max 362 ms vs
// 179 ms). CAP_SCRUB_COPY_BATCH re-enables it for experiments.
COPY_BATCH_DEFAULT :: 1

Options :: struct {
	ffmpeg:          string,
	ffprobe:         string,
	encoder:         string,
	export_bpp:      f64,
	settings_path:   string,
	mf_adapter:      int,
	// Diagnostic GPU timing of the scrub retention copies; off in product runs.
	retain_gpu_timing: bool,
	preview_width:   int,
	player_stage:    bool,
	cut_timing:      bool,
	diag:            bool,
	record_stall_ms: int,
	// Backward-scrub retention caps, enforced by both frame and byte count.
	scrub_window_frames: int,
	scrub_window_bytes:  int,
	// Retention copies recorded per immediate-context turn. 1 disables batching;
	// the measured tuning range is 4-8.
	scrub_copy_batch:    int,
	// Native NV12 decoder output for the scrub reader; on by default
	// (CAP_SCRUB_NV12=0 selects ARGB32). The player reader never reads it.
	scrub_nv12:          bool,
	// Backward lookback prefetch budget; 0 (the default) disables it. The
	// measured A/B was negative, so it is an experiment knob, not a default.
	scrub_lookback_frames: int,
	// Consecutive idle opportunities before the lookback starts.
	scrub_lookback_idle:   int,
	playback:        model.Playback_Config,
}

ENV_NAMES := [?]string {
	"CAP_FFMPEG",
	"CAP_FFPROBE",
	"CAP_ENCODER",
	"CAP_EXPORT_BPP",
	"CAP_SETTINGS_PATH",
	"CAP_MF_ADAPTER",
	"CAP_RETAIN_GPU_TIMING",
	"CAP_PREVIEW_WIDTH",
	"CAP_PLAYER_STAGE",
	"CAP_CUT_TIMING",
	"CAP_DIAG",
	"CAP_RECORD_ENCODER_STALL_MS",
	"CAP_SCRUB_WINDOW_FRAMES",
	"CAP_SCRUB_WINDOW_BYTES",
	"CAP_SCRUB_COPY_BATCH",
	"CAP_SCRUB_NV12",
	"CAP_SCRUB_LOOKBACK_FRAMES",
	"CAP_SCRUB_LOOKBACK_IDLE",
	"CAP_PLAYER_LEAD_MS",
	"CAP_PLAYER_STALE_FRAMES",
	"CAP_PLAYER_SNAP_MS",
	"CAP_PLAYER_CORRECTION",
	"CAP_PLAYER_LATE_MS",
	"CAP_PLAYER_REWIND_MS",
	"CAP_PLAYER_START_BACKOFF_MS",
}

defaults :: proc() -> Options {
	return {
		mf_adapter = -1,
		player_stage = true,
		playback = model.DEFAULT_PLAYBACK_CONFIG,
	}
}

from_env :: proc() -> Options {
	values: map[string]string
	defer {
		for _, value in values {
			delete(value)
		}
		delete(values)
	}
	for name in ENV_NAMES {
		if value := os.get_env(name); value != "" {
			values[name] = value
		}
	}
	return from_strings(values)
}

from_strings :: proc(values: map[string]string) -> Options {
	out := defaults()
	out.ffmpeg = clone_value(values, "CAP_FFMPEG")
	out.ffprobe = clone_value(values, "CAP_FFPROBE")
	out.encoder = clone_value(values, "CAP_ENCODER")
	out.settings_path = clone_value(values, "CAP_SETTINGS_PATH")
	out.export_bpp = number(values, "CAP_EXPORT_BPP", 0)
	out.mf_adapter = int_number(values, "CAP_MF_ADAPTER", -1)
	out.retain_gpu_timing = is_on(lookup(values, "CAP_RETAIN_GPU_TIMING"))
	out.preview_width = int_number(values, "CAP_PREVIEW_WIDTH", 0)
	out.record_stall_ms = clamp(int_number(values, "CAP_RECORD_ENCODER_STALL_MS", 0), 0, 60_000)
	// A zero cap is not a disabled window: frames = 0 means auto (sized from the
	// real frame and the keyframe index), and bytes falls back to the default.
	out.scrub_window_frames = clamp(int_number(values, "CAP_SCRUB_WINDOW_FRAMES", 0), 0, 1 << 20)
	out.scrub_window_bytes = int_number(values, "CAP_SCRUB_WINDOW_BYTES", window.DEFAULT_BYTES)
	if out.scrub_window_bytes <= 0 {
		out.scrub_window_bytes = window.DEFAULT_BYTES
	}
	out.scrub_copy_batch = int_number(values, "CAP_SCRUB_COPY_BATCH", COPY_BATCH_DEFAULT)
	out.scrub_nv12 = !is_off(lookup(values, "CAP_SCRUB_NV12"))
	out.scrub_lookback_frames = int_number(values, "CAP_SCRUB_LOOKBACK_FRAMES", 0)
	out.scrub_lookback_idle = clamp(int_number(values, "CAP_SCRUB_LOOKBACK_IDLE", 1), 0, 32)
	out.player_stage = !is_off(lookup(values, "CAP_PLAYER_STAGE"))
	out.cut_timing = is_on(lookup(values, "CAP_CUT_TIMING"))
	out.diag = is_on(lookup(values, "CAP_DIAG"))
	out.playback.lead_seconds = seconds_from_ms(values, "CAP_PLAYER_LEAD_MS", out.playback.lead_seconds)
	out.playback.stale_frames = number(values, "CAP_PLAYER_STALE_FRAMES", out.playback.stale_frames)
	out.playback.snap_seconds = seconds_from_ms(values, "CAP_PLAYER_SNAP_MS", out.playback.snap_seconds)
	out.playback.correction = number(values, "CAP_PLAYER_CORRECTION", out.playback.correction)
	out.playback.late_seconds = seconds_from_ms(values, "CAP_PLAYER_LATE_MS", out.playback.late_seconds)
	out.playback.rewind_seconds = seconds_from_ms(values, "CAP_PLAYER_REWIND_MS", out.playback.rewind_seconds)
	out.playback.start_backoff = seconds_from_ms(values, "CAP_PLAYER_START_BACKOFF_MS", out.playback.start_backoff)
	return out
}

destroy :: proc(opts: ^Options) {
	delete(opts.ffmpeg)
	delete(opts.ffprobe)
	delete(opts.encoder)
	delete(opts.settings_path)
	opts^ = {}
}

lookup :: proc(values: map[string]string, name: string) -> string {
	value, ok := values[name]
	if !ok {
		return ""
	}
	return value
}

clone_value :: proc(values: map[string]string, name: string) -> string {
	value := lookup(values, name)
	if value == "" {
		return ""
	}
	return strings.clone(value)
}

number :: proc(values: map[string]string, name: string, fallback: f64) -> f64 {
	text := lookup(values, name)
	if text == "" {
		return fallback
	}
	parsed, ok := strconv.parse_f64(text)
	if !ok || parsed < 0 {
		return fallback
	}
	return parsed
}

int_number :: proc(values: map[string]string, name: string, fallback: int) -> int {
	text := lookup(values, name)
	if text == "" {
		return fallback
	}
	parsed, ok := strconv.parse_int(text)
	if !ok || parsed < 0 {
		return fallback
	}
	return parsed
}

seconds_from_ms :: proc(values: map[string]string, name: string, fallback: f64) -> f64 {
	return number(values, name, fallback * 1000) / 1000
}

is_on :: proc(text: string) -> bool {
	return text != "" && text != "0"
}

is_off :: proc(text: string) -> bool {
	return text == "0"
}
