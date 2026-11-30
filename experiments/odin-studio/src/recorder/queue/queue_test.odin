package queue

import "core:testing"

expect_no_duplicate_free_slots :: proc(t: ^testing.T, q: ^Frame_Queue) {
	for i in 0 ..< q.free_count {
		for j in i + 1 ..< q.free_count {
			testing.expectf(
				t,
				q.free[i] != q.free[j],
				"slot %d appears twice in the free list",
				q.free[i],
			)
		}
	}
}

@(test)
test_frame_queue_fifo_order :: proc(t: ^testing.T) {
	q: Frame_Queue
	frame_queue_init(&q, 4)
	defer frame_queue_destroy(&q)

	for i in 0 ..< 3 {
		frame := [4]u8{u8(i), 0, 0, 0}
		dropped, ok := frame_queue_push(&q, frame[:])
		testing.expectf(t, ok && !dropped, "push %d: dropped=%v ok=%v", i, dropped, ok)
	}

	for i in 0 ..< 3 {
		entry, ok := frame_queue_take(&q)
		testing.expectf(t, ok, "take %d failed", i)
		testing.expectf(t, entry.index == u64(i), "take %d: index %d, want %d", i, entry.index, i)
		payload := q.buffers[entry.slot][0]
		testing.expectf(t, payload == u8(i), "take %d: payload %d, want %d", i, payload, i)
		frame_queue_release(&q, entry.slot)
	}

	_, ok := frame_queue_take(&q)
	testing.expectf(t, !ok, "take on an empty queue should fail")
}

@(test)
test_frame_queue_evicts_oldest_when_full :: proc(t: ^testing.T) {
	q: Frame_Queue
	frame_queue_init(&q, 1)
	defer frame_queue_destroy(&q)

	for i in 0 ..< CAPTURE_QUEUE_BUFFERS {
		frame := [1]u8{u8(i)}
		dropped, ok := frame_queue_push(&q, frame[:])
		testing.expectf(t, ok && !dropped, "fill %d: dropped=%v ok=%v", i, dropped, ok)
	}
	testing.expectf(t, q.free_count == 0, "free_count %d after filling, want 0", q.free_count)

	frame := [1]u8{200}
	dropped, ok := frame_queue_push(&q, frame[:])
	testing.expectf(t, ok && dropped, "full push: dropped=%v ok=%v", dropped, ok)

	for want in 1 ..< CAPTURE_QUEUE_BUFFERS {
		entry, taken := frame_queue_take(&q)
		testing.expectf(t, taken, "take after eviction %d failed", want)
		testing.expectf(t, entry.index == u64(want), "index %d, want %d", entry.index, want)
		payload := q.buffers[entry.slot][0]
		testing.expectf(t, payload == u8(want), "payload %d, want %d", payload, want)
	}

	entry, taken := frame_queue_take(&q)
	testing.expectf(t, taken, "take of the newly pushed frame failed")
	testing.expectf(
		t,
		entry.index == u64(CAPTURE_QUEUE_BUFFERS),
		"newest index %d, want %d",
		entry.index,
		CAPTURE_QUEUE_BUFFERS,
	)
	payload := q.buffers[entry.slot][0]
	testing.expectf(t, payload == 200, "newest payload %d, want 200", payload)
}

@(test)
test_frame_queue_next_index_monotonic_across_eviction :: proc(t: ^testing.T) {
	q: Frame_Queue
	frame_queue_init(&q, 1)
	defer frame_queue_destroy(&q)

	total := CAPTURE_QUEUE_BUFFERS * 3
	for i in 0 ..< total {
		frame := [1]u8{u8(i)}
		_, ok := frame_queue_push(&q, frame[:])
		testing.expectf(t, ok, "push %d failed", i)
	}
	testing.expectf(t, q.next_index == u64(total), "next_index %d, want %d", q.next_index, total)

	want := u64(total - CAPTURE_QUEUE_BUFFERS)
	for {
		entry, taken := frame_queue_take(&q)
		if !taken {
			break
		}
		testing.expectf(t, entry.index == want, "index %d, want %d", entry.index, want)
		payload := q.buffers[entry.slot][0]
		testing.expectf(t, payload == u8(entry.index), "payload %d, want %d", payload, entry.index)
		want += 1
	}
	testing.expectf(
		t,
		want == u64(total),
		"drained through %d, want %d",
		want - 1,
		total - 1,
	)
}

@(test)
test_frame_queue_claim_respects_target_and_final_limit :: proc(t: ^testing.T) {
	q: Frame_Queue
	frame_queue_init(&q, 1)
	defer frame_queue_destroy(&q)

	for want in 0 ..< 3 {
		index, ok := frame_queue_claim(&q, 3)
		testing.expectf(t, ok, "claim %d should succeed", want)
		testing.expectf(t, index == want, "claim %d returned %d", want, index)
	}

	index, ok := frame_queue_claim(&q, 3)
	testing.expectf(t, !ok, "claim past the target should fail")
	testing.expectf(t, index == 3, "failed claim returned %d, want 3", index)

	limit := frame_queue_finish(&q, 5)
	testing.expectf(t, limit == 5, "finish returned %d, want 5", limit)
	testing.expectf(t, frame_queue_finished(&q), "queue should report finished")

	for want in 3 ..< 5 {
		claimed: bool
		index, claimed = frame_queue_claim(&q, 100)
		testing.expectf(t, claimed, "claim %d after finish should succeed", want)
		testing.expectf(t, index == want, "claim %d after finish returned %d", want, index)
	}
	_, ok = frame_queue_claim(&q, 100)
	testing.expectf(t, !ok, "claim past the final limit should fail")
}

@(test)
test_frame_queue_finish_never_truncates_encoded :: proc(t: ^testing.T) {
	q: Frame_Queue
	frame_queue_init(&q, 1)
	defer frame_queue_destroy(&q)

	for i in 0 ..< 4 {
		_, ok := frame_queue_claim(&q, 4)
		testing.expectf(t, ok, "claim %d should succeed", i)
	}

	limit := frame_queue_finish(&q, 1)
	testing.expectf(t, limit == 4, "finish returned %d, want 4", limit)

	_, ok := frame_queue_claim(&q, 100)
	testing.expectf(t, !ok, "claim past the raised final limit should fail")
}

@(test)
test_frame_queue_closed_rejects_push_but_drains :: proc(t: ^testing.T) {
	q: Frame_Queue
	frame_queue_init(&q, 1)
	defer frame_queue_destroy(&q)

	frame := [1]u8{7}
	for i in 0 ..< 2 {
		_, ok := frame_queue_push(&q, frame[:])
		testing.expectf(t, ok, "push %d failed", i)
	}
	testing.expectf(t, !frame_queue_finished(&q), "queue should be open")

	frame_queue_finish(&q, 2)
	testing.expectf(t, frame_queue_finished(&q), "queue should be finished")

	_, pushed := frame_queue_push(&q, frame[:])
	testing.expectf(t, !pushed, "push after finish should fail")

	for want in 0 ..< 2 {
		entry, taken := frame_queue_take(&q)
		testing.expectf(t, taken, "drain %d failed", want)
		testing.expectf(t, entry.index == u64(want), "drain %d index %d", want, entry.index)
	}

	_, taken := frame_queue_take(&q)
	testing.expectf(t, !taken, "take after draining a closed queue should fail")
}

@(test)
test_frame_queue_release_is_idempotent :: proc(t: ^testing.T) {
	q: Frame_Queue
	frame_queue_init(&q, 1)
	defer frame_queue_destroy(&q)

	frame := [1]u8{9}
	for _ in 0 ..< 2 {
		_, ok := frame_queue_push(&q, frame[:])
		testing.expectf(t, ok, "push failed")
	}
	first, _ := frame_queue_take(&q)
	_, _ = frame_queue_take(&q)

	frame_queue_release(&q, first.slot)
	frame_queue_release(&q, first.slot)

	expect := CAPTURE_QUEUE_BUFFERS - 1
	testing.expectf(t, q.free_count == expect, "free_count %d after double release, want %d", q.free_count, expect)
	expect_no_duplicate_free_slots(t, &q)

	for _ in 0 ..< expect {
		_, ok := frame_queue_push(&q, frame[:])
		testing.expectf(t, ok, "refill push failed")
	}

	seen: [CAPTURE_QUEUE_BUFFERS]bool
	for _ in 0 ..< expect {
		entry, taken := frame_queue_take(&q)
		testing.expectf(t, taken, "refill take failed")
		testing.expectf(t, !seen[entry.slot], "slot %d handed out twice", entry.slot)
		seen[entry.slot] = true
	}
}

@(test)
test_frame_queue_release_ignores_invalid_slots :: proc(t: ^testing.T) {
	q: Frame_Queue
	frame_queue_init(&q, 1)
	defer frame_queue_destroy(&q)

	frame_queue_release(&q, -1)
	frame_queue_release(&q, CAPTURE_QUEUE_BUFFERS)
	testing.expectf(
		t,
		q.free_count == CAPTURE_QUEUE_BUFFERS,
		"free_count %d after invalid releases, want %d",
		q.free_count,
		CAPTURE_QUEUE_BUFFERS,
	)
	expect_no_duplicate_free_slots(t, &q)
}
