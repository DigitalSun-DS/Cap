package testargs

import "core:testing"

@(test)
test_defaults_are_usable :: proc(t: ^testing.T) {
	args := defaults()
	testing.expect(t, args.player_seconds > 0, "the player run has a positive length")
	testing.expect(t, args.av_sync_seconds > 0, "the A/V run has a positive length")
	testing.expect(t, args.bench_steps > 0 && args.bench_step_frames > 0, "the scrub bench has steps")
	testing.expect(t, args.record_fps > 0, "the recorder has a frame rate")
	testing.expect(t, args.gate_count == 0, "no gates are set by default")
}

@(test)
test_add_gate_keeps_order_and_stops_at_the_cap :: proc(t: ^testing.T) {
	args := defaults()
	add_gate(&args, "a=1")
	add_gate(&args, "b>=2")
	testing.expect(t, args.gate_count == 2, "both gates are recorded")
	testing.expect(t, gates(&args)[0] == "a=1", "the first gate keeps its order")
	testing.expect(t, gates(&args)[1] == "b>=2", "the second gate keeps its order")

	for _ in 0 ..< MAX_GATES {
		add_gate(&args, "c=3")
	}
	testing.expect(t, args.gate_count == MAX_GATES, "the gate list stops at the cap")
}
