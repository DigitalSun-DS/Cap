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
	testing.expect(t, true, "closing an empty child is idempotent")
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
