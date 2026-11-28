package preview_policy

import "core:math"
import "core:testing"

expect_near :: proc(t: ^testing.T, actual, expected: f64, label: string) {
	testing.expectf(t, abs(actual - expected) < 1e-9, "%s: got %v, want %v", label, actual, expected)
}

expect_equal :: proc(t: ^testing.T, actual, expected: int, label: string) {
	testing.expectf(t, actual == expected, "%s: got %d, want %d", label, actual, expected)
}

expect_bool :: proc(t: ^testing.T, actual, expected: bool, label: string) {
	testing.expectf(t, actual == expected, "%s: got %v, want %v", label, actual, expected)
}

@(test)
test_width_for_landscape_cap :: proc(t: ^testing.T) {
	expect_equal(t, width_for(1920, 1080, 0), 1280, "1080p fills the 1280 width")
	expect_equal(t, width_for(1920, 1080, 800), 800, "an explicit cap wins when the height fits")
	expect_equal(t, width_for(3840, 2160, 0), 1280, "a 4K source is downscaled")
}

@(test)
test_width_for_portrait_height_cap :: proc(t: ^testing.T) {
	expect_equal(t, width_for(1080, 1920, 0), 404, "a portrait source is bounded by the 720 height")
	expect_equal(t, width_for(1080, 1920, 640), 404, "the height cap still wins over a smaller width cap")
	expect_equal(t, width_for(1000, 3000, 0), 240, "a tall source scales down by height")
}

@(test)
test_width_for_zero_source :: proc(t: ^testing.T) {
	expect_equal(t, width_for(0, 0, 0), 1280, "unknown dimensions keep the default width")
	expect_equal(t, width_for(0, 1080, 0), 1280, "a zero width skips the height cap")
	expect_equal(t, width_for(1920, 0, 0), 1280, "a zero height skips the height cap")
}

@(test)
test_width_for_odd_width_evened :: proc(t: ^testing.T) {
	expect_equal(t, width_for(0, 0, 641), 640, "an odd cap is rounded down")
	expect_equal(t, width_for(1081, 1920, 0), 404, "odd scaling still yields an even width")
}

@(test)
test_width_for_cap_zero :: proc(t: ^testing.T) {
	expect_equal(t, width_for(1920, 1080, 0), PREVIEW_WIDTH, "cap 0 uses the default width")
	expect_equal(t, width_for(0, 0, -16), PREVIEW_WIDTH, "a negative cap uses the default width")
	expect_equal(t, width_for(0, 0, 1), 2, "the width never drops below 2")
}

@(test)
test_rate :: proc(t: ^testing.T) {
	expect_near(t, rate(math.nan_f64()), 30, "nan fps falls back to 30")
	expect_near(t, rate(math.inf_f64(1)), 30, "infinite fps falls back to 30")
	expect_near(t, rate(0), 30, "zero fps falls back to 30")
	expect_near(t, rate(0.5), 30, "sub-1 fps falls back to 30")
	expect_near(t, rate(1000), 30, "over-240 fps falls back to 30")
	expect_near(t, rate(240), 240, "240 fps is accepted")
	expect_near(t, rate(59.94), 59.94, "a normal fps is preserved")
}

@(test)
test_frame_index :: proc(t: ^testing.T) {
	expect_equal(t, frame_index(math.nan_f64(), 30), 0, "nan time maps to frame 0")
	expect_equal(t, frame_index(math.inf_f64(1), 30), 0, "infinite time maps to frame 0")
	expect_equal(t, frame_index(0, 30), 0, "zero time maps to frame 0")
	expect_equal(t, frame_index(-2, 30), 0, "negative time maps to frame 0")
	expect_equal(t, frame_index(1, 30), 30, "one second at 30 fps")
	expect_equal(t, frame_index(0.5, 59.94), 29, "a fractional frame is truncated")
	expect_equal(t, frame_index(10, 30), 300, "ten seconds at 30 fps")
	expect_equal(t, frame_index(0.02, 1000), 0, "an invalid fps uses the 30 fallback")
}

@(test)
test_path_hash_stable :: proc(t: ^testing.T) {
	first := path_hash("C:/media/clip.mp4")
	second := path_hash("C:/media/clip.mp4")
	testing.expect(t, first == second, "the same path hashes the same")
	testing.expect(t, first != 0, "a path never hashes to zero")
	testing.expect(
		t,
		path_hash("") == 0xcbf29ce484222325,
		"the empty path keeps the FNV offset basis",
	)
}

@(test)
test_path_hash_inequality :: proc(t: ^testing.T) {
	testing.expect(t, path_hash("a.mp4") != path_hash("b.mp4"), "different paths hash apart")
	testing.expect(t, path_hash("a.mp4") != path_hash("A.mp4"), "hashing is case sensitive")
}

@(test)
test_is_disabled :: proc(t: ^testing.T) {
	testing.expect(t, is_disabled(true, 0, "a.mp4"), "global unavailability disables everything")
	testing.expect(
		t,
		is_disabled(false, path_hash("a.mp4"), "a.mp4"),
		"a matching path hash disables that path",
	)
	testing.expect(
		t,
		!is_disabled(false, path_hash("b.mp4"), "a.mp4"),
		"another path hash leaves the path enabled",
	)
	testing.expect(t, !is_disabled(false, 0, "a.mp4"), "a zero hash leaves the path enabled")
}

session_state :: proc() -> Session_State {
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
test_session_serves_lifecycle :: proc(t: ^testing.T) {
	state := session_state()
	state.active = false
	testing.expect(t, !session_serves(state, "a.mp4", 0, 30, 1280, 10), "an inactive session cannot serve")
	state = session_state()
	state.killed = true
	testing.expect(t, !session_serves(state, "a.mp4", 0, 30, 1280, 10), "a killed session cannot serve")
	testing.expect(t, session_serves(session_state(), "a.mp4", 0, 30, 1280, 10), "an active session serves its frame")
}

@(test)
test_session_serves_mismatch :: proc(t: ^testing.T) {
	state := session_state()
	testing.expect(t, !session_serves(state, "b.mp4", 0, 30, 1280, 10), "a path mismatch cannot serve")
	testing.expect(t, !session_serves(state, "a.mp4", 1, 30, 1280, 10), "a source mismatch cannot serve")
	testing.expect(t, !session_serves(state, "a.mp4", 0, 60, 1280, 10), "a rate mismatch cannot serve")
	testing.expect(t, !session_serves(state, "a.mp4", 0, 30, 640, 10), "a width mismatch cannot serve")
	testing.expect(t, session_serves(state, "a.mp4", 0, 30, 1280, 10), "an exact match serves")
}

@(test)
test_session_serves_hardware :: proc(t: ^testing.T) {
	state := session_state()
	state.hardware = true
	testing.expect(t, session_serves(state, "a.mp4", 0, 30, 1280, 0), "hardware serves before next_frame")
	testing.expect(t, session_serves(state, "a.mp4", 0, 30, 1280, 10000), "hardware serves past catch-up")
}

@(test)
test_session_serves_ffmpeg_catchup :: proc(t: ^testing.T) {
	state := session_state()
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
test_audio_start_due_not_presented :: proc(t: ^testing.T) {
	testing.expect(t, !audio_start_due(false, 1, 1, 1, 0.1, false, AUDIO_START), "no presented frame is not ready")
	testing.expect(t, audio_start_due(false, 1, 1, 1, 0.6, false, AUDIO_START), "max wait still fires")
}

@(test)
test_audio_start_due_stale_pts :: proc(t: ^testing.T) {
	testing.expect(t, !audio_start_due(true, 1.0, 2.0, 1.0, 0.1, false, AUDIO_START), "stale pts is not ready")
	testing.expect(t, audio_start_due(true, 1.0, 2.0, 1.0, 0.6, false, AUDIO_START), "max wait overrides stale pts")
}

@(test)
test_audio_start_due_underrun :: proc(t: ^testing.T) {
	testing.expect(t, !audio_start_due(true, 1.0, 1.0, 0.1, 0.1, false, AUDIO_START), "an underrun waits")
	testing.expect(t, audio_start_due(true, 1.0, 1.0, AUDIO_START.prebuffer, 0.1, false, AUDIO_START), "a full prebuffer starts")
}

@(test)
test_audio_start_due_eof :: proc(t: ^testing.T) {
	testing.expect(t, audio_start_due(true, 1.0, 1.0, 0, 0.1, true, AUDIO_START), "eof bypasses the prebuffer")
	testing.expect(t, !audio_start_due(true, 1.0, 1.0, 0, 0.01, true, AUDIO_START), "eof still waits for min elapsed")
}

@(test)
test_audio_start_due_early_ready :: proc(t: ^testing.T) {
	testing.expect(t, !audio_start_due(true, 1.0, 1.0, 1.0, 0.01, false, AUDIO_START), "a ready start waits for min elapsed")
	testing.expect(t, !audio_start_due(true, 1.0, 1.0, 1.0, AUDIO_START.min_elapsed, false, AUDIO_START), "min elapsed is exclusive")
}

@(test)
test_audio_start_due_min_elapsed :: proc(t: ^testing.T) {
	testing.expect(t, audio_start_due(true, 1.0, 1.0, 1.0, 0.06, false, AUDIO_START), "min elapsed starts")
}

@(test)
test_audio_start_due_max_wait :: proc(t: ^testing.T) {
	testing.expect(t, !audio_start_due(false, 0, 0, 0, AUDIO_START.max_wait, false, AUDIO_START), "max wait is exclusive")
	testing.expect(t, audio_start_due(false, 0, 0, 0, 0.51, false, AUDIO_START), "max wait starts regardless")
}
