package options

import "core:os"
import "core:strconv"
import "core:strings"

import "../model"

SUITE_PATH :: "src/options"

Options :: struct {
	ffmpeg:          string,
	ffprobe:         string,
	encoder:         string,
	proxy_encoder:   string,
	export_bpp:      f64,
	settings_path:   string,
	mf_adapter:      int,
	preview_width:   int,
	player_stage:    bool,
	cut_timing:      bool,
	diag:            bool,
	record_stall_ms: int,
	// Native NV12 decoder output for the scrub reader; on by default
	// (CAP_SCRUB_NV12=0 selects ARGB32). The player reader never reads it.
	scrub_nv12:          bool,
	playback:        model.Playback_Config,
}

ENV_NAMES := [?]string {
	"CAP_FFMPEG",
	"CAP_FFPROBE",
	"CAP_ENCODER",
	"CAP_PROXY_ENCODER",
	"CAP_EXPORT_BPP",
	"CAP_SETTINGS_PATH",
	"CAP_MF_ADAPTER",
	"CAP_PREVIEW_WIDTH",
	"CAP_PLAYER_STAGE",
	"CAP_CUT_TIMING",
	"CAP_DIAG",
	"CAP_RECORD_ENCODER_STALL_MS",
	"CAP_SCRUB_NV12",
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
	out.proxy_encoder = clone_value(values, "CAP_PROXY_ENCODER")
	out.settings_path = clone_value(values, "CAP_SETTINGS_PATH")
	out.export_bpp = number(values, "CAP_EXPORT_BPP", 0)
	out.mf_adapter = int_number(values, "CAP_MF_ADAPTER", -1)
	out.preview_width = int_number(values, "CAP_PREVIEW_WIDTH", 0)
	out.record_stall_ms = clamp(int_number(values, "CAP_RECORD_ENCODER_STALL_MS", 0), 0, 60_000)
	out.scrub_nv12 = !is_off(lookup(values, "CAP_SCRUB_NV12"))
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
	delete(opts.proxy_encoder)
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
