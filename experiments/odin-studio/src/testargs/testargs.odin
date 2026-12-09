package testargs

SUITE_PATH :: "src/testargs"

MAX_GATES :: 16

Bench_Direction :: enum u8 {
	Forward,
	Backward,
}

Args :: struct {
	name:                 string,
	perf:                 bool,
	list_all:             bool,
	open_path:            string,
	open_project:         string,
	keep_project:         bool,
	player_seconds:       f64,
	player_seek:          f64,
	av_sync_seconds:      f64,
	rate_speed:           f64,
	bench_steps:          int,
	bench_step_frames:    int,
	bench_direction:      Bench_Direction,
	bench_pace_ms:        f64,
	record_seconds:       int,
	record_fps:           int,
	record_mic:           bool,
	record_system_audio:  bool,
	record_display:       int,
	record_window:        string,
	record_window_region: bool,
	record_area:          [4]int,
	has_record_area:      bool,
	gates:                [MAX_GATES]string,
	gate_count:           int,
	suite_tier:           int,
	only:                 string,
	fixture:              string,
	skip_benchmarks:      bool,
	desktop_locked:       bool,
	deny_skips:           bool,
	suite_out:            string,
	suite_build:          string,
	suite_json:           bool,
	export_bpp:           f64,
	export_width:         u32,
	export_height:        u32,
	export_fps:           u32,
	export_fps_d:         u32,
}

defaults :: proc() -> Args {
	return {
		player_seconds    = 60,
		player_seek       = 5,
		av_sync_seconds   = 12,
		rate_speed        = 2,
		bench_steps       = 30,
		bench_step_frames = 4,
		record_seconds    = 1,
		record_fps        = 30,
		record_mic        = true,
		suite_tier        = 2,
	}
}

add_gate :: proc(args: ^Args, gate: string) {
	if args.gate_count >= len(args.gates) {
		return
	}
	args.gates[args.gate_count] = gate
	args.gate_count += 1
}

gates :: proc(args: ^Args) -> []string {
	return args.gates[:args.gate_count]
}
