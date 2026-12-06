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

Playback_Frame :: struct {
	pts:      f64,
	duration: f64,
	valid:    bool,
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
	presented: Playback_Frame,
	config: Playback_Config,
	durations: []f64 = nil,
) -> Playback_Selection {
	result := Playback_Selection{chosen = -1}
	if playing {
		if len(pts) == 0 {
			return result
		}
		frame := max(frame_seconds, config.min_frame_seconds)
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
		if result.chosen < 0 && !presented.valid && result.dropped < len(pts) {
			result.chosen = 0
		}
		return result
	}
	if presented.valid && frame_contains(presented.pts, presented.duration, clock) {
		// The presented frame already shows the clock. Keep the prefetched
		// frames: they are the next frame steps, and the presentation must not
		// advance one frame per update.
		return result
	}
	if len(pts) == 0 {
		return result
	}
	best := f64(1e30)
	for index in result.dropped ..< len(pts) {
		if durations != nil && index < len(durations) &&
		   frame_contains(pts[index], durations[index], clock) {
			result.chosen = index - result.dropped
			return result
		}
		distance := abs(pts[index] - clock)
		if distance < best {
			best = distance
			result.chosen = index - result.dropped
		}
	}
	return result
}

frame_contains :: proc(pts, duration, at: f64) -> bool {
	return duration > 0 && at >= pts && at < pts + duration
}

playback_is_late :: proc(clock, newest, frame_seconds: f64, config: Playback_Config) -> bool {
	return clock > newest + max(config.late_seconds, frame_seconds)
}

playback_is_rewind :: proc(clock, presented: f64, config: Playback_Config) -> bool {
	return clock < presented - config.rewind_seconds
}
