package keyframe

import "core:testing"

import "../window"

@(test)
test_empty_table :: proc(t: ^testing.T) {
	index: Index
	defer destroy(&index)
	configure(&index, 8)
	testing.expect_value(t, count(&index), 0)
	_, found := keyframe_at_or_before(&index, 100)
	testing.expect(t, !found, "an empty table knows no keyframe")
	testing.expect(t, !same_gop(&index, 10, 20), "an empty table claims no GOP")
	testing.expect(t, !gop_keyframe_in(&index, 15, 0, 100), "an empty table holds no keyframe")
	testing.expect(t, !forward_same_gop(&index, 10, 20), "an empty table cannot justify a forward read")
}

@(test)
test_dedupe :: proc(t: ^testing.T) {
	index: Index
	defer destroy(&index)
	configure(&index, 8)
	testing.expect(t, record(&index, 100), "the first stamp is recorded")
	testing.expect(t, !record(&index, 100), "a duplicate is refused")
	testing.expect_value(t, count(&index), 1)
	testing.expect(t, contains(&index, 100), "the stamp is present")
	testing.expect(t, !contains(&index, 101), "a missing stamp is absent")
}

@(test)
test_out_of_order_insert :: proc(t: ^testing.T) {
	index: Index
	defer destroy(&index)
	configure(&index, 8)
	record(&index, 300)
	record(&index, 100)
	record(&index, 200)
	testing.expect_value(t, count(&index), 3)
	testing.expect_value(t, index.stamps[0], 100)
	testing.expect_value(t, index.stamps[1], 200)
	testing.expect_value(t, index.stamps[2], 300)
}

@(test)
test_before_first_keyframe :: proc(t: ^testing.T) {
	index: Index
	defer destroy(&index)
	configure(&index, 8)
	record(&index, 100)
	record(&index, 200)
	_, found := keyframe_at_or_before(&index, 50)
	testing.expect(t, !found, "nothing precedes the first keyframe")
	span := gop_span(&index, 50)
	testing.expect(t, !span.has_start, "the span before the first keyframe has no start")
	testing.expect(t, !same_gop(&index, 50, 60), "an unknown region is not claimed")
}

@(test)
test_exactly_on_keyframe :: proc(t: ^testing.T) {
	index: Index
	defer destroy(&index)
	configure(&index, 8)
	record(&index, 100)
	record(&index, 200)
	stamp, found := keyframe_at_or_before(&index, 100)
	testing.expect(t, found)
	testing.expect_value(t, stamp, 100)
	span := gop_span(&index, 100)
	testing.expect_value(t, span.start, 100)
	testing.expect_value(t, span.end, 200)
	testing.expect(t, span.has_end)
}

@(test)
test_between_keyframes :: proc(t: ^testing.T) {
	index: Index
	defer destroy(&index)
	configure(&index, 8)
	record(&index, 100)
	record(&index, 200)
	stamp, found := keyframe_at_or_before(&index, 150)
	testing.expect(t, found)
	testing.expect_value(t, stamp, 100)
	span := gop_span(&index, 150)
	testing.expect_value(t, span.start, 100)
	testing.expect_value(t, span.end, 200)
}

@(test)
test_span_bounds :: proc(t: ^testing.T) {
	index: Index
	defer destroy(&index)
	configure(&index, 8)
	record(&index, 100)
	record(&index, 200)
	span := gop_span(&index, 250)
	testing.expect_value(t, span.start, 200)
	testing.expect(t, span.has_start)
	testing.expect(t, !span.has_end, "the trailing GOP has no known end")
	testing.expect(t, !same_gop(&index, 250, 999), "the trailing GOP is never claimed")
}

@(test)
test_previous_gop_span :: proc(t: ^testing.T) {
	index: Index
	defer destroy(&index)
	configure(&index, 8)
	record(&index, 100)
	record(&index, 200)
	record(&index, 300)

	span := previous_gop_span(&index, 250)
	testing.expect(t, span.has_start, "a middle GOP has a previous span")
	testing.expect(t, span.has_end, "the previous span ends at the GOP start")
	testing.expect_value(t, span.start, 100)
	testing.expect_value(t, span.end, 200)

	span = previous_gop_span(&index, 200)
	testing.expect_value(t, span.start, 100)
	testing.expect_value(t, span.end, 200)
	testing.expect(t, span.has_end)

	span = previous_gop_span(&index, 150)
	testing.expect(t, !span.has_start, "the first GOP has no previous span")
	testing.expect(t, !span.has_end)

	span = previous_gop_span(&index, 50)
	testing.expect(t, !span.has_start, "nothing precedes the first keyframe")
	testing.expect(t, !span.has_end)
}

@(test)
test_previous_gop_span_trailing_gop :: proc(t: ^testing.T) {
	index: Index
	defer destroy(&index)
	configure(&index, 8)
	record(&index, 100)
	record(&index, 200)
	span := gop_span(&index, 350)
	testing.expect(t, !span.has_end, "the target is in the trailing GOP")
	previous := previous_gop_span(&index, 350)
	testing.expect(t, previous.has_start, "the trailing GOP still has a previous span")
	testing.expect(t, previous.has_end, "the previous span ends at the trailing start")
	testing.expect_value(t, previous.start, 100)
	testing.expect_value(t, previous.end, 200)
}

@(test)
test_previous_gop_span_empty_and_single :: proc(t: ^testing.T) {
	index: Index
	defer destroy(&index)
	configure(&index, 8)
	span := previous_gop_span(&index, 100)
	testing.expect(t, !span.has_start, "an empty table has no previous span")
	record(&index, 100)
	span = previous_gop_span(&index, 150)
	testing.expect(t, !span.has_start, "one entry cannot form a previous span")
	span = previous_gop_span(&index, 50)
	testing.expect(t, !span.has_start, "a target before the only keyframe has none")
}

@(test)
test_previous_gop_span_after_eviction :: proc(t: ^testing.T) {
	index: Index
	defer destroy(&index)
	configure(&index, 2)
	record(&index, 100)
	record(&index, 200)
	record(&index, 300)
	record(&index, 400)
	testing.expect_value(t, count(&index), 2)
	testing.expect(t, !contains(&index, 100), "the oldest stamp was evicted")
	span := previous_gop_span(&index, 350)
	testing.expect(t, !span.has_start, "an evicted history never claims a false previous span")
	span = previous_gop_span(&index, 450)
	testing.expect_value(t, span.start, 300)
	testing.expect_value(t, span.end, 400)
}

@(test)
test_same_gop_across_a_boundary :: proc(t: ^testing.T) {
	index: Index
	defer destroy(&index)
	configure(&index, 8)
	record(&index, 100)
	record(&index, 200)
	record(&index, 300)
	testing.expect(t, same_gop(&index, 150, 199), "both sides of one GOP match")
	testing.expect(t, !same_gop(&index, 150, 200), "the next keyframe starts a new GOP")
	testing.expect(t, same_gop(&index, 250, 299), "the middle GOP matches")
	testing.expect(t, !same_gop(&index, 250, 300), "a boundary is not the same GOP")
	testing.expect(t, forward_same_gop(&index, 150, 199), "a forward read inside the GOP is justified")
	testing.expect(t, !forward_same_gop(&index, 199, 150), "a backward target is not a forward read")
	testing.expect(t, !forward_same_gop(&index, 150, 250), "a forward read across a GOP is not justified")
}

@(test)
test_capacity_evicts_farthest_from_the_request :: proc(t: ^testing.T) {
	index: Index
	defer destroy(&index)
	configure(&index, 4)
	record(&index, 100)
	record(&index, 200)
	record(&index, 300)
	record(&index, 400)
	testing.expect(t, record(&index, 350), "a new stamp still fits at capacity")
	testing.expect_value(t, count(&index), 4)
	testing.expect(t, !contains(&index, 100), "the farthest stamp was evicted")
	testing.expect(t, contains(&index, 200), "the near stamps survive")
	testing.expect(t, contains(&index, 300))
	testing.expect(t, contains(&index, 350))
	testing.expect(t, contains(&index, 400))

	testing.expect(t, record(&index, 50), "an older stamp still fits")
	testing.expect_value(t, count(&index), 4)
	testing.expect(t, !contains(&index, 400), "the far end was evicted for an old request")
	testing.expect(t, contains(&index, 50))
}

@(test)
test_capacity_floor_and_clear_on_configure :: proc(t: ^testing.T) {
	index: Index
	defer destroy(&index)
	configure(&index, 0)
	testing.expect_value(t, index.capacity, 1)
	record(&index, 10)
	record(&index, 20)
	testing.expect_value(t, count(&index), 1)
	testing.expect(t, contains(&index, 20), "one slot keeps the newest request")
	configure(&index, 4)
	testing.expect_value(t, index.capacity, 4)
	testing.expect_value(t, count(&index), 0)
}

@(test)
test_crossed_end_learns_the_span_end :: proc(t: ^testing.T) {
	index: Index
	defer destroy(&index)
	configure(&index, 8)
	record(&index, 100)
	testing.expect(t, !crossed_end(&index, 150, 400), "a trailing span has no end to cross")
	record(&index, 200)
	testing.expect(t, !crossed_end(&index, 150, 199), "a sample before the boundary is kept")
	testing.expect(t, crossed_end(&index, 150, 200), "the boundary sample completes the span")
	testing.expect(t, crossed_end(&index, 150, 250), "a later sample is past the end")
	testing.expect(t, !crossed_end(&index, 50, 400), "a region before the first keyframe has no span")
}

@(test)
test_gop_keyframe_in_span :: proc(t: ^testing.T) {
	index: Index
	defer destroy(&index)
	configure(&index, 8)
	record(&index, 100)
	record(&index, 200)
	record(&index, 300)
	testing.expect(t, gop_keyframe_in(&index, 250, 150, 250), "the GOP keyframe is inside")
	testing.expect(t, gop_keyframe_in(&index, 250, 200, 200), "the keyframe itself counts")
	testing.expect(t, !gop_keyframe_in(&index, 250, 201, 250), "a span after the keyframe does not hold it")
	testing.expect(t, !gop_keyframe_in(&index, 250, 150, 199), "a span before the keyframe does not hold it")
}

@(test)
test_duplicate_while_full_does_not_evict :: proc(t: ^testing.T) {
	index: Index
	defer destroy(&index)
	configure(&index, 3)
	record(&index, 10)
	record(&index, 20)
	record(&index, 30)
	testing.expect(t, !record(&index, 20), "a duplicate is refused at capacity")
	testing.expect_value(t, count(&index), 3)
	testing.expect(t, contains(&index, 10), "nothing was evicted for a duplicate")
	testing.expect(t, contains(&index, 20))
	testing.expect(t, contains(&index, 30))
}

@(test)
test_eviction_at_the_insert_position :: proc(t: ^testing.T) {
	index: Index
	defer destroy(&index)
	configure(&index, 1)
	record(&index, 10)
	testing.expect(t, record(&index, 5), "the replacement fits")
	testing.expect_value(t, count(&index), 1)
	testing.expect(t, contains(&index, 5))
	testing.expect(t, !contains(&index, 10))

	configure(&index, 2)
	record(&index, 10)
	record(&index, 20)
	testing.expect(t, record(&index, 15), "a middle stamp fits")
	testing.expect_value(t, index.stamps[0], 15)
	testing.expect_value(t, index.stamps[1], 20)
}

@(test)
test_same_gop_with_itself :: proc(t: ^testing.T) {
	index: Index
	defer destroy(&index)
	configure(&index, 8)
	record(&index, 100)
	record(&index, 200)
	testing.expect(t, same_gop(&index, 150, 150), "a timestamp shares its GOP with itself")
	testing.expect(t, same_gop(&index, 100, 100), "a keyframe shares its GOP with itself")
	testing.expect(t, !same_gop(&index, 250, 250), "the trailing GOP is still never claimed")
}

@(test)
test_record_after_destroy_and_reconfigure :: proc(t: ^testing.T) {
	index: Index
	configure(&index, 4)
	record(&index, 10)
	destroy(&index)
	testing.expect(t, index.stamps == nil, "destroy releases the table")
	configure(&index, 4)
	testing.expect_value(t, count(&index), 0)
	testing.expect(t, record(&index, 20), "the table records again")
	testing.expect_value(t, count(&index), 1)
	testing.expect(t, contains(&index, 20))
	destroy(&index)
}

@(test)
test_distance_extremes :: proc(t: ^testing.T) {
	testing.expect_value(t, distance(5, -3), u64(8))
	testing.expect_value(t, distance(-3, 5), u64(8))
	testing.expect_value(t, distance(max(i64), min(i64)), ~u64(0))
	testing.expect_value(t, distance(min(i64), max(i64)), ~u64(0))
}

@(test)
test_keep_on_seek_widens_the_tolerance :: proc(t: ^testing.T) {
	index: Index
	defer destroy(&index)
	configure(&index, 8)
	oldest, newest := i64(1000), i64(5000)
	testing.expect(t, keep_on_seek(&index, 3000, oldest, newest, 2, 100), "the span contains the target")
	testing.expect(t, keep_on_seek(&index, 900, oldest, newest, 2, 100), "the tolerance reaches just below the span")
	testing.expect(t, !keep_on_seek(&index, 700, oldest, newest, 2, 100), "an empty index falls back to the tolerance")
	testing.expect(t, !keep_on_seek(&index, 3000, 5000, 1000, 2, 100), "an inverted span keeps nothing")

	record(&index, 500)
	record(&index, 4500)
	record(&index, 6000)
	testing.expect(t, keep_on_seek(&index, 5400, oldest, newest, 2, 100), "the target's GOP keyframe is inside the span")
	testing.expect(t, keep_on_seek(&index, 900, oldest, newest, 2, 100), "the tolerance still keeps a near backward step")
	testing.expect(t, !keep_on_seek(&index, 700, oldest, newest, 2, 100), "a known keyframe outside the span does not override the tolerance")
}

@(test)
test_miss_classification :: proc(t: ^testing.T) {
	index: Index
	defer destroy(&index)
	configure(&index, 8)
	visited: Visited
	defer visited_destroy(&visited)
	visited_configure(&visited, 4)

	testing.expect_value(t, classify_miss(&index, &visited, 150), Miss_Reason.Unknown_Gop)

	record(&index, 100)
	record(&index, 200)
	testing.expect_value(t, classify_miss(&index, &visited, 150), Miss_Reason.First_Gop_Entry)

	visited_record(&visited, 100)
	testing.expect_value(t, classify_miss(&index, &visited, 150), Miss_Reason.Gop_Evicted)
}

@(test)
test_miss_stale_index_start_is_unknown :: proc(t: ^testing.T) {
	index: Index
	defer destroy(&index)
	configure(&index, 8)
	record(&index, 200)
	visited: Visited
	defer visited_destroy(&visited)
	visited_configure(&visited, 4)
	visited_record(&visited, 300)
	testing.expect_value(
		t,
		classify_miss(&index, &visited, 350),
		Miss_Reason.Unknown_Gop,
	)

	visited_configure(&visited, 4)
	visited_record(&visited, 150)
	testing.expect_value(
		t,
		classify_miss(&index, &visited, 350),
		Miss_Reason.First_Gop_Entry,
	)
}

@(test)
test_miss_history_overflow_is_unknown :: proc(t: ^testing.T) {
	index: Index
	defer destroy(&index)
	configure(&index, 8)
	record(&index, 100)
	record(&index, 200)
	record(&index, 300)

	visited: Visited
	defer visited_destroy(&visited)
	visited_configure(&visited, 2)
	visited_record(&visited, 100)
	visited_record(&visited, 200)
	testing.expect(t, visited_full(&visited), "two entries fill a two-slot history")
	visited_record(&visited, 300)
	testing.expect(t, !visited_contains(&visited, 100), "the oldest entry is evicted first")
	testing.expect_value(t, classify_miss(&index, &visited, 150), Miss_Reason.Unknown_Gop)
	testing.expect_value(t, classify_miss(&index, &visited, 250), Miss_Reason.Gop_Evicted)
}

@(test)
test_visited_is_a_bounded_fifo :: proc(t: ^testing.T) {
	visited: Visited
	defer visited_destroy(&visited)
	visited_configure(&visited, 2)
	visited_record(&visited, 10)
	visited_record(&visited, 10)
	testing.expect_value(t, visited_count(&visited), 1)
	visited_record(&visited, 20)
	visited_record(&visited, 30)
	testing.expect_value(t, visited_count(&visited), 2)
	testing.expect(t, !visited_contains(&visited, 10), "the oldest entry is evicted first")
	testing.expect(t, visited_contains(&visited, 20))
	testing.expect(t, visited_contains(&visited, 30))
}

@(test)
test_held_in_gop :: proc(t: ^testing.T) {
	index: Index
	defer destroy(&index)
	configure(&index, 8)
	record(&index, 100)
	record(&index, 200)
	slots := []window.Slot{{ts = 100}, {ts = 110}, {ts = 200}}
	testing.expect_value(t, held_in_gop(slots, &index, 150), 2)
	testing.expect_value(t, held_in_gop(slots, &index, 250), 1)
	testing.expect_value(t, held_in_gop(slots, &index, 50), 0)
}

@(test)
test_keep_on_seek_is_a_superset_of_the_tolerance :: proc(t: ^testing.T) {
	index: Index
	defer destroy(&index)
	configure(&index, 16)
	for key in i64(0) ..= 10 {
		record(&index, key * 1000)
	}
	oldest, newest := i64(2000), i64(5000)
	for target in i64(-500) ..= 7000 {
		if window.keep_on_seek(oldest, newest, 1, 2, 100, target) {
			testing.expect(
				t,
				keep_on_seek(&index, target, oldest, newest, 2, 100),
				"the index never removes a keep the tolerance made",
			)
		}
	}
}
