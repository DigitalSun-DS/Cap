package suite

import "core:fmt"
import "core:os"
import "core:os/os2"
import "core:path/filepath"
import "core:strings"
import "core:testing"
import "core:time"

import "../harness"
import "../project_io"
import "../testargs"

test_paths :: proc() -> Paths {
	return resolve_paths("C:/studio", "", "")
}

test_args :: proc() -> testargs.Args {
	return testargs.defaults()
}

proxy_test_paths :: proc(t: ^testing.T) -> Paths {
	base := os.get_env("CAP_TEST_DIR")
	if base == "" {
		base = os.get_env("TEMP")
	}
	unique := time.time_to_unix_nano(time.now())
	dir := ""
	if base == "" {
		dir = fmt.tprintf("odin-studio-suite-proxy-test-%d", unique)
	} else {
		defer delete(base)
		dir = fmt.tprintf("%s/odin-studio-suite-proxy-test-%d", base, unique)
	}
	_ = os2.make_directory_all(dir)
	paths: Paths
	names := [2]string{"sync-a-1080p60.mp4", "sync-capture-1080p60.mp4"}
	for name in names {
		original := filepath.join([]string{dir, name}, context.temp_allocator) or_else name
		_ = os2.write_entire_file_from_string(original, "fixture")
		proxy := project_io.proxy_path(original, context.temp_allocator)
		_ = os2.write_entire_file_from_string(proxy, "proxy")
		testing.expect(t, project_io.write_proxy_stamp(original, 1920, wanted_proxy_encoder_name()), "stamp the proxy")
		if name == "sync-a-1080p60.mp4" {
			paths.fixture = original
		} else {
			paths.capture_fixture = original
		}
	}
	return paths
}

@(test)
test_resolve_paths_derives_the_generated_fixtures :: proc(t: ^testing.T) {
	paths := test_paths()
	testing.expect(t, strings.has_suffix(paths.fixture, "sync-a-1080p60.mp4"), "the default fixture is the 1080p60 sync clip")
	testing.expect(t, strings.has_suffix(paths.compare_fixture, "bars-1080p60.mp4"), "the compare fixture is next to the default fixture")
	testing.expect(t, filepath.dir(paths.compare_fixture, context.temp_allocator) == filepath.dir(paths.fixture, context.temp_allocator), "the compare fixture shares the fixture directory")
	testing.expect(t, strings.has_suffix(paths.capture_fixture, "sync-capture-1080p60.mp4"), "the capture fixture is next to the default fixture")
	testing.expect(t, strings.has_suffix(paths.tiny_fixture, "tiny-320x180-30.mp4"), "the tiny fixture shares the fixture directory")
	testing.expect(t, filepath.dir(paths.tiny_fixture, context.temp_allocator) == filepath.dir(paths.fixture, context.temp_allocator), "the tiny fixture is derived from the fixture directory")
	testing.expect(t, strings.has_suffix(paths.cut_project, "cut-project.capodin.json"), "the cut project is the default one")
	testing.expect(t, strings.has_suffix(paths.tiny_cut_project, "cut-tiny-project.capodin.json"), "the tiny cut project is the default one")
	testing.expect(t, strings.has_suffix(paths.multi_track_project, "multi-track-project.capodin.json"), "the multi-track project is the default one")
	testing.expect(t, filepath.dir(paths.multi_track_project, context.temp_allocator) == filepath.dir(paths.cut_project, context.temp_allocator), "the multi-track project shares the default directory")
	testing.expect(t, strings.has_suffix(paths.mixed_project, "mixed-res-project.capodin.json"), "the mixed-resolution project is the default one")
	testing.expect(t, paths.open_project == "", "no project is opened by default")
}

@(test)
test_fixture_override_moves_the_directory_files :: proc(t: ^testing.T) {
	paths := resolve_paths("C:/studio", "C:/media/bars.mp4", "")
	testing.expect(t, strings.has_suffix(paths.fixture, "bars.mp4"), "the override is the fixture")
	testing.expect(t, paths.compare_fixture == paths.fixture, "a custom fixture is its own compare file")
	testing.expect(t, strings.has_suffix(paths.tiny_fixture, "tiny-320x180-30.mp4"), "the tiny fixture keeps its name")
	testing.expect(t, strings.has_suffix(filepath.dir(paths.tiny_fixture, context.temp_allocator), "media"), "the tiny fixture follows the override directory")
	testing.expect(t, strings.has_suffix(paths.cut_project, "cut-project.capodin.json"), "the cut project keeps the default directory")
}

@(test)
test_open_project_replaces_the_cut_project :: proc(t: ^testing.T) {
	paths := resolve_paths("C:/studio", "", "C:/media/two-source.capodin.json")
	testing.expect(t, strings.has_suffix(paths.open_project, "two-source.capodin.json"), "the open project is resolved")
	testing.expect(t, paths.cut_project == paths.open_project, "the open project feeds cut_project")
	testing.expect(t, paths.transition_project == paths.open_project, "the open project feeds transition_project")
	testing.expect(t, paths.mixed_project == paths.open_project, "the open project feeds mixed_project")
}

@(test)
test_selection_replaces_a_perf_scale_row :: proc(t: ^testing.T) {
	args := test_args()
	paths := test_paths()

	plain := Select{tier = 2, only = "player", scopes = .App}
	rows, problems := select_rows(plain, paths, &args)
	testing.expectf(t, len(problems) == 0, "the functional player row is scheduled: %v", problems)
	testing.expect(t, len(rows) == 1, "only one player row runs")
	testing.expect(t, rows[0].name == "player", "the check name is the base name")
	testing.expect(t, rows[0].args == "--player-seconds 3", "the default row keeps correctness scale")
	testing.expect(t, len(rows[0].perf_gates) == 0, "the default row carries no acceptance gates")

	perf := Select{tier = 2, only = "player", perf = true, scopes = .App}
	perf_rows, perf_problems := select_rows(perf, paths, &args)
	testing.expectf(t, len(perf_problems) == 0, "the measurement row is scheduled: %v", perf_problems)
	testing.expect(t, len(perf_rows) == 1, "the perf row replaces its base")
	testing.expect(t, perf_rows[0].name == "player", "the perf row runs under the base name")
	testing.expect(t, perf_rows[0].args == "--player-seconds 60", "the perf row uses the acceptance length")
	testing.expect(t, perf_rows[0].desktop, "the perf row inherits the base desktop requirement")
	testing.expect(t, perf_rows[0].timeout > 0, "the perf row has a timeout")
}

@(test)
test_selection_skips_perf_variants_without_perf :: proc(t: ^testing.T) {
	args := test_args()
	paths := proxy_test_paths(t)
	defer os2.remove_all(filepath.dir(paths.fixture, context.temp_allocator))
	rows, problems := select_rows(Select{tier = 2, scopes = .App}, paths, &args)
	testing.expectf(t, len(problems) == 0, "the tier 2 rows are scheduled: %v", problems)
	base := -1
	variant := -1
	for row, index in rows {
		if row.name == "scrub" {
			base = index
		}
		if row.name == "scrub-perf" {
			variant = index
		}
	}
	testing.expect(t, base >= 0, "the base scrub row is scheduled")
	testing.expect(t, variant < 0, "a non-perf selection leaves the perf variant out")
	if base >= 0 {
		testing.expect(t, rows[base].base == "scrub", "the base row keeps the scrub name")
	}
}

@(test)
test_selection_rejects_an_app_row_for_the_headless_binary :: proc(t: ^testing.T) {
	args := test_args()
	paths := test_paths()
	rows, problems := select_rows(Select{tier = 2, only = "commands", scopes = .Headless}, paths, &args)
	testing.expect(t, rows == nil, "no row is scheduled")
	testing.expect(t, len(problems) == 1, "the selection reports one problem")
	testing.expectf(t, strings.contains(problems[0], "app row"), "the problem names the scope: %s", problems[0])
}

@(test)
test_unknown_only_name_is_reported :: proc(t: ^testing.T) {
	args := test_args()
	paths := test_paths()
	rows, problems := select_rows(Select{tier = 2, only = "nosuchcase", scopes = .App}, paths, &args)
	testing.expect(t, rows == nil, "no row is scheduled")
	testing.expect(t, len(problems) == 1, "the unknown name is reported")
	testing.expectf(t, strings.contains(problems[0], "nosuchcase"), "the problem names the case: %s", problems[0])
}

@(test)
test_skip_benchmarks_drops_the_scrub_rows :: proc(t: ^testing.T) {
	args := test_args()
	paths := proxy_test_paths(t)
	defer os2.remove_all(filepath.dir(paths.fixture, context.temp_allocator))
	rows, problems := select_rows(Select{tier = 2, skip_benchmarks = true, scopes = .App}, paths, &args)
	testing.expectf(t, len(problems) == 0, "the remaining tier 2 rows are scheduled: %v", problems)
	for row in rows {
		testing.expectf(t, !row.benchmark, "%s is not a benchmark row", row.name)
	}
	kept, kept_problems := select_rows(Select{tier = 2, only = "scrub", skip_benchmarks = true, scopes = .App}, paths, &args)
	testing.expectf(t, len(kept_problems) == 0, "an explicit scrub selection is kept: %v", kept_problems)
	testing.expect(t, len(kept) == 1 && kept[0].name == "scrub", "an explicit selection ignores -SkipBenchmarks")
	testing.expect(t, kept[0].benchmark, "the scrub row carries its benchmark flag")
	if len(kept) == 1 {
		kept_args := row_arguments(kept[0], paths, false)
		testing.expect(t, len(kept_args) > 3 && strings.has_suffix(kept_args[3], ".proxy.mp4"), "the scrub row opens the fixture proxy")
	}
}

@(test)
test_rank_prefers_the_preferred_rows :: proc(t: ^testing.T) {
	args := test_args()
	paths := test_paths()
	rows, _ := select_rows(Select{tier = 1, scopes = .Headless}, paths, &args)
	preferred_seen := false
	for row in rows {
		if !row.preferred {
			preferred_seen = true
		} else {
			testing.expectf(t, !preferred_seen, "%s is preferred but scheduled after a non-preferred row", row.name)
		}
	}
}

@(test)
test_arguments_follow_the_source_kind :: proc(t: ^testing.T) {
	args := test_args()
	paths := test_paths()

	export_gpu_rows, _ := select_rows(Select{tier = 2, only = "export-gpu", scopes = .App}, paths, &args)
	testing.expect(t, len(export_gpu_rows) == 1, "the export-gpu row is selected")
	export_gpu_args := row_arguments(export_gpu_rows[0], paths, false)
	testing.expect(t, export_gpu_args[0] == "--test" && export_gpu_args[1] == "export-gpu", "the test name comes first")
	testing.expect(t, export_gpu_args[2] == "--open" && export_gpu_args[3] == paths.tiny_fixture, "the tiny fixture is opened")

	export_ui_rows, _ := select_rows(Select{tier = 2, only = "export-ui", scopes = .App}, paths, &args)
	export_ui_args := row_arguments(export_ui_rows[0], paths, false)
	testing.expect(t, export_ui_args[2] == "--open-project" && export_ui_args[3] == paths.tiny_cut_project, "the cut project is opened as a project")

	multi_rows, multi_problems := select_rows(Select{tier = 1, only = "multi-track", scopes = .Headless}, paths, &args)
	testing.expectf(t, len(multi_problems) == 0, "the multi-track row is scheduled: %v", multi_problems)
	if len(multi_rows) == 1 {
		multi_args := row_arguments(multi_rows[0], paths, false)
		testing.expect(t, multi_args[2] == "--open-project" && multi_args[3] == paths.multi_track_project, "the multi-track project is opened as a project")
	}

	export_zoom_rows, export_zoom_problems := select_rows(Select{tier = 2, only = "export-zoom", scopes = .App}, paths, &args)
	testing.expectf(t, len(export_zoom_problems) == 0, "the export-zoom row is scheduled: %v", export_zoom_problems)
	if len(export_zoom_rows) == 1 {
		export_zoom_args := row_arguments(export_zoom_rows[0], paths, false)
		testing.expect(t, export_zoom_args[2] == "--open-project" && export_zoom_args[3] == paths.multi_track_project, "the export-zoom project is opened as a project")
	}

	mixed_rows, mixed_problems := select_rows(Select{tier = 2, only = "export-parity-mixed", scopes = .App}, paths, &args)
	testing.expectf(t, len(mixed_problems) == 0, "the mixed parity variant is scheduled: %v", mixed_problems)
	if len(mixed_rows) == 1 {
		mixed_args := row_arguments(mixed_rows[0], paths, false)
		testing.expect(t, mixed_args[2] == "--open-project" && mixed_args[3] == paths.mixed_project, "a variant switches to the mixed project")
	}

	player_rows, _ := select_rows(Select{tier = 2, only = "player", perf = true, scopes = .App}, paths, &args)
	player_args := row_arguments(player_rows[0], paths, true)
	perf_flags := 0
	gates: [dynamic]string
	for index in 0 ..< len(player_args) {
		if player_args[index] == "--perf" {
			perf_flags += 1
		}
		if player_args[index] == "--gate" && index + 1 < len(player_args) {
			append(&gates, player_args[index + 1])
		}
	}
	defer delete(gates)
	testing.expect(t, perf_flags == 1, "the perf flag is passed once")
	testing.expect(t, has_gate(gates[:], "drop_pct=2"), "the acceptance row keeps its own drop gate")
	testing.expect(t, has_gate(gates[:], "fps_ratio>=90"), "the always-on fps gate is passed")
	testing.expect(t, has_gate(gates[:], "drops=0"), "the acceptance drop gate is passed")
	testing.expect(t, has_gate(gates[:], "fps_ratio>=98"), "the acceptance fps gate is passed")
	interval := number_text(harness.DEFAULT_THRESHOLDS.player_interval_p99_ms)
	testing.expectf(t, has_gate(gates[:], fmt.tprintf("interval_p99_ms=%s", interval)), "the interval gate is passed")
	lag := number_text(harness.DEFAULT_THRESHOLDS.player_lag_p95_ms)
	testing.expectf(t, has_gate(gates[:], fmt.tprintf("lag_p95_ms=%s", lag)), "the lag gate is passed")
}

@(test)
test_gate_arguments_use_the_field_operator :: proc(t: ^testing.T) {
	testing.expect(t, gate_argument({name = "drops", max = 0, has_max = true}) == "drops=0", "a maximum uses =")
	testing.expect(t, gate_argument({name = "fps_ratio", min = 98, has_min = true}) == "fps_ratio>=98", "a minimum uses >=")
	testing.expect(t, number_text(26) == "26", "a whole number has no decimals")
	testing.expect(t, number_text(0.125) == "0.125", "three decimals are kept")
	testing.expect(t, number_text(0.12) == "0.12", "trailing zeros are trimmed")
}

@(test)
test_parse_outcome_reads_the_result_line :: proc(t: ^testing.T) {
	text := "stage line\n{\"test\":\"decode\",\"tier\":2,\"ok\":true,\"seconds\":0.532,\"metrics\":{\"frames\":7,\"drops\":0},\"detail\":\"all good\"}\nepilogue"
	outcome, ok := parse_outcome(text)
	testing.expect(t, ok, "the JSON line is found")
	testing.expect(t, outcome.ok, "ok is parsed")
	testing.expect(t, outcome.tier == 2, "the tier is parsed")
	testing.expect(t, outcome.seconds > 0.53 && outcome.seconds < 0.54, "the case seconds are parsed")
	testing.expect(t, outcome.count == 2, "both metrics are parsed")
	testing.expect(t, outcome.metrics[0].name == "drops", "the metrics are sorted by name")
	testing.expect(t, outcome.metrics[1].value == 7, "the metric value is parsed")
	testing.expect(t, outcome.detail == "all good", "the detail is parsed")
	testing.expect(t, format_measured(outcome) == "drops=0, frames=7", "the measured text lists every metric")
}

@(test)
test_parse_outcome_rejects_bad_lines :: proc(t: ^testing.T) {
	_, empty := parse_outcome("plain output")
	testing.expect(t, !empty, "a missing result line is rejected")
	_, malformed := parse_outcome("{\"test\":")
	testing.expect(t, !malformed, "a malformed result line is rejected")
	_, stopped := parse_outcome("{\"test\":\n{\"test\":\"ok\",\"ok\":true}")
	testing.expect(t, !stopped, "a malformed result line stops the scan")
}

@(test)
test_parse_outcome_reads_a_skip :: proc(t: ^testing.T) {
	text := "{\"test\":\"mic\",\"tier\":2,\"ok\":true,\"seconds\":0.01,\"metrics\":{},\"detail\":\"no microphone capture device is available\",\"skip\":true,\"skip_reason\":\"no microphone capture device is available\"}"
	outcome, ok := parse_outcome(text)
	testing.expect(t, ok, "the skipped result line is found")
	testing.expect(t, outcome.skipped, "the skip flag is parsed")
	testing.expect(t, outcome.skip_reason == "no microphone capture device is available", "the skip reason is parsed")
	testing.expect(t, outcome.ok, "a skip is not a failure")
}

@(test)
test_apply_outcome_maps_a_skip_to_skip_or_failure :: proc(t: ^testing.T) {
	outcome := Outcome{ok = true, skipped = true, skip_reason = "no playback device"}
	result := Row_Result{name = "audio"}
	testing.expect(t, apply_outcome(&result, outcome, false), "a skipped outcome ends the row")
	testing.expect(t, result.status == .Skip, "a skip maps to SKIP")
	testing.expect(t, result.measured == "skipped", "the measurement column says skipped")
	testing.expect(t, result.details == "no playback device", "the reason is reported")
	testing.expect(t, result.has_outcome && result.outcome.skipped, "the outcome keeps its skip")

	denied := Row_Result{name = "audio"}
	testing.expect(t, apply_outcome(&denied, outcome, true), "a denied skip still ends the row")
	testing.expect(t, denied.status == .Fail, "--deny-skips turns a skip into a failure")
	testing.expect(t, denied.details == "skipped: no playback device (--deny-skips)", "the failure names the reason and the flag")

	passing := Row_Result{name = "audio"}
	testing.expect(t, !apply_outcome(&passing, Outcome{ok = true, detail = "all good"}, false), "a normal outcome continues to the gate check")
	testing.expect(t, passing.measured == "ok", "a normal outcome reports its metrics")
}

@(test)
test_failed_row_keeps_the_printed_metrics :: proc(t: ^testing.T) {
	text := "stage line\n{\"test\":\"decode\",\"tier\":2,\"ok\":false,\"seconds\":0.531,\"metrics\":{\"frames\":7,\"drops\":1},\"detail\":\"expected 30 frames\"}\n"
	result := Row_Result{name = "decode"}
	complete_row(&result, text, "decode", os2.Process_State{exited = true, exit_code = 1}, false, 0)
	testing.expect_value(t, result.status, Status.Fail)
	testing.expect_value(t, result.measured, "drops=1, frames=7; exit code 1")
	testing.expect(t, strings.contains(result.details, "exit code 1"), "the exit code is reported")
	testing.expect(t, strings.contains(result.details, "expected 30 frames"), "the child failure detail survives")
	testing.expect(t, strings.contains(result.details, "decode.out.log"), "the log hint points at the row logs")
	testing.expect(t, result.has_outcome && result.outcome.count == 2, "the parsed metrics are kept")
}

@(test)
test_format_limit_reports_the_registry_gates :: proc(t: ^testing.T) {
	row := Row {
		gates      = []harness.Gate{{name = "frames", min = 7, has_min = true}},
		perf_gates = []harness.Gate{{name = "drops", max = 0, has_max = true}},
		wall       = 12,
	}
	testing.expect(t, format_limit(row, false) == "frames >= 7, wall <= 12 s", "always-on gates and the wall budget are reported")
	testing.expect(t, format_limit(row, true) == "frames >= 7, drops <= 0, wall <= 12 s", "perf gates join the limit with -Perf")
	testing.expect(t, format_limit(Row{}, false) == "report only", "a gate-free row reports only")
}

has_gate :: proc(values: []string, want: string) -> bool {
	for value in values {
		if value == want {
			return true
		}
	}
	return false
}

@(test)
test_skip_count_counts_only_skipped_rows :: proc(t: ^testing.T) {
	results := []Row_Result {
		{status = .Pass},
		{status = .Skip},
		{status = .Fail},
		{status = .Skip},
	}
	testing.expect(t, skip_count(results) == 2, "only skipped rows are counted")
	testing.expect(t, skip_count(nil) == 0, "no rows means no skips")
}

@(test)
test_write_json_records_the_row_identity :: proc(t: ^testing.T) {
	header := Summary{out_dir = "C:/run", fixture = "C:/media/sync.mp4"}
	results := []Row_Result {
		{
			name   = "scrub",
			base   = "scrub",
			status = .Pass,
			args   = "--bench-steps 40 --bench-step-frames 30 --open C:/media/sync.mp4",
			env    = []string{"CAP_FFMPEG=ffmpeg", "CAP_TAG=left=right"},
		},
		{name = "decode", base = "decode", status = .Pass},
	}
	builder := strings.builder_make(context.temp_allocator)
	defer strings.builder_destroy(&builder)
	write_json(&builder, header, results, true)
	text := strings.to_string(builder)
	testing.expect(
		t,
		strings.contains(text, "\"args\":\"--bench-steps 40 --bench-step-frames 30 --open C:/media/sync.mp4\""),
		"the resolved args are recorded",
	)
	testing.expect(
		t,
		strings.contains(text, "\"env\":{\"CAP_FFMPEG\":\"ffmpeg\",\"CAP_TAG\":\"left=right\"}"),
		"the env is a sorted object split at the first =",
	)
	testing.expect(t, strings.contains(text, "\"env\":{}"), "an empty env writes an empty object")
}

@(test)
test_bench_plan_routes_the_fast_and_suite_lanes :: proc(t: ^testing.T) {
	args := test_args()
	paths := test_paths()
	proxy_paths := proxy_test_paths(t)
	defer os2.remove_all(filepath.dir(proxy_paths.fixture, context.temp_allocator))

	scrub, scrub_err := bench_plan("scrub", .Default, &args, proxy_paths)
	testing.expect_value(t, scrub_err, "")
	testing.expect_value(t, scrub.target, Bench_Target.Bench)
	testing.expect_value(t, scrub.runner, "bench")
	testing.expect_value(t, scrub.test, "scrub")
	testing.expect_value(t, scrub.scale, Bench_Scale.Default)
	testing.expect_value(t, scrub.args, "--bench-steps 30 --bench-step-frames 4")
	testing.expect(t, strings.has_suffix(scrub.fixture, "sync-a-1080p60.mp4.proxy.mp4"), "the scrub case opens the 1080p fixture proxy")

	scrub_perf, scrub_perf_err := bench_plan("scrub", .Perf, &args, proxy_paths)
	testing.expect_value(t, scrub_perf_err, "")
	testing.expect_value(t, scrub_perf.scale, Bench_Scale.Perf)
	testing.expect_value(t, scrub_perf.args, "--bench-steps 60 --bench-step-frames 4 --bench-pace-ms 8")

	capture, capture_err := bench_plan("scrub-capture", .Default, &args, proxy_paths)
	testing.expect_value(t, capture_err, "")
	testing.expect_value(t, capture.case_name, "scrub-capture")
	testing.expect_value(t, capture.target, Bench_Target.Bench)
	testing.expect_value(t, capture.test, "scrub-capture")
	testing.expect(t, strings.has_suffix(capture.fixture, "sync-capture-1080p60.mp4.proxy.mp4"), "the capture case opens the capture fixture proxy")

	player, player_err := bench_plan("player", .Default, &args, paths)
	testing.expect_value(t, player_err, "")
	testing.expect_value(t, player.target, Bench_Target.Suite)
	testing.expect_value(t, player.runner, "app")
	testing.expect_value(t, player.test, "player")
	testing.expect_value(t, player.args, "--player-seconds 3")

	player_perf, player_perf_err := bench_plan("player", .Perf, &args, paths)
	testing.expect_value(t, player_perf_err, "")
	testing.expect_value(t, player_perf.args, "--player-seconds 60")

	record, record_err := bench_plan("record-engine", .Default, &args, paths)
	testing.expect_value(t, record_err, "")
	testing.expect_value(t, record.source, harness.Test_Source.None)
	testing.expect_value(t, record.fixture, "")

	_, commands_err := bench_plan("commands", .Default, &args, paths)
	testing.expect(t, commands_err != "", "a correctness-only row is not a benchmark case")

	_, unknown_err := bench_plan("not-a-row", .Default, &args, paths)
	testing.expect(t, unknown_err != "", "an unknown case is rejected")

	scrub_perf_alias, scrub_perf_alias_err := bench_plan("scrub-perf", .Default, &args, proxy_paths)
	testing.expect_value(t, scrub_perf_alias_err, "")
	testing.expect_value(t, scrub_perf_alias.case_name, "scrub")
	testing.expect_value(t, scrub_perf_alias.test, "scrub")
	testing.expect_value(t, scrub_perf_alias.scale, Bench_Scale.Perf)

	player_perf_alias, player_perf_alias_err := bench_plan("player-perf", .Default, &args, paths)
	testing.expect_value(t, player_perf_alias_err, "")
	testing.expect_value(t, player_perf_alias.case_name, "player")
	testing.expect_value(t, player_perf_alias.test, "player")
	testing.expect_value(t, player_perf_alias.scale, Bench_Scale.Perf)

	shot, shot_err := bench_plan("shot", .Perf, &args, paths)
	testing.expect_value(t, shot_err, "")
	testing.expect_value(t, shot.target, Bench_Target.Suite)
	testing.expect_value(t, shot.scale, Bench_Scale.Perf)
	testing.expect_value(t, shot.test, "shot")

	_, missing_scrub_err := bench_plan("scrub", .Default, &args, paths)
	testing.expect(t, strings.contains(missing_scrub_err, "-ProxiesOnly"), "a missing proxy names the regenerate hint")

	_, missing_capture_err := bench_plan("scrub-capture-paced", .Default, &args, paths)
	testing.expect(t, strings.contains(missing_capture_err, "-ProxiesOnly"), "a missing capture proxy names the regenerate hint")
}

@(test)
test_bench_scale_names_round_trip :: proc(t: ^testing.T) {
	scale, ok := bench_scale_from_name("perf")
	testing.expect(t, ok, "perf parses")
	testing.expect_value(t, scale, Bench_Scale.Perf)
	scale, ok = bench_scale_from_name("DEFAULT")
	testing.expect(t, ok, "default parses case-insensitively")
	testing.expect_value(t, scale, Bench_Scale.Default)
	_, ok = bench_scale_from_name("fast")
	testing.expect(t, !ok, "an unknown scale is rejected")
}

