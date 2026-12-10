package main

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"

import "../../src/harness"
import "../../src/options"
import "../../src/project_io"
import "../../src/proxy_gpu/policy"
import "../../src/runplan"
import "../../src/suite"
import "../../src/testargs"

MAX_ONLY :: 32

Plan_Args :: struct {
	tier:         int,
	only:         [MAX_ONLY]string,
	only_count:   int,
	fixture:      string,
	open_project: string,
	headless:     bool,
	debug:        bool,
	release:      bool,
	perf:         bool,
}

planner_main :: proc(args: []string) -> bool {
	command := ""
	for argument in args {
		switch argument {
		case "--check-plan":
			command = "plan"
		case "--check-stale":
			command = "stale"
		case "--check-bench":
			command = "bench"
		}
	}
	switch command {
	case "":
		return false
	case "plan":
		check_plan(args)
	case "stale":
		check_stale(args)
	case "bench":
		check_bench(args)
	}
	return true
}

check_plan :: proc(args: []string) {
	plan := Plan_Args{tier = 2}
	index := 0
	for index < len(args) {
		argument := args[index]
		index += 1
		switch argument {
		case "--check-plan":
		case "--tier":
			value := plan_value(args, &index, argument)
			tier, parsed := strconv.parse_int(value)
			if !parsed || tier < 0 || tier > 2 {
				plan_fail("--tier must be 0, 1 or 2")
			}
			plan.tier = tier
		case "--only":
			value := plan_value(args, &index, argument)
			for name in strings.split(value, ",", context.temp_allocator) {
				trimmed := strings.trim_space(name)
				if trimmed == "" {
					continue
				}
				if plan.only_count >= MAX_ONLY {
					plan_fail("--only has too many names")
				}
				plan.only[plan.only_count] = trimmed
				plan.only_count += 1
			}
		case "--fixture":
			plan.fixture = plan_value(args, &index, argument)
		case "--open-project":
			plan.open_project = plan_value(args, &index, argument)
		case "--headless":
			plan.headless = true
		case "--debug":
			plan.debug = true
		case "--release":
			plan.release = true
		case "--perf":
			plan.perf = true
		case:
			plan_fail("unknown planner argument %s", argument)
		}
	}

	request := runplan.Request {
		tier    = plan.tier,
		only    = plan.only[:plan.only_count],
		debug   = plan.debug,
		release = plan.release,
		perf    = plan.perf,
	}
	if request.debug && request.release {
		plan_fail("use only one of --debug and --release")
	}
	if name, status := runplan.check_only(request.only, plan.headless); status != .Ok {
		switch status {
		case .Unknown:
			plan_fail("unknown -Only name '%s'", name)
		case .Wrong_Scope:
			plan_fail("-Only %s is not a headless row; -Headless runs headless and package rows only", name)
		case .Ok:
		}
	}

	decision := runplan.select_mode(request)
	reason_buf: [128]u8
	reason := runplan.rule_text(decision, plan.tier, reason_buf[:])
	fmt.printf("mode=%s\n", runplan.mode_name(decision.mode))
	fmt.printf("reason=%s\n", reason)

	if plan.fixture == "" {
		plan.fixture = runplan.default_fixture(plan.tier)
	}
	paths := suite.resolve_paths(".", plan.fixture, plan.open_project)
	fmt.printf("fixture=%s\n", paths.fixture)
	fmt.printf("compare_fixture=%s\n", paths.compare_fixture)
	fmt.printf("tiny_fixture=%s\n", paths.tiny_fixture)
	fmt.printf("cut_project=%s\n", paths.cut_project)
	fmt.printf("tiny_cut_project=%s\n", paths.tiny_cut_project)
	fmt.printf("multi_track_project=%s\n", paths.multi_track_project)
	fmt.printf("mixed_project=%s\n", paths.mixed_project)
	fmt.printf("transition_project=%s\n", paths.transition_project)
	fmt.printf("needs=%s\n", needs_text(request, plan.headless))

	if runplan.selected_row_count(request, plan.headless) == 0 {
		return
	}
	required: [MAX_ONLY]string
	required_count := 0
	require(&required, &required_count, paths.fixture)
	needs := runplan.fixture_needs(request, plan.headless)
	directory := filepath.dir(paths.fixture, context.temp_allocator)
	if .Tiny_File in needs && paths.tiny_fixture != paths.fixture {
		require(&required, &required_count, paths.tiny_fixture)
	}
	if .Compare_File in needs && paths.compare_fixture != paths.fixture {
		require(&required, &required_count, paths.compare_fixture)
	}
	if .Capture_File in needs && paths.capture_fixture != paths.fixture {
		require(&required, &required_count, paths.capture_fixture)
	}
	if .Tiny_Cut_Project in needs {
		require(&required, &required_count, paths.tiny_cut_project)
		require(&required, &required_count, join_or_empty(directory, "tiny-b-320x180-30.mp4"))
	}
	if .Multi_Track_Project in needs {
		require(&required, &required_count, paths.multi_track_project)
		multi_directory := filepath.dir(paths.multi_track_project, context.temp_allocator)
		require(&required, &required_count, join_or_empty(multi_directory, "tiny-320x180-30.mp4"))
		require(&required, &required_count, join_or_empty(multi_directory, "tiny-b-320x180-30.mp4"))
	}
	if .Transition_Project in needs {
		require(&required, &required_count, paths.transition_project)
		transition_directory := filepath.dir(paths.transition_project, context.temp_allocator)
		require(&required, &required_count, join_or_empty(transition_directory, "tiny-320x180-30.mp4"))
		require(&required, &required_count, join_or_empty(transition_directory, "tiny-b-320x180-30.mp4"))
	}
	if .Mixed_Project in needs {
		require(&required, &required_count, paths.mixed_project)
		mixed_directory := filepath.dir(paths.mixed_project, context.temp_allocator)
		require(&required, &required_count, join_or_empty(mixed_directory, "tiny-320x180-30.mp4"))
		require(&required, &required_count, join_or_empty(mixed_directory, "bars-1080p60.mp4"))
	}
	if .Cut_Project in needs {
		require(&required, &required_count, paths.cut_project)
		if plan.open_project == "" {
			require(&required, &required_count, join_or_empty(directory, "sync-b-1080p60.mp4"))
		}
	}
	require_scrub_proxies(request, plan.headless, paths)
	for required_index in 0 ..< required_count {
		fmt.printf("require=%s\n", required[required_index])
	}
}

check_bench :: proc(args: []string) {
	case_name := ""
	scale := suite.Bench_Scale.Default
	root := "."
	fixture := ""
	open_project := ""
	index := 0
	for index < len(args) {
		argument := args[index]
		index += 1
		switch argument {
		case "--check-bench":
		case "--case":
			case_name = plan_value(args, &index, argument)
		case "--scale":
			value := plan_value(args, &index, argument)
			parsed, ok := suite.bench_scale_from_name(value)
			if !ok {
				bench_fail("--scale must be default or perf")
			}
			scale = parsed
		case "--root":
			root = plan_value(args, &index, argument)
		case "--fixture":
			fixture = plan_value(args, &index, argument)
		case "--open-project":
			open_project = plan_value(args, &index, argument)
		case:
			plan_fail("unknown planner argument %s", argument)
		}
	}
	if case_name == "" {
		bench_fail("--check-bench needs --case <name>")
	}

	args := testargs.defaults()
	paths := suite.resolve_paths(root, fixture, open_project)
	plan, plan_err := suite.bench_plan(case_name, scale, &args, paths)
	if plan_err != "" {
		bench_fail("%s", plan_err)
	}

	fmt.printf("case=%s\n", plan.case_name)
	fmt.printf("test=%s\n", plan.test)
	fmt.printf("target=%s\n", suite.bench_target_name(plan.target))
	fmt.printf("runner=%s\n", plan.runner)
	fmt.printf("scale=%s\n", suite.bench_scale_name(plan.scale))
	fmt.printf("source=%s\n", harness.test_source_name(plan.source))
	fmt.printf("fixture=%s\n", plan.fixture)
	fmt.printf("args=%s\n", plan.args)
	for gate in plan.gates {
		if gate.has_min {
			fmt.printf("gate=%s>=%g\n", gate.name, gate.min)
		} else {
			fmt.printf("gate=%s=%g\n", gate.name, gate.max)
		}
	}
	for assignment in plan.env {
		fmt.printf("env=%s\n", assignment)
	}
}

bench_fail :: proc(format: string, args: ..any) {
	fmt.eprintf("check-bench: ")
	fmt.eprintf(format, ..args)
	fmt.eprintln()
	os.exit(2)
}

check_stale :: proc(args: []string) {
	record := runplan.Build_Record {
		recorded_mode  = .Debug,
		requested_mode = .Debug,
	}
	index := 0
	for index < len(args) {
		argument := args[index]
		index += 1
		switch argument {
		case "--check-stale":
		case "--recorded-mode", "--requested-mode":
			value := plan_value(args, &index, argument)
			mode, parsed := runplan.mode_from_name(value)
			if !parsed {
				plan_fail("%s must be Debug or Release", argument)
			}
			if argument == "--recorded-mode" {
				record.recorded_mode = mode
			} else {
				record.requested_mode = mode
			}
		case "--recorded-defines", "--requested-defines", "--newest-source":
			value := plan_value(args, &index, argument)
			switch argument {
			case "--recorded-defines":
				record.recorded_defines = value
			case "--requested-defines":
				record.requested_defines = value
			case "--newest-source":
				record.newest_source = value
			}
		case "--build-info-present", "--hashes-match", "--build-key-present", "--key-matches", "--source-is-newer":
			value := plan_value(args, &index, argument)
			flag, parsed := parse_flag(value)
			if !parsed {
				plan_fail("%s must be true or false", argument)
			}
			switch argument {
			case "--build-info-present":
				record.build_info_present = flag
			case "--hashes-match":
				record.hashes_match = flag
			case "--build-key-present":
				record.build_key_present = flag
			case "--key-matches":
				record.key_matches = flag
			case "--source-is-newer":
				record.source_is_newer = flag
			}
		case:
			plan_fail("unknown planner argument %s", argument)
		}
	}
	text, count := runplan.stale_message(record)
	if count == 0 {
		fmt.println("stale=none")
		return
	}
	fmt.printf("stale=%s\n", text)
	delete(text)
	os.exit(1)
}

fixtures := [len(runplan.Fixture)]runplan.Fixture {
	.Cut_Project,
	.Tiny_Cut_Project,
	.Tiny_File,
	.Compare_File,
	.Capture_File,
	.Multi_Track_Project,
	.Mixed_Project,
	.Transition_Project,
}

needs_text :: proc(request: runplan.Request, headless: bool) -> string {
	needs := runplan.fixture_needs(request, headless)
	builder := strings.builder_make(context.temp_allocator)
	for fixture in fixtures {
		if !(fixture in needs) {
			continue
		}
		if strings.builder_len(builder) > 0 {
			strings.write_string(&builder, ",")
		}
		strings.write_string(&builder, runplan.fixture_name(fixture))
	}
	return strings.to_string(builder)
}

require_scrub_proxies :: proc(request: runplan.Request, headless: bool, paths: suite.Paths) {
	for spec in harness.test_specs() {
		if !spec.json || spec.scope == .Package {
			continue
		}
		if headless && spec.scope != .Headless {
			continue
		}
		if int(spec.tier) < 1 || int(spec.tier) > request.tier {
			continue
		}
		if len(request.only) > 0 && !only_selected(request.only, spec.name) {
			continue
		}
		config, known := harness.config_for(harness.runner_name(spec.name))
		if !known || config.bench_runner != .Bench {
			continue
		}
		original := ""
		switch spec.source {
		case .File:
			original = paths.fixture
		case .Capture_File:
			original = paths.capture_fixture
		case .None, .Compare_File, .File_Or_Project, .Cut_Project, .Tiny_Cut_Project, .Multi_Track_Project, .Mixed_Project, .Tiny_File, .Transition_Project:
		}
		if original == "" {
			continue
		}
		stamp, stamp_ok := project_io.read_proxy_stamp(original)
		wanted_encoder := wanted_proxy_encoder_name()
		if !stamp_ok ||
		   project_io.proxy_decision(original, stamp.proxy_width, wanted_encoder) != .Ready {
			plan_fail("%s needs a ready x264 proxy for %s; fixtures.ps1 -ProxiesOnly writes x264 proxies, so an mf run needs CAP_PROXY_ENCODER unset or a proxy regenerated via the editor", spec.name, original)
		}
	}
}

wanted_proxy_encoder_name :: proc() -> string {
	opts := options.from_env()
	defer options.destroy(&opts)
	return policy.proxy_encoder_name_for(opts.proxy_encoder)
}

only_selected :: proc(only: []string, name: string) -> bool {
	for candidate in only {
		if strings.equal_fold(candidate, name) {
			return true
		}
	}
	return false
}

require :: proc(list: ^[MAX_ONLY]string, count: ^int, path: string) {
	if path == "" {
		return
	}
	for index in 0 ..< count^ {
		if list[index] == path {
			return
		}
	}
	if count^ >= MAX_ONLY {
		plan_fail("too many required fixtures")
	}
	list[count^] = path
	count^ += 1
}

plan_value :: proc(args: []string, index: ^int, flag: string) -> string {
	if index^ >= len(args) {
		plan_fail("%s needs a value", flag)
	}
	value := args[index^]
	index^ += 1
	return value
}

parse_flag :: proc(value: string) -> (flag: bool, ok: bool) {
	switch value {
	case "true", "True", "1":
		return true, true
	case "false", "False", "0":
		return false, true
	}
	return false, false
}

join_or_empty :: proc(directory, name: string) -> string {
	return filepath.join({directory, name}, context.temp_allocator) or_else ""
}

plan_fail :: proc(format: string, args: ..any) {
	fmt.eprintf("check-plan: ")
	fmt.eprintf(format, ..args)
	fmt.eprintln()
	os.exit(2)
}
