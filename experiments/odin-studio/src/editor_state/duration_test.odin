package editor_state

import "core:testing"

@(test)
test_duration_decision_adopts_a_positive_duration :: proc(t: ^testing.T) {
	decision := duration_decision(4.5, false)
	testing.expect(t, decision.adopt, "a positive duration is adopted")
	testing.expect(t, !decision.error, "adoption is not an error")
	testing.expect(t, decision.duration == 4.5, "the decision carries the duration")
}

@(test)
test_duration_decision_reports_a_video_error :: proc(t: ^testing.T) {
	decision := duration_decision(0, true)
	testing.expect(t, !decision.adopt, "an errored video does not adopt")
	testing.expect(t, decision.error, "an errored video reports the error")
	testing.expect(t, decision.duration == 0, "an errored video carries no duration")
}

@(test)
test_duration_decision_keeps_waiting_without_a_duration :: proc(t: ^testing.T) {
	for duration in ([]f64{0, -1}) {
		decision := duration_decision(duration, false)
		testing.expect(t, !decision.adopt, "a non-positive duration does not adopt")
		testing.expect(t, !decision.error, "a non-positive duration without an error is not fatal")
	}
}
