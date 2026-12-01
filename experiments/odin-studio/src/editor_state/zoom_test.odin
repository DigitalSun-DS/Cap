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
	hit := surface_hit(&timeline, layout, view, layout_x(view, 2, region), 10, width)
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
	duration := 9.0

	right := zoom_begin(0, 1, 4, region)
	testing.expect(t, !zoom_update(&right, view, layout, layout_x(view, 4, track), width, duration), "no motion is no edit")
	testing.expect(t, zoom_update(&right, view, layout, layout_x(view, 5, track), width, duration), "dragging right extends the end")
	expect_near(t, right.end, 5.0, "the end follows the pointer")
	_ = zoom_update(&right, view, layout, layout_x(view, 0, track), width, duration)
	expect_near(t, right.end, 2.0 + model.MIN_ZOOM_SECONDS, "the end stops at the minimum span")
	testing.expect(t, zoom_end(&right) == .Commit, "a moved edge commits")

	left := zoom_begin(0, -1, 2, region)
	_ = zoom_update(&left, view, layout, layout_x(view, 1, track), width, duration)
	expect_near(t, left.start, 1.0, "the start follows the pointer")
	_ = zoom_update(&left, view, layout, layout_x(view, 3.9, track), width, duration)
	expect_near(t, left.start, 4.0 - model.MIN_ZOOM_SECONDS, "the start stops at the minimum span")
	_ = zoom_end(&left)

	body := zoom_begin(0, 0, 2, region)
	testing.expect(t, zoom_update(&body, view, layout, layout_x(view, 3, track), width, duration), "dragging the body shifts it")
	expect_near(t, body.start, 3.0, "the body keeps its offset")
	expect_near(t, body.end, 5.0, "the body keeps its span")
	_ = zoom_update(&body, view, layout, layout_x(view, 20, track), width, duration)
	expect_near(t, body.end, 9.0, "a body drag stops at the timeline end")
	expect_near(t, body.start, 7.0, "a body drag keeps its span")
	testing.expect(t, zoom_end(&body) == .Commit, "a moved body commits")

	click := zoom_begin(0, 0, 2, region)
	testing.expect(t, zoom_end(&click) == .Click, "a press without motion is a click")
	testing.expect(t, !zoom_update(&click, view, layout, layout_x(view, 20, track), width, duration), "a finished session ignores motion")

	nudge := zoom_begin(0, 1, 4, region)
	_ = zoom_update(&nudge, view, layout, layout_x(view, 4.01, track), width, duration)
	testing.expect(t, zoom_end(&nudge) == .Commit, "a sub-pixel span change is still a commit")
}
