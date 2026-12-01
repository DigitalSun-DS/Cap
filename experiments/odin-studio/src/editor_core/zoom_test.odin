package editor_core

import "core:testing"

import "../model"

@(test)
test_zoom_add_span_centres_the_region :: proc(t: ^testing.T) {
	start, end, ok := zoom_add_span(5, 10)
	testing.expect(t, ok, "a playhead inside the timeline adds a region")
	testing.expect_value(t, start, 4.5)
	testing.expect_value(t, end, 6.5)

	early_start, early_end, early_ok := zoom_add_span(0.1, 10)
	testing.expect(t, early_ok, "an early playhead still adds a region")
	testing.expect_value(t, early_start, 0.0)
	testing.expect_value(t, early_end, 2.0)

	late_start, late_end, late_ok := zoom_add_span(9.8, 10)
	testing.expect(t, late_ok, "a late playhead still adds a region")
	testing.expect_value(t, late_start, 8.0)
	testing.expect_value(t, late_end, 10.0)

	short_start, short_end, short_ok := zoom_add_span(0.5, 1)
	testing.expect(t, short_ok, "a short project keeps the whole span")
	testing.expect_value(t, short_start, 0.0)
	testing.expect_value(t, short_end, 1.0)

	_, _, none := zoom_add_span(0.5, model.MIN_ZOOM_SECONDS / 2)
	testing.expect(t, !none, "a project shorter than the minimum takes no region")
}

@(test)
test_zoom_amount_cycles_and_wraps :: proc(t: ^testing.T) {
	testing.expect_value(t, zoom_amount_next(1), 1.5)
	testing.expect_value(t, zoom_amount_next(2), 3.0)
	testing.expect_value(t, zoom_amount_next(5), 1.5)
	testing.expect_value(t, zoom_amount_next(0), 3.0)
	testing.expect_value(t, zoom_amount_next(99), 1.5)
	testing.expect_value(t, zoom_amount_next(2.4), 3.0)
}
