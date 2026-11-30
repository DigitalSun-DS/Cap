package editor_state

import "core:testing"
import "core:time"

import "../model"

transport_time :: proc(seconds: f64) -> time.Time {
	return time.time_add(time.Time{}, time.Duration(seconds * f64(time.Second)))
}

@(test)
test_transport_start_sets_state_and_anchor :: proc(t: ^testing.T) {
	transport: Transport
	now := transport_time(10)
	transport_start(&transport, 4.5, now, true)

	testing.expect(t, transport.playing, "play starts the transport")
	testing.expect(t, transport.pending_audio_start, "a pending audio start is carried")
	testing.expect(t, transport.play_anchor_output == 4.5, "the anchor is the output position")
	testing.expect(t, transport.last_audio_restart == (time.Time{}), "a start clears the restart mark")
	testing.expect(t, abs(transport_elapsed(&transport, now)) < 1e-9, "no time has elapsed yet")
}

@(test)
test_transport_start_without_audio_pending :: proc(t: ^testing.T) {
	transport: Transport
	transport_start(&transport, 0, transport_time(1), false)
	testing.expect(t, transport.playing, "the transport plays")
	testing.expect(t, !transport.pending_audio_start, "no audio start is pending")
}

@(test)
test_transport_elapsed_advances_from_the_anchor :: proc(t: ^testing.T) {
	transport: Transport
	start := transport_time(100)
	transport_start(&transport, 2, start, false)

	testing.expect(t, abs(transport_elapsed(&transport, transport_time(100.25)) - 0.25) < 1e-9, "a quarter second elapses")
	testing.expect(t, abs(transport_elapsed(&transport, transport_time(103)) - 3) < 1e-9, "seconds elapse")
}

@(test)
test_transport_resume_moves_the_anchor_only :: proc(t: ^testing.T) {
	transport: Transport
	transport_start(&transport, 1, transport_time(10), true)
	transport_resume(&transport, 6, transport_time(20))

	testing.expect(t, transport.playing, "a resume keeps playing")
	testing.expect(t, transport.pending_audio_start, "a resume keeps a pending start")
	testing.expect(t, transport.play_anchor_output == 6, "the anchor moves to the boundary")
	testing.expect(t, abs(transport_elapsed(&transport, transport_time(20.5)) - 0.5) < 1e-9, "elapsed restarts at the anchor")
}

@(test)
test_transport_stop_clears_play_and_pending :: proc(t: ^testing.T) {
	transport: Transport
	transport_start(&transport, 3, transport_time(1), true)
	transport_stop(&transport)

	testing.expect(t, !transport.playing, "stop ends playback")
	testing.expect(t, !transport.pending_audio_start, "stop clears a pending start")
	testing.expect(t, transport.play_anchor_output == 3, "stop keeps the anchor")
}

@(test)
test_transport_audio_began_clears_pending_only :: proc(t: ^testing.T) {
	transport: Transport
	transport_start(&transport, 0, transport_time(1), true)
	transport_audio_began(&transport)

	testing.expect(t, transport.playing, "audio starting keeps playback")
	testing.expect(t, !transport.pending_audio_start, "audio starting clears the pending flag")
}

@(test)
test_pending_audio_due_follows_the_start_policy :: proc(t: ^testing.T) {
	transport: Transport
	transport_start(&transport, 0, transport_time(5), true)

	input := Audio_Start_Input {
		presented_valid = true,
		presented_pts   = 4.0,
		target          = 4.0,
		buffered        = model.AUDIO_START.prebuffer,
		elapsed         = 0.1,
	}
	testing.expect(t, pending_audio_due(&transport, input), "a presented frame with a prebuffer starts")

	input.presented_valid = false
	input.elapsed = 0.1
	testing.expect(t, !pending_audio_due(&transport, input), "no presented frame waits")

	input.elapsed = model.AUDIO_START.max_wait + 0.01
	testing.expect(t, pending_audio_due(&transport, input), "the max wait starts without a frame")

	transport_audio_began(&transport)
	testing.expect(t, !pending_audio_due(&transport, input), "no pending start means no due start")
}

@(test)
test_pending_audio_due_ignores_an_unrelated_transport :: proc(t: ^testing.T) {
	testing.expect(t, !pending_audio_due(nil, Audio_Start_Input{}), "a nil transport never starts audio")
}

@(test)
test_transport_restart_mark_controls_the_backoff :: proc(t: ^testing.T) {
	transport: Transport
	start := transport_time(5)
	transport_start(&transport, 0, start, false)
	testing.expect(t, transport_since_restart(&transport, start) > AUDIO_RESTART_BACKOFF, "an unset mark counts as long ago")

	transport_mark_restart(&transport, transport_time(6))
	testing.expect(t, transport_since_restart(&transport, transport_time(6.5)) < AUDIO_RESTART_BACKOFF, "the backoff applies after a restart")
	testing.expect(t, transport_since_restart(&transport, transport_time(7.5)) > AUDIO_RESTART_BACKOFF, "the backoff expires")
}
