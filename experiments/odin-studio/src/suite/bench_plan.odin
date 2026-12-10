package suite

import "core:fmt"
import "core:strings"

import "../harness"
import "../testargs"

Bench_Target :: enum u8 {
	Bench,
	Suite,
}

Bench_Scale :: enum u8 {
	Default,
	Perf,
}

Bench_Plan :: struct {
	case_name: string,
	test:      string,
	runner:    string,
	target:    Bench_Target,
	scale:     Bench_Scale,
	source:    harness.Test_Source,
	fixture:   string,
	args:      string,
	gates:     []harness.Gate,
	env:       []string,
}

bench_target_name :: proc(target: Bench_Target) -> string {
	switch target {
	case .Bench:
		return "bench"
	case .Suite:
		return "suite"
	}
	return "suite"
}

bench_scale_name :: proc(scale: Bench_Scale) -> string {
	switch scale {
	case .Default:
		return "default"
	case .Perf:
		return "perf"
	}
	return "default"
}

bench_scale_from_name :: proc(name: string) -> (scale: Bench_Scale, ok: bool) {
	switch strings.to_lower(strings.trim_space(name), context.temp_allocator) {
	case "default":
		return .Default, true
	case "perf":
		return .Perf, true
	}
	return .Default, false
}

find_spec :: proc(name: string) -> (spec: harness.Test_Spec, ok: bool) {
	for candidate in harness.test_specs() {
		if strings.equal_fold(candidate.name, name) {
			return candidate, true
		}
	}
	return {}, false
}

perf_variant_for :: proc(base: string) -> (spec: harness.Test_Spec, ok: bool) {
	for candidate in harness.test_specs() {
		config, known := harness.config_for(candidate.name)
		if known && config.perf_scale && strings.equal_fold(config.variant_of, base) {
			return candidate, true
		}
	}
	return {}, false
}

bench_plan :: proc(
	name: string,
	scale: Bench_Scale,
	args: ^testargs.Args,
	paths: Paths,
) -> (plan: Bench_Plan, err: string) {
	input, known := find_spec(name)
	if !known {
		return {}, fmt.tprintf("unknown benchmark case '%s'", name)
	}
	input_config, _ := harness.config_for(input.name)

	base := input
	input_variant := input_config.variant_of != ""
	if input_variant {
		base, known = find_spec(input_config.variant_of)
		if !known {
			return {}, fmt.tprintf("%s names an unknown base row '%s'", input.name, input_config.variant_of)
		}
	}
	base_config, _ := harness.config_for(base.name)
	if base_config.bench_runner == .None {
		return {}, fmt.tprintf("%s is not a benchmark case; use a row with a bench runner", input.name)
	}

	effective_scale := scale
	if input_config.perf_scale {
		effective_scale = .Perf
	}

	chosen := input
	chosen_config := input_config
	if !input_variant {
		chosen = base
		chosen_config = base_config
	}
	if effective_scale == .Perf && !chosen_config.perf_scale {
		if perf, found := perf_variant_for(base.name); found {
			chosen = perf
			chosen_config, _ = harness.config_for(perf.name)
		}
	}

	expanded, expanded_ok := harness.expand_list_text(chosen_config.args, args)
	if !expanded_ok {
		return {}, fmt.tprintf("registry: %s has an invalid argument placeholder in '%s'", chosen.name, chosen_config.args)
	}

	gate_spec := chosen_config.gates
	if effective_scale == .Perf && chosen_config.perf_gates != "" {
		gate_spec = chosen_config.perf_gates
	}
	gate_list, gates_ok := harness.expand_gate_list(gate_spec, args)
	if !gates_ok {
		return {}, fmt.tprintf("registry: %s has an invalid gate placeholder in '%s'", chosen.name, gate_spec)
	}

	target := Bench_Target.Suite
	if base_config.bench_runner == .Bench {
		target = .Bench
	}

	env_text := chosen_config.variant_env
	if input_variant {
		env_text = input_config.variant_env
	}

	case_name := input.name
	if input_config.perf_scale {
		case_name = base.name
	}
	test_name := input.name
	if target == .Suite || input_config.perf_scale {
		test_name = base.name
	}

	plan = {
		case_name = case_name,
		test = test_name,
		runner = harness.bench_runner_name(base_config.bench_runner),
		target = target,
		scale = effective_scale,
		source = chosen.source,
		args = expanded,
		gates = gate_list,
		env = split_env(env_text),
	}
	_, path, problem := source_argument(chosen.name, chosen.source, paths)
	if problem != "" {
		return {}, problem
	}
	if path != "" {
		plan.fixture = path
	}
	return plan, ""
}
