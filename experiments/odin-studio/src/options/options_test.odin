#+feature dynamic-literals

package options

import "core:testing"

import "../mf/window"

@(test)
test_defaults_need_no_environment :: proc(t: ^testing.T) {
	opts := from_strings(nil)
	defer destroy(&opts)

	testing.expect(t, opts.ffmpeg == "", "no ffmpeg override by default")
	testing.expect(t, opts.export_bpp == 0, "no export bitrate by default")
	testing.expect(t, opts.mf_adapter == -1, "no adapter override by default")
	testing.expect(t, opts.preview_width == 0, "no preview width cap by default")
	testing.expect(t, opts.player_stage, "staged cuts stay enabled by default")
	testing.expect(t, !opts.cut_timing, "cut diagnostics stay off by default")
	testing.expect(t, !opts.diag, "stage diagnostics stay off by default")
	testing.expect(t, opts.playback.snap_seconds == 0.150, "the playback defaults come from the model")
	testing.expect(t, opts.playback.lead_seconds == 0.012, "the lead default comes from the model")
	testing.expect(t, opts.scrub_window_frames == 0, "the scrub frame cap defaults to auto")
	testing.expect(t, opts.scrub_window_bytes == window.DEFAULT_BYTES, "the scrub byte cap has a default")
	testing.expect(t, opts.scrub_copy_batch == COPY_BATCH_DEFAULT, "the copy batch uses the compiled default")
	testing.expect(t, opts.scrub_nv12, "native NV12 scrub output defaults on")
	testing.expect(t, opts.scrub_lookback_frames == 0, "the lookback budget defaults to off")
	testing.expect(t, opts.scrub_lookback_idle == 1, "the lookback idle threshold defaults to one")
}

@(test)
test_values_override_the_defaults :: proc(t: ^testing.T) {
	values := map[string]string {
		"CAP_FFMPEG"                  = "C:/tools/ffmpeg.exe",
		"CAP_ENCODER"                 = "nvenc",
		"CAP_EXPORT_BPP"              = "0.12",
		"CAP_MF_ADAPTER"              = "1",
		"CAP_RETAIN_GPU_TIMING"       = "1",
		"CAP_PREVIEW_WIDTH"           = "960",
		"CAP_PLAYER_STAGE"            = "0",
		"CAP_CUT_TIMING"              = "1",
		"CAP_DIAG"                    = "1",
		"CAP_RECORD_ENCODER_STALL_MS" = "1000",
		"CAP_SCRUB_WINDOW_FRAMES"     = "64",
		"CAP_SCRUB_WINDOW_BYTES"      = "134217728",
		"CAP_SCRUB_COPY_BATCH"        = "4",
		"CAP_SCRUB_LOOKBACK_FRAMES"    = "4",
		"CAP_PLAYER_SNAP_MS"          = "250",
		"CAP_PLAYER_STALE_FRAMES"     = "4",
	}
	defer delete(values)

	opts := from_strings(values)
	defer destroy(&opts)

	testing.expectf(t, opts.ffmpeg == "C:/tools/ffmpeg.exe", "ffmpeg path: %s", opts.ffmpeg)
	testing.expect(t, opts.encoder == "nvenc", "encoder override")
	testing.expect(t, abs(opts.export_bpp - 0.12) < 1e-9, "export bpp")
	testing.expect(t, opts.mf_adapter == 1, "adapter index")
	testing.expect(t, opts.retain_gpu_timing, "retention GPU timing can be enabled")
	testing.expect(t, opts.preview_width == 960, "preview width")
	testing.expect(t, !opts.player_stage, "staged cuts can be disabled")
	testing.expect(t, opts.cut_timing, "cut diagnostics can be enabled")
	testing.expect(t, opts.diag, "stage diagnostics can be enabled")
	testing.expect(t, opts.record_stall_ms == 1000, "record stall hook")
	testing.expect(t, opts.scrub_window_frames == 64, "the scrub frame cap is configurable")
	testing.expect(t, opts.scrub_window_bytes == 134217728, "the scrub byte cap is configurable")
	testing.expect(t, opts.scrub_copy_batch == 4, "the copy batch is configurable")
	testing.expect(t, opts.scrub_lookback_frames == 4, "the lookback budget is configurable")
	testing.expect(t, abs(opts.playback.snap_seconds - 0.250) < 1e-9, "snap milliseconds become seconds")
	testing.expect(t, opts.playback.stale_frames == 4, "frame-count overrides are not scaled")
}

@(test)
test_invalid_values_fall_back :: proc(t: ^testing.T) {
	values := map[string]string {
		"CAP_EXPORT_BPP"              = "abc",
		"CAP_MF_ADAPTER"              = "-2",
		"CAP_PREVIEW_WIDTH"           = "0",
		"CAP_RECORD_ENCODER_STALL_MS" = "999999",
		"CAP_SCRUB_WINDOW_FRAMES"     = "0",
		"CAP_SCRUB_WINDOW_BYTES"      = "-1",
		"CAP_SCRUB_LOOKBACK_FRAMES"   = "abc",
		"CAP_PLAYER_SNAP_MS"          = "-5",
	}
	defer delete(values)

	opts := from_strings(values)
	defer destroy(&opts)

	testing.expect(t, opts.export_bpp == 0, "a non-number keeps the default")
	testing.expect(t, opts.mf_adapter == -1, "a negative adapter keeps the default")
	testing.expect(t, opts.preview_width == 0, "a zero width keeps the default")
	testing.expect(t, opts.record_stall_ms == 60_000, "the stall hook is clamped")
	testing.expect(t, opts.scrub_window_frames == 0, "a zero frame cap stays auto")
	testing.expect(t, opts.scrub_window_bytes == window.DEFAULT_BYTES, "a negative byte cap keeps the default")
	testing.expect(t, opts.scrub_lookback_frames == 0, "a non-number lookback keeps the off default")
	testing.expect(t, opts.playback.snap_seconds == 0.150, "a negative interval keeps the default")
}

@(test)
test_copy_batch_passes_the_tuning_value_through :: proc(t: ^testing.T) {
	values := map[string]string{"CAP_SCRUB_COPY_BATCH" = "6"}
	defer delete(values)
	opts := from_strings(values)
	testing.expect_value(t, opts.scrub_copy_batch, 6)
	empty_values: map[string]string
	empty := from_strings(empty_values)
	testing.expect_value(t, empty.scrub_copy_batch, COPY_BATCH_DEFAULT)
}

@(test)
test_scrub_nv12_defaults_on_and_zero_disables :: proc(t: ^testing.T) {
	values := map[string]string{"CAP_SCRUB_NV12" = "1"}
	defer delete(values)
	opts := from_strings(values)
	testing.expect(t, opts.scrub_nv12, "CAP_SCRUB_NV12=1 enables native NV12 scrub output")
	empty_values: map[string]string
	empty := from_strings(empty_values)
	testing.expect(t, empty.scrub_nv12, "an absent CAP_SCRUB_NV12 defaults on")
	zero_values := map[string]string{"CAP_SCRUB_NV12" = "0"}
	defer delete(zero_values)
	zero := from_strings(zero_values)
	testing.expect(t, !zero.scrub_nv12, "CAP_SCRUB_NV12=0 stays off")
}

@(test)
test_lookback_defaults_off_and_zero_disables :: proc(t: ^testing.T) {
	values := map[string]string{"CAP_SCRUB_LOOKBACK_FRAMES" = "0"}
	defer delete(values)
	opts := from_strings(values)
	testing.expect_value(t, opts.scrub_lookback_frames, 0)
	empty_values: map[string]string
	empty := from_strings(empty_values)
	testing.expect_value(t, empty.scrub_lookback_frames, 0)
}

@(test)
test_lookback_idle_is_clamped :: proc(t: ^testing.T) {
	cases := map[string]int {
		"0"   = 0,
		"4"   = 4,
		"32"  = 32,
		"999" = 32,
		"abc" = 1,
		"-3"  = 1,
	}
	defer delete(cases)
	for value, expected in cases {
		values := map[string]string{"CAP_SCRUB_LOOKBACK_IDLE" = value}
		opts := from_strings(values)
		testing.expectf(t, opts.scrub_lookback_idle == expected, "%q: got %d, want %d", value, opts.scrub_lookback_idle, expected)
		destroy(&opts)
		delete(values)
	}
}

@(test)
test_destroy_releases_owned_strings :: proc(t: ^testing.T) {
	values := map[string]string {
		"CAP_FFMPEG"        = "a",
		"CAP_FFPROBE"       = "b",
		"CAP_ENCODER"       = "c",
		"CAP_SETTINGS_PATH" = "d",
	}
	defer delete(values)

	opts := from_strings(values)
	destroy(&opts)

	testing.expect(t, opts.ffmpeg == "", "destroy clears the struct")
	testing.expect(t, opts.ffprobe == "", "destroy clears every owned string")
	testing.expect(t, opts.encoder == "", "destroy clears every owned string")
	testing.expect(t, opts.settings_path == "", "destroy clears every owned string")
}
