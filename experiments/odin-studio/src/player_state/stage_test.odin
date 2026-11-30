package player_state

import "core:testing"

STAGE_TEST_PATH :: "cap-source/a.mp4"

@(test)
test_stage_matches_exact :: proc(t: ^testing.T) {
	testing.expect(
		t,
		stage_matches(true, STAGE_TEST_PATH, STAGE_TEST_PATH, 2.5, 2.5, STAGE_TOLERANCE),
		"a ready stage at the requested path and target matches",
	)
	testing.expect(
		t,
		stage_matches(true, "", "", 0, 0, STAGE_TOLERANCE),
		"an empty path matches itself",
	)
}

@(test)
test_stage_matches_path_mismatch :: proc(t: ^testing.T) {
	testing.expect(
		t,
		!stage_matches(true, STAGE_TEST_PATH, "cap-source/b.mp4", 2.5, 2.5, STAGE_TOLERANCE),
		"a different path does not match",
	)
	testing.expect(
		t,
		!stage_matches(true, "", STAGE_TEST_PATH, 2.5, 2.5, STAGE_TOLERANCE),
		"an empty staged path does not match a real path",
	)
	testing.expect(
		t,
		!stage_matches(true, STAGE_TEST_PATH, "", 2.5, 2.5, STAGE_TOLERANCE),
		"a real staged path does not match an empty path",
	)
}

@(test)
test_stage_matches_target_inside_tolerance :: proc(t: ^testing.T) {
	testing.expect(
		t,
		stage_matches(true, STAGE_TEST_PATH, STAGE_TEST_PATH, 0, STAGE_TOLERANCE * 0.999, STAGE_TOLERANCE),
		"a target just above the staged target matches",
	)
	testing.expect(
		t,
		stage_matches(true, STAGE_TEST_PATH, STAGE_TEST_PATH, 0, -STAGE_TOLERANCE * 0.999, STAGE_TOLERANCE),
		"a target just below the staged target matches",
	)
	testing.expect(
		t,
		stage_matches(true, STAGE_TEST_PATH, STAGE_TEST_PATH, 2.5, 2.549, STAGE_TOLERANCE),
		"a nearby target matches",
	)
}

@(test)
test_stage_matches_target_at_boundary :: proc(t: ^testing.T) {
	testing.expect(
		t,
		!stage_matches(true, STAGE_TEST_PATH, STAGE_TEST_PATH, 0, STAGE_TOLERANCE, STAGE_TOLERANCE),
		"a target exactly at the tolerance does not match",
	)
	testing.expect(
		t,
		!stage_matches(true, STAGE_TEST_PATH, STAGE_TEST_PATH, 0, -STAGE_TOLERANCE, STAGE_TOLERANCE),
		"a target exactly at the negative tolerance does not match",
	)
	testing.expect(
		t,
		!stage_matches(true, STAGE_TEST_PATH, STAGE_TEST_PATH, 0, STAGE_TOLERANCE * 1.001, STAGE_TOLERANCE),
		"a target just outside the tolerance does not match",
	)
	testing.expect(
		t,
		!stage_matches(true, STAGE_TEST_PATH, STAGE_TEST_PATH, 2.5, 2.5, 0),
		"a zero tolerance never matches, even an exact target",
	)
}

@(test)
test_stage_matches_not_ready :: proc(t: ^testing.T) {
	testing.expect(
		t,
		!stage_matches(false, STAGE_TEST_PATH, STAGE_TEST_PATH, 2.5, 2.5, STAGE_TOLERANCE),
		"an unready stage does not match itself",
	)
	testing.expect(
		t,
		!stage_matches(false, STAGE_TEST_PATH, STAGE_TEST_PATH, 0, STAGE_TOLERANCE * 0.999, STAGE_TOLERANCE),
		"an unready stage does not match within tolerance",
	)
}
