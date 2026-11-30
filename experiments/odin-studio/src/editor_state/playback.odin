package editor_state

AUDIO_DRAIN_END_MARGIN :: 0.25
AUDIO_END_MARGIN :: 0.05
WALL_END_MARGIN :: 0.004
AUDIO_RESTART_STARVED :: 0.15
AUDIO_RESTART_BACKOFF :: 1.0
AUDIO_DRAIN_BUFFERED :: 0.01
AUDIO_RESTART_BUFFERED :: 0.01

Playhead_Action :: enum u8 {
	Hold,
	Advance,
	Stop_Audio,
	Follow_Audio,
	Follow_Wall,
}

Playhead_Input :: struct {
	audio_active:   bool,
	audio_position: f64,
	audio_eof:      bool,
	audio_buffered: f64,
	audio_starved:  f64,
	since_restart:  f64,
	pending_start:  bool,
	clip_start:     f64,
	clip_end:       f64,
	play_anchor:    f64,
	elapsed:        f64,
	duration:       f64,
}

Playhead_Step :: struct {
	action:        Playhead_Action,
	playhead:      f64,
	restart_audio: bool,
}

playhead_step :: proc(input: Playhead_Input) -> Playhead_Step {
	if input.audio_active && input.audio_position > 0 {
		drained := input.audio_eof && input.audio_buffered <= AUDIO_DRAIN_BUFFERED
		if drained && input.audio_position >= input.clip_end - AUDIO_DRAIN_END_MARGIN {
			return {action = .Advance}
		}
		if drained {
			return {action = .Stop_Audio}
		}
		if input.audio_position >= input.clip_end - AUDIO_END_MARGIN {
			return {action = .Advance}
		}
		if input.pending_start {
			return {action = .Hold}
		}
		return {
			action = .Follow_Audio,
			playhead = clamp(input.audio_position, input.clip_start, input.clip_end),
			restart_audio = input.audio_starved > AUDIO_RESTART_STARVED &&
				input.audio_buffered < AUDIO_RESTART_BUFFERED &&
				input.since_restart > AUDIO_RESTART_BACKOFF,
		}
	}
	if input.pending_start {
		return {action = .Hold}
	}
	output := input.play_anchor + input.elapsed
	if output >= input.clip_end - WALL_END_MARGIN {
		return {action = .Advance}
	}
	return {action = .Follow_Wall, playhead = clamp(output, 0, input.duration)}
}

playhead_sample :: proc(
	playing: bool,
	audio_active: bool,
	audio_position, lower, anchor, elapsed, duration: f64,
) -> (playhead: f64, ok: bool) {
	if audio_active && audio_position > 0 {
		return clamp(audio_position, lower, duration), true
	}
	if playing {
		return clamp(anchor + elapsed, 0, duration), true
	}
	return 0, false
}
