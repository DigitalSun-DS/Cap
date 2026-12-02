package editor_state

Duration_Input :: struct {
	waiting:     bool,
	has_video:   bool,
	video_error: bool,
	duration:    f64,
}

Duration_Decision :: struct {
	adopt:         bool,
	clear_waiting: bool,
	error:         bool,
	duration:      f64,
}

duration_decision :: proc(input: Duration_Input) -> Duration_Decision {
	if !input.waiting || !input.has_video {
		return {}
	}
	if input.duration > 0 {
		return {adopt = true, clear_waiting = true, duration = input.duration}
	}
	if input.video_error {
		return {clear_waiting = true, error = true}
	}
	return {}
}
