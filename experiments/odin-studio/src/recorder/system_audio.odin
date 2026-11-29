package recorder

import "core:fmt"
import "core:sync"
import "core:time"

import ma "vendor:miniaudio"

import "audio_align"

SYSTEM_AUDIO_CHANNELS :: audio_align.SYSTEM_AUDIO_CHANNELS
SYSTEM_AUDIO_MAX_SAMPLES :: AUDIO_SAMPLE_RATE * SYSTEM_AUDIO_CHANNELS * AUDIO_MAX_SECONDS

System_Audio :: struct {
	device:            ma.device,
	keepalive:         ma.device,
	buffer:            []i16,
	captured:          u64,
	first_offset_ns:   i64,
	origin:            time.Tick,
	started:           bool,
	keepalive_started: bool,
}

system_audio_callback :: proc "c" (device: ^ma.device, _, input: rawptr, frame_count: u32) {
	sa := cast(^System_Audio)device.pUserData
	if sa == nil || input == nil || frame_count == 0 || sa.buffer == nil {
		return
	}
	if sync.atomic_load(&sa.first_offset_ns) == 0 && sa.origin != (time.Tick{}) {
		offset := time.duration_nanoseconds(time.tick_since(sa.origin))
		if offset > 0 {
			sync.atomic_store(&sa.first_offset_ns, offset)
		}
	}
	written := sync.atomic_load(&sa.captured)
	capacity := u64(len(sa.buffer))
	if written >= capacity {
		return
	}
	requested := u64(frame_count) * SYSTEM_AUDIO_CHANNELS
	n := min(requested, capacity - written)
	src := cast([^]i16)input
	copy(sa.buffer[int(written):int(written + n)], src[:int(n)])
	sync.atomic_store(&sa.captured, written + n)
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

system_audio_start :: proc(sa: ^System_Audio, device_name: string = "", origin: time.Tick = {}) -> string {
	sa.buffer = make([]i16, SYSTEM_AUDIO_MAX_SAMPLES)
	sa.captured = 0
	sa.first_offset_ns = 0
	sa.origin = origin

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
		delete(sa.buffer)
		sa.buffer = nil
		return fmt.tprintf("system audio: %v", result)
	}
	if sa.device.sampleRate != AUDIO_SAMPLE_RATE ||
	   sa.device.capture.channels != SYSTEM_AUDIO_CHANNELS ||
	   sa.device.capture.capture_format != .s16 {
		ma.device_uninit(&sa.device)
		delete(sa.buffer)
		sa.buffer = nil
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
		delete(sa.buffer)
		sa.buffer = nil
		return fmt.tprintf("system audio start: %v", start_result)
	}
	sa.started = true
	return ""
}

system_audio_samples :: proc(sa: ^System_Audio) -> []i16 {
	if sa.buffer == nil {
		return nil
	}
	written := int(sync.atomic_load(&sa.captured))
	return sa.buffer[:written]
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
}

system_audio_free :: proc(sa: ^System_Audio) {
	system_audio_stop(sa)
	if sa.buffer != nil {
		delete(sa.buffer)
		sa.buffer = nil
	}
}

system_audio_test :: proc(device_name: string = "") -> (ok: bool, samples: int, nonzero: int, keepalive: bool) {
	sa: System_Audio
	if err := system_audio_start(&sa, device_name); err != "" {
		return false, 0, 0, false
	}
	defer system_audio_free(&sa)
	time.sleep(1200 * time.Millisecond)
	captured := system_audio_samples(&sa)
	for sample in captured {
		if sample != 0 {
			nonzero += 1
		}
	}
	return true, len(captured), nonzero, sa.keepalive_started
}
