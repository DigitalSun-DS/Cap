package recorder

import "core:fmt"
import "core:sync"
import "core:time"

import ma "vendor:miniaudio"

import "audio_align"

AUDIO_SAMPLE_RATE :: audio_align.AUDIO_SAMPLE_RATE
AUDIO_CHANNELS :: 1
AUDIO_MAX_SECONDS :: 10 * 60
AUDIO_MAX_SAMPLES :: AUDIO_SAMPLE_RATE * AUDIO_CHANNELS * AUDIO_MAX_SECONDS

Audio_Context_Provider :: proc() -> ^ma.context_type
Device_Lookup :: proc(playback: bool, name: string) -> (id: ma.device_id, found: bool)

// Installed by the main package so recorder shares one miniaudio context without an import cycle.
audio_context_provider: Audio_Context_Provider
device_lookup:          Device_Lookup

set_audio_hooks :: proc(provider: Audio_Context_Provider, lookup: Device_Lookup) {
	audio_context_provider = provider
	device_lookup = lookup
}

shared_audio_context :: proc() -> ^ma.context_type {
	if audio_context_provider == nil {
		return nil
	}
	return audio_context_provider()
}

resolve_device :: proc(name: string, playback: bool) -> (id: ma.device_id, found: bool) {
	if name == "" || device_lookup == nil {
		return {}, false
	}
	return device_lookup(playback, name)
}

Mic :: struct {
	device:          ma.device,
	buffer:          []i16,
	captured:        u64,
	first_offset_ns: i64,
	origin:          time.Tick,
	started:         bool,
	warned:          bool,
}

mic_callback :: proc "c" (device: ^ma.device, _output, input: rawptr, frame_count: u32) {
	m := cast(^Mic)device.pUserData
	if m == nil || input == nil || frame_count == 0 {
		return
	}

	if sync.atomic_load(&m.first_offset_ns) == 0 && m.origin != (time.Tick{}) {
		offset := time.duration_nanoseconds(time.tick_since(m.origin))
		if offset > 0 {
			sync.atomic_store(&m.first_offset_ns, offset)
		}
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

mic_start :: proc(m: ^Mic, device_name: string = "", origin: time.Tick = {}) -> string {
	m.buffer = make([]i16, AUDIO_MAX_SAMPLES)
	m.captured = 0
	m.first_offset_ns = 0
	m.origin = origin

	device_id: ma.device_id
	config := ma.device_config_init(ma.device_type.capture)
	config.sampleRate = AUDIO_SAMPLE_RATE
	config.capture.format = .s16
	config.capture.channels = AUDIO_CHANNELS
	config.capture.pDeviceID = nil
	if id, found := resolve_device(device_name, false); found {
		device_id = id
		config.capture.pDeviceID = &device_id
	}
	config.dataCallback = mic_callback
	config.pUserData = rawptr(m)

	result := ma.device_init(shared_audio_context(), &config, &m.device)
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
