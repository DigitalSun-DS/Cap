package cli

import "core:strconv"

import "../export"
import "../harness"
import "../testargs"

SUITE_PATH :: "src/cli"

// D3D11's maximum 2D texture dimension; a larger override is a hostile value,
// not a request.
MAX_EXPORT_DIMENSION :: u32(16384)

Command :: enum u8 {
	Ui,
	List_Tests,
	Run_Test,
	Run_Suite,
	Select_Area,
	Set_Output,
	Set_Mic,
	Set_System,
	Export_Child,
	Render_Frame,
}

Result :: struct {
	command:        Command,
	json:           bool,
	setting:        string,
	unknown:        string,
	export_project: string,
	export_output:  string,
	render_project: string,
	render_output:  string,
	render_time:    f64,
	child_pipe:     bool,
	args:           testargs.Args,
}

parse :: proc(argv: []string) -> Result {
	result := Result {
		command = .Ui,
		args = testargs.defaults(),
	}

	for index := 1; index < len(argv); index += 1 {
		arg := argv[index]
		switch arg {
		case "--area-test":
			result.command = .Select_Area
		case "--list-tests":
			if result.command != .Select_Area {
				result.command = .List_Tests
			}
		case "--json":
			result.json = true
		case "--perf":
			result.args.perf = true
		case "--all-tiers":
			result.args.list_all = true
		case "--open":
			if index + 1 < len(argv) {
				index += 1
				result.args.open_path = argv[index]
			}
		case "--open-project":
			if index + 1 < len(argv) {
				index += 1
				result.args.open_project = argv[index]
			}
		case "--run-suite":
			result.command = .Run_Suite
		case "--suite-tier":
			if index + 1 < len(argv) {
				index += 1
				result.args.suite_tier = clamp(int_value(argv[index], 2), 0, 2)
			}
		case "--only":
			if index + 1 < len(argv) {
				index += 1
				result.args.only = argv[index]
			}
		case "--fixture":
			if index + 1 < len(argv) {
				index += 1
				result.args.fixture = argv[index]
			}
		case "--skip-benchmarks":
			result.args.skip_benchmarks = true
		case "--desktop-locked":
			result.args.desktop_locked = true
		case "--deny-skips":
			result.args.deny_skips = true
		case "--suite-out":
			if index + 1 < len(argv) {
				index += 1
				result.args.suite_out = argv[index]
			}
		case "--suite-json":
			result.args.suite_json = true
		case "--suite-build":
			if index + 1 < len(argv) {
				index += 1
				result.args.suite_build = argv[index]
			}
		case export.BPP_FLAG:
			if index + 1 < len(argv) {
				index += 1
				if value, ok := strconv.parse_f64(argv[index]); ok && value > 0 {
					result.args.export_bpp = value
				}
			}
		case export.WIDTH_FLAG:
			if index + 1 < len(argv) {
				index += 1
				result.args.export_width = min(u32_value(argv[index]), MAX_EXPORT_DIMENSION)
			}
		case export.HEIGHT_FLAG:
			if index + 1 < len(argv) {
				index += 1
				result.args.export_height = min(u32_value(argv[index]), MAX_EXPORT_DIMENSION)
			}
		case export.FPS_FLAG:
			if index + 1 < len(argv) {
				index += 1
				result.args.export_fps = u32_value(argv[index])
			}
		case export.FPS_D_FLAG:
			if index + 1 < len(argv) {
				index += 1
				result.args.export_fps_d = u32_value(argv[index])
			}
		case "--keep-project":
			result.args.keep_project = true
		case "--record-seconds":
			if index + 1 < len(argv) {
				index += 1
				result.args.record_seconds = max(int_value(argv[index], 1), 1)
			}
		case "--record-fps":
			if index + 1 < len(argv) {
				index += 1
				result.args.record_fps = clamp(int_value(argv[index], 30), 1, 120)
			}
		case "--no-mic":
			result.args.record_mic = false
		case "--system-audio":
			result.args.record_system_audio = true
		case "--record-display":
			if index + 1 < len(argv) {
				index += 1
				result.args.record_display = max(int_value(argv[index], 0), 0)
			}
		case "--record-window":
			if index + 1 < len(argv) {
				index += 1
				result.args.record_window = argv[index]
			}
		case "--record-window-region":
			if index + 1 < len(argv) {
				index += 1
				result.args.record_window = argv[index]
				result.args.record_window_region = true
			}
		case "--record-area":
			if index + 4 < len(argv) {
				for i in 0 ..< 4 {
					result.args.record_area[i] = int_value(argv[index + 1 + i], 0)
				}
				result.args.has_record_area = true
				index += 4
			}
		case "--rate-speed":
			if index + 1 < len(argv) {
				index += 1
				if value, ok := strconv.parse_f64(argv[index]); ok && value > 0 {
					result.args.rate_speed = value
				}
			}
		case "--av-sync-seconds":
			if index + 1 < len(argv) {
				index += 1
				if value, ok := strconv.parse_f64(argv[index]); ok && value > 0 {
					result.args.av_sync_seconds = value
				}
			}
		case "--player-seconds":
			if index + 1 < len(argv) {
				index += 1
				if value, ok := strconv.parse_f64(argv[index]); ok && value > 0 {
					result.args.player_seconds = value
				}
			}
		case "--player-seek":
			if index + 1 < len(argv) {
				index += 1
				if value, ok := strconv.parse_f64(argv[index]); ok && value >= 0 {
					result.args.player_seek = value
				}
			}
		case "--bench-steps":
			if index + 1 < len(argv) {
				index += 1
				result.args.bench_steps = max(int_value(argv[index], 30), 1)
			}
		case "--bench-step-frames":
			if index + 1 < len(argv) {
				index += 1
				result.args.bench_step_frames = max(int_value(argv[index], 4), 1)
			}
		case "--bench-pace-ms":
			if index + 1 < len(argv) {
				index += 1
				if value, ok := strconv.parse_f64(argv[index]); ok && value >= 0 {
					result.args.bench_pace_ms = value
				}
			}
		case "--bench-direction":
			if index + 1 < len(argv) {
				index += 1
				switch argv[index] {
				case "forward":
					result.args.bench_direction = .Forward
				case "backward":
					result.args.bench_direction = .Backward
				case:
					result.unknown = argv[index]
				}
			} else {
				result.unknown = arg
			}
		case "--gate":
			if index + 1 < len(argv) {
				index += 1
				testargs.add_gate(&result.args, argv[index])
			}
		case "--test":
			if index + 1 < len(argv) {
				index += 1
				result.command = .Run_Test
				result.args.name = argv[index]
			}
		case "--audio-output", "--mic-device", "--system-device":
			if index + 1 < len(argv) {
				index += 1
				result.setting = argv[index]
				switch arg {
				case "--audio-output":
					result.command = .Set_Output
				case "--mic-device":
					result.command = .Set_Mic
				case "--system-device":
					result.command = .Set_System
				}
			}
		case export.CHILD_FLAG:
			if index + 2 < len(argv) {
				result.command = .Export_Child
				result.export_project = argv[index + 1]
				result.export_output = argv[index + 2]
				index += 2
			} else {
				result.unknown = arg
			}
		case export.FRAME_FLAG:
			if index + 3 < len(argv) {
				if value, ok := strconv.parse_f64(argv[index + 3]); ok && value >= 0 {
					result.command = .Render_Frame
					result.render_project = argv[index + 1]
					result.render_output = argv[index + 2]
					result.render_time = value
					index += 3
				} else {
					result.unknown = arg
				}
			} else {
				result.unknown = arg
			}
		case export.CHILD_PIPE_FLAG:
			result.child_pipe = true
		case:
			registered := false
			for spec in harness.test_specs() {
				if spec.flag != "" && spec.flag == arg {
					result.command = .Run_Test
					result.args.name = spec.name
					registered = true
				}
			}
			if !registered && arg != "" && arg[0] == '-' && result.unknown == "" {
				result.unknown = arg
			}
		}
	}

	if result.args.export_fps > 0 && result.args.export_fps_d == 0 {
		result.args.export_fps_d = 1
	}
	return result
}

int_value :: proc(text: string, fallback: int) -> int {
	value, ok := strconv.parse_int(text)
	if !ok {
		return fallback
	}
	return int(value)
}

u32_value :: proc(text: string) -> u32 {
	value, ok := strconv.parse_u64(text)
	if !ok {
		return 0
	}
	return value > u64(0xFFFF_FFFF) ? 0xFFFF_FFFF : u32(value)
}
