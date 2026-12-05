package editor_state

import "core:testing"

import "../model"

@(test)
test_zoom_hit_finds_region_edges_and_body :: proc(t: ^testing.T) {
	timeline := three_clips()
	defer model.timeline_clear(&timeline)
	append(&timeline.zoom_regions, model.Zoom_Region{start = 1, end = 3, amount = 2})
	append(&timeline.zoom_regions, model.Zoom_Region{start = 5, end = 6, amount = 1.5, instant = true})
	view := make_view(0, 10)
	width := f32(800)
	region := width - HEADER_WIDTH

	start := zoom_hit(&timeline, view, layout_x(view, 1, region) - HEADER_WIDTH, region)
	testing.expect(t, start.index == 0 && start.edge == -1, "the left edge starts a resize")
	body := zoom_hit(&timeline, view, layout_x(view, 2, region) - HEADER_WIDTH, region)
	testing.expect(t, body.index == 0 && body.edge == 0, "the body picks the whole region")
	end := zoom_hit(&timeline, view, layout_x(view, 3, region) - HEADER_WIDTH, region)
	testing.expect(t, end.index == 0 && end.edge == 1, "the right edge ends a resize")
	second := zoom_hit(&timeline, view, layout_x(view, 5.5, region) - HEADER_WIDTH, region)
	testing.expect(t, second.index == 1, "a later region is found on its own")
	miss := zoom_hit(&timeline, view, layout_x(view, 4, region) - HEADER_WIDTH, region)
	testing.expect(t, miss.index == -1, "a gap between regions hits nothing")

	layout := make_layout(30, 30)
	hit := surface_hit(&timeline, layout, view, layout_x(view, 2, region), 27, width)
	testing.expect(t, hit.surface == .Zoom && hit.region == 0, "the surface reports the zoom lane region")
}

@(test)
test_zoom_session_drags_edges_and_body :: proc(t: ^testing.T) {
	timeline := three_clips()
	defer model.timeline_clear(&timeline)
	region := model.Zoom_Region{start = 2, end = 4, amount = 2}
	append(&timeline.zoom_regions, region)
	view := make_view(0, 20)
	width := f32(800)
	layout := make_layout(30, 30)
	track := width - HEADER_WIDTH

	right := zoom_begin(0, 1, 4, region)
	testing.expect(t, !zoom_update(&right, view, layout, layout_x(view, 4, track), width, &timeline), "no motion is no edit")
	testing.expect(t, zoom_update(&right, view, layout, layout_x(view, 5, track), width, &timeline), "dragging right extends the end")
	expect_near(t, right.end, 5.0, "the end follows the pointer")
	_ = zoom_update(&right, view, layout, layout_x(view, 0, track), width, &timeline)
	expect_near(t, right.end, 2.0 + model.MIN_ZOOM_SECONDS, "the end stops at the minimum span")
	testing.expect(t, zoom_end(&right) == .Commit, "a moved edge commits")

	left := zoom_begin(0, -1, 2, region)
	_ = zoom_update(&left, view, layout, layout_x(view, 1, track), width, &timeline)
	expect_near(t, left.start, 1.0, "the start follows the pointer")
	_ = zoom_update(&left, view, layout, layout_x(view, 3.9, track), width, &timeline)
	expect_near(t, left.start, 4.0 - model.MIN_ZOOM_SECONDS, "the start stops at the minimum span")
	_ = zoom_end(&left)

	body := zoom_begin(0, 0, 2, region)
	testing.expect(t, zoom_update(&body, view, layout, layout_x(view, 3, track), width, &timeline), "dragging the body shifts it")
	expect_near(t, body.start, 3.0, "the body keeps its offset")
	expect_near(t, body.end, 5.0, "the body keeps its span")
	_ = zoom_update(&body, view, layout, layout_x(view, 20, track), width, &timeline)
	expect_near(t, body.end, 9.0, "a body drag stops at the timeline end")
	expect_near(t, body.start, 7.0, "a body drag keeps its span")
	testing.expect(t, zoom_end(&body) == .Commit, "a moved body commits")

	click := zoom_begin(0, 0, 2, region)
	testing.expect(t, zoom_end(&click) == .Click, "a press without motion is a click")
	testing.expect(t, !zoom_update(&click, view, layout, layout_x(view, 20, track), width, &timeline), "a finished session ignores motion")

	nudge := zoom_begin(0, 1, 4, region)
	_ = zoom_update(&nudge, view, layout, layout_x(view, 4.01, track), width, &timeline)
	testing.expect(t, zoom_end(&nudge) == .Commit, "a sub-pixel span change is still a commit")
}

zoom_lane_timeline :: proc(regions: ..model.Zoom_Region) -> model.Timeline {
	timeline := three_clips()
	for region in regions {
		append(&timeline.zoom_regions, region)
	}
	return timeline
}

@(test)
test_zoom_body_drag_stops_at_contact_and_snaps_past :: proc(t: ^testing.T) {
	timeline := zoom_lane_timeline(
		model.Zoom_Region{start = 1, end = 2, amount = 2},
		model.Zoom_Region{start = 3, end = 4, amount = 2},
		model.Zoom_Region{start = 5, end = 6, amount = 2},
	)
	defer model.timeline_clear(&timeline)
	view := make_view(0, 20)
	width := f32(800)
	layout := make_layout(30, 30)
	track := width - HEADER_WIDTH
	origin := timeline.zoom_regions[1]

	body := zoom_begin(1, 0, 3, origin)
	_ = zoom_update(&body, view, layout, layout_x(view, 4.5, track), width, &timeline)
	expect_near(t, body.start, 4.0, "a right body drag stops at the neighbour")
	expect_near(t, body.end, 5.0, "contact keeps the span")
	_ = zoom_update(&body, view, layout, layout_x(view, 6, track), width, &timeline)
	expect_near(t, body.start, 6.0, "crossing the centre snaps past the neighbour")
	expect_near(t, body.end, 7.0, "the snapped span is unchanged")
	testing.expect(t, zoom_end(&body) == .Commit, "the snapped body commits")

	back := zoom_begin(1, 0, 3, origin)
	_ = zoom_update(&back, view, layout, layout_x(view, 1.5, track), width, &timeline)
	expect_near(t, back.start, 2.0, "a left body drag stops at the neighbour")
	expect_near(t, back.end, 3.0, "left contact keeps the span")
	_ = zoom_update(&back, view, layout, layout_x(view, 0.9, track), width, &timeline)
	expect_near(t, back.start, 0.0, "crossing the centre snaps to the far side")
	expect_near(t, back.end, 1.0, "the snapped left span is unchanged")
	testing.expect(t, zoom_end(&back) == .Commit, "the snapped left body commits")
}

@(test)
test_zoom_body_drag_stays_at_contact_without_room :: proc(t: ^testing.T) {
	timeline := zoom_lane_timeline(
		model.Zoom_Region{start = 0.2, end = 0.5, amount = 2},
		model.Zoom_Region{start = 1, end = 2, amount = 2},
		model.Zoom_Region{start = 3, end = 4, amount = 2},
		model.Zoom_Region{start = 5, end = 6, amount = 2},
		model.Zoom_Region{start = 6.2, end = 7, amount = 2},
	)
	defer model.timeline_clear(&timeline)
	view := make_view(0, 20)
	width := f32(800)
	layout := make_layout(30, 30)
	track := width - HEADER_WIDTH
	origin := timeline.zoom_regions[2]

	right := zoom_begin(2, 0, 3, origin)
	_ = zoom_update(&right, view, layout, layout_x(view, 6, track), width, &timeline)
	expect_near(t, right.start, 4.0, "no room on the far side stays at contact")
	expect_near(t, right.end, 5.0, "the blocked span is unchanged")

	left := zoom_begin(2, 0, 3, origin)
	_ = zoom_update(&left, view, layout, layout_x(view, 0.9, track), width, &timeline)
	expect_near(t, left.start, 2.0, "no room on the left far side stays at contact")
	expect_near(t, left.end, 3.0, "the blocked left span is unchanged")
}

@(test)
test_zoom_edge_drag_stops_at_neighbours :: proc(t: ^testing.T) {
	timeline := zoom_lane_timeline(
		model.Zoom_Region{start = 1, end = 2, amount = 2},
		model.Zoom_Region{start = 3, end = 4, amount = 2},
		model.Zoom_Region{start = 5, end = 6, amount = 2},
	)
	defer model.timeline_clear(&timeline)
	view := make_view(0, 20)
	width := f32(800)
	layout := make_layout(30, 30)
	track := width - HEADER_WIDTH
	origin := timeline.zoom_regions[1]

	end := zoom_begin(1, 1, 4, origin)
	_ = zoom_update(&end, view, layout, layout_x(view, 7, track), width, &timeline)
	expect_near(t, end.end, 5.0, "the dragged end stops at the next region")
	expect_near(t, end.start, 3.0, "the opposite edge stays put")
	testing.expect(t, zoom_end(&end) == .Commit, "the stopped end commits")

	start := zoom_begin(1, -1, 3, origin)
	_ = zoom_update(&start, view, layout, layout_x(view, 0, track), width, &timeline)
	expect_near(t, start.start, 2.0, "the dragged start stops at the previous region")
	expect_near(t, start.end, 4.0, "the opposite edge stays put")
	testing.expect(t, zoom_end(&start) == .Commit, "the stopped start commits")
}
