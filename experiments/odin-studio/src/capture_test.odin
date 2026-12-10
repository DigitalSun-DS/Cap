package main

import "core:fmt"
import "core:math"
import "core:os"
import "core:strings"
import "core:time"

import win32 "core:sys/windows"

import "child"
import "ffmpeg"
import "harness"
import "options"
import "recorder"
import "recorder/wav"
import "settings"

import "cursor"

record_stall_ms: int

stat_size :: proc(path: string) -> f64 {
	if info, err := os.stat(path, context.temp_allocator); err == nil {
		return f64(info.size)
	}
	return 0
}

probe_keyframes :: proc(path: string) -> (total, keyframes: int, err: string) {
	tool := ffprobe_tool()
	args := []string{
		tool,
		"-hide_banner",
		"-loglevel", "error",
		"-select_streams", "v:0",
		"-count_frames",
		"-show_entries", "frame=key_frame",
		"-of", "csv=p=0",
		path,
	}
	captured, run_err := child.run_capture(args)
	defer delete(captured.stdout)
	defer delete(captured.stderr)
	if run_err != "" {
		tool_err := fmt.aprintf("ffprobe (%s) could not start: %s", tool, run_err)
		delete(run_err)
		return 0, 0, tool_err
	}
	if !captured.state.exited || captured.state.exit_code != 0 {
		return 0, 0, fmt.aprintf(
			"ffprobe (%s) failed with code %d: %s",
			tool,
			captured.state.exit_code,
			string(captured.stderr),
		)
	}
	for line in strings.split(string(captured.stdout), "\n", context.temp_allocator) {
		value := strings.trim_space(line)
		if value == "" {
			continue
		}
		total += 1
		if value == "1" {
			keyframes += 1
		}
	}
	return total, keyframes, ""
}

ffprobe_tool :: proc() -> string {
	if configured := os.get_env("CAP_FFPROBE"); configured != "" {
		defer delete(configured)
		return strings.clone(configured)
	}
	bundled := "C:/development/projects/cap/target/ffmpeg/bin/ffprobe.exe"
	if os.exists(bundled) {
		return bundled
	}
	opts := options.from_env()
	defer options.destroy(&opts)
	ffmpeg.configure(opts.ffmpeg, opts.ffprobe, opts.encoder)
	return ffmpeg.ffprobe_path()
}

run_encode_test :: proc() {
	harness.test_begin("encode", .Hardware)
	if !recorder.capture_encoder_available() {
		harness.test_skip(recorder.CAPTURE_ENCODER_ERROR)
		harness.test_end()
		return
	}
	path := harness.test_path("encode-test.mp4")
	defer delete(path)
	defer os.remove(path)
	width, height, fps := 640, 360, 30
	enc, err := recorder.encoder_start(path, width, height, width, height, fps)
	if !harness.test_require(err == "", "encoder start: %s", err) {
		harness.test_end()
		return
	}

	frame := make([]u8, width * height * 4)
	defer delete(frame)
	written := 0
	for f in 0 ..< 90 {
		for y in 0 ..< height {
			for x in 0 ..< width {
				i := (y * width + x) * 4
				frame[i + 0] = u8((x + f * 3) % 256)
				frame[i + 1] = u8(y % 256)
				frame[i + 2] = u8((f * 2) % 256)
				frame[i + 3] = 255
			}
		}
		if !recorder.encoder_write(&enc, frame) {
			harness.test_metric("frames", f64(written))
			harness.test_metric("bytes", 0)
			_ = harness.test_fail("encoder write failed at frame %d", written)
			recorder.encoder_abort(&enc)
			harness.test_end()
			return
		}
		written += 1
	}

	ok, finish_err := recorder.encoder_finish(&enc)
	bytes := stat_size(path)
	harness.test_metric("frames", f64(written))
	harness.test_metric("bytes", bytes)
	_ = harness.test_require(ok, "encoder finish: %s", finish_err)
	_ = harness.test_require(bytes > 0, "the output is empty")
	probed_frames, keyframes, probe_err := probe_keyframes(path)
	harness.test_metric("keyframes", f64(keyframes))
	if probe_err != "" {
		_ = harness.test_fail("ffprobe keyframes: %s", probe_err)
		delete(probe_err)
	} else {
		_ = harness.test_require(
			probed_frames >= 85,
			"probed %d frames, expected at least 85 of %d",
			probed_frames,
			written,
		)
		_ = harness.test_require(
			keyframes >= 6 && keyframes <= 7,
			"probed %d keyframes in %d frames, expected 6 or 7 at GOP %d",
			keyframes,
			probed_frames,
			max(1, fps / 2),
		)
	}
	harness.test_end()
}

run_mic_test :: proc() {
	harness.test_begin("mic", .Hardware)
	m: recorder.Mic
	if err := recorder.mic_start(&m, settings.app_settings.mic_device); err != "" {
		_ = harness.test_fail("mic start: %s", err)
		harness.test_end()
		return
	}
	time.sleep(3 * time.Second)
	recorder.mic_stop(&m)
	samples := recorder.mic_samples(&m)
	wav_path := harness.test_path("mic-test.wav")
	defer delete(wav_path)
	defer os.remove(wav_path)
	werr := wav.write_wav(wav_path, samples, recorder.AUDIO_CHANNELS, recorder.AUDIO_SAMPLE_RATE)
	harness.test_metric("samples", f64(len(samples)))
	harness.test_metric("wav_bytes", stat_size(wav_path))
	_ = harness.test_require(len(samples) > 0, "no samples were captured")
	_ = harness.test_require(werr == nil, "wav write: %v", werr)
	recorder.mic_free(&m)
	harness.test_end()
}

run_mux_test :: proc(video: string) {
	harness.test_begin("mux", .Software)
	if !harness.test_require(video != "", "pass --open <video>") {
		harness.test_end()
		return
	}
	audio := harness.test_path("mux-input.wav")
	defer delete(audio)
	defer os.remove(audio)
	samples := make([]i16, recorder.AUDIO_SAMPLE_RATE * 2)
	defer delete(samples)
	for frame in 0 ..< recorder.AUDIO_SAMPLE_RATE {
		value := i16(math.sin(2 * math.PI * 440 * f64(frame) / f64(recorder.AUDIO_SAMPLE_RATE)) * 0.25 * 32767)
		samples[frame * 2 + 0] = value
		samples[frame * 2 + 1] = value
	}
	if werr := wav.write_wav(audio, samples, 2, recorder.AUDIO_SAMPLE_RATE); !harness.test_require(werr == nil, "wav write: %v", werr) {
		harness.test_end()
		return
	}

	output := harness.test_path("mux-test.mp4")
	defer delete(output)
	defer os.remove(output)
	ok, err := recorder.mux_audio(video, audio, output)
	bytes := stat_size(output)
	harness.test_metric("bytes", bytes)
	_ = harness.test_require(ok, "mux: %s", err)
	_ = harness.test_require(bytes > 0, "the output is empty")
	harness.test_end()
}

run_record_test :: proc(start: recorder.Start_Options, seconds: int) {
	harness.test_begin("record", .Hardware)
	if !recorder.capture_encoder_available() {
		harness.test_skip(recorder.CAPTURE_ENCODER_ERROR)
		harness.test_end()
		return
	}
	_, err := recorder.session_start(start)
	if err != "" {
		_ = harness.test_fail("record start: %s", err)
		harness.test_end()
		return
	}
	time.sleep(time.Duration(seconds) * time.Second)
	final, stop_err := recorder.session_stop()
	defer delete(final)
	defer delete(stop_err)
	stats := recorder.session_stats()
	encoded := stats.encoded_frames
	expected := f64(seconds) * f64(start.fps)
	sidecar := cursor.sidecar_path(final)
	defer delete(sidecar)
	track, cursor_found, _ := cursor.read_file(sidecar)
	defer cursor.track_destroy(&track)
	harness.test_metric("captured", f64(stats.captured_frames))
	harness.test_metric("encoded", f64(encoded))
	harness.test_metric("drops", f64(stats.queue_drops))
	harness.test_metric("cursor_samples", f64(len(track.samples)))
	harness.test_metric("cursor_clicks", f64(len(track.clicks)))
	harness.test_metric("cursor_sidecar", cursor_found ? 1 : 0)
	harness.test_metric("fps", f64(start.fps))
	harness.test_metric("seconds", f64(seconds))
	_ = harness.test_require(stop_err == "", "record stop: %s", stop_err)
	_ = harness.test_require(stats.captured_frames > 0, "no frames were captured")
	_ = harness.test_require(abs(f64(encoded) - expected) <= 1, "encoded %d frames, expected %.0f", encoded, expected)
	harness.test_end()
}

run_record_missing_window :: proc(title: string) {
	harness.test_begin("record", .Hardware)
	_ = harness.test_fail("no window matched: %s", title)
	harness.test_end()
}

find_window :: proc(title: string) -> win32.HWND {
	windows := recorder.list_windows()
	defer recorder.free_windows(windows)
	needle := strings.to_lower(title)
	for window in windows {
		haystack := strings.to_lower(window.title)
		if strings.contains(haystack, needle) {
			return window.hwnd
		}
	}
	return nil
}
