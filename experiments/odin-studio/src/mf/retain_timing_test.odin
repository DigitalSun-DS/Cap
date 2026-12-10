package mf

import "core:testing"

@(test)
test_timing_ensure_requires_a_device_and_reuses_a_ready_state :: proc(t: ^testing.T) {
	timing := Retain_Timing{}
	testing.expect(t, !timing_ensure(&timing), "no device means no timing queries")
	testing.expect(t, !timing.ready, "a failed ensure is not ready")

	timing.ready = true
	testing.expect(t, timing_ensure(&timing), "a ready timing is reused")
}
