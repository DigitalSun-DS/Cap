package suite

import "core:fmt"
import "core:path/filepath"
import "core:strconv"
import "core:strings"

import "../harness"
import "../options"
import "../project_io"
import "../proxy_gpu/policy"
import "../testargs"

DEFAULT_FIXTURE :: ".build/fixtures/sync-a-1080p60.mp4"
DEFAULT_FIXTURE_DIR :: ".build/fixtures"

Scopes :: enum u8 {
	Headless,
	App,
}

Paths :: struct {
	fixture:             string,
	compare_fixture:     string,
	capture_fixture:     string,
	tiny_fixture:        string,
	cut_project:         string,
	tiny_cut_project:    string,
	multi_track_project: string,
	mixed_project:       string,
	transition_project:  string,
	open_project:        string,
}

Select :: struct {
	tier:            int,
	only:            string,
	perf:            bool,
	skip_benchmarks: bool,
	scopes:          Scopes,
}

Row :: struct {
	name:       string,
	base:       string,
	scope:      harness.Test_Scope,
	tier:       harness.Test_Tier,
	source:     harness.Test_Source,
	desktop:    bool,
	preferred:  bool,
	benchmark:  bool,
	export_bpp: bool,
	args:       string,
	gates:      []harness.Gate,
	perf_gates: []harness.Gate,
	wall:       f64,
	timeout:    f64,
	env:        []string,
}

resolve_paths :: proc(cwd: string, fixture: string, open_project: string) -> Paths {
	paths: Paths
	requested := fixture
	if requested == "" {
		requested = DEFAULT_FIXTURE
	}
	paths.fixture = absolute_path(requested, cwd)
	if strings.equal_fold(paths.fixture, absolute_path(DEFAULT_FIXTURE, cwd)) {
		paths.compare_fixture = filepath.join(
			{filepath.dir(paths.fixture, context.temp_allocator), "bars-1080p60.mp4"},
			context.temp_allocator,
		) or_else paths.fixture
	} else {
		paths.compare_fixture = paths.fixture
	}
	paths.capture_fixture = filepath.join(
		{filepath.dir(paths.fixture, context.temp_allocator), "sync-capture-1080p60.mp4"},
		context.temp_allocator,
	) or_else paths.fixture
	paths.tiny_fixture = filepath.join(
		{filepath.dir(paths.fixture, context.temp_allocator), "tiny-320x180-30.mp4"},
		context.temp_allocator,
	) or_else paths.fixture
	default_dir := absolute_path(DEFAULT_FIXTURE_DIR, cwd)
	paths.cut_project = filepath.join(
		{default_dir, "cut-project.capodin.json"},
		context.temp_allocator,
	) or_else default_dir
	paths.tiny_cut_project = filepath.join(
		{default_dir, "cut-tiny-project.capodin.json"},
		context.temp_allocator,
	) or_else default_dir
	paths.multi_track_project = filepath.join(
		{default_dir, "multi-track-project.capodin.json"},
		context.temp_allocator,
	) or_else default_dir
	paths.mixed_project = filepath.join(
		{default_dir, "mixed-res-project.capodin.json"},
		context.temp_allocator,
	) or_else default_dir
	paths.transition_project = filepath.join(
		{default_dir, "transition-project.capodin.json"},
		context.temp_allocator,
	) or_else default_dir
	if open_project != "" {
		paths.open_project = absolute_path(open_project, cwd)
		paths.cut_project = paths.open_project
		paths.transition_project = paths.open_project
		paths.mixed_project = paths.open_project
	}
	return paths
}

absolute_path :: proc(path: string, base: string) -> string {
	joined := path
	if !filepath.is_abs(path) {
		joined = filepath.join({base, path}, context.temp_allocator) or_else path
	}
	if abs, ok := filepath.abs(joined, context.temp_allocator); ok {
		return abs
	}
	return joined
}

select_rows :: proc(options: Select, paths: Paths, args: ^testargs.Args) -> (rows: []Row, problems: []string) {
	selection := make([dynamic]Row, 0, 32, context.temp_allocator)
	issues := make([dynamic]string, 0, 4, context.temp_allocator)
	only := split_only(options.only)
	specs := harness.test_specs()

	for spec in specs {
		if !spec.json || spec.scope == .Package || spec.tier == .Pure {
			continue
		}
		config, _ := harness.config_for(spec.name)
		if config.variant_of != "" {
			continue
		}
		if !scope_allowed(options.scopes, spec.scope) {
			if matches_only(only, spec.name) {
				append(&issues, fmt.tprintf("%s is an app row; the headless binary cannot run it (use cap-studio.exe)", spec.name))
			}
			continue
		}
		if int(spec.tier) > options.tier {
			continue
		}

		perf_rows := make([dynamic]harness.Test_Spec, 0, 2, context.temp_allocator)
		variants := make([dynamic]harness.Test_Spec, 0, 4, context.temp_allocator)
		for other in specs {
			if other.scope == .Package {
				continue
			}
			other_config, known := harness.config_for(other.name)
			if !known || other_config.variant_of != spec.name {
				continue
			}
			if !scope_allowed(options.scopes, other.scope) || int(other.tier) > options.tier {
				continue
			}
			if other_config.perf_scale {
				append(&perf_rows, other)
			} else {
				append(&variants, other)
			}
		}

		if options.perf && len(perf_rows) > 0 {
			for variant in perf_rows {
				append_row(&selection, &issues, spec, variant, args)
			}
		} else {
			append_row(&selection, &issues, spec, spec, args)
		}
		for variant in variants {
			append_row(&selection, &issues, spec, variant, args)
		}
	}

	if len(issues) > 0 {
		return nil, issues[:]
	}

	if len(only) > 0 {
		filtered := make([dynamic]Row, 0, len(selection), context.temp_allocator)
		for row in selection {
			if matches_only(only, row.name) {
				append(&filtered, row)
			}
		}
		for name in only {
			matched := false
			for row in filtered {
				if strings.equal_fold(row.name, name) {
					matched = true
				}
			}
			if !matched {
				append(&issues, fmt.tprintf("no scheduled rows for '%s' at tier %d", name, options.tier))
			}
		}
		selection = filtered
	} else if options.skip_benchmarks {
		filtered := make([dynamic]Row, 0, len(selection), context.temp_allocator)
		for row in selection {
			if !row.benchmark {
				append(&filtered, row)
			}
		}
		selection = filtered
	}

	if len(issues) > 0 {
		return nil, issues[:]
	}
	if len(selection) == 0 {
		append(&issues, fmt.tprintf("no scheduled rows at tier %d", options.tier))
		return nil, issues[:]
	}

	for row in selection {
		if _, _, problem := source_argument(row.name, row.source, paths); problem != "" {
			append(&issues, problem)
		}
	}
	if len(issues) > 0 {
		return nil, issues[:]
	}

	ordered := make([dynamic]Row, 0, len(selection), context.temp_allocator)
	for row in selection {
		if row.preferred {
			append(&ordered, row)
		}
	}
	for row in selection {
		if !row.preferred {
			append(&ordered, row)
		}
	}
	return ordered[:], nil
}

append_row :: proc(
	rows: ^[dynamic]Row,
	issues: ^[dynamic]string,
	base: harness.Test_Spec,
	spec: harness.Test_Spec,
	args: ^testargs.Args,
) {
	config, _ := harness.config_for(spec.name)
	row := Row {
		name      = config.perf_scale ? base.name : spec.name,
		base      = base.name,
		scope     = spec.scope,
		tier      = spec.tier,
		source    = spec.source,
		desktop   = config.desktop,
		preferred = config.preferred,
		benchmark = config.benchmark,
		export_bpp = config.export_bpp,
		env       = split_env(config.variant_env),
	}
	if expanded, ok := harness.expand_list_text(config.args, args); ok {
		row.args = expanded
	} else {
		append(issues, fmt.tprintf("registry: %s has an invalid argument placeholder in '%s'", spec.name, config.args))
	}
	if gates, ok := harness.expand_gate_list(config.gates, args); ok {
		row.gates = gates
	} else {
		append(issues, fmt.tprintf("registry: %s has an invalid gate list '%s'", spec.name, config.gates))
	}
	if gates, ok := harness.expand_gate_list(config.perf_gates, args); ok {
		row.perf_gates = gates
	} else {
		append(issues, fmt.tprintf("registry: %s has an invalid perf gate list '%s'", spec.name, config.perf_gates))
	}
	row.wall = expanded_number(config.wall, args)
	for assignment in row.env {
		if index := strings.index_byte(assignment, '='); index < 1 {
			append(issues, fmt.tprintf("invalid variant environment '%s' in the test registry", assignment))
		}
	}
	timeout := config.timeout
	if timeout == "" {
		timeout = harness.DEFAULT_TEST_TIMEOUT
	}
	row.timeout = expanded_number(timeout, args)
	if row.timeout <= 0 {
		append(issues, fmt.tprintf("the test registry gives %s no timeout", spec.name))
	}
	append(rows, row)
}

expanded_number :: proc(text: string, args: ^testargs.Args) -> f64 {
	expanded, ok := harness.expand_list_text(text, args)
	if !ok || expanded == "" {
		return 0
	}
	value, parsed := strconv.parse_f64(expanded)
	if !parsed {
		return 0
	}
	return value
}

split_only :: proc(text: string) -> []string {
	names := make([dynamic]string, 0, 4, context.temp_allocator)
	for part in strings.split(text, ",", context.temp_allocator) {
		name := strings.trim_space(part)
		if name != "" {
			append(&names, name)
		}
	}
	return names[:]
}

split_env :: proc(text: string) -> []string {
	assignments := make([dynamic]string, 0, 2, context.temp_allocator)
	for part in strings.split(text, ";", context.temp_allocator) {
		assignment := strings.trim_space(part)
		if assignment != "" {
			append(&assignments, assignment)
		}
	}
	return assignments[:]
}

matches_only :: proc(names: []string, name: string) -> bool {
	for candidate in names {
		if strings.equal_fold(candidate, name) {
			return true
		}
	}
	return false
}

scope_allowed :: proc(scopes: Scopes, scope: harness.Test_Scope) -> bool {
	switch scope {
	case .Headless:
		return true
	case .App:
		return scopes == .App
	case .Package:
		return false
	}
	return false
}

row_arguments :: proc(row: Row, paths: Paths, perf: bool) -> []string {
	argv := make([dynamic]string, 0, 16, context.temp_allocator)
	append(&argv, "--test", row.name)
	if perf {
		append(&argv, "--perf")
	}
	if flag, path, problem := source_argument(row.name, row.source, paths); problem == "" && flag != "" {
		append(&argv, flag, path)
	}
	if fields, field_err := strings.fields(row.args, context.temp_allocator); field_err == nil {
		for field in fields {
			append(&argv, field)
		}
	}
	for gate in row.gates {
		append(&argv, "--gate", gate_argument(gate))
	}
	if perf {
		for gate in row.perf_gates {
			append(&argv, "--gate", gate_argument(gate))
		}
	}
	return argv[:]
}

scrub_bench_row :: proc(name: string) -> bool {
	config, known := harness.config_for(harness.runner_name(name))
	return known && config.bench_runner == .Bench
}

wanted_proxy_encoder_name :: proc() -> string {
	opts := options.from_env()
	defer options.destroy(&opts)
	return policy.proxy_encoder_name_for(opts.proxy_encoder)
}

scrub_source_argument :: proc(name: string, original: string) -> (flag: string, path: string, err: string) {
	if !scrub_bench_row(name) {
		return "--open", original, ""
	}
	stamp, stamp_ok := project_io.read_proxy_stamp(original)
	wanted_encoder := wanted_proxy_encoder_name()
	if !stamp_ok ||
	   project_io.proxy_decision(original, stamp.proxy_width, wanted_encoder) != .Ready {
		return "", "", fmt.tprintf("%s needs a ready x264 proxy for %s; fixtures.ps1 -ProxiesOnly writes x264 proxies, so an mf run needs CAP_PROXY_ENCODER unset or a proxy regenerated via the editor", name, original)
	}
	return "--open", project_io.proxy_path(original, context.temp_allocator), ""
}

source_argument :: proc(name: string, source: harness.Test_Source, paths: Paths) -> (flag: string, path: string, err: string) {
	switch source {
	case .None:
	case .File:
		return scrub_source_argument(name, paths.fixture)
	case .Compare_File:
		return "--open", paths.compare_fixture, ""
	case .Capture_File:
		return scrub_source_argument(name, paths.capture_fixture)
	case .File_Or_Project:
		switch {
		case paths.open_project != "":
			return "--open-project", paths.open_project, ""
		case:
			return "--open", paths.fixture, ""
		}
	case .Cut_Project:
		return "--open-project", paths.cut_project, ""
	case .Tiny_Cut_Project:
		return "--open-project", paths.tiny_cut_project, ""
	case .Multi_Track_Project:
		return "--open-project", paths.multi_track_project, ""
	case .Mixed_Project:
		return "--open-project", paths.mixed_project, ""
	case .Transition_Project:
		return "--open-project", paths.transition_project, ""
	case .Tiny_File:
		return "--open", paths.tiny_fixture, ""
	}
	return "", "", ""
}

gate_argument :: proc(gate: harness.Gate) -> string {
	if gate.has_max {
		return fmt.tprintf("%s=%s", gate.name, number_text(gate.max))
	}
	return fmt.tprintf("%s>=%s", gate.name, number_text(gate.min))
}

number_text :: proc(value: f64) -> string {
	text := fmt.tprintf("%.3f", value)
	for strings.has_suffix(text, "0") {
		text = text[:len(text) - 1]
	}
	if strings.has_suffix(text, ".") {
		text = text[:len(text) - 1]
	}
	if text == "-0" {
		return "0"
	}
	return text
}
