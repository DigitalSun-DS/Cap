package capture_geometry

import "core:testing"

@(test)
test_intersect_partial_overlap :: proc(t: ^testing.T) {
	got, ok := intersect(Rect{0, 0, 10, 10}, Rect{5, 5, 10, 10})
	testing.expectf(t, ok, "overlapping rects intersect")
	testing.expectf(t, got == Rect{5, 5, 5, 5}, "the overlap is the shared corner, got %v", got)
}

@(test)
test_intersect_disjoint_is_empty :: proc(t: ^testing.T) {
	got, ok := intersect(Rect{0, 0, 10, 10}, Rect{10, 10, 5, 5})
	testing.expectf(t, !ok, "touching edges do not intersect")
	testing.expectf(t, got == Rect{}, "a miss is the zero rect, got %v", got)
}

@(test)
test_intersect_contained_keeps_inner :: proc(t: ^testing.T) {
	got, ok := intersect(Rect{0, 0, 10, 10}, Rect{2, 3, 4, 5})
	testing.expectf(t, ok, "a contained rect intersects")
	testing.expectf(t, got == Rect{2, 3, 4, 5}, "the inner rect is the overlap, got %v", got)
}

@(test)
test_area_counts_pixels :: proc(t: ^testing.T) {
	testing.expectf(t, area(Rect{0, 0, 4, 3}) == 12, "area multiplies width and height")
	testing.expectf(t, area(Rect{0, 0, -4, 3}) == 0, "negative width has no area")
	testing.expectf(t, area(Rect{0, 0, 4, -3}) == 0, "negative height has no area")
}

@(test)
test_even_truncates_odd_dimensions :: proc(t: ^testing.T) {
	testing.expectf(t, even(Rect{1, 2, 5, 7}) == Rect{1, 2, 4, 6}, "odd w/h round down")
}

@(test)
test_even_is_a_noop_for_even_rects :: proc(t: ^testing.T) {
	testing.expectf(t, even(Rect{2, 4, 6, 8}) == Rect{2, 4, 6, 8}, "even w/h are unchanged")
}

@(test)
test_edges_round_trip :: proc(t: ^testing.T) {
	r := Rect{3, 4, 5, 6}
	testing.expectf(t, edges(r) == Edges{3, 4, 8, 10}, "edges adds the extent to the origin")
	testing.expectf(t, rect(edges(r)) == r, "edges then rect round trips")
	testing.expectf(t, rect(Edges{5, 5, 2, 1}) == Rect{5, 5, 0, 0}, "negative extents clamp to zero")
}

@(test)
test_edges_from_points_normalizes_reversed_drag :: proc(t: ^testing.T) {
	testing.expectf(t, edges_from_points(2, 3, 10, 20) == Edges{2, 3, 10, 20}, "forward drag keeps its points")
	testing.expectf(t, edges_from_points(10, 20, 2, 3) == Edges{2, 3, 10, 20}, "reversed drag is normalized")
}

@(test)
test_edges_clip_to_limit :: proc(t: ^testing.T) {
	testing.expectf(
		t,
		edges_clip(Edges{0, 0, 10, 10}, Edges{2, 3, 8, 9}) == Edges{2, 3, 8, 9},
		"a larger limit keeps the original edges",
	)
	outside := edges_clip(Edges{0, 0, 5, 5}, Edges{10, 10, 20, 20})
	testing.expectf(t, outside == Edges{10, 10, 5, 5}, "a disjoint limit flips the edges, got %v", outside)
	testing.expectf(t, edges_empty(outside), "a disjoint clip is empty")
}

@(test)
test_edges_union_covers_both :: proc(t: ^testing.T) {
	got := edges_union(Edges{0, 0, 4, 4}, Edges{2, 2, 8, 6})
	testing.expectf(t, got == Edges{0, 0, 8, 6}, "the union spans both inputs, got %v", got)
}

@(test)
test_edges_expand_adds_margin :: proc(t: ^testing.T) {
	got := edges_expand(Edges{2, 3, 5, 7}, 2)
	testing.expectf(t, got == Edges{0, 1, 7, 9}, "the margin grows every side, got %v", got)
}

@(test)
test_edges_empty_cases :: proc(t: ^testing.T) {
	testing.expectf(t, edges_empty({}), "the zero edges are empty")
	testing.expectf(t, !edges_empty(Edges{0, 0, 1, 1}), "a one-pixel box is not empty")
	testing.expectf(t, edges_empty(Edges{5, 5, 5, 8}), "a zero-width box is empty")
	testing.expectf(t, edges_empty(Edges{5, 5, 8, 5}), "a zero-height box is empty")
}

@(test)
test_crop_display_uses_full_output :: proc(t: ^testing.T) {
	crop, ok := crop_display(Rect{100, 200, 1920, 1080})
	testing.expectf(t, ok, "a full display crops")
	testing.expectf(t, crop == Rect{0, 0, 1920, 1080}, "the crop is local and even, got %v", crop)

	odd, odd_ok := crop_display(Rect{100, 200, 101, 99})
	testing.expectf(t, odd_ok, "an odd display still crops")
	testing.expectf(t, odd == Rect{0, 0, 100, 98}, "odd dimensions round down, got %v", odd)

	_, tiny_ok := crop_display(Rect{0, 0, 1, 1})
	testing.expectf(t, !tiny_ok, "a sub-2px display cannot be cropped")
}

@(test)
test_crop_to_display_translates_to_local :: proc(t: ^testing.T) {
	crop, ok := crop_to_display(Rect{110, 220, 200, 100}, Rect{100, 200, 1920, 1080})
	testing.expectf(t, ok, "a selected area on the display crops")
	testing.expectf(t, crop == Rect{10, 20, 200, 100}, "the crop is display-local, got %v", crop)
}

@(test)
test_crop_to_display_clips_to_display :: proc(t: ^testing.T) {
	crop, ok := crop_to_display(Rect{90, 190, 60, 60}, Rect{100, 200, 1920, 1080})
	testing.expectf(t, ok, "a straddling selection crops")
	testing.expectf(t, crop == Rect{0, 0, 50, 50}, "the part outside the display is clipped, got %v", crop)
}

@(test)
test_crop_to_display_rejects_sub_two_pixels :: proc(t: ^testing.T) {
	_, ok := crop_to_display(Rect{100, 200, 1, 100}, Rect{100, 200, 1920, 1080})
	testing.expectf(t, !ok, "a 1px wide selection is rejected")

	_, thin_ok := crop_to_display(Rect{100, 200, 100, 1}, Rect{100, 200, 1920, 1080})
	testing.expectf(t, !thin_ok, "a 1px tall selection is rejected")

	_, miss_ok := crop_to_display(Rect{5000, 5000, 100, 100}, Rect{100, 200, 1920, 1080})
	testing.expectf(t, !miss_ok, "a selection off the display is rejected")
}

@(test)
test_best_overlap_picks_largest_area :: proc(t: ^testing.T) {
	rects := []Rect {
		{0, 0, 10, 10},
		{20, 0, 10, 10},
	}
	index, ok := best_overlap(rects, Rect{18, 0, 10, 10})
	testing.expectf(t, ok, "an overlapping target is found")
	testing.expectf(t, index == 1, "the larger overlap wins, got %d", index)
}

@(test)
test_best_overlap_reports_none :: proc(t: ^testing.T) {
	rects := []Rect{{0, 0, 10, 10}}
	index, ok := best_overlap(rects, Rect{20, 20, 5, 5})
	testing.expectf(t, !ok, "a disjoint target has no overlap")
	testing.expectf(t, index == -1, "a miss reports index -1, got %d", index)
}

@(test)
test_best_overlap_tie_keeps_first :: proc(t: ^testing.T) {
	rects := []Rect {
		{0, 0, 10, 10},
		{0, 0, 10, 10},
	}
	index, ok := best_overlap(rects, Rect{0, 0, 10, 10})
	testing.expectf(t, ok, "the tie still overlaps")
	testing.expectf(t, index == 0, "a tie keeps the first rect, got %d", index)
}

scale_source :: proc() -> [16]u8 {
	return {
		255, 0, 0, 255,
		0, 255, 0, 255,
		0, 0, 255, 255,
		255, 255, 255, 255,
	}
}

@(test)
test_scale_fit_letterboxes_tall_output :: proc(t: ^testing.T) {
	src := scale_source()
	dst := make([]u8, 4 * 8 * 4)
	defer delete(dst)
	scale_fit_rgba(src[:], 2, 2, dst, 4, 8)

	testing.expectf(t, dst[3] == 0, "the top row is zero alpha, got %d", dst[3])
	testing.expectf(t, dst[(7 * 4 + 3) * 4 + 3] == 0, "the bottom row is zero alpha")
	testing.expectf(
		t,
		dst[(4 * 4 + 2) * 4 + 3] == 255,
		"the interior alpha is opaque, got %d",
		dst[(4 * 4 + 2) * 4 + 3],
	)
}

@(test)
test_scale_fit_pillarboxes_wide_output :: proc(t: ^testing.T) {
	src := scale_source()
	dst := make([]u8, 8 * 4 * 4)
	defer delete(dst)
	scale_fit_rgba(src[:], 2, 2, dst, 8, 4)

	testing.expectf(t, dst[(1 * 8 + 0) * 4 + 3] == 0, "the left border is zero alpha")
	testing.expectf(t, dst[(1 * 8 + 7) * 4 + 3] == 0, "the right border is zero alpha")
	testing.expectf(
		t,
		dst[(1 * 8 + 2) * 4 + 3] == 255,
		"the interior alpha is opaque, got %d",
		dst[(1 * 8 + 2) * 4 + 3],
	)
}

@(test)
test_scale_fit_one_to_one_copies_channels :: proc(t: ^testing.T) {
	src := [8]u8 {
		10, 20, 30, 40,
		50, 60, 70, 80,
	}
	dst: [8]u8
	scale_fit_rgba(src[:], 2, 1, dst[:], 2, 1)
	testing.expectf(t, dst == src, "a 1:1 copy preserves every channel, got %v", dst)
}

@(test)
test_area_handle_hit_corners_and_misses :: proc(t: ^testing.T) {
	s := Edges{10, 10, 110, 60}
	corners := [4][2]int{{10, 10}, {109, 10}, {10, 59}, {109, 59}}
	for c in corners {
		testing.expectf(t, area_handle_hit(s, c[0], c[1], 4), "corner %v is a handle", c)
		testing.expectf(t, area_handle_hit(s, c[0] + 3, c[1] + 3, 4), "the handle reaches +3 from %v", c)
		testing.expectf(t, area_handle_hit(s, c[0] - 4, c[1] - 4, 4), "the handle reaches -4 from %v", c)
		testing.expectf(t, !area_handle_hit(s, c[0] + 4, c[1], 4), "the handle ends at +3 from %v", c)
		testing.expectf(t, !area_handle_hit(s, c[0] - 5, c[1], 4), "the handle ends at -4 from %v", c)
	}
	testing.expectf(t, !area_handle_hit(s, 60, 35, 4), "the selection centre is not a handle")
	testing.expectf(t, !area_handle_hit(s, 60, 10, 4), "a top edge midpoint is not a handle")
}

@(test)
test_area_label_rect_below_selection :: proc(t: ^testing.T) {
	got := area_label_rect(Edges{10, 10, 210, 60}, 50, 20, 400, 300)
	testing.expectf(t, got == Edges{10, 66, 76, 94}, "the label sits below a top selection, got %v", got)
}

@(test)
test_area_label_rect_above_selection :: proc(t: ^testing.T) {
	got := area_label_rect(Edges{100, 250, 300, 290}, 50, 20, 400, 300)
	testing.expectf(t, got == Edges{100, 216, 166, 244}, "the label sits above a bottom selection, got %v", got)
}

@(test)
test_area_label_rect_falls_back_to_selection_top :: proc(t: ^testing.T) {
	got := area_label_rect(Edges{100, 10, 300, 290}, 50, 20, 400, 300)
	testing.expectf(
		t,
		got == Edges{100, 16, 166, 44},
		"an overflowing below label moves inside the selection top, got %v",
		got,
	)
}

@(test)
test_area_label_rect_clamps_horizontally :: proc(t: ^testing.T) {
	right := area_label_rect(Edges{380, 100, 395, 200}, 50, 20, 400, 300)
	testing.expectf(t, right == Edges{332, 66, 398, 94}, "a right-edge label is pulled inside, got %v", right)
	left := area_label_rect(Edges{0, 100, 40, 200}, 50, 20, 400, 300)
	testing.expectf(t, left == Edges{2, 66, 68, 94}, "a left-edge label is pushed inside, got %v", left)
}

@(test)
test_area_label_rect_exact_fit :: proc(t: ^testing.T) {
	got := area_label_rect(Edges{2, 2, 40, 4}, 50, 20, 70, 32)
	testing.expectf(t, got == Edges{2, 2, 68, 30}, "a label that exactly fits is not clamped, got %v", got)
}

@(test)
test_area_label_rect_empty_selection :: proc(t: ^testing.T) {
	testing.expectf(t, area_label_rect({}, 50, 20, 400, 300) == Edges{}, "an empty selection has no label")
}

@(test)
test_area_selection_from_drag_normalizes_directions :: proc(t: ^testing.T) {
	drags := [][4]int {
		{10, 20, 110, 80},
		{110, 80, 10, 20},
		{110, 20, 10, 80},
		{10, 80, 110, 20},
	}
	for d in drags {
		got := area_selection_from_drag(d[0], d[1], d[2], d[3], 400, 300)
		testing.expectf(t, area_selection_valid(got), "drag %v is a valid selection", d)
		testing.expectf(t, got == Edges{10, 20, 110, 80}, "drag %v normalizes, got %v", d, got)
	}
}

@(test)
test_area_selection_from_drag_clips_to_frame :: proc(t: ^testing.T) {
	got := area_selection_from_drag(-10, -20, 450, 350, 400, 300)
	testing.expectf(t, area_selection_valid(got), "a clipped selection that is still large enough is valid")
	testing.expectf(t, got == Edges{0, 0, 400, 300}, "the drag is clipped to the frame, got %v", got)
}

@(test)
test_area_selection_from_drag_enforces_min_size :: proc(t: ^testing.T) {
	short_w := area_selection_from_drag(10, 10, 17, 18, 400, 300)
	testing.expectf(t, !area_selection_valid(short_w), "a 7px wide drag is rejected")
	short_h := area_selection_from_drag(10, 10, 18, 17, 400, 300)
	testing.expectf(t, !area_selection_valid(short_h), "a 7px tall drag is rejected")
	clipped_short := area_selection_from_drag(399, 10, 450, 20, 400, 300)
	testing.expectf(t, !area_selection_valid(clipped_short), "a drag clipped below the minimum is rejected")

	got := area_selection_from_drag(10, 10, 18, 18, 400, 300)
	testing.expectf(t, area_selection_valid(got), "an 8px drag is accepted")
	testing.expectf(t, got == Edges{10, 10, 18, 18}, "the accepted drag keeps its edges, got %v", got)
}

@(test)
test_edges_translate_by_origin :: proc(t: ^testing.T) {
	testing.expectf(
		t,
		edges_translate(Edges{10, 20, 30, 40}, 100, 200) == Edges{110, 220, 130, 240},
		"a positive origin is added",
	)
	testing.expectf(
		t,
		edges_translate(Edges{10, 20, 30, 40}, -1920, -50) == Edges{-1910, -30, -1890, -10},
		"a negative origin is added",
	)
}

@(test)
test_edges_include_accumulates_dirty_regions :: proc(t: ^testing.T) {
	dirty: Edges
	edges_include(&dirty, {})
	testing.expectf(t, edges_empty(dirty), "an empty rect does not seed the dirty region")

	edges_include(&dirty, Edges{10, 10, 20, 20})
	testing.expectf(t, dirty == Edges{10, 10, 20, 20}, "the first rect seeds the dirty region, got %v", dirty)

	edges_include(&dirty, Edges{15, 5, 25, 15})
	testing.expectf(t, dirty == Edges{10, 5, 25, 20}, "an overlapping rect is unioned, got %v", dirty)

	edges_include(&dirty, Edges{40, 40, 50, 50})
	testing.expectf(t, dirty == Edges{10, 5, 50, 50}, "a disjoint rect extends the bounds, got %v", dirty)

	edges_include(&dirty, Edges{12, 12, 18, 18})
	testing.expectf(t, dirty == Edges{10, 5, 50, 50}, "a contained rect does not change the bounds, got %v", dirty)
}
