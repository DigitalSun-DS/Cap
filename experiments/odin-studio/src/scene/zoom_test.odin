package scene

import "core:math"
import "core:testing"

import "../cursor"
import "../model"

zoom_clicks :: proc(times: ..f64) -> []cursor.Click {
	clicks := make([]cursor.Click, len(times))
	for time, index in times {
		clicks[index] = {time = time, button = .Left}
	}
	return clicks
}

expect_region :: proc(
	t: ^testing.T,
	regions: []model.Zoom_Region,
	index: int,
	start, end: f64,
	label: string,
) {
	testing.expectf(t, index < len(regions), "%s: region %d is missing", label, index)
	if index >= len(regions) {
		return
	}
	expect_close(t, regions[index].start, start, label)
	expect_close(t, regions[index].end, end, label)
}

@(test)
test_auto_zoom_pads_clicks_and_clamps_the_edges :: proc(t: ^testing.T) {
	clicks := zoom_clicks(5.0)
	defer delete(clicks)
	regions := auto_zoom_regions(clicks, 20)
	defer delete(regions)
	testing.expect(t, len(regions) == 1, "one click opens one region")
	expect_region(t, regions, 0, 4.7, 7.5, "a click opens 300 ms before and 2.5 s after")

	early := zoom_clicks(0)
	defer delete(early)
	early_regions := auto_zoom_regions(early, 10)
	defer delete(early_regions)
	expect_region(t, early_regions, 0, 0.001, 2.5, "a click at zero starts at the first millisecond")

	late := zoom_clicks(8)
	defer delete(late)
	late_regions := auto_zoom_regions(late, 10)
	defer delete(late_regions)
	expect_region(t, late_regions, 0, 7.7, 9.2, "a range stops 800 ms before the end")

	trailing := zoom_clicks(9.5)
	defer delete(trailing)
	testing.expect(t, len(auto_zoom_regions(trailing, 10)) == 0, "a click in the final second is ignored")

	whole := zoom_clicks(1.23456)
	defer delete(whole)
	whole_regions := auto_zoom_regions(whole, 20)
	defer delete(whole_regions)
	expect_region(t, whole_regions, 0, 0.934, 3.734, "region times are whole milliseconds")
}

@(test)
test_auto_zoom_merges_nearby_ranges :: proc(t: ^testing.T) {
	together := zoom_clicks(1, 6.3)
	defer delete(together)
	merged := auto_zoom_regions(together, 30)
	defer delete(merged)
	testing.expect(t, len(merged) == 1, "a 2.5 s gap joins")
	expect_region(t, merged, 0, 0.7, 8.8, "the joined range keeps the later end")

	apart := zoom_clicks(1, 6.301)
	defer delete(apart)
	split := auto_zoom_regions(apart, 30)
	defer delete(split)
	testing.expect(t, len(split) == 2, "a wider gap leaves two regions")
	expect_region(t, split, 0, 0.7, 3.5, "the first region keeps its padding")
	expect_region(t, split, 1, 6.001, 8.801, "the second region keeps its padding")
}

@(test)
test_auto_zoom_opens_ranges_for_every_button :: proc(t: ^testing.T) {
	clicks := []cursor.Click{{time = 5, button = .Right}, {time = 5, button = .Middle}}
	regions := auto_zoom_regions(clicks, 20)
	defer delete(regions)
	testing.expect(t, len(regions) == 1, "right and middle clicks open one merged range")
	expect_region(t, regions, 0, 4.7, 7.5, "every button uses the same padding")
}

@(test)
test_auto_zoom_keeps_a_minimum_span :: proc(t: ^testing.T) {
	short := zoom_clicks(0)
	defer delete(short)
	short_regions := auto_zoom_regions(short, 1.5)
	defer delete(short_regions)
	expect_region(t, short_regions, 0, 0.001, 0.7, "a short recording keeps what fits")

	early := zoom_clicks(-0.5)
	defer delete(early)
	free := auto_zoom_regions(early, 0.7)
	defer delete(free)
	expect_region(t, free, 0, 0.001, 0.101, "a synthetic early click keeps the minimum span")

	clamped := zoom_clicks(5.0)
	defer delete(clamped)
	strong := auto_zoom_regions(clamped, 20, 9)
	defer delete(strong)
	expect_close(t, strong[0].amount, model.MAX_ZOOM_AMOUNT, "the amount clamps to the maximum")
	testing.expect(t, !strong[0].instant, "auto regions glide")
}

@(test)
test_auto_zoom_caps_the_region_list :: proc(t: ^testing.T) {
	clicks: [dynamic]cursor.Click
	defer delete(clicks)
	for index in 0 ..< model.MAX_ZOOM_REGIONS + 10 {
		append(&clicks, cursor.Click{time = f64(index) * 6 + 10, button = .Left})
	}
	regions := auto_zoom_regions(clicks[:], 2000)
	defer delete(regions)
	testing.expect(t, len(regions) == model.MAX_ZOOM_REGIONS, "auto regions stop at the cap")
}

@(test)
test_auto_zoom_rejects_bad_input :: proc(t: ^testing.T) {
	empty: []cursor.Click
	testing.expect(t, len(auto_zoom_regions(empty, 10)) == 0, "no clicks means no regions")
	clicks := zoom_clicks(1)
	defer delete(clicks)
	testing.expect(t, len(auto_zoom_regions(clicks, 0)) == 0, "no duration means no regions")
	testing.expect(t, len(auto_zoom_regions(clicks, -1)) == 0, "a negative duration means no regions")

	nan: []cursor.Click = {{time = math.nan_f64()}}
	testing.expect(t, len(auto_zoom_regions(nan, 10)) == 0, "non-finite click times are ignored")
}

@(test)
test_auto_zoom_maps_clicks_through_the_track :: proc(t: ^testing.T) {
	timeline := make_timeline(1)
	defer model.timeline_clear(&timeline)
	track := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, track, 0, 0, 4, 1)
	_ = add_clip(&timeline, track, 0, 4, 8, 2)
	longer := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, longer, 0, 0, 10, 1)
	append(&timeline.sources[0].cursor.clicks, cursor.Click{time = 1, button = .Left})
	append(&timeline.sources[0].cursor.clicks, cursor.Click{time = 5, button = .Left})

	regions := auto_zoom_regions_for_track(&timeline, track)
	defer delete(regions)
	testing.expect(t, len(regions) == 1, "nearby mapped clicks join")
	expect_region(t, regions, 0, 0.7, 5.2, "clicks follow the clip speed and the target track end")
}

@(test)
test_auto_zoom_free_space_placement :: proc(t: ^testing.T) {
	placed := []zoom_range{{start = 0, end = 500}}
	_, inside := free_zoom_range_at(placed, 250, 100, 1000)
	testing.expect(t, !inside, "a range cannot start inside occupied time")
	after, after_ok := free_zoom_range_at(placed, 500, 100, 1000)
	testing.expect(t, after_ok, "the space after a range is free")
	expect_close(t, after.start, 500, "the free range starts at the previous end")
	expect_close(t, after.end, 600, "the free range keeps its length")

	tight := []zoom_range{{start = 0, end = 500}, {start = 560, end = 900}}
	_, none := free_zoom_range_at(tight, 500, 100, 1000)
	testing.expect(t, !none, "a gap shorter than the minimum is not free")

	wide := []zoom_range{{start = 0, end = 400}, {start = 900, end = 1000}}
	shifted, shifted_ok := free_zoom_range_at(wide, 850, 300, 1000)
	testing.expect(t, shifted_ok, "a range that would overrun shifts left")
	expect_close(t, shifted.start, 600, "the shifted range starts at the free floor")
	expect_close(t, shifted.end, 900, "the shifted range stops at the next region")
}

@(test)
test_zoom_without_samples_centres_the_frame :: proc(t: ^testing.T) {
	timeline := make_timeline(1)
	defer model.timeline_clear(&timeline)
	track := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, track, 0, 0, 4, 1)
	frame, _ := frame_at(&timeline, 1.5)
	region := model.Zoom_Region{start = 1, end = 2, amount = 2, instant = true}
	zoom := zoom_timeline_build(&timeline, frame.layers[0], region)
	defer zoom_timeline_destroy(&zoom)

	view := zoom_at(zoom, 1.5)
	expect_close(t, view.scale, 2, "an instant region reaches its amount")
	expect_close(t, view.centre.x, 0.5, "a region without samples centres horizontally")
	expect_close(t, view.centre.y, 0.5, "a region without samples centres vertically")
	expect_close(t, view.viewport.x, 0.25, "the viewport is centred horizontally")
	expect_close(t, view.viewport.y, 0.25, "the viewport is centred vertically")
	expect_close(t, view.viewport.width, 0.5, "the viewport is half the frame wide")

	outside := zoom_at(zoom, 0.5)
	expect_close(t, outside.scale, 1, "an instant region does not zoom before it starts")
	expect_close(t, outside.viewport.width, 1, "the resting viewport is the full frame")
}

test_zoom_clusters_fixture :: proc(
	region: model.Zoom_Region,
) -> (model.Timeline, Zoom_Timeline) {
	timeline := make_timeline(1)
	track := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, track, 0, 0, 4, 1)
	append(&timeline.sources[0].cursor.samples, cursor.Sample{time = 1.0, x = 0.1, y = 0.1})
	append(&timeline.sources[0].cursor.samples, cursor.Sample{time = 1.2, x = 0.1, y = 0.1})
	append(&timeline.sources[0].cursor.samples, cursor.Sample{time = 2.0, x = 0.9, y = 0.9})
	append(&timeline.sources[0].cursor.samples, cursor.Sample{time = 2.2, x = 0.9, y = 0.9})
	frame, _ := frame_at(&timeline, 1.5)
	return timeline, zoom_timeline_build(&timeline, frame.layers[0], region)
}

@(test)
test_zoom_follows_cursor_clusters :: proc(t: ^testing.T) {
	timeline, zoom := test_zoom_clusters_fixture(model.Zoom_Region{start = 0.5, end = 3.5, amount = 2})
	defer model.timeline_clear(&timeline)
	defer zoom_timeline_destroy(&zoom)
	testing.expect(t, len(zoom.clusters) == 2, "distant cursor positions make two clusters")

	early := zoom_at(zoom, 1.5)
	expect_close(t, early.centre.x, 0.1, "the first cluster aims at the early cursor")
	expect_close(t, early.centre.y, 0.1, "the first cluster keeps both axes")
	late := zoom_at(zoom, 3.0)
	testing.expectf(t, abs(late.centre.x - 0.9) < 0.02, "the second cluster re-aims horizontally")
	testing.expectf(t, abs(late.centre.y - 0.9) < 0.02, "the second cluster re-aims vertically")

	start := zoom_at(zoom, 2.0)
	testing.expect(
		t,
		start.centre.x < late.centre.x,
		"the re-aim starts from the previous framing",
	)
	middle := zoom_at(zoom, 2.2)
	testing.expect(
		t,
		middle.centre.x > start.centre.x && middle.centre.x < late.centre.x,
		"the re-aim glides between clusters",
	)
	for time in ([]f64{0.5, 1, 1.9, 2.0, 2.2, 2.6, 3.0, 3.5, 4.5}) {
		view := zoom_at(zoom, time)
		testing.expectf(t, view.viewport.x >= -1e-9, "viewport left at %v", time)
		testing.expectf(t, view.viewport.y >= -1e-9, "viewport top at %v", time)
		testing.expectf(
			t,
			view.viewport.x + view.viewport.width <= 1 + 1e-9,
			"viewport right at %v",
			time,
		)
		testing.expectf(
			t,
			view.viewport.y + view.viewport.height <= 1 + 1e-9,
			"viewport bottom at %v",
			time,
		)
	}
}

@(test)
test_zoom_scale_springs_unless_instant :: proc(t: ^testing.T) {
	timeline := make_timeline(1)
	defer model.timeline_clear(&timeline)
	track := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, track, 0, 0, 4, 1)
	frame, _ := frame_at(&timeline, 0)
	smooth := zoom_timeline_build(&timeline, frame.layers[0], model.Zoom_Region{start = 1, end = 2, amount = 3})
	defer zoom_timeline_destroy(&smooth)

	expect_close(t, zoom_at(smooth, 1.0).scale, 1, "a glide opens unzoomed")
	opening := zoom_at(smooth, 1.1)
	testing.expect(t, opening.scale > 1 && opening.scale < 3, "the glide ramps toward the amount")
	testing.expect(t, zoom_at(smooth, 1.6).scale > 2.9, "the glide settles before its release")
	testing.expect(t, zoom_at(smooth, 1.9).scale < 3, "the glide releases inside the region")
	expect_close(t, zoom_at(smooth, 2.0).scale, 1, "the release completes at the region end")
	expect_close(t, zoom_at(smooth, 2.0).viewport.width, 1, "the endpoint restores the full frame")
	expect_close(t, zoom_at(smooth, 3.5).scale, 1, "the glide returns to identity")

	instant := zoom_timeline_build(&timeline, frame.layers[0], model.Zoom_Region{start = 1, end = 2, amount = 3, instant = true})
	defer zoom_timeline_destroy(&instant)
	expect_close(t, zoom_at(instant, 1.0).scale, 3, "an instant region snaps in at its start")
	expect_close(t, zoom_at(instant, 1.001).scale, 3, "an instant region stays snapped in")
	expect_close(t, zoom_at(instant, 2.001).scale, 1, "an instant region snaps out")
}

@(test)
test_zoom_long_region_reaches_the_amount :: proc(t: ^testing.T) {
	timeline := make_timeline(1)
	defer model.timeline_clear(&timeline)
	track := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, track, 0, 0, 20, 1)
	frame, _ := frame_at(&timeline, 0)
	zoom := zoom_timeline_build(
		&timeline,
		frame.layers[0],
		model.Zoom_Region{start = 1, end = 11, amount = 3},
	)
	defer zoom_timeline_destroy(&zoom)

	testing.expect(t, zoom_at(zoom, 6).scale > 2.99, "a long region holds its amount in the middle")
	testing.expect(t, zoom_at(zoom, 10.69).scale > 2.99, "the amount holds until the release window")
	previous := zoom_at(zoom, 10.7).scale
	for time in ([]f64{10.75, 10.8, 10.85, 10.9, 10.95, 10.99}) {
		scale := zoom_at(zoom, time).scale
		testing.expectf(t, scale <= previous + 1e-9, "the release is monotone at %v", time)
		previous = scale
	}
	expect_close(t, zoom_at(zoom, 11).scale, 1, "the long region releases by its end")
}

@(test)
test_zoom_short_region_stays_bounded :: proc(t: ^testing.T) {
	timeline := make_timeline(1)
	defer model.timeline_clear(&timeline)
	track := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, track, 0, 0, 4, 1)
	frame, _ := frame_at(&timeline, 0)
	zoom := zoom_timeline_build(
		&timeline,
		frame.layers[0],
		model.Zoom_Region{start = 1, end = 1.2, amount = 3},
	)
	defer zoom_timeline_destroy(&zoom)

	for time in ([]f64{1.0, 1.05, 1.1, 1.15, 1.19, 1.2, 1.3}) {
		scale := zoom_at(zoom, time).scale
		testing.expectf(t, scale >= 1 && scale <= 3, "a short region stays in range at %v", time)
	}
	expect_close(t, zoom_at(zoom, 1.2).scale, 1, "a short region releases by its end")
}

@(test)
test_zoom_centre_holds_after_the_end :: proc(t: ^testing.T) {
	timeline, zoom := test_zoom_clusters_fixture(
		model.Zoom_Region{start = 0.5, end = 3.5, amount = 2, instant = true},
	)
	defer model.timeline_clear(&timeline)
	defer zoom_timeline_destroy(&zoom)

	at_end := zoom_at(zoom, 3.5)
	after := zoom_at(zoom, 4.5)
	expect_close(t, after.centre.x, at_end.centre.x, "the centre holds horizontally after the end")
	expect_close(t, after.centre.y, at_end.centre.y, "the centre holds vertically after the end")
}

@(test)
test_zoom_region_at_picks_the_active_region :: proc(t: ^testing.T) {
	timeline := make_timeline(1)
	defer model.timeline_clear(&timeline)
	_, _, none := zoom_region_at(&timeline, 1)
	testing.expect(t, !none, "a timeline without regions has no active region")

	append(&timeline.zoom_regions, model.Zoom_Region{start = 1, end = 2, amount = 2})
	append(&timeline.zoom_regions, model.Zoom_Region{start = 3, end = 4, amount = 3, instant = true})

	_, _, before := zoom_region_at(&timeline, 0.5)
	testing.expect(t, !before, "no region is active well before a region")
	region, index, inside := zoom_region_at(&timeline, 1.5)
	testing.expect(t, inside && index == 0, "the first region owns its span")
	expect_close(t, region.amount, 2, "the active region carries its amount")
	_, _, tail := zoom_region_at(&timeline, 2.5)
	testing.expect(t, !tail, "a region stops owning time at its end")
	_, _, boundary := zoom_region_at(&timeline, 2.0)
	testing.expect(t, boundary, "the endpoint itself is still covered")
	_, _, gap := zoom_region_at(&timeline, 2.9)
	testing.expect(t, !gap, "past the end no region is active")
	_, second_index, second := zoom_region_at(&timeline, 3.5)
	testing.expect(t, second && second_index == 1, "the later region owns its own span")
	_, _, snapped := zoom_region_at(&timeline, 4.1)
	testing.expect(t, !snapped, "an instant region has no glide tail")
}

@(test)
test_zoom_region_at_prefers_the_later_overlap :: proc(t: ^testing.T) {
	timeline := make_timeline(1)
	defer model.timeline_clear(&timeline)
	append(&timeline.zoom_regions, model.Zoom_Region{start = 1, end = 4, amount = 2})
	append(&timeline.zoom_regions, model.Zoom_Region{start = 2, end = 3, amount = 4, instant = true})
	region, index, ok := zoom_region_at(&timeline, 2.5)
	testing.expect(t, ok && index == 1, "the latest-started overlap wins")
	expect_close(t, region.amount, 4, "the winning overlap keeps its amount")
	outside, first, first_ok := zoom_region_at(&timeline, 3.5)
	testing.expect(t, first_ok && first == 0, "the outer region resumes after the inner one ends")
	expect_close(t, outside.amount, 2, "the outer region keeps its amount")
}

@(test)
test_normalized_crop_tracks_the_viewport :: proc(t: ^testing.T) {
	crop, active := normalized_crop(zoom_identity())
	full := crop_source_rect(crop, active, 1920, 1080)
	testing.expect(t, !active, "identity has no crop")
	expect_close(t, f64(full[0]), 0, "identity starts at the left edge")
	expect_close(t, f64(full[1]), 0, "identity starts at the top edge")
	expect_close(t, f64(full[2]), 1920, "identity keeps the full width")
	expect_close(t, f64(full[3]), 1080, "identity keeps the full height")

	view := zoom_identity()
	view.viewport = {x = 0.25, y = 0.1, width = 0.5, height = 0.5}
	crop, active = normalized_crop(view)
	rect := crop_source_rect(crop, active, 1920, 1080)
	testing.expect(t, active, "a partial viewport is a crop")
	expect_close(t, f64(rect[0]), 480, "the source rect follows the viewport x")
	expect_close(t, f64(rect[1]), 108, "the source rect follows the viewport y")
	expect_close(t, f64(rect[2]), 960, "the source rect follows the viewport width")
	expect_close(t, f64(rect[3]), 540, "the source rect follows the viewport height")

	outside := zoom_identity()
	outside.viewport = {x = 0.9, y = -0.2, width = 0.5, height = 0.5}
	crop, active = normalized_crop(outside)
	clamped := crop_source_rect(crop, active, 100, 100)
	expect_close(t, f64(clamped[0]), 50, "a viewport past the right edge clamps in")
	expect_close(t, f64(clamped[1]), 0, "a viewport above the frame clamps down")
	expect_close(t, f64(clamped[2]), 50, "the clamped rect keeps its width")
	expect_close(t, f64(crop_source_rect(crop, active, 0, 0)[2]), 0, "an empty frame stays empty")
}

@(test)
test_zoom_maps_samples_through_clip_speed :: proc(t: ^testing.T) {
	timeline := make_timeline(1)
	defer model.timeline_clear(&timeline)
	track := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, track, 0, 2, 6, 2)
	append(&timeline.sources[0].cursor.samples, cursor.Sample{time = 1, x = 0.1, y = 0.9})
	append(&timeline.sources[0].cursor.samples, cursor.Sample{time = 3, x = 0.8, y = 0.2})
	frame, _ := frame_at(&timeline, 0)
	region := model.Zoom_Region{start = 0, end = 1, amount = 2, instant = true}
	zoom := zoom_timeline_build(&timeline, frame.layers[0], region)
	defer zoom_timeline_destroy(&zoom)

	view := zoom_at(zoom, 0.5)
	expect_close(t, view.centre.x, 0.8, "a source sample maps to output time")
	expect_close(t, view.centre.y, 0.2, "the sample keeps its vertical position")
}

@(test)
test_timeline_max_zoom :: proc(t: ^testing.T) {
	expect_close(t, timeline_max_zoom(nil), 1, "a missing timeline is unzoomed")

	timeline := make_timeline(1)
	defer model.timeline_clear(&timeline)
	expect_close(t, timeline_max_zoom(&timeline), 1, "an empty region list is unzoomed")

	append(&timeline.zoom_regions, model.Zoom_Region{start = 1, end = 1, amount = 3})
	expect_close(t, timeline_max_zoom(&timeline), 1, "a degenerate region is ignored")

	resize(&timeline.zoom_regions, 0)
	append(&timeline.zoom_regions, model.Zoom_Region{start = 1, end = 2, amount = 1.5})
	append(&timeline.zoom_regions, model.Zoom_Region{start = 3, end = 4, amount = 3})
	append(&timeline.zoom_regions, model.Zoom_Region{start = 5, end = 6, amount = 2})
	expect_close(t, timeline_max_zoom(&timeline), 3, "the largest region wins")

	resize(&timeline.zoom_regions, 0)
	append(&timeline.zoom_regions, model.Zoom_Region{start = 1, end = 2, amount = 99})
	expect_close(t, timeline_max_zoom(&timeline), model.MAX_ZOOM_AMOUNT, "an amount clamps to the maximum")
}
