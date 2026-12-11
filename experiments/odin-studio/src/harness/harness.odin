package harness

import "core:fmt"
import "core:os"
import "core:os/os2"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:time"

import "../testargs"

SUITE_PATH :: "src/harness"

work_dir :: proc() -> string {
	dir := filepath.dir(os.args[0])
	if dir == "" {
		return "."
	}
	return dir
}

Test_Tier :: enum u8 {
	Pure     = 0,
	Software = 1,
	Hardware = 2,
}

Test_Scope :: enum u8 {
	Package,
	Headless,
	App,
}

Test_Source :: enum u8 {
	None,
	File,
	Compare_File,
	Capture_File,
	File_Or_Project,
	Cut_Project,
	Tiny_Cut_Project,
	Multi_Track_Project,
	Mixed_Project,
	Tiny_File,
	Transition_Project,
}

Test_Metric :: struct {
	name:  string,
	value: f64,
}

Test_Result :: struct {
	name:    string,
	tier:    Test_Tier,
	ok:      bool,
	skipped: bool,
	detail:  [1024]u8,
	detail_len: int,
	metrics: [dynamic]Test_Metric,
	started: time.Tick,
}

Runner_Result :: enum u8 {
	Done,
	Open_Ui,
}

Runner :: proc(args: ^testargs.Args) -> Runner_Result

Runner_Entry :: struct {
	name: string,
	run:  Runner,
}

Test_Spec :: struct {
	name:    string,
	flag:    string,
	tier:    Test_Tier,
	scope:   Test_Scope,
	package_path: string,
	needs:   string,
	summary: string,
	json:    bool,
	source:  Test_Source,
}

Bench_Runner :: enum u8 {
	None,
	Bench,
	App,
}

Test_Config :: struct {
	name:        string,
	window:      bool,
	desktop:     bool,
	preferred:   bool,
	realtime:    bool,
	timeout:     string,
	args:        string,
	gates:       string,
	perf_gates:  string,
	wall:        string,
	variant_of:  string,
	variant_env: string,
	perf_scale:  bool,
	benchmark:   bool,
	export_bpp:  bool,
	bench_runner: Bench_Runner,
}

DEFAULT_TEST_TIMEOUT :: "300"

TEST_CONFIGS := [?]Test_Config {
	{name = "commands", timeout = "60", preferred = true, gates = "save_direct>=1"},
	{name = "lifecycle", timeout = "60", preferred = true, gates = "loaded>=11;live_leaks=0;handle_min_step=0"},
	{name = "lifecycle-multi", window = true, desktop = true, preferred = true, timeout = "120", gates = "cycles>=2;peak_composite_readers>=1;composite_readers=0;live_leaks=0"},
	{name = "ui", timeout = "60", preferred = true},
	{name = "export-ui", timeout = "180", preferred = true, gates = "empty_guard>=1;missing_path>=1;frame_empty_guard>=1;frame_started>=1;frame_finished>=1;frame_failed>=1;frame_png=1;frame_bytes>=1;frame_w>=2;frame_h>=2;frame_luma>=0.02;frame_size_ok>=1;progress_shown>=1;still_running>=1;cancelled>=1;exported>=1;export_bytes>=1000;cancel_finished>=1"},
	{name = "shot", timeout = "60", preferred = true, gates = "drag_accepted>=5;drag_latency_p95_ms=300;resize_reopens=0", perf_gates = "drag_accepted>=30;drag_latency_p95_ms=200", bench_runner = .App},
	{name = "shot-composite", timeout = "60", preferred = true, gates = "drag_accepted>=5;drag_latency_p95_ms=300;scrub_layers>=2;scrub_composed_frames>=1;scrub_composite_draws>=1;scrub_effect_draws>=1;scrub_program_draws>=1;scrub_program_effect_draws>=1;scrub_program_override>=1;scrub_fallbacks=0;scrub_layer_serves>=2;scrub_missing_layers=0;composite_budget_bytes>=1;resize_reopens=0", perf_gates = "drag_accepted>=30;drag_latency_p95_ms=200", bench_runner = .App},
	{name = "shot-composite-mixed", timeout = "60", preferred = true, gates = "drag_accepted>=5;drag_latency_p95_ms=300;scrub_layers>=2;scrub_composed_frames>=1;scrub_composite_draws>=1;scrub_effect_draws>=1;scrub_program_draws>=1;scrub_program_effect_draws>=1;scrub_program_override>=1;scrub_fallbacks=0;scrub_layer_serves>=2;scrub_missing_layers=0;composite_budget_bytes>=1;resize_reopens=0", perf_gates = "drag_accepted>=30;drag_latency_p95_ms=200", bench_runner = .App, variant_of = "shot-composite"},
	{name = "proxy-gen", timeout = "60", preferred = true, gates = "proxy_ready=1"},
	{name = "proxy-quality", timeout = "120", preferred = true, gates = "proxy_psnr_db>=30.4"},
	{name = "proxy-quality-x264", timeout = "120", preferred = true, gates = "proxy_psnr_db>=42.8"},
	{name = "shot-zoom", timeout = "60", preferred = true, gates = "drag_accepted>=5;drag_latency_p95_ms=300;scrub_zoom_draws>=1;scrub_zoom_src_min=0.9", perf_gates = "drag_accepted>=30;drag_latency_p95_ms=200", bench_runner = .App},
	{name = "smoke", window = true, desktop = true, preferred = true, timeout = "{SmokeTimeoutSeconds}", perf_gates = "gpu>=1"},
	{name = "render", preferred = true, timeout = "60"},
	{name = "decode", preferred = true, timeout = "{DecodeTimeoutSeconds}", gates = "frames>=7;?gradient_ratio_min>=0.6", bench_runner = .App},
	{name = "decode-compare", preferred = true, timeout = "{DecodeCompareTimeoutSeconds}"},
	{name = "composite-pool", preferred = true, timeout = "60", gates = "layers>=2;valid>=2;reads_after>=4;key_swaps>=2;distinct>=2;zoom_scale>=1.5;zoom_travel>=0.1;readers=0;ctx_program_wait_max_ms={CtxProgramWaitMs}", bench_runner = .App},
	{name = "render-core", preferred = true, timeout = "60", gates = "layers>=2;invalid_layers=0;passes>=6;draws>=4;fills>=1;crops>=1;mixes>=1;effects>=1;pool_reuses>=1;render_core_layers_pct=0.35;render_core_zoom_pct=0.35;render_core_fill_pct=0.35;render_core_grade_pct=0.35;render_core_crossfade_pct=0.35"},
	{name = "export-gpu", preferred = true, export_bpp = true, timeout = "120", gates = "frames>=55;duration_s>=1.9;rmse=0.06;zoom_rmse=0.08;zoom_src_min=0.3;out_luma>=0.02;audio_db>=-40;audio_s>=1.9;cancel_clean>=1;live_cancel_clean>=1;reader_evictions=0"},
	{name = "export-parity", preferred = true, timeout = "120", gates = "frames>=55;parity_rmse=0.07;zoom_parity_rmse=0.07;mf_users=0;reader_evictions=0"},
	{name = "export-parity-transition", preferred = true, timeout = "120", gates = "frames>=55;parity_rmse=0.07;zoom_parity_rmse=0.07;mf_users=0;reader_evictions=0"},
	{name = "export-parity-mixed", preferred = true, timeout = "120", gates = "frames>=55;parity_rmse=0.07;zoom_parity_rmse=0.07;mf_users=0;reader_evictions=0;out_w=320;out_w>=320;out_h=180;out_h>=180", variant_of = "export-parity"},
	// The scrub budget gate covers live plus queued bytes; budget_denied is
	// reported thrash, deliberately not gated.
	{name = "scrub", preferred = true, realtime = true, benchmark = true, bench_runner = .Bench, timeout = "{ScrubTimeoutSeconds}", args = "--bench-steps {BenchSteps} --bench-step-frames {BenchStepFrames}", perf_gates = "drag_p95_ms={MfDragP95Ms};backend_mf>=1;?max_seek_ms={ScrubSeekGateMs};cache_peak_bytes={ScrubCachePeakBytes};ui_block_max_ms={ScrubUiBlockGateMs};scrub_misses={ScrubMissGate};budget_bytes={ScrubCachePeakBytes}"},
	{name = "scrub-perf", preferred = true, realtime = true, benchmark = true, timeout = "{ScrubTimeoutSeconds}", args = "--bench-steps {BenchStepsPerf} --bench-step-frames {BenchStepFrames} --bench-pace-ms {BenchPaceMs}", perf_gates = "drag_p95_ms={MfDragP95Ms};backend_mf>=1;?max_seek_ms={ScrubSeekGateMs};cache_peak_bytes={ScrubCachePeakBytes};ui_block_max_ms={ScrubUiBlockGateMs};scrub_misses={ScrubMissGate};budget_bytes={ScrubCachePeakBytes}", variant_of = "scrub", perf_scale = true},
	{name = "scrub-capture", preferred = true, realtime = true, benchmark = true, bench_runner = .Bench, timeout = "{ScrubTimeoutSeconds}", args = "--bench-steps {BenchSteps} --bench-step-frames {BenchStepFrames} --bench-direction backward", perf_gates = "drag_p95_ms={MfDragP95Ms};backend_mf>=1;?max_seek_ms={ScrubSeekGateMs};cache_peak_bytes={ScrubCachePeakBytes};ui_block_max_ms={ScrubUiBlockGateMs};scrub_misses={ScrubMissGate};budget_bytes={ScrubCachePeakBytes}"},
	{name = "scrub-capture-paced", preferred = true, realtime = true, benchmark = true, bench_runner = .Bench, timeout = "{ScrubTimeoutSeconds}", args = "--bench-steps {BenchSteps} --bench-step-frames {BenchStepFrames} --bench-direction backward --bench-pace-ms {BenchPaceMs}", perf_gates = "backend_mf>=1;ui_block_max_ms={ScrubUiBlockGateMs};scrub_misses=0;cache_peak_bytes={ScrubCachePeakBytes};budget_bytes={ScrubCachePeakBytes};back_small_p95_ms={ScrubPacedP95Ms};jump_p95_ms={ScrubPacedP95Ms};back_small_misses=0;jump_misses=0;backend_ffmpeg=0;proxy_ready=1"},
	{name = "player", window = true, desktop = true, preferred = true, realtime = true, bench_runner = .App, timeout = "{PlayerTimeoutSeconds}", args = "--player-seconds 3", gates = "drop_pct=5;fps_ratio>=90"},
	{name = "player-perf", realtime = true, timeout = "{PlayerTimeoutSeconds}", args = "--player-seconds {PlayerSeconds}", gates = "drop_pct=2;fps_ratio>=90", perf_gates = "drops={PlayerMaxDrops};fps_ratio>=98;interval_p99_ms={PlayerIntervalP99Ms};lag_p95_ms={PlayerLagP95Ms}", variant_of = "player", perf_scale = true},
	{name = "player-cut", window = true, desktop = true, preferred = true, realtime = true, bench_runner = .App, timeout = "{PlayerTimeoutSeconds}", args = "--player-seconds 3", gates = "drop_pct=5;fps_ratio>=90;active_clip>=2", perf_gates = "drops={PlayerMaxDrops}"},
	{name = "player-transition", window = true, desktop = true, preferred = true, realtime = true, bench_runner = .App, timeout = "{PlayerTimeoutSeconds}", args = "--player-seconds 2", gates = "transition_mixed>=1;composed_fallbacks=0;drop_pct=5;fps_ratio>=90"},
	{name = "player-multi", window = true, desktop = true, preferred = true, realtime = true, bench_runner = .App, timeout = "{PlayerTimeoutSeconds}", args = "--player-seconds 1.5", gates = "layers>=2;layer_draws>=10;layer_draws_max>=1;composite_draws>=10;effect_draws>=1;composed_fallbacks=0;composite_reads_per_frame>=0.5;playhead_moves>=10;drop_pct=5;fps_ratio>=90"},
	{name = "player-mixed", window = true, desktop = true, preferred = true, realtime = true, bench_runner = .App, timeout = "{PlayerTimeoutSeconds}", args = "--player-seconds 1.5", gates = "layers>=2;layer_draws>=10;layer_draws_max>=1;composite_draws>=10;effect_draws>=1;composed_fallbacks=0;composite_reads_per_frame>=0.5;playhead_moves>=10;drop_pct=5;fps_ratio>=90;resize_reopens=0", variant_of = "player-multi"},
	{name = "player-zoom", window = true, desktop = true, preferred = true, realtime = true, bench_runner = .App, timeout = "{PlayerTimeoutSeconds}", args = "--player-seconds 1.5", gates = "zoom_scale_max>=1.5;zoom_travel>=0.1;zoom_draws>=10;zoom_src_min=0.9;composed_fallbacks=0;playhead_moves>=10;drop_pct=5;fps_ratio>=90;resize_reopens=0"},
	{name = "player-seek", window = true, desktop = true, preferred = true, realtime = true, bench_runner = .App, timeout = "{PlayerSeekTimeoutSeconds}", gates = "delta_ms={PlayerSeekDeltaMs}"},
	{name = "av-sync", window = true, desktop = true, preferred = true, realtime = true, bench_runner = .App, timeout = "{AvSyncTimeoutSeconds}", args = "--av-sync-seconds 6", gates = "play_audio_ms=150;play_video_ms=150;pause_audio_ms=150;pause_video_ms=150;cut_audio_ms=150;cut_video_ms=150;cut_gap_ms=150"},
	{name = "av-sync-perf", realtime = true, timeout = "{AvSyncTimeoutSeconds}", args = "--av-sync-seconds {AvSyncSeconds}", gates = "play_audio_ms=150;play_video_ms=150;pause_audio_ms=150;pause_video_ms=150;cut_audio_ms=150;cut_video_ms=150;cut_gap_ms=150", perf_gates = "play_audio_ms={AvSyncAudioLimitMs};play_video_ms={AvSyncVideoLimitMs};pause_audio_ms={AvSyncAudioLimitMs};pause_video_ms={AvSyncVideoLimitMs};cut_audio_ms={AvSyncAudioLimitMs};cut_video_ms={AvSyncVideoLimitMs};cut_gap_ms=50", variant_of = "av-sync", perf_scale = true},
	{name = "av-sync-cut", window = true, desktop = true, preferred = true, realtime = true, bench_runner = .App, timeout = "{AvSyncTimeoutSeconds}", args = "--av-sync-seconds 6", gates = "cut_valid>=1;play_audio_ms=150;play_video_ms=150;pause_audio_ms=150;pause_video_ms=150;cut_audio_ms=150;cut_video_ms=150;cut_gap_ms=150"},
	{name = "av-sync-cut-perf", realtime = true, timeout = "{AvSyncTimeoutSeconds}", args = "--av-sync-seconds {AvSyncSeconds}", gates = "cut_valid>=1;play_audio_ms=150;play_video_ms=150;pause_audio_ms=150;pause_video_ms=150;cut_audio_ms=150;cut_video_ms=150;cut_gap_ms=150", perf_gates = "play_audio_ms={AvSyncAudioLimitMs};play_video_ms={AvSyncVideoLimitMs};pause_audio_ms={AvSyncAudioLimitMs};pause_video_ms={AvSyncVideoLimitMs};cut_audio_ms={AvSyncAudioLimitMs};cut_video_ms={AvSyncVideoLimitMs};cut_gap_ms=50", variant_of = "av-sync-cut", perf_scale = true},
	{name = "rate", window = true, desktop = true, realtime = true, timeout = "120", gates = "rate_ratio>=0.8;rate_ratio=1.25"},
	{name = "export-zoom", preferred = true, export_bpp = true, timeout = "120", gates = "duration_s>=1.9;rmse=0.08;zoom_rmse=0.08;zoom_src_min=0.35;layers>=2;effects>=1;audio_db>=-20;reader_evictions=0"},
	{name = "decode-ffmpeg", preferred = true, bench_runner = .App, timeout = "60", gates = "frames>=5;total_frames>=50"},
	{name = "player-engine", preferred = true, bench_runner = .App, timeout = "60", gates = "frames>=35;presents>=35;drops=0;read_frames>=35"},
	{name = "scrub-engine", preferred = true, bench_runner = .App, timeout = "60", gates = "frames>=4;width>=2;height>=2;cached>=1;fallback_reads>=1"},
	{name = "preview-audio-engine", preferred = true, bench_runner = .App, timeout = "60", gates = "position_s>=0.7;max_clock_error_ms=100;activated>=1;buffered_s>=0.001"},
	{name = "record-engine", preferred = true, bench_runner = .App, timeout = "60", gates = "base_frames>=300;base_repeats=0;base_drops=0;stall_frames>=300;stall_drops>=1;stall_repeats>=1"},
	{name = "multi-track", timeout = "60", preferred = true, gates = "sources=2;tracks=4;media_tracks=2;audio_tracks=2;clips=4;layers>=2;duration_s>=2;audio_tracks_roundtrip=2;cursor_samples>=10;cursor_clicks>=1;zoom_regions>=1;zoom_scale>=1.5"},
	{name = "record", desktop = true, realtime = true, timeout = "120", args = "--record-seconds 1 --record-fps 30", gates = "captured>=15;encoded>=29;drops=5;cursor_samples>=1"},
	{name = "encode", timeout = "60", gates = "keyframes>=6"},
	{name = "mic", timeout = "60"},
	{name = "mux", timeout = "60"},
	{name = "audio", timeout = "60", gates = "max_clock_error_ms=100;buffered_s>=0.001"},
	{name = "system-audio", timeout = "60"},
	{name = "list-sources", timeout = "60"},
	{name = "list-audio-devices", timeout = "60", gates = "playback>=1"},
}

config_for :: proc(name: string) -> (Test_Config, bool) {
	config: Test_Config
	found := false
	for row in TEST_CONFIGS {
		if row.name == name {
			config = row
			found = true
			break
		}
	}
	if !found {
		return {}, false
	}
	if config.variant_of != "" {
		for row in TEST_CONFIGS {
			if row.name != config.variant_of {
				continue
			}
			config.window = config.window || row.window
			config.desktop = config.desktop || row.desktop
			config.realtime = config.realtime || row.realtime
			config.preferred = config.preferred || row.preferred
			config.benchmark = config.benchmark || row.benchmark
			config.export_bpp = config.export_bpp || row.export_bpp
			if config.bench_runner == .None {
				config.bench_runner = row.bench_runner
			}
			// A variant must keep its base correctness gates; its own gate wins
			// when both name the same metric.
			config.gates = merge_gates(row.gates, config.gates)
			if config.perf_gates == "" {
				config.perf_gates = row.perf_gates
			}
			break
		}
	}
	return config, true
}

gate_name :: proc(gate: string) -> string {
	text := strings.trim_space(gate)
	if strings.has_prefix(text, "?") {
		text = text[1:]
	}
	for index in 0 ..< len(text) {
		if text[index] == '=' || text[index] == '>' {
			return text[:index]
		}
	}
	return text
}

// Keeps the variant's gates as written and appends the base gates it does not
// already name, so a copied gate list cannot silently miss a new base gate.
merge_gates :: proc(base, variant: string) -> string {
	if base == "" {
		return variant
	}
	if variant == "" {
		return base
	}
	builder := strings.builder_make(context.temp_allocator)
	strings.write_string(&builder, variant)
	for gate in strings.split(base, ";", context.temp_allocator) {
		trimmed := strings.trim_space(gate)
		if trimmed == "" {
			continue
		}
		name := gate_name(trimmed)
		present := false
		for other in strings.split(variant, ";", context.temp_allocator) {
			if gate_name(other) == name {
				present = true
				break
			}
		}
		if !present {
			strings.write_byte(&builder, ';')
			strings.write_string(&builder, trimmed)
		}
	}
	return strings.to_string(builder)
}

runner_name :: proc(name: string) -> string {
	if config, known := config_for(name); known && config.variant_of != "" {
		return config.variant_of
	}
	return name
}

Registry_Problem :: struct {
	name:  string,
	kind:  Registry_Problem_Kind,
	scope: Test_Scope,
}

Registry_Problem_Kind :: enum u8 {
	Missing_Runner,
	Orphan_Runner,
	Wrong_Scope,
}

registry_problems :: proc(
	specs: []Test_Spec,
	entries: []Runner_Entry,
	scopes: bit_set[Test_Scope],
	extra_names: []string,
	out: []Registry_Problem,
) -> int {
	count := 0
	for spec in specs {
		if spec.scope not_in scopes {
			continue
		}
		if config, _ := config_for(spec.name); config.variant_of != "" {
			continue
		}
		if !has_runner_entry(entries, spec.name) && !has_name(extra_names, spec.name) {
			count = add_registry_problem(out, count, spec.name, .Missing_Runner, spec.scope)
		}
	}
	for entry in entries {
		spec, known := spec_in(specs, entry.name)
		if !known {
			count = add_registry_problem(out, count, entry.name, .Orphan_Runner, .Package)
			continue
		}
		if spec.scope not_in scopes {
			count = add_registry_problem(out, count, entry.name, .Wrong_Scope, spec.scope)
		}
	}
	for name in extra_names {
		if _, known := spec_in(specs, name); !known {
			count = add_registry_problem(out, count, name, .Orphan_Runner, .Package)
		}
	}
	return count
}

add_registry_problem :: proc(
	out: []Registry_Problem,
	count: int,
	name: string,
	kind: Registry_Problem_Kind,
	scope: Test_Scope,
) -> int {
	if count >= len(out) {
		return count
	}
	out[count] = {name = name, kind = kind, scope = scope}
	return count + 1
}

validate_registry :: proc(
	specs: []Test_Spec,
	entries: []Runner_Entry,
	scopes: bit_set[Test_Scope],
	extra_names: []string = nil,
) -> bool {
	problems: [64]Registry_Problem
	count := registry_problems(specs, entries, scopes, extra_names, problems[:])
	for problem in problems[:count] {
		switch problem.kind {
		case .Missing_Runner:
			fmt.eprintf(
				"registry: %s is scope %s but has no runner\n",
				problem.name,
				test_scope_name(problem.scope),
			)
		case .Orphan_Runner:
			fmt.eprintf("registry: runner %s has no registry row\n", problem.name)
		case .Wrong_Scope:
			fmt.eprintf(
				"registry: runner %s runs a %s row outside its scope\n",
				problem.name,
				test_scope_name(problem.scope),
			)
		}
	}
	return count == 0
}

spec_in :: proc(specs: []Test_Spec, name: string) -> (spec: Test_Spec, ok: bool) {
	for candidate in specs {
		if candidate.name == name {
			return candidate, true
		}
	}
	return {}, false
}

has_runner_entry :: proc(entries: []Runner_Entry, name: string) -> bool {
	for entry in entries {
		if entry.name == name {
			return true
		}
	}
	return false
}

has_name :: proc(names: []string, name: string) -> bool {
	for candidate in names {
		if candidate == name {
			return true
		}
	}
	return false
}

TEST_SPECS := [?]Test_Spec {
	{"model", "", .Pure, .Package, "src/model", "odin", "timeline math and project JSON in the model package", false, .None},
	{"cursor", "", .Pure, .Package, "src/cursor", "odin", "cursor samples, clicks and the capture sampler policy", false, .None},
	{"editor-state", "", .Pure, .Package, "src/editor_state", "odin", "timeline layout, drag/tick/transport policy and edit decisions", false, .None},
	{"editor-core", "", .Pure, .Package, "src/editor_core", "odin", "editor commit/history clamps, load state and edit guards", false, .None},
	{"editor-document", "", .Pure, .Package, "src/editor_document", "odin", "document selection, history, zoom and track edit policy", false, .None},
	{"scene", "", .Pure, .Package, "src/scene", "odin", "output-time frame plan, audio track mapping and segments", false, .None},
	{"effect", "", .Pure, .Package, "src/effect", "odin", "effect ids, versions, parameters and resolve", false, .None},
	{"player-state", "", .Pure, .Package, "src/player_state", "odin", "player queue selection, draining and stage matching", false, .None},
	{"playback-engine", "", .Pure, .Package, "src/playback_engine", "odin", "player pump, staged cut, clock and audio-start decisions", false, .None},
	{"composite", "", .Pure, .Package, "src/composite", "odin", "bounded layer decoder pool, composite plan and resolved draw list", false, .None},
	{"media", "", .Pure, .Package, "src/media", "odin", "source port, error ownership and fallback selection", false, .None},
	{"ppm", "", .Pure, .Package, "src/ppm", "odin", "PPM header framing and ARGB packing", false, .None},
	{"child", "", .Pure, .Package, "src/child", "odin", "child spawn, blocking read, kill and reap", false, .None},
	{"options", "", .Pure, .Package, "src/options", "odin", "environment options parsing and defaults", false, .None},
	{"cli", "", .Pure, .Package, "src/cli", "odin", "shared command-line parsing and defaults", false, .None},
	{"app-actions", "", .Pure, .Package, "src/app_actions", "odin", "source picker, selection and capture status decisions", false, .None},
	{"ffmpeg", "", .Pure, .Package, "src/ffmpeg", "odin", "tool paths and encoder arguments", false, .None},
	{"export-unit", "", .Pure, .Package, "src/export", "odin", "filter graph, atempo, output duration, rate parsing", false, .None},
	{"settings", "", .Pure, .Package, "src/settings", "odin", "settings persistence", false, .None},
	{"history", "", .Pure, .Package, "src/history", "odin", "undo/redo snapshots", false, .None},
	{"project-io", "", .Pure, .Package, "src/project_io", "odin", "recording names, project paths and source metadata fill", false, .None},
	{"jsonfile", "", .Pure, .Package, "src/jsonfile", "odin", "atomic JSON write and temp cleanup", false, .None},
	{"harness", "", .Pure, .Package, "src/harness", "odin", "test result JSON and metric gates", false, .None},
	{"bench-report", "", .Pure, .Package, "src/bench_report", "odin", "benchmark metric direction, aggregation, comparison and baseline merge", false, .None},
	{"testargs", "", .Pure, .Package, "src/testargs", "odin", "test argument defaults and the gate list", false, .None},
	{"suite", "", .Pure, .Package, "src/suite", "odin", "suite row selection, arguments and reporting", false, .None},
	{"runplan", "", .Pure, .Package, "src/runplan", "odin", "build-mode selection, only-name validation, fixture needs and staleness", false, .None},
	{"audio-graph", "", .Pure, .Package, "src/audio_graph", "odin", "preview audio filter and mix graph strings", false, .None},
	{"audio-ring", "", .Pure, .Package, "src/audio_ring", "odin", "ring wrap, zero-fill, starvation and discard", false, .None},
	{"preview-policy", "", .Pure, .Package, "src/preview_policy", "odin", "preview sizing, rate and frame index", false, .None},
	{"preview-transition", "", .Pure, .Package, "src/preview_transition", "odin", "transition capture identity, window and mixed/missing classification", false, .None},
	{"scrub-cache", "", .Pure, .Package, "src/scrub", "odin", "scrub request, cache, prefetch and session reuse", false, .None},
	{"scrub-bench", "", .Pure, .Package, "src/scrub_bench", "odin", "benchmark regions, percentiles and drag sizing", false, .None},
	{"preview-audio", "", .Pure, .Package, "src/preview_audio_engine", "odin", "preview audio pump, slot activation and position", false, .None},
	{"audio-sink", "", .Pure, .Package, "src/audio_sink", "odin", "preview sink open, start, stop and latency", false, .None},
	{"capture-options", "", .Pure, .Package, "src/capture_options", "odin", "fps and quality presets to capture options", false, .None},
	{"capture-geometry", "", .Pure, .Package, "src/capture_geometry", "odin", "capture and area-selection rect math, crop and RGBA fit", false, .None},
	{"mf-format", "", .Pure, .Package, "src/mf/format", "odin", "MF frame index, PAR output size and row packing", false, .None},
	{"proxy-policy", "", .Pure, .Package, "src/proxy_gpu/policy", "odin", "proxy bitrate and ffprobe/ffmpeg probe parsing", false, .None},
	{"frame-budget", "", .Pure, .Package, "src/frame_budget", "odin", "priority admission, per-class caps, saturating accounting and the shared ledger", false, .None},
	{"mf-context-owner", "", .Pure, .Package, "src/mf/context_owner", "odin", "immediate-context priority turns, aging and FIFO tickets", false, .None},
	{"queue", "", .Pure, .Package, "src/recorder/queue", "odin", "bounded capture queue eviction and release", false, .None},
	{"session-engine", "", .Pure, .Package, "src/recorder/session_engine", "odin", "capture session start/stop sequence, cleanup and paths", false, .None},
	{"job", "", .Pure, .Package, "src/job", "odin", "background job lifecycle and autosave policy", false, .None},
	{"wav", "", .Pure, .Package, "src/recorder/wav", "odin", "WAV header and sample count", false, .None},
	{"audio-align", "", .Pure, .Package, "src/recorder/audio_align", "odin", "audio offset alignment and mic/system mix", false, .None},
	{"pacing", "", .Pure, .Package, "src/recorder/pacing", "odin", "CFR frame counts and encoder tick scheduling", false, .None},
	{"session-state", "", .Pure, .Package, "src/recorder/session_state", "odin", "capture start/stop planning, output size and notes", false, .None},
	{"loop", "", .Pure, .Package, "src/recorder/loop", "odin", "capture and encoder pacing, eviction and frame repeat", false, .None},
	{"render-plan", "", .Pure, .Package, "src/render", "odin", "per-frame render plan, adapter preference, pool admission and BT.709 color", false, .None},
	{"render-check", "", .Pure, .Package, "src/render_check", "odin", "RGBA image comparison, golden limits and diff images", false, .None},
	{"media-ffmpeg", "", .Pure, .Package, "src/media_ffmpeg", "odin", "FFmpeg PPM source framing, reads and end of stream", false, .None},
	{"project", "--project-test", .Software, .Headless, "", "video file", "project save/load against real media", true, .File},
	{"multi-track", "", .Software, .Headless, "", "project with two media and two audio tracks", "two media and two audio tracks load, save and round-trip", true, .Multi_Track_Project},
	{"export-zoom", "", .Hardware, .App, "", "project with two media and two audio tracks, cursor-follow zoom, GPU", "GPU export frames the multi-track zoom crop and audio like preview", true, .Multi_Track_Project},
	{"thumbs", "--thumbs-test", .Software, .Headless, "", "video file", "filmstrip generation", true, .File},
	{"edit", "--edit-test", .Software, .Headless, "", "video file", "trim, split, delete, undo and redo sequence", true, .File},
	{"decode-ffmpeg", "", .Software, .Headless, "", "video file", "FFmpeg source port decode, seek and end of stream", true, .Tiny_File},
	{"player-engine", "", .Software, .Headless, "", "video file", "player pump and fallback over the FFmpeg source port", true, .Tiny_File},
	{"scrub-engine", "", .Software, .Headless, "", "video file", "scrub cache and fallback over the FFmpeg source port", true, .Tiny_File},
	{"preview-audio-engine", "", .Software, .Headless, "", "video file", "preview audio pump and prepared cut over the FFmpeg reader", true, .Tiny_File},
	{"record-engine", "--record-engine-test", .Software, .Headless, "", "none", "capture and encoder loop over a synthetic frame source", true, .None},
	{"encode", "--encode-test", .Hardware, .App, "", "hardware encoder", "raw BGRA pipe encode", true, .None},
	{"mic", "--mic-test", .Hardware, .App, "", "microphone", "mic capture to WAV", true, .None},
	{"mux", "--mux-test", .Software, .App, "", "video file", "AAC mux", true, .File},
	{"record", "--record-test", .Hardware, .App, "", "display or window", "capture session to MP4", true, .None},
	{"smoke", "--smoke", .Hardware, .App, "", "window, GPU", "native window created and rendered", true, .None},
	{"shot", "--shot", .Hardware, .App, "", "video file or project, GPU", "offscreen render and scrub drag snapshot", true, .File_Or_Project},
	{"shot-composite", "", .Hardware, .App, "", "project with an upper layer and a program grade, GPU", "scrub draws the composed program grade and upper layer", true, .Multi_Track_Project},
	{"shot-composite-mixed", "", .Hardware, .App, "", "project with mixed-resolution layers and a program grade, GPU", "scrub draws the composed program grade over mixed-resolution layers", true, .Mixed_Project},
	{"proxy-gen", "", .Hardware, .App, "", "video file, GPU, ffmpeg/ffprobe with libx264 (default) or hardware H.264 encoder (CAP_PROXY_ENCODER=mf)", "missing proxy is generated, stamped and used for preview", true, .Tiny_File},
	{"proxy-quality", "", .Hardware, .App, "", "hardware H.264 encoder, ffmpeg/ffprobe", "all-intra proxy PSNR floor on a synthetic long-GOP source", true, .None},
	{"proxy-quality-x264", "", .Software, .App, "", "ffmpeg/ffprobe with libx264", "all-intra x264 proxy PSNR floor on a synthetic long-GOP source", true, .None},
	{"shot-zoom", "", .Hardware, .App, "", "project with a zoom region, GPU", "offscreen scrub snapshot applies the zoom crop", true, .Multi_Track_Project},
	{"render", "--render-test", .Software, .App, "", "GPU raster", "offscreen app render compared with committed goldens", true, .None},
	{"commands", "--commands-test", .Software, .App, "", "video file or project", "windowless editor commands: split, delete, undo, speed, trim, save", true, .File_Or_Project},
	{"lifecycle", "--lifecycle-test", .Software, .App, "", "project with two sources", "repeated project open and unload leaks no live resources", true, .Tiny_Cut_Project},
	{"lifecycle-multi", "--lifecycle-multi-test", .Hardware, .App, "", "project with two media tracks, window, GPU, audio", "preview composite readers are released by unload", true, .Multi_Track_Project},
	{"ui", "--ui-test", .Software, .App, "", "none", "windowless UI dispatch and capture guards", true, .None},
	{"export-ui", "", .Hardware, .App, "", "project with two sources, D3D11 GPU, hardware H.264 encoder", "windowless export command, render-frame PNG, cancel and completion", true, .Tiny_Cut_Project},
	{"decode", "--decode-test", .Hardware, .App, "", "video file, DXVA", "scrub decoder frames and cache", true, .File},
	{"decode-compare", "--decode-compare", .Hardware, .App, "", "video file, DXVA", "MF frames against the FFmpeg fallback", true, .Compare_File},
	{"composite-pool", "--composite-test", .Hardware, .App, "", "project with two media tracks, DXVA", "two pooled layer decoders resolve one output time", true, .Multi_Track_Project},
	{"render-core", "--render-core-test", .Hardware, .App, "", "D3D11 GPU", "offscreen render core: layers, zoom crop and goldens", true, .None},
	{"export-gpu", "--export-gpu-test", .Hardware, .App, "", "video file, D3D11 GPU, hardware H.264 encoder", "GPU export host: offscreen render, NV12 encode and staged MP4", true, .Tiny_File},
	{"export-parity", "--export-parity-test", .Hardware, .App, "", "video file, D3D11 GPU, hardware H.264 encoder", "GPU export against the preview-path render at the same output time", true, .Tiny_File},
	{"export-parity-transition", "", .Hardware, .App, "", "project with a crossfade and camera, D3D11 GPU, hardware H.264 encoder", "GPU export against the preview-path render across a crossfade and camera", true, .Transition_Project},
	{"export-parity-mixed", "", .Hardware, .App, "", "project with a 1080p overlay over a 320x180 program, D3D11 GPU, hardware H.264 encoder", "GPU export against the preview-path render with mixed-resolution layers", true, .Mixed_Project},
	{"scrub", "--scrub-benchmark", .Hardware, .App, "", "video file, DXVA", "scrub drag latency", true, .File},
	{"scrub-perf", "", .Hardware, .App, "", "video file, DXVA", "scrub drag latency at acceptance length", true, .File},
	{"scrub-capture", "", .Hardware, .App, "", "video file, DXVA", "scrub drag latency on a capture-like source", true, .Capture_File},
	{"scrub-capture-paced", "", .Hardware, .App, "", "video file, DXVA", "paced backward scrub drag on a capture-like source", true, .Capture_File},
	{"player", "--player-test", .Hardware, .App, "", "window, GPU, audio", "preview playback pacing", true, .File_Or_Project},
	{"player-perf", "", .Hardware, .App, "", "window, GPU, audio", "preview playback pacing at acceptance length", true, .File_Or_Project},
	{"player-cut", "", .Hardware, .App, "", "project with a source-changing cut, window, GPU, audio", "preview playback across a source cut", true, .Tiny_Cut_Project},
	{"player-transition", "", .Hardware, .App, "", "project with a crossfade, window, GPU, audio", "preview mixes the captured outgoing frame across a crossfade", true, .Transition_Project},
	{"player-multi", "", .Hardware, .App, "", "project with two media tracks, window, GPU, audio", "preview composites two media tracks", true, .Multi_Track_Project},
	{"player-mixed", "", .Hardware, .App, "", "project with mixed-resolution media tracks, window, GPU, audio", "preview composites mixed-resolution layers without resize reopens", true, .Mixed_Project},
	{"player-zoom", "", .Hardware, .App, "", "project with a zoom region, window, GPU, audio", "preview resolves the cursor-follow zoom crop", true, .Multi_Track_Project},
	{"player-seek", "--player-seek-test", .Hardware, .App, "", "window, GPU, audio", "paused seek accuracy", true, .File_Or_Project},
	{"av-sync", "--av-sync-test", .Hardware, .App, "", "window, GPU, audio", "audio master clock through a source cut", true, .File_Or_Project},
	{"av-sync-perf", "", .Hardware, .App, "", "window, GPU, audio", "audio master clock at acceptance length", true, .File_Or_Project},
	{"av-sync-cut", "", .Hardware, .App, "", "project with a source-changing cut, window, GPU, audio", "audio master clock across a source cut", true, .Cut_Project},
	{"av-sync-cut-perf", "", .Hardware, .App, "", "project with a source-changing cut, window, GPU, audio", "audio master clock across a source cut at acceptance length", true, .Cut_Project},
	{"rate", "--rate-test", .Hardware, .App, "", "window, GPU, audio", "speed preset playback rate", true, .File},
	{"audio", "--audio-test", .Hardware, .App, "", "video file, audio device", "preview audio ring buffer", true, .File},
	{"system-audio", "--system-audio-test", .Hardware, .App, "", "loopback device", "WASAPI loopback capture", true, .None},
	{"list-sources", "--list-sources", .Software, .App, "", "desktop", "enumerate capture sources", true, .None},
	{"list-audio-devices", "--list-audio-devices", .Hardware, .App, "", "audio device", "enumerate audio devices", true, .None},
}

MAX_GATES :: 16

Gate :: struct {
	name:    string,
	max:     f64,
	min:     f64,
	has_max: bool,
	has_min: bool,
}

gates: [MAX_GATES]Gate
gate_count: int
deny_skips: bool

parse_gate :: proc(value: string) -> (gate: Gate, ok: bool) {
	if split := strings.index(value, ">="); split > 0 {
		limit, parsed := strconv.parse_f64(value[split + 2:])
		if parsed {
			return {name = value[:split], min = limit, has_min = true}, true
		}
		return {}, false
	}
	if split := strings.index_byte(value, '='); split > 0 && value[0] != '>' {
		limit, parsed := strconv.parse_f64(value[split + 1:])
		if parsed {
			return {name = value[:split], max = limit, has_max = true}, true
		}
	}
	return {}, false
}

gate_allows :: proc(gate: Gate, value: f64) -> bool {
	if gate.has_max && value > gate.max {
		return false
	}
	if gate.has_min && value < gate.min {
		return false
	}
	return true
}

set_gates :: proc(values: []string) -> bool {
	gate_count = 0
	ok := true
	for value in values {
		if gate_count >= len(gates) {
			fmt.eprintf("too many gates; ignoring %s\n", value)
			return false
		}
		gate, parsed := parse_gate(value)
		if !parsed {
			fmt.eprintf("invalid gate: %s\n", value)
			ok = false
			continue
		}
		gates[gate_count] = gate
		gate_count += 1
	}
	return ok
}

set_deny_skips :: proc(enabled: bool) {
	deny_skips = enabled
}

find_metric :: proc(metrics: []Test_Metric, name: string) -> (value: f64, found: bool) {
	for metric in metrics {
		if metric.name == name {
			return metric.value, true
		}
	}
	return 0, false
}

test_result: Test_Result
test_active: bool
test_failed: bool

test_begin :: proc(name: string, tier: Test_Tier) {
	delete(test_result.metrics)
	test_result = {
		name    = name,
		tier    = tier,
		ok      = true,
		started = time.tick_now(),
	}
	test_active = true
}

result_metric :: proc(result: ^Test_Result, name: string, value: f64) {
	append(&result.metrics, Test_Metric{name = name, value = value})
}

test_metric :: proc(name: string, value: f64) {
	result_metric(&test_result, name, value)
}

WINDOW_MIN_CALLBACK_RATE :: 20.0

window_not_drawing :: proc(frame_callbacks: u64, seconds: f64, presented: u64) -> bool {
	if presented > 0 || seconds <= 0 {
		return false
	}
	return f64(frame_callbacks) / seconds < WINDOW_MIN_CALLBACK_RATE
}

result_detail :: proc(result: ^Test_Result, format: string, args: ..any) {
	if result.detail_len >= len(result.detail) {
		return
	}
	if result.detail_len > 0 && result.detail_len + 1 < len(result.detail) {
		result.detail[result.detail_len] = ';'
		result.detail_len += 1
	}
	remaining := len(result.detail) - result.detail_len
	text := fmt.bprintf(result.detail[result.detail_len:], format, ..args)
	result.detail_len += min(len(text), remaining)
}

result_fail :: proc(result: ^Test_Result, format: string, args: ..any) -> bool {
	result.ok = false
	result_detail(result, format, ..args)
	return false
}

test_detail :: proc(format: string, args: ..any) {
	result_detail(&test_result, format, ..args)
}

test_fail :: proc(format: string, args: ..any) -> bool {
	return result_fail(&test_result, format, ..args)
}

test_require :: proc(condition: bool, format: string, args: ..any) -> bool {
	if condition {
		return true
	}
	return test_fail(format, ..args)
}

json_escape :: proc(builder: ^strings.Builder, text: string) {
	strings.write_byte(builder, '"')
	for char in text {
		switch char {
		case '"':
			strings.write_string(builder, "\\\"")
		case '\\':
			strings.write_string(builder, "\\\\")
		case '\n':
			strings.write_string(builder, "\\n")
		case '\r':
			strings.write_string(builder, "\\r")
		case '\t':
			strings.write_string(builder, "\\t")
		case:
			if char < 0x20 {
				fmt.sbprintf(builder, "\\u%04x", char)
			} else {
				strings.write_rune(builder, char)
			}
		}
	}
	strings.write_byte(builder, '"')
}

write_result_json :: proc(result: ^Test_Result, seconds: f64, builder: ^strings.Builder) {
	strings.write_string(builder, "{\"test\":")
	json_escape(builder, result.name)
	fmt.sbprintf(builder, ",\"tier\":%d,\"ok\":%v,\"seconds\":%.3f", int(result.tier), result.ok, seconds)
	strings.write_string(builder, ",\"metrics\":{")
	for metric, index in result.metrics {
		if index > 0 {
			strings.write_byte(builder, ',')
		}
		json_escape(builder, metric.name)
		fmt.sbprintf(builder, ":%.6f", metric.value)
	}
	strings.write_string(builder, "},\"detail\":")
	detail := string(result.detail[:result.detail_len])
	json_escape(builder, detail)
	if result.skipped {
		strings.write_string(builder, ",\"skip\":true,\"skip_reason\":")
		json_escape(builder, detail)
	}
	strings.write_string(builder, "}")
}

print_result :: proc() {
	seconds := time.duration_seconds(time.tick_since(test_result.started))
	builder: strings.Builder
	strings.builder_init(&builder, context.temp_allocator)
	defer strings.builder_destroy(&builder)
	write_result_json(&test_result, seconds, &builder)
	fmt.println(strings.to_string(builder))
}

apply_gates :: proc(result: ^Test_Result, gate_list: []Gate) -> bool {
	if result.skipped {
		return true
	}
	ok := true
	for gate in gate_list {
		value, found := find_metric(result.metrics[:], gate.name)
		if !found {
			ok = result_fail(result, "gate %s missing", gate.name)
			continue
		}
		if !gate_allows(gate, value) {
			if gate.has_max {
				ok = result_fail(result, "%s %.3f > %.3f", gate.name, value, gate.max)
			} else {
				ok = result_fail(result, "%s %.3f < %.3f", gate.name, value, gate.min)
			}
		}
	}
	return ok
}

test_skip :: proc(reason: string) {
	if !test_active {
		return
	}
	if deny_skips {
		_ = test_fail("skip: %s", reason)
		_ = test_end()
		return
	}
	if !test_result.ok {
		_ = test_end()
		return
	}
	test_result.skipped = true
	test_result.ok = true
	clear(&test_result.metrics)
	test_result.detail_len = 0
	test_detail("%s", reason)
	print_result()
	test_active = false
}

test_end :: proc() -> bool {
	_ = apply_gates(&test_result, gates[:gate_count])
	print_result()
	test_active = false
	if !test_result.ok {
		test_failed = true
	}
	return test_result.ok
}

test_abort :: proc(format: string, args: ..any) {
	_ = test_fail(format, ..args)
	_ = test_end()
}

test_finish_process :: proc() {
	if test_failed {
		os.exit(1)
	}
}

test_scope_name :: proc(scope: Test_Scope) -> string {
	switch scope {
	case .Package:
		return "package"
	case .Headless:
		return "headless"
	case .App:
		return "app"
	}
	return "unknown"
}

test_mode_name :: proc(realtime: bool) -> string {
	if realtime {
		return "release"
	}
	return "debug"
}

list_limit :: proc(max_tier: int, all_tiers: bool) -> int {
	if all_tiers {
		return int(Test_Tier.Hardware)
	}
	return max_tier
}

test_list :: proc(max_tier := 2, all_tiers := false) {
	limit := list_limit(max_tier, all_tiers)
	fmt.println("name             tier  scope     json  window desktop  mode     needs                 summary")
	for spec in TEST_SPECS {
		if int(spec.tier) > limit {
			continue
		}
		config, _ := config_for(spec.name)
		fmt.printf(
			"%-16s %d     %-8s  %-4v  %-6v %-7v  %-7s  %-21s %s\n",
			spec.name,
			int(spec.tier),
			test_scope_name(spec.scope),
			spec.json,
			config.window,
			config.desktop,
			test_mode_name(config.realtime),
			spec.needs,
			spec.summary,
		)
	}
	fmt.println()
	fmt.println("tier 0: package suites (odin test <package>); no binary")
	fmt.println("tier 1: headless binary, no window, GPU raster, or audio device")
	fmt.println("tier 2: window, hardware decode, or audio device; run one at a time")
	fmt.println("json=true: the runner prints one JSON result line and exits nonzero on failure")
	fmt.println("source: file, compare_file, file_or_project, cut_project, tiny_cut_project, multi_track_project, mixed_project, tiny_file, or none")
	fmt.println("mode: debug for functional cases, release for real-time cases and their variants")
	fmt.println("gates: always on; perf gates apply with -Perf")
	fmt.println("the runner adds --open or --open-project from the source kind; per-case extra")
	fmt.println("arguments, gates and timeouts come from --list-tests --json")
}

bench_runner_name :: proc(runner: Bench_Runner) -> string {
	switch runner {
	case .None:
		return "none"
	case .Bench:
		return "bench"
	case .App:
		return "app"
	}
	return "none"
}

test_source_name :: proc(source: Test_Source) -> string {
	switch source {
	case .None:
		return "none"
	case .File:
		return "file"
	case .Compare_File:
		return "compare_file"
	case .Capture_File:
		return "capture_file"
	case .File_Or_Project:
		return "file_or_project"
	case .Cut_Project:
		return "cut_project"
	case .Tiny_Cut_Project:
		return "tiny_cut_project"
	case .Multi_Track_Project:
		return "multi_track_project"
	case .Mixed_Project:
		return "mixed_project"
	case .Transition_Project:
		return "transition_project"
	case .Tiny_File:
		return "tiny_file"
	}
	return "none"
}

write_gate_array_json :: proc(builder: ^strings.Builder, gates: []Gate) {
	strings.write_byte(builder, '[')
	for gate, index in gates {
		if index > 0 {
			strings.write_byte(builder, ',')
		}
		strings.write_string(builder, "{\"metric\":")
		json_escape(builder, gate.name)
		strings.write_string(builder, ",\"min\":")
		if gate.has_min {
			format_threshold(builder, gate.min)
		} else {
			strings.write_string(builder, "null")
		}
		strings.write_string(builder, ",\"max\":")
		if gate.has_max {
			format_threshold(builder, gate.max)
		} else {
			strings.write_string(builder, "null")
		}
		strings.write_byte(builder, '}')
	}
	strings.write_byte(builder, ']')
}

write_gate_list_json :: proc(builder: ^strings.Builder, gates: []Gate) {
	strings.write_string(builder, ",\"gate_list\":")
	write_gate_array_json(builder, gates)
}

test_list_json :: proc(max_tier: int, args: ^testargs.Args) -> bool {
	limit := list_limit(max_tier, args != nil && args.list_all)
	builder: strings.Builder
	strings.builder_init(&builder, context.temp_allocator)
	defer strings.builder_destroy(&builder)

	first := true
	strings.write_byte(&builder, '[')
	for spec in TEST_SPECS {
		if int(spec.tier) > limit {
			continue
		}
		config, _ := config_for(spec.name)
		resolved_args, args_ok := expand_list_text(config.args, args)
		if !args_ok {
			fmt.eprintf("registry: %s has an invalid argument placeholder in '%s'\n", spec.name, config.args)
			return false
		}
		gate_rows, gates_ok := expand_gate_list(config.gates, args)
		if !gates_ok {
			fmt.eprintf("registry: %s has an invalid gate list '%s'\n", spec.name, config.gates)
			return false
		}
		perf_gate_rows, perf_gates_ok := expand_gate_list(config.perf_gates, args)
		if !perf_gates_ok {
			fmt.eprintf("registry: %s has an invalid perf gate list '%s'\n", spec.name, config.perf_gates)
			return false
		}
		timeout_spec := config.timeout
		if timeout_spec == "" {
			timeout_spec = DEFAULT_TEST_TIMEOUT
		}
		timeout, timeout_ok := expand_list_text(timeout_spec, args)
		if !timeout_ok {
			fmt.eprintf("registry: %s has an invalid timeout placeholder in '%s'\n", spec.name, timeout_spec)
			return false
		}
		wall, wall_ok := expand_list_text(config.wall, args)
		if !wall_ok {
			fmt.eprintf("registry: %s has an invalid wall placeholder in '%s'\n", spec.name, config.wall)
			return false
		}
		if !first {
			strings.write_byte(&builder, ',')
		}
		first = false
		strings.write_string(&builder, "{\"name\":")
		json_escape(&builder, spec.name)
		strings.write_string(&builder, ",\"flag\":")
		json_escape(&builder, spec.flag)
		fmt.sbprintf(&builder, ",\"tier\":%d,\"scope\":", int(spec.tier))
		json_escape(&builder, test_scope_name(spec.scope))
		strings.write_string(&builder, ",\"package\":")
		json_escape(&builder, spec.package_path)
		strings.write_string(&builder, ",\"needs\":")
		json_escape(&builder, spec.needs)
		strings.write_string(&builder, ",\"summary\":")
		json_escape(&builder, spec.summary)
		fmt.sbprintf(&builder, ",\"json\":%v,\"source\":", spec.json)
		json_escape(&builder, test_source_name(spec.source))
		fmt.sbprintf(&builder, ",\"window\":%v,\"desktop\":%v,\"preferred\":%v,\"realtime\":%v", config.window, config.desktop, config.preferred, config.realtime)
		strings.write_string(&builder, ",\"timeout\":")
		json_escape(&builder, timeout)
		strings.write_string(&builder, ",\"args\":")
		json_escape(&builder, resolved_args)
		strings.write_string(&builder, ",\"gates\":")
		json_escape(&builder, config.gates)
		write_gate_list_json(&builder, gate_rows)
		strings.write_string(&builder, ",\"perf_gates\":")
		json_escape(&builder, config.perf_gates)
		strings.write_string(&builder, ",\"perf_gate_list\":")
		write_gate_array_json(&builder, perf_gate_rows)
		strings.write_string(&builder, ",\"wall\":")
		json_escape(&builder, wall)
		fmt.sbprintf(&builder, ",\"perf_scale\":%v", config.perf_scale)
		strings.write_string(&builder, ",\"bench_runner\":")
		json_escape(&builder, bench_runner_name(config.bench_runner))
		strings.write_string(&builder, ",\"variant_of\":")
		json_escape(&builder, config.variant_of)
		strings.write_string(&builder, ",\"variant_env\":")
		json_escape(&builder, config.variant_env)
		strings.write_byte(&builder, '}')
	}
	strings.write_byte(&builder, ']')

	fmt.println(strings.to_string(builder))
	return true
}

test_specs :: proc() -> []Test_Spec {
	return TEST_SPECS[:]
}

test_spec_by_name :: proc(name: string) -> (Test_Spec, bool) {
	for spec in TEST_SPECS {
		if spec.name == name {
			return spec, true
		}
	}
	return {}, false
}

test_dir :: proc() -> string {
	if dir := os.get_env("CAP_TEST_DIR"); dir != "" {
		return dir
	}
	dir := work_dir()
	defer delete(dir)
	return strings.clone(dir)
}

test_path :: proc(name: string) -> string {
	dir := test_dir()
	defer delete(dir)
	_ = os2.make_directory_all(dir)
	return filepath.join([]string{dir, name}) or_else name
}

goldens_dir :: proc() -> string {
	if dir := os.get_env("CAP_GOLDENS_DIR"); dir != "" {
		return dir
	}
	dir := work_dir()
	defer delete(dir)
	return filepath.join([]string{dir, "..", "goldens", "render"}) or_else "goldens/render"
}

goldens_update :: proc() -> bool {
	value := os.get_env("CAP_UPDATE_GOLDENS")
	defer delete(value)
	return value != "" && value != "0"
}
