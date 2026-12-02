package editor_state

import "core:testing"

import "../model"

expect_near :: proc(t: ^testing.T, actual, expected: f64, label: string) {
	testing.expectf(t, abs(actual - expected) < 1e-6, "%s: got %v, want %v", label, actual, expected)
}

three_clips :: proc() -> model.Timeline {
	timeline: model.Timeline
	source := model.timeline_add_source(&timeline, "a.mp4", 20, 1920, 1080, 30, .Absent)
	track := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(track, source, 0, 2, 1)
	_ = model.track_add_clip(track, source, 4, 8, 1)
	_ = model.track_add_clip(track, source, 10, 13, 1)
	return timeline
}

@(test)
test_time_and_pixel_round_trip :: proc(t: ^testing.T) {
	view := make_view(2, 8)
	width := f32(410)

	for seconds in ([]f64{2, 3.5, 6, 9.75}) {
		x := x_at(view, seconds, width - TIMELINE_INSET * 2) + TIMELINE_INSET
		expect_near(t, time_at(view, x, width), seconds, "round trip through the inset track")
	}
}

@(test)
test_time_at_clamps_outside_the_track :: proc(t: ^testing.T) {
	view := make_view(2, 8)
	width := f32(410)

	expect_near(t, time_at(view, -50, width), 2, "left of the track clamps to the view start")
	expect_near(t, time_at(view, 4000, width), 10, "right of the track clamps to the view end")
	expect_near(t, time_at(view, 100, 10), 2, "a track narrower than the inset keeps the start")
}

@(test)
test_x_at_has_no_inset :: proc(t: ^testing.T) {
	view := make_view(0, 10)
	testing.expect(t, x_at(view, 0, 100) == 0, "the start draws at x zero")
	testing.expect(t, x_at(view, 10, 100) == 100, "the end draws at the track width")
	testing.expect(t, x_at(view, 5, 100) == 50, "the middle draws halfway")
	testing.expect(t, x_at(make_view(0, 0), 5, 100) == 0, "a zero-length view draws at zero")
}

@(test)
test_ruler_step_grows_with_the_view :: proc(t: ^testing.T) {
	near := ruler_step(10, 410)
	far := ruler_step(1200, 410)

	testing.expect(t, near == 2, "a ten second view asks for two second ticks")
	testing.expect(t, far > near, "a longer view uses a larger step")
	testing.expect(t, ruler_step(10, 1) >= near, "a narrow track never uses a smaller step")
	testing.expect(t, ruler_step(1e9, 410) == 7200, "the largest step is capped")
}

@(test)
test_fit_floors_the_view_at_one_second :: proc(t: ^testing.T) {
	empty := fit(0)
	testing.expect(t, empty.start == 0 && empty.seconds == 1, "an empty timeline fits one second")
	short := fit(0.4)
	testing.expect(t, short.seconds == 1, "a sub-second timeline still fits one second")
	full := fit(30)
	testing.expect(t, full.start == 0 && full.seconds == 30, "a real timeline fits exactly")
}

@(test)
test_zoom_keeps_the_anchor_under_the_pointer :: proc(t: ^testing.T) {
	view := make_view(2, 20)
	width := f32(410)
	duration := 60.0

	for anchor in ([]f32{60, 205, 350}) {
		anchor_time := time_at(view, anchor, width)
		for factor in ([]f64{0.5, 0.25}) {
			zoomed := zoom(view, anchor, width, factor, duration)
			expect_near(t, time_at(zoomed, anchor, width), anchor_time, "the anchored time survives a zoom")
		}
	}
}

@(test)
test_zoom_clamps_the_range_and_the_start :: proc(t: ^testing.T) {
	view := make_view(9.9, 10)
	tight := zoom(view, 200, 410, 0.5, 10)
	testing.expect(t, tight.seconds == 5, "zooming in halves the window")
	testing.expect(t, tight.start <= 5, "the view cannot pass the end of the timeline")

	tiny := zoom(make_view(0, 1), 200, 410, 0.01, 10)
	testing.expect(t, tiny.seconds == MIN_VIEW_SECONDS, "the window has a floor")

	huge := zoom(make_view(0, 10), 200, 410, 1000, 10)
	testing.expect(t, huge.seconds == 40, "the window is capped at four times the duration")

	left := zoom(make_view(0, 2), 10, 410, 0.5, 10)
	testing.expect(t, left.start == 0, "the view cannot start before zero")

	empty := zoom(make_view(0, 10), 200, 410, 2, 0)
	testing.expect(t, empty.start >= 0, "an empty timeline never starts before zero")
	testing.expect(t, empty.seconds == 4, "an empty timeline caps the window at four seconds")
}

@(test)
test_hit_finds_edges_bodies_and_misses :: proc(t: ^testing.T) {
	timeline := three_clips()
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	view := fit(model.track_duration(track))
	width := f32(800)
	track_w := width - TIMELINE_INSET * 2

	start_x := x_at(view, 0, track_w) + TIMELINE_INSET
	body_x := x_at(view, 1, track_w) + TIMELINE_INSET
	edge_x := x_at(view, 6, track_w) + TIMELINE_INSET

	start_hit := hit(track, view, start_x, width)
	testing.expect(t, start_hit.index == 0 && start_hit.edge == -1, "the first clip's start edge wins")

	body_hit := hit(track, view, body_x, width)
	testing.expect(t, body_hit.index == 0 && body_hit.edge == 0, "the middle of a clip is its body")

	edge_hit := hit(track, view, edge_x, width)
	testing.expect(t, edge_hit.index == 1 && edge_hit.edge == 1, "the end of the second clip wins its handle")

	miss := hit(track, view, 4000, width)
	testing.expect(t, miss.index == -1, "outside the track is a miss")
	testing.expect(t, hit(track, view, 0, 10).index == -1, "a track narrower than the inset is a miss")
}

@(test)
test_trim_delta_scales_with_speed :: proc(t: ^testing.T) {
	expect_near(t, trim_delta(10, 12, 1), 2, "normal speed is one to one")
	expect_near(t, trim_delta(10, 12, 2), 4, "double speed doubles the source delta")
	expect_near(t, trim_delta(10, 12, 0.5), 1, "half speed halves the source delta")
	expect_near(t, trim_delta(12, 10, 1), -2, "a backwards drag is negative")
}

@(test)
test_preset_index_picks_the_nearest_speed :: proc(t: ^testing.T) {
	testing.expect(t, preset_index(1) == 2, "normal speed is the default preset")
	testing.expect(t, preset_index(1.9) == 4, "a near-two speed picks two")
	testing.expect(t, preset_index(0.1) == 0, "a slow speed picks the slowest preset")
	testing.expect(t, preset_index(100) == 6, "a fast speed picks the fastest preset")
}
