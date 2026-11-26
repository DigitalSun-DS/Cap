package main

import "core:fmt"
import "core:math"
import "core:os"
import "core:sync"
import "core:time"
import ma "vendor:miniaudio"

SAMPLE_RATE :: 48000
CHANNELS :: 1
RECORD_SECONDS :: 3
TOTAL_FRAMES :: SAMPLE_RATE * RECORD_SECONDS
TOTAL_SAMPLES :: TOTAL_FRAMES * CHANNELS
WAV_PATH :: "tools/mic_probe/out/mic_probe.wav"

State :: struct {
	buffer:   []i16,
	captured: u64,
}

capture_callback :: proc "c" (device: ^ma.device, output, input: rawptr, frame_count: u32) {
	_ = output
	state := cast(^State)device.pUserData
	if state == nil || input == nil || frame_count == 0 {
		return
	}

	written := sync.atomic_load(&state.captured)
	capacity := u64(len(state.buffer))
	if written >= capacity {
		return
	}

	n := min(u64(frame_count), capacity - written)
	src := cast([^]i16)input
	copy(state.buffer[int(written):int(written + n)], src[:int(n)])
	sync.atomic_store(&state.captured, written + n)
}

device_name :: proc(info: ^ma.device_info) -> string {
	return string(cstring(&info.name[0]))
}

put_tag :: proc(buf: []u8, offset: int, tag: string) {
	for i in 0 ..< 4 {
		buf[offset + i] = tag[i]
	}
}

put_u16 :: proc(buf: []u8, offset: int, value: u16) {
	buf[offset] = u8(value & 0xff)
	buf[offset + 1] = u8(value >> 8)
}

put_u32 :: proc(buf: []u8, offset: int, value: u32) {
	buf[offset] = u8(value & 0xff)
	buf[offset + 1] = u8((value >> 8) & 0xff)
	buf[offset + 2] = u8((value >> 16) & 0xff)
	buf[offset + 3] = u8((value >> 24) & 0xff)
}

write_wav :: proc(path: string, samples: []i16) -> os.Error {
	_ = os.make_directory("tools")
	_ = os.make_directory("tools/mic_probe")
	_ = os.make_directory("tools/mic_probe/out")

	data_size := len(samples) * 2
	buf := make([]u8, 44 + data_size)
	defer delete(buf)

	put_tag(buf, 0, "RIFF")
	put_u32(buf, 4, u32(36 + data_size))
	put_tag(buf, 8, "WAVE")
	put_tag(buf, 12, "fmt ")
	put_u32(buf, 16, 16)
	put_u16(buf, 20, 1)
	put_u16(buf, 22, CHANNELS)
	put_u32(buf, 24, SAMPLE_RATE)
	put_u32(buf, 28, SAMPLE_RATE * CHANNELS * 2)
	put_u16(buf, 32, CHANNELS * 2)
	put_u16(buf, 34, 16)
	put_tag(buf, 36, "data")
	put_u32(buf, 40, u32(data_size))

	for sample, i in samples {
		v := u16(sample)
		offset := 44 + i * 2
		buf[offset] = u8(v & 0xff)
		buf[offset + 1] = u8(v >> 8)
	}

	return os.write_entire_file_or_err(path, buf)
}

run :: proc() -> int {
	ma_ctx: ma.context_type
	res := ma.context_init(nil, 0, nil, &ma_ctx)
	if res != .SUCCESS {
		fmt.eprintf("ma_context_init failed: %v (%d)\n", res, int(res))
		return 1
	}
	defer ma.context_uninit(&ma_ctx)

	playback_infos: [^]ma.device_info
	playback_count: u32
	capture_infos: [^]ma.device_info
	capture_count: u32
	res = ma.context_get_devices(
		&ma_ctx,
		&playback_infos,
		&playback_count,
		&capture_infos,
		&capture_count,
	)
	if res != .SUCCESS {
		fmt.eprintf("ma_context_get_devices failed: %v (%d)\n", res, int(res))
		return 1
	}

	fmt.printf("playback devices: %d\n", playback_count)
	for i in 0 ..< int(playback_count) {
		info := &playback_infos[i]
		marker := ""
		if info.isDefault {
			marker = " [default]"
		}
		fmt.printf("  [%d] %s%s\n", i, device_name(info), marker)
	}

	fmt.printf("capture devices: %d\n", capture_count)
	default_capture_name := ""
	for i in 0 ..< int(capture_count) {
		info := &capture_infos[i]
		marker := ""
		if info.isDefault {
			marker = " [default]"
			default_capture_name = device_name(info)
		}
		fmt.printf("  [%d] %s%s\n", i, device_name(info), marker)
	}
	if capture_count == 0 {
		fmt.eprintln("no capture devices found")
		return 1
	}
	if default_capture_name == "" {
		default_capture_name = "system default (not flagged by enumeration)"
	}
	fmt.printf("selected capture device: %s\n", default_capture_name)

	state: State
	state.buffer = make([]i16, TOTAL_SAMPLES)
	defer delete(state.buffer)

	config := ma.device_config_init(ma.device_type.capture)
	config.sampleRate = SAMPLE_RATE
	config.capture.format = .s16
	config.capture.channels = CHANNELS
	config.capture.pDeviceID = nil
	config.dataCallback = capture_callback
	config.pUserData = rawptr(&state)

	device: ma.device
	res = ma.device_init(&ma_ctx, &config, &device)
	if res != .SUCCESS {
		fmt.eprintf("ma_device_init failed: %v (%d)\n", res, int(res))
		return 1
	}
	defer ma.device_uninit(&device)

	fmt.printf(
		"device: %s (rate=%d Hz channels=%d format=%v)\n",
		string(cstring(&device.capture.name[0])),
		device.sampleRate,
		device.capture.channels,
		device.capture.capture_format,
	)

	res = ma.device_start(&device)
	if res != .SUCCESS {
		fmt.eprintf("ma_device_start failed: %v (%d)\n", res, int(res))
		return 1
	}

	start := time.now()
	for sync.atomic_load(&state.captured) < u64(TOTAL_SAMPLES) {
		if time.since(start) > 10 * time.Second {
			fmt.eprintln("timed out waiting for capture data")
			break
		}
		time.sleep(4 * time.Millisecond)
	}

	if stop_res := ma.device_stop(&device); stop_res != .SUCCESS {
		fmt.eprintf("ma_device_stop failed: %v (%d)\n", stop_res, int(stop_res))
	}

	captured := int(sync.atomic_load(&state.captured))
	if captured == 0 {
		fmt.eprintln("no samples captured (microphone access denied, muted, or unavailable)")
		return 1
	}

	peak: i32
	sum_squares: f64
	for i in 0 ..< captured {
		v := i32(state.buffer[i])
		if v < 0 {
			v = -v
		}
		if v > peak {
			peak = v
		}
		sum_squares += f64(state.buffer[i]) * f64(state.buffer[i])
	}
	rms := math.sqrt(sum_squares / f64(captured))

	fmt.printf("captured: %d samples (%.3f s)\n", captured, f64(captured) / f64(SAMPLE_RATE))
	if peak > 0 {
		fmt.printf(
			"peak: %d / 32768 (%.2f dBFS)\n",
			peak,
			20 * math.log10(f64(peak) / 32768.0),
		)
	} else {
		fmt.println("peak: 0 / 32768 (-inf dBFS)")
	}
	fmt.printf("rms: %.1f / 32768 (%.2f dBFS)\n", rms, 20 * math.log10(rms / 32768.0))

	err := write_wav(WAV_PATH, state.buffer[:captured])
	if err != nil {
		fmt.eprintf("failed to write %s: %v\n", WAV_PATH, err)
		return 1
	}
	fmt.printf("wrote %s (%d bytes, %d data bytes)\n", WAV_PATH, 44 + captured * 2, captured * 2)
	return 0
}

main :: proc() {
	os.exit(run())
}
