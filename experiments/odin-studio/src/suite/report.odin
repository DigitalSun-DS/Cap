package suite

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:os/os2"
import "core:path/filepath"
import "core:sort"
import "core:strings"

import "../harness"

MAX_METRICS :: 32

Metric :: struct {
	name:  string,
	value: f64,
}

Outcome :: struct {
	tier:        int,
	ok:          bool,
	skipped:     bool,
	skip_reason: string,
	seconds:     f64,
	detail:      string,
	metrics:     [MAX_METRICS]Metric,
	count:       int,
}

Status :: enum {
	Pass,
	Fail,
	Skip,
}

Row_Result :: struct {
	name:        string,
	base:        string,
	args:        string,
	env:         []string,
	tier:        int,
	status:      Status,
	elapsed:     f64,
	has_elapsed: bool,
	measured:    string,
	limit:       string,
	details:     string,
	outcome:     Outcome,
	has_outcome: bool,
}

Summary :: struct {
	started:         string,
	machine:         string,
	studio:          string,
	build:           string,
	tier:            int,
	only:            string,
	gates:           string,
	fixture:         string,
	compare_fixture: string,
	project:         string,
	benchmarks:      string,
	out_dir:         string,
	results_path:    string,
}

parse_outcome :: proc(text: string) -> (Outcome, bool) {
	rest := text
	for line in strings.split_lines_iterator(&rest) {
		trimmed := strings.trim_space(line)
		if !strings.has_prefix(trimmed, "{\"test\":") {
			continue
		}
		value, err := json.parse_string(trimmed, json.Specification.JSON, false, context.temp_allocator)
		if err != .None {
			return {}, false
		}
		object, is_object := value.(json.Object)
		if !is_object {
			return {}, false
		}
		outcome: Outcome
		if field, found := object["ok"]; found {
			outcome.ok = json_boolean(field)
		}
		if field, found := object["seconds"]; found {
			outcome.seconds = json_number(field)
		}
		if field, found := object["tier"]; found {
			outcome.tier = int(json_number(field))
		}
		if field, found := object["detail"]; found {
			outcome.detail = json_text(field)
		}
		if field, found := object["skip"]; found {
			outcome.skipped = json_boolean(field)
		}
		if field, found := object["skip_reason"]; found {
			outcome.skip_reason = json_text(field)
		}
		if field, found := object["metrics"]; found {
			if metrics, is_metrics := field.(json.Object); is_metrics {
				for name, metric_value in metrics {
					if outcome.count >= MAX_METRICS {
						break
					}
					outcome.metrics[outcome.count] = {name = name, value = json_number(metric_value)}
					outcome.count += 1
				}
				sort_names(outcome.metrics[:outcome.count])
			}
		}
		return outcome, true
	}
	return {}, false
}

json_number :: proc(value: json.Value) -> f64 {
	#partial switch field in value {
	case json.Float:
		return f64(field)
	case json.Integer:
		return f64(field)
	case:
		return 0
	}
}

json_boolean :: proc(value: json.Value) -> bool {
	#partial switch field in value {
	case json.Boolean:
		return bool(field)
	case:
		return false
	}
}

json_text :: proc(value: json.Value) -> string {
	#partial switch field in value {
	case json.String:
		return string(field)
	case:
		return ""
	}
}

sort_names :: proc(metrics: []Metric) {
	sort.bubble_sort_proc(metrics, proc(a, b: Metric) -> int {
		return strings.compare(a.name, b.name)
	})
}

Env_Pair :: struct {
	key:   string,
	value: string,
}

env_pairs :: proc(env: []string) -> []Env_Pair {
	pairs := make([dynamic]Env_Pair, 0, len(env), context.temp_allocator)
	for entry in env {
		if key, value, ok := split_assignment(entry); ok {
			append(&pairs, Env_Pair{key = key, value = value})
		}
	}
	sort.bubble_sort_proc(pairs[:], proc(a, b: Env_Pair) -> int {
		return strings.compare(a.key, b.key)
	})
	return pairs[:]
}

format_measured :: proc(outcome: Outcome) -> string {
	if outcome.count == 0 {
		return "ok"
	}
	parts := make([dynamic]string, 0, outcome.count, context.temp_allocator)
	for index in 0 ..< outcome.count {
		metric := outcome.metrics[index]
		append(&parts, fmt.tprintf("%s=%s", metric.name, number_text(metric.value)))
	}
	return strings.join(parts[:], ", ", context.temp_allocator)
}

format_limit :: proc(row: Row, perf: bool) -> string {
	limits := make([dynamic]string, 0, 8, context.temp_allocator)
	for gate in row.gates {
		append(&limits, gate_label(gate))
	}
	if perf {
		for gate in row.perf_gates {
			append(&limits, gate_label(gate))
		}
	}
	if row.wall > 0 {
		append(&limits, fmt.tprintf("wall <= %s s", number_text(row.wall)))
	}
	if len(limits) == 0 {
		return "report only"
	}
	return strings.join(limits[:], ", ", context.temp_allocator)
}

gate_label :: proc(gate: harness.Gate) -> string {
	if gate.has_max {
		return fmt.tprintf("%s <= %s", gate.name, number_text(gate.max))
	}
	return fmt.tprintf("%s >= %s", gate.name, number_text(gate.min))
}

status_text :: proc(status: Status) -> string {
	switch status {
	case .Pass:
		return "PASS"
	case .Fail:
		return "FAIL"
	case .Skip:
		return "SKIP"
	}
	return "FAIL"
}

format_cell :: proc(text: string, width: int) -> string {
	if len(text) <= width {
		return text
	}
	if width <= 3 {
		return text[:width]
	}
	return fmt.tprintf("%s...", text[:width - 3])
}

table_lines :: proc(results: []Row_Result) -> []string {
	lines := make([dynamic]string, 0, len(results) + 2, context.temp_allocator)
	append(&lines, fmt.tprintf("%-14s %-6s %5s %-32s %-18s", "CHECK", "RESULT", "SEC", "MEASURED", "LIMIT"))
	append(&lines, fmt.tprintf("%-14s %-6s %5s %-32s %-18s", "--------------", "------", "-----", "--------------------------------", "------------------"))
	for result in results {
		seconds := "-"
		if result.has_elapsed {
			seconds = fmt.tprintf("%.1f", result.elapsed)
		}
		append(
			&lines,
			fmt.tprintf(
				"%-14s %-6s %5s %-32s %-18s",
				format_cell(result.name, 14),
				status_text(result.status),
				seconds,
				format_cell(result.measured, 32),
				format_cell(result.limit, 18),
			),
		)
	}
	return lines[:]
}

metrics_lines :: proc(results: []Row_Result) -> []string {
	lines := make([dynamic]string, 0, len(results) + 1, context.temp_allocator)
	has_metrics := false
	for result in results {
		if result.has_outcome && result.outcome.count > 0 {
			has_metrics = true
			break
		}
	}
	if !has_metrics {
		return lines[:]
	}
	append(&lines, "Metrics:")
	for result in results {
		if !result.has_outcome || result.outcome.count == 0 {
			continue
		}
		append(&lines, fmt.tprintf("  %s: %s", result.name, format_measured(result.outcome)))
	}
	return lines[:]
}

write_summary :: proc(path: string, header: Summary, results: []Row_Result, caveat: string, ok: bool) {
	builder := strings.builder_make(context.temp_allocator)
	defer strings.builder_destroy(&builder)

	line :: proc(builder: ^strings.Builder, text: string) {
		strings.write_string(builder, text)
		strings.write_byte(builder, '\n')
	}

	line(&builder, "Cap Studio headless checks")
	line(&builder, fmt.tprintf("Started: %s", header.started))
	line(&builder, fmt.tprintf("Machine: %s", header.machine))
	line(&builder, fmt.tprintf("Studio: %s", header.studio))
	if header.build != "" {
		line(&builder, fmt.tprintf("Build: %s", header.build))
	}
	line(&builder, fmt.tprintf("Tier: %d", header.tier))
	line(&builder, fmt.tprintf("Only: %s", header.only == "" ? "all in tier" : header.only))
	line(&builder, fmt.tprintf("Gates: %s", header.gates))
	line(&builder, fmt.tprintf("Fixture: %s", header.fixture))
	if !strings.equal_fold(header.compare_fixture, header.fixture) {
		line(&builder, fmt.tprintf("Compare fixture: %s", header.compare_fixture))
	}
	line(&builder, fmt.tprintf("Project: %s", header.project == "" ? "none (fixture)" : header.project))
	line(&builder, fmt.tprintf("Benchmarks: %s", header.benchmarks))
	line(&builder, "Thresholds: registry baseline (src/harness/thresholds.odin)")
	line(&builder, "")
	for row in table_lines(results) {
		line(&builder, row)
	}
	line(&builder, "")
	metrics := metrics_lines(results)
	for metric_line in metrics {
		line(&builder, metric_line)
	}
	if len(metrics) > 0 {
		line(&builder, "")
	}
	line(&builder, "Details:")
	details := 0
	for result in results {
		if result.details == "" {
			continue
		}
		line(&builder, fmt.tprintf("  %s %s: %s", status_text(result.status), result.name, result.details))
		details += 1
	}
	if details == 0 {
		line(&builder, "  none")
	}
	line(&builder, "")
	line(&builder, "Logs:")
	logs := log_names(header.out_dir)
	if len(logs) == 0 {
		line(&builder, "  none")
	}
	for name in logs {
		line(&builder, fmt.tprintf("  %s", name))
	}
	line(&builder, "")
	if header.results_path != "" {
		line(&builder, fmt.tprintf("Results: %s", header.results_path))
	}
	line(&builder, fmt.tprintf("Caveat: %s", caveat))
	skips := skip_count(results)
	if skips > 0 {
		line(&builder, fmt.tprintf("Overall: %s (%d skipped)", ok ? "PASS" : "FAIL", skips))
	} else {
		line(&builder, fmt.tprintf("Overall: %s", ok ? "PASS" : "FAIL"))
	}

	text := strings.to_string(builder)
	if err := os2.write_entire_file_from_string(path, text); err != nil {
		fmt.eprintfln("suite: could not write %s: %v", path, err)
	}
}

skip_count :: proc(results: []Row_Result) -> int {
	count := 0
	for result in results {
		if result.status == .Skip {
			count += 1
		}
	}
	return count
}

log_names :: proc(dir: string) -> []string {
	handle, open_err := os.open(dir)
	if open_err != nil {
		return nil
	}
	defer os.close(handle)

	entries, read_err := os.read_dir(handle, -1, context.temp_allocator)
	if read_err != nil {
		return nil
	}
	names := make([dynamic]string, 0, 8, context.temp_allocator)
	for entry in entries {
		if entry.is_dir || !strings.has_suffix(entry.name, ".log") {
			continue
		}
		append(&names, entry.name)
	}
	sort.bubble_sort_proc(names[:], proc(a, b: string) -> int {
		return strings.compare(a, b)
	})
	return names[:]
}

write_json :: proc(builder: ^strings.Builder, header: Summary, results: []Row_Result, ok: bool) {
	strings.write_string(builder, "{\"overall\":")
	strings.write_string(builder, ok ? "\"PASS\"" : "\"FAIL\"")
	strings.write_string(builder, ",\"run_dir\":")
	harness.json_escape(builder, header.out_dir)
	strings.write_string(builder, ",\"tier\":")
	fmt.sbprintf(builder, "%d", header.tier)
	strings.write_string(builder, ",\"fixture\":")
	harness.json_escape(builder, header.fixture)
	strings.write_string(builder, ",\"compare_fixture\":")
	harness.json_escape(builder, header.compare_fixture)
	strings.write_string(builder, ",\"machine\":")
	harness.json_escape(builder, header.machine)
	strings.write_string(builder, ",\"started\":")
	harness.json_escape(builder, header.started)
	strings.write_string(builder, ",\"build\":")
	harness.json_escape(builder, header.build)
	strings.write_string(builder, ",\"only\":")
	harness.json_escape(builder, header.only)
	strings.write_string(builder, ",\"gates\":")
	harness.json_escape(builder, header.gates)
	strings.write_string(builder, ",\"project\":")
	harness.json_escape(builder, header.project)
	strings.write_string(builder, ",\"rows\":[")
	for result, index in results {
		if index > 0 {
			strings.write_byte(builder, ',')
		}
		strings.write_string(builder, "{\"name\":")
		harness.json_escape(builder, result.name)
		strings.write_string(builder, ",\"base\":")
		harness.json_escape(builder, result.base)
		strings.write_string(builder, ",\"status\":")
		harness.json_escape(builder, status_text(result.status))
		reported_tier := result.has_outcome ? result.outcome.tier : result.tier
		fmt.sbprintf(builder, ",\"tier\":%d,\"ok\":%v", reported_tier, result.status == .Pass)
		strings.write_string(builder, ",\"wall_seconds\":")
		if result.has_elapsed {
			fmt.sbprintf(builder, "%.3f", result.elapsed)
		} else {
			strings.write_string(builder, "null")
		}
		strings.write_string(builder, ",\"seconds\":")
		if result.has_outcome {
			fmt.sbprintf(builder, "%.3f", result.outcome.seconds)
		} else {
			strings.write_string(builder, "null")
		}
		strings.write_string(builder, ",\"measured\":")
		harness.json_escape(builder, result.measured)
		strings.write_string(builder, ",\"limit\":")
		harness.json_escape(builder, result.limit)
		strings.write_string(builder, ",\"details\":")
		harness.json_escape(builder, result.details)
		strings.write_string(builder, ",\"args\":")
		harness.json_escape(builder, result.args)
		strings.write_string(builder, ",\"env\":{")
		pairs := env_pairs(result.env)
		for pair, pair_index in pairs {
			if pair_index > 0 {
				strings.write_byte(builder, ',')
			}
			harness.json_escape(builder, pair.key)
			strings.write_byte(builder, ':')
			harness.json_escape(builder, pair.value)
		}
		strings.write_string(builder, "}")
		strings.write_string(builder, ",\"metrics\":{")
		if result.has_outcome {
			for metric_index in 0 ..< result.outcome.count {
				if metric_index > 0 {
					strings.write_byte(builder, ',')
				}
				harness.json_escape(builder, result.outcome.metrics[metric_index].name)
				fmt.sbprintf(builder, ":%.6f", result.outcome.metrics[metric_index].value)
			}
		}
		strings.write_string(builder, "},\"log\":")
		harness.json_escape(builder, filepath.join({header.out_dir, fmt.tprintf("%s.out.log", result.name)}, context.temp_allocator) or_else "")
		strings.write_byte(builder, '}')
	}
	strings.write_string(builder, "]}")
}
