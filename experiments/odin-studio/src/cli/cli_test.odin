package cli

import "core:testing"

import "../export"
import "../testargs"

parse_args :: proc(args: ..string) -> Result {
	argv := make([]string, len(args) + 1, context.temp_allocator)
	argv[0] = "cap-studio.exe"
	for arg, index in args {
		argv[index + 1] = arg
	}
	return parse(argv)
}

@(test)
test_defaults_are_the_ui :: proc(t: ^testing.T) {
	result := parse_args()
	testing.expect(t, result.command == .Ui, "no arguments opens the UI")
	testing.expect(t, result.args.player_seconds == 60, "the player default is the acceptance length")
	testing.expect(t, result.args.av_sync_seconds == 12, "the sync default is the acceptance length")
	testing.expect(t, result.args.record_seconds == 1, "the record default is one second")
	testing.expect(t, result.args.record_mic, "the microphone is on by default")
	testing.expect(t, result.args.record_fps == 30, "the record default is 30 fps")
}

@(test)
test_spec_flag_selects_the_registered_case :: proc(t: ^testing.T) {
	result := parse_args("--decode-compare", "--open", "clip.mp4")
	testing.expect(t, result.command == .Run_Test, "a spec flag runs a case")
	testing.expect(t, result.args.name == "decode-compare", "the registry name is used")
	testing.expect(t, result.args.open_path == "clip.mp4", "the open path is parsed")
}

@(test)
test_test_flag_wins_over_the_ui :: proc(t: ^testing.T) {
	result := parse_args("--test", "export", "--open-project", "cut.capodin.json")
	testing.expect(t, result.args.name == "export", "the explicit test name is used")
	testing.expect(t, result.args.open_project == "cut.capodin.json", "the project path is parsed")
}

@(test)
test_gates_are_collected_in_order :: proc(t: ^testing.T) {
	result := parse_args("--test", "scrub", "--gate", "drag_p95_ms=26", "--gate", "frames>=7")
	testing.expect(t, result.args.gate_count == 2, "both gates are collected")
	testing.expect(t, result.args.gates[0] == "drag_p95_ms=26", "the first gate survives")
	testing.expect(t, result.args.gates[1] == "frames>=7", "the second gate survives")
}

@(test)
test_perf_flag_enables_the_acceptance_bar :: proc(t: ^testing.T) {
	result := parse_args("--test", "player", "--perf")
	testing.expect(t, result.args.perf, "the performance bar is opt-in")
}

@(test)
test_listing_wins_over_a_case_flag :: proc(t: ^testing.T) {
	result := parse_args("--decode-test", "--list-tests", "--json")
	testing.expect(t, result.command == .List_Tests, "listing wins")
	testing.expect(t, result.json, "json output is parsed")
}

@(test)
test_device_setters_are_distinct_commands :: proc(t: ^testing.T) {
	output := parse_args("--audio-output", "Speakers")
	testing.expect(t, output.command == .Set_Output, "the output setter")
	testing.expect(t, output.setting == "Speakers", "the device name is parsed")

	mic := parse_args("--mic-device", "Microphone")
	testing.expect(t, mic.command == .Set_Mic, "the mic setter")

	system := parse_args("--system-device", "Loopback")
	testing.expect(t, system.command == .Set_System, "the system setter")
}

@(test)
test_export_child_flag_takes_a_project_and_output :: proc(t: ^testing.T) {
	result := parse_args(export.CHILD_FLAG, "clip.capodin.json", "clip.mp4")
	testing.expect(t, result.command == .Export_Child, "the child flag selects the export child")
	testing.expect(t, result.export_project == "clip.capodin.json", "the project path is parsed")
	testing.expect(t, result.export_output == "clip.mp4", "the output path is parsed")
	testing.expect(t, result.unknown == "", "the child arguments are not unknown flags")

	missing := parse_args(export.CHILD_FLAG, "clip.capodin.json")
	testing.expect(t, missing.command != .Export_Child, "a missing output does not select the child")
	testing.expect_value(t, missing.unknown, export.CHILD_FLAG)
}

@(test)
test_export_child_output_flags :: proc(t: ^testing.T) {
	result := parse_args(
		export.CHILD_FLAG,
		"clip.capodin.json",
		"clip.mp4",
		export.WIDTH_FLAG,
		"1920",
		export.HEIGHT_FLAG,
		"1080",
		export.FPS_FLAG,
		"30000",
		export.FPS_D_FLAG,
		"1001",
		export.BPP_FLAG,
		"0.12",
	)
	testing.expect_value(t, result.args.export_width, u32(1920))
	testing.expect_value(t, result.args.export_height, u32(1080))
	testing.expect_value(t, result.args.export_fps, u32(30000))
	testing.expect_value(t, result.args.export_fps_d, u32(1001))
	testing.expect(t, abs(result.args.export_bpp - 0.12) < 1e-9, "the bpp value is parsed")
	testing.expect_value(t, result.unknown, "")

	integer := parse_args(export.CHILD_FLAG, "clip.capodin.json", "clip.mp4", export.FPS_FLAG, "60")
	testing.expect_value(t, integer.args.export_fps_d, u32(1))

	missing := parse_args(export.CHILD_FLAG, "clip.capodin.json", "clip.mp4", export.WIDTH_FLAG)
	testing.expect_value(t, missing.args.export_width, u32(0))
	testing.expect_value(t, missing.unknown, "")

	huge := parse_args(
		export.CHILD_FLAG,
		"clip.capodin.json",
		"clip.mp4",
		export.WIDTH_FLAG,
		"4294967295",
		export.HEIGHT_FLAG,
		"999999",
	)
	testing.expect_value(t, huge.args.export_width, u32(16384))
	testing.expect_value(t, huge.args.export_height, u32(16384))

	bad := parse_args(export.CHILD_FLAG, "clip.capodin.json", "clip.mp4", export.FPS_FLAG, "nope")
	testing.expect_value(t, bad.args.export_fps, u32(0))
	testing.expect_value(t, bad.args.export_fps_d, u32(0))
}

@(test)
test_render_frame_flag_takes_a_project_output_and_time :: proc(t: ^testing.T) {
	result := parse_args(export.FRAME_FLAG, "clip.capodin.json", "frame.png", "1.500")
	testing.expect(t, result.command == .Render_Frame, "the frame flag selects the still render")
	testing.expect_value(t, result.render_project, "clip.capodin.json")
	testing.expect_value(t, result.render_output, "frame.png")
	testing.expect(t, abs(result.render_time - 1.5) < 1e-9, "the output time is parsed")
	testing.expect_value(t, result.unknown, "")

	missing := parse_args(export.FRAME_FLAG, "clip.capodin.json", "frame.png")
	testing.expect(t, missing.command != .Render_Frame, "a missing time does not select the still render")
	testing.expect_value(t, missing.unknown, export.FRAME_FLAG)

	bad_time := parse_args(export.FRAME_FLAG, "clip.capodin.json", "frame.png", "nope")
	testing.expect(t, bad_time.command != .Render_Frame, "a non-numeric time does not select the still render")
	testing.expect_value(t, bad_time.unknown, export.FRAME_FLAG)

	direct := parse_args(export.FRAME_FLAG, "clip.capodin.json", "frame.png", "1.5")
	testing.expect(t, !direct.child_pipe, "a direct invocation has no parent pipe")
	piped := parse_args(export.FRAME_FLAG, "clip.capodin.json", "frame.png", "1.5", export.CHILD_PIPE_FLAG)
	testing.expect(t, piped.command == .Render_Frame && piped.child_pipe, "the child flag keeps the frame mode and marks the pipe")
	testing.expect_value(t, piped.unknown, "")
}

@(test)
test_known_flags_stay_clean :: proc(t: ^testing.T) {
	result := parse_args("--decode-compare", "--open", "clip.mp4", "--json")
	testing.expect(t, result.unknown == "", "known flags do not report an unknown argument")
}

@(test)
test_unknown_long_flag_is_reported :: proc(t: ^testing.T) {
	result := parse_args("--open-projct", "clip.capodin.json")
	testing.expect(t, result.unknown == "--open-projct", "the typo is reported")
}

@(test)
test_unknown_flag_after_a_gate_is_reported :: proc(t: ^testing.T) {
	result := parse_args("--test", "export", "--gate", "x=1", "--bogus")
	testing.expect(t, result.args.gate_count == 1, "parsing continues after the gate")
	testing.expect(t, result.unknown == "--bogus", "the later unknown flag is reported")
}

@(test)
test_bench_direction_reports_the_invalid_value :: proc(t: ^testing.T) {
	bad := parse_args("--bench-direction", "sideways")
	testing.expect_value(t, bad.unknown, "sideways")
	missing := parse_args("--bench-direction")
	testing.expect_value(t, missing.unknown, "--bench-direction")
	good := parse_args("--bench-direction", "backward")
	testing.expect_value(t, good.unknown, "")
	testing.expect_value(t, good.args.bench_direction, testargs.Bench_Direction.Backward)
}

@(test)
test_bench_pace_parses_and_rejects_negatives :: proc(t: ^testing.T) {
	parsed := parse_args("--bench-pace-ms", "8")
	testing.expect(t, abs(parsed.args.bench_pace_ms - 8) < 1e-9, "the pace is parsed")
	testing.expect_value(t, parsed.unknown, "")
	negative := parse_args("--bench-pace-ms", "-1")
	testing.expect_value(t, negative.args.bench_pace_ms, f64(0))
	missing := parse_args("--bench-pace-ms")
	testing.expect_value(t, missing.args.bench_pace_ms, f64(0))
}

@(test)
test_test_flag_stays_clean :: proc(t: ^testing.T) {
	result := parse_args("--test", "export")
	testing.expect(t, result.unknown == "", "--test is a known flag")
}

@(test)
test_positional_arguments_are_not_unknown_flags :: proc(t: ^testing.T) {
	result := parse_args("clip.mp4")
	testing.expect(t, result.unknown == "", "a bare positional argument is left alone")
}

@(test)
test_record_sources_and_limits :: proc(t: ^testing.T) {
	area := parse_args("--record-test", "--record-area", "10", "20", "30", "40", "--record-seconds", "3")
	testing.expect(t, area.args.has_record_area, "the area is present")
	testing.expect(t, area.args.record_area == [4]int{10, 20, 30, 40}, "the area is parsed")
	testing.expect(t, area.args.record_seconds == 3, "the duration is parsed")

	window := parse_args("--record-test", "--record-window-region", "Notepad")
	testing.expect(t, window.args.record_window == "Notepad", "the window title is parsed")
	testing.expect(t, window.args.record_window_region, "the region mode is parsed")

	clamped := parse_args("--record-test", "--record-fps", "1000", "--record-seconds", "0")
	testing.expect(t, clamped.args.record_fps == 120, "the frame rate is clamped")
	testing.expect(t, clamped.args.record_seconds == 1, "the duration has a floor")
}
