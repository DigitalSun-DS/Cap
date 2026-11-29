package playback_engine

Audio_Start :: struct {
	pts_tolerance: f64,
	min_elapsed:   f64,
	max_wait:      f64,
	prebuffer:     f64,
}

AUDIO_START :: Audio_Start{0.15, 0.05, 0.5, 0.25}

audio_start_due :: proc(
	presented_valid: bool,
	presented_pts, target, buffered, elapsed: f64,
	eof: bool,
	config: Audio_Start,
) -> bool {
	ready := presented_valid &&
		abs(presented_pts - target) < config.pts_tolerance &&
		(buffered >= config.prebuffer || eof)
	return (ready && elapsed > config.min_elapsed) || elapsed > config.max_wait
}
