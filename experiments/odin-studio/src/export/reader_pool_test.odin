package export

import "core:testing"

@(test)
test_reader_pool_hits_and_tracks_peak :: proc(t: ^testing.T) {
	pool: Reader_Pool
	reader_pool_init(&pool, 2)
	reader_pool_begin_frame(&pool)
	first, first_ok := reader_pool_acquire(&pool, 5)
	testing.expect(t, first_ok)
	testing.expect_value(t, first.kind, Reader_Acquire_Kind.Open)
	reader_pool_opened(&pool)
	second, second_ok := reader_pool_acquire(&pool, 7)
	testing.expect(t, second_ok)
	testing.expect_value(t, second.kind, Reader_Acquire_Kind.Open)
	reader_pool_opened(&pool)
	hit, hit_ok := reader_pool_acquire(&pool, 5)
	testing.expect(t, hit_ok)
	testing.expect_value(t, hit.kind, Reader_Acquire_Kind.Hit)
	testing.expect_value(t, hit.slot, first.slot)
	testing.expect_value(t, pool.count, 2)
	testing.expect_value(t, pool.peak, 2)
	testing.expect_value(t, pool.opens, 2)
	_ = reader_pool_end_frame(&pool)
}

@(test)
test_reader_pool_hit_refreshes_recency :: proc(t: ^testing.T) {
	pool: Reader_Pool
	reader_pool_init(&pool, 2)
	reader_pool_begin_frame(&pool)
	_, _ = reader_pool_acquire(&pool, 1)
	_ = reader_pool_end_frame(&pool)
	reader_pool_begin_frame(&pool)
	newer, _ := reader_pool_acquire(&pool, 2)
	_ = reader_pool_end_frame(&pool)

	reader_pool_begin_frame(&pool)
	_, refreshed := reader_pool_acquire(&pool, 1)
	testing.expect(t, refreshed)
	evicted, ok := reader_pool_acquire(&pool, 3)
	testing.expect(t, ok)
	testing.expect_value(t, evicted.kind, Reader_Acquire_Kind.Evict_Open)
	testing.expect(t, evicted.slot == newer.slot, "the hit made source 1 the most recent")
	_ = reader_pool_end_frame(&pool)
}

@(test)
test_reader_pool_evicts_the_least_recently_used_idle_reader :: proc(t: ^testing.T) {
	pool: Reader_Pool
	reader_pool_init(&pool, 2)
	reader_pool_begin_frame(&pool)
	older, _ := reader_pool_acquire(&pool, 1)
	reader_pool_opened(&pool)
	_ = reader_pool_end_frame(&pool)

	reader_pool_begin_frame(&pool)
	_, _ = reader_pool_acquire(&pool, 2)
	reader_pool_opened(&pool)
	_ = reader_pool_end_frame(&pool)

	reader_pool_begin_frame(&pool)
	reuse, ok := reader_pool_acquire(&pool, 3)
	testing.expect(t, ok)
	testing.expect_value(t, reuse.kind, Reader_Acquire_Kind.Evict_Open)
	testing.expect_value(t, reuse.slot, older.slot)
	testing.expect_value(t, pool.evictions, 1)
	testing.expect_value(t, pool.count, 2)
	testing.expect_value(t, pool.peak, 2)
	_ = reader_pool_end_frame(&pool)
}

@(test)
test_reader_pool_never_evicts_the_frame_it_is_reading :: proc(t: ^testing.T) {
	pool: Reader_Pool
	reader_pool_init(&pool, 1)
	reader_pool_begin_frame(&pool)
	held, held_ok := reader_pool_acquire(&pool, 1)
	testing.expect(t, held_ok)
	_, second_ok := reader_pool_acquire(&pool, 2)
	testing.expect(t, !second_ok, "a busy reader cannot be evicted")
	testing.expect_value(t, pool.keys[held.slot], 1)
	testing.expect_value(t, pool.count, 1)
	testing.expect_value(t, pool.evictions, 0)
	_ = reader_pool_end_frame(&pool)
}

@(test)
test_reader_pool_failed_acquire_leaves_state_intact :: proc(t: ^testing.T) {
	pool: Reader_Pool
	reader_pool_init(&pool, 1)
	reader_pool_begin_frame(&pool)
	held, _ := reader_pool_acquire(&pool, 1)
	reader_pool_opened(&pool)
	before := pool
	_, ok := reader_pool_acquire(&pool, 2)
	testing.expect(t, !ok)
	testing.expect_value(t, pool.count, before.count)
	testing.expect_value(t, pool.evictions, before.evictions)
	testing.expect_value(t, pool.opens, before.opens)
	testing.expect_value(t, pool.keys[held.slot], 1)
	_ = reader_pool_end_frame(&pool)
}

@(test)
test_reader_pool_abort_rolls_back_an_unopened_slot :: proc(t: ^testing.T) {
	pool: Reader_Pool
	reader_pool_init(&pool, 2)
	reader_pool_begin_frame(&pool)
	acquired, ok := reader_pool_acquire(&pool, 9)
	testing.expect(t, ok)
	testing.expect_value(t, pool.count, 1)
	reader_pool_abort(&pool, acquired.slot)
	testing.expect_value(t, pool.count, 0)
	testing.expect_value(t, pool.keys[acquired.slot], -1)
	testing.expect_value(t, pool.opens, 0)
	retry, retry_ok := reader_pool_acquire(&pool, 9)
	testing.expect(t, retry_ok)
	testing.expect_value(t, retry.kind, Reader_Acquire_Kind.Open)
	_ = reader_pool_end_frame(&pool)
}

@(test)
test_reader_pool_trim_closes_only_stale_idle_readers :: proc(t: ^testing.T) {
	pool: Reader_Pool
	reader_pool_init(&pool, 4)
	reader_pool_begin_frame(&pool)
	stale, _ := reader_pool_acquire(&pool, 1)
	for _ in 0 ..< READER_KEEP_FRAMES + 1 {
		_ = reader_pool_end_frame(&pool)
		reader_pool_begin_frame(&pool)
	}
	trim := reader_pool_end_frame(&pool)
	testing.expect_value(t, trim.count, 1)
	testing.expect_value(t, trim.slots[0], stale.slot)
	testing.expect_value(t, pool.count, 0)
}

@(test)
test_reader_pool_keeps_a_reader_reused_within_the_window :: proc(t: ^testing.T) {
	pool: Reader_Pool
	reader_pool_init(&pool, 2)
	reader_pool_begin_frame(&pool)
	kept, _ := reader_pool_acquire(&pool, 4)
	_ = reader_pool_end_frame(&pool)

	reader_pool_begin_frame(&pool)
	reused, ok := reader_pool_acquire(&pool, 4)
	testing.expect(t, ok)
	testing.expect_value(t, reused.kind, Reader_Acquire_Kind.Hit)
	testing.expect_value(t, reused.slot, kept.slot)
	trim := reader_pool_end_frame(&pool)
	testing.expect_value(t, trim.count, 0)
}

@(test)
test_reader_pool_never_trims_a_busy_reader_even_when_old :: proc(t: ^testing.T) {
	pool: Reader_Pool
	reader_pool_init(&pool, 2)
	reader_pool_begin_frame(&pool)
	pinned, _ := reader_pool_acquire(&pool, 1)
	pool.frames[pinned.slot] = 0
	trim := reader_pool_end_frame(&pool)
	testing.expect(t, trim.count == 0, "a busy reader is never trimmed")
	testing.expect_value(t, pool.keys[pinned.slot], 1)
}

@(test)
test_reader_pool_clear_is_a_full_terminal_reset :: proc(t: ^testing.T) {
	pool: Reader_Pool
	reader_pool_init(&pool, 2)
	reader_pool_begin_frame(&pool)
	_, _ = reader_pool_acquire(&pool, 1)
	reader_pool_opened(&pool)
	reader_pool_clear(&pool)
	testing.expect_value(t, pool.count, 0)
	testing.expect_value(t, pool.peak, 0)
	testing.expect_value(t, pool.opens, 0)
	testing.expect_value(t, pool.evictions, 0)
	testing.expect_value(t, pool.frame, 0)
	testing.expect_value(t, pool.tick, 0)
	testing.expect_value(t, pool.capacity, 0)
	for index in 0 ..< READER_POOL_MAX {
		testing.expect_value(t, pool.keys[index], -1)
		testing.expect(t, !pool.busy[index])
	}
}

@(test)
test_reader_pool_capacity_is_clamped :: proc(t: ^testing.T) {
	pool: Reader_Pool
	reader_pool_init(&pool, READER_POOL_MAX + 10)
	testing.expect_value(t, pool.capacity, READER_POOL_MAX)
	reader_pool_init(&pool, 0)
	testing.expect_value(t, pool.capacity, 1)
}
