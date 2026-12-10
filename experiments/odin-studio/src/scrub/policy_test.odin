package scrub

import "core:testing"

expect_equal :: proc(t: ^testing.T, actual, expected: int, label: string) {
	testing.expectf(t, actual == expected, "%s: got %d, want %d", label, actual, expected)
}

sample_session_state :: proc() -> Session_State {
	return Session_State {
		active         = true,
		killed         = false,
		hardware       = false,
		path           = "a.mp4",
		source         = 0,
		rate           = 30,
		out_w          = 1280,
		frame          = 0,
		next_frame     = 10,
		catchup_frames = 24,
	}
}

@(test)
test_closer_frame_prefers_distance_then_the_earlier_frame :: proc(t: ^testing.T) {
	testing.expect(t, closer_frame(8, 4, 7), "a nearer frame wins")
	testing.expect(t, !closer_frame(4, 8, 7), "a farther frame loses")
	testing.expect(t, closer_frame(4, 8, 6), "an equidistant frame prefers the earlier one")
	testing.expect(t, !closer_frame(8, 4, 6), "the later equidistant frame loses")
	testing.expect(t, closer_frame(9, -1, 0), "the first candidate is always accepted")
}

@(test)
test_session_serves_lifecycle :: proc(t: ^testing.T) {
	state := sample_session_state()
	state.active = false
	testing.expect(t, !session_serves(state, "a.mp4", 0, 30, 1280, 10), "an inactive session cannot serve")
	state = sample_session_state()
	state.killed = true
	testing.expect(t, !session_serves(state, "a.mp4", 0, 30, 1280, 10), "a killed session cannot serve")
	testing.expect(t, session_serves(sample_session_state(), "a.mp4", 0, 30, 1280, 10), "an active session serves its frame")
}

@(test)
test_session_serves_mismatch :: proc(t: ^testing.T) {
	state := sample_session_state()
	testing.expect(t, !session_serves(state, "b.mp4", 0, 30, 1280, 10), "a path mismatch cannot serve")
	testing.expect(t, !session_serves(state, "a.mp4", 1, 30, 1280, 10), "a source mismatch cannot serve")
	testing.expect(t, !session_serves(state, "a.mp4", 0, 60, 1280, 10), "a rate mismatch cannot serve")
	testing.expect(t, !session_serves(state, "a.mp4", 0, 30, 640, 10), "a width mismatch cannot serve")
	testing.expect(t, session_serves(state, "a.mp4", 0, 30, 1280, 10), "an exact match serves")
}

@(test)
test_session_serves_hardware :: proc(t: ^testing.T) {
	state := sample_session_state()
	state.hardware = true
	testing.expect(t, session_serves(state, "a.mp4", 0, 30, 1280, 0), "hardware serves before next_frame")
	testing.expect(t, session_serves(state, "a.mp4", 0, 30, 1280, 10000), "hardware serves past catch-up")
}

@(test)
test_session_serves_ffmpeg_catchup :: proc(t: ^testing.T) {
	state := sample_session_state()
	testing.expect(t, session_serves(state, "a.mp4", 0, 30, 1280, 10), "the next frame is inside")
	testing.expect(t, session_serves(state, "a.mp4", 0, 30, 1280, 34), "the catch-up edge is inside")
	testing.expect(t, !session_serves(state, "a.mp4", 0, 30, 1280, 9), "a frame before next_frame is outside")
	testing.expect(t, !session_serves(state, "a.mp4", 0, 30, 1280, 35), "a frame past catch-up is outside")
}

@(test)
test_cache_victim_lru :: proc(t: ^testing.T) {
	used := []u64{5, 2, 9}
	pinned := []bool{false, false, false}
	expect_equal(t, cache_victim(used, pinned), 1, "the least recently used entry is evicted")
	used = []u64{5, 2, 9}
	pinned = []bool{false, true, false}
	expect_equal(t, cache_victim(used, pinned), 0, "a pinned newest entry is skipped")
}

@(test)
test_cache_victim_all_pinned :: proc(t: ^testing.T) {
	used := []u64{5, 2, 9}
	pinned := []bool{true, true, true}
	expect_equal(t, cache_victim(used, pinned), -1, "nothing is evicted when all entries are pinned")
	expect_equal(t, cache_victim(nil, nil), -1, "an empty cache has no victim")
}

@(test)
test_cache_victim_short_slice :: proc(t: ^testing.T) {
	used := []u64{1, 2, 3}
	pinned := []bool{true, false}
	expect_equal(t, cache_victim(used, pinned), 1, "the shorter length bounds the scan")
}

@(test)
test_idle_forward_stays_inside_the_gop :: proc(t: ^testing.T) {
	expect_equal(t, idle_forward_frames(100, 120, true, false, false, 8, 64), 8, "prefetch limit binds")
	expect_equal(t, idle_forward_frames(115, 120, true, false, false, 8, 64), 5, "the GOP end binds")
	expect_equal(t, idle_forward_frames(100, 120, true, false, false, 8, 3), 3, "the budget binds")
}

@(test)
test_idle_forward_seeds_an_unknown_gop_end :: proc(t: ^testing.T) {
	expect_equal(t, idle_forward_frames(100, 0, false, false, false, 8, 64), 8, "an unknown end reads the prefetch limit")
	expect_equal(t, idle_forward_frames(100, 0, false, false, false, 8, 3), 3, "the budget caps an unknown end")
	expect_equal(t, idle_forward_frames(100, 0, false, false, false, 8, 0), 0, "no budget allows none")
	expect_equal(t, idle_forward_frames(100, 0, false, true, false, 8, 64), 0, "a backward drag allows none")
	expect_equal(t, idle_forward_frames(100, 0, false, false, true, 8, 64), 0, "a newer request allows none")
}

@(test)
test_idle_forward_refuses_a_seek_or_a_new_request :: proc(t: ^testing.T) {
	expect_equal(t, idle_forward_frames(100, 120, true, true, false, 8, 64), 0, "a backward drag does not prefetch")
	expect_equal(t, idle_forward_frames(100, 120, true, false, true, 8, 64), 0, "a newer request cancels")
	expect_equal(t, idle_forward_frames(120, 120, true, false, false, 8, 64), 0, "the span end stops it")
	expect_equal(t, idle_forward_frames(100, 120, true, false, false, 0, 64), 0, "no prefetch without a limit")
}

@(test)
test_lookback_budget_caps_by_free_prefetch :: proc(t: ^testing.T) {
	expect_equal(t, lookback_budget(8, 8), 8, "the window capacity binds")
	expect_equal(t, lookback_budget(3, 8), 3, "free frames cap the configured budget")
	expect_equal(t, lookback_budget(64, 8), 8, "the configured budget still binds")
	expect_equal(t, lookback_budget(0, 8), 0, "no capacity disables lookback")
	expect_equal(t, lookback_budget(-1, 8), 0, "an invalid capacity report disables lookback")
	expect_equal(t, lookback_budget(8, 0), 0, "a zero budget stays zero")
}

@(test)
test_lookback_ready_threshold :: proc(t: ^testing.T) {
	testing.expect(t, lookback_ready(0, 0), "a zero threshold is always ready")
	testing.expect(t, !lookback_ready(0, 1), "the first opportunity is not ready")
	testing.expect(t, lookback_ready(1, 1), "the second opportunity is ready")
	testing.expect(t, !lookback_ready(2, 3), "a longer threshold waits")
	testing.expect(t, lookback_ready(3, 3), "the threshold is inclusive")
}

@(test)
test_idle_backward_fills_the_previous_gop :: proc(t: ^testing.T) {
	expect_equal(t, idle_backward_frames(130, 100, 120, true, true, 16, false, 8, 64), 8, "prefetch limit binds")
	expect_equal(t, idle_backward_frames(130, 100, 120, true, true, 16, false, 8, 3), 3, "the budget binds")
	expect_equal(t, idle_backward_frames(125, 115, 120, true, true, 16, false, 8, 64), 5, "the previous GOP length binds")
	expect_equal(t, idle_backward_frames(120, 100, 120, true, true, 0, false, 8, 64), 8, "the boundary itself is in range")
}

@(test)
test_idle_backward_needs_a_near_miss :: proc(t: ^testing.T) {
	expect_equal(t, idle_backward_frames(200, 100, 120, true, true, 16, false, 8, 64), 0, "the miss is beyond the trigger")
	expect_equal(t, idle_backward_frames(119, 100, 120, true, true, 16, false, 8, 64), 0, "a request below the boundary is not a backward lookback")
	expect_equal(t, idle_backward_frames(130, 100, 120, true, true, 16, true, 8, 64), 0, "a superseded request allows none")
	expect_equal(t, idle_backward_frames(130, 100, 120, false, true, 16, false, 8, 64), 0, "no previous span allows none")
	expect_equal(t, idle_backward_frames(130, 100, 120, true, true, 16, false, 0, 64), 0, "no prefetch without a limit")
	expect_equal(t, idle_backward_frames(130, 100, 120, true, true, 16, false, 8, 0), 0, "no budget allows none")
	expect_equal(t, idle_backward_frames(130, 120, 120, true, true, 16, false, 8, 64), 0, "an empty span allows none")
}

@(test)
test_idle_backward_seeds_an_unknown_gop_end :: proc(t: ^testing.T) {
	expect_equal(t, idle_backward_frames(130, 100, 0, true, false, 16, false, 8, 64), 8, "an unknown end reads the prefetch limit")
	expect_equal(t, idle_backward_frames(130, 100, 0, true, false, 16, false, 8, 3), 3, "the budget caps an unknown end")
	expect_equal(t, idle_backward_frames(130, 0, 0, false, false, 16, false, 8, 64), 0, "an unknown start still allows none")
	expect_equal(t, idle_backward_frames(130, 100, 0, true, false, 16, true, 8, 64), 0, "a superseded request allows none")
}
