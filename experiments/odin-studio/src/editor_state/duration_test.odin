package editor_state

import "core:testing"

@(test)
test_duration_decision_ignores_an_idle_editor :: proc(t: ^testing.T) {
	decision := duration_decision({
		waiting = false,
		has_video = true,
		duration = 4,
	})
	testing.expect(t, !decision.adopt, "an idle editor does not adopt")
	testing.expect(t, !decision.clear_waiting, "an idle editor keeps its latch clear")
	testing.expect(t, !decision.error, "an idle editor does not report an error")
}

@(test)
test_duration_decision_waits_without_a_video :: proc(t: ^testing.T) {
	decision := duration_decision({
		waiting = true,
		has_video = false,
		duration = 4,
	})
	testing.expect(t, !decision.adopt, "a missing video does not adopt")
	testing.expect(t, !decision.clear_waiting, "a missing video keeps waiting")
	testing.expect(t, !decision.error, "a missing video is not an error")
}

@(test)
test_duration_decision_adopts_a_positive_duration :: proc(t: ^testing.T) {
	decision := duration_decision({
		waiting = true,
		has_video = true,
		duration = 4.5,
	})
	testing.expect(t, decision.adopt, "a positive duration is adopted")
	testing.expect(t, decision.clear_waiting, "adoption clears the wait")
	testing.expect(t, !decision.error, "adoption is not an error")
	testing.expect(t, decision.duration == 4.5, "the decision carries the duration")
}

@(test)
test_duration_decision_reports_a_video_error :: proc(t: ^testing.T) {
	decision := duration_decision({
		waiting = true,
		has_video = true,
		video_error = true,
		duration = 0,
	})
	testing.expect(t, !decision.adopt, "an errored video does not adopt")
	testing.expect(t, decision.clear_waiting, "an errored video stops waiting")
	testing.expect(t, decision.error, "an errored video reports the error")
}

@(test)
test_duration_decision_keeps_waiting_without_a_duration :: proc(t: ^testing.T) {
	decision := duration_decision({
		waiting = true,
		has_video = true,
		duration = 0,
	})
	testing.expect(t, !decision.adopt, "a zero duration does not adopt")
	testing.expect(t, !decision.clear_waiting, "a zero duration keeps waiting")
	testing.expect(t, !decision.error, "a zero duration without an error is not fatal")

	decision = duration_decision({
		waiting = true,
		has_video = true,
		duration = -1,
	})
	testing.expect(t, !decision.adopt, "a negative duration does not adopt")
	testing.expect(t, !decision.clear_waiting, "a negative duration keeps waiting")
}
