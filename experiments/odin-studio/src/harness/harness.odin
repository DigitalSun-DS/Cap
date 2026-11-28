package harness

import "core:fmt"
import "core:os"
import "core:os/os2"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:time"

import "../testargs"

work_dir :: proc() -> string {
	dir := filepath.dir(os.args[0])
	if dir == "" {
		return "."
	}
	return dir
}

Test_Tier :: enum u8 {
	Model    = 0,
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
	Cap_Project,
	File_Or_Project,
}

Test_Metric :: struct {
	name:  string,
	value: f64,
}

Test_Result :: struct {
	name:    string,
	tier:    Test_Tier,
	ok:      bool,
	detail:  [1024]u8,
	detail_len: int,
	metrics: [16]Test_Metric,
	count:   int,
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

TEST_SPECS := [?]Test_Spec {
	{"model", "", .Model, .Package, "src/model", "odin", "timeline math and project JSON in the model package", false, .None},
	{"editor-state", "", .Model, .Package, "src/editor_state", "odin", "timeline view math, hit testing and trim deltas", false, .None},
	{"options", "", .Model, .Package, "src/options", "odin", "environment options parsing and defaults", false, .None},
	{"cli", "", .Model, .Package, "src/cli", "odin", "shared command-line parsing and defaults", false, .None},
	{"ffmpeg", "", .Model, .Package, "src/ffmpeg", "odin", "tool paths and encoder arguments", false, .None},
	{"export-unit", "", .Model, .Package, "src/export", "odin", "filter graph, atempo, output duration, rate parsing", false, .None},
	{"cap-project-unit", "", .Model, .Package, "src/cap_project", "odin", "Cap import/write, path remap, non-destructive write", false, .None},
	{"settings", "", .Model, .Package, "src/settings", "odin", "settings persistence", false, .None},
	{"history", "", .Model, .Package, "src/history", "odin", "undo/redo snapshots", false, .None},
	{"harness", "", .Model, .Package, "src/harness", "odin", "test result JSON and metric gates", false, .None},
	{"audio-graph", "", .Model, .Package, "src/audio_graph", "odin", "preview audio filter and mix graph strings", false, .None},
	{"preview-policy", "", .Model, .Package, "src/preview_policy", "odin", "preview sizing, scrub and audio-start policy", false, .None},
	{"capture-options", "", .Model, .Package, "src/capture_options", "odin", "fps and quality presets to capture options", false, .None},
	{"queue", "", .Model, .Package, "src/recorder/queue", "odin", "bounded capture queue eviction and release", false, .None},
	{"wav", "", .Model, .Package, "src/recorder/wav", "odin", "WAV header and sample count", false, .None},
	{"project", "--project-test", .Software, .Headless, "", "video file", "project save/load against real media", true, .File},
	{"cap-project", "--cap-project-test", .Software, .Headless, "", "Cap project dir", "read-only Cap project import", true, .Cap_Project},
	{"cap-write", "--cap-write-test", .Software, .Headless, "", "video file", "Cap project writer round trip", true, .File},
	{"export", "--export-test", .Software, .Headless, "", "video file, encoder", "FFmpeg timeline export with progress", true, .File_Or_Project},
	{"thumbs", "--thumbs-test", .Software, .Headless, "", "video file", "filmstrip generation", true, .File},
	{"edit", "--edit-test", .Software, .Headless, "", "video file", "trim, split, delete, undo and redo sequence", true, .File},
	{"encode", "--encode-test", .Software, .App, "", "encoder", "raw BGRA pipe encode", false, .None},
	{"mic", "--mic-test", .Hardware, .App, "", "microphone", "mic capture to WAV", false, .None},
	{"mux", "--mux-test", .Software, .App, "", "video file", "AAC mux", false, .None},
	{"record", "--record-test", .Hardware, .App, "", "display or window", "capture session to MP4", false, .None},
	{"smoke", "--smoke", .Hardware, .App, "", "window, GPU", "native window created and rendered", true, .None},
	{"shot", "--shot", .Hardware, .App, "", "video file or project, GPU", "offscreen render and scrub drag snapshot", true, .File_Or_Project},
	{"decode", "--decode-test", .Hardware, .App, "", "video file, DXVA", "scrub decoder frames and cache", true, .File},
	{"decode-compare", "--decode-compare", .Hardware, .App, "", "video file, DXVA", "MF frames against the FFmpeg fallback", true, .Compare_File},
	{"scrub", "--scrub-benchmark", .Hardware, .App, "", "video file, DXVA", "scrub drag latency", true, .File},
	{"player", "--player-test", .Hardware, .App, "", "window, GPU, audio", "preview playback pacing", true, .File_Or_Project},
	{"player-seek", "--player-seek-test", .Hardware, .App, "", "window, GPU, audio", "paused seek accuracy", true, .File_Or_Project},
	{"av-sync", "--av-sync-test", .Hardware, .App, "", "window, GPU, audio", "audio master clock through a source cut", true, .File_Or_Project},
	{"rate", "--rate-test", .Hardware, .App, "", "window, GPU, audio", "speed preset playback rate", true, .File},
	{"audio", "--audio-test", .Hardware, .App, "", "audio device", "preview audio ring buffer", false, .None},
	{"system-audio", "--system-audio-test", .Hardware, .App, "", "loopback device", "WASAPI loopback capture", false, .None},
	{"scale", "--scale-test", .Software, .App, "", "none", "window resize scaling", false, .None},
	{"list-sources", "--list-sources", .Software, .App, "", "desktop", "enumerate capture sources", false, .None},
	{"list-audio-devices", "--list-audio-devices", .Hardware, .App, "", "audio device", "enumerate audio devices", false, .None},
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
	test_result = {
		name    = name,
		tier    = tier,
		ok      = true,
		started = time.tick_now(),
	}
	test_active = true
}

test_metric :: proc(name: string, value: f64) {
	if test_result.count >= len(test_result.metrics) {
		fmt.eprintf("test_metric: no room for %s\n", name)
		return
	}
	test_result.metrics[test_result.count] = {name = name, value = value}
	test_result.count += 1
}

test_detail :: proc(format: string, args: ..any) {
	if test_result.detail_len >= len(test_result.detail) {
		return
	}
	if test_result.detail_len > 0 && test_result.detail_len + 1 < len(test_result.detail) {
		test_result.detail[test_result.detail_len] = ';'
		test_result.detail_len += 1
	}
	remaining := len(test_result.detail) - test_result.detail_len
	text := fmt.bprintf(test_result.detail[test_result.detail_len:], format, ..args)
	test_result.detail_len += min(len(text), remaining)
}

test_fail :: proc(format: string, args: ..any) -> bool {
	test_result.ok = false
	test_detail(format, ..args)
	return false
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

test_end :: proc() -> bool {
	for gate in gates[:gate_count] {
		value, found := find_metric(test_result.metrics[:test_result.count], gate.name)
		if !found {
			_ = test_fail("gate %s missing", gate.name)
		} else if !gate_allows(gate, value) {
			if gate.has_max {
				_ = test_fail("%s %.3f > %.3f", gate.name, value, gate.max)
			} else {
				_ = test_fail("%s %.3f < %.3f", gate.name, value, gate.min)
			}
		}
	}
	seconds := time.duration_seconds(time.tick_since(test_result.started))
	builder: strings.Builder
	strings.builder_init(&builder, context.temp_allocator)
	defer strings.builder_destroy(&builder)

	strings.write_string(&builder, "{\"test\":")
	json_escape(&builder, test_result.name)
	fmt.sbprintf(&builder, ",\"tier\":%d,\"ok\":%v,\"seconds\":%.3f", int(test_result.tier), test_result.ok, seconds)
	strings.write_string(&builder, ",\"metrics\":{")
	for index in 0 ..< test_result.count {
		if index > 0 {
			strings.write_byte(&builder, ',')
		}
		metric := test_result.metrics[index]
		json_escape(&builder, metric.name)
		fmt.sbprintf(&builder, ":%.6f", metric.value)
	}
	strings.write_string(&builder, "},\"detail\":")
	json_escape(&builder, string(test_result.detail[:test_result.detail_len]))
	strings.write_string(&builder, "}")

	fmt.println(strings.to_string(builder))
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

test_list :: proc(max_tier := 2) {
	fmt.println("name             tier  scope     json  needs                 summary")
	for spec in TEST_SPECS {
		if int(spec.tier) > max_tier {
			continue
		}
		fmt.printf(
			"%-16s %d     %-8s  %-4v  %-21s %s\n",
			spec.name,
			int(spec.tier),
			test_scope_name(spec.scope),
			spec.json,
			spec.needs,
			spec.summary,
		)
	}
	fmt.println()
	fmt.println("tier 0: package suites (odin test <package>); no binary")
	fmt.println("tier 1: headless binary, no window, GPU raster, or audio device")
	fmt.println("tier 2: window, hardware decode, or audio device; run one at a time")
	fmt.println("json=true: the runner prints one JSON result line and exits nonzero on failure")
	fmt.println("source: file, compare_file, cap_project, file_or_project, or none")
	fmt.println("the runner adds --open or --open-project from the source kind; extra flags are")
	fmt.println("--player-seconds, --av-sync-seconds, --rate-speed, --bench-steps,")
	fmt.println("--bench-step-frames, --perf and --gate name=max or name>=min")
}

test_source_name :: proc(source: Test_Source) -> string {
	switch source {
	case .None:
		return "none"
	case .File:
		return "file"
	case .Compare_File:
		return "compare_file"
	case .Cap_Project:
		return "cap_project"
	case .File_Or_Project:
		return "file_or_project"
	}
	return "none"
}

test_list_json :: proc(max_tier := 2) {
	builder: strings.Builder
	strings.builder_init(&builder, context.temp_allocator)
	defer strings.builder_destroy(&builder)

	first := true
	strings.write_byte(&builder, '[')
	for spec in TEST_SPECS {
		if int(spec.tier) > max_tier {
			continue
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
		strings.write_byte(&builder, '}')
	}
	strings.write_byte(&builder, ']')

	fmt.println(strings.to_string(builder))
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
	return strings.clone(work_dir())
}

test_path :: proc(name: string) -> string {
	dir := test_dir()
	defer delete(dir)
	_ = os2.make_directory_all(dir)
	return filepath.join([]string{dir, name}) or_else name
}

test_wait :: proc(label: string, timeout: time.Duration, ready: proc() -> bool) -> bool {
	deadline := time.tick_now()
	for !ready() {
		if time.tick_since(deadline) > timeout {
			test_fail("%s did not settle within %v", label, timeout)
			return false
		}
		time.sleep(time.Millisecond)
	}
	return true
}
