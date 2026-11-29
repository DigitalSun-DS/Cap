package child

import "core:fmt"
import "core:os/os2"

SUITE_PATH :: "src/child"

Child :: struct {
	process: os2.Process,
	stdout:  ^os2.File,
}

spawn :: proc(args: []string) -> (c: Child, ok: bool, err: string) {
	read_end, write_end, pipe_err := os2.pipe()
	if pipe_err != nil {
		return {}, false, fmt.aprintf("pipe: %v", pipe_err)
	}
	process: os2.Process
	{
		defer os2.close(write_end)
		process, pipe_err = start_desc({command = args, stdout = write_end})
	}
	if pipe_err != nil {
		_ = os2.close(read_end)
		return {}, false, fmt.aprintf("start: %v", pipe_err)
	}
	return {process = process, stdout = read_end}, true, ""
}

start_desc :: proc(desc: os2.Process_Desc) -> (process: os2.Process, err: os2.Error) {
	return os2.process_start(desc)
}

poll :: proc(c: ^Child) -> (has_data, exited: bool) {
	if c.stdout == nil {
		return false, true
	}
	has, peek_err := os2.pipe_has_data(c.stdout)
	if peek_err != nil {
		return false, true
	}
	if has {
		return true, false
	}
	if c.process.handle == 0 {
		return false, true
	}
	// An inherited write end keeps PeekNamedPipe at zero bytes after the child
	// exits, so the exit state has to end the stream instead of waiting for EOF.
	if state, wait_err := os2.process_wait(c.process, 0); wait_err == nil && state.exited {
		if trailing, _ := os2.pipe_has_data(c.stdout); trailing {
			return true, false
		}
		return false, true
	}
	return false, false
}

read :: proc(c: ^Child, buf: []byte) -> (n: int, ok: bool) {
	if c.stdout == nil {
		return 0, false
	}
	count, err := os2.read(c.stdout, buf)
	return count, count > 0 || err == nil
}

read_blocking :: proc(c: ^Child, buf: []byte) -> (n: int, ok: bool) {
	if c.stdout == nil {
		return 0, false
	}
	count, _ := os2.read(c.stdout, buf)
	return count, count > 0
}

wait :: proc(c: ^Child, timeout := os2.TIMEOUT_INFINITE) -> (os2.Process_State, os2.Error) {
	if c.process.handle == 0 {
		return {}, os2.General_Error.Invalid_File
	}
	return os2.process_wait(c.process, timeout)
}

kill :: proc(c: ^Child) {
	if c.process.handle != 0 {
		_ = os2.process_kill(c.process)
	}
}

close :: proc(c: ^Child) {
	if c.stdout != nil {
		_ = os2.close(c.stdout)
		c.stdout = nil
	}
	if c.process.handle != 0 {
		_ = os2.process_close(c.process)
		c.process = {}
	}
}
