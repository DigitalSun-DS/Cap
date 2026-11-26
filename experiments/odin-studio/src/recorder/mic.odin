package recorder

import "core:fmt"
import "core:sync"

import ma "vendor:miniaudio"

AUDIO_SAMPLE_RATE :: 48000
AUDIO_CHANNELS :: 1
AUDIO_MAX_SECONDS :: 10 * 60
AUDIO_MAX_SAMPLES :: AUDIO_SAMPLE_RATE * AUDIO_CHANNELS * AUDIO_MAX_SECONDS

Mic :: struct {
	device:   ma.device,
	buffer:   []i16,
	captured: u64,
	started:  bool,
	warned:   bool,
}

mic_callback :: proc "c" (device: ^ma.device, _output, input: rawptr, frame_count: u32) {
	m := cast(^Mic)device.pUserData
	if m == nil || input == nil || frame_count == 0 {
		return
	}

	written := sync.atomic_load(&m.captured)
	capacity := u64(len(m.buffer))
	if written >= capacity {
		return
	}

	n := min(u64(frame_count), capacity - written)
	src := cast([^]i16)input
	copy(m.buffer[int(written):int(written + n)], src[:int(n)])
	sync.atomic_store(&m.captured, written + n)
}

mic_start :: proc(m: ^Mic) -> string {
	m.buffer = make([]i16, AUDIO_MAX_SAMPLES)
	m.captured = 0

	config := ma.device_config_init(ma.device_type.capture)
	config.sampleRate = AUDIO_SAMPLE_RATE
	config.capture.format = .s16
	config.capture.channels = AUDIO_CHANNELS
	config.capture.pDeviceID = nil
	config.dataCallback = mic_callback
	config.pUserData = rawptr(m)

	result := ma.device_init(nil, &config, &m.device)
	if result != .SUCCESS {
		delete(m.buffer)
		m.buffer = nil
		return fmt.tprintf("microphone: %v", result)
	}

	result = ma.device_start(&m.device)
	if result != .SUCCESS {
		ma.device_uninit(&m.device)
		delete(m.buffer)
		m.buffer = nil
		return fmt.tprintf("microphone start: %v", result)
	}

	m.started = true
	return ""
}

mic_samples :: proc(m: ^Mic) -> []i16 {
	if m.buffer == nil {
		return nil
	}
	written := int(sync.atomic_load(&m.captured))
	return m.buffer[:written]
}

mic_stop :: proc(m: ^Mic) {
	if m.started {
		_ = ma.device_stop(&m.device)
		ma.device_uninit(&m.device)
		m.started = false
	}
}

mic_free :: proc(m: ^Mic) {
	mic_stop(m)
	if m.buffer != nil {
		delete(m.buffer)
		m.buffer = nil
	}
}
