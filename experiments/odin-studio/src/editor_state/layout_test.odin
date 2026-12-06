package editor_state

import "core:testing"

import "../model"

layout_x :: proc(view: View, seconds: f64, region: f32) -> f32 {
	return x_at(view, seconds, region - TIMELINE_INSET * 2) + TIMELINE_INSET + HEADER_WIDTH
}

@(test)
test_clamp_timeline_height :: proc(t: ^testing.T) {
	testing.expect_value(t, clamp_timeline_height(0, 160, 120, 400), 160)
	testing.expect_value(t, clamp_timeline_height(80, 160, 120, 400), 120)
	testing.expect_value(t, clamp_timeline_height(240, 160, 120, 400), 240)
	testing.expect_value(t, clamp_timeline_height(900, 160, 120, 400), 400)
	testing.expect_value(t, clamp_timeline_height(240, 160, 120, 0), 120)
}

make_layout :: proc(row_top, row_height: f32) -> Layout {
	zoom_top := min(RULER_HEIGHT, row_top)
	return {
		row_top = row_top,
		row_height = row_height,
		header_width = HEADER_WIDTH,
		zoom_top = zoom_top,
		zoom_height = max(row_top - zoom_top - ZOOM_GAP, 0),
	}
}

move_timeline :: proc() -> model.Timeline {
	timeline := three_clips()
	source := model.timeline_add_source(&timeline, "b.mp4", 20, 1920, 1080, 30, .Present)
	second := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(second, source, 0, 4, 1)
	audio := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Audio))
	_ = model.track_add_clip(audio, source, 0, 6, 1)
	return timeline
}

@(test)
test_fit_layout_scales_rows_into_the_height :: proc(t: ^testing.T) {
	one := fit_layout(120, 1)
	testing.expect(t, one.header_width == HEADER_WIDTH, "fit keeps the header width")
	testing.expect(t, one.zoom_top == RULER_HEIGHT, "the zoom lane starts under the ruler")
	testing.expect(t, one.row_top == RULER_HEIGHT + one.row_height + ZOOM_GAP, "the rows start under the zoom lane")
	testing.expect(t, one.row_height == TRACK_ROW_MAX, "a single lane takes the maximum row")
	testing.expect(t, one.zoom_height == one.row_height, "the zoom lane matches a track row")

	three := fit_layout(120, 3)
	testing.expect(t, three.row_height > TRACK_ROW_MIN && three.row_height < TRACK_ROW_MAX, "three lanes fit between the bounds")
	testing.expect(t, three.zoom_height == three.row_height, "three rows keep the lane equal")
	testing.expect(t, three.row_top + three.row_height * 3 <= 120, "three lanes stay inside the height")

	four := fit_layout(100, 4)
	testing.expect(t, four.row_height == TRACK_ROW_MIN, "four lanes use the minimum row")

	tiny := fit_layout(40, 4)
	testing.expect(t, tiny.row_height == TRACK_ROW_MIN, "a short timeline still uses the minimum row")

	empty := fit_layout(120, 0)
	testing.expect(t, empty.row_height == TRACK_ROW_MAX, "no tracks still produce a usable row")
}

@(test)
test_fit_layout_keeps_lane_equal_and_clamps :: proc(t: ^testing.T) {
	layout := fit_layout(160, 20)
	testing.expect(t, layout.zoom_height == layout.row_height, "many tracks keep the lane equal to a row")
	testing.expect(t, layout.row_height == TRACK_ROW_MIN, "many tracks clamp to the minimum row")
}

@(test)
test_surface_hit_uses_fit_layout :: proc(t: ^testing.T) {
	timeline := three_clips()
	defer model.timeline_clear(&timeline)
	layout := fit_layout(160, 3)
	view := make_view(0, 20)
	width := f32(800)
	region := width - HEADER_WIDTH

	ruler := surface_hit(&timeline, layout, view, 400, layout.zoom_top * 0.5, width)
	testing.expect(t, ruler.surface == .Ruler, "the fitted ruler is above the zoom lane")

	lane := surface_hit(&timeline, layout, view, 400, layout.zoom_top + layout.zoom_height * 0.5, width)
	testing.expect(t, lane.surface == .Zoom, "the fitted zoom lane sits under the ruler")

	row_y := layout.row_top + layout.row_height * 0.5
	header := surface_hit(&timeline, layout, view, 20, row_y, width)
	testing.expect(t, header.surface == .Header && header.track == 0, "the fitted first row is a header")

	clip := surface_hit(&timeline, layout, view, layout_x(view, 1, region), row_y, width)
	testing.expect(t, clip.surface == .Track && clip.track == 0, "the fitted first row is a clip area")
}

@(test)
test_track_row_at_maps_rows_and_rejects_outside :: proc(t: ^testing.T) {
	layout := make_layout(40, 30)
	testing.expect(t, layout.header_width == HEADER_WIDTH, "a layout starts with the header width")
	testing.expect(t, track_row_at(layout, 39, 3) == -1, "above the first row is no row")
	testing.expect(t, track_row_at(layout, 40, 3) == 0, "the row top is the first row")
	testing.expect(t, track_row_at(layout, 69.5, 3) == 0, "the first row ends at its height")
	testing.expect(t, track_row_at(layout, 70, 3) == 1, "the second row starts after the height")
	testing.expect(t, track_row_at(layout, 130, 3) == -1, "below the last row is no row")
	testing.expect(t, track_row_at(layout, 40, 0) == -1, "no tracks have no rows")
	testing.expect(t, track_row_at(layout, 40, -1) == -1, "a negative count has no rows")

	flat := make_layout(10, 0)
	testing.expect(t, track_row_at(flat, 10, 2) == 0, "a zero height still maps its row top")
	testing.expect(t, track_row_at(flat, 500, 2) == -1, "a zero height invents no rows below")
}

@(test)
test_header_part_splits_labels_and_buttons :: proc(t: ^testing.T) {
	layout := make_layout(0, 30)
	locked_x := HEADER_WIDTH - 5 - 9
	toggle_x := HEADER_WIDTH - 5 - 18 - 3 - 9
	gain_x := HEADER_WIDTH - 5 - 18 - 3 - 18 - 3 - 36

	testing.expect(t, header_part(0, .Media, layout) == .Label, "a media header starts with its label")
	testing.expect(t, header_part(70, .Media, layout) == .Label, "media has no gain button")
	testing.expect(t, header_part(toggle_x, .Media, layout) == .Hidden, "the toggle left of lock hides a media track")
	testing.expect(t, header_part(locked_x, .Media, layout) == .Locked, "the rightmost button locks the track")
	testing.expect(t, header_part(HEADER_WIDTH - 1, .Media, layout) == .None, "the right padding is no part")
	testing.expect(t, header_part(-1, .Media, layout) == .None, "left of the header is no part")
	testing.expect(t, header_part(HEADER_WIDTH + 1, .Media, layout) == .None, "right of the header is no part")

	testing.expect(t, header_part(0, .Audio, layout) == .Label, "an audio header starts with its label")
	testing.expect(t, header_part(gain_x - 1, .Audio, layout) == .Label, "the label ends at the gain button")
	testing.expect(t, header_part(gain_x, .Audio, layout) == .Gain, "the gain button sits left of mute")
	testing.expect(t, header_part(gain_x + 35, .Audio, layout) == .Gain, "the gain button is wide")
	testing.expect(t, header_part(gain_x + 36, .Audio, layout) == .None, "the gap after gain is no part")
	testing.expect(t, header_part(toggle_x, .Audio, layout) == .Mute, "the toggle left of lock mutes an audio track")
	testing.expect(t, header_part(locked_x, .Audio, layout) == .Locked, "audio locks in the same place")
}

@(test)
test_header_zone_draws_where_header_part_hits :: proc(t: ^testing.T) {
	layout := make_layout(0, 30)

	for part in ([]Track_Part{.Label, .Hidden, .Locked}) {
		zone := header_zone(part, .Media, layout)
		testing.expect(t, zone.width > 0, "a media zone has width")
		testing.expect(t, header_part(zone.x + zone.width / 2, .Media, layout) == part, "the media zone center hits its part")
	}
	for part in ([]Track_Part{.Label, .Gain, .Mute, .Locked}) {
		zone := header_zone(part, .Audio, layout)
		testing.expect(t, zone.width > 0, "an audio zone has width")
		testing.expect(t, header_part(zone.x + zone.width / 2, .Audio, layout) == part, "the audio zone center hits its part")
	}

	testing.expect(t, header_zone(.Label, .Media, layout).x == 0, "the label starts at the header's left edge")
	testing.expect(t, header_zone(.Locked, .Media, layout).x == HEADER_WIDTH - 5 - 18, "lock sits inside the right padding")
	testing.expect(t, header_zone(.Gain, .Audio, layout).width == 36, "gain is thirty-six pixels wide")
	testing.expect(t, header_zone(.Gain, .Media, layout).width == 0, "media has no gain zone")
	testing.expect(t, header_zone(.Mute, .Media, layout).width == 0, "media has no mute zone")
	testing.expect(t, header_zone(.None, .Media, layout) == Header_Zone{}, "no part has no zone")
}

@(test)
test_surface_hit_classifies_ruler_header_and_tracks :: proc(t: ^testing.T) {
	timeline := three_clips()
	defer model.timeline_clear(&timeline)
	layout := make_layout(30, 30)
	view := make_view(0, 20)
	width := f32(800)
	region := width - HEADER_WIDTH

	ruler := surface_hit(&timeline, layout, view, 400, 4, width)
	testing.expect(t, ruler.surface == .Ruler, "above the zoom lane is the ruler")

	lane := surface_hit(&timeline, layout, view, 400, 27, width)
	testing.expect(t, lane.surface == .Zoom, "the band below the ruler is the zoom lane")

	label := surface_hit(&timeline, layout, view, 20, 45, width)
	testing.expect(t, label.surface == .Header && label.track == 0, "the header names its track")
	testing.expect(t, label.part == .Label, "the left header region is the label")

	locked := surface_hit(&timeline, layout, view, HEADER_WIDTH - 5 - 9, 45, width)
	testing.expect(t, locked.surface == .Header && locked.part == .Locked, "the rightmost header button is locked")

	edge := surface_hit(&timeline, layout, view, layout_x(view, 0, region), 45, width)
	testing.expect(t, edge.surface == .Track && edge.track == 0, "a row is a track")
	testing.expect(t, edge.clip == 0 && edge.edge == -1, "the first clip start edge wins")

	body := surface_hit(&timeline, layout, view, layout_x(view, 1, region), 45, width)
	testing.expect(t, body.clip == 0 && body.edge == 0, "the middle of a clip is its body")

	empty := surface_hit(&timeline, layout, view, layout_x(view, 15, region), 45, width)
	testing.expect(t, empty.surface == .Track && empty.clip == -1, "empty space is still the track")

	testing.expect(t, surface_hit(nil, layout, view, 20, 45, width).surface == .None, "no timeline is no surface")
	empty_timeline: model.Timeline
	testing.expect(t, surface_hit(&empty_timeline, layout, view, 20, 45, width).surface == .None, "an empty timeline is no surface")
	testing.expect(t, surface_hit(&timeline, layout, view, -1, 45, width).surface == .None, "left of the panel is no surface")
	testing.expect(t, surface_hit(&timeline, layout, view, width + 1, 45, width).surface == .None, "right of the panel is no surface")
	testing.expect(t, surface_hit(&timeline, layout, view, 20, 200, width).surface == .None, "below the rows is no surface")
}

@(test)
test_snap_time_prefers_zero_playhead_and_clip_edges :: proc(t: ^testing.T) {
	timeline := three_clips()
	defer model.timeline_clear(&timeline)
	view := make_view(0, 10)
	width := f32(400)

	zero := snap_time(&timeline, view, width, 0.1, 50, -1, -1)
	testing.expect(t, zero.hit, "a near-zero drop snaps to zero")
	expect_near(t, zero.time, 0, "zero is the snapped time")

	playhead := snap_time(&timeline, view, width, 5.1, 5, -1, -1)
	testing.expect(t, playhead.hit, "a near-playhead drop snaps to the playhead")
	expect_near(t, playhead.time, 5, "the playhead is the snapped time")

	edge := snap_time(&timeline, view, width, 2.1, 50, -1, -1)
	testing.expect(t, edge.hit, "a near clip edge snaps")
	expect_near(t, edge.time, 2, "the clip edge is the snapped time")

	free := snap_time(&timeline, view, width, 4.5, 50, -1, -1)
	testing.expect(t, !free.hit, "a drop beyond the threshold does not snap")
	expect_near(t, free.time, 4.5, "an unsnapped drop keeps its time")
}

@(test)
test_snap_time_ignores_the_dragged_clip :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	source := model.timeline_add_source(&timeline, "a.mp4", 20, 1920, 1080, 30, .Absent)
	track := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(track, source, 0, 2, 1)

	view := make_view(0, 10)
	width := f32(400)
	candidate := 2.1

	self := snap_time(&timeline, view, width, candidate, 50, -1, -1)
	testing.expect(t, self.hit, "a clip end snaps while it is not ignored")
	expect_near(t, self.time, 2, "the clip end is the snapped time")

	ignored := snap_time(&timeline, view, width, candidate, 50, 0, 0)
	testing.expect(t, !ignored.hit, "the dragged clip does not snap to itself")
	expect_near(t, ignored.time, candidate, "an ignored clip keeps the drop time")
}

@(test)
test_drop_slot_counts_centers_before_the_time :: proc(t: ^testing.T) {
	timeline := three_clips()
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)

	testing.expect(t, drop_slot(track, 0.5) == 0, "before every center is the front")
	testing.expect(t, drop_slot(track, 3) == 1, "between the first two centers is the middle")
	testing.expect(t, drop_slot(track, 100) == 3, "past every center is the end")
	testing.expect(t, drop_slot(nil, 3) == 0, "no track has no clips")
}

@(test)
test_move_session_reorders_forward_and_backward :: proc(t: ^testing.T) {
	timeline := move_timeline()
	defer model.timeline_clear(&timeline)
	layout := make_layout(0, 30)
	view := make_view(0, 10)
	width := f32(800)
	region := width - HEADER_WIDTH

	forward := move_begin(0, 0, f64(layout_x(view, 0, region)), 0)
	testing.expect(t, forward.active && forward.target_track == 0 && forward.slot == 0, "a move starts on its clip")
	expect_near(t, forward.time, 0, "a move starts at its time")
	testing.expect(t, move_update(&forward, &timeline, layout, view, layout_x(view, 6, region), 15, width, 50), "dragging forward changes the slot")
	expect_near(t, forward.time, 6, "the drop time follows the pointer")
	destination_track, destination_clip := move_destination(forward)
	testing.expect(t, destination_track == 0 && destination_clip == 1, "dropping after its own slot subtracts one")
	testing.expect(t, move_end(&forward) == .Commit, "a forward drag commits")
	testing.expect(t, !forward.active, "committing ends the move")

	backward := move_begin(0, 2, f64(layout_x(view, 6, region)), 6)
	testing.expect(t, move_update(&backward, &timeline, layout, view, layout_x(view, 0, region), 15, width, 50), "dragging backward changes the slot")
	destination_track, destination_clip = move_destination(backward)
	testing.expect(t, destination_track == 0 && destination_clip == 0, "dropping before its own slot keeps the index")
	testing.expect(t, move_end(&backward) == .Commit, "a backward drag commits")
}

@(test)
test_move_session_crosses_tracks_and_ignores_other_kinds :: proc(t: ^testing.T) {
	timeline := move_timeline()
	defer model.timeline_clear(&timeline)
	layout := make_layout(0, 30)
	view := make_view(0, 10)
	width := f32(800)
	region := width - HEADER_WIDTH
	origin_x := layout_x(view, 0, region)

	cross := move_begin(0, 0, f64(origin_x), 0)
	testing.expect(t, move_update(&cross, &timeline, layout, view, layout_x(view, 5, region), 45, width, 50), "dropping on another media row changes the target")
	destination_track, destination_clip := move_destination(cross)
	testing.expect(t, destination_track == 1 && destination_clip == 1, "a cross-track drop keeps the insertion slot")
	testing.expect(t, move_end(&cross) == .Commit, "a cross-track drag commits")

	model.timeline_track(&timeline, 1).locked = true
	locked := move_begin(0, 0, f64(origin_x), 0)
	testing.expect(t, move_update(&locked, &timeline, layout, view, layout_x(view, 5, region), 45, width, 50), "a locked media row still updates the source slot")
	testing.expect(t, locked.target_track == 0, "a locked media row does not accept the clip")
	_ = move_end(&locked)
	model.timeline_track(&timeline, 1).locked = false

	mismatch := move_begin(0, 0, f64(origin_x), 0)
	testing.expect(t, move_update(&mismatch, &timeline, layout, view, layout_x(view, 5, region), 75, width, 50), "an audio row still updates the slot")
	testing.expect(t, mismatch.target_track == 0, "an audio row does not accept a media clip")
	testing.expect(t, move_end(&mismatch) == .Commit, "the rejected track still commits its slot move")
}

@(test)
test_move_session_click_and_slop :: proc(t: ^testing.T) {
	timeline := move_timeline()
	defer model.timeline_clear(&timeline)
	layout := make_layout(0, 30)
	view := make_view(0, 10)
	width := f32(800)
	region := width - HEADER_WIDTH
	origin_x := layout_x(view, 0, region)

	click := move_begin(0, 0, f64(origin_x), 0)
	testing.expect(t, !move_update(&click, &timeline, layout, view, origin_x, 15, width, 50), "a still press changes nothing")
	testing.expect(t, move_end(&click) == .Click, "a still press is a click")
	testing.expect(t, !move_update(&click, &timeline, layout, view, origin_x, 15, width, 50), "an ended move ignores updates")
	testing.expect(t, move_end(&click) == .None, "an ended move has no second outcome")

	slop := move_begin(0, 0, f64(origin_x), 0)
	testing.expect(t, !move_update(&slop, &timeline, layout, view, origin_x + MOVE_SLOP, 15, width, 50), "a press within the slop has not moved")
	testing.expect(t, !slop.moved, "the slop keeps the session still")
	testing.expect(t, move_update(&slop, &timeline, layout, view, origin_x + MOVE_SLOP + 1, 15, width, 50), "a press past the slop moves")
	testing.expect(t, move_end(&slop) == .Commit, "a moved session commits")

	slide := move_begin(0, 0, f64(origin_x), 0)
	testing.expect(t, move_update(&slide, &timeline, layout, view, origin_x + 10, 15, width, 50), "moving inside a slot updates the drop time")
	testing.expect(t, slide.slot == 0, "the slide keeps the slot")
	_ = move_end(&slide)
}

@(test)
test_track_drag_reorders_and_clicks :: proc(t: ^testing.T) {
	layout := make_layout(0, 30)

	click := track_drag_begin(0, 10)
	testing.expect(t, click.active && click.from == 0 && click.target == 0, "a drag starts on its row")
	testing.expect(t, !track_drag_update(&click, layout, 12, 3), "a still press changes nothing")
	testing.expect(t, !track_drag_update(&click, layout, 10 + MOVE_SLOP, 3), "a press within the slop has not moved")
	testing.expect(t, track_drag_end(&click) == .Click, "a still press is a click")
	testing.expect(t, !click.active, "the click ends the drag")

	drag := track_drag_begin(0, 10)
	testing.expect(t, track_drag_update(&drag, layout, 70, 3), "dragging down changes the target")
	testing.expect(t, drag.target == 2 && drag.moved, "the third row is the target")
	testing.expect(t, !track_drag_update(&drag, layout, 70, 3), "a repeat update changes nothing")
	testing.expect(t, track_drag_end(&drag) == .Commit, "a real drag commits")

	clamped := track_drag_begin(2, 10)
	testing.expect(t, track_drag_update(&clamped, layout, -50, 3), "dragging above the rows changes the target")
	testing.expect(t, clamped.target == 0, "the target clamps to the first row")
	testing.expect(t, track_drag_end(&clamped) == .Commit, "a clamped drag commits")

	empty := track_drag_begin(0, 10)
	testing.expect(t, !track_drag_update(&empty, layout, 70, 0), "an empty timeline has no rows")
	testing.expect(t, track_drag_end(&empty) == .Click, "an empty drag is a click")

	inactive: Track_Drag_Session
	testing.expect(t, track_drag_end(&inactive) == .None, "an inactive drag has no outcome")
}
