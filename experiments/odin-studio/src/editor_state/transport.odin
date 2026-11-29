package editor_state

import "core:time"

PENDING_AUDIO_TIMEOUT :: 0.5

Transport :: struct {
	playing:             bool,
	pending_audio_start: bool,
	play_anchor_output:  f64,
	play_started:        time.Time,
	last_audio_restart:  time.Time,
}

transport_start :: proc(
	transport: ^Transport,
	output: f64,
	now: time.Time,
	audio_pending: bool,
) {
	transport.playing = true
	transport.pending_audio_start = audio_pending
	transport.play_anchor_output = output
	transport.play_started = now
	transport.last_audio_restart = {}
}

transport_resume :: proc(transport: ^Transport, output: f64, now: time.Time) {
	transport.play_anchor_output = output
	transport.play_started = now
}

transport_stop :: proc(transport: ^Transport) {
	transport.playing = false
	transport.pending_audio_start = false
}

transport_audio_began :: proc(transport: ^Transport) {
	transport.pending_audio_start = false
}

transport_elapsed :: proc(transport: ^Transport, now: time.Time) -> f64 {
	return time.duration_seconds(time.diff(transport.play_started, now))
}

transport_since_restart :: proc(transport: ^Transport, now: time.Time) -> f64 {
	return time.duration_seconds(time.diff(transport.last_audio_restart, now))
}

transport_mark_restart :: proc(transport: ^Transport, now: time.Time) {
	transport.last_audio_restart = now
}

transport_pending_overdue :: proc(
	transport: ^Transport,
	now: time.Time,
	timeout: f64,
) -> bool {
	return transport.pending_audio_start && transport_elapsed(transport, now) > timeout
}
