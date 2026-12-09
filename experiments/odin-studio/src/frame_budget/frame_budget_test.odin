package frame_budget

import "core:testing"
import "core:thread"

@(test)
test_default_config_is_not_zero :: proc(t: ^testing.T) {
	config := default_config()
	testing.expect(t, config.limit > 0, "the deployed limit is set")
	for rank in 0 ..< PRIORITY_COUNT {
		testing.expect(t, config.caps[rank] > 0, "every deployed class has a cap")
	}
}

@(test)
test_program_is_always_admitted :: proc(t: ^testing.T) {
	state := init({limit = 100})
	decision := reserve(&state, .Program, 60)
	testing.expect(t, decision.admitted, "the program class is admitted")
	testing.expect(t, !decision.over_budget, "60 of 100 is inside the budget")
	testing.expect_value(t, usage(&state, .Program), 60)
	testing.expect_value(t, total_usage(&state), 60)
}

@(test)
test_program_over_budget_is_admitted_and_reported :: proc(t: ^testing.T) {
	state := init({limit = 100})
	decision := reserve(&state, .Program, 120)
	testing.expect(t, decision.admitted, "the program class is never denied")
	testing.expect(t, decision.over_budget, "the reservation pushed the total over the limit")
	testing.expect_value(t, total_usage(&state), 120)
	testing.expect(t, over_budget(&state), "the state is over budget")
}

@(test)
test_program_exceeds_while_a_lower_class_is_denied :: proc(t: ^testing.T) {
	state := init({limit = 100})
	testing.expect(t, reserve(&state, .Program, 150).admitted, "program commits over the limit")
	testing.expect(t, !reserve(&state, .Composite, 1).admitted, "a lower class is denied")
	testing.expect_value(t, usage(&state, .Composite), 0)
	testing.expect_value(t, total_usage(&state), 150)
}

@(test)
test_follower_denied_when_program_fills_the_budget :: proc(t: ^testing.T) {
	state := init({limit = 100})
	reserve(&state, .Program, 100)
	decision := reserve(&state, .Composite, 10)
	testing.expect(t, !decision.admitted, "a follower cannot exceed the remaining budget")
	testing.expect_value(t, usage(&state, .Composite), 0)
}

@(test)
test_reserve_does_not_evict_another_owner :: proc(t: ^testing.T) {
	state := init({limit = 100})
	reserve(&state, .Export, 40)
	reserve(&state, .Scrub, 60)
	testing.expect(t, !reserve(&state, .Composite, 30).admitted, "the ledger never frees another owner")
	testing.expect_value(t, usage(&state, .Export), 40)
	testing.expect_value(t, usage(&state, .Scrub), 60)
	testing.expect_value(t, total_usage(&state), 100)
}

@(test)
test_denied_reservation_changes_nothing :: proc(t: ^testing.T) {
	state := init({limit = 100})
	reserve(&state, .Program, 100)
	decision := reserve(&state, .Scrub, 10)
	testing.expect(t, !decision.admitted, "the reservation is denied")
	testing.expect_value(t, total_usage(&state), 100)
	testing.expect_value(t, usage(&state, .Scrub), 0)
}

@(test)
test_release_accounts_per_class :: proc(t: ^testing.T) {
	state := init({limit = 100})
	reserve(&state, .Program, 30)
	reserve(&state, .Composite, 20)
	release(&state, .Program, 10)
	testing.expect_value(t, usage(&state, .Program), 20)
	testing.expect_value(t, usage(&state, .Composite), 20)
	testing.expect_value(t, total_usage(&state), 40)
	release(&state, .Program, 100)
	testing.expect_value(t, usage(&state, .Program), 0)
	testing.expect_value(t, total_usage(&state), 20)
}

@(test)
test_release_never_goes_negative :: proc(t: ^testing.T) {
	state := init({limit = 100})
	commit(&state, .Scrub, 10)
	release(&state, .Scrub, 1000)
	testing.expect_value(t, usage(&state, .Scrub), 0)
	testing.expect_value(t, total_usage(&state), 0)
	release(&state, .Program, 5)
	testing.expect(t, total_usage(&state) >= 0, "the total never goes negative")
}

@(test)
test_zero_and_negative_sizes_are_admitted_without_accounting :: proc(t: ^testing.T) {
	state := init({limit = 100})
	testing.expect(t, reserve(&state, .Scrub, 0).admitted, "a zero reservation is a no-op")
	testing.expect(t, reserve(&state, .Scrub, -5).admitted, "a negative reservation is a no-op")
	testing.expect_value(t, total_usage(&state), 0)
	release(&state, .Scrub, -5)
	testing.expect_value(t, total_usage(&state), 0)
}

@(test)
test_per_class_caps_bound_usage :: proc(t: ^testing.T) {
	caps: [PRIORITY_COUNT]int
	caps[Priority.Composite] = 100
	state := init({limit = 1000, caps = caps})
	testing.expect(t, !reserve(&state, .Composite, 150).admitted, "the class cap denies the reservation")
	testing.expect(t, reserve(&state, .Composite, 100).admitted, "the cap is admitted exactly")
	testing.expect(t, !reserve(&state, .Composite, 1).admitted, "the cap is a hard ceiling")
	testing.expect_value(t, usage(&state, .Composite), 100)
}

@(test)
test_program_ignores_its_cap :: proc(t: ^testing.T) {
	caps: [PRIORITY_COUNT]int
	caps[Priority.Program] = 10
	state := init({limit = 100, caps = caps})
	testing.expect(t, reserve(&state, .Program, 50).admitted, "the program class is never denied")
	testing.expect_value(t, usage(&state, .Program), 50)
}

@(test)
test_commit_holds_bytes_over_budget :: proc(t: ^testing.T) {
	state := init({limit = 100})
	reserve(&state, .Program, 100)
	decision := commit(&state, .Scrub, 10)
	testing.expect(t, decision.admitted, "a commit always holds")
	testing.expect(t, decision.over_budget, "the commit is reported over budget")
	testing.expect_value(t, usage(&state, .Scrub), 10)
	testing.expect_value(t, total_usage(&state), 110)
}

@(test)
test_saturating_arithmetic :: proc(t: ^testing.T) {
	testing.expect_value(t, add_bytes(max(int), 1), max(int))
	testing.expect_value(t, add_bytes(min(int), -1), min(int))
	state := init({limit = 100})
	decision := reserve(&state, .Program, max(int))
	testing.expect(t, decision.admitted, "a huge program request is admitted")
	testing.expect_value(t, total_usage(&state), max(int))
	testing.expect(t, !reserve(&state, .Scrub, 1).admitted, "a follower cannot add past the saturated total")
}

@(test)
test_prefetch_is_denied_by_its_cap_and_the_remaining_budget :: proc(t: ^testing.T) {
	caps: [PRIORITY_COUNT]int
	caps[Priority.Prefetch] = 32
	state := init({limit = 100, caps = caps})
	testing.expect(t, reserve(&state, .Prefetch, 32).admitted, "inside its own cap")
	testing.expect(t, !reserve(&state, .Prefetch, 1).admitted, "the prefetch cap is a hard ceiling")
	testing.expect_value(t, usage(&state, .Prefetch), 32)

	other := init({limit = 100})
	reserve(&other, .Scrub, 90)
	testing.expect(t, !reserve(&other, .Prefetch, 20).admitted, "prefetch only takes what higher classes leave")
	testing.expect_value(t, usage(&other, .Prefetch), 0)
	testing.expect(t, reserve(&other, .Prefetch, 10).admitted, "the remainder is admitted")
	testing.expect_value(t, total_usage(&other), 100)
}

STRESS_THREADS :: 8
STRESS_STEPS :: 2000

Stress_Worker :: struct {
	shared:      ^Shared,
	commit_only: bool,
}

stress_body :: proc(t: ^thread.Thread) {
	worker := cast(^Stress_Worker)t.data
	for _ in 0 ..< STRESS_STEPS {
		if worker.commit_only {
			_ = shared_commit(worker.shared, .Scrub, 1)
		} else if !shared_reserve(worker.shared, .Scrub, 1).admitted {
			_ = shared_commit(worker.shared, .Scrub, 1)
		}
	}
}

@(test)
test_shared_concurrent_accounting :: proc(t: ^testing.T) {
	shared := shared_init({limit = 1 << 40})
	workers: [STRESS_THREADS]Stress_Worker
	threads: [STRESS_THREADS]^thread.Thread
	for index in 0 ..< STRESS_THREADS {
		workers[index] = {shared = &shared, commit_only = index % 2 == 1}
		threads[index] = thread.create(stress_body)
		testing.expect(t, threads[index] != nil, "the stress thread is created")
		threads[index].data = rawptr(&workers[index])
		thread.start(threads[index])
	}
	for index in 0 ..< STRESS_THREADS {
		thread.join(threads[index])
		thread.destroy(threads[index])
	}
	expected := STRESS_THREADS * STRESS_STEPS
	testing.expect_value(t, shared_usage(&shared, .Scrub), expected)
	testing.expect_value(t, shared_total(&shared), expected)
	shared_release(&shared, .Scrub, expected)
	testing.expect_value(t, shared_total(&shared), 0)
}

@(test)
test_reset_clears_usage :: proc(t: ^testing.T) {
	state := init({limit = 100})
	reserve(&state, .Program, 30)
	reserve(&state, .Scrub, 20)
	reset(&state)
	testing.expect_value(t, total_usage(&state), 0)
	testing.expect_value(t, usage(&state, .Program), 0)
	testing.expect_value(t, usage(&state, .Scrub), 0)
}

@(test)
test_invalid_config_is_clamped :: proc(t: ^testing.T) {
	state := init({limit = -10})
	testing.expect_value(t, limit(&state), 0)
}
