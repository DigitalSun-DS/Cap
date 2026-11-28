package model

Playback_Config :: struct {
	lead_seconds:      f64,
	stale_frames:      f64,
	min_frame_seconds: f64,
	snap_seconds:      f64,
	correction:        f64,
	late_seconds:      f64,
	rewind_seconds:    f64,
	start_backoff:     f64,
}

DEFAULT_PLAYBACK_CONFIG :: Playback_Config {
	lead_seconds      = 0.012,
	stale_frames      = 2.5,
	min_frame_seconds = 1.0 / 120.0,
	snap_seconds      = 0.150,
	correction        = 0.08,
	late_seconds      = 0.250,
	rewind_seconds    = 0.500,
	start_backoff     = 0.050,
}

Playback_Clock :: struct {
	pts:   f64,
	valid: bool,
}

Playback_Selection :: struct {
	chosen:  int,
	dropped: int,
}

playback_clock_step :: proc(
	clock: ^Playback_Clock,
	delta_seconds: f64,
	target: f64,
	speed: f64,
	config: Playback_Config,
) {
	if !clock.valid {
		clock.pts = target
		clock.valid = true
		return
	}
	clock.pts += delta_seconds * speed
	error := target - clock.pts
	if abs(error) > config.snap_seconds {
		clock.pts = target
	} else {
		clock.pts += error * config.correction
	}
}

playback_select :: proc(
	pts: []f64,
	clock: f64,
	playing: bool,
	frame_seconds: f64,
	presented_valid: bool,
	config: Playback_Config,
) -> Playback_Selection {
	result := Playback_Selection{chosen = -1}
	if len(pts) == 0 {
		return result
	}
	frame := max(frame_seconds, config.min_frame_seconds)
	if playing {
		stale := clock - frame * config.stale_frames
		for result.dropped < len(pts) && pts[result.dropped] < stale {
			result.dropped += 1
		}
		limit := clock + config.lead_seconds
		for index in result.dropped ..< len(pts) {
			if pts[index] <= limit {
				result.chosen = index - result.dropped
			}
		}
		if result.chosen < 0 && !presented_valid && result.dropped < len(pts) {
			result.chosen = 0
		}
	} else {
		best := f64(1e30)
		for index in result.dropped ..< len(pts) {
			distance := abs(pts[index] - clock)
			if distance < best {
				best = distance
				result.chosen = index - result.dropped
			}
		}
	}
	return result
}

playback_is_late :: proc(clock, newest, frame_seconds: f64, config: Playback_Config) -> bool {
	return clock > newest + max(config.late_seconds, frame_seconds)
}

playback_is_rewind :: proc(clock, presented: f64, config: Playback_Config) -> bool {
	return clock < presented - config.rewind_seconds
}
