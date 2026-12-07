package window

import "core:testing"

@(test)
test_push_within_caps :: proc(t: ^testing.T) {
	store: Store(int)
	testing.expect(t, push(&store, 10, 100, 7, nil), "the first slot fits")
	testing.expect_value(t, store.count, 1)
	testing.expect_value(t, store.bytes, 100)
	testing.expect_value(t, store.slots[0].ts, 10)
	testing.expect_value(t, store.values[0], 7)
	push(&store, 20, 50, 8, nil)
	testing.expect_value(t, store.count, 2)
	testing.expect_value(t, store.bytes, 150)
	testing.expect_value(t, store.values[1], 8)
}

ignore_evict :: proc(value: int) {}

@(test)
test_frame_cap_evicts_the_oldest :: proc(t: ^testing.T) {
	store: Store(int)
	for i in 0 ..< MAX_FRAMES {
		push(&store, i64(i), 1, i, ignore_evict)
	}
	testing.expect(t, push(&store, i64(MAX_FRAMES), 1, MAX_FRAMES, ignore_evict), "the newest slot is kept")
	testing.expect_value(t, store.count, MAX_FRAMES)
	testing.expect_value(t, store.slots[0].ts, 1)
	testing.expect_value(t, store.values[0], 1)
	testing.expect_value(t, store.slots[store.count - 1].ts, i64(MAX_FRAMES))
	testing.expect_value(t, store.values[store.count - 1], MAX_FRAMES)
}

evicted_total: int

count_evict :: proc(value: int) {
	evicted_total += value
}

@(test)
test_byte_cap_evicts_the_oldest :: proc(t: ^testing.T) {
	store: Store(int)
	half := MAX_BYTES / 2 + 1
	testing.expect(t, push(&store, 1, half, 3, nil), "the first slot fits")
	testing.expect(t, push(&store, 2, half, 4, nil), "the newer slot replaces the old one")
	testing.expect_value(t, store.count, 1)
	testing.expect_value(t, store.slots[0].ts, 2)
	testing.expect_value(t, store.values[0], 4)
	testing.expect(t, store.bytes <= MAX_BYTES, "the byte total stays under the cap")
}

@(test)
test_over_cap_slot_into_empty_store_is_rejected :: proc(t: ^testing.T) {
	store: Store(int)
	testing.expect(t, !push(&store, 1, MAX_BYTES + 1, 9, nil), "a slot larger than the byte cap never fits")
	testing.expect_value(t, store.count, 0)
	testing.expect_value(t, store.bytes, 0)
}

@(test)
test_over_cap_slot_evicts_a_non_empty_store :: proc(t: ^testing.T) {
	store: Store(int)
	testing.expect(t, push(&store, 1, 10, 5, nil), "the first slot fits")
	testing.expect(t, push(&store, 2, 20, 6, nil), "the second slot fits")
	evicted_total = 0
	testing.expect(
		t,
		!push(&store, 3, MAX_BYTES + 1, 7, count_evict),
		"an impossible slot is rejected",
	)
	testing.expect_value(t, evicted_total, 11)
	testing.expect_value(t, store.count, 0)
	testing.expect_value(t, store.bytes, 0)
}

@(test)
test_partial_window_find :: proc(t: ^testing.T) {
	store: Store(int)
	push(&store, 100, 1, 0, nil)
	push(&store, 200, 1, 0, nil)
	index, found := find(store.slots[:store.count], 150)
	testing.expect(t, found, "150 is covered by the 100 slot")
	testing.expect_value(t, index, 0)
	index, found = find(store.slots[:store.count], 250)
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
test_clear_is_idempotent :: proc(t: ^testing.T) {
	store: Store(int)
	push(&store, 1, 10, 0, nil)
	push(&store, 2, 20, 0, nil)
	clear(&store)
	testing.expect_value(t, store.count, 0)
	testing.expect_value(t, store.bytes, 0)
	clear(&store)
	testing.expect_value(t, store.count, 0)
	testing.expect_value(t, store.bytes, 0)
}

@(test)
test_fits_bounds :: proc(t: ^testing.T) {
	testing.expect(t, fits(0, 0, 10, 4, 100), "a first slot fits")
	testing.expect(t, fits(3, 70, 30, 4, 100), "the last slot and byte fit")
	testing.expect(t, !fits(4, 70, 10, 4, 100), "the frame bound stops growth")
	testing.expect(t, !fits(1, 70, 40, 4, 100), "the byte bound stops growth")
	testing.expect(t, !fits(0, 0, 101, 4, 100), "a slot larger than the byte cap never fits")
}

@(test)
test_rewind_target_clamps_at_zero :: proc(t: ^testing.T) {
	testing.expect_value(t, rewind_target(1_000, 100, 3), 700)
	testing.expect_value(t, rewind_target(250, 100, 3), 0)
	testing.expect_value(t, rewind_target(0, 100, 3), 0)
	testing.expect_value(t, rewind_target(1_000, 0, 3), 1_000)
	testing.expect_value(t, rewind_target(1_000, 100, 0), 1_000)
}

@(test)
test_frame_100ns :: proc(t: ^testing.T) {
	testing.expect_value(t, frame_100ns(60, 1), 166_666)
	testing.expect_value(t, frame_100ns(30_000, 1_001), 333_666)
	testing.expect_value(t, frame_100ns(0, 1), 0)
}

@(test)
test_bgra_bytes :: proc(t: ^testing.T) {
	testing.expect_value(t, bgra_bytes(1280, 720), 1280 * 720 * 4)
	testing.expect_value(t, bgra_bytes(1920, 1080), 1920 * 1080 * 4)
	testing.expect_value(t, bgra_bytes(0, 720), 0)
	testing.expect_value(t, bgra_bytes(1280, 0), 0)
}
