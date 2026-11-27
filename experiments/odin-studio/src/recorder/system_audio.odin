package recorder

import "core:fmt"
import "core:sync"
import "core:time"

import ma "vendor:miniaudio"

SYSTEM_AUDIO_CHANNELS :: 2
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

mix_mic_system :: proc(
	mic: []i16,
	system_audio: []i16,
	mic_start: int = 0,
	system_start: int = 0,
) -> []i16 {
	mic_frames := len(mic)
	system_frames := len(system_audio) / SYSTEM_AUDIO_CHANNELS
	frames := max(mic_frames, system_frames)
	if frames == 0 {
		return nil
	}
	mixed := make([]i16, frames * SYSTEM_AUDIO_CHANNELS)
	for frame in 0 ..< frames {
		mic_present := frame >= mic_start && frame < mic_frames
		system_present := frame >= system_start && frame < system_frames
		mic_sample := i32(0)
		if mic_present {
			mic_sample = i32(mic[frame])
		}
		left := i32(0)
		right := i32(0)
		if system_present {
			left = i32(system_audio[frame * SYSTEM_AUDIO_CHANNELS + 0])
			right = i32(system_audio[frame * SYSTEM_AUDIO_CHANNELS + 1])
		}
		if mic_present && system_present {
			mixed[frame * SYSTEM_AUDIO_CHANNELS + 0] = i16((mic_sample + left) / 2)
			mixed[frame * SYSTEM_AUDIO_CHANNELS + 1] = i16((mic_sample + right) / 2)
		} else if mic_present {
			mixed[frame * SYSTEM_AUDIO_CHANNELS + 0] = i16(mic_sample)
			mixed[frame * SYSTEM_AUDIO_CHANNELS + 1] = i16(mic_sample)
		} else if system_present {
			mixed[frame * SYSTEM_AUDIO_CHANNELS + 0] = i16(left)
			mixed[frame * SYSTEM_AUDIO_CHANNELS + 1] = i16(right)
		}
	}
	return mixed
}

audio_lead_frames :: proc(first_offset_ns: i64, pre_roll_ns: i64) -> int {
	if first_offset_ns == 0 {
		return 0
	}
	return int(
		f64(first_offset_ns - pre_roll_ns) * f64(AUDIO_SAMPLE_RATE) / 1e9,
	)
}

audio_align :: proc(samples: []i16, lead_frames: int, channels: int) -> (aligned: []i16, allocated: bool) {
	if lead_frames > 0 {
		lead := lead_frames * channels
		aligned = make([]i16, lead + len(samples))
		copy(aligned[lead:], samples)
		return aligned, true
	}
	if lead_frames < 0 {
		drop := min(-lead_frames * channels, len(samples))
		return samples[drop:], false
	}
	return samples, false
}

audio_start_ms :: proc(first_offset_ns: ^i64, pre_roll: time.Duration) -> f64 {
	offset := sync.atomic_load(first_offset_ns)
	if offset == 0 {
		return 0
	}
	return f64(offset - time.duration_nanoseconds(pre_roll)) / 1e6
}

system_audio_test :: proc(device_name: string = "") {
	sa: System_Audio
	if err := system_audio_start(&sa, device_name); err != "" {
		fmt.eprintln("system-audio-test:", err)
		return
	}
	defer system_audio_free(&sa)
	time.sleep(1200 * time.Millisecond)
	samples := system_audio_samples(&sa)
	nonzero := 0
	for sample in samples {
		if sample != 0 {
			nonzero += 1
		}
	}
	fmt.println(
		"system-audio-test ok samples",
		len(samples),
		"nonzero",
		nonzero,
		"keepalive",
		sa.keepalive_started,
	)
}
