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

@(test)
test_batch_wait_only_accepts_a_signaled_event :: proc(t: ^testing.T) {
	testing.expect_value(t, batch_wait_state(S_OK_HR), Batch_Wait.Signaled)
	testing.expect_value(t, batch_wait_state(S_FALSE_HR), Batch_Wait.Not_Ready)
	testing.expect_value(t, batch_wait_state(DXGI_ERROR_DEVICE_REMOVED_HR), Batch_Wait.Failed)
	testing.expect_value(t, batch_wait_state(BATCH_WAIT_TIMEOUT_HR), Batch_Wait.Failed)
}

@(test)
test_batch_wait_step_retries_then_times_out :: proc(t: ^testing.T) {
	state, result := batch_wait_step(S_OK_HR, 0)
	testing.expect_value(t, state, Batch_Wait.Signaled)
	testing.expect_value(t, result, S_OK_HR)

	state, result = batch_wait_step(S_FALSE_HR, 0)
	testing.expect_value(t, state, Batch_Wait.Not_Ready)
	testing.expect_value(t, result, S_FALSE_HR)

	state, result = batch_wait_step(S_FALSE_HR, BATCH_WAIT_LIMIT)
	testing.expect_value(t, state, Batch_Wait.Failed)
	testing.expect_value(t, result, BATCH_WAIT_TIMEOUT_HR)

	removed := DXGI_ERROR_DEVICE_REMOVED_HR
	state, result = batch_wait_step(removed, 0)
	testing.expect_value(t, state, Batch_Wait.Failed)
	testing.expect_value(t, result, removed)
}

@(test)
test_size_change_abandons_the_copy_batch_before_clearing :: proc(t: ^testing.T) {
	reader := Reader{}
	reader.retained.has_desc = true
	reader.retained.desc = {Width = 1, Height = 1, Format = .B8G8R8A8_UNORM}
	held := Fake_Sample{}
	reader.copy_batch.pending[0] = Pending_Copy{sample = fake_sample(&held)}
	reader.copy_batch.count = 1

	_, ok := acquire_texture(&reader, {Width = 2, Height = 1, Format = .B8G8R8A8_UNORM})

	testing.expect(t, !ok, "no device creates no texture")
	testing.expect_value(t, reader.copy_batch.count, 0)
	testing.expect_value(t, held.releases, 1)
}
