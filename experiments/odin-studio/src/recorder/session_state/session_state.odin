package session_state

SUITE_PATH :: "src/recorder/session_state"

MIC_LIMIT_NOTE :: "microphone stopped at the 10-minute buffer limit"
SYSTEM_LIMIT_NOTE :: "system audio stopped at the 10-minute buffer limit"

Start_Input :: struct {
	fps:        int,
	max_height: int,
	active:     bool,
}

Start_Plan :: struct {
	ok:         bool,
	err:        string,
	fps:        int,
	max_height: int,
}

start_plan :: proc(input: Start_Input) -> Start_Plan {
	if input.active {
		return {err = "already recording"}
	}
	return {
		ok = true,
		fps = clamp(input.fps, 1, 120),
		max_height = max(input.max_height, 0),
	}
}

output_size :: proc(src_w, src_h, max_height: int) -> (w: int, h: int) {
	if src_w < 2 || src_h < 2 {
		return 0, 0
	}
	if max_height <= 0 || src_h <= max_height {
		return src_w & ~int(1), src_h & ~int(1)
	}
	out_h := max_height & ~int(1)
	out_w := (src_w * out_h / src_h) & ~int(1)
	return max(out_w, 2), max(out_h, 2)
}

Stop_Input :: struct {
	fps:                    int,
	encoded_frames:         int,
	sample_rate:            int,
	mic_channels:           int,
	system_channels:        int,
	mic_samples:            int,
	system_samples:         int,
	mic_limit:              int,
	system_limit:           int,
	capture_error:          string,
	mic_aligned_samples:    int,
	system_aligned_samples: int,
}

Stop_Plan :: struct {
	max_samples:    int,
	channels:       u16,
	has_audio:      bool,
	use_system_mix: bool,
	note:           string,
}

stop_plan :: proc(input: Stop_Input) -> Stop_Plan {
	// The mix spans whichever aligned source is longer, rounded to the system
	// channel count; it is gated on the aligned length, not the captured count.
	use_system_mix := input.system_aligned_samples > 1
	mix_channels := max(input.system_channels, 1)
	sample_count := input.mic_aligned_samples
	channels := u16(max(input.mic_channels, 1))
	if use_system_mix {
		frames := max(input.mic_aligned_samples, input.system_aligned_samples / mix_channels)
		sample_count = frames * mix_channels
		channels = u16(mix_channels)
	}

	output_frames := u64(input.encoded_frames) * u64(input.sample_rate) / u64(max(input.fps, 1))
	max_samples := int(output_frames) * int(channels)

	note: string
	if input.capture_error != "" {
		note = input.capture_error
	}
	if input.mic_samples >= input.mic_limit {
		note = MIC_LIMIT_NOTE
	}
	if input.system_samples >= input.system_limit {
		note = SYSTEM_LIMIT_NOTE
	}

	return {
		max_samples = max_samples,
		channels = channels,
		has_audio = trimmed_samples(sample_count, max_samples) > 1,
		use_system_mix = use_system_mix,
		note = note,
	}
}

trimmed_samples :: proc(count, max_samples: int) -> int {
	if max_samples <= 0 {
		return count
	}
	return min(count, max_samples)
}

start_note :: proc(mic_err, system_err: string) -> string {
	if system_err != "" {
		return system_err
	}
	return mic_err
}
