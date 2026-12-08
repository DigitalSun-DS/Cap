package harness

import "core:strings"
import "core:testing"

import "../testargs"

tests_has_gate :: proc(gates: []Gate, name: string, minimum: bool, value: f64) -> bool {
	for gate in gates {
		if gate.name != name {
			continue
		}
		if minimum {
			return gate.has_min && gate.min == value
		}
		return gate.has_max && gate.max == value
	}
	return false
}

@(test)
test_registry_templates_expand :: proc(t: ^testing.T) {
	args := testargs.defaults()
	for config in TEST_CONFIGS {
		_, args_ok := expand_list_text(config.args, &args)
		testing.expectf(t, args_ok, "%s has an unknown argument placeholder", config.name)
		_, gates_ok := expand_gate_list(config.gates, &args)
		testing.expectf(t, gates_ok, "%s has an unknown gate placeholder", config.name)
		_, perf_gates_ok := expand_gate_list(config.perf_gates, &args)
		testing.expectf(t, perf_gates_ok, "%s has an unknown perf gate placeholder", config.name)
		timeout := config.timeout
		if timeout == "" {
			timeout = DEFAULT_TEST_TIMEOUT
		}
		_, timeout_ok := expand_list_text(timeout, &args)
		testing.expectf(t, timeout_ok, "%s has an unknown timeout placeholder", config.name)
		_, wall_ok := expand_list_text(config.wall, &args)
		testing.expectf(t, wall_ok, "%s has an unknown wall placeholder", config.name)
	}
}

@(test)
test_threshold_values_use_the_runner_arguments :: proc(t: ^testing.T) {
	args := testargs.defaults()
	args.player_seconds = 5
	args.av_sync_seconds = 7

	value, ok := threshold_value("PlayerSeconds", &args)
	testing.expect(t, ok, "the player seconds resolve")
	testing.expect(t, value == 5, "the player seconds come from the arguments")

	value, ok = threshold_value("AvSyncSeconds", &args)
	testing.expect(t, ok, "the A/V seconds resolve")
	testing.expect(t, value == 7, "the A/V seconds come from the arguments")

	value, ok = threshold_value("PlayerTimeoutSeconds", &args)
	testing.expect(t, ok, "the player timeout resolves")
	testing.expect(t, value == 95, "the player timeout adds the base to the run length")

	value, ok = threshold_value("AvSyncTimeoutSeconds", &args)
	testing.expect(t, ok, "the A/V timeout resolves")
	testing.expect(t, value == 97, "the A/V timeout adds the base to the run length")

	value, ok = threshold_value("PlayerSeekDeltaMs", &args)
	testing.expect(t, ok, "the seek tolerance resolves")
	testing.expect(t, value == 100, "the seek tolerance is reported in milliseconds")
}

@(test)
test_expansion_formats_whole_and_fractional_values :: proc(t: ^testing.T) {
	args := testargs.defaults()
	text, ok := expand_list_text("--bench-steps {BenchSteps} --gate p95={MfDragP95Ms}", &args)
	testing.expect(t, ok, "the template expands")
	testing.expect(t, text == "--bench-steps 30 --gate p95=26", "whole values have no decimal point")

	args.player_seconds = 2.5
	text, ok = expand_list_text("--player-seconds {PlayerSeconds}", &args)
	testing.expect(t, ok, "the decimal template expands")
	testing.expect(t, text == "--player-seconds 2.5", "fractional values keep their decimals")

	text, ok = expand_list_text("{ScrubCacheBudgetBytes}", &args)
	testing.expect(t, ok, "the byte budget expands")
	testing.expect(t, text == "67108864", "a whole byte budget prints as an exact integer, not %g")
}

@(test)
test_unknown_placeholder_is_rejected :: proc(t: ^testing.T) {
	args := testargs.defaults()
	_, ok := expand_list_text("--gate {NoSuchThreshold}", &args)
	testing.expect(t, !ok, "an unknown placeholder is rejected")
	_, ok = expand_list_text("--gate {Unclosed", &args)
	testing.expect(t, !ok, "an unclosed placeholder is rejected")
}

@(test)
test_gate_list_skips_zero_optional_gates :: proc(t: ^testing.T) {
	args := testargs.defaults()
	gates, ok := expand_gate_list("a=1;b>=2;?c=0;?d=3", &args)
	testing.expect(t, ok, "the gate list parses")
	testing.expect(t, len(gates) == 3, "the zero optional gate is omitted")
	testing.expect(t, gates[0].name == "a" && gates[0].has_max && gates[0].max == 1, "a maximum gate is parsed")
	testing.expect(t, gates[1].name == "b" && gates[1].has_min && gates[1].min == 2, "a minimum gate is parsed")
	testing.expect(t, gates[2].name == "d" && gates[2].has_max && gates[2].max == 3, "a non-zero optional gate is kept")
}

@(test)
test_registry_scrub_gates_match_the_baseline :: proc(t: ^testing.T) {
	args := testargs.defaults()
	config, _ := config_for("scrub")
	gates, ok := expand_gate_list(config.perf_gates, &args)
	testing.expect(t, ok, "the scrub gates expand")
	if !ok {
		return
	}
	testing.expect(t, len(gates) == 6, "the zero seek gate is omitted")
	if len(gates) != 6 {
		return
	}
	testing.expect(t, tests_has_gate(gates, "drag_p95_ms", false, DEFAULT_THRESHOLDS.mf_drag_p95_ms), "the MF drag ceiling is the baseline")
	testing.expect(t, tests_has_gate(gates, "backend_mf", true, 1.0), "the MF backend must be used")
	testing.expect(t, tests_has_gate(gates, "cache_peak_bytes", false, DEFAULT_THRESHOLDS.scrub_cache_budget_bytes + DEFAULT_THRESHOLDS.scrub_cache_handoff_bytes), "the live cache peak allows the handoff frame")
	testing.expect(t, tests_has_gate(gates, "ui_block_max_ms", false, DEFAULT_THRESHOLDS.scrub_ui_block_gate_ms), "the UI thread stays bounded")
	testing.expect(t, tests_has_gate(gates, "scrub_misses", false, DEFAULT_THRESHOLDS.scrub_miss_gate), "served frames match requests")
	testing.expect(t, tests_has_gate(gates, "budget_bytes", false, DEFAULT_THRESHOLDS.scrub_cache_budget_bytes + DEFAULT_THRESHOLDS.scrub_cache_handoff_bytes), "the budget includes the release handoff")
}

@(test)
test_registry_player_timeouts_follow_the_arguments :: proc(t: ^testing.T) {
	args := testargs.defaults()
	args.player_seconds = 4
	config, _ := config_for("player")
	timeout, ok := expand_list_text(config.timeout, &args)
	testing.expect(t, ok, "the player timeout expands")
	testing.expect(t, timeout == "94", "the timeout follows the run length")
	testing.expect(t, config.realtime, "the player case is real-time")
}

@(test)
test_list_all_overrides_the_tier_limit :: proc(t: ^testing.T) {
	args := testargs.defaults()
	testing.expect(t, list_limit(0, false) == 0, "tier 0 stays tier 0 by default")
	testing.expect(t, list_limit(1, false) == 1, "the headless list stays tier 0-1 by default")
	testing.expect(t, list_limit(1, true) == 2, "the list_all flag lists every tier")
	testing.expect(t, list_limit(2, true) == 2, "the app list is unchanged")
	args.list_all = true
	testing.expect(t, args.list_all, "the argument carries the list_all flag")
}

@(test)
test_gate_list_json_emits_structured_bounds :: proc(t: ^testing.T) {
	args := testargs.defaults()
	gates, ok := expand_gate_list("drag_p95_ms=26;backend_mf>=1;?max_seek_ms=0", &args)
	testing.expect(t, ok, "the gate list parses")
	builder: strings.Builder
	strings.builder_init(&builder, context.temp_allocator)
	defer strings.builder_destroy(&builder)
	write_gate_list_json(&builder, gates)
	text := strings.to_string(builder)
	expected := ",\"gate_list\":[{\"metric\":\"drag_p95_ms\",\"min\":null,\"max\":26},{\"metric\":\"backend_mf\",\"min\":1,\"max\":null}]"
	testing.expectf(t, text == expected, "the gate list JSON is %s", text)
}
