package runplan

import "core:testing"

@(test)
test_select_mode_matches_the_tier_and_flags :: proc(t: ^testing.T) {
	Cases :: struct {
		request: Request,
		mode:    Mode,
		rule:    Rule,
	}
	cases := [?]Cases {
		{{tier = 0}, .Debug, .Tier},
		{{tier = 1}, .Debug, .Tier},
		{{tier = 2}, .Release, .Tier},
		{{tier = 2, only = []string{"commands"}}, .Debug, .Functional_Only},
		{{tier = 2, only = []string{"decode"}}, .Debug, .Functional_Only},
		{{tier = 2, only = []string{"player"}}, .Release, .Realtime_Only},
		{{tier = 2, only = []string{"commands", "player"}}, .Release, .Realtime_Only},
		{{tier = 2, only = []string{"model"}}, .Debug, .Functional_Only},
		{{tier = 2, only = []string{"nope"}}, .Release, .Tier},
		{{tier = 2, only = []string{"NOPE"}, perf = true}, .Release, .Perf_Flag},
		{{tier = 0, only = []string{"nope"}}, .Debug, .Tier},
		{{tier = 2, release = true}, .Release, .Release_Flag},
		{{tier = 2, debug = true}, .Debug, .Debug_Flag},
		{{tier = 2, debug = true, perf = true}, .Debug, .Debug_Flag},
	}
	for index in 0 ..< len(cases) {
		decision := select_mode(cases[index].request)
		testing.expectf(t, decision.mode == cases[index].mode, "case %d mode %v, want %v", index, decision.mode, cases[index].mode)
		testing.expectf(t, decision.rule == cases[index].rule, "case %d rule %v, want %v", index, decision.rule, cases[index].rule)
	}
}

@(test)
test_rule_text_names_the_selection :: proc(t: ^testing.T) {
	buf: [64]u8
	testing.expect_value(t, rule_text({.Debug, .Debug_Flag}, 2, buf[:]), "forced by -DebugBuild")
	testing.expect_value(t, rule_text({.Release, .Perf_Flag}, 2, buf[:]), "forced by -Perf")
	testing.expect_value(t, rule_text({.Release, .Tier}, 2, buf[:]), "auto: tier 2")
	testing.expect_value(t, rule_text({.Debug, .Functional_Only}, 2, buf[:]), "auto: functional -Only selection")
	testing.expect_value(t, rule_text({.Release, .Realtime_Only}, 2, buf[:]), "auto: real-time -Only selection")
}

@(test)
test_check_only_rejects_unknown_and_out_of_scope_names :: proc(t: ^testing.T) {
	name, status := check_only([]string{"commands"}, false)
	testing.expect_value(t, status, Only_Status.Ok)
	testing.expect_value(t, name, "")

	name, status = check_only([]string{"COMMANDS"}, true)
	testing.expect_value(t, status, Only_Status.Wrong_Scope)
	testing.expect_value(t, name, "COMMANDS")

	name, status = check_only([]string{"decode-ffmpeg"}, true)
	testing.expect_value(t, status, Only_Status.Ok)
	testing.expect_value(t, name, "")

	name, status = check_only([]string{"model"}, true)
	testing.expect_value(t, status, Only_Status.Ok)
	testing.expect_value(t, name, "")

	name, status = check_only([]string{"packages"}, true)
	testing.expect_value(t, status, Only_Status.Ok)

	name, status = check_only([]string{"nope"}, false)
	testing.expect_value(t, status, Only_Status.Unknown)
	testing.expect_value(t, name, "nope")
}

@(test)
test_fixture_needs_follow_the_selected_rows :: proc(t: ^testing.T) {
	testing.expect_value(t, fixture_needs({tier = 0}, false), bit_set[Fixture]{})
	testing.expect_value(
		t,
		fixture_needs({tier = 1}, true),
		bit_set[Fixture]{.Tiny_File, .Multi_Track_Project},
	)
	testing.expect_value(
		t,
		fixture_needs({tier = 2}, false),
		bit_set[Fixture]{
			.Tiny_File,
			.Tiny_Cut_Project,
			.Compare_File,
			.Capture_File,
			.Cut_Project,
			.Multi_Track_Project,
			.Mixed_Project,
			.Transition_Project,
		},
	)
	testing.expect_value(t, fixture_needs({tier = 2, only = []string{"commands"}}, false), bit_set[Fixture]{})
	testing.expect_value(t, fixture_needs({tier = 2, only = []string{"decode"}}, false), bit_set[Fixture]{})
	testing.expect_value(t, fixture_needs({tier = 2, only = []string{"lifecycle"}}, false), bit_set[Fixture]{.Tiny_Cut_Project})
	testing.expect_value(t, fixture_needs({tier = 1, only = []string{"multi-track"}}, true), bit_set[Fixture]{.Multi_Track_Project})
	testing.expect_value(t, fixture_needs({tier = 2, only = []string{"export-zoom"}}, false), bit_set[Fixture]{.Multi_Track_Project})
	testing.expect_value(t, fixture_needs({tier = 2, only = []string{"export-parity"}}, false), bit_set[Fixture]{.Tiny_File})
	testing.expect_value(t, fixture_needs({tier = 2, only = []string{"export-parity-transition"}}, false), bit_set[Fixture]{.Transition_Project})
	testing.expect_value(t, fixture_needs({tier = 2, only = []string{"export-parity-mixed"}}, false), bit_set[Fixture]{.Mixed_Project})
	testing.expect_value(t, fixture_needs({tier = 2, only = []string{"player-mixed"}}, false), bit_set[Fixture]{.Mixed_Project})
	testing.expect_value(t, fixture_needs({tier = 2, only = []string{"decode-compare"}}, false), bit_set[Fixture]{.Compare_File})
	testing.expect_value(t, fixture_needs({tier = 2, only = []string{"scrub-capture"}}, false), bit_set[Fixture]{.Capture_File})
	testing.expect_value(t, fixture_needs({tier = 2, only = []string{"commands"}}, true), bit_set[Fixture]{})
}

@(test)
test_default_fixture_follows_the_tier :: proc(t: ^testing.T) {
	testing.expect(t, default_fixture(0) == default_fixture(1), "tier 0 and 1 share the tiny fixture")
	testing.expect(t, default_fixture(1) != default_fixture(2), "tier 2 uses the full fixture")
}

@(test)
test_stale_kinds_cover_every_condition :: proc(t: ^testing.T) {
	fresh := Build_Record {
		recorded_mode      = .Debug,
		requested_mode     = .Debug,
		recorded_defines   = "suite",
		requested_defines  = "suite",
		build_info_present = true,
		hashes_match       = true,
		build_key_present  = true,
		key_matches        = true,
		newest_source      = "main.odin",
		source_is_newer    = false,
	}
	testing.expect_value(t, stale_kinds(fresh), bit_set[Stale]{})

	record := fresh
	record.recorded_mode = .Release
	testing.expect_value(t, stale_kinds(record), bit_set[Stale]{.Mode})

	record = fresh
	record.recorded_defines = "app"
	testing.expect_value(t, stale_kinds(record), bit_set[Stale]{.Defines})

	record = fresh
	record.hashes_match = false
	testing.expect_value(t, stale_kinds(record), bit_set[Stale]{.Source_Tree})

	record = fresh
	record.key_matches = false
	testing.expect_value(t, stale_kinds(record), bit_set[Stale]{.Build_Key})

	record = fresh
	record.source_is_newer = true
	testing.expect_value(t, stale_kinds(record), bit_set[Stale]{.Newer_Source})

	record = fresh
	record.build_info_present = false
	record.hashes_match = false
	record.build_key_present = false
	record.key_matches = false
	testing.expectf(
		t,
		stale_kinds(record) == bit_set[Stale]{.Source_Tree, .Build_Key},
		"an absent build record is stale",
	)

	record = fresh
	record.requested_defines = ""
	record.recorded_defines = "app"
	record.build_key_present = false
	record.key_matches = false
	testing.expectf(t, stale_kinds(record) == bit_set[Stale]{}, "a headless record needs neither defines nor a BUI key")

	record = fresh
	record.build_info_present = false
	record.hashes_match = false
	record.requested_defines = ""
	record.key_matches = false
	testing.expectf(
		t,
		stale_kinds(record) == bit_set[Stale]{.Source_Tree},
		"a headless record without build info is stale",
	)
}

@(test)
test_stale_message_names_each_problem :: proc(t: ^testing.T) {
	fresh := Build_Record {
		recorded_mode      = .Debug,
		requested_mode     = .Debug,
		recorded_defines   = "suite",
		requested_defines  = "suite",
		build_info_present = true,
		hashes_match       = true,
		build_key_present  = true,
		key_matches        = true,
		newest_source      = "editor.odin",
		source_is_newer    = false,
	}
	text, count := stale_message(fresh)
	testing.expect_value(t, count, 0)
	testing.expect_value(t, text, "")

	record := fresh
	record.recorded_mode = .Release
	mode_text, mode_count := stale_message(record)
	testing.expect_value(t, mode_count, 1)
	testing.expect_value(t, mode_text, "recorded mode 'Release' does not match the requested Debug")
	delete(mode_text)

	record = fresh
	record.recorded_defines = "app"
	defines_text, _ := stale_message(record)
	testing.expect_value(t, defines_text, "the binary was built for 'app' but this run needs 'suite'")
	delete(defines_text)

	record = fresh
	record.hashes_match = false
	record.key_matches = false
	record.source_is_newer = true
	several_text, several_count := stale_message(record)
	testing.expect_value(t, several_count, 3)
	testing.expect_value(
		t,
		several_text,
		"the source tree differs from the last build; the BUI library key differs from the last build; editor.odin is newer than the binary",
	)
	delete(several_text)

	record = fresh
	record.build_info_present = false
	record.hashes_match = false
	record.build_key_present = false
	record.key_matches = false
	absent_text, absent_count := stale_message(record)
	testing.expect_value(t, absent_count, 2)
	testing.expect_value(
		t,
		absent_text,
		"the binary has no build record; " +
		"the binary has no recorded BUI library key",
	)
	delete(absent_text)
}
