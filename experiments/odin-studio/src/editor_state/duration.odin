package editor_state

Duration_Decision :: struct {
	adopt:    bool,
	error:    bool,
	duration: f64,
}

duration_decision :: proc(duration: f64, video_error: bool) -> Duration_Decision {
	if duration > 0 {
		return {adopt = true, duration = duration}
	}
	if video_error {
		return {error = true}
	}
	return {}
}
