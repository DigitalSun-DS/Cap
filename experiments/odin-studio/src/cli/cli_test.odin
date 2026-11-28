package cli

import "core:testing"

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
	testing.expect(t, result.args.player_seconds == 10, "the player default is ten seconds")
	testing.expect(t, result.args.av_sync_seconds == 6, "the sync default is six seconds")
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
