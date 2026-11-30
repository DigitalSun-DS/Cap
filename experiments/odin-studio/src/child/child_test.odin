package child

import "core:strings"
import "core:testing"
import "core:time"

@(test)
test_empty_child_is_safe :: proc(t: ^testing.T) {
	empty: Child
	buffer: [16]u8
	count, ok := read_blocking(&empty, buffer[:])
	testing.expect(t, count == 0 && !ok, "an empty child reads nothing")
	has_data, exited := poll(&empty)
	testing.expect(t, !has_data && exited, "an empty child reports no stream")
	close(&empty)
	testing.expect(t, empty.process.handle == 0, "closing an empty child leaves no process handle")
	close(&empty)
	testing.expect(t, empty.process.handle == 0, "closing an empty child twice keeps the process handle clear")
}

@(test)
test_echo_child_streams_and_exits :: proc(t: ^testing.T) {
	echo, started, err := spawn([]string{"cmd.exe", "/C", "echo", "child-ok"})
	if !testing.expect(t, started, "the echo child starts") {
		delete(err)
		return
	}
	defer close(&echo)

	output: [dynamic]u8
	defer delete(output)
	buffer: [4096]u8
	deadline := time.tick_now()
	for time.tick_since(deadline) < 5*time.Second {
		has_data, exited := poll(&echo)
		if has_data {
			count, _ := read(&echo, buffer[:])
			if count > 0 {
				append(&output, ..buffer[:count])
			}
		}
		if exited {
			break
		}
		time.sleep(1 * time.Millisecond)
	}
	state, wait_err := wait(&echo, 2 * time.Second)
	testing.expect(t, wait_err == nil, "the child is reaped")
	testing.expect(t, state.exited && state.exit_code == 0, "the child exits cleanly")
	testing.expect(t, strings.contains(string(output[:]), "child-ok"), "the pipe carried the output")
}

@(test)
test_run_capture_collects_stdout_and_stderr :: proc(t: ^testing.T) {
	result, err := run_capture([]string{"cmd.exe", "/C", "echo capture-out"})
	if !testing.expectf(t, err == "", "run_capture stdout: %s", err) {
		delete(err)
		return
	}
	defer delete(result.stdout)
	defer delete(result.stderr)
	testing.expect(t, result.state.exited && result.state.exit_code == 0, "the captured process exits")
	testing.expect(t, strings.contains(string(result.stdout), "capture-out"), "stdout is captured")

	failure, failure_err := run_capture([]string{"cmd.exe", "/C", "echo capture-err 1>&2 & exit /b 3"})
	if !testing.expectf(t, failure_err == "", "run_capture stderr: %s", failure_err) {
		delete(failure_err)
		return
	}
	defer delete(failure.stdout)
	defer delete(failure.stderr)
	testing.expect(t, failure.state.exit_code == 3, "the exit code is kept")
	testing.expect(t, strings.contains(string(failure.stderr), "capture-err"), "stderr is captured")
}

@(test)
test_kill_reaps_a_long_child :: proc(t: ^testing.T) {
	long, started, err := spawn([]string{"cmd.exe", "/C", "ping", "-n", "20", "127.0.0.1"})
	if !testing.expect(t, started, "the long child starts") {
		delete(err)
		return
	}
	defer close(&long)
	kill(&long)
	state, wait_err := wait(&long, 2 * time.Second)
	testing.expect(t, wait_err == nil && state.exited, "the killed child is reaped instead of blocking on its pipe")
}
