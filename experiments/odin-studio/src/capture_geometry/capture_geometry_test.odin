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
test_area_and_contains :: proc(t: ^testing.T) {
	testing.expectf(t, area(Rect{0, 0, 4, 3}) == 12, "area multiplies width and height")
	testing.expectf(t, area(Rect{0, 0, -4, 3}) == 0, "negative width has no area")
	testing.expectf(t, area(Rect{0, 0, 4, -3}) == 0, "negative height has no area")

	r := Rect{10, 20, 30, 40}
	testing.expectf(t, contains(r, 10, 20), "the top-left corner is inside")
	testing.expectf(t, contains(r, 39, 59), "the last pixel is inside")
	testing.expectf(t, !contains(r, 40, 20), "the right edge is outside")
	testing.expectf(t, !contains(r, 10, 60), "the bottom edge is outside")
	testing.expectf(t, !contains(r, 9, 20), "left of the rect is outside")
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
