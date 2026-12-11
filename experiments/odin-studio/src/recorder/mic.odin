package recorder

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:time"

import "base:runtime"

import ma "vendor:miniaudio"

import "audio_align"
import "wav"

AUDIO_SAMPLE_RATE :: audio_align.AUDIO_SAMPLE_RATE
AUDIO_CHANNELS :: 1

diag_audio_path :: proc(name: string) -> string {
	base := os.get_env("TEMP")
	if base == "" {
		base = os.get_env("TMP")
	}
	defer delete(base)
	if base == "" {
		return strings.clone(name)
	}
	return fmt.aprintf("%s/%s", base, name)
}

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
	writer:          wav.Stream_Writer,
	writer_path:     string,
	first_offset_ns: i64,
	origin:          time.Tick,
	started:         bool,
	warned:          bool,
	write_failed:    b32,
	read_failed:     b32,
}

mic_callback :: proc "c" (device: ^ma.device, _output, input: rawptr, frame_count: u32) {
	context = runtime.default_context()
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

	if sync.atomic_load(&m.write_failed) != b32(0) {
		return
	}
	src := cast([^]i16)input
	if !wav.stream_write(&m.writer, src[:int(frame_count)]) {
		sync.atomic_store(&m.write_failed, b32(1))
	}
}

mic_close_writer :: proc(m: ^Mic) {
	_ = wav.stream_close(&m.writer)
	if m.writer_path != "" {
		delete(m.writer_path)
		m.writer_path = ""
	}
}

mic_start :: proc(m: ^Mic, device_name: string = "", origin: time.Tick = {}, path: string = "") -> string {
	m.first_offset_ns = 0
	m.origin = origin
	sync.atomic_store(&m.write_failed, b32(0))
	sync.atomic_store(&m.read_failed, b32(0))
	_ = wav.stream_close(&m.writer)
	if m.writer_path != "" {
		delete(m.writer_path)
		m.writer_path = ""
	}
	effective_path := path
	if effective_path == "" {
		effective_path = diag_audio_path(".cap-diag-mic.wav")
		defer delete(effective_path)
	}
	m.writer_path = strings.clone(effective_path)
	writer, writer_err := wav.stream_open(m.writer_path, AUDIO_CHANNELS, AUDIO_SAMPLE_RATE)
	if writer_err != nil {
		delete(m.writer_path)
		m.writer_path = ""
		return fmt.tprintf("microphone audio: %v", writer_err)
	}
	m.writer = writer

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
		mic_close_writer(m)
		return fmt.tprintf("microphone: %v", result)
	}

	result = ma.device_start(&m.device)
	if result != .SUCCESS {
		ma.device_uninit(&m.device)
		mic_close_writer(m)
		return fmt.tprintf("microphone start: %v", result)
	}

	m.started = true
	return ""
}

mic_samples :: proc(m: ^Mic) -> []i16 {
	if m.writer_path == "" {
		return nil
	}
	samples, ok := wav.read_i16_file(m.writer_path)
	if !ok {
		sync.atomic_store(&m.read_failed, b32(1))
		return nil
	}
	return samples
}

mic_source_error :: proc(m: ^Mic) -> string {
	if sync.atomic_load(&m.write_failed) != b32(0) {
		return "microphone audio write failed"
	}
	if sync.atomic_load(&m.read_failed) != b32(0) {
		return "microphone audio readback failed"
	}
	return ""
}

mic_stop :: proc(m: ^Mic) {
	if m.started {
		_ = ma.device_stop(&m.device)
		ma.device_uninit(&m.device)
		m.started = false
	}
	_ = wav.stream_close(&m.writer)
}

mic_free :: proc(m: ^Mic) {
	mic_stop(m)
	if m.writer_path != "" {
		delete(m.writer_path)
		m.writer_path = ""
	}
}
