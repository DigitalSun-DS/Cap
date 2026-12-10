package main

import "core:fmt"
import "core:os"

import "harness"
import "headless"
import "recorder"
import "settings"
import "suite"
import "testargs"

encode_runner :: proc(args: ^testargs.Args) -> harness.Runner_Result {
	run_encode_test()
	return .Done
}

mic_runner :: proc(args: ^testargs.Args) -> harness.Runner_Result {
	_, capture_count := audio_device_infos(.Capture)
	if capture_count == 0 {
		harness.test_begin("mic", .Hardware)
		harness.test_skip("no microphone capture device is available")
		return .Done
	}
	run_mic_test()
	return .Done
}

mux_runner :: proc(args: ^testargs.Args) -> harness.Runner_Result {
	run_mux_test(args.open_path)
	return .Done
}

record_runner :: proc(args: ^testargs.Args) -> harness.Runner_Result {
	source := recorder.Source{kind = .Display, display_index = args.record_display}
	if args.has_record_area {
		source = recorder.source_from_area(
			{
				x = args.record_area[0],
				y = args.record_area[1],
				w = args.record_area[2],
				h = args.record_area[3],
			},
		)
	} else if args.record_window != "" {
		hwnd := find_window(args.record_window)
		if hwnd == nil {
			run_record_missing_window(args.record_window)
			return .Done
		}
		source = recorder.source_from_window(hwnd, !args.record_window_region)
	}
	run_record_test(
		{
			fps = args.record_fps,
			source = source,
			mic = args.record_mic,
			system_audio = args.record_system_audio,
			mic_device = settings.app_settings.mic_device,
			system_device = settings.app_settings.system_device,
			encoder_stall_ms = record_stall_ms,
		},
		args.record_seconds,
	)
	return .Done
}

decode_runner :: proc(args: ^testargs.Args) -> harness.Runner_Result {
	decode_test(args.open_path)
	return .Done
}

decode_compare_runner :: proc(args: ^testargs.Args) -> harness.Runner_Result {
	decode_compare_test(args.open_path)
	return .Done
}

composite_runner :: proc(args: ^testargs.Args) -> harness.Runner_Result {
	run_composite_test(args.open_project)
	return .Done
}

scrub_runner :: proc(args: ^testargs.Args) -> harness.Runner_Result {
	run_scrub_benchmark(
		args.open_path,
		args.bench_steps,
		args.bench_step_frames,
		bench_direction(args.bench_direction),
		args.bench_pace_ms,
	)
	return .Done
}

audio_runner :: proc(args: ^testargs.Args) -> harness.Runner_Result {
	_, playback_count := audio_device_infos(.Playback)
	if playback_count == 0 {
		harness.test_begin("audio", .Hardware)
		harness.test_skip("no playback device")
		return .Done
	}
	harness.test_begin("audio", .Hardware)
	ok, max_error_ms, buffered_s := preview_audio_test(args.open_path)
	preview_audio_shutdown()
	harness.test_metric("max_clock_error_ms", max_error_ms)
	harness.test_metric("buffered_s", buffered_s)
	_ = harness.test_require(ok, "the audio position did not pass 0.6 s")
	harness.test_end()
	return .Done
}

system_audio_runner :: proc(args: ^testargs.Args) -> harness.Runner_Result {
	_, playback_count := audio_device_infos(.Playback)
	if playback_count == 0 {
		harness.test_begin("system-audio", .Hardware)
		harness.test_skip("no playback device for WASAPI loopback")
		return .Done
	}
	harness.test_begin("system-audio", .Hardware)
	ok, samples, nonzero, keepalive := recorder.system_audio_test(settings.app_settings.system_device)
	harness.test_metric("samples", f64(samples))
	harness.test_metric("nonzero", f64(nonzero))
	harness.test_metric("keepalive", keepalive ? 1 : 0)
	_ = harness.test_require(ok, "system audio did not start")
	_ = harness.test_require(samples > 0, "no samples were captured")
	harness.test_end()
	return .Done
}

list_sources_runner :: proc(args: ^testargs.Args) -> harness.Runner_Result {
	harness.test_begin("list-sources", .Software)
	displays, windows := list_sources()
	harness.test_metric("displays", f64(displays))
	harness.test_metric("windows", f64(windows))
	_ = harness.test_require(displays > 0, "no displays were found")
	harness.test_end()
	return .Done
}

list_audio_devices_runner :: proc(args: ^testargs.Args) -> harness.Runner_Result {
	harness.test_begin("list-audio-devices", .Hardware)
	playback, capture := list_audio_devices()
	fmt.printf("playback: %d capture: %d\n", playback, capture)
	if playback == 0 {
		harness.test_skip("no audio device")
		return .Done
	}
	harness.test_metric("playback", f64(playback))
	harness.test_metric("capture", f64(capture))
	harness.test_end()
	return .Done
}

APP_RUNNERS := [?]harness.Runner_Entry {
	{"encode", encode_runner},
	{"mic", mic_runner},
	{"mux", mux_runner},
	{"record", record_runner},
	{"decode", decode_runner},
	{"decode-compare", decode_compare_runner},
	{"composite-pool", composite_runner},
	{"proxy-quality", proxy_quality_runner},
	{"proxy-quality-x264", proxy_quality_x264_runner},
	{"render-core", render_core_runner},
	{"export-gpu", export_gpu_runner},
	{"export-zoom", export_zoom_runner},
	{"export-parity", export_parity_runner},
	{"export-parity-transition", export_parity_runner},
	{"scrub", scrub_runner},
	{"scrub-capture", scrub_runner},
	{"audio", audio_runner},
	{"system-audio", system_audio_runner},
	{"list-sources", list_sources_runner},
	{"list-audio-devices", list_audio_devices_runner},
}

dispatch_test :: proc(args: ^testargs.Args) -> harness.Runner_Result {
	args.name = harness.runner_name(args.name)
	if ui_test_exists(args.name) {
		return .Open_Ui
	}
	for entry in headless.runners() {
		if entry.name == args.name {
			return entry.run(args)
		}
	}
	for entry in APP_RUNNERS {
		if entry.name == args.name {
			return entry.run(args)
		}
	}
	spec, known := harness.test_spec_by_name(args.name)
	switch {
	case known && spec.scope == .Package:
		fmt.eprintf("--test %s is a package suite; run: odin test %s\n", args.name, spec.package_path)
	case known:
		fmt.eprintf("--test %s: no in-process runner (needed: %s)\n", args.name, spec.needs)
	case:
		fmt.eprintf("--test %s: unknown test name\n", args.name)
	}
	os.exit(2)
}

validate_registry :: proc() -> bool {
	ok := harness.validate_registry(harness.test_specs(), headless.runners(), {.Headless})
	ui_names: [len(UI_RUNNERS)]string
	for entry, index in UI_RUNNERS {
		ui_names[index] = entry.name
	}
	if !harness.validate_registry(harness.test_specs(), APP_RUNNERS[:], {.App}, ui_names[:]) {
		ok = false
	}
	return ok
}

run_app_suite :: proc(args: ^testargs.Args, exe: string) -> bool {
	return suite.run({args = args, scopes = .App, exe = exe})
}
