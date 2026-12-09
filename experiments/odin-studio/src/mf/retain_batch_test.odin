package mf

import "core:testing"

import "window"

@(test)
test_copy_batch_clamps_to_the_decoder_pool_bound :: proc(t: ^testing.T) {
	testing.expect(t, copy_batch_clamp(0) == 1, "a zero batch keeps one copy per turn")
	testing.expect(t, copy_batch_clamp(1) == 1, "one disables batching")
	testing.expect(t, copy_batch_clamp(6) == 6, "a tuning value is kept")
	testing.expect(t, copy_batch_clamp(COPY_BATCH_MAX + 1) == COPY_BATCH_MAX, "a large batch is capped")
}

@(test)
test_retain_kind_classifies_against_the_request_partition :: proc(t: ^testing.T) {
	partition := window.Partition {
		active  = {lo = 1000, hi = 1999, on = true},
		reserve = {lo = 2000, hi = 2800, on = true},
	}
	testing.expect_value(t, retain_kind(partition, 1500), window.Kind.Active)
	testing.expect_value(t, retain_kind(partition, 500), window.Kind.Prefetch)
	testing.expect_value(t, retain_kind(partition, 2400), window.Kind.Reserve)
	testing.expect_value(t, retain_kind({}, 1500), window.Kind.Prefetch)
}

@(test)
test_retain_kind_for_keeps_a_prefetch_best_effort :: proc(t: ^testing.T) {
	partition := window.Partition {
		active  = {lo = 1000, hi = 1999, on = true},
		reserve = {lo = 2000, hi = 2800, on = true},
	}
	testing.expect_value(t, retain_kind_for(partition, 1500, .Fill), window.Kind.Active)
	testing.expect_value(t, retain_kind_for(partition, 1500, .Prefetch), window.Kind.Prefetch)
	testing.expect_value(t, retain_kind_for(partition, 2400, .Prefetch), window.Kind.Prefetch)
}

@(test)
test_retain_failed_only_counts_the_fill_path :: proc(t: ^testing.T) {
	reader := Reader{}
	retain_failed(&reader, .Prefetch)
	testing.expect_value(t, reader.retention_failures, 0)
	retain_failed(&reader, .Fill)
	testing.expect_value(t, reader.retention_failures, 1)
}
