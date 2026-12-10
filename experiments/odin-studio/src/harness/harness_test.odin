package harness

import "core:fmt"
import "core:strings"
import "core:testing"

import "../proxy_gpu/policy"
import "../testargs"

@(test)
test_parse_gate_reads_a_maximum :: proc(t: ^testing.T) {
	gate, ok := parse_gate("drag_p95_ms=26.5")
	testing.expect(t, ok, "a maximum gate is parsed")
	testing.expect(t, gate.name == "drag_p95_ms", "the metric name is kept")
	testing.expect(t, gate.has_max, "the gate is a maximum")
	testing.expect(t, !gate.has_min, "a maximum is not a minimum")
	testing.expect(t, gate.max == 26.5, "the ceiling is parsed")
}

@(test)
test_parse_gate_reads_a_minimum :: proc(t: ^testing.T) {
	gate, ok := parse_gate("frames>=7")
	testing.expect(t, ok, "a minimum gate is parsed")
	testing.expect(t, gate.name == "frames", "the metric name has no operator")
	testing.expect(t, gate.has_min, "the gate is a minimum")
	testing.expect(t, !gate.has_max, "a minimum is not a maximum")
	testing.expect(t, gate.min == 7, "the floor is parsed")
}

@(test)
test_parse_gate_rejects_malformed_values :: proc(t: ^testing.T) {
	for value in ([]string{"drops", "x=abc", ">=7", "=7", "frames>=abc", ""}) {
		_, ok := parse_gate(value)
		testing.expectf(t, !ok, "%q is rejected", value)
	}
}

@(test)
test_proxy_quality_gate_matches_policy_floor :: proc(t: ^testing.T) {
	cases := [2]struct {
		name:  string,
		floor: f64,
	} {
		{name = "proxy-quality", floor = policy.PROXY_PSNR_FLOOR_DB},
		{name = "proxy-quality-x264", floor = policy.PROXY_PSNR_FLOOR_DB_X264},
	}
	for row_case in cases {
		config, known := config_for(row_case.name)
		testing.expectf(t, known, "the %s config exists", row_case.name)
		found := false
		for &item in strings.split(config.gates, ";", context.temp_allocator) {
			item = strings.trim_space(item)
			if gate_name(item) != "proxy_psnr_db" {
				continue
			}
			found = true
			gate, parsed := parse_gate(item)
			testing.expect(t, parsed && gate.has_min, "the proxy_psnr_db gate is a parsed minimum")
			testing.expectf(
				t,
				gate.min == row_case.floor,
				"the %s gate floor %v matches its policy floor %v",
				row_case.name,
				gate.min,
				row_case.floor,
			)
		}
		testing.expectf(t, found, "the %s config gates proxy_psnr_db", row_case.name)
	}
}

@(test)
test_find_metric_reports_missing_names :: proc(t: ^testing.T) {
	metrics := []Test_Metric{{"frames", 7}, {"drops", 0}}
	value, found := find_metric(metrics, "drops")
	testing.expect(t, found, "a present metric is found")
	testing.expect(t, value == 0, "a zero metric value is returned")
	_, missing := find_metric(metrics, "latency")
	testing.expect(t, !missing, "an absent metric is not found")
}

@(test)
test_metrics_past_the_old_capacity_are_kept_and_gated :: proc(t: ^testing.T) {
	METRIC_COUNT :: 40
	result := Test_Result{name = "many-metrics", tier = .Hardware, ok = true}
	defer delete(result.metrics)
	buffers: [METRIC_COUNT][16]u8
	for index in 0 ..< METRIC_COUNT {
		result_metric(&result, fmt.bprintf(buffers[index][:], "metric_%d", index), f64(index))
	}
	testing.expect_value(t, len(result.metrics), METRIC_COUNT)

	gate_list := [3]Gate {
		{name = "metric_0", min = 0, has_min = true},
		{name = "metric_31", min = 31, has_min = true},
		{name = "metric_39", max = 39, has_max = true},
	}
	testing.expect(t, apply_gates(&result, gate_list[:]), "metrics past the old capacity are gated")

	for index in 0 ..< METRIC_COUNT {
		value, found := find_metric(result.metrics[:], fmt.bprintf(buffers[index][:], "metric_%d", index))
		testing.expectf(t, found && value == f64(index), "metric %d is preserved", index)
	}

	builder := strings.builder_make(context.temp_allocator)
	defer strings.builder_destroy(&builder)
	write_result_json(&result, 0, &builder)
	text := strings.to_string(builder)
	testing.expect(t, strings.contains(text, "\"metric_32\":32.000000"), "the JSON keeps metric 32")
	testing.expect(t, strings.contains(text, "\"metric_39\":39.000000"), "the JSON keeps the last metric")
}

@(test)
test_runner_name_resolves_variants_to_their_base :: proc(t: ^testing.T) {
	testing.expect(t, runner_name("scrub") == "scrub", "a base name is unchanged")
	testing.expect(t, runner_name("player-perf") == "player", "a perf variant uses its base runner")
	testing.expect(t, runner_name("av-sync-cut-perf") == "av-sync-cut", "a cut perf variant uses its base runner")
	testing.expect(t, runner_name("not-a-test") == "not-a-test", "an unknown name is unchanged")
}

@(test)
test_gate_bounds_are_inclusive :: proc(t: ^testing.T) {	maximum := Gate{has_max = true, max = 10}
	testing.expect(t, gate_allows(maximum, 10), "the maximum itself passes")
	testing.expect(t, gate_allows(maximum, 9.999), "a value under the maximum passes")
	testing.expect(t, !gate_allows(maximum, 10.001), "a value over the maximum fails")

	minimum := Gate{has_min = true, min = 7}
	testing.expect(t, gate_allows(minimum, 7), "the minimum itself passes")
	testing.expect(t, gate_allows(minimum, 8), "a value over the minimum passes")
	testing.expect(t, !gate_allows(minimum, 6.999), "a value under the minimum fails")
}

@(test)
test_configs_name_registered_specs :: proc(t: ^testing.T) {	for config in TEST_CONFIGS {
		_, known := test_spec_by_name(config.name)
		testing.expectf(t, known, "config %q has no registry row", config.name)
	}
}

@(test)
test_app_specs_have_a_config :: proc(t: ^testing.T) {
	for spec in TEST_SPECS {
		if spec.scope != .App {
			continue
		}
		_, found := config_for(spec.name)
		testing.expectf(t, found, "app case %q has no TEST_CONFIGS row", spec.name)
	}
}

@(test)
test_spec_names_and_flags_are_unique :: proc(t: ^testing.T) {
	for spec, index in TEST_SPECS {
		for other, other_index in TEST_SPECS {
			if index == other_index {
				continue
			}
			testing.expectf(t, spec.name != other.name, "duplicate spec name %q", spec.name)
			if spec.flag != "" {
				testing.expectf(t, spec.flag != other.flag, "duplicate spec flag %q", spec.flag)
			}
		}
	}
}

@(test)
test_realtime_configs_are_hardware_cases :: proc(t: ^testing.T) {
	realtime_count := 0
	for config in TEST_CONFIGS {
		if !config.realtime {
			continue
		}
		realtime_count += 1
		spec, known := test_spec_by_name(config.name)
		testing.expectf(t, known, "realtime config %q has no registry row", config.name)
		if known {
			testing.expectf(t, spec.tier == .Hardware, "realtime config %q must be tier 2", config.name)
			testing.expectf(t, spec.scope == .App || spec.scope == .Headless, "realtime config %q must be an app or headless case", config.name)
		}
	}
	testing.expect(t, realtime_count > 0, "at least one config is real-time")
}

@(test)
test_perf_scale_rows_replace_their_base :: proc(t: ^testing.T) {
	count := 0
	for config in TEST_CONFIGS {
		if !config.perf_scale {
			continue
		}
		count += 1
		testing.expectf(t, config.variant_of != "", "perf-scale %q must name its base", config.name)
		effective, effective_known := config_for(config.name)
		testing.expectf(t, effective_known, "perf-scale %q has no effective config", config.name)
		testing.expectf(
			t,
			effective.gates != "" || effective.perf_gates != "",
			"perf-scale %q must carry a gate",
			config.name,
		)
		base, known := config_for(config.variant_of)
		testing.expectf(t, known, "perf-scale %q has no base config", config.name)
		if known {
			testing.expectf(t, !base.window || effective.window, "perf-scale %q must inherit window", config.name)
			testing.expectf(t, !base.desktop || effective.desktop, "perf-scale %q must inherit desktop", config.name)
		}
	}
	testing.expect(t, count > 0, "at least one row is a perf-scale variant")
}

@(test)
test_variants_reference_their_base_case :: proc(t: ^testing.T) {
	for config in TEST_CONFIGS {
		if config.variant_of == "" {
			continue
		}
		base, known := test_spec_by_name(config.variant_of)
		testing.expectf(t, known, "variant %q references unknown base %q", config.name, config.variant_of)
		variant, variant_known := test_spec_by_name(config.name)
		testing.expectf(t, variant_known, "variant %q has no registry row", config.name)
		if known && variant_known {
			testing.expectf(t, variant.tier == base.tier && variant.scope == base.scope, "variant %q must match its base tier and scope", config.name)
		}
		testing.expectf(t, config.variant_env != "" || config.perf_scale || variant.source != base.source, "variant %q has no environment override or distinct source fixture", config.name)
	}
}

@(test)
test_merge_gates_keeps_the_base_gate_names :: proc(t: ^testing.T) {
	testing.expect_value(t, merge_gates("", "a>=1"), "a>=1")
	testing.expect_value(t, merge_gates("a>=1", ""), "a>=1")
	testing.expect_value(t, merge_gates("a>=1;b=2", "b=3;c=4"), "b=3;c=4;a>=1")
	testing.expect_value(t, merge_gates("?x=1;y>=2", "y>=5"), "y>=5;?x=1")
}

@(test)
test_variants_inherit_their_base_gates :: proc(t: ^testing.T) {
	for config in TEST_CONFIGS {
		if config.variant_of == "" {
			continue
		}
		base, known := config_for(config.variant_of)
		if !known {
			continue
		}
		effective, effective_known := config_for(config.name)
		if !effective_known {
			continue
		}
		if base.gates != "" {
			testing.expectf(t, effective.gates != "", "variant %q loses the base correctness gates", config.name)
		}
		if base.perf_gates != "" {
			testing.expectf(t, effective.perf_gates != "", "variant %q loses the base perf gates", config.name)
		}
	}
}

noop_runner :: proc(args: ^testargs.Args) -> Runner_Result {
	return .Done
}

REGISTRY_TEST_SPECS := [2]Test_Spec {
	{name = "registry-a", tier = .Software, scope = .Headless},
	{name = "registry-b", tier = .Software, scope = .App},
}

registry_specs :: proc() -> []Test_Spec {
	return REGISTRY_TEST_SPECS[:]
}

registry_problem_count :: proc(
	specs: []Test_Spec,
	entries: []Runner_Entry,
	scopes: bit_set[Test_Scope],
	extra_names: []string = nil,
) -> int {
	problems: [16]Registry_Problem
	return registry_problems(specs, entries, scopes, extra_names, problems[:])
}

@(test)
test_skipped_result_bypasses_gates_and_reports_the_reason :: proc(t: ^testing.T) {
	result := Test_Result{name = "skip-gates", tier = .Hardware, ok = true, skipped = true}
	result_detail(&result, "no device")
	gate_list := [1]Gate{{name = "frames", min = 7, has_min = true}}
	testing.expect(t, apply_gates(&result, gate_list[:]), "gates are not evaluated on a skip")
	testing.expect(t, result.ok, "a skip is not a failure")

	builder := strings.builder_make(context.temp_allocator)
	defer strings.builder_destroy(&builder)
	write_result_json(&result, 0, &builder)
	text := strings.to_string(builder)
	testing.expect(t, strings.contains(text, "\"skip\":true"), "the JSON marks the skip")
	testing.expect(t, strings.contains(text, "\"skip_reason\":\"no device\""), "the JSON carries the reason")
}

@(test)
test_window_not_drawing_uses_the_callback_rate :: proc(t: ^testing.T) {
	testing.expect(t, window_not_drawing(15, 3, 0), "a throttled window presents no frames at 5 callbacks/s")
	testing.expect(t, !window_not_drawing(180, 3, 0), "a healthy window at 60 callbacks/s is drawing")
	testing.expect(t, !window_not_drawing(0, 3, 7), "a presented frame means the window is drawing")
	testing.expect(t, !window_not_drawing(0, 0, 0), "a zero-length window cannot be classified")
	testing.expect(t, window_not_drawing(0, 3, 0), "no callbacks over a measured window is not drawing")
	testing.expect(t, !window_not_drawing(60, 3, 0), "20 callbacks/s meets the bar")
	testing.expect(t, window_not_drawing(59, 3, 0), "19.7 callbacks/s stays below the bar")
}

@(test)
test_gates_fail_a_result_without_the_metric :: proc(t: ^testing.T) {
	result := Test_Result{name = "gated", tier = .Hardware, ok = true}
	gate_list := [1]Gate{{name = "frames", min = 7, has_min = true}}
	testing.expect(t, !apply_gates(&result, gate_list[:]), "a missing metric fails the gate")
	testing.expect(t, !result.ok, "the failure lands on the result")
	testing.expect(
		t,
		strings.contains(string(result.detail[:result.detail_len]), "gate frames missing"),
		"the detail names the gate",
	)
}

@(test)
test_validate_registry_accepts_matching_tables :: proc(t: ^testing.T) {
	specs := registry_specs()
	entries := []Runner_Entry{{name = "registry-a", run = noop_runner}}
	testing.expect(
		t,
		registry_problem_count(specs, entries, {.Headless}) == 0,
		"a matching headless table passes",
	)
}

@(test)
test_validate_registry_rejects_missing_runner :: proc(t: ^testing.T) {
	specs := registry_specs()
	testing.expect(
		t,
		registry_problem_count(specs, nil, {.Headless}) == 1,
		"a missing runner is rejected",
	)
}

@(test)
test_validate_registry_rejects_orphan_runner :: proc(t: ^testing.T) {
	specs := registry_specs()
	entries := []Runner_Entry {
		{name = "registry-a", run = noop_runner},
		{name = "registry-z", run = noop_runner},
	}
	testing.expect(
		t,
		registry_problem_count(specs, entries, {.Headless}) == 1,
		"an orphan runner is rejected",
	)
}

@(test)
test_validate_registry_rejects_runner_outside_scope :: proc(t: ^testing.T) {
	specs := registry_specs()
	entries := []Runner_Entry {
		{name = "registry-a", run = noop_runner},
		{name = "registry-b", run = noop_runner},
	}
	testing.expect(
		t,
		registry_problem_count(specs, entries, {.Headless}) == 1,
		"an out-of-scope runner is rejected",
	)
}

@(test)
test_validate_registry_accepts_extra_runner_names :: proc(t: ^testing.T) {
	specs := registry_specs()
	testing.expect(
		t,
		registry_problem_count(specs[1:], nil, {.App}, []string{"registry-b"}) == 0,
		"an extra runner name satisfies the app row",
	)
	testing.expect(
		t,
		registry_problem_count(specs[1:], nil, {.App}, []string{"registry-b", "registry-z"}) == 1,
		"an unknown extra runner name is rejected",
	)
}

@(test)
test_validate_registry_skips_variants :: proc(t: ^testing.T) {
	specs := []Test_Spec{{name = "scrub-perf", tier = .Hardware, scope = .App}}
	testing.expect(
		t,
		registry_problem_count(specs, nil, {.App}) == 0,
		"a variant row needs no own runner",
	)
}

@(test)
test_export_fixture_rows_register_their_sources_and_gates :: proc(t: ^testing.T) {
	zoom, zoom_known := test_spec_by_name("export-zoom")
	testing.expect(t, zoom_known, "export-zoom has a registry row")
	testing.expect_value(t, zoom.source, Test_Source.Multi_Track_Project)
	testing.expect_value(t, zoom.tier, Test_Tier.Hardware)
	testing.expect_value(t, zoom.scope, Test_Scope.App)
	zoom_config, zoom_config_known := config_for("export-zoom")
	testing.expect(t, zoom_config_known, "export-zoom has a config row")
	testing.expect(t, strings.contains(zoom_config.gates, "duration_s>=1.9"), "export-zoom gates the output duration")
	testing.expect(t, strings.contains(zoom_config.gates, "rmse=0.08"), "export-zoom gates the preview parity")
	testing.expect(t, strings.contains(zoom_config.gates, "zoom_rmse=0.08"), "export-zoom gates the zoomed parity")
	testing.expect(t, strings.contains(zoom_config.gates, "zoom_src_min=0.35"), "export-zoom gates the zoomed crop area")
	testing.expect(t, strings.contains(zoom_config.gates, "layers>=2"), "export-zoom requires the two-layer scene plan")
	testing.expect(t, strings.contains(zoom_config.gates, "audio_db>=-20"), "export-zoom keeps the audio level check")
	testing.expect(t, zoom_config.export_bpp, "export-zoom accepts the export bitrate")

	gpu, gpu_known := test_spec_by_name("export-gpu")
	testing.expect(t, gpu_known, "export-gpu has a registry row")
	testing.expect_value(t, gpu.source, Test_Source.Tiny_File)
	gpu_config, gpu_config_known := config_for("export-gpu")
	testing.expect(t, gpu_config_known, "export-gpu has a config row")
	testing.expect(t, gpu_config.export_bpp, "export-gpu accepts the export bitrate")
	parity, parity_known := test_spec_by_name("export-parity")
	testing.expect(t, parity_known, "export-parity has a registry row")
	testing.expect_value(t, parity.source, Test_Source.Tiny_File)
}

@(test)
test_bench_runners_are_registry_data :: proc(t: ^testing.T) {
	scrub, scrub_known := config_for("scrub")
	testing.expect(t, scrub_known, "the scrub row is registered")
	testing.expect_value(t, scrub.bench_runner, Bench_Runner.Bench)
	testing.expect_value(t, bench_runner_name(scrub.bench_runner), "bench")

	player, player_known := config_for("player")
	testing.expect(t, player_known, "the player row is registered")
	testing.expect_value(t, player.bench_runner, Bench_Runner.App)

	scrub_perf, perf_known := config_for("scrub-perf")
	testing.expect(t, perf_known, "the scrub perf row is registered")
	testing.expect_value(t, scrub_perf.bench_runner, Bench_Runner.Bench)

	commands, commands_known := config_for("commands")
	testing.expect(t, commands_known, "the commands row is registered")
	testing.expect_value(t, commands.bench_runner, Bench_Runner.None)
	testing.expect_value(t, bench_runner_name(commands.bench_runner), "none")
}
