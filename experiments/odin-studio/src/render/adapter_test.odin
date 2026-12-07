package render

import "core:testing"

TEST_ADAPTERS := [3]Adapter {
	{index = 0, name = "Intel UHD Graphics", vendor_id = 0x8086, vram_mb = 0, software = false},
	{index = 1, name = "NVIDIA GeForce RTX", vendor_id = 0x10DE, vram_mb = 6144, software = false},
	{index = 2, name = "Microsoft Basic Render", vendor_id = 0x1414, vram_mb = 0, software = true},
}

@(test)
test_choose_adapter_auto_takes_the_first_hardware :: proc(t: ^testing.T) {
	index, ok := choose_adapter(TEST_ADAPTERS[:], .Auto)
	testing.expect(t, ok && index == 0, "auto takes the display adapter")
}

@(test)
test_choose_adapter_discrete_prefers_the_dgpu :: proc(t: ^testing.T) {
	index, ok := choose_adapter(TEST_ADAPTERS[:], .Discrete)
	testing.expect(t, ok && index == 1, "discrete takes the NVIDIA adapter")
}

@(test)
test_choose_adapter_integrated_prefers_intel :: proc(t: ^testing.T) {
	index, ok := choose_adapter(TEST_ADAPTERS[:], .Integrated)
	testing.expect(t, ok && index == 0, "integrated takes the Intel adapter")
}

@(test)
test_choose_adapter_requires_the_requested_class :: proc(t: ^testing.T) {
	hybrid := [2]Adapter {
		{index = 3, vendor_id = 0x8086, vram_mb = 0},
		{index = 4, vendor_id = 0x1414, vram_mb = 0, software = true},
	}
	_, has_discrete := choose_adapter(hybrid[:], .Discrete)
	testing.expect(t, !has_discrete, "an integrated-only list has no discrete adapter")

	_, has_hardware := choose_adapter(hybrid[1:], .Auto)
	testing.expect(t, !has_hardware, "a software-only list has no adapter")
}

@(test)
test_choose_adapter_classifies_by_dedicated_vram :: proc(t: ^testing.T) {
	classed := [3]Adapter {
		{index = 0, vendor_id = 0x8086, vram_mb = 0},
		{index = 1, vendor_id = 0x1002, vram_mb = 512},
		{index = 2, vendor_id = 0x8086, vram_mb = 8192},
	}
	index, ok := choose_adapter(classed[:], .Discrete)
	testing.expect(t, ok && index == 2, "an Intel Arc with dedicated memory is discrete")
	index, ok = choose_adapter(classed[:], .Integrated)
	testing.expect(t, ok && index == 0, "integrated takes the smallest dedicated-memory adapter")
}

@(test)
test_pool_budget_admits_and_rejects :: proc(t: ^testing.T) {
	state := Pool_State{}
	testing.expect(t, pool_keep(state, 1024), "a fresh pool admits a small target")
	testing.expect(t, !pool_keep(state, 0), "an empty target is not pooled")
	testing.expect(t, !pool_keep(state, POOL_BUDGET_BYTES + 1), "a target over the budget is not pooled")
	full := Pool_State {
		free_count = POOL_MAX_FREE,
	}
	testing.expect(t, !pool_keep(full, 1024), "the free count is bounded")
	near := Pool_State {
		free_bytes = POOL_BUDGET_BYTES - 1024,
	}
	testing.expect(t, !pool_keep(near, 2048), "the byte budget is bounded")
	testing.expect(t, pool_keep(near, 1024), "the last bytes are usable")
}

@(test)
test_pool_budget_covers_two_transition_targets :: proc(t: ^testing.T) {
	one := pool_bytes(1920, 1080)
	testing.expect(t, pool_keep(Pool_State{}, one), "the first 1080p target is pooled")
	testing.expect(t, pool_keep(Pool_State{free_bytes = one}, one), "the second 1080p target is pooled")
	testing.expect(t, pool_keep(Pool_State{free_bytes = POOL_BUDGET_BYTES - 2 * one}, 2 * one), "two transition targets fit together")
	near := Pool_State {
		free_bytes = POOL_BUDGET_BYTES - one,
	}
	testing.expect(t, !pool_keep(near, 2 * one), "two targets past the byte budget are rejected")
}

@(test)
test_pool_bytes_uses_rgba8 :: proc(t: ^testing.T) {
	testing.expect(t, pool_bytes(320, 180) == 320 * 180 * 4, "a target is four bytes per pixel")
	testing.expect(t, pool_bytes(0, 180) == 0, "an empty target has no bytes")
}

@(test)
test_resolve_adapter_index_matches_the_exact_name :: proc(t: ^testing.T) {
	index, resolution := resolve_adapter_index(TEST_ADAPTERS[:], "NVIDIA GeForce RTX")
	testing.expect(t, index == 1 && resolution == .Matched, "an exact adapter name resolves to its index")
}

@(test)
test_resolve_adapter_index_matches_a_name_case_insensitively :: proc(t: ^testing.T) {
	index, resolution := resolve_adapter_index(TEST_ADAPTERS[:], "nvidia geforce rtx")
	testing.expect(t, index == 1 && resolution == .Matched, "an adapter name matches regardless of case")
}

@(test)
test_resolve_adapter_index_keeps_legacy_discrete :: proc(t: ^testing.T) {
	index, resolution := resolve_adapter_index(TEST_ADAPTERS[:], "discrete")
	testing.expect(t, index == 1 && resolution == .Matched, "a legacy discrete preference still picks the dgpu")
}

@(test)
test_resolve_adapter_index_keeps_legacy_integrated :: proc(t: ^testing.T) {
	index, resolution := resolve_adapter_index(TEST_ADAPTERS[:], "integrated")
	testing.expect(t, index == 0 && resolution == .Matched, "a legacy integrated preference still picks the igpu")
}

@(test)
test_resolve_adapter_index_reports_an_unmatched_explicit_name :: proc(t: ^testing.T) {
	index, resolution := resolve_adapter_index(TEST_ADAPTERS[:], "Some Removed GPU")
	testing.expect(t, index == -1 && resolution == .Unmatched, "an unknown adapter name is an unmatched explicit request")
}

@(test)
test_resolve_adapter_index_reports_an_unmatched_legacy_preference :: proc(t: ^testing.T) {
	integrated_only := [1]Adapter {
		{index = 0, name = "Intel UHD Graphics", vendor_id = 0x8086, vram_mb = 0},
	}
	index, resolution := resolve_adapter_index(integrated_only[:], "discrete")
	testing.expect(t, index == -1 && resolution == .Unmatched, "a discrete request with no dgpu is unmatched, not auto")
}

@(test)
test_resolve_adapter_index_never_name_matches_software :: proc(t: ^testing.T) {
	index, resolution := resolve_adapter_index(TEST_ADAPTERS[:], "Microsoft Basic Render")
	testing.expect(t, index == -1 && resolution == .Unmatched, "a software adapter is not matched by name")
}

@(test)
test_resolve_adapter_index_resolves_auto :: proc(t: ^testing.T) {
	index, resolution := resolve_adapter_index(TEST_ADAPTERS[:], "auto")
	testing.expect(t, index == 0 && resolution == .Auto, "auto takes the first hardware adapter")
	index, resolution = resolve_adapter_index(TEST_ADAPTERS[:], "")
	testing.expect(t, index == 0 && resolution == .Auto, "an empty setting is auto")
}

@(test)
test_resolve_adapter_index_is_negative_for_an_empty_list :: proc(t: ^testing.T) {
	index, resolution := resolve_adapter_index(nil, "auto")
	testing.expect(t, index == -1 && resolution == .Auto, "no adapters resolves auto to -1")
	index, resolution = resolve_adapter_index(nil, "discrete")
	testing.expect(t, index == -1 && resolution == .Unmatched, "an explicit request with no adapters is unmatched")
}

@(test)
test_preference_from_name_is_case_insensitive :: proc(t: ^testing.T) {
	testing.expect(t, preference_from_name("AUTO") == .Auto, "an upper-case auto is auto")
	testing.expect(t, preference_from_name("Integrated") == .Integrated, "a mixed-case integrated is integrated")
	testing.expect(t, preference_from_name("dIsCrEtE") == .Discrete, "a mixed-case discrete is discrete")
}

@(test)
test_preference_from_name_falls_back_to_auto :: proc(t: ^testing.T) {
	testing.expect(t, preference_from_name("") == .Auto, "an empty name is auto")
	testing.expect(t, preference_from_name("gpu") == .Auto, "an unknown name is auto")
}

@(test)
test_preference_names_round_trip :: proc(t: ^testing.T) {
	testing.expect(t, preference_name(preference_from_name("auto")) == "auto", "auto round trips")
	testing.expect(t, preference_name(preference_from_name("integrated")) == "integrated", "integrated round trips")
	testing.expect(t, preference_name(preference_from_name("discrete")) == "discrete", "discrete round trips")
}
