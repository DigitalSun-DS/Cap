package editor_state

import "core:time"

import "../preview_policy"

SCRUB_RELEASE_LIMIT :: 250 * time.Millisecond
SCRUB_SETTLE_EPSILON :: 0.001
STEP_HOLD_IDLE :: 150 * time.Millisecond

Scrub_Session :: struct {
	scrubbing:          bool,
	drag_was_playing:   bool,
	scrub_shown:        bool,
	scrub_exact:        bool,
	scrub_exact_time:   f64,
	scrub_exact_source: int,
	scrub_release:      bool,
	scrub_release_at:   time.Time,
	scrub_release_time: f64,
	step_hold:          bool,
	step_hold_at:       time.Time,
}

Scrub_End :: struct {
	hold:   bool,
	resume: bool,
}

Scrub_Settle :: enum {
	Inactive,
	Wait,
	Show,
}

scrub_begin :: proc(session: ^Scrub_Session, playing: bool) -> bool {
	session.scrubbing = true
	session.drag_was_playing = playing
	session.scrub_exact = false
	session.scrub_release = false
	session.step_hold = false
	return playing
}

// A held step borrows the scrub session: the keys keep moving the target while
// the async decoder shows whatever it has, instead of blocking on a seek.
step_hold_active :: proc(session: Scrub_Session) -> bool {
	return session.step_hold
}

step_hold_request :: proc(session: ^Scrub_Session, now: time.Time) {
	session.step_hold = true
	session.step_hold_at = now
}

step_hold_idle :: proc(session: Scrub_Session, now: time.Time, exact: bool) -> bool {
	return session.step_hold && exact && time.diff(session.step_hold_at, now) > STEP_HOLD_IDLE
}

scrub_target :: proc(at, duration: f64) -> f64 {
	return clamp(at, 0, max(duration, 0))
}

scrub_accepts_frame :: proc(session: Scrub_Session, source: int, at, fps: f64) -> bool {
	if !session.scrub_exact || session.scrub_exact_source != source {
		return false
	}
	return preview_policy.frame_index(at, fps) == preview_policy.frame_index(session.scrub_exact_time, fps)
}

scrub_mark_exact :: proc(session: ^Scrub_Session, source: int, at: f64) {
	session.scrub_exact = true
	session.scrub_exact_source = source
	session.scrub_exact_time = at
}

scrub_reset_exact :: proc(session: ^Scrub_Session) {
	session.scrub_exact = false
}

scrub_show :: proc(session: ^Scrub_Session) {
	session.scrub_shown = true
}

scrub_hide :: proc(session: ^Scrub_Session) {
	session.scrub_shown = false
	session.scrub_exact = false
	session.scrub_release = false
	session.step_hold = false
}

scrub_end :: proc(session: ^Scrub_Session, now: time.Time, source_time: f64) -> Scrub_End {
	if !session.scrubbing {
		return {}
	}
	session.scrubbing = false
	end := Scrub_End {
		hold   = session.scrub_shown && !session.drag_was_playing,
		resume = session.drag_was_playing,
	}
	if end.hold {
		session.scrub_release = true
		session.scrub_release_at = now
		session.scrub_release_time = source_time
	}
	session.drag_was_playing = false
	return end
}

scrub_settle :: proc(
	session: ^Scrub_Session,
	now: time.Time,
	playing, presented_valid: bool,
	presented_time, frame_seconds: f64,
	errored: bool,
) -> Scrub_Settle {
	if !session.scrub_release {
		return .Inactive
	}
	if playing {
		session.scrub_release = false
		return .Show
	}
	frame := frame_seconds > 0 ? frame_seconds : 1 / 30
	// The presented frame must contain the release time. The epsilon only
	// absorbs timeline-to-source rounding at a frame boundary; it never lets
	// the next frame settle a release that belongs to this one.
	arrived := presented_valid &&
		presented_time <= session.scrub_release_time + SCRUB_SETTLE_EPSILON &&
		session.scrub_release_time < presented_time + frame
	late := time.diff(session.scrub_release_at, now) > SCRUB_RELEASE_LIMIT
	if arrived || errored || late {
		session.scrub_release = false
		return .Show
	}
	return .Wait
}
