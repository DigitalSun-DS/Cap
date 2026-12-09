package runplan

import "core:fmt"
import "core:strings"

import "../harness"

SUITE_PATH :: "src/runplan"

Mode :: enum u8 {
	Debug,
	Release,
}

mode_name :: proc(mode: Mode) -> string {
	switch mode {
	case .Debug:
		return "Debug"
	case .Release:
		return "Release"
	}
	return "Debug"
}

mode_from_name :: proc(name: string) -> (mode: Mode, ok: bool) {
	switch name {
	case "Debug", "debug":
		return .Debug, true
	case "Release", "release":
		return .Release, true
	}
	return .Debug, false
}

Rule :: enum u8 {
	Debug_Flag,
	Release_Flag,
	Perf_Flag,
	Tier,
	Realtime_Only,
	Functional_Only,
}

Request :: struct {
	tier:    int,
	only:    []string,
	debug:   bool,
	release: bool,
	perf:    bool,
}

Decision :: struct {
	mode: Mode,
	rule: Rule,
}

select_mode :: proc(request: Request) -> Decision {
	if request.debug {
		return {.Debug, .Debug_Flag}
	}
	if request.release {
		return {.Release, .Release_Flag}
	}
	if request.perf {
		return {.Release, .Perf_Flag}
	}
	if request.tier <= 1 {
		return {.Debug, .Tier}
	}
	if len(request.only) > 0 {
		known := false
		for name in request.only {
			spec, ok := spec_by_name(name)
			if !ok {
				continue
			}
			known = true
			config, has_config := harness.config_for(spec.name)
			if has_config && config.realtime {
				return {.Release, .Realtime_Only}
			}
		}
		if known {
			return {.Debug, .Functional_Only}
		}
	}
	return {.Release, .Tier}
}

rule_text :: proc(decision: Decision, tier: int, buf: []u8) -> string {
	switch decision.rule {
	case .Debug_Flag:
		return "forced by -DebugBuild"
	case .Release_Flag:
		return "forced by -ReleaseBuild"
	case .Perf_Flag:
		return "forced by -Perf"
	case .Tier:
		return fmt.bprintf(buf, "auto: tier %d", tier)
	case .Realtime_Only:
		return "auto: real-time -Only selection"
	case .Functional_Only:
		return "auto: functional -Only selection"
	}
	return ""
}

Only_Status :: enum u8 {
	Ok,
	Unknown,
	Wrong_Scope,
}

check_only :: proc(only: []string, headless: bool) -> (name: string, status: Only_Status) {
	for candidate in only {
		if strings.equal_fold(candidate, "packages") {
			continue
		}
		spec, known := spec_by_name(candidate)
		if !known {
			return candidate, .Unknown
		}
		if headless && spec.scope != .Headless && spec.scope != .Package {
			return candidate, .Wrong_Scope
		}
	}
	return "", .Ok
}

spec_by_name :: proc(name: string) -> (spec: harness.Test_Spec, ok: bool) {
	for candidate in harness.test_specs() {
		if strings.equal_fold(candidate.name, name) {
			return candidate, true
		}
	}
	return {}, false
}

Fixture :: enum u8 {
	Cut_Project,
	Tiny_Cut_Project,
	Tiny_File,
	Compare_File,
	Capture_File,
	Multi_Track_Project,
	Mixed_Project,
	Transition_Project,
}

fixture_name :: proc(fixture: Fixture) -> string {
	switch fixture {
	case .Cut_Project:
		return "cut_project"
	case .Tiny_Cut_Project:
		return "tiny_cut_project"
	case .Tiny_File:
		return "tiny_file"
	case .Compare_File:
		return "compare_file"
	case .Capture_File:
		return "capture_file"
	case .Multi_Track_Project:
		return "multi_track_project"
	case .Mixed_Project:
		return "mixed_project"
	case .Transition_Project:
		return "transition_project"
	}
	return ""
}

fixture_needs :: proc(request: Request, headless: bool) -> bit_set[Fixture] {
	needs: bit_set[Fixture] = {}
	for spec in harness.test_specs() {
		if !spec.json {
			continue
		}
		if spec.scope == .Package {
			continue
		}
		if headless && spec.scope != .Headless {
			continue
		}
		if int(spec.tier) < 1 || int(spec.tier) > request.tier {
			continue
		}
		if len(request.only) > 0 && !selected(request.only, spec.name) {
			continue
		}
		switch spec.source {
		case .Cut_Project:
			needs += {.Cut_Project}
		case .Tiny_Cut_Project:
			needs += {.Tiny_Cut_Project}
		case .Multi_Track_Project:
			needs += {.Multi_Track_Project}
		case .Mixed_Project:
			needs += {.Mixed_Project}
		case .Transition_Project:
			needs += {.Transition_Project}
		case .Tiny_File:
			needs += {.Tiny_File}
		case .Compare_File:
			needs += {.Compare_File}
		case .Capture_File:
			needs += {.Capture_File}
		case .None, .File, .File_Or_Project:
		}
	}
	return needs
}

selected :: proc(only: []string, name: string) -> bool {
	for candidate in only {
		if strings.equal_fold(candidate, name) {
			return true
		}
	}
	return false
}

selected_row_count :: proc(request: Request, headless: bool) -> int {
	count := 0
	for spec in harness.test_specs() {
		if !spec.json || spec.scope == .Package {
			continue
		}
		if headless && spec.scope != .Headless {
			continue
		}
		if int(spec.tier) < 1 || int(spec.tier) > request.tier {
			continue
		}
		if len(request.only) > 0 && !selected(request.only, spec.name) {
			continue
		}
		count += 1
	}
	return count
}

default_fixture :: proc(tier: int) -> string {
	if tier <= 1 {
		return ".build/fixtures/tiny-320x180-30.mp4"
	}
	return ".build/fixtures/sync-a-1080p60.mp4"
}

Build_Record :: struct {
	recorded_mode:      Mode,
	requested_mode:     Mode,
	recorded_defines:   string,
	requested_defines:  string,
	build_info_present: bool,
	hashes_match:       bool,
	build_key_present:  bool,
	key_matches:        bool,
	newest_source:      string,
	source_is_newer:    bool,
}

Stale :: enum u8 {
	Mode,
	Defines,
	Source_Tree,
	Build_Key,
	Newer_Source,
}

stale_kinds :: proc(record: Build_Record) -> bit_set[Stale] {
	stale: bit_set[Stale] = {}
	if record.recorded_mode != record.requested_mode {
		stale += {.Mode}
	}
	if record.requested_defines != "" && record.recorded_defines != record.requested_defines {
		stale += {.Defines}
	}
	if !record.build_info_present || !record.hashes_match {
		stale += {.Source_Tree}
	}
	if record.requested_defines != "" && (!record.build_key_present || !record.key_matches) {
		stale += {.Build_Key}
	}
	if record.source_is_newer && record.newest_source != "" {
		stale += {.Newer_Source}
	}
	return stale
}

stale_message :: proc(record: Build_Record) -> (text: string, count: int) {
	kinds := stale_kinds(record)
	if kinds == {} {
		return "", 0
	}
	builder := strings.builder_make()
	if .Mode in kinds {
		fmt.sbprintf(
			&builder,
			"recorded mode '%s' does not match the requested %s",
			mode_name(record.recorded_mode),
			mode_name(record.requested_mode),
		)
		count += 1
	}
	if .Defines in kinds {
		append_separator(&builder, count)
		fmt.sbprintf(
			&builder,
			"the binary was built for '%s' but this run needs '%s'",
			record.recorded_defines,
			record.requested_defines,
		)
		count += 1
	}
	if .Source_Tree in kinds {
		append_separator(&builder, count)
		if record.build_info_present {
			strings.write_string(&builder, "the source tree differs from the last build")
		} else {
			strings.write_string(&builder, "the binary has no build record")
		}
		count += 1
	}
	if .Build_Key in kinds {
		append_separator(&builder, count)
		if record.build_key_present {
			strings.write_string(&builder, "the BUI library key differs from the last build")
		} else {
			strings.write_string(&builder, "the binary has no recorded BUI library key")
		}
		count += 1
	}
	if .Newer_Source in kinds {
		append_separator(&builder, count)
		fmt.sbprintf(&builder, "%s is newer than the binary", record.newest_source)
		count += 1
	}
	return strings.to_string(builder), count
}

append_separator :: proc(builder: ^strings.Builder, count: int) {
	if count > 0 {
		strings.write_string(builder, "; ")
	}
}
