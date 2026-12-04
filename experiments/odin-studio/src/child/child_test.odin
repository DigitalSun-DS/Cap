package child

import "core:fmt"
import "core:os/os2"
import "core:strings"
import "core:testing"
import "core:time"

CONCURRENT_CHILDREN :: 6
CHILD_DEADLINE :: 10 * time.Second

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

@(test)
test_concurrent_children_keep_their_streams :: proc(t: ^testing.T) {
	children: [CONCURRENT_CHILDREN]Child
	outputs: [CONCURRENT_CHILDREN][dynamic]u8
	defer {
		for index in 0 ..< CONCURRENT_CHILDREN {
			close(&children[index])
			delete(outputs[index])
		}
	}

	for index in 0 ..< CONCURRENT_CHILDREN {
		tag := fmt.aprintf("child-%d", index)
		started_child, started, err := spawn([]string{"cmd.exe", "/C", "echo", tag})
		delete(tag)
		if !testing.expectf(t, started, "child %d starts: %s", index, err) {
			delete(err)
			return
		}
		children[index] = started_child
	}

	done: [CONCURRENT_CHILDREN]bool
	remaining := CONCURRENT_CHILDREN
	buffer: [4096]u8
	deadline := time.tick_now()
	for remaining > 0 && time.tick_since(deadline) < CHILD_DEADLINE {
		for index in 0 ..< CONCURRENT_CHILDREN {
			if done[index] {
				continue
			}
			has_data, exited := poll(&children[index])
			if has_data {
				count, _ := read(&children[index], buffer[:])
				if count > 0 {
					_, _ = append(&outputs[index], ..buffer[:count])
				}
			}
			if exited {
				done[index] = true
				remaining -= 1
			}
		}
		if remaining > 0 {
			time.sleep(1 * time.Millisecond)
		}
	}

	for index in 0 ..< CONCURRENT_CHILDREN {
		testing.expectf(t, done[index], "child %d reaches exited before the deadline", index)
		state, wait_err := wait(&children[index], 2 * time.Second)
		testing.expectf(
			t,
			wait_err == nil && state.exited && state.exit_code == 0,
			"child %d is reaped cleanly",
			index,
		)
		expected := fmt.aprintf("child-%d", index)
		testing.expectf(
			t,
			strings.contains(string(outputs[index][:]), expected),
			"child %d keeps its full output",
			index,
		)
		delete(expected)
	}
}

@(test)
test_spawn_stdin_owns_the_write_end :: proc(t: ^testing.T) {
	started_child, stdin, started, err := spawn_stdin([]string{"cmd.exe", "/C", "exit", "/b", "7"})
	if !testing.expectf(t, started, "the stdin child starts: %s", err) {
		delete(err)
		return
	}
	defer close(&started_child)
	if !testing.expect(t, stdin != nil, "the parent keeps the stdin write end") {
		return
	}
	_ = os2.close(stdin)
	state, wait_err := wait(&started_child, 5 * time.Second)
	testing.expect(t, wait_err == nil && state.exited && state.exit_code == 7, "the child exits after stdin closes")
}

@(test)
test_spawn_stdin_stdout_pipes_both_ends :: proc(t: ^testing.T) {
	started_child, stdin, started, err := spawn_stdin_stdout(
		[]string{"cmd.exe", "/C", "echo child-out & echo child-err 1>&2 & exit /b 5"},
		true,
	)
	if !testing.expectf(t, started, "the control child starts: %s", err) {
		delete(err)
		return
	}
	defer close(&started_child)
	if !testing.expect(t, stdin != nil, "the parent keeps the stdin write end") {
		return
	}
	output: [dynamic]u8
	defer delete(output)
	buffer: [256]u8
	deadline := time.tick_now()
	for time.tick_since(deadline) < 5 * time.Second {
		has_data, exited := poll(&started_child)
		if has_data {
			count, _ := read(&started_child, buffer[:])
			if count > 0 {
				append(&output, ..buffer[:count])
			}
		}
		if exited {
			break
		}
		time.sleep(1 * time.Millisecond)
	}
	_ = os2.close(stdin)
	state, wait_err := wait(&started_child, 5 * time.Second)
	testing.expect(t, wait_err == nil && state.exited && state.exit_code == 5, "the child reports its exit code")
	text := string(output[:])
	testing.expect(t, strings.contains(text, "child-out"), "stdout is captured")
	testing.expect(t, strings.contains(text, "child-err"), "stderr is merged into stdout")
}
