package player_state

import "core:testing"

fill :: proc(queue: ^Queue, count: int) {
	for _ in 0 ..< count {
		slot, ok := take_free(queue)
		if !ok {
			return
		}
		_ = push(queue, slot)
	}
}

@(test)
test_init_fills_the_free_list :: proc(t: ^testing.T) {
	queue := init()
	testing.expect(t, valid(&queue), "the initial queue is valid")
	testing.expect(t, queue.free_len == SLOTS, "every slot starts free")
	testing.expect(t, queue.len == 0, "the queue starts empty")
	testing.expect(t, queue.presenting == -1, "nothing is presenting")
}

@(test)
test_take_free_and_release_round_trip :: proc(t: ^testing.T) {
	queue := init()
	slot, ok := take_free(&queue)
	testing.expect(t, ok, "a free slot is available")
	testing.expect(t, queue.free_len == SLOTS - 1, "taking a slot shrinks the free list")
	testing.expect(t, release(&queue, slot), "the slot is released")
	testing.expect(t, queue.free_len == SLOTS, "releasing restores the free list")
	testing.expect(t, valid(&queue), "the queue stays valid")

	_, empty := take_free(&queue)
	testing.expect(t, empty, "a slot is still available")
	for _ in 0 ..< SLOTS - 1 {
		_, _ = take_free(&queue)
	}
	_, missing := take_free(&queue)
	testing.expect(t, !missing, "an empty free list reports no slot")
}

@(test)
test_queue_preserves_order_across_wrap :: proc(t: ^testing.T) {
	queue := init()
	fill(&queue, 3)
	testing.expect(t, valid(&queue), "a filled queue is valid")

	first, _ := oldest(&queue)
	last, _ := newest(&queue)
	testing.expect(t, first != last, "the oldest and newest differ")
	testing.expect(t, queue.len == 3, "three slots are queued")

	slot, ok := pop_oldest(&queue)
	testing.expect(t, ok, "the oldest slot pops")
	testing.expect(t, slot == first, "the oldest slot is returned first")
	testing.expect(t, release(&queue, slot), "the popped slot is released")
	testing.expect(t, valid(&queue), "the queue stays valid after a pop")

	next, _ := take_free(&queue)
	testing.expect(t, push(&queue, next), "a slot can be pushed after a pop")
	testing.expect(t, valid(&queue), "the wrapped queue is valid")
	testing.expect(t, queue.len == 3, "the queue length is restored")
}

@(test)
test_take_at_keeps_the_neighbours :: proc(t: ^testing.T) {
	queue := init()
	fill(&queue, 4)
	first, _ := oldest(&queue)
	last, _ := newest(&queue)

	middle, ok := take_at(&queue, 1)
	testing.expect(t, ok, "the middle entry is taken")
	testing.expect(t, queue.len == 3, "taking shrinks the queue")
	queue.presenting = middle
	testing.expect(t, valid(&queue), "the taken entry presents without disturbing the rest")
	testing.expect(t, middle != first && middle != last, "a middle slot is returned")
	kept_first, _ := oldest(&queue)
	kept_last, _ := newest(&queue)
	testing.expect(t, kept_first == first, "the entry before is kept")
	testing.expect(t, kept_last == last, "the entry after is kept")

	_, missing := take_at(&queue, queue.len)
	testing.expect(t, !missing, "an index past the end reports no slot")
}

@(test)
test_full_queue_rejects_push :: proc(t: ^testing.T) {
	queue := init()
	fill(&queue, SLOTS)
	testing.expect(t, queue.len == SLOTS, "the queue is full")
	testing.expect(t, valid(&queue), "a full queue is valid")
	testing.expect(t, !push(&queue, 0), "a full queue rejects another slot")
}

@(test)
test_apply_selection_drops_skips_and_presents :: proc(t: ^testing.T) {
	queue := init()
	fill(&queue, 4)
	first, _ := oldest(&queue)

	slot, drained, ok := apply_selection(&queue, 1, 1)
	testing.expect(t, ok, "a valid selection applies")
	testing.expect(t, slot != first, "the dropped slot is not presented")
	testing.expect(t, drained == 2, "the drained count covers dropped and skipped entries")
	testing.expect(t, queue.presenting == slot, "the chosen slot is presenting")
	testing.expect(t, queue.len == 1, "the dropped and skipped slots leave the queue")
	testing.expect(t, valid(&queue), "the queue stays valid")
}

@(test)
test_apply_selection_drains_every_slot_when_all_stale :: proc(t: ^testing.T) {
	queue := init()
	fill(&queue, 3)
	free_before := queue.free_len

	slot, drained, ok := apply_selection(&queue, queue.len, -1)
	testing.expect(t, !ok, "an all-stale selection presents nothing")
	testing.expect(t, slot == -1, "an all-stale selection returns no slot")
	testing.expect(t, drained == 3, "every queued slot is counted as drained")
	testing.expect(t, queue.len == 0, "the queue is empty")
	testing.expect(t, queue.presenting == -1, "the presenter is unchanged")
	testing.expect(t, queue.free_len == free_before + 3, "every drained slot is free")
	testing.expect(t, valid(&queue), "the drained queue is valid")
}

@(test)
test_apply_selection_drains_only_the_stale_prefix :: proc(t: ^testing.T) {
	queue := init()
	fill(&queue, 3)
	free_before := queue.free_len

	slot, drained, ok := apply_selection(&queue, 1, 2)
	testing.expect(t, !ok, "a choice beyond the drained queue is rejected")
	testing.expect(t, slot == -1, "the rejected selection returns no slot")
	testing.expect(t, drained == 1, "only the dropped prefix counts as drained")
	testing.expect(t, queue.len == 2, "the unselected entries stay queued")
	testing.expect(t, queue.free_len == free_before + 1, "only the prefix is released")
	testing.expect(t, queue.presenting == -1, "the presenter is unchanged")
	testing.expect(t, valid(&queue), "the partially drained queue is valid")
}

@(test)
test_apply_selection_rejects_out_of_range :: proc(t: ^testing.T) {
	queue := init()
	fill(&queue, 2)
	before := queue

	_, drained_dropped, negative_dropped := apply_selection(&queue, -1, 0)
	testing.expect(t, !negative_dropped, "a negative drop count is rejected")
	testing.expect(t, drained_dropped == 0, "a rejection drains nothing")
	testing.expect(t, queue == before, "a rejected drop count does not change the queue")

	_, drained_chosen, negative_chosen := apply_selection(&queue, 0, -2)
	testing.expect(t, !negative_chosen, "a negative choice beyond the sentinel is rejected")
	testing.expect(t, drained_chosen == 0, "the rejected choice drains nothing")
	testing.expect(t, queue == before, "a rejected choice does not change the queue")

	_, drained_beyond, beyond := apply_selection(&queue, 3, 0)
	testing.expect(t, !beyond, "a drop count beyond the queue is rejected")
	testing.expect(t, drained_beyond == 0, "the rejected drop count drains nothing")
	testing.expect(t, queue == before, "a drop count beyond the queue keeps the queue")
	testing.expect(t, valid(&queue), "the rejected queue stays valid")
}

@(test)
test_clear_and_release_presenting_restore_all_slots :: proc(t: ^testing.T) {
	queue := init()
	fill(&queue, 2)
	_, _, _ = apply_selection(&queue, 0, 0)
	fill(&queue, 2)

	clear_queued(&queue)
	release_presenting(&queue)
	testing.expect(t, queue.len == 0, "clearing empties the queue")
	testing.expect(t, queue.presenting == -1, "releasing clears the presenter")
	testing.expect(t, queue.free_len == SLOTS, "every slot is free again")
	testing.expect(t, valid(&queue), "the cleared queue is valid")
}
