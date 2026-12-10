package window

import "core:testing"

@(test)
test_push_within_caps :: proc(t: ^testing.T) {
	store: Store(int)
	defer destroy(&store)
	limits := Limits{frames = 8, bytes = 1_000}
	testing.expect(t, push(&store, 10, 0, 100, 7, limits) == .Stored, "the first slot fits")
	testing.expect_value(t, count(&store), 1)
	testing.expect_value(t, store.bytes, 100)
	testing.expect_value(t, store.slots[0].ts, 10)
	testing.expect_value(t, store.values[0], 7)
	testing.expect(t, push(&store, 20, 0, 50, 8, limits) == .Stored, "the next slot fits")
	testing.expect_value(t, count(&store), 2)
	testing.expect_value(t, store.bytes, 150)
	testing.expect_value(t, store.values[1], 8)
}

ignore_evict :: proc(_: rawptr, _: rawptr) {}

@(test)
test_frame_cap_evicts_the_oldest_when_appending :: proc(t: ^testing.T) {
	store: Store(int)
	defer destroy(&store)
	limits := Limits{frames = 3, bytes = 1_000}
	for i in 0 ..< 3 {
		push(&store, i64(i), 0, 1, i, limits, ignore_evict)
	}
	testing.expect(t, push(&store, 3, 0, 1, 3, limits, ignore_evict) == .Stored, "the newest slot is kept")
	testing.expect_value(t, count(&store), 3)
	testing.expect_value(t, store.slots[0].ts, 1)
	testing.expect_value(t, store.values[0], 1)
	testing.expect_value(t, store.slots[2].ts, 3)
	testing.expect_value(t, store.values[2], 3)
}

@(test)
test_frame_cap_evicts_the_newest_when_prepending :: proc(t: ^testing.T) {
	store: Store(int)
	defer destroy(&store)
	limits := Limits{frames = 4, bytes = 1_000}
	push(&store, 400, 0, 1, 4, limits, ignore_evict)
	push(&store, 300, 0, 1, 3, limits, ignore_evict)
	push(&store, 200, 0, 1, 2, limits, ignore_evict)
	push(&store, 100, 0, 1, 1, limits, ignore_evict)
	testing.expect_value(t, count(&store), 4)
	testing.expect(t, push(&store, 50, 0, 1, 0, limits, ignore_evict) == .Stored, "the older frame fits")
	testing.expect_value(t, count(&store), 4)
	// The backward fill keeps the frames nearest the request (the new ones) and
	// drops the newest end instead of churning the frame it just decoded.
	testing.expect_value(t, store.slots[0].ts, 50)
	testing.expect_value(t, store.slots[3].ts, 300)
	testing.expect(t, !has(store.slots[:], 400), "the farthest frame was evicted")
}

@(test)
test_byte_cap_evicts_the_oldest_when_appending :: proc(t: ^testing.T) {
	store: Store(int)
	defer destroy(&store)
	limits := Limits{frames = 8, bytes = 100}
	half := 51
	testing.expect(t, push(&store, 1, 0, half, 3, limits) == .Stored, "the first slot fits")
	testing.expect(t, push(&store, 2, 0, half, 4, limits) == .Stored, "the newer slot replaces the old one")
	testing.expect_value(t, count(&store), 1)
	testing.expect_value(t, store.slots[0].ts, 2)
	testing.expect_value(t, store.values[0], 4)
	testing.expect(t, store.bytes <= limits.bytes, "the byte total stays under the cap")
}

@(test)
test_over_cap_slot_into_empty_store_is_rejected :: proc(t: ^testing.T) {
	store: Store(int)
	defer destroy(&store)
	limits := Limits{frames = 4, bytes = 100}
	testing.expect(
		t,
		push(&store, 1, 0, 101, 9, limits) == .Rejected,
		"a slot larger than the byte cap never fits",
	)
	testing.expect_value(t, count(&store), 0)
	testing.expect_value(t, store.bytes, 0)
}

@(test)
test_zero_byte_slot_does_not_evict :: proc(t: ^testing.T) {
	store: Store(int)
	defer destroy(&store)
	limits := Limits{frames = 4, bytes = 100}
	push(&store, 1, 0, 10, 5, limits)
	collector: Collector
	testing.expect(t, push(&store, 2, 0, 0, 6, limits, count_evict, &collector) == .Rejected, "an empty slot is rejected")
	testing.expect_value(t, collector.total, 0)
	testing.expect_value(t, count(&store), 1)
	testing.expect_value(t, store.bytes, 10)
}

Collector :: struct {
	total: int,
}

count_evict :: proc(value: rawptr, userdata: rawptr) {
	collector := cast(^Collector)userdata
	collector.total += (cast(^int)value)^
}

@(test)
test_impossible_slot_is_rejected_without_evicting :: proc(t: ^testing.T) {
	store: Store(int)
	defer destroy(&store)
	limits := Limits{frames = 4, bytes = 100}
	push(&store, 1, 0, 10, 5, limits)
	push(&store, 2, 0, 20, 6, limits)
	collector: Collector
	testing.expect(
		t,
		push(&store, 3, 0, 101, 7, limits, count_evict, &collector) == .Rejected,
		"an impossible slot is rejected",
	)
	testing.expect_value(t, collector.total, 0)
	testing.expect_value(t, count(&store), 2)
	testing.expect_value(t, store.bytes, 30)
}

@(test)
test_push_prepends_out_of_order_frames :: proc(t: ^testing.T) {
	store: Store(int)
	defer destroy(&store)
	limits := Limits{frames = 16, bytes = 1_000}
	push(&store, 300, 10, 1, 3, limits)
	push(&store, 400, 10, 1, 4, limits)
	push(&store, 100, 10, 1, 1, limits)
	push(&store, 200, 10, 1, 2, limits)
	testing.expect_value(t, count(&store), 4)
	testing.expect_value(t, store.slots[0].ts, 100)
	testing.expect_value(t, store.values[0], 1)
	testing.expect_value(t, store.slots[3].ts, 400)
	testing.expect_value(t, store.values[3], 4)
}

@(test)
test_duplicate_timestamp_is_not_inserted :: proc(t: ^testing.T) {
	store: Store(int)
	defer destroy(&store)
	limits := Limits{frames = 4, bytes = 100}
	push(&store, 10, 0, 10, 1, limits)
	testing.expect(t, push(&store, 10, 0, 10, 2, limits) == .Duplicate, "a duplicate is reported")
	testing.expect_value(t, count(&store), 1)
	testing.expect_value(t, store.values[0], 1)
	testing.expect(t, has(store.slots[:], 10), "the timestamp is present")
	testing.expect(t, !has(store.slots[:], 11), "a missing timestamp is absent")
}

@(test)
test_partial_window_find :: proc(t: ^testing.T) {
	store: Store(int)
	defer destroy(&store)
	limits := Limits{frames = 4, bytes = 100}
	push(&store, 100, 0, 1, 0, limits)
	push(&store, 200, 0, 1, 0, limits)
	index, found := find(store.slots[:], 150)
	testing.expect(t, found, "150 is covered by the 100 slot when durations are unknown")
	testing.expect_value(t, index, 0)
	index, found = find(store.slots[:], 250)
	testing.expect(t, found, "250 is covered by the 200 slot")
	testing.expect_value(t, index, 1)
}

@(test)
test_find_exact_between_below :: proc(t: ^testing.T) {
	slots := []Slot{{ts = 10}, {ts = 20}, {ts = 30}}
	index, found := find(slots, 20)
	testing.expect(t, found, "an exact timestamp matches")
	testing.expect_value(t, index, 1)
	index, found = find(slots, 25)
	testing.expect(t, found, "25 is covered by the 20 slot")
	testing.expect_value(t, index, 1)
	index, found = find(slots, 30)
	testing.expect(t, found, "the last slot matches at its timestamp")
	testing.expect_value(t, index, 2)
	_, found = find(slots, 9)
	testing.expect(t, !found, "below the window is not covered")
	_, found = find(nil, 10)
	testing.expect(t, !found, "an empty window is not covered")
}

@(test)
test_find_rejects_a_gap :: proc(t: ^testing.T) {
	slots := []Slot{{ts = 10, dur = 10}, {ts = 100, dur = 10}}
	index, found := find(slots, 15)
	testing.expect(t, found, "inside the first frame is covered")
	testing.expect_value(t, index, 0)
	index, found = find(slots, 50)
	testing.expect(t, !found, "a gap between segments is a miss")
	testing.expect_value(t, index, 0)
	index, found = find(slots, 100)
	testing.expect(t, found, "the next segment starts at its timestamp")
	testing.expect_value(t, index, 1)
}

@(test)
test_keep_on_seek :: proc(t: ^testing.T) {
	testing.expect(t, !keep_on_seek(0, 0, 0, 2, 100, 50), "an empty window keeps nothing")
	testing.expect(t, keep_on_seek(100, 500, 5, 2, 100, 300), "a seek inside the span keeps it")
	testing.expect(t, keep_on_seek(100, 500, 5, 2, 100, 500), "a seek at the newest frame keeps it")
	testing.expect(t, keep_on_seek(100, 500, 5, 2, 100, 700), "a small forward jump keeps it")
	testing.expect(t, !keep_on_seek(100, 500, 5, 2, 100, 701), "a larger forward jump drops it")
	testing.expect(t, keep_on_seek(100, 500, 5, 2, 100, 100), "a seek at the oldest frame keeps it")
	testing.expect(t, keep_on_seek(100, 500, 5, 2, 100, -100), "a small backward jump keeps it")
	testing.expect(t, !keep_on_seek(100, 500, 5, 2, 100, -101), "a larger backward jump drops it")
}

@(test)
test_reset_keeps_capacity_and_is_idempotent :: proc(t: ^testing.T) {
	store: Store(int)
	defer destroy(&store)
	limits := Limits{frames = 4, bytes = 100}
	push(&store, 1, 0, 10, 0, limits)
	push(&store, 2, 0, 20, 0, limits)
	reset(&store)
	testing.expect_value(t, count(&store), 0)
	testing.expect_value(t, store.bytes, 0)
	reset(&store)
	testing.expect_value(t, count(&store), 0)
	testing.expect_value(t, store.bytes, 0)
}

@(test)
test_fits_bounds :: proc(t: ^testing.T) {
	testing.expect(t, fits(0, 0, 10, 4, 100), "a first slot fits")
	testing.expect(t, fits(3, 70, 30, 4, 100), "the last slot and byte fit")
	testing.expect(t, !fits(4, 70, 10, 4, 100), "the frame bound stops growth")
	testing.expect(t, !fits(1, 70, 40, 4, 100), "the byte bound stops growth")
	testing.expect(t, !fits(0, 0, 101, 4, 100), "a slot larger than the byte cap never fits")
	testing.expect(t, !fits(0, 0, 0, 4, 100), "an empty slot never fits")
}

@(test)
test_valid_limits_floor_at_one :: proc(t: ^testing.T) {
	limits := valid_limits({0, 0})
	testing.expect_value(t, limits.frames, 1)
	testing.expect_value(t, limits.bytes, 1)
}

@(test)
test_frame_100ns :: proc(t: ^testing.T) {
	testing.expect_value(t, frame_100ns(60, 1), 166_666)
	testing.expect_value(t, frame_100ns(30_000, 1_001), 333_666)
	testing.expect_value(t, frame_100ns(0, 1), 0)
}

@(test)
test_frame_bytes :: proc(t: ^testing.T) {
	testing.expect_value(t, frame_bytes(.BGRA, 1280, 720), 1280 * 720 * 4)
	testing.expect_value(t, frame_bytes(.BGRA, 1920, 1080), 1920 * 1080 * 4)
	testing.expect_value(t, frame_bytes(.NV12, 1280, 720), 1280 * 720 * 3 / 2)
	testing.expect_value(t, frame_bytes(.NV12, 1920, 1080), 1920 * 1080 * 3 / 2)
	testing.expect_value(t, frame_bytes(.BGRA, 0, 720), 0)
	testing.expect_value(t, frame_bytes(.NV12, 1280, 0), 0)
	testing.expect_value(t, frame_bytes(.NV12, 0, 0), 0)
	testing.expect(t, frame_bytes(.NV12, 1280, 720) * 8 == frame_bytes(.BGRA, 1280, 720) * 3, "NV12 is 3/8 of BGRA")
	testing.expect(
		t,
		frame_bytes(.NV12, 1920, 1088) > frame_bytes(.NV12, 1920, 1080),
		"an aligned surface height is accounted at its real size, not shrunk to the visible height",
	)
}

@(test)
test_capacity_nv12_holds_more_frames_at_the_same_byte_cap :: proc(t: ^testing.T) {
	bgra := frame_bytes(.BGRA, 1280, 720)
	nv12 := frame_bytes(.NV12, 1280, 720)
	bgra_cap := capacity(bgra, 120, Limits{frames = 0, bytes = DEFAULT_BYTES})
	nv12_cap := capacity(nv12, 120, Limits{frames = 0, bytes = DEFAULT_BYTES})
	testing.expect_value(t, bgra_cap.limits.frames, DEFAULT_BYTES / bgra)
	testing.expect_value(t, nv12_cap.limits.frames, DEFAULT_BYTES / nv12)
	ratio_x100 := nv12_cap.limits.frames * 100 / max(bgra_cap.limits.frames, 1)
	testing.expect(t, ratio_x100 >= 260 && ratio_x100 <= 273, "the same byte cap holds about 2.67x NV12 frames")
	testing.expect(t, nv12_cap.prefetch > bgra_cap.prefetch, "prefetch room grows with the NV12 frame count")
}

Ring_Collector :: struct {
	released: [dynamic]int,
}

ring_release :: proc(value: rawptr, userdata: rawptr) {
	collector := cast(^Ring_Collector)userdata
	append(&collector.released, (cast(^int)value)^)
}

@(test)
test_ring_reuses_only_matching_keys :: proc(t: ^testing.T) {
	ring: Ring(int)
	collector: Ring_Collector
	defer {
		ring_destroy(&ring, ring_release, &collector)
		delete(collector.released)
	}
	ring_configure(&ring, {frames = 4, bytes = 100})
	ring_give(&ring, 7, 10, 1, ring_release, &collector)
	ring_give(&ring, 7, 10, 2, ring_release, &collector)
	testing.expect_value(t, ring_count(&ring), 2)
	testing.expect_value(t, ring_bytes(&ring), 20)

	_, stale := ring_take(&ring, 8)
	testing.expect(t, !stale, "a different size class is not reused")
	testing.expect_value(t, ring_count(&ring), 2)

	value, ok := ring_take(&ring, 7)
	testing.expect(t, ok, "a matching payload is reused")
	testing.expect_value(t, value, 1)
	testing.expect_value(t, ring_count(&ring), 1)
	testing.expect_value(t, ring_bytes(&ring), 10)
	testing.expect_value(t, len(collector.released), 0)
}

@(test)
test_ring_caps_frames_and_bytes :: proc(t: ^testing.T) {
	ring: Ring(int)
	collector: Ring_Collector
	defer {
		ring_destroy(&ring, ring_release, &collector)
		delete(collector.released)
	}
	ring_configure(&ring, {frames = 4, bytes = 25})
	ring_give(&ring, 1, 10, 1, ring_release, &collector)
	ring_give(&ring, 1, 10, 2, ring_release, &collector)
	ring_give(&ring, 1, 10, 3, ring_release, &collector)
	testing.expect_value(t, ring_count(&ring), 2)
	testing.expect_value(t, ring_bytes(&ring), 20)
	testing.expect_value(t, len(collector.released), 1)
	testing.expect_value(t, collector.released[0], 3)
}

@(test)
test_ring_releases_exactly_once_through_clear_and_destroy :: proc(t: ^testing.T) {
	ring: Ring(int)
	collector: Ring_Collector
	defer {
		ring_destroy(&ring, ring_release, &collector)
		delete(collector.released)
	}
	ring_configure(&ring, {frames = 4, bytes = 100})
	ring_give(&ring, 1, 10, 1, ring_release, &collector)
	ring_give(&ring, 1, 10, 2, ring_release, &collector)
	value, ok := ring_take(&ring, 1)
	testing.expect(t, ok, "reuse pops one payload")
	ring_give(&ring, 1, 10, value, ring_release, &collector)
	ring_clear(&ring, ring_release, &collector)
	testing.expect_value(t, len(collector.released), 2)
	testing.expect_value(t, collector.released[0], 2)
	testing.expect_value(t, collector.released[1], 1)
	testing.expect_value(t, ring_count(&ring), 0)
	testing.expect_value(t, ring_bytes(&ring), 0)
	ring_clear(&ring, ring_release, &collector)
	testing.expect_value(t, len(collector.released), 2)
}

@(test)
test_capacity_pins_the_gop_before_prefetch :: proc(t: ^testing.T) {
	frame_bytes := 742 * 416 * 4
	capacity_ := capacity(frame_bytes, 120, Limits{frames = 512, bytes = 256 << 20})
	by_bytes := (256 << 20) / frame_bytes
	testing.expect_value(t, capacity_.limits.frames, by_bytes)
	testing.expect_value(t, capacity_.pinned, 120)
	testing.expect_value(t, capacity_.reserve, REVERSAL_RESERVE_FRAMES)
	testing.expect_value(t, capacity_.prefetch, by_bytes - 120 - REVERSAL_RESERVE_FRAMES)
}

@(test)
test_capacity_caps_prefetch_at_a_large_gop :: proc(t: ^testing.T) {
	frame_bytes := 1920 * 1080 * 4
	capacity_ := capacity(frame_bytes, 400, Limits{frames = 256, bytes = 256 << 20})
	testing.expect(t, capacity_.pinned <= capacity_.limits.frames, "the GOP is capped by the window")
	testing.expect_value(t, capacity_.prefetch, 0)
	testing.expect_value(t, capacity_.reserve, 0)
}

@(test)
test_capacity_auto_sizes_from_the_frame :: proc(t: ^testing.T) {
	frame_bytes := 320 * 180 * 4
	capacity_ := capacity(frame_bytes, 120, Limits{frames = 0, bytes = 256 << 20})
	testing.expect_value(t, capacity_.limits.frames, (256 << 20) / frame_bytes)
	testing.expect_value(t, capacity_.pinned, 120)
	testing.expect(t, capacity_.prefetch > 0, "small frames leave prefetch room")
}

@(test)
test_capacity_auto_is_bounded_for_a_tiny_frame :: proc(t: ^testing.T) {
	capacity_ := capacity(16, 120, Limits{frames = 0, bytes = 256 << 20})
	testing.expect_value(t, capacity_.limits.frames, AUTO_FRAMES_MAX)
	testing.expect(t, capacity_.prefetch > 0, "the bounded window still has prefetch room")
}

@(test)
test_prefetch_free_clamps_at_zero :: proc(t: ^testing.T) {
	room := Capacity{prefetch = 4}
	testing.expect_value(t, prefetch_free(room, 0), 4)
	testing.expect_value(t, prefetch_free(room, 3), 1)
	testing.expect_value(t, prefetch_free(room, 4), 0)
	testing.expect_value(t, prefetch_free(room, 9), 0)
	testing.expect_value(t, prefetch_free(room, -2), 4)
	testing.expect_value(t, prefetch_free(Capacity{}, 0), 0)
}

@(test)
test_prefetch_free_is_zero_when_the_gop_fills_the_window :: proc(t: ^testing.T) {
	frame_bytes := 1280 * 720 * 4
	room := capacity(frame_bytes, 120, Limits{frames = 0, bytes = 256 << 20})
	testing.expect_value(t, room.prefetch, 0)
	testing.expect_value(t, prefetch_free(room, 0), 0)
}

@(test)
test_prefetch_never_evicts_the_pinned_gop :: proc(t: ^testing.T) {
	store: Store(int)
	defer destroy(&store)
	limits := Limits{frames = 4, bytes = 1_000}
	partition := Partition {
		active  = {lo = 100, hi = 103, on = true},
		reserve = {lo = 104, hi = 105, on = true},
	}
	for value in 100 ..= 103 {
		ts := i64(value)
		testing.expect(
			t,
			push_with(&store, ts, 0, 10, value, limits, {partition = partition, kind = .Active}) == .Stored,
			"an active frame fits",
		)
	}
	testing.expect_value(t, count(&store), 4)
	outcome := push_with(&store, 90, 0, 10, 90, limits, {partition = partition, kind = .Prefetch})
	testing.expect(t, outcome == .Rejected, "a prefetch cannot evict the active GOP")
	testing.expect_value(t, count(&store), 4)
	testing.expect(t, has(store.slots[:], 100), "the active GOP is intact")
}

@(test)
test_active_push_evicts_prefetch_first :: proc(t: ^testing.T) {
	store: Store(int)
	defer destroy(&store)
	limits := Limits{frames = 3, bytes = 1_000}
	partition := Partition{active = {lo = 100, hi = 101, on = true}}
	testing.expect(
		t,
		push_with(&store, 50, 0, 10, 50, limits, {partition = partition, kind = .Prefetch}) == .Stored,
		"an old prefetch frame fits an empty store",
	)
	push_with(&store, 100, 0, 10, 100, limits, {partition = partition, kind = .Active})
	push_with(&store, 101, 0, 10, 101, limits, {partition = partition, kind = .Active})
	testing.expect(
		t,
		push_with(&store, 102, 0, 10, 102, limits, {partition = partition, kind = .Active}) == .Stored,
		"the active push fits by dropping the prefetch",
	)
	testing.expect(t, !has(store.slots[:], 50), "the prefetch frame went first")
	testing.expect(t, has(store.slots[:], 100), "the active GOP survived")
}
