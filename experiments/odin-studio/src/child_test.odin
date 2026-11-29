package main

import "core:strings"
import "core:time"

import "child"
import "harness"

run_child_test :: proc() {
	harness.test_begin("child", .Software)

	echo, echo_started, echo_err := child.spawn([]string{"cmd.exe", "/C", "echo", "child-ok"})
	if !harness.test_require(echo_started, "the echo child started: %s", echo_err) {
		delete(echo_err)
		harness.test_end()
		return
	}
	output: [dynamic]u8
	defer delete(output)
	buffer: [4096]u8
	deadline := time.tick_now()
	for time.tick_since(deadline) < 5*time.Second {
		has_data, exited := child.poll(&echo)
		if exited {
			break
		}
		if !has_data {
			time.sleep(1 * time.Millisecond)
			continue
		}
		n, read_ok := child.read(&echo, buffer[:])
		if n > 0 {
			append(&output, ..buffer[:n])
		}
		if !read_ok {
			break
		}
	}
	echo_state, echo_wait := child.wait(&echo, 2*time.Second)
	child.close(&echo)
	_ = harness.test_require(
		echo_wait == nil && echo_state.exited && echo_state.exit_code == 0,
		"the echo child exited cleanly",
	)
	_ = harness.test_require(
		strings.contains(string(output[:]), "child-ok"),
		"the pipe carried the child output",
	)

	long, long_started, long_err := child.spawn([]string{"cmd.exe", "/C", "ping", "-n", "20", "127.0.0.1"})
	if !harness.test_require(long_started, "the long child started: %s", long_err) {
		delete(long_err)
		harness.test_end()
		return
	}
	child.kill(&long)
	long_state, long_wait := child.wait(&long, 2*time.Second)
	child.close(&long)
	_ = harness.test_require(
		long_wait == nil && long_state.exited,
		"the killed child was reaped instead of blocking on its pipe",
	)

	harness.test_end()
}
