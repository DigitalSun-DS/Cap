package recorder

import "core:fmt"
import "core:strings"
import "core:sync"
import "core:time"

import "base:runtime"

import ma "vendor:miniaudio"

import "audio_align"
import "wav"

SYSTEM_AUDIO_CHANNELS :: audio_align.SYSTEM_AUDIO_CHANNELS

System_Audio :: struct {
	device:            ma.device,
	keepalive:         ma.device,
	writer:            wav.Stream_Writer,
	writer_path:       string,
	first_offset_ns:   i64,
	origin:            time.Tick,
	started:           bool,
	keepalive_started: bool,
	write_failed:      b32,
	read_failed:       b32,
}

system_audio_callback :: proc "c" (device: ^ma.device, _, input: rawptr, frame_count: u32) {
	context = runtime.default_context()
	sa := cast(^System_Audio)device.pUserData
	if sa == nil || input == nil || frame_count == 0 {
		return
	}
	if sync.atomic_load(&sa.first_offset_ns) == 0 && sa.origin != (time.Tick{}) {
		offset := time.duration_nanoseconds(time.tick_since(sa.origin))
		if offset > 0 {
			sync.atomic_store(&sa.first_offset_ns, offset)
		}
	}
	if sync.atomic_load(&sa.write_failed) != b32(0) {
		return
	}
	src := cast([^]i16)input
	count := int(frame_count) * SYSTEM_AUDIO_CHANNELS
	if !wav.stream_write(&sa.writer, src[:count]) {
		sync.atomic_store(&sa.write_failed, b32(1))
	}
}

system_audio_close_writer :: proc(sa: ^System_Audio) {
	_ = wav.stream_close(&sa.writer)
	if sa.writer_path != "" {
		delete(sa.writer_path)
		sa.writer_path = ""
	}
}

silence_callback :: proc "c" (_: ^ma.device, output, _: rawptr, frame_count: u32) {
	if output == nil || frame_count == 0 {
		return
	}
	dst := cast([^]i16)output
	count := int(frame_count) * SYSTEM_AUDIO_CHANNELS
	for index in 0 ..< count {
		dst[index] = 0
	}
}

system_audio_start :: proc(sa: ^System_Audio, device_name: string = "", origin: time.Tick = {}, path: string = "") -> string {
	sa.first_offset_ns = 0
	sa.origin = origin
	sync.atomic_store(&sa.write_failed, b32(0))
	sync.atomic_store(&sa.read_failed, b32(0))
	_ = wav.stream_close(&sa.writer)
	if sa.writer_path != "" {
		delete(sa.writer_path)
		sa.writer_path = ""
	}
	effective_path := path
	if effective_path == "" {
		effective_path = diag_audio_path(".cap-diag-system.wav")
		defer delete(effective_path)
	}
	sa.writer_path = strings.clone(effective_path)
	writer, writer_err := wav.stream_open(sa.writer_path, SYSTEM_AUDIO_CHANNELS, AUDIO_SAMPLE_RATE)
	if writer_err != nil {
		delete(sa.writer_path)
		sa.writer_path = ""
		return fmt.tprintf("system audio: %v", writer_err)
	}
	sa.writer = writer

	device_id: ma.device_id
	config := ma.device_config_init(ma.device_type.loopback)
	config.sampleRate = AUDIO_SAMPLE_RATE
	config.capture.format = .s16
	config.capture.channels = SYSTEM_AUDIO_CHANNELS
	config.capture.pDeviceID = nil
	if id, found := resolve_device(device_name, true); found {
		device_id = id
		config.capture.pDeviceID = &device_id
	}
	config.capture.shareMode = .shared
	config.wasapi.noAutoConvertSRC = false
	config.wasapi.noDefaultQualitySRC = false
	config.wasapi.noAutoStreamRouting = false
	config.dataCallback = system_audio_callback
	config.pUserData = rawptr(sa)

	result := ma.device_init(shared_audio_context(), &config, &sa.device)
	if result != .SUCCESS {
		system_audio_close_writer(sa)
		return fmt.tprintf("system audio: %v", result)
	}
	if sa.device.sampleRate != AUDIO_SAMPLE_RATE ||
	   sa.device.capture.channels != SYSTEM_AUDIO_CHANNELS ||
	   sa.device.capture.capture_format != .s16 {
		ma.device_uninit(&sa.device)
		system_audio_close_writer(sa)
		return "system audio: the default output is not 48 kHz stereo s16"
	}

	keepalive := ma.device_config_init(ma.device_type.playback)
	keepalive.sampleRate = AUDIO_SAMPLE_RATE
	keepalive.playback.format = .s16
	keepalive.playback.channels = SYSTEM_AUDIO_CHANNELS
	keepalive.dataCallback = silence_callback
	keepalive.pUserData = rawptr(sa)
	keepalive_context := shared_audio_context()
	if keepalive_context == nil {
		keepalive_context = ma.device_get_context(&sa.device)
	}
	if ka_result := ma.device_init(keepalive_context, &keepalive, &sa.keepalive); ka_result == .SUCCESS {
		if ma.device_start(&sa.keepalive) == .SUCCESS {
			sa.keepalive_started = true
		} else {
			ma.device_uninit(&sa.keepalive)
		}
	}

	if start_result := ma.device_start(&sa.device); start_result != .SUCCESS {
		if sa.keepalive_started {
			ma.device_stop(&sa.keepalive)
			ma.device_uninit(&sa.keepalive)
			sa.keepalive_started = false
		}
		ma.device_uninit(&sa.device)
		system_audio_close_writer(sa)
		return fmt.tprintf("system audio start: %v", start_result)
	}
	sa.started = true
	return ""
}

system_audio_samples :: proc(sa: ^System_Audio) -> []i16 {
	if sa.writer_path == "" {
		return nil
	}
	samples, ok := wav.read_i16_file(sa.writer_path)
	if !ok {
		sync.atomic_store(&sa.read_failed, b32(1))
		return nil
	}
	return samples
}

system_audio_source_error :: proc(sa: ^System_Audio) -> string {
	if sync.atomic_load(&sa.write_failed) != b32(0) {
		return "system audio write failed"
	}
	if sync.atomic_load(&sa.read_failed) != b32(0) {
		return "system audio readback failed"
	}
	return ""
}

system_audio_stop :: proc(sa: ^System_Audio) {
	if sa.keepalive_started {
		_ = ma.device_stop(&sa.keepalive)
		ma.device_uninit(&sa.keepalive)
		sa.keepalive_started = false
	}
	if sa.started {
		_ = ma.device_stop(&sa.device)
		ma.device_uninit(&sa.device)
		sa.started = false
	}
	_ = wav.stream_close(&sa.writer)
}

system_audio_free :: proc(sa: ^System_Audio) {
	system_audio_stop(sa)
	if sa.writer_path != "" {
		delete(sa.writer_path)
		sa.writer_path = ""
	}
}

system_audio_test :: proc(device_name: string = "") -> (ok: bool, samples: int, nonzero: int, keepalive: bool) {
	sa: System_Audio
	if err := system_audio_start(&sa, device_name); err != "" {
		return false, 0, 0, false
	}
	defer system_audio_free(&sa)
	time.sleep(1200 * time.Millisecond)
	system_audio_stop(&sa)
	captured := system_audio_samples(&sa)
	defer delete(captured)
	for sample in captured {
		if sample != 0 {
			nonzero += 1
		}
	}
	return true, len(captured), nonzero, sa.keepalive_started
}
