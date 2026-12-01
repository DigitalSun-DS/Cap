package suite

import "core:fmt"
import "core:os"
import "core:os/os2"
import "core:path/filepath"
import "core:strings"
import "core:time"

import "../child"
import "../testargs"

SUITE_PATH :: "src/suite"

CAVEAT :: "Baseline 2026-11-28 generated testsrc2 fixture (i7-9750H / RTX 2060 laptop, Intel UHD 630 default adapter). Ceilings, not targets; re-baseline per machine/GPU. Laptop thermals move scrub p95; run one probe at a time on a Release build."

Config :: struct {
	args:   ^testargs.Args,
	scopes: Scopes,
	exe:    string,
}

run :: proc(config: Config) -> bool {
	args := config.args
	cwd, cwd_err := os2.getwd(context.allocator)
	if cwd_err != nil {
		fmt.eprintfln("suite: could not read the working directory: %v", cwd_err)
		return false
	}

	paths := resolve_paths(cwd, args.fixture, args.open_project, args.cap_project)
	options := Select {
		tier            = args.suite_tier,
		only            = args.only,
		perf            = args.perf,
		skip_benchmarks = args.skip_benchmarks,
		scopes          = config.scopes,
		cap_project     = paths.cap_project,
	}
	rows, problems := select_rows(options, paths, args)
	if len(problems) > 0 {
		for problem in problems {
			fmt.eprintfln("suite: %s", problem)
		}
		return false
	}

	out_dir := args.suite_out
	if out_dir == "" {
		out_dir = fmt.tprintf(".build/checks/suite-%d", os2.get_pid())
	}
	out_dir = absolute_path(out_dir, cwd)
	if err := os2.make_directory_all(out_dir); err != nil {
		fmt.eprintfln("suite: could not create %s: %v", out_dir, err)
		return false
	}

	results_path := filepath.join({out_dir, "results.json"}, context.temp_allocator) or_else ""
	header := Summary {
		started         = started_text(),
		machine         = machine_text(),
		studio          = cwd,
		build           = args.suite_build,
		tier            = args.suite_tier,
		only            = args.only,
		gates           = gates_text(args.perf),
		fixture         = paths.fixture,
		compare_fixture = paths.compare_fixture,
		project         = project_text(paths),
		benchmarks      = args.skip_benchmarks ? "skipped (-SkipBenchmarks)" : "run",
		out_dir         = out_dir,
		results_path    = results_path,
	}

	if args.suite_json {
		fmt.eprintf("suite: %d rows, tier %d, run dir %s\n", len(rows), args.suite_tier, out_dir)
		if args.skip_benchmarks && args.only == "" {
			fmt.eprintln("suite: skipping the scrub benchmarks (-SkipBenchmarks)")
		}
	} else {
		fmt.printf("suite: %d rows, tier %d, run dir %s\n", len(rows), args.suite_tier, out_dir)
		if args.skip_benchmarks && args.only == "" {
			fmt.println("suite: skipping the scrub benchmarks (-SkipBenchmarks)")
		}
	}

	base_env, env_err := os2.environ(context.allocator)
	if env_err != nil {
		fmt.eprintfln("suite: could not read the environment: %v", env_err)
		return false
	}

	results := make([dynamic]Row_Result, 0, len(rows), context.allocator)
	ok := true
	for row, index in rows {
		if args.suite_json {
			fmt.eprintf("[%d/%d] %s\n", index + 1, len(rows), row.name)
		} else {
			fmt.printf("[%d/%d] %s\n", index + 1, len(rows), row.name)
		}
		result: Row_Result
		if row.desktop && args.desktop_locked {
			result = {
				name     = row.name,
				base     = row.base,
				args     = row.args,
				env      = row.env,
				tier     = int(row.tier),
				status   = .Fail,
				measured = "desktop: locked",
				limit    = format_limit(row, args.perf),
				details  = "the desktop is locked; unlock it and rerun this check",
			}
		} else {
			result = run_row(config.exe, row, paths, out_dir, base_env, args.perf, args.export_bpp, args.deny_skips)
		}
		if result.status == .Fail {
			ok = false
		}
		append(&results, result)
	}

	summary_path := filepath.join({out_dir, "summary.txt"}, context.temp_allocator) or_else "summary.txt"
	write_summary(summary_path, header, results[:], CAVEAT, ok)

	builder := strings.builder_make(context.temp_allocator)
	write_json(&builder, header, results[:], ok)
	json_text := strings.to_string(builder)
	if results_path != "" {
		if err := os2.write_entire_file_from_string(results_path, json_text); err != nil {
			fmt.eprintfln("suite: could not write %s: %v", results_path, err)
		}
	}

	if args.suite_json {
		fmt.println(json_text)
	} else {
		fmt.println()
		for line in table_lines(results[:]) {
			fmt.println(line)
		}
		metrics := metrics_lines(results[:])
		if len(metrics) > 0 {
			fmt.println()
			for line in metrics {
				fmt.println(line)
			}
		}
		printed := false
		for result in results {
			if result.status == .Fail {
				if !printed {
					fmt.println()
					printed = true
				}
				fmt.printf("FAIL %s: %s\n", result.name, result.details)
			}
		}
		skipped := false
		for result in results {
			if result.status == .Skip {
				if !skipped {
					fmt.println()
					skipped = true
				}
				fmt.printf("SKIP %s: %s\n", result.name, result.details)
			}
		}
		fmt.println()
		fmt.printf("Summary: %s\n", summary_path)
		skips := skip_count(results[:])
		if skips > 0 {
			fmt.printf("Overall: %s (%d skipped)\n", ok ? "PASS" : "FAIL", skips)
		} else {
			fmt.printf("Overall: %s\n", ok ? "PASS" : "FAIL")
		}
	}
	return ok
}

run_row :: proc(
	exe: string,
	row: Row,
	paths: Paths,
	out_dir: string,
	base_env: []string,
	perf: bool,
	export_bpp: f64,
	deny_skips: bool,
) -> Row_Result {
	result := Row_Result {
		name  = row.name,
		base  = row.base,
		args  = row.args,
		env   = row.env,
		tier  = int(row.tier),
		limit = format_limit(row, perf),
	}
	out_path := filepath.join({out_dir, fmt.tprintf("%s.out.log", row.name)}, context.temp_allocator) or_else ""
	err_path := filepath.join({out_dir, fmt.tprintf("%s.err.log", row.name)}, context.temp_allocator) or_else ""
	out_file, out_err := os2.open(out_path, {.Write, .Create, .Trunc, .Inheritable}, os2.Permissions_Default_File)
	if out_err != nil {
		result.status = .Fail
		result.measured = "not started"
		result.details = fmt.tprintf("could not open %s: %v", out_path, out_err)
		return result
	}
	err_file, err_log_err := os2.open(err_path, {.Write, .Create, .Trunc, .Inheritable}, os2.Permissions_Default_File)
	if err_log_err != nil {
		_ = os2.close(out_file)
		result.status = .Fail
		result.measured = "not started"
		result.details = fmt.tprintf("could not open %s: %v", err_path, err_log_err)
		return result
	}

	argv := make([dynamic]string, 0, 24, context.temp_allocator)
	append(&argv, exe)
	append(&argv, ..row_arguments(row, paths, perf))
	env := child_environment(base_env, row, out_dir, export_bpp)

	started := time.tick_now()
	process: os2.Process
	start_err: os2.Error
	{
		defer os2.close(out_file)
		defer os2.close(err_file)
		process, start_err = child.start_desc({command = argv[:], env = env, stdout = out_file, stderr = err_file})
	}
	result.elapsed = time.duration_seconds(time.tick_since(started))
	result.has_elapsed = true
	if start_err != nil {
		result.status = .Fail
		result.measured = "not started"
		result.details = fmt.tprintf("%v", start_err)
		return result
	}

	timeout := time.Duration(row.timeout * f64(time.Second))
	state, wait_err := os2.process_wait(process, timeout)
	timed_out := false
	if wait_err != nil {
		if general, is_general := wait_err.(os2.General_Error); is_general && general == .Timeout {
			timed_out = true
		}
	}
	if timed_out {
		kill_tree(process.pid)
		state, _ = os2.process_wait(process, 5 * time.Second)
		if !state.exited {
			_ = os2.process_kill(process)
			state, _ = os2.process_wait(process, 2 * time.Second)
		}
	}
	_ = os2.process_close(process)
	result.elapsed = time.duration_seconds(time.tick_since(started))

	if timed_out {
		result.status = .Fail
		result.measured = "timeout"
		result.details = fmt.tprintf("timed out after %s s", number_text(row.timeout))
		return result
	}
	if wait_err != nil {
		result.status = .Fail
		result.measured = "exit code unavailable"
		result.details = fmt.tprintf("%v", wait_err)
		return result
	}
	complete_row(&result, read_text(out_path), row.name, state, deny_skips, row.wall)
	return result
}

complete_row :: proc(
	result: ^Row_Result,
	out_text: string,
	row_name: string,
	state: os2.Process_State,
	deny_skips: bool,
	wall: f64,
) {
	exit_problem := exit_problem_text(state)
	outcome, parsed := parse_outcome(out_text)
	if !parsed {
		result.status = .Fail
		if exit_problem != "" {
			result.measured = exit_problem
			result.details = fmt.tprintf(
				"%s and printed no JSON result line; see %s.out.log and %s.err.log",
				exit_problem,
				row_name,
				row_name,
			)
		} else {
			result.measured = "no json"
			result.details = "the app did not print a JSON result line"
		}
		return
	}
	skip_ended := apply_outcome(result, outcome, deny_skips)
	if exit_problem != "" {
		result.status = .Fail
		result.measured = result.measured == "" ? exit_problem : fmt.tprintf("%s; %s", result.measured, exit_problem)
		if result.details == "" {
			result.details = fmt.tprintf("%s; see %s.out.log and %s.err.log", exit_problem, row_name, row_name)
		} else {
			result.details = fmt.tprintf(
				"%s: %s; see %s.out.log and %s.err.log",
				exit_problem,
				result.details,
				row_name,
				row_name,
			)
		}
		return
	}
	if skip_ended {
		return
	}

	wall_ok := true
	if wall > 0 && result.elapsed > wall {
		wall_ok = false
		problem := fmt.tprintf("wall %s s > %s s", number_text(result.elapsed), number_text(wall))
		result.details = result.details == "" ? problem : fmt.tprintf("%s; %s", result.details, problem)
	}
	result.status = outcome.ok && wall_ok ? .Pass : .Fail
}

exit_problem_text :: proc(state: os2.Process_State) -> string {
	if !state.exited {
		return "the process did not exit"
	}
	if state.exit_code != 0 {
		return fmt.tprintf("exit code %d", state.exit_code)
	}
	return ""
}

apply_outcome :: proc(result: ^Row_Result, outcome: Outcome, deny_skips: bool) -> bool {
	result.outcome = outcome
	result.has_outcome = true
	if !outcome.skipped {
		result.measured = format_measured(outcome)
		result.details = outcome.detail
		return false
	}
	result.status = .Skip
	result.measured = "skipped"
	result.details = outcome.skip_reason
	if deny_skips {
		result.status = .Fail
		result.details = fmt.tprintf("skipped: %s (--deny-skips)", outcome.skip_reason)
	}
	return true
}

kill_tree :: proc(pid: int) {
	taskkill := "taskkill.exe"
	if root := os.get_env("SystemRoot"); root != "" {
		taskkill = fmt.tprintf("%s\\System32\\taskkill.exe", root)
	}
	_, _, _, _ = os2.process_exec({command = {taskkill, "/PID", fmt.tprintf("%d", pid), "/T", "/F"}}, context.temp_allocator)
}

child_environment :: proc(base: []string, row: Row, out_dir: string, export_bpp: f64) -> []string {
	env := make([dynamic]string, 0, len(base) + 8, context.temp_allocator)
	for entry in base {
		if key, _, has := split_assignment(entry); has {
			switch key {
			case "CAP_TEST_DIR", "CAP_SETTINGS_PATH", "CAP_SCRUB_DECODER", "CAP_EXPORT_BPP":
				continue
			}
		}
		append(&env, entry)
	}
	case_dir := filepath.join({out_dir, row.name}, context.temp_allocator) or_else row.name
	settings := filepath.join({case_dir, "settings.json"}, context.temp_allocator) or_else "settings.json"
	append(&env, fmt.tprintf("CAP_TEST_DIR=%s", case_dir))
	append(&env, fmt.tprintf("CAP_SETTINGS_PATH=%s", settings))
	for assignment in row.env {
		append(&env, assignment)
	}
	if export_bpp > 0 && row.export_bpp {
		append(&env, fmt.tprintf("CAP_EXPORT_BPP=%s", number_text(export_bpp)))
	}
	return env[:]
}

split_assignment :: proc(entry: string) -> (key: string, value: string, ok: bool) {
	index := strings.index_byte(entry, '=')
	if index < 1 {
		return "", "", false
	}
	return entry[:index], entry[index + 1:], true
}

read_text :: proc(path: string) -> string {
	data, err := os2.read_entire_file_from_path(path, context.temp_allocator)
	if err != nil {
		return ""
	}
	return string(data)
}

started_text :: proc() -> string {
	datetime, ok := time.time_to_datetime(time.now())
	if !ok {
		return "unknown"
	}
	return fmt.tprintf(
		"%04d-%02d-%02d %02d:%02d:%02d UTC",
		datetime.year,
		datetime.month,
		datetime.day,
		datetime.hour,
		datetime.minute,
		datetime.second,
	)
}

machine_text :: proc() -> string {
	name := os.get_env("COMPUTERNAME")
	if name == "" {
		return "unknown"
	}
	return name
}

gates_text :: proc(perf: bool) -> string {
	if perf {
		return "always gates enforced; perf gates enforced (acceptance bars + thresholds)"
	}
	return "always gates enforced; perf gates off (pass -Perf to enforce the acceptance bars and thresholds)"
}

project_text :: proc(paths: Paths) -> string {
	if paths.open_project != "" {
		return fmt.tprintf("open project %s", paths.open_project)
	}
	if paths.cap_project != "" {
		return fmt.tprintf("Cap project %s", paths.cap_project)
	}
	return ""
}
