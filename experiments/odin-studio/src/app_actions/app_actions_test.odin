package app_actions

import "core:testing"

@(test)
test_clamp_choice_bounds :: proc(t: ^testing.T) {
	testing.expect(t, clamp_choice(0, 0) == 0, "an empty list reports zero")
	testing.expect(t, clamp_choice(4, 0) == 0, "an empty list ignores the choice")
	testing.expect(t, clamp_choice(-3, 2) == 0, "a negative choice clamps to zero")
	testing.expect(t, clamp_choice(1, 2) == 1, "a valid choice is kept")
	testing.expect(t, clamp_choice(9, 2) == 1, "a large choice clamps to the last index")
}

@(test)
test_refreshed_choice_tracks_the_identity :: proc(t: ^testing.T) {
	ids := [3]i64{101, 202, 303}
	testing.expect(t, refreshed_choice(-1, ids[:]) == 0, "no previous selection starts at zero")
	testing.expect(t, refreshed_choice(202, ids[:]) == 1, "a surviving id keeps its index")
	testing.expect(t, refreshed_choice(303, ids[:]) == 2, "the last id keeps its index")
	testing.expect(t, refreshed_choice(404, ids[:]) == 0, "a vanished id falls back to zero")
	testing.expect(t, refreshed_choice(101, nil) == 0, "an empty list falls back to zero")
}

@(test)
test_source_index_requires_a_selectable_source :: proc(t: ^testing.T) {
	index, ok := source_index(.Display, 0, 0, 3, false)
	testing.expect(t, !ok, "no displays cannot produce a source")
	testing.expect(t, index == 0, "the failed index is zero")

	index, ok = source_index(.Display, 7, 4, 0, false)
	testing.expect(t, ok, "a display list can produce a source")
	testing.expect(t, index == 3, "the display choice clamps")

	_, ok = source_index(.Window, 0, 4, 0, true)
	testing.expect(t, !ok, "no windows cannot produce a source")

	index, ok = source_index(.Window, 1, 4, 3, false)
	testing.expect(t, ok, "a window list can produce a source")
	testing.expect(t, index == 1, "the window choice is kept")

	_, ok = source_index(.Area, 0, 4, 3, false)
	testing.expect(t, !ok, "an unset area cannot produce a source")

	_, ok = source_index(.Area, 9, 0, 0, true)
	testing.expect(t, ok, "a set area produces a source regardless of counts")
}

@(test)
test_missing_source_status_matches_the_mode :: proc(t: ^testing.T) {
	testing.expect(t, missing_source_status(.Display) == NO_DISPLAY, "display status")
	testing.expect(t, missing_source_status(.Window) == NO_WINDOW, "window status")
	testing.expect(t, missing_source_status(.Area) == NO_AREA, "area status")
}
