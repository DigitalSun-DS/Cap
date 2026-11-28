package main

import "core:fmt"
import "core:os"
import "core:os/os2"
import "core:path/filepath"
import "core:strings"
import "core:time"

Test_Tier :: enum u8 {
	Model    = 0,
	Software = 1,
	Hardware = 2,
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

Test_Spec :: struct {
	name:    string,
	flag:    string,
	tier:    Test_Tier,
	needs:   string,
	summary: string,
}

TEST_SPECS := [?]Test_Spec {
	{"model", "odin test src/model", .Model, "none", "timeline math and project JSON in the model package"},
	{"timeline", "--timeline-test", .Software, "temp dir", "timeline edits and project save/load"},
	{"project", "--project-test", .Software, "video file", "project save/load against real media"},
	{"cap-project", "--cap-project-test", .Software, "Cap project dir", "read-only Cap project import"},
	{"cap-write", "--cap-write-test", .Software, "Cap project dir", "Cap project writer round trip"},
	{"export", "--export-test", .Software, "video file, encoder", "FFmpeg timeline export with progress"},
	{"thumbs", "--thumbs-test", .Software, "video file", "filmstrip generation"},
	{"encode", "--encode-test", .Software, "encoder", "raw BGRA pipe encode"},
	{"mic", "--mic-test", .Hardware, "microphone", "mic capture to WAV"},
	{"mux", "--mux-test", .Software, "video file", "AAC mux"},
	{"record", "--record-test", .Hardware, "display or window", "capture session to MP4"},
	{"smoke", "--smoke", .Hardware, "window, GPU", "native window created and rendered"},
	{"shot", "--shot", .Hardware, "GPU, optional video", "offscreen render and scrub drag snapshot"},
	{"decode", "--decode-test", .Hardware, "video file, DXVA", "scrub decoder frames and cache"},
	{"decode-compare", "--decode-compare", .Hardware, "video file, DXVA", "MF frames against the FFmpeg fallback"},
	{"scrub", "--scrub-benchmark", .Hardware, "video file, DXVA", "scrub drag latency"},
	{"player", "--player-test", .Hardware, "window, GPU, audio", "preview playback pacing"},
	{"player-seek", "--player-seek-test", .Hardware, "window, GPU, audio", "paused seek accuracy"},
	{"av-sync", "--av-sync-test", .Hardware, "window, GPU, audio", "audio master clock through a source cut"},
	{"rate", "--rate-test", .Hardware, "window, GPU, audio", "speed preset playback rate"},
	{"audio", "--audio-test", .Hardware, "audio device", "preview audio ring buffer"},
	{"system-audio", "--system-audio-test", .Hardware, "loopback device", "WASAPI loopback capture"},
	{"scale", "--scale-test", .Software, "none", "window resize scaling"},
	{"list-sources", "--list-sources", .Software, "desktop", "enumerate capture sources"},
	{"list-audio-devices", "--list-audio-devices", .Hardware, "audio device", "enumerate audio devices"},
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
	if test_result.detail_len > 0 {
		if test_result.detail_len + 1 < len(test_result.detail) {
			test_result.detail[test_result.detail_len] = ';'
			test_result.detail_len += 1
		}
	}
	remaining := len(test_result.detail) - test_result.detail_len
	text := fmt.bprintf(test_result.detail[test_result.detail_len:], format, ..args)
	test_result.detail_len += len(text)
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

test_list :: proc() {
	fmt.println("name             tier  needs                 summary")
	for spec in TEST_SPECS {
		fmt.printf("%-16s %d     %-21s %s\n", spec.name, int(spec.tier), spec.needs, spec.summary)
	}
	fmt.println()
	fmt.println("tier 0: odin test src/model (no binary, no hardware)")
	fmt.println("tier 1: no window, GPU raster, or audio device; safe to run one after another")
	fmt.println("tier 2: window, hardware decode, or audio device; run one at a time")
	fmt.println("every converted test prints one JSON result line; exit code is 1 when a test fails")
}

test_list_json :: proc() {
	builder: strings.Builder
	strings.builder_init(&builder, context.temp_allocator)
	defer strings.builder_destroy(&builder)

	strings.write_byte(&builder, '[')
	for spec, index in TEST_SPECS {
		if index > 0 {
			strings.write_byte(&builder, ',')
		}
		strings.write_string(&builder, "{\"name\":")
		json_escape(&builder, spec.name)
		fmt.sbprintf(&builder, ",\"tier\":%d,\"needs\":", int(spec.tier))
		json_escape(&builder, spec.needs)
		strings.write_string(&builder, ",\"summary\":")
		json_escape(&builder, spec.summary)
		strings.write_byte(&builder, '}')
	}
	strings.write_byte(&builder, ']')

	fmt.println(strings.to_string(builder))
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
