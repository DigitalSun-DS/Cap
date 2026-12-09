package context_owner

import "core:testing"

@(test)
test_default_policy_is_not_zero :: proc(t: ^testing.T) {
	policy := init()
	testing.expect(t, policy.aging == DEFAULT_AGING, "the deployed aging is set")
	testing.expect(t, policy.aging > 0, "aging is enabled by default")
}

@(test)
test_uncontended_take :: proc(t: ^testing.T) {
	policy := init()
	ticket := enter(&policy, .Scrub)
	testing.expect(t, can_take(&policy, ticket), "the free resource is takeable")
	testing.expect(t, take(&policy, ticket), "the ticket takes the resource")
	_, held := owner(&policy)
	testing.expect(t, held, "the resource is held")
	testing.expect_value(t, grants(&policy, .Scrub), u64(1))
	testing.expect_value(t, waiter_count(&policy, .Scrub), 0)
}

@(test)
test_program_preempts_lower_waiters :: proc(t: ^testing.T) {
	policy := init()
	low := enter(&policy, .Scrub)
	testing.expect(t, take(&policy, low), "the first waiter takes it")
	_ = enter(&policy, .Scrub)
	_ = enter(&policy, .Program)
	release(&policy, .Scrub)
	testing.expect(t, policy.has_turn, "a next turn is pending")
	testing.expect(t, policy.turn == .Program, "the program class is chosen first")
}

@(test)
test_aging_promotes_a_skipped_class :: proc(t: ^testing.T) {
	policy := init(aging = 2)
	holder := enter(&policy, .Program)
	take(&policy, holder)
	_ = enter(&policy, .Scrub)
	first := enter(&policy, .Program)
	second := enter(&policy, .Program)
	release(&policy, .Program)
	testing.expect(t, policy.turn == .Program, "the first turn goes to the program class")
	testing.expect(t, take(&policy, first), "the first program ticket takes the turn")
	release(&policy, .Program)
	testing.expect(t, policy.turn == .Program, "a program waiter is still present")
	testing.expect(t, take(&policy, second), "the second program ticket takes the turn")
	release(&policy, .Program)
	testing.expect(t, policy.turn == .Scrub, "the aged scrub class preempts the program class")
}

@(test)
test_fifo_within_a_class :: proc(t: ^testing.T) {
	policy := init()
	first := enter(&policy, .Composite)
	second := enter(&policy, .Composite)
	testing.expect(t, take(&policy, first), "the oldest ticket takes it")
	testing.expect(t, !take(&policy, second), "the younger ticket waits for the holder")
	release(&policy, .Composite)
	testing.expect(t, take(&policy, second), "the younger ticket takes the next turn")
}

@(test)
test_release_without_waiters_clears_turn :: proc(t: ^testing.T) {
	policy := init()
	ticket := enter(&policy, .Export)
	take(&policy, ticket)
	release(&policy, .Export)
	testing.expect(t, !policy.has_turn, "no turn is pending")
	testing.expect(t, !policy.active, "the resource is free")
}

@(test)
test_release_from_a_non_owner_is_ignored :: proc(t: ^testing.T) {
	policy := init()
	ticket := enter(&policy, .Scrub)
	take(&policy, ticket)
	release(&policy, .Export)
	_, held := owner(&policy)
	testing.expect(t, held, "the scrub class still holds it")
}

@(test)
test_multiple_classes_wait_in_priority_order :: proc(t: ^testing.T) {
	policy := init()
	holder := enter(&policy, .Composite)
	take(&policy, holder)
	_ = enter(&policy, .Export)
	_ = enter(&policy, .Scrub)
	_ = enter(&policy, .Program)
	release(&policy, .Composite)
	testing.expect(t, policy.turn == .Program, "the highest class waits first")
}

@(test)
test_program_first_then_the_next_class_is_not_lost :: proc(t: ^testing.T) {
	policy := init()
	holder := enter(&policy, .Scrub)
	take(&policy, holder)
	program := enter(&policy, .Program)
	scrub := enter(&policy, .Scrub)
	release(&policy, .Scrub)
	testing.expect(t, policy.turn == .Program, "program wins the first turn")
	testing.expect(t, take(&policy, program), "the program ticket takes it")
	release(&policy, .Program)
	testing.expect(t, policy.turn == .Scrub, "the scrub turn was not lost")
	testing.expect(t, take(&policy, scrub), "the scrub ticket takes it")
}

@(test)
test_reset_invalidates_old_tickets_but_not_new_ones :: proc(t: ^testing.T) {
	policy := init()
	old := enter(&policy, .Scrub)
	_ = enter(&policy, .Program)
	reset(&policy)
	testing.expect(t, stale(&policy, old), "a pre-reset ticket is stale")
	testing.expect(t, !can_take(&policy, old), "a stale ticket can never take the resource")

	fresh := enter(&policy, .Scrub)
	testing.expect(t, !stale(&policy, fresh), "a ticket entered after the reset is current")
	testing.expect(t, take(&policy, fresh), "the fresh ticket takes the resource")
}
