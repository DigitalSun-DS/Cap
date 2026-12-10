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

