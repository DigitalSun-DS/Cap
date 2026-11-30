package main

import "core:fmt"
import "core:os"
import "core:os/os2"
import "core:strconv"
import "core:strings"

import "../../src/bench_report"

MAX_RESULTS :: 32
MAX_ENV :: 64

Report_Args :: struct {
	results:         [MAX_RESULTS]string,
	result_count:    int,
	env:             [MAX_ENV]string,
	env_count:       int,
	baseline:        string,
	save:            bool,
	json:            bool,
	no_baseline:     bool,
	machine:         string,
	git_rev:         string,
	odin_version:    string,
	fixture:         string,
	fixture_sha256:  string,
	fixture_bytes:   int,
	runner:          string,
	updated:         string,
	git_dirty:       bool,
	tolerance:       f64,
	tail_tolerance:  f64,
	tolerance_set:   bool,
	tail_set:        bool,
}

bench_report_main :: proc(args: []string) -> bool {
	command := ""
	for argument in args {
		switch argument {
		case "--bench-report":
			command = "report"
		case "--list-metrics":
			command = "metrics"
		}
	}
	switch command {
	case "":
		return false
	case "metrics":
		fmt.println(bench_report.metrics_text())
	case "report":
		run_report(args)
	}
	return true
}

run_report :: proc(args: []string) {
	parsed := Report_Args {
		baseline = "benchmarks/baseline.json",
		tolerance = bench_report.DEFAULT_TOLERANCE_PCT,
		tail_tolerance = bench_report.DEFAULT_TAIL_TOLERANCE_PCT,
	}
	index := 0
	for index < len(args) {
		argument := args[index]
		index += 1
		switch argument {
		case "--bench-report":
		case "--results":
			value := report_value(args, &index, argument)
			if parsed.result_count >= MAX_RESULTS {
				report_fail("--results has too many paths")
			}
			parsed.results[parsed.result_count] = value
			parsed.result_count += 1
		case "--env":
			value := report_value(args, &index, argument)
			if parsed.env_count >= MAX_ENV {
				report_fail("--env has too many entries")
			}
			parsed.env[parsed.env_count] = value
			parsed.env_count += 1
		case "--baseline":
			parsed.baseline = report_value(args, &index, argument)
		case "--save":
			parsed.save = true
		case "--json":
			parsed.json = true
		case "--no-baseline":
			parsed.no_baseline = true
		case "--machine":
			parsed.machine = report_value(args, &index, argument)
		case "--git-rev":
			parsed.git_rev = report_value(args, &index, argument)
		case "--odin-version":
			parsed.odin_version = report_value(args, &index, argument)
		case "--fixture":
			parsed.fixture = report_value(args, &index, argument)
		case "--fixture-sha256":
			parsed.fixture_sha256 = report_value(args, &index, argument)
		case "--runner":
			parsed.runner = report_value(args, &index, argument)
		case "--updated":
			parsed.updated = report_value(args, &index, argument)
		case "--fixture-bytes":
			value := report_value(args, &index, argument)
			number, ok := strconv.parse_int(value)
			if !ok || number < 0 {
				report_fail("--fixture-bytes must be a non-negative integer")
			}
			parsed.fixture_bytes = number
		case "--git-dirty":
			value := report_value(args, &index, argument)
			flag, ok := parse_flag(value)
			if !ok {
				report_fail("--git-dirty must be true or false")
			}
			parsed.git_dirty = flag
		case "--tolerance":
			value := report_value(args, &index, argument)
			number, ok := strconv.parse_f64(value)
			if !ok || number < 0 {
				report_fail("--tolerance must be a non-negative number")
			}
			parsed.tolerance = number
			parsed.tolerance_set = true
		case "--tail-tolerance":
			value := report_value(args, &index, argument)
			number, ok := strconv.parse_f64(value)
			if !ok || number < 0 {
				report_fail("--tail-tolerance must be a non-negative number")
			}
			parsed.tail_tolerance = number
			parsed.tail_set = true
		case:
			report_fail("unknown bench-report argument %s", argument)
		}
	}
	if parsed.result_count == 0 {
		report_fail("--bench-report needs at least one --results path")
	}
	if parsed.save && parsed.no_baseline {
		report_fail("use only one of --save and --no-baseline")
	}

	passes := make([dynamic]bench_report.Pass_Result, 0, parsed.result_count, context.allocator)
	for path in parsed.results[:parsed.result_count] {
		data, read_ok := os.read_entire_file(path, context.allocator)
		if !read_ok {
			report_fail("could not read %s", path)
		}
		pass, parse_err := bench_report.parse_results(data)
		if parse_err != "" {
			report_fail("%s: %s", path, parse_err)
		}
		append(&passes, pass)
	}

	env := make(map[string]string)
	for entry in parsed.env[:parsed.env_count] {
		equals := strings.index_byte(entry, '=')
		if equals < 1 {
			report_fail("--env expects KEY=VALUE, got '%s'", entry)
		}
		env[entry[:equals]] = entry[equals + 1:]
	}
	identity := bench_report.Identity {
		machine = parsed.machine,
		git_rev = parsed.git_rev,
		odin_version = parsed.odin_version,
		git_dirty = parsed.git_dirty,
		fixture_path = parsed.fixture,
		fixture_sha256 = parsed.fixture_sha256,
		fixture_bytes = parsed.fixture_bytes,
		env = env,
	}
	records, problems := bench_report.aggregate(passes[:], identity, parsed.runner)
	baseline := bench_report.empty_baseline()
	had_baseline := false
	if !parsed.no_baseline && os.is_file(parsed.baseline) {
		data, read_ok := os.read_entire_file(parsed.baseline, context.allocator)
		if !read_ok {
			report_fail("could not read baseline %s", parsed.baseline)
		}
		loaded, load_err := bench_report.load_baseline(data)
		if load_err != "" {
			report_fail("%s: %s", parsed.baseline, load_err)
		}
		baseline = loaded
		had_baseline = len(baseline.cases) > 0
	}
	if !parsed.tolerance_set && baseline.tolerance_pct > 0 {
		parsed.tolerance = baseline.tolerance_pct
	}
	if !parsed.tail_set && baseline.tail_tolerance_pct > 0 {
		parsed.tail_tolerance = baseline.tail_tolerance_pct
	}

	merged := baseline
	saved := false
	if parsed.save {
		for record in records {
			merged = bench_report.merge_baseline(merged, record)
		}
		merged.updated = parsed.updated
		merged.tolerance_pct = parsed.tolerance
		merged.tail_tolerance_pct = parsed.tail_tolerance
		text := bench_report.baseline_text(merged)
		if write_err := os2.write_entire_file_from_string(parsed.baseline, text); write_err != nil {
			report_fail("could not write %s: %v", parsed.baseline, write_err)
		}
		saved = true
	}

	report: bench_report.Report
	if parsed.no_baseline {
		report = bench_report.report_only(records)
	} else {
		comparison := baseline
		if parsed.save && !had_baseline {
			comparison = merged
		}
		options := bench_report.Options {
			tolerance_pct = parsed.tolerance,
			tail_tolerance_pct = parsed.tail_tolerance,
			strict = !parsed.save,
			saving = parsed.save,
		}
		report = bench_report.compare(records, comparison, options)
	}
	if !parsed.json {
		for problem in problems {
			fmt.printf("bench: note: %s\n", problem)
		}
	}

	build := ""
	if len(records) > 0 {
		build = records[0].build
	}
	meta := bench_report.Summary_Meta {
		machine = parsed.machine,
		build = build,
		fixture = parsed.fixture,
		runner = parsed.runner,
		repeats = len(passes),
		tolerance = parsed.tolerance,
		tail_tolerance = parsed.tail_tolerance,
		baseline_path = parsed.baseline,
		saved = saved,
	}
	if parsed.json {
		fmt.println(bench_report.summary_json(report, meta))
	} else {
		fmt.print(bench_report.table_text(report))
		fmt.println()
		for warning in report.warnings {
			fmt.printf("bench: warning: %s\n", warning)
		}
		for failure in report.failures {
			fmt.printf("bench: %s\n", failure)
		}
		if saved {
			fmt.printf("bench: saved baseline %s\n", parsed.baseline)
		} else if parsed.no_baseline {
			fmt.printf("bench: baseline %s (not compared)\n", parsed.baseline)
		} else if !had_baseline {
			fmt.printf("bench: no baseline at %s; run with -Save to record one\n", parsed.baseline)
		}
		if report.failed {
			fmt.println("Result: FAIL")
		} else {
			fmt.println("Result: PASS")
		}
	}
	if report.failed {
		os.exit(1)
	}
}

report_value :: proc(args: []string, index: ^int, flag: string) -> string {
	if index^ >= len(args) {
		report_fail("%s needs a value", flag)
	}
	value := args[index^]
	index^ += 1
	return value
}

report_fail :: proc(format: string, args: ..any) {
	fmt.eprintf("bench-report: ")
	fmt.eprintf(format, ..args)
	fmt.eprintln()
	os.exit(2)
}
