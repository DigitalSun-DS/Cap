package audio_align

SUITE_PATH :: "src/recorder/audio_align"

AUDIO_SAMPLE_RATE :: 48000
SYSTEM_AUDIO_CHANNELS :: 2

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

audio_start_ms :: proc(first_offset_ns: i64, pre_roll_ns: i64) -> f64 {
	if first_offset_ns == 0 {
		return 0
	}
	return f64(first_offset_ns - pre_roll_ns) / 1e6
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
