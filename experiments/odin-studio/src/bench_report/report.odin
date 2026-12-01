package bench_report

import "core:encoding/json"
import "core:fmt"
import "core:sort"
import "core:strings"

import "../harness"

DEFAULT_TOLERANCE_PCT :: 30.0
DEFAULT_TAIL_TOLERANCE_PCT :: 60.0
BASELINE_SCHEMA :: 2

Metric_Record :: struct {
	median: f64,
	min:    f64,
	max:    f64,
	count:  int,
}

Case_Record :: struct {
	name:           string,
	base:           string,
	runner:         string,
	status:         string,
	build:          string,
	machine:        string,
	fixture_path:   string,
	fixture_sha256: string,
	fixture_bytes:  int,
	args:           string,
	backend:        string,
	git_rev:        string,
	odin_version:   string,
	git_dirty:      bool,
	env:            map[string]string,
	repeats:        int,
	limit:          string,
	metrics:        map[string]Metric_Record,
}

Baseline :: struct {
	schema:             int,
	updated:            string,
	tolerance_pct:      f64,
	tail_tolerance_pct: f64,
	cases:              map[string]Case_Record,
}

Case_Sample :: struct {
	name:    string,
	base:    string,
	status:  string,
	limit:   string,
	args:    string,
	env:     map[string]string,
	metrics: map[string]f64,
}

Pass_Result :: struct {
	machine: string,
	build:   string,
	fixture: string,
	overall: string,
	rows:    []Case_Sample,
}

Identity :: struct {
	machine:        string,
	git_rev:        string,
	odin_version:   string,
	git_dirty:      bool,
	fixture_path:   string,
	fixture_sha256: string,
	fixture_bytes:  int,
	env:            map[string]string,
}

Options :: struct {
	tolerance_pct:      f64,
	tail_tolerance_pct: f64,
	strict:             bool,
	saving:             bool,
}

Verdict_Status :: enum u8 {
	Ok,
	Improved,
	Regressed,
	Info,
	Incomparable,
	No_Baseline,
	Missing_Metric,
	New_Metric,
	Unclassified,
	Skipped,
	Failed,
}

Verdict :: struct {
	case_key:  string,
	case_name: string,
	metric:    string,
	status:    Verdict_Status,
	current:   Metric_Record,
	baseline:  Metric_Record,
	delta_pct: f64,
	message:   string,
	limit:     string,
}

Report :: struct {
	verdicts: []Verdict,
	records:  []Case_Record,
	warnings: []string,
	failures: []string,
	failed:   bool,
}

Raw_Row :: struct {
	name:    string             `json:"name"`,
	base:    string             `json:"base"`,
	status:  string             `json:"status"`,
	limit:   string             `json:"limit"`,
	args:    string             `json:"args"`,
	env:     map[string]string  `json:"env"`,
	metrics: map[string]f64     `json:"metrics"`,
}

Raw_Results :: struct {
	machine: string     `json:"machine"`,
	build:   string     `json:"build"`,
	fixture: string     `json:"fixture"`,
	overall: string     `json:"overall"`,
	rows:    []Raw_Row `json:"rows"`,
}

Raw_Metric :: struct {
	median: f64 `json:"median"`,
	min:    f64 `json:"min"`,
	max:    f64 `json:"max"`,
	count:  int `json:"count"`,
}

Raw_Case_V2 :: struct {
	name:           string                `json:"name"`,
	base:           string                `json:"base"`,
	runner:         string                `json:"runner"`,
	status:         string                `json:"status"`,
	build:          string                `json:"build"`,
	machine:        string                `json:"machine"`,
	fixture_path:   string                `json:"fixture_path"`,
	fixture_sha256: string                `json:"fixture_sha256"`,
	fixture_bytes:  int                   `json:"fixture_bytes"`,
	args:           string                `json:"args"`,
	backend:        string                `json:"backend"`,
	git_rev:        string                `json:"git_rev"`,
	odin_version:   string                `json:"odin_version"`,
	git_dirty:      bool                  `json:"git_dirty"`,
	env:            map[string]string     `json:"env"`,
	repeats:        int                   `json:"repeats"`,
	limit:          string                `json:"limit"`,
	metrics:        map[string]Raw_Metric `json:"metrics"`,
}

Raw_Defaults_V2 :: struct {
	tolerance_pct:      f64 `json:"tolerance_pct"`,
	tail_tolerance_pct: f64 `json:"tail_tolerance_pct"`,
}

Raw_Baseline_V2 :: struct {
	schema:   int                     `json:"schema"`,
	updated:  string                  `json:"updated"`,
	defaults: Raw_Defaults_V2         `json:"defaults"`,
	cases:    map[string]Raw_Case_V2  `json:"cases"`,
}

Raw_Baseline_V1 :: struct {
	machine:            string                      `json:"machine"`,
	updated:            string                      `json:"updated"`,
	fixture:            string                      `json:"fixture"`,
	fixture_sha256:     string                      `json:"fixture_sha256"`,
	build:              string                      `json:"build"`,
	env:                string                      `json:"env"`,
	tolerance_pct:      f64                         `json:"tolerance_pct"`,
	tail_tolerance_pct: f64                         `json:"tail_tolerance_pct"`,
	cases:              map[string]map[string]f64   `json:"cases"`,
}

empty_baseline :: proc() -> Baseline {
	return {
		schema = BASELINE_SCHEMA,
		tolerance_pct = DEFAULT_TOLERANCE_PCT,
		tail_tolerance_pct = DEFAULT_TAIL_TOLERANCE_PCT,
		cases = make(map[string]Case_Record, context.temp_allocator),
	}
}

parse_results :: proc(data: []u8) -> (result: Pass_Result, err: string) {
	raw: Raw_Results
	if unmarshal_err := json.unmarshal(data, &raw, json.DEFAULT_SPECIFICATION, context.temp_allocator); unmarshal_err != nil {
		return {}, fmt.tprintf("results: %v", unmarshal_err)
	}
	if raw.rows == nil {
		return {}, "results: no rows"
	}
	rows := make([]Case_Sample, len(raw.rows), context.temp_allocator)
	for row, index in raw.rows {
		env := row.env
		if env == nil {
			env = make(map[string]string, context.temp_allocator)
		}
		metrics := row.metrics
		if metrics == nil {
			metrics = make(map[string]f64, context.temp_allocator)
		}
		rows[index] = {
			name = row.name,
			base = row.base,
			status = row.status,
			limit = row.limit,
			args = row.args,
			env = env,
			metrics = metrics,
		}
	}
	return {
		machine = raw.machine,
		build = raw.build,
		fixture = raw.fixture,
		overall = raw.overall,
		rows = rows,
	}, ""
}

Accumulator :: struct {
	record: Case_Record,
	values: map[string][dynamic]f64,
	order:  [dynamic]string,
	seen:   int,
}

aggregate :: proc(passes: []Pass_Result, identity: Identity, runner: string) -> (records: []Case_Record, problems: []string) {
	accumulators := make([dynamic]Accumulator, 0, 8, context.temp_allocator)
	index_of := make(map[string]int, context.temp_allocator)
	issues := make([dynamic]string, 0, 4, context.temp_allocator)

	for pass, pass_index in passes {
		if pass_index > 0 {
			first := passes[0]
			if pass.machine != "" && first.machine != "" && pass.machine != first.machine {
				append(&issues, fmt.tprintf("pass %d machine is '%s', not '%s'", pass_index + 1, pass.machine, first.machine))
			}
			if pass.build != "" && first.build != "" && build_mode(pass.build) != build_mode(first.build) {
				append(&issues, fmt.tprintf("pass %d build is '%s', not '%s'", pass_index + 1, pass.build, first.build))
			}
		}
		for row in pass.rows {
			index, known := index_of[row.name]
			if !known {
				index = len(accumulators)
				index_of[row.name] = index
				append(&accumulators, Accumulator {
					record = {
						name = row.name,
						base = row.base,
						runner = runner,
						status = row.status,
						build = build_mode(pass.build),
						machine = identity.machine,
						fixture_path = identity.fixture_path,
						fixture_sha256 = identity.fixture_sha256,
						fixture_bytes = identity.fixture_bytes,
						args = row.args,
						git_rev = identity.git_rev,
						odin_version = identity.odin_version,
						git_dirty = identity.git_dirty,
						env = clone_env(identity.env),
						limit = row.limit,
						metrics = make(map[string]Metric_Record, context.temp_allocator),
					},
					values = make(map[string][dynamic]f64, context.temp_allocator),
				})
			}
			acc := &accumulators[index]
			acc.seen += 1
			if acc.record.name == "" {
				acc.record.name = row.name
			}
			if acc.record.base == "" {
				acc.record.base = row.base
			}
			if acc.record.status == "" {
				acc.record.status = row.status
			} else if row.status != "" && !strings.equal_fold(acc.record.status, row.status) {
				append(&issues, fmt.tprintf("%s status changed between passes: '%s' then '%s'", row.name, acc.record.status, row.status))
				if strings.equal_fold(row.status, "FAIL") || strings.equal_fold(row.status, "SKIP") {
					acc.record.status = row.status
				}
			}
			if acc.record.build == "" {
				acc.record.build = build_mode(pass.build)
			}
			if acc.record.machine == "" {
				acc.record.machine = identity.machine
			}
			if row.args != "" && acc.record.args != "" && row.args != acc.record.args {
				append(&issues, fmt.tprintf("%s args changed between passes: '%s' then '%s'", row.name, acc.record.args, row.args))
			}
			if acc.record.args == "" {
				acc.record.args = row.args
			}
			if row.limit != "" && acc.record.limit != "" && row.limit != acc.record.limit {
				append(&issues, fmt.tprintf("%s limit changed between passes", row.name))
			}
			if acc.record.limit == "" {
				acc.record.limit = row.limit
			}
			for key, value in row.env {
				if existing, has := acc.record.env[key]; has && existing != value {
					append(&issues, fmt.tprintf("%s env %s changed between passes: '%s' then '%s'", row.name, key, existing, value))
				}
				acc.record.env[key] = value
			}
			for name, value in row.metrics {
				values, has := acc.values[name]
				if !has {
					values = make([dynamic]f64, 0, len(passes), context.temp_allocator)
					append(&acc.order, name)
				}
				append(&values, value)
				acc.values[name] = values
			}
		}
	}

	result := make([]Case_Record, len(accumulators), context.temp_allocator)
	for acc, index in accumulators {
		record := acc.record
		record.repeats = acc.seen
		for name in acc.order {
			values := acc.values[name]
			if len(values) == 0 {
				continue
			}
			record.metrics[name] = metric_record(values[:])
		}
		record.backend = derive_backend(record.metrics)
		result[index] = record
	}
	sort_records(result)
	problems = issues[:]
	return result, problems
}

metric_record :: proc(values: []f64) -> Metric_Record {
	if len(values) == 0 {
		return {}
	}
	low := values[0]
	high := values[0]
	for value in values {
		if value < low {
			low = value
		}
		if value > high {
			high = value
		}
	}
	return {median = median(values), min = low, max = high, count = len(values)}
}

median :: proc(values: []f64) -> f64 {
	if len(values) == 0 {
		return 0
	}
	sorted := make([]f64, len(values), context.temp_allocator)
	copy(sorted, values)
	sort.quick_sort_proc(sorted, proc(a, b: f64) -> int {
		if a < b {
			return -1
		}
		if a > b {
			return 1
		}
		return 0
	})
	count := len(sorted)
	if count % 2 == 1 {
		return sorted[count / 2]
	}
	return (sorted[count / 2 - 1] + sorted[count / 2]) / 2
}

derive_backend :: proc(metrics: map[string]Metric_Record) -> string {
	mf, has_mf := metrics["backend_mf"]
	ffmpeg, has_ffmpeg := metrics["backend_ffmpeg"]
	if has_mf && mf.median >= 0.5 {
		return "mf"
	}
	if has_ffmpeg && ffmpeg.median >= 0.5 {
		return "ffmpeg"
	}
	if has_mf || has_ffmpeg {
		return "none"
	}
	return ""
}

case_key :: proc(name, runner: string) -> string {
	if runner == "" {
		return name
	}
	return strings.concatenate({name, "/", runner}, context.temp_allocator)
}

build_mode :: proc(text: string) -> string {
	trimmed := strings.trim_space(text)
	if split := strings.index_byte(trimmed, ' '); split >= 0 {
		return trimmed[:split]
	}
	return trimmed
}

clone_env :: proc(source: map[string]string) -> map[string]string {
	result := make(map[string]string, context.temp_allocator)
	for key, value in source {
		result[key] = value
	}
	return result
}

sort_records :: proc(records: []Case_Record) {
	sort.bubble_sort_proc(records, proc(a, b: Case_Record) -> int {
		return strings.compare(a.name, b.name)
	})
}

sorted_metric_names :: proc(metrics: map[string]Metric_Record) -> []string {
	names := make([dynamic]string, 0, len(metrics), context.temp_allocator)
	for name in metrics {
		append(&names, name)
	}
	sort.bubble_sort_proc(names[:], proc(a, b: string) -> int {
		return strings.compare(a, b)
	})
	return names[:]
}

sorted_env_names :: proc(env: map[string]string) -> []string {
	names := make([dynamic]string, 0, len(env), context.temp_allocator)
	for name in env {
		append(&names, name)
	}
	sort.bubble_sort_proc(names[:], proc(a, b: string) -> int {
		return strings.compare(a, b)
	})
	return names[:]
}

sorted_case_names :: proc(cases: map[string]Case_Record) -> []string {
	names := make([dynamic]string, 0, len(cases), context.temp_allocator)
	for name in cases {
		append(&names, name)
	}
	sort.bubble_sort_proc(names[:], proc(a, b: string) -> int {
		return strings.compare(a, b)
	})
	return names[:]
}

env_problem :: proc(key, current, baseline: string) -> string {
	return fmt.tprintf("env %s: baseline '%s' current '%s'", key, baseline, current)
}

identity_problems :: proc(current, baseline: Case_Record) -> []string {
	problems := make([dynamic]string, 0, 4, context.temp_allocator)
	if current.runner != "" && baseline.runner != "" && current.runner != baseline.runner {
		append(&problems, fmt.tprintf("runner differs: baseline '%s' current '%s'", baseline.runner, current.runner))
	}
	if current.fixture_sha256 != "" && baseline.fixture_sha256 != "" && current.fixture_sha256 != baseline.fixture_sha256 {
		append(&problems, "fixture hash differs")
	}
	if current.args != "" && baseline.args != "" && current.args != baseline.args {
		append(&problems, fmt.tprintf("args differ: baseline '%s' current '%s'", baseline.args, current.args))
	}
	for key, value in baseline.env {
		if current_value, has := current.env[key]; !has {
			append(&problems, fmt.tprintf("env %s is missing (baseline '%s')", key, value))
		} else if current_value != value {
			append(&problems, env_problem(key, current_value, value))
		}
	}
	for key, value in current.env {
		if _, has := baseline.env[key]; !has {
			append(&problems, fmt.tprintf("env %s is new (current '%s')", key, value))
		}
	}
	if current.backend != "" && baseline.backend != "" && current.backend != baseline.backend {
		append(&problems, fmt.tprintf("backend differs: baseline '%s' current '%s'", baseline.backend, current.backend))
	}
	current_build := build_mode(current.build)
	baseline_build := build_mode(baseline.build)
	if current_build != "" && baseline_build != "" && current_build != baseline_build {
		append(&problems, fmt.tprintf("build mode differs: baseline '%s' current '%s'", baseline_build, current_build))
	}
	return problems[:]
}

evaluate :: proc(
	spec: Metric_Spec,
	baseline: Metric_Record,
	current: Metric_Record,
	tolerance_pct, tail_tolerance_pct: f64,
) -> (status: Verdict_Status, delta_pct: f64) {
	if spec.direction == .None {
		return .Info, 0
	}
	baseline_value := spec.absolute_value ? abs(baseline.median) : baseline.median
	current_value := spec.absolute_value ? abs(current.median) : current.median
	low := spec.absolute_value ? abs(baseline.min) : baseline.min
	high := spec.absolute_value ? abs(baseline.max) : baseline.max
	if low > high {
		low, high = high, low
	}
	if baseline_value != 0 {
		delta_pct = (current_value - baseline_value) / abs(baseline_value) * 100
	}
	if current_value >= low && current_value <= high {
		return .Ok, delta_pct
	}
	delta_abs := current_value - baseline_value
	switch spec.scale {
	case .Absolute:
		switch spec.direction {
		case .Lower:
			if delta_abs > spec.floor {
				return .Regressed, delta_pct
			}
			if delta_abs < 0 {
				return .Improved, delta_pct
			}
		case .Higher:
			if -delta_abs > spec.floor {
				return .Regressed, delta_pct
			}
			if delta_abs > 0 {
				return .Improved, delta_pct
			}
		case .None:
		}
	case .Percent, .Tail:
		allowed_pct := spec.tolerance_pct
		if allowed_pct <= 0 {
			allowed_pct = spec.scale == .Tail ? tail_tolerance_pct : tolerance_pct
		}
		allowed_abs := max(abs(baseline_value) * allowed_pct / 100, spec.floor)
		switch spec.direction {
		case .Lower:
			if delta_abs > allowed_abs {
				return .Regressed, delta_pct
			}
			if delta_abs < -allowed_abs {
				return .Improved, delta_pct
			}
		case .Higher:
			if -delta_abs > allowed_abs {
				return .Regressed, delta_pct
			}
			if delta_abs > allowed_abs {
				return .Improved, delta_pct
			}
		case .None:
		}
	}
	return .Ok, delta_pct
}

compare :: proc(records: []Case_Record, baseline: Baseline, options: Options) -> Report {
	report := Report {
		records = records,
	}
	verdicts := make([dynamic]Verdict, 0, 32, context.temp_allocator)
	warnings := make([dynamic]string, 0, 8, context.temp_allocator)
	failures := make([dynamic]string, 0, 8, context.temp_allocator)

	for record in records {
		key := case_key(record.name, record.runner)
		if strings.equal_fold(record.status, "SKIP") || strings.equal_fold(record.status, "SKIPPED") {
			message := fmt.tprintf("%s was skipped; there is no measurement to compare", key)
			append(&verdicts, Verdict {
				case_key = key,
				case_name = record.name,
				status = .Skipped,
				message = message,
				limit = record.limit,
			})
			if options.strict {
				append(&failures, message)
			} else {
				append(&warnings, message)
			}
			continue
		}
		if strings.equal_fold(record.status, "FAIL") {
			message := fmt.tprintf("%s failed its gates; there is no usable measurement", key)
			append(&verdicts, Verdict {
				case_key = key,
				case_name = record.name,
				status = .Failed,
				message = message,
				limit = record.limit,
			})
			if options.strict {
				append(&failures, message)
			} else {
				append(&warnings, message)
			}
			continue
		}
		if len(record.metrics) == 0 {
			message := fmt.tprintf("%s produced no metrics", key)
			append(&verdicts, Verdict {
				case_key = key,
				case_name = record.name,
				status = .Missing_Metric,
				message = message,
				limit = record.limit,
			})
			if options.strict {
				append(&failures, message)
			} else {
				append(&warnings, message)
			}
			continue
		}
		baseline_case, found := baseline.cases[key]
		if !found {
			if legacy, legacy_found := baseline.cases[record.name]; legacy_found {
				baseline_case = legacy
				found = true
			}
		}
		if !found {
			if options.saving {
				append(&verdicts, Verdict {
					case_key = key,
					case_name = record.name,
					status = .New_Metric,
					limit = record.limit,
					message = "no previous baseline; saved",
				})
				for name in sorted_metric_names(record.metrics) {
					append(&verdicts, Verdict {
						case_key = key,
						case_name = record.name,
						metric = name,
						status = .Info,
						current = record.metrics[name],
						limit = record.limit,
					})
				}
				continue
			}
			message := fmt.tprintf("no baseline for %s; run with -Save", key)
			append(&verdicts, Verdict {
				case_key = key,
				case_name = record.name,
				status = .No_Baseline,
				message = message,
				limit = record.limit,
			})
			if options.strict {
				append(&failures, message)
			} else {
				append(&warnings, message)
			}
			continue
		}

		if baseline_case.machine != "" && record.machine != "" && baseline_case.machine != record.machine {
			append(&warnings, fmt.tprintf("%s baseline machine is '%s', not '%s'; deltas are advisory", key, baseline_case.machine, record.machine))
		}
		if record.repeats < 2 {
			append(&warnings, fmt.tprintf("%s has one repeat; the baseline has no noise range", key))
		}
		if record.odin_version != "" && baseline_case.odin_version != "" && record.odin_version != baseline_case.odin_version {
			append(&warnings, fmt.tprintf("%s odin version differs: baseline '%s' current '%s'; deltas may not be comparable", key, baseline_case.odin_version, record.odin_version))
		}
		problems := identity_problems(record, baseline_case)
		if len(problems) > 0 {
			message := strings.join(problems[:], "; ", context.temp_allocator)
			append(&verdicts, Verdict {
				case_key = key,
				case_name = record.name,
				status = .Incomparable,
				message = message,
				limit = record.limit,
			})
			if options.strict {
				append(&failures, fmt.tprintf("%s is incomparable: %s", key, message))
			} else {
				append(&warnings, fmt.tprintf("%s is incomparable: %s", key, message))
			}
			continue
		}

		for name in sorted_metric_names(record.metrics) {
			current := record.metrics[name]
			baseline_metric, has_baseline := baseline_case.metrics[name]
			spec, classified := metric_spec(name)
			if !has_baseline {
				append(&verdicts, Verdict {
					case_key = key,
					case_name = record.name,
					metric = name,
					status = .New_Metric,
					current = current,
					limit = record.limit,
					message = "no baseline metric; recorded only",
				})
				if !options.saving {
					append(&warnings, fmt.tprintf("%s/%s has no baseline", key, name))
				}
				continue
			}
			if !classified {
				append(&verdicts, Verdict {
					case_key = key,
					case_name = record.name,
					metric = name,
					status = .Unclassified,
					current = current,
					baseline = baseline_metric,
					limit = record.limit,
					message = "no metric spec; recorded only",
				})
				append(&warnings, fmt.tprintf("%s/%s has no metric spec (add it to src/bench_report)", key, name))
				continue
			}
			status, delta := evaluate(spec, baseline_metric, current, options.tolerance_pct, options.tail_tolerance_pct)
			verdict := Verdict {
				case_key = key,
				case_name = record.name,
				metric = name,
				status = status,
				current = current,
				baseline = baseline_metric,
				delta_pct = delta,
				limit = record.limit,
			}
			if status == .Regressed {
				message := ""
				if spec.scale == .Absolute {
					message = fmt.tprintf("%s/%s regressed by %.3f (median %.3f vs baseline %.3f)", key, name, current.median - baseline_metric.median, current.median, baseline_metric.median)
				} else {
					message = fmt.tprintf("%s/%s regressed %.1f%% (median %.3f vs baseline %.3f)", key, name, delta, current.median, baseline_metric.median)
				}
				if options.saving {
					append(&warnings, message)
				} else {
					append(&failures, message)
				}
			}
			append(&verdicts, verdict)
		}

		for name in sorted_metric_names(baseline_case.metrics) {
			if _, has := record.metrics[name]; has {
				continue
			}
			spec, _ := metric_spec(name)
			if spec.direction != .None {
				message := fmt.tprintf("%s/%s is missing from this run", key, name)
				if options.saving {
					append(&warnings, message)
				} else {
					append(&failures, message)
				}
				append(&verdicts, Verdict {
					case_key = key,
					case_name = record.name,
					metric = name,
					status = .Missing_Metric,
					baseline = baseline_case.metrics[name],
					message = message,
					limit = record.limit,
				})
			} else {
				append(&warnings, fmt.tprintf("%s/%s was in the baseline but not this run", key, name))
			}
		}
	}

	sort_verdicts(verdicts[:])
	report.verdicts = verdicts[:]
	report.warnings = warnings[:]
	report.failures = failures[:]
	report.failed = len(failures) > 0
	return report
}

sort_verdicts :: proc(verdicts: []Verdict) {
	sort.bubble_sort_proc(verdicts, proc(a, b: Verdict) -> int {
		if compared := strings.compare(a.case_key, b.case_key); compared != 0 {
			return compared
		}
		return strings.compare(a.metric, b.metric)
	})
}

report_only :: proc(records: []Case_Record) -> Report {
	verdicts := make([dynamic]Verdict, 0, 32, context.temp_allocator)
	for record in records {
		if strings.equal_fold(record.status, "FAIL") {
			append(&verdicts, Verdict {
				case_key = case_key(record.name, record.runner),
				case_name = record.name,
				status = .Failed,
				message = "case failed its gates",
				limit = record.limit,
			})
			continue
		}
		if strings.equal_fold(record.status, "SKIP") || strings.equal_fold(record.status, "SKIPPED") || len(record.metrics) == 0 {
			append(&verdicts, Verdict {
				case_key = case_key(record.name, record.runner),
				case_name = record.name,
				status = .Skipped,
				message = "no measurement",
				limit = record.limit,
			})
			continue
		}
		for name in sorted_metric_names(record.metrics) {
			metric := record.metrics[name]
			append(&verdicts, Verdict {
				case_key = case_key(record.name, record.runner),
				case_name = record.name,
				metric = name,
				status = .Info,
				current = metric,
				limit = record.limit,
			})
		}
	}
	sort_verdicts(verdicts[:])
	return {verdicts = verdicts[:], records = records}
}

status_name :: proc(status: Verdict_Status) -> string {
	switch status {
	case .Ok:
		return "ok"
	case .Improved:
		return "improved"
	case .Regressed:
		return "REGRESSED"
	case .Info:
		return "info"
	case .Incomparable:
		return "INCOMPARABLE"
	case .No_Baseline:
		return "NO BASELINE"
	case .Missing_Metric:
		return "MISSING"
	case .New_Metric:
		return "new"
	case .Unclassified:
		return "UNCLASSIFIED"
	case .Skipped:
		return "SKIP"
	case .Failed:
		return "FAILED"
	}
	return "ok"
}

load_baseline :: proc(data: []u8) -> (baseline: Baseline, err: string) {
	root: json.Value
	if unmarshal_err := json.unmarshal(data, &root, json.DEFAULT_SPECIFICATION, context.temp_allocator); unmarshal_err != nil {
		return empty_baseline(), fmt.tprintf("baseline: %v", unmarshal_err)
	}
	schema := 1
	if object, is_object := root.(json.Object); is_object {
		if value, has := object["schema"]; has {
			if number, is_number := value.(json.Integer); is_number {
				schema = int(number)
			}
		}
	}
	if schema >= BASELINE_SCHEMA {
		raw: Raw_Baseline_V2
		if unmarshal_err := json.unmarshal(data, &raw, json.DEFAULT_SPECIFICATION, context.temp_allocator); unmarshal_err != nil {
			return empty_baseline(), fmt.tprintf("baseline: %v", unmarshal_err)
		}
		baseline = empty_baseline()
		baseline.updated = raw.updated
		if raw.defaults.tolerance_pct > 0 {
			baseline.tolerance_pct = raw.defaults.tolerance_pct
		}
		if raw.defaults.tail_tolerance_pct > 0 {
			baseline.tail_tolerance_pct = raw.defaults.tail_tolerance_pct
		}
		for key, raw_case in raw.cases {
			record := Case_Record {
				name = raw_case.name,
				base = raw_case.base,
				runner = raw_case.runner,
				status = raw_case.status,
				build = raw_case.build,
				machine = raw_case.machine,
				fixture_path = raw_case.fixture_path,
				fixture_sha256 = raw_case.fixture_sha256,
				fixture_bytes = raw_case.fixture_bytes,
				args = raw_case.args,
				backend = raw_case.backend,
				git_rev = raw_case.git_rev,
				odin_version = raw_case.odin_version,
				git_dirty = raw_case.git_dirty,
				env = raw_case.env,
				repeats = raw_case.repeats,
				limit = raw_case.limit,
				metrics = make(map[string]Metric_Record, context.temp_allocator),
			}
			if record.name == "" {
				record.name = key
			}
			if record.env == nil {
				record.env = make(map[string]string, context.temp_allocator)
			}
			for name, metric in raw_case.metrics {
				record.metrics[name] = {median = metric.median, min = metric.min, max = metric.max, count = metric.count}
			}
			baseline.cases[key] = record
		}
		return baseline, ""
	}

	raw: Raw_Baseline_V1
	if unmarshal_err := json.unmarshal(data, &raw, json.DEFAULT_SPECIFICATION, context.temp_allocator); unmarshal_err != nil {
		return empty_baseline(), fmt.tprintf("baseline: %v", unmarshal_err)
	}
	baseline = empty_baseline()
	baseline.updated = raw.updated
	if raw.tolerance_pct > 0 {
		baseline.tolerance_pct = raw.tolerance_pct
	}
	if raw.tail_tolerance_pct > 0 {
		baseline.tail_tolerance_pct = raw.tail_tolerance_pct
	}
	runner := "app"
	if strings.contains(raw.build, "bench target") {
		runner = "bench"
	}
	for name, metrics in raw.cases {
		record := Case_Record {
			name = name,
			base = name,
			runner = runner,
			status = "PASS",
			build = raw.build,
			machine = raw.machine,
			fixture_path = raw.fixture,
			fixture_sha256 = raw.fixture_sha256,
			env = parse_env_text(raw.env),
			repeats = 1,
			metrics = make(map[string]Metric_Record, context.temp_allocator),
		}
		for metric_name, value in metrics {
			record.metrics[metric_name] = {median = value, min = value, max = value, count = 1}
		}
		baseline.cases[case_key(name, runner)] = record
	}
	return baseline, ""
}

parse_env_text :: proc(text: string) -> map[string]string {
	result := make(map[string]string, context.temp_allocator)
	rest := text
	for len(rest) > 0 {
		split := strings.index_byte(rest, ';')
		item := rest
		if split >= 0 {
			item = rest[:split]
			rest = rest[split + 1:]
		} else {
			rest = ""
		}
		item = strings.trim_space(item)
		equals := strings.index_byte(item, '=')
		if equals < 1 {
			continue
		}
		result[item[:equals]] = item[equals + 1:]
	}
	return result
}

merge_baseline :: proc(baseline: Baseline, record: Case_Record) -> Baseline {
	result := baseline
	result.schema = BASELINE_SCHEMA
	cases := make(map[string]Case_Record, context.temp_allocator)
	for key, existing in baseline.cases {
		cases[key] = existing
	}
	cases[case_key(record.name, record.runner)] = record
	result.cases = cases
	return result
}

write_indent :: proc(builder: ^strings.Builder, level: int) {
	for _ in 0 ..< level {
		strings.write_string(builder, "  ")
	}
}

write_number :: proc(builder: ^strings.Builder, value: f64) {
	text := fmt.tprintf("%.6f", value)
	if strings.contains(text, ".") {
		for strings.has_suffix(text, "0") {
			text = text[:len(text) - 1]
		}
		if strings.has_suffix(text, ".") {
			text = text[:len(text) - 1]
		}
	}
	strings.write_string(builder, text)
}

baseline_text :: proc(baseline: Baseline) -> string {
	builder := strings.builder_make(context.temp_allocator)
	strings.write_string(&builder, "{\n")
	write_indent(&builder, 1)
	strings.write_string(&builder, "\"schema\": ")
	fmt.sbprintf(&builder, "%d", BASELINE_SCHEMA)
	strings.write_string(&builder, ",\n")
	write_indent(&builder, 1)
	strings.write_string(&builder, "\"updated\": ")
	harness.json_escape(&builder, baseline.updated)
	strings.write_string(&builder, ",\n")
	write_indent(&builder, 1)
	strings.write_string(&builder, "\"defaults\": {\n")
	write_indent(&builder, 2)
	strings.write_string(&builder, "\"tolerance_pct\": ")
	write_number(&builder, baseline.tolerance_pct)
	strings.write_string(&builder, ",\n")
	write_indent(&builder, 2)
	strings.write_string(&builder, "\"tail_tolerance_pct\": ")
	write_number(&builder, baseline.tail_tolerance_pct)
	strings.write_string(&builder, "\n")
	write_indent(&builder, 1)
	strings.write_string(&builder, "},\n")
	write_indent(&builder, 1)
	strings.write_string(&builder, "\"cases\": {\n")
	case_names := sorted_case_names(baseline.cases)
	for case_name, case_index in case_names {
		record := baseline.cases[case_name]
		write_indent(&builder, 2)
		harness.json_escape(&builder, case_name)
		strings.write_string(&builder, ": {\n")
		write_indent(&builder, 3)
		strings.write_string(&builder, "\"name\": ")
		harness.json_escape(&builder, record.name)
		strings.write_string(&builder, ",\n")
		write_indent(&builder, 3)
		strings.write_string(&builder, "\"base\": ")
		harness.json_escape(&builder, record.base)
		strings.write_string(&builder, ",\n")
		write_indent(&builder, 3)
		strings.write_string(&builder, "\"runner\": ")
		harness.json_escape(&builder, record.runner)
		strings.write_string(&builder, ",\n")
		write_indent(&builder, 3)
		strings.write_string(&builder, "\"status\": ")
		harness.json_escape(&builder, record.status)
		strings.write_string(&builder, ",\n")
		write_indent(&builder, 3)
		strings.write_string(&builder, "\"build\": ")
		harness.json_escape(&builder, record.build)
		strings.write_string(&builder, ",\n")
		write_indent(&builder, 3)
		strings.write_string(&builder, "\"machine\": ")
		harness.json_escape(&builder, record.machine)
		strings.write_string(&builder, ",\n")
		write_indent(&builder, 3)
		strings.write_string(&builder, "\"fixture_path\": ")
		harness.json_escape(&builder, record.fixture_path)
		strings.write_string(&builder, ",\n")
		write_indent(&builder, 3)
		strings.write_string(&builder, "\"fixture_sha256\": ")
		harness.json_escape(&builder, record.fixture_sha256)
		strings.write_string(&builder, ",\n")
		write_indent(&builder, 3)
		strings.write_string(&builder, "\"fixture_bytes\": ")
		fmt.sbprintf(&builder, "%d", record.fixture_bytes)
		strings.write_string(&builder, ",\n")
		write_indent(&builder, 3)
		strings.write_string(&builder, "\"args\": ")
		harness.json_escape(&builder, record.args)
		strings.write_string(&builder, ",\n")
		write_indent(&builder, 3)
		strings.write_string(&builder, "\"backend\": ")
		harness.json_escape(&builder, record.backend)
		strings.write_string(&builder, ",\n")
		write_indent(&builder, 3)
		strings.write_string(&builder, "\"git_rev\": ")
		harness.json_escape(&builder, record.git_rev)
		strings.write_string(&builder, ",\n")
		write_indent(&builder, 3)
		strings.write_string(&builder, "\"odin_version\": ")
		harness.json_escape(&builder, record.odin_version)
		strings.write_string(&builder, ",\n")
		write_indent(&builder, 3)
		strings.write_string(&builder, "\"git_dirty\": ")
		strings.write_string(&builder, record.git_dirty ? "true" : "false")
		strings.write_string(&builder, ",\n")
		write_indent(&builder, 3)
		strings.write_string(&builder, "\"env\": {")
		env_names := sorted_env_names(record.env)
		if len(env_names) > 0 {
			strings.write_byte(&builder, '\n')
			for env_name, env_index in env_names {
				write_indent(&builder, 4)
				harness.json_escape(&builder, env_name)
				strings.write_string(&builder, ": ")
				harness.json_escape(&builder, record.env[env_name])
				if env_index + 1 < len(env_names) {
					strings.write_byte(&builder, ',')
				}
				strings.write_byte(&builder, '\n')
			}
			write_indent(&builder, 3)
		}
		strings.write_string(&builder, "},\n")
		write_indent(&builder, 3)
		strings.write_string(&builder, "\"repeats\": ")
		fmt.sbprintf(&builder, "%d", record.repeats)
		strings.write_string(&builder, ",\n")
		write_indent(&builder, 3)
		strings.write_string(&builder, "\"limit\": ")
		harness.json_escape(&builder, record.limit)
		strings.write_string(&builder, ",\n")
		write_indent(&builder, 3)
		strings.write_string(&builder, "\"metrics\": {\n")
		metric_names := sorted_metric_names(record.metrics)
		for metric_name, metric_index in metric_names {
			metric := record.metrics[metric_name]
			write_indent(&builder, 4)
			harness.json_escape(&builder, metric_name)
			strings.write_string(&builder, ": {\"median\": ")
			write_number(&builder, metric.median)
			strings.write_string(&builder, ", \"min\": ")
			write_number(&builder, metric.min)
			strings.write_string(&builder, ", \"max\": ")
			write_number(&builder, metric.max)
			strings.write_string(&builder, ", \"count\": ")
			fmt.sbprintf(&builder, "%d", metric.count)
			strings.write_string(&builder, "}")
			if metric_index + 1 < len(metric_names) {
				strings.write_byte(&builder, ',')
			}
			strings.write_byte(&builder, '\n')
		}
		write_indent(&builder, 3)
		strings.write_string(&builder, "}\n")
		write_indent(&builder, 2)
		strings.write_string(&builder, "}")
		if case_index + 1 < len(case_names) {
			strings.write_byte(&builder, ',')
		}
		strings.write_byte(&builder, '\n')
	}
	write_indent(&builder, 1)
	strings.write_string(&builder, "}\n")
	strings.write_string(&builder, "}\n")
	return strings.to_string(builder)
}

display_number :: proc(value: f64) -> string {
	text := fmt.tprintf("%.3f", value)
	if strings.has_suffix(text, ".000") {
		return text[:len(text) - 4]
	}
	return text
}

table_text :: proc(report: Report) -> string {
	headers := [?]string{"CASE", "METRIC", "MEDIAN", "MIN", "MAX", "BASELINE", "DELTA%", "STATUS"}
	rows := make([dynamic][8]string, 0, len(report.verdicts) + 1, context.temp_allocator)
	append(&rows, headers)
	for verdict in report.verdicts {
		if verdict.metric == "" {
			append(&rows, [8]string{verdict.case_key, "", "", "", "", "", "", status_name(verdict.status)})
			continue
		}
		baseline_text := "-"
		delta_text := "-"
		if verdict.baseline.count > 0 {
			baseline_text = display_number(verdict.baseline.median)
			delta_text = fmt.tprintf("%+.1f", verdict.delta_pct)
		}
		append(&rows, [8]string{
			verdict.case_key,
			verdict.metric,
			display_number(verdict.current.median),
			display_number(verdict.current.min),
			display_number(verdict.current.max),
			baseline_text,
			delta_text,
			status_name(verdict.status),
		})
	}

	widths: [8]int
	for row in rows {
		for cell, column in row {
			if len(cell) > widths[column] {
				widths[column] = len(cell)
			}
		}
	}
	builder := strings.builder_make(context.temp_allocator)
	for row in rows {
		for cell, column in row {
			strings.write_string(&builder, cell)
			if column + 1 < len(row) {
				for _ in 0 ..< widths[column] - len(cell) + 2 {
					strings.write_byte(&builder, ' ')
				}
			}
		}
		strings.write_byte(&builder, '\n')
	}
	return strings.to_string(builder)
}

verdict_json :: proc(builder: ^strings.Builder, verdict: Verdict) {
	strings.write_string(builder, "{\"case\":")
	harness.json_escape(builder, verdict.case_key)
	strings.write_string(builder, ",\"metric\":")
	harness.json_escape(builder, verdict.metric)
	strings.write_string(builder, ",\"status\":")
	harness.json_escape(builder, status_name(verdict.status))
	strings.write_string(builder, ",\"median\":")
	write_number(builder, verdict.current.median)
	strings.write_string(builder, ",\"min\":")
	write_number(builder, verdict.current.min)
	strings.write_string(builder, ",\"max\":")
	write_number(builder, verdict.current.max)
	strings.write_string(builder, ",\"baseline\":")
	if verdict.baseline.count > 0 {
		write_number(builder, verdict.baseline.median)
	} else {
		strings.write_string(builder, "null")
	}
	strings.write_string(builder, ",\"delta\":")
	write_number(builder, verdict.delta_pct)
	strings.write_string(builder, ",\"limit\":")
	harness.json_escape(builder, verdict.limit)
	strings.write_string(builder, ",\"message\":")
	harness.json_escape(builder, verdict.message)
	strings.write_byte(builder, '}')
}

Summary_Meta :: struct {
	machine:        string,
	build:          string,
	fixture:        string,
	runner:         string,
	repeats:        int,
	tolerance:      f64,
	tail_tolerance: f64,
	baseline_path:  string,
	saved:          bool,
}

summary_json :: proc(report: Report, meta: Summary_Meta) -> string {
	builder := strings.builder_make(context.temp_allocator)
	strings.write_string(&builder, "{\"overall\":")
	strings.write_string(&builder, report.failed ? "\"FAIL\"" : "\"PASS\"")
	strings.write_string(&builder, ",\"machine\":")
	harness.json_escape(&builder, meta.machine)
	strings.write_string(&builder, ",\"build\":")
	harness.json_escape(&builder, meta.build)
	strings.write_string(&builder, ",\"fixture\":")
	harness.json_escape(&builder, meta.fixture)
	strings.write_string(&builder, ",\"runner\":")
	harness.json_escape(&builder, meta.runner)
	strings.write_string(&builder, ",\"repeats\":")
	fmt.sbprintf(&builder, "%d", meta.repeats)
	strings.write_string(&builder, ",\"tolerance\":")
	write_number(&builder, meta.tolerance)
	strings.write_string(&builder, ",\"tail_tolerance\":")
	write_number(&builder, meta.tail_tolerance)
	strings.write_string(&builder, ",\"baseline\":")
	harness.json_escape(&builder, meta.baseline_path)
	strings.write_string(&builder, ",\"saved\":")
	strings.write_string(&builder, meta.saved ? "true" : "false")
	strings.write_string(&builder, ",\"verdicts\":[")
	for verdict, index in report.verdicts {
		if index > 0 {
			strings.write_byte(&builder, ',')
		}
		verdict_json(&builder, verdict)
	}
	strings.write_string(&builder, "],\"warnings\":[")
	for warning, index in report.warnings {
		if index > 0 {
			strings.write_byte(&builder, ',')
		}
		harness.json_escape(&builder, warning)
	}
	strings.write_string(&builder, "],\"failures\":[")
	for failure, index in report.failures {
		if index > 0 {
			strings.write_byte(&builder, ',')
		}
		harness.json_escape(&builder, failure)
	}
	strings.write_string(&builder, "]}")
	return strings.to_string(builder)
}
