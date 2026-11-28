package harness

import "core:fmt"
import "core:os"
import "core:os/os2"
import "core:path/filepath"
import "core:strings"
import "core:time"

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

Test_Args :: struct {
	name:              string,
	open_path:         string,
	open_project:      string,
	keep_project:      bool,
	player_seconds:    f64,
	player_seek:       f64,
	av_sync_seconds:   f64,
	rate_speed:        f64,
	bench_steps:       int,
	bench_step_frames: int,
	record_seconds:    int,
	record_fps:        int,
	record_mic:        bool,
	record_system_audio: bool,
	record_display:    int,
	record_window:     string,
	record_window_region: bool,
	record_area:       [4]int,
	has_record_area:   bool,
}

Runner_Result :: enum u8 {
	Done,
	Open_Ui,
}

Runner :: proc(args: ^Test_Args) -> Runner_Result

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
	args:    []string,
}

TEST_SPECS := [?]Test_Spec {
	{"model", "", .Model, .Package, "src/model", "odin", "timeline math and project JSON in the model package", false, nil},
	{"editor-state", "", .Model, .Package, "src/editor_state", "odin", "timeline view math, hit testing and trim deltas", false, nil},
	{"options", "", .Model, .Package, "src/options", "odin", "environment options parsing and defaults", false, nil},
	{"cli", "", .Model, .Package, "src/cli", "odin", "shared command-line parsing and defaults", false, nil},
	{"ffmpeg", "", .Model, .Package, "src/ffmpeg", "odin", "tool paths and encoder arguments", false, nil},
	{"export-unit", "", .Model, .Package, "src/export", "odin", "filter graph, atempo, output duration, rate parsing", false, nil},
	{"cap-project-unit", "", .Model, .Package, "src/cap_project", "odin", "Cap import/write, path remap, non-destructive write", false, nil},
	{"settings", "", .Model, .Package, "src/settings", "odin", "settings persistence", false, nil},
	{"history", "", .Model, .Package, "src/history", "odin", "undo/redo snapshots", false, nil},
	{"queue", "", .Model, .Package, "src/recorder/queue", "odin", "bounded capture queue eviction and release", false, nil},
	{"wav", "", .Model, .Package, "src/recorder/wav", "odin", "WAV header and sample count", false, nil},
	{"project", "--project-test", .Software, .Headless, "", "video file", "project save/load against real media", true, {"--project-test", "--open", "{fixture}"}},
	{"cap-project", "--cap-project-test", .Software, .Headless, "", "Cap project dir", "read-only Cap project import", true, {"--cap-project-test", "--open", "{cap_project}"}},
	{"cap-write", "--cap-write-test", .Software, .Headless, "", "video file", "Cap project writer round trip", true, {"--cap-write-test", "--open", "{fixture}"}},
	{"export", "--export-test", .Software, .Headless, "", "video file, encoder", "FFmpeg timeline export with progress", true, {"--export-test", "{open_source}"}},
	{"thumbs", "--thumbs-test", .Software, .Headless, "", "video file", "filmstrip generation", true, {"--thumbs-test", "--open", "{fixture}"}},
	{"edit", "--edit-test", .Software, .Headless, "", "video file", "trim, split, delete, undo and redo sequence", true, {"--edit-test", "--open", "{fixture}"}},
	{"encode", "--encode-test", .Software, .App, "", "encoder", "raw BGRA pipe encode", false, nil},
	{"mic", "--mic-test", .Hardware, .App, "", "microphone", "mic capture to WAV", false, nil},
	{"mux", "--mux-test", .Software, .App, "", "video file", "AAC mux", false, nil},
	{"record", "--record-test", .Hardware, .App, "", "display or window", "capture session to MP4", false, nil},
	{"smoke", "--smoke", .Hardware, .App, "", "window, GPU", "native window created and rendered", true, {"--smoke"}},
	{"shot", "--shot", .Hardware, .App, "", "GPU, optional video", "offscreen render and scrub drag snapshot", true, nil},
	{"decode", "--decode-test", .Hardware, .App, "", "video file, DXVA", "scrub decoder frames and cache", true, {"--decode-test", "--open", "{fixture}"}},
	{"decode-compare", "--decode-compare", .Hardware, .App, "", "video file, DXVA", "MF frames against the FFmpeg fallback", true, {"--decode-compare", "--open", "{compare_fixture}"}},
	{"scrub", "--scrub-benchmark", .Hardware, .App, "", "video file, DXVA", "scrub drag latency", true, {"--scrub-benchmark", "--open", "{fixture}", "--bench-steps", "{bench_steps}", "--bench-step-frames", "{bench_step_frames}"}},
	{"player", "--player-test", .Hardware, .App, "", "window, GPU, audio", "preview playback pacing", true, {"--player-test", "{open_source}", "--player-seconds", "{player_seconds}"}},
	{"player-seek", "--player-seek-test", .Hardware, .App, "", "window, GPU, audio", "paused seek accuracy", true, {"--player-seek-test", "{open_source}", "--player-seek", "{seek_seconds}"}},
	{"av-sync", "--av-sync-test", .Hardware, .App, "", "window, GPU, audio", "audio master clock through a source cut", true, {"--av-sync-test", "{open_source}", "--av-sync-seconds", "{av_sync_seconds}"}},
	{"rate", "--rate-test", .Hardware, .App, "", "window, GPU, audio", "speed preset playback rate", true, {"--rate-test", "--open", "{fixture}", "--rate-speed", "2"}},
	{"audio", "--audio-test", .Hardware, .App, "", "audio device", "preview audio ring buffer", false, nil},
	{"system-audio", "--system-audio-test", .Hardware, .App, "", "loopback device", "WASAPI loopback capture", false, nil},
	{"scale", "--scale-test", .Software, .App, "", "none", "window resize scaling", false, nil},
	{"list-sources", "--list-sources", .Software, .App, "", "desktop", "enumerate capture sources", false, nil},
	{"list-audio-devices", "--list-audio-devices", .Hardware, .App, "", "audio device", "enumerate audio devices", false, nil},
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
	fmt.println("args: the harness command template; tokens are {fixture}, {compare_fixture}, {cap_project},")
	fmt.println("      {open_source}, {player_seconds}, {av_sync_seconds}, {seek_seconds}, {bench_steps}, {bench_step_frames}")
}

test_json_strings :: proc(builder: ^strings.Builder, values: []string) {
	strings.write_byte(builder, '[')
	for value, index in values {
		if index > 0 {
			strings.write_byte(builder, ',')
		}
		json_escape(builder, value)
	}
	strings.write_byte(builder, ']')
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
		fmt.sbprintf(&builder, ",\"json\":%v,\"args\":", spec.json)
		test_json_strings(&builder, spec.args)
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
