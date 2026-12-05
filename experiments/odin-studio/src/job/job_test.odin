package job

import "core:testing"

Fake_Port :: struct {
	run_calls:       int,
	cancel_calls:    int,
	progress_calls:  int,
	cancelled_calls: int,
	run_ok:          bool,
	run_err:         string,
	progress_value:  f64,
	cancelled_value: bool,
}

fake_run :: proc(ctx: rawptr, control: rawptr) -> (ok: bool, err: string) {
	fake := cast(^Fake_Port)ctx
	fake.run_calls += 1
	return fake.run_ok, fake.run_err
}

fake_cancel :: proc(ctx: rawptr, control: rawptr) {
	fake := cast(^Fake_Port)ctx
	fake.cancel_calls += 1
}

fake_progress :: proc(ctx: rawptr, control: rawptr) -> f64 {
	fake := cast(^Fake_Port)ctx
	fake.progress_calls += 1
	return fake.progress_value
}

fake_cancelled :: proc(ctx: rawptr, control: rawptr) -> bool {
	fake := cast(^Fake_Port)ctx
	fake.cancelled_calls += 1
	return fake.cancelled_value
}

fake_port :: proc(fake: ^Fake_Port, control: rawptr = nil) -> Port {
	return {
		ctx = rawptr(fake),
		control = control,
		run = fake_run,
		cancel = fake_cancel,
		progress = fake_progress,
		cancelled = fake_cancelled,
	}
}

free_taken :: proc(output, message: string) {
	if output != "" {
		delete(output)
	}
	if message != "" {
		delete(message)
	}
}

@(test)
test_start_rejects_double_start :: proc(t: ^testing.T) {
	engine: Engine
	defer shutdown(&engine)

	ok, err := start(&engine, "first.mp4")
	testing.expect(t, ok, "the first start must be accepted")
	testing.expect_value(t, err, "")
	testing.expect_value(t, engine.output, "first.mp4")

	again, again_err := start(&engine, "second.mp4")
	testing.expect(t, !again, "a running job cannot start again")
	testing.expect_value(t, again_err, "an export is already running")
	testing.expect_value(t, engine.output, "first.mp4")
}

@(test)
test_start_rejects_empty_output :: proc(t: ^testing.T) {
	engine: Engine
	defer shutdown(&engine)

	ok, err := start(&engine, "")
	testing.expect(t, !ok, "an empty output must be rejected")
	testing.expect_value(t, err, "no output path")
	testing.expect(t, !active(&engine), "a rejected start leaves the job idle")

	accepted, accepted_err := start(&engine, "out.mp4")
	testing.expect(t, accepted, "a rejected start does not poison the engine")
	testing.expect_value(t, accepted_err, "")
}

@(test)
test_start_rejects_until_completion_is_taken :: proc(t: ^testing.T) {
	engine: Engine
	defer shutdown(&engine)

	start(&engine, "out.mp4")
	begin(&engine, 1_000_000_000)
	finish(&engine, true, "")

	again, again_err := start(&engine, "next.mp4")
	testing.expect(t, !again, "an untaken completion still owns the job")
	testing.expect_value(t, again_err, "an export is already running")

	finished, _, output, message, _ := take(&engine)
	defer free_taken(output, message)
	testing.expect(t, finished, "the completion is taken")

	accepted, accepted_err := start(&engine, "next.mp4")
	testing.expect(t, accepted, "a taken completion frees the job to start again")
	testing.expect_value(t, accepted_err, "")
}

@(test)
test_finish_success :: proc(t: ^testing.T) {
	engine: Engine
	defer shutdown(&engine)

	start(&engine, "out.mp4")
	begin(&engine, 1_000_000_000)
	finish(&engine, true, "")

	finished, ok, output, message, cancelled := take(&engine)
	defer free_taken(output, message)
	testing.expect(t, finished, "a completed job must be taken once")
	testing.expect(t, ok, "the completion keeps the success flag")
	testing.expect_value(t, output, "out.mp4")
	testing.expect_value(t, message, "")
	testing.expect(t, !cancelled, "a clean finish is not cancelled")
	testing.expect(t, !active(&engine), "take returns the job to idle")
}

@(test)
test_finish_failure_keeps_message :: proc(t: ^testing.T) {
	engine: Engine
	defer shutdown(&engine)

	start(&engine, "out.mp4")
	begin(&engine, 1_000_000_000)
	finish(&engine, false, "ffmpeg failed")

	finished, ok, output, message, cancelled := take(&engine)
	defer free_taken(output, message)
	testing.expect(t, finished, "a failed job is still a completion")
	testing.expect(t, !ok, "the failure flag is preserved")
	testing.expect_value(t, output, "out.mp4")
	testing.expect_value(t, message, "ffmpeg failed")
	testing.expect(t, !cancelled, "a failure is not a cancellation")
}

@(test)
test_finish_with_empty_error_has_no_message :: proc(t: ^testing.T) {
	engine: Engine
	defer shutdown(&engine)

	start(&engine, "out.mp4")
	begin(&engine, 1_000_000_000)
	finish(&engine, false, "")

	finished, ok, output, message, _ := take(&engine)
	defer free_taken(output, message)
	testing.expect(t, finished, "the job must complete")
	testing.expect(t, !ok, "the failure flag is preserved")
	testing.expect_value(t, message, "")
}

@(test)
test_take_returns_completion_only_once :: proc(t: ^testing.T) {
	engine: Engine
	defer shutdown(&engine)

	start(&engine, "out.mp4")
	begin(&engine, 1_000_000_000)
	finish(&engine, true, "")

	finished, _, output, message, _ := take(&engine)
	defer free_taken(output, message)
	testing.expect(t, finished, "the first take returns the completion")
	testing.expect_value(t, output, "out.mp4")

	again, again_ok, again_output, again_message, again_cancelled := take(&engine)
	testing.expect(t, !again, "the second take has nothing to return")
	testing.expect(t, !again_ok, "the second take reports no success")
	testing.expect_value(t, again_output, "")
	testing.expect_value(t, again_message, "")
	testing.expect(t, !again_cancelled, "the second take is not cancelled")
}

@(test)
test_take_while_running_returns_nothing :: proc(t: ^testing.T) {
	engine: Engine
	defer shutdown(&engine)

	start(&engine, "out.mp4")
	begin(&engine, 1_000_000_000)

	finished, _, output, message, _ := take(&engine)
	testing.expect(t, !finished, "an unfinished job has no completion")
	testing.expect_value(t, output, "")
	testing.expect_value(t, message, "")
	testing.expect(t, active(&engine), "take does not change a running job")
}

@(test)
test_cancel_latch_is_idempotent :: proc(t: ^testing.T) {
	engine: Engine
	defer shutdown(&engine)

	start(&engine, "out.mp4")
	begin(&engine, 1_000_000_000)
	testing.expect(t, !cancel_requested(&engine), "a fresh job is not cancelled")

	request_cancel(&engine)
	request_cancel(&engine)
	testing.expect(t, cancel_requested(&engine), "the latch stays set")
	testing.expect(t, active(&engine), "cancelling does not stop the job by itself")

	finish(&engine, false, "export cancelled")
	finished, ok, output, message, cancelled := take(&engine)
	defer free_taken(output, message)
	testing.expect(t, finished, "the cancelled job completes")
	testing.expect(t, !ok, "the render reported the cancellation")
	testing.expect(t, cancelled, "take reports the cancel latch")
}

@(test)
test_cancel_after_finish_keeps_completion :: proc(t: ^testing.T) {
	engine: Engine
	defer shutdown(&engine)

	start(&engine, "out.mp4")
	begin(&engine, 1_000_000_000)
	finish(&engine, true, "")

	request_cancel(&engine)
	finished, ok, output, message, cancelled := take(&engine)
	defer free_taken(output, message)
	testing.expect(t, finished, "the job still completes")
	testing.expect(t, ok, "a late cancel does not rewrite the completion")
	testing.expect_value(t, message, "")
	testing.expect(t, cancelled, "the late cancel is still reported")
}

@(test)
test_cancel_requested_reads_the_port :: proc(t: ^testing.T) {
	engine: Engine
	defer shutdown(&engine)

	fake := Fake_Port{cancelled_value = true}
	bind(&engine, fake_port(&fake))
	start(&engine, "out.mp4")

	testing.expect(t, cancel_requested(&engine), "the port can report cancellation")
	testing.expect_value(t, fake.cancelled_calls, 1)
}

@(test)
test_request_cancel_forwards_the_port :: proc(t: ^testing.T) {
	engine: Engine
	defer shutdown(&engine)

	fake := Fake_Port{}
	bind(&engine, fake_port(&fake, rawptr(&fake)))
	start(&engine, "out.mp4")
	begin(&engine, 1_000_000_000)

	request_cancel(&engine)
	request_cancel(&engine)
	testing.expect_value(t, fake.cancel_calls, 2)
	testing.expect(t, engine.cancel_latch, "the latch is set")
}

@(test)
test_elapsed_seconds_uses_the_passed_clock :: proc(t: ^testing.T) {
	engine: Engine
	defer shutdown(&engine)

	start(&engine, "out.mp4")
	testing.expect_value(t, elapsed_seconds(&engine, 5_000_000_000), 0)

	begin(&engine, 5_000_000_000)
	testing.expect_value(t, elapsed_seconds(&engine, 5_000_000_000), 0)
	testing.expect_value(t, elapsed_seconds(&engine, 6_999_999_999), 1)
	testing.expect_value(t, elapsed_seconds(&engine, 7_000_000_000), 2)
	testing.expect_value(t, elapsed_seconds(&engine, 4_000_000_000), 0)

	finish(&engine, true, "")
	testing.expect_value(t, elapsed_seconds(&engine, 9_000_000_000), 4)

	taken, _, output, message, _ := take(&engine)
	defer free_taken(output, message)
	testing.expect(t, taken, "the job completes")
	testing.expect_value(t, elapsed_seconds(&engine, 9_000_000_000), 0)
}

@(test)
test_shutdown_while_running_clears_state :: proc(t: ^testing.T) {
	engine: Engine
	defer shutdown(&engine)

	start(&engine, "out.mp4")
	begin(&engine, 1_000_000_000)
	request_cancel(&engine)

	shutdown(&engine)
	testing.expect(t, !active(&engine), "shutdown returns the job to idle")
	testing.expect_value(t, engine.output, "")
	testing.expect_value(t, engine.state, State.Idle)
	testing.expect(t, !cancel_requested(&engine), "shutdown clears the latch")

	finished, _, output, message, _ := take(&engine)
	testing.expect(t, !finished, "a shut down job has no completion")
	testing.expect_value(t, output, "")
	testing.expect_value(t, message, "")

	shutdown(&engine)
	testing.expect(t, !active(&engine), "a second shutdown is safe")
}

@(test)
test_shutdown_idle_is_safe :: proc(t: ^testing.T) {
	engine: Engine
	shutdown(&engine)
	shutdown(&engine)
	testing.expect(t, !active(&engine), "an idle engine stays idle")
}

@(test)
test_destroy_after_take_is_safe :: proc(t: ^testing.T) {
	engine: Engine
	start(&engine, "out.mp4")
	begin(&engine, 1_000_000_000)
	finish(&engine, true, "")

	finished, _, output, message, _ := take(&engine)
	defer free_taken(output, message)
	testing.expect(t, finished, "the job completes")

	destroy(&engine)
	destroy(&engine)
	testing.expect(t, !active(&engine), "destroy leaves the engine idle")
	testing.expect_value(t, engine.output, "")
	testing.expect_value(t, engine.error, "")
}

@(test)
test_destroy_while_running_frees_the_output :: proc(t: ^testing.T) {
	engine: Engine
	start(&engine, "out.mp4")
	begin(&engine, 1_000_000_000)
	destroy(&engine)
	testing.expect_value(t, engine.output, "")
	testing.expect(t, !active(&engine), "destroy stops tracking the job")
}

@(test)
test_thread_create_failure_rolls_back_to_idle :: proc(t: ^testing.T) {
	engine: Engine
	defer shutdown(&engine)

	started, err := start(&engine, "out.mp4")
	testing.expect(t, started, "the job starts before the thread is created")
	testing.expect_value(t, err, "")
	begin(&engine, 1_000_000_000)

	shutdown(&engine)
	testing.expect(t, !active(&engine), "rollback returns to idle")
	testing.expect_value(t, engine.output, "")
	finished, _, output, message, _ := take(&engine)
	testing.expect(t, !finished, "rollback leaves no completion")
	testing.expect_value(t, output, "")
	testing.expect_value(t, message, "")

	restarted, restart_err := start(&engine, "retry.mp4")
	testing.expect(t, restarted, "the engine can start again after rollback")
	testing.expect_value(t, restart_err, "")
	finish(&engine, true, "")

	taken, ok, taken_output, taken_message, _ := take(&engine)
	defer free_taken(taken_output, taken_message)
	testing.expect(t, taken, "the retry completes")
	testing.expect(t, ok, "the retry succeeds")
	testing.expect_value(t, taken_output, "retry.mp4")
}

@(test)
test_start_clears_prior_completion :: proc(t: ^testing.T) {
	engine: Engine
	defer shutdown(&engine)

	start(&engine, "first.mp4")
	begin(&engine, 1_000_000_000)
	finish(&engine, false, "old failure")
	first, _, first_output, first_message, _ := take(&engine)
	defer free_taken(first_output, first_message)
	testing.expect(t, first, "the first completion is taken")

	start(&engine, "second.mp4")
	testing.expect_value(t, engine.error, "")
	testing.expect(t, !engine.ok, "a new job starts without a completion")
	testing.expect_value(t, engine.started_ns, i64(0))
	begin(&engine, 2_000_000_000)
	finish(&engine, true, "")

	second, ok, second_output, second_message, _ := take(&engine)
	defer free_taken(second_output, second_message)
	testing.expect(t, second, "the second completion is taken")
	testing.expect(t, ok, "the second job succeeds")
	testing.expect_value(t, second_output, "second.mp4")
	testing.expect_value(t, second_message, "")
}

@(test)
test_port_helpers_dispatch_callbacks :: proc(t: ^testing.T) {
	fake := Fake_Port {
		run_ok = false,
		run_err = "render failed",
		progress_value = 0.45,
		cancelled_value = true,
	}
	port := fake_port(&fake)

	ok, err := port_run(&port)
	testing.expect(t, !ok, "port_run returns the callback result")
	testing.expect_value(t, err, "render failed")
	port_cancel(&port)
	testing.expect_value(t, port_progress(&port), 0.45)
	testing.expect(t, port_cancelled(&port), "port_cancelled returns the callback result")

	testing.expect_value(t, fake.run_calls, 1)
	testing.expect_value(t, fake.cancel_calls, 1)
	testing.expect_value(t, fake.progress_calls, 1)
	testing.expect_value(t, fake.cancelled_calls, 1)
}

@(test)
test_port_helpers_tolerate_missing_callbacks :: proc(t: ^testing.T) {
	empty: Port
	ok, err := port_run(&empty)
	testing.expect(t, !ok, "a missing run callback reports failure")
	testing.expect_value(t, err, "")
	port_cancel(&empty)
	testing.expect_value(t, port_progress(&empty), 0)
	testing.expect(t, !port_cancelled(&empty), "a missing cancelled callback is false")

	ok, err = port_run(nil)
	testing.expect(t, !ok, "a nil port reports failure")
	testing.expect_value(t, err, "")
	port_cancel(nil)
	testing.expect_value(t, port_progress(nil), 0)
	testing.expect(t, !port_cancelled(nil), "a nil port is not cancelled")
}

@(test)
test_progress_is_zero_when_idle :: proc(t: ^testing.T) {
	engine: Engine
	fake := Fake_Port{progress_value = 0.5}
	bind(&engine, fake_port(&fake))
	testing.expect_value(t, progress(&engine), 0)
	testing.expect_value(t, fake.progress_calls, 0)

	start(&engine, "out.mp4")
	defer shutdown(&engine)
	testing.expect_value(t, progress(&engine), 0.5)
	testing.expect_value(t, fake.progress_calls, 1)
}

@(test)
test_autosave_due_requires_dirty_path_and_idle_save :: proc(t: ^testing.T) {
	last := i64(1_000_000_000)
	due := i64(3_000_000_000)

	testing.expect(t, !autosave_due(last, due, false, false, false, true), "a clean project is not due")
	testing.expect(t, !autosave_due(last, due, true, true, false, true), "a saving project is not due")
	testing.expect(t, !autosave_due(last, due, true, false, true, true), "an editing project is not due")
	testing.expect(t, !autosave_due(last, due, true, false, false, false), "a pathless project is not due")
	testing.expect(t, autosave_due(last, due, true, false, false, true), "a dirty idle project is due")
}

@(test)
test_autosave_due_boundary :: proc(t: ^testing.T) {
	last := i64(1_000_000_000)

	testing.expect(t, !autosave_due(last, last, true, false, false, true), "no elapsed time is not due")
	testing.expect(
		t,
		!autosave_due(last, last + 1_999_999_999, true, false, false, true),
		"just under two seconds is not due",
	)
	testing.expect(
		t,
		autosave_due(last, last + 2_000_000_000, true, false, false, true),
		"exactly two seconds is due",
	)
	testing.expect(
		t,
		autosave_due(last, last + 5_000_000_000, true, false, false, true),
		"after two seconds is due",
	)
}

@(test)
test_autosave_due_ignores_zero_last_edit :: proc(t: ^testing.T) {
	testing.expect(t, !autosave_due(0, 9_000_000_000, true, false, false, true), "a zero edit time is not due")
	testing.expect(t, !autosave_due(0, 9_000_000_000, true, false, false, false), "a zero edit stays not due")
	testing.expect(
		t,
		autosave_due(1_000_000_000, 3_000_000_000, true, false, false, true),
		"a real edit time can be due",
	)
}
