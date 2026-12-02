package bench_report

import "core:encoding/json"
import "core:strings"
import "core:testing"

make_record :: proc(name, runner: string) -> Case_Record {
	return {
		name = name,
		base = name,
		runner = runner,
		build = "Release (bench target)",
		machine = "SAGER",
		fixture_sha256 = "abc",
		args = "--bench-steps 60 --bench-step-frames 4",
		backend = "mf",
		env = make(map[string]string, context.temp_allocator),
		metrics = make(map[string]Metric_Record, context.temp_allocator),
	}
}

add_metric :: proc(record: ^Case_Record, name: string, median, low, high: f64, count: int) {
	record.metrics[name] = {median = median, min = low, max = high, count = count}
}

find_verdict :: proc(report: Report, metric: string) -> (Verdict, bool) {
	for verdict in report.verdicts {
		if verdict.metric == metric {
			return verdict, true
		}
	}
	return {}, false
}

find_warning :: proc(report: Report, fragment: string) -> bool {
	for warning in report.warnings {
		if strings.contains(warning, fragment) {
			return true
		}
	}
	return false
}

baseline_for :: proc(record: Case_Record) -> Baseline {
	baseline := empty_baseline()
	baseline.cases[case_key(record.name, record.runner)] = record
	return baseline
}

@(test)
test_metric_specs_classify_direction :: proc(t: ^testing.T) {
	fps, found := metric_spec("fps_ratio")
	testing.expect(t, found, "fps_ratio has a spec")
	testing.expect_value(t, fps.direction, Metric_Direction.Higher)

	drops, drops_found := metric_spec("drops")
	testing.expect(t, drops_found, "drops has a spec")
	testing.expect_value(t, drops.direction, Metric_Direction.Lower)
	testing.expect_value(t, drops.scale, Metric_Scale.Absolute)

	seek, seek_found := metric_spec("max_seek_ms")
	testing.expect(t, seek_found, "max_seek_ms has a spec")
	testing.expect_value(t, seek.scale, Metric_Scale.Tail)
	testing.expect_value(t, seek.floor, 20.0)

	unknown, unknown_found := metric_spec("not_a_metric")
	testing.expect(t, !unknown_found, "an unknown metric is not classified")
	testing.expect_value(t, unknown.direction, Metric_Direction.None)
}

@(test)
test_higher_is_better_regresses_on_a_drop :: proc(t: ^testing.T) {
	baseline_case := make_record("player", "app")
	add_metric(&baseline_case, "fps_ratio", 0.999, 0.995, 1.0, 3)
	current := make_record("player", "app")
	add_metric(&current, "fps_ratio", 0.96, 0.96, 0.96, 3)

	report := compare([]Case_Record{current}, baseline_for(baseline_case), {tolerance_pct = 30, tail_tolerance_pct = 60, strict = true})
	verdict, found := find_verdict(report, "fps_ratio")
	testing.expect(t, found, "the metric is compared")
	testing.expect_value(t, verdict.status, Verdict_Status.Regressed)
	testing.expect(t, report.failed, "a higher-is-better drop fails")
}

@(test)
test_higher_is_better_within_tolerance :: proc(t: ^testing.T) {
	baseline_case := make_record("player", "app")
	add_metric(&baseline_case, "fps_ratio", 0.999, 0.995, 1.0, 3)
	current := make_record("player", "app")
	add_metric(&current, "fps_ratio", 0.98, 0.98, 0.98, 3)

	report := compare([]Case_Record{current}, baseline_for(baseline_case), {tolerance_pct = 30, tail_tolerance_pct = 60, strict = true})
	verdict, found := find_verdict(report, "fps_ratio")
	testing.expect(t, found, "the metric is compared")
	testing.expect_value(t, verdict.status, Verdict_Status.Ok)
	testing.expect(t, !report.failed, "a 2% drop stays inside the 3% spec")
}

@(test)
test_zero_baseline_absolute_metric_fails_on_a_rise :: proc(t: ^testing.T) {
	baseline_case := make_record("lifecycle", "app")
	add_metric(&baseline_case, "live_leaks", 0, 0, 0, 3)
	current := make_record("lifecycle", "app")
	add_metric(&current, "live_leaks", 1, 1, 1, 3)

	report := compare([]Case_Record{current}, baseline_for(baseline_case), {tolerance_pct = 30, tail_tolerance_pct = 60, strict = true})
	verdict, found := find_verdict(report, "live_leaks")
	testing.expect(t, found, "the metric is compared")
	testing.expect_value(t, verdict.status, Verdict_Status.Regressed)
	testing.expect(t, report.failed, "a zero baseline still fails on a rise")
}

@(test)
test_drops_floor_tolerates_startup_noise :: proc(t: ^testing.T) {
	baseline_case := make_record("player", "app")
	add_metric(&baseline_case, "drops", 0, 0, 0, 3)

	small := make_record("player", "app")
	add_metric(&small, "drops", 4, 4, 4, 3)
	small_report := compare([]Case_Record{small}, baseline_for(baseline_case), {tolerance_pct = 30, tail_tolerance_pct = 60, strict = true})
	small_verdict, small_found := find_verdict(small_report, "drops")
	testing.expect(t, small_found, "the small rise is compared")
	testing.expect_value(t, small_verdict.status, Verdict_Status.Ok)
	testing.expect(t, !small_report.failed, "a few startup drops stay inside the floor")

	large := make_record("player", "app")
	add_metric(&large, "drops", 6, 6, 6, 3)
	large_report := compare([]Case_Record{large}, baseline_for(baseline_case), {tolerance_pct = 30, tail_tolerance_pct = 60, strict = true})
	large_verdict, large_found := find_verdict(large_report, "drops")
	testing.expect(t, large_found, "the larger rise is compared")
	testing.expect_value(t, large_verdict.status, Verdict_Status.Regressed)
	testing.expect(t, large_report.failed, "more than the floor still fails")
}

@(test)
test_cpu_floor_absorbs_process_clock_quanta :: proc(t: ^testing.T) {
	baseline_case := make_record("export", "app")
	add_metric(&baseline_case, "cpu_s", 0.015625, 0.015625, 0.015625, 3)

	quantum_noise := make_record("export", "app")
	add_metric(&quantum_noise, "cpu_s", 0.046875, 0.046875, 0.046875, 3)
	noise_report := compare([]Case_Record{quantum_noise}, baseline_for(baseline_case), {tolerance_pct = 10, tail_tolerance_pct = 10, strict = true})
	noise_verdict, noise_found := find_verdict(noise_report, "cpu_s")
	testing.expect(t, noise_found, "the cpu rise is compared")
	testing.expect_value(t, noise_verdict.status, Verdict_Status.Ok)
	testing.expect(t, !noise_report.failed, "two extra clock quanta stay inside the floor")

	real_rise := make_record("export", "app")
	add_metric(&real_rise, "cpu_s", 0.078125, 0.078125, 0.078125, 3)
	rise_report := compare([]Case_Record{real_rise}, baseline_for(baseline_case), {tolerance_pct = 10, tail_tolerance_pct = 10, strict = true})
	rise_verdict, rise_found := find_verdict(rise_report, "cpu_s")
	testing.expect(t, rise_found, "the larger cpu rise is compared")
	testing.expect_value(t, rise_verdict.status, Verdict_Status.Regressed)
	testing.expect(t, rise_report.failed, "a real cpu rise still fails")
}

@(test)
test_negative_quality_metric_uses_its_floor :: proc(t: ^testing.T) {
	baseline_case := make_record("export", "app")
	add_metric(&baseline_case, "audio_db", -24, -24.5, -23.5, 3)
	current := make_record("export", "app")
	add_metric(&current, "audio_db", -27, -27, -27, 3)

	report := compare([]Case_Record{current}, baseline_for(baseline_case), {tolerance_pct = 30, tail_tolerance_pct = 60, strict = true})
	verdict, found := find_verdict(report, "audio_db")
	testing.expect(t, found, "the metric is compared")
	testing.expect_value(t, verdict.status, Verdict_Status.Regressed)
	testing.expect(t, report.failed, "a 3 dB drop fails the 2 dB floor")
}

@(test)
test_tail_metrics_use_the_wider_tolerance :: proc(t: ^testing.T) {
	baseline_case := make_record("scrub", "bench")
	add_metric(&baseline_case, "max_seek_ms", 83, 80, 90, 3)
	current := make_record("scrub", "bench")
	add_metric(&current, "max_seek_ms", 100, 100, 100, 3)

	report := compare([]Case_Record{current}, baseline_for(baseline_case), {tolerance_pct = 30, tail_tolerance_pct = 60, strict = true})
	verdict, found := find_verdict(report, "max_seek_ms")
	testing.expect(t, found, "the metric is compared")
	testing.expect_value(t, verdict.status, Verdict_Status.Ok)
	testing.expect(t, !report.failed, "a tail metric gets the 60% bound")
}

@(test)
test_a_tail_metric_still_fails_a_large_regression :: proc(t: ^testing.T) {
	baseline_case := make_record("scrub", "bench")
	add_metric(&baseline_case, "max_seek_ms", 83, 80, 90, 3)
	current := make_record("scrub", "bench")
	add_metric(&current, "max_seek_ms", 140, 140, 140, 3)

	report := compare([]Case_Record{current}, baseline_for(baseline_case), {tolerance_pct = 30, tail_tolerance_pct = 60, strict = true})
	verdict, found := find_verdict(report, "max_seek_ms")
	testing.expect(t, found, "the metric is compared")
	testing.expect_value(t, verdict.status, Verdict_Status.Regressed)
}

@(test)
test_audio_timing_floor_absorbs_callback_jitter :: proc(t: ^testing.T) {
	baseline_case := make_record("av-sync", "app")
	add_metric(&baseline_case, "play_audio_ms", 2, 2, 2, 3)

	jitter := make_record("av-sync", "app")
	add_metric(&jitter, "play_audio_ms", 11, 11, 11, 3)
	report := compare([]Case_Record{jitter}, baseline_for(baseline_case), {tolerance_pct = 30, tail_tolerance_pct = 60, strict = true})
	verdict, found := find_verdict(report, "play_audio_ms")
	testing.expect(t, found, "the metric is compared")
	testing.expect_value(t, verdict.status, Verdict_Status.Ok)
	testing.expect(t, !report.failed, "a 9 ms audio jitter stays inside the 10 ms floor")

	late := make_record("av-sync", "app")
	add_metric(&late, "play_audio_ms", 14, 14, 14, 3)
	late_report := compare([]Case_Record{late}, baseline_for(baseline_case), {tolerance_pct = 30, tail_tolerance_pct = 60, strict = true})
	late_verdict, late_found := find_verdict(late_report, "play_audio_ms")
	testing.expect(t, late_found, "the late metric is compared")
	testing.expect_value(t, late_verdict.status, Verdict_Status.Regressed)
}

@(test)
test_the_observed_range_is_noise :: proc(t: ^testing.T) {
	baseline_case := make_record("scrub", "bench")
	add_metric(&baseline_case, "drag_p50_ms", 5.26, 5.1, 5.4, 3)
	current := make_record("scrub", "bench")
	add_metric(&current, "drag_p50_ms", 5.39, 5.39, 5.39, 3)

	report := compare([]Case_Record{current}, baseline_for(baseline_case), {tolerance_pct = 30, tail_tolerance_pct = 60, strict = true})
	verdict, found := find_verdict(report, "drag_p50_ms")
	testing.expect(t, found, "the metric is compared")
	testing.expect_value(t, verdict.status, Verdict_Status.Ok)
	testing.expect(t, !report.failed, "a value inside the observed range passes")
}

@(test)
test_a_missing_metric_fails :: proc(t: ^testing.T) {
	baseline_case := make_record("scrub", "bench")
	add_metric(&baseline_case, "drag_p50_ms", 5.26, 5.1, 5.4, 3)
	current := make_record("scrub", "bench")
	add_metric(&current, "requests", 306, 306, 306, 3)

	report := compare([]Case_Record{current}, baseline_for(baseline_case), {tolerance_pct = 30, tail_tolerance_pct = 60, strict = true})
	verdict, found := find_verdict(report, "drag_p50_ms")
	testing.expect(t, found, "a missing metric is reported")
	testing.expect_value(t, verdict.status, Verdict_Status.Missing_Metric)
	testing.expect(t, report.failed, "a missing compared metric fails")
}

@(test)
test_a_save_mode_regression_is_a_warning :: proc(t: ^testing.T) {
	baseline_case := make_record("scrub", "bench")
	add_metric(&baseline_case, "drag_p50_ms", 5.26, 5.1, 5.4, 3)
	current := make_record("scrub", "bench")
	add_metric(&current, "drag_p50_ms", 13, 12.8, 13.2, 3)

	report := compare([]Case_Record{current}, baseline_for(baseline_case), {tolerance_pct = 30, tail_tolerance_pct = 60, strict = false, saving = true})
	verdict, found := find_verdict(report, "drag_p50_ms")
	testing.expect(t, found, "a saved regression is still reported")
	testing.expect_value(t, verdict.status, Verdict_Status.Regressed)
	testing.expect(t, !report.failed, "re-baselining does not fail on a regression")
	testing.expect(t, find_warning(report, "regressed"), "the regression is reported as a warning")
}

@(test)
test_a_save_mode_missing_metric_is_a_warning :: proc(t: ^testing.T) {
	baseline_case := make_record("scrub", "bench")
	add_metric(&baseline_case, "drag_p50_ms", 5.26, 5.1, 5.4, 3)
	current := make_record("scrub", "bench")
	add_metric(&current, "requests", 306, 306, 306, 3)

	report := compare([]Case_Record{current}, baseline_for(baseline_case), {tolerance_pct = 30, tail_tolerance_pct = 60, strict = false, saving = true})
	verdict, found := find_verdict(report, "drag_p50_ms")
	testing.expect(t, found, "the dropped metric is reported")
	testing.expect_value(t, verdict.status, Verdict_Status.Missing_Metric)
	testing.expect(t, !report.failed, "re-baselining does not fail on a dropped metric")
	testing.expect(t, find_warning(report, "missing from this run"), "the dropped metric is reported as a warning")
}

@(test)
test_a_skipped_case_fails_without_metrics :: proc(t: ^testing.T) {
	baseline_case := make_record("player", "app")
	add_metric(&baseline_case, "fps", 60, 59, 60, 3)
	current := make_record("player", "app")
	current.status = "SKIP"

	report := compare([]Case_Record{current}, baseline_for(baseline_case), {tolerance_pct = 30, tail_tolerance_pct = 60, strict = true})
	testing.expect_value(t, report.verdicts[0].status, Verdict_Status.Skipped)
	testing.expect(t, report.failed, "a skipped benchmark case fails in strict mode")
}

@(test)
test_a_failed_case_fails_even_with_metrics :: proc(t: ^testing.T) {
	baseline_case := make_record("scrub", "bench")
	add_metric(&baseline_case, "drag_p50_ms", 5.26, 5.1, 5.4, 3)
	current := make_record("scrub", "bench")
	current.status = "FAIL"
	add_metric(&current, "drag_p50_ms", 5.26, 5.26, 5.26, 3)

	report := compare([]Case_Record{current}, baseline_for(baseline_case), {tolerance_pct = 30, tail_tolerance_pct = 60, strict = true})
	testing.expect_value(t, report.verdicts[0].status, Verdict_Status.Failed)
	testing.expect(t, report.failed, "a failed case cannot pass on its metrics")
}

@(test)
test_a_new_metric_is_a_warning :: proc(t: ^testing.T) {
	baseline_case := make_record("scrub", "bench")
	add_metric(&baseline_case, "drag_p50_ms", 5.26, 5.1, 5.4, 3)
	current := make_record("scrub", "bench")
	add_metric(&current, "drag_p50_ms", 5.26, 5.26, 5.26, 3)
	add_metric(&current, "cache_ms", 1, 1, 1, 3)

	report := compare([]Case_Record{current}, baseline_for(baseline_case), {tolerance_pct = 30, tail_tolerance_pct = 60, strict = true})
	verdict, found := find_verdict(report, "cache_ms")
	testing.expect(t, found, "a new metric is reported")
	testing.expect_value(t, verdict.status, Verdict_Status.New_Metric)
	testing.expect(t, !report.failed, "a new metric does not fail the run")
}

@(test)
test_identity_mismatch_is_incomparable :: proc(t: ^testing.T) {
	baseline_case := make_record("scrub", "bench")
	add_metric(&baseline_case, "drag_p50_ms", 5.26, 5.1, 5.4, 3)
	current := make_record("scrub", "bench")
	current.args = "--bench-steps 30 --bench-step-frames 4"
	add_metric(&current, "drag_p50_ms", 5.26, 5.26, 5.26, 3)

	report := compare([]Case_Record{current}, baseline_for(baseline_case), {tolerance_pct = 30, tail_tolerance_pct = 60, strict = true})
	_, found := find_verdict(report, "drag_p50_ms")
	testing.expect(t, !found, "an incomparable case has no metric verdicts")
	testing.expect_value(t, report.verdicts[0].status, Verdict_Status.Incomparable)
	testing.expect(t, report.failed, "an incomparable case fails in strict mode")

	lenient := compare([]Case_Record{current}, baseline_for(baseline_case), {tolerance_pct = 30, tail_tolerance_pct = 60, strict = false})
	testing.expect(t, !lenient.failed, "an incomparable case is advisory outside strict mode")
	testing.expect(t, len(lenient.warnings) > 0, "the mismatch is reported as a warning")
}

@(test)
test_backend_mismatch_is_incomparable :: proc(t: ^testing.T) {
	baseline_case := make_record("scrub", "bench")
	baseline_case.backend = "mf"
	add_metric(&baseline_case, "drag_p50_ms", 5.26, 5.1, 5.4, 3)
	current := make_record("scrub", "bench")
	current.backend = "ffmpeg"
	add_metric(&current, "drag_p50_ms", 32, 31, 33, 3)

	report := compare([]Case_Record{current}, baseline_for(baseline_case), {tolerance_pct = 30, tail_tolerance_pct = 60, strict = true})
	testing.expect_value(t, report.verdicts[0].status, Verdict_Status.Incomparable)
	testing.expect(t, report.failed, "a backend change cannot be compared")
}

@(test)
test_merge_preserves_other_cases :: proc(t: ^testing.T) {
	baseline := empty_baseline()
	scrub := make_record("scrub", "bench")
	add_metric(&scrub, "drag_p50_ms", 5.26, 5.1, 5.4, 3)
	baseline.cases["scrub/bench"] = scrub
	export := make_record("export", "app")
	add_metric(&export, "wall_s", 7, 7, 7, 3)
	baseline.cases["export/app"] = export

	updated := make_record("scrub", "bench")
	add_metric(&updated, "drag_p50_ms", 5.1, 5.0, 5.2, 3)
	merged := merge_baseline(baseline, updated)
	testing.expect(t, len(merged.cases) == 2, "the unrelated case survives")
	testing.expect_value(t, merged.cases["scrub/bench"].metrics["drag_p50_ms"].median, 5.1)
	testing.expect_value(t, merged.cases["export/app"].metrics["wall_s"].median, 7.0)
}

@(test)
test_baseline_round_trip :: proc(t: ^testing.T) {
	baseline := empty_baseline()
	baseline.updated = "2026-11-30T00:00:00Z"
	record := make_record("scrub", "bench")
	record.env["CAP_SCRUB_DECODER"] = "mf"
	add_metric(&record, "drag_p50_ms", 5.26, 5.1, 5.4, 3)
	baseline.cases["scrub/bench"] = record

	text := baseline_text(baseline)
	loaded, err := load_baseline(transmute([]u8)text)
	testing.expect_value(t, err, "")
	testing.expect_value(t, loaded.schema, 2)
	testing.expect_value(t, loaded.updated, "2026-11-30T00:00:00Z")
	loaded_case, found := loaded.cases["scrub/bench"]
	testing.expect(t, found, "the case survives the round trip")
	testing.expect_value(t, loaded_case.runner, "bench")
	testing.expect_value(t, loaded_case.env["CAP_SCRUB_DECODER"], "mf")
	testing.expect_value(t, loaded_case.metrics["drag_p50_ms"].median, 5.26)
	testing.expect_value(t, loaded_case.metrics["drag_p50_ms"].count, 3)
}

@(test)
test_v1_baseline_migrates :: proc(t: ^testing.T) {
	data := `{"machine":"SAGER","updated":"2026-11-30T00:00:00Z","fixture":"C:\\x.mp4","fixture_sha256":"abc","build":"Release (bench target)","env":"CAP_SCRUB_DECODER=mf","tolerance_pct":30,"tail_tolerance_pct":60,"cases":{"scrub":{"drag_p50_ms":5.26,"requests":306}}}`
	baseline, err := load_baseline(transmute([]u8)data)
	testing.expect_value(t, err, "")
	record, found := baseline.cases["scrub/bench"]
	testing.expect(t, found, "a v1 scrub case migrates to the bench runner")
	testing.expect_value(t, record.runner, "bench")
	testing.expect_value(t, record.machine, "SAGER")
	testing.expect_value(t, record.env["CAP_SCRUB_DECODER"], "mf")
	testing.expect_value(t, record.metrics["drag_p50_ms"].median, 5.26)
	testing.expect_value(t, record.metrics["drag_p50_ms"].min, 5.26)
	testing.expect_value(t, record.metrics["drag_p50_ms"].count, 1)
}

@(test)
test_summary_json_is_valid :: proc(t: ^testing.T) {
	baseline_case := make_record("scrub", "bench")
	add_metric(&baseline_case, "drag_p50_ms", 5.26, 5.1, 5.4, 3)
	current := make_record("scrub", "bench")
	add_metric(&current, "drag_p50_ms", 7.0, 7.0, 7.0, 3)
	report := compare([]Case_Record{current}, baseline_for(baseline_case), {tolerance_pct = 30, tail_tolerance_pct = 60, strict = true})
	text := summary_json(report, {
		machine = "SAGER",
		build = "Release (bench target)",
		fixture = "fixture.mp4",
		runner = "bench",
		repeats = 3,
		tolerance = 30,
		tail_tolerance = 60,
		baseline_path = "benchmarks/baseline.json",
		saved = false,
	})
	testing.expect(t, strings.contains(text, `"overall":"FAIL"`), "the summary reports the failure")
	value: json.Value
	unmarshal_err := json.unmarshal(transmute([]u8)text, &value, json.DEFAULT_SPECIFICATION, context.temp_allocator)
	testing.expect_value(t, unmarshal_err, nil)
}

@(test)
test_odin_version_difference_is_only_a_warning :: proc(t: ^testing.T) {
	baseline_case := make_record("scrub", "bench")
	baseline_case.odin_version = "dev-2026-01:aaa"
	add_metric(&baseline_case, "drag_p50_ms", 5.26, 5.1, 5.4, 3)
	current := make_record("scrub", "bench")
	current.odin_version = "dev-2026-02:bbb"
	add_metric(&current, "drag_p50_ms", 5.26, 5.26, 5.26, 3)

	report := compare([]Case_Record{current}, baseline_for(baseline_case), {tolerance_pct = 30, tail_tolerance_pct = 60, strict = true})
	testing.expect(t, find_warning(report, "odin version differs"), "an odin version change is reported")
	testing.expect(t, find_warning(report, "dev-2026-01:aaa"), "the baseline version is shown")
	testing.expect(t, find_warning(report, "dev-2026-02:bbb"), "the current version is shown")
	verdict, found := find_verdict(report, "drag_p50_ms")
	testing.expect(t, found, "the metric is still compared")
	testing.expect_value(t, verdict.status, Verdict_Status.Ok)
	testing.expect(t, !report.failed, "an odin version change does not fail the report")
}

@(test)
test_merge_baseline_preserves_the_source_cases :: proc(t: ^testing.T) {
	baseline := empty_baseline()
	existing := make_record("scrub", "bench")
	add_metric(&existing, "drag_p50_ms", 5.0, 4.9, 5.1, 3)
	baseline.cases[case_key(existing.name, existing.runner)] = existing

	fresh := make_record("player", "app")
	add_metric(&fresh, "fps", 60, 60, 60, 3)
	merged := merge_baseline(baseline, fresh)

	testing.expect(t, len(merged.cases) == 2, "the merged baseline has both cases")
	testing.expect(t, len(baseline.cases) == 1, "the source baseline keeps its original cases")
	_, mutated := baseline.cases[case_key(fresh.name, fresh.runner)]
	testing.expect(t, !mutated, "the new case does not leak into the source")
}

@(test)
test_benchmark_metric_specs :: proc(t: ^testing.T) {
	drag_p99, drag_p99_found := metric_spec("drag_p99_ms")
	testing.expect(t, drag_p99_found, "drag_p99_ms has a spec")
	testing.expect_value(t, drag_p99.direction, Metric_Direction.Lower)
	testing.expect_value(t, drag_p99.scale, Metric_Scale.Tail)
	testing.expect_value(t, drag_p99.absolute_value, false)

	seek_median, seek_median_found := metric_spec("seek_median_ms")
	testing.expect(t, seek_median_found, "seek_median_ms has a spec")
	testing.expect_value(t, seek_median.direction, Metric_Direction.Lower)
	testing.expect_value(t, seek_median.scale, Metric_Scale.Tail)
	testing.expect_value(t, seek_median.floor, 20.0)
	testing.expect_value(t, seek_median.absolute_value, false)

	interval_max, interval_max_found := metric_spec("interval_max_ms")
	testing.expect(t, interval_max_found, "interval_max_ms has a spec")
	testing.expect_value(t, interval_max.direction, Metric_Direction.Lower)
	testing.expect_value(t, interval_max.scale, Metric_Scale.Tail)
	testing.expect_value(t, interval_max.absolute_value, false)

	lag_max, lag_max_found := metric_spec("lag_max_ms")
	testing.expect(t, lag_max_found, "lag_max_ms has a spec")
	testing.expect_value(t, lag_max.direction, Metric_Direction.Lower)
	testing.expect_value(t, lag_max.scale, Metric_Scale.Tail)
	testing.expect_value(t, lag_max.absolute_value, true)

	play_audio, play_audio_found := metric_spec("play_audio_ms")
	testing.expect(t, play_audio_found, "play_audio_ms has a spec")
	testing.expect_value(t, play_audio.floor, 10.0)
	cut_gap, cut_gap_found := metric_spec("cut_gap_ms")
	testing.expect(t, cut_gap_found, "cut_gap_ms has a spec")
	testing.expect_value(t, cut_gap.floor, 10.0)

	cpu, cpu_found := metric_spec("cpu_s")
	testing.expect(t, cpu_found, "cpu_s has a spec")
	testing.expect_value(t, cpu.scale, Metric_Scale.Percent)
	testing.expect_value(t, cpu.floor, 0.05)
}
