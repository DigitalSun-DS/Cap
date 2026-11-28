package main

import "core:fmt"
import "core:strings"
import "core:time"

import win32 "core:sys/windows"

import "harness"
import "recorder"
import "settings"

record_stall_ms: int

run_encode_test :: proc() {
	path := harness.test_path("encode-test.mp4")
	defer delete(path)
	width, height, fps := 640, 360, 30
	enc, err := recorder.encoder_start(path, width, height, width, height, fps)
	if err != "" {
		fmt.eprintln(err)
		return
	}

	frame := make([]u8, width * height * 4)
	defer delete(frame)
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
			fmt.eprintln("encode-test: write failed")
			recorder.encoder_abort(&enc)
			return
		}
	}

	ok, finish_err := recorder.encoder_finish(&enc)
	if ok {
		fmt.println("encode-test ok:", path)
	} else {
		fmt.eprintln("encode-test failed:", finish_err)
	}
}

run_mic_test :: proc() {
	m: recorder.Mic
	if err := recorder.mic_start(&m, settings.app_settings.mic_device); err != "" {
		fmt.eprintln("mic-test:", err)
		return
	}
	time.sleep(3 * time.Second)
	recorder.mic_stop(&m)
	samples := recorder.mic_samples(&m)
	wav_path := harness.test_path("mic-test.wav")
	defer delete(wav_path)
	werr := recorder.write_wav(wav_path, samples)
	fmt.printf("mic-test: %d samples, wav=%v\n", len(samples), werr)
	recorder.mic_free(&m)
}

run_mux_test :: proc() {
	video := harness.test_path("encode-test.mp4")
	defer delete(video)
	audio := harness.test_path("mic-test.wav")
	defer delete(audio)
	output := harness.test_path("mux-test.mp4")
	defer delete(output)
	ok, err := recorder.mux_audio(video, audio, output)
	fmt.println("mux-test", ok, err)
}

run_record_test :: proc(start: recorder.Start_Options, seconds: int) {
	started_path, err := recorder.session_start(start)
	if err != "" {
		fmt.eprintln("record-test:", err)
		return
	}
	time.sleep(time.Duration(seconds) * time.Second)
	path, stop_err := recorder.session_stop()
	fmt.println("record-test started:", started_path)
	fmt.println("record-test encoder:", recorder.session_encoder_name())
	w, h := recorder.session_size()
	fmt.println("record-test size:", w, h)
	stats := recorder.session_stats()
	fmt.println(
		"record-test frames captured",
		stats.captured_frames,
		"encoded",
		stats.encoded_frames,
		"drops",
		stats.queue_drops,
		"micStartMs",
		stats.mic_start_ms,
		"systemStartMs",
		stats.system_start_ms,
	)
	note := recorder.session_note()
	if note != "" {
		fmt.println("record-test note:", note)
	}
	if stop_err != "" {
		fmt.eprintln("record-test stop:", stop_err)
		return
	}
	fmt.println("record-test output:", path)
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
