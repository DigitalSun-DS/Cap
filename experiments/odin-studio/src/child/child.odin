package child

import "core:fmt"
import "core:os/os2"
import "core:thread"
import "core:time"

import "base:runtime"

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

Captured :: struct {
	state:  os2.Process_State,
	stdout: []byte,
	stderr: []byte,
}

@(private)
Capture_Reader :: struct {
	file:  ^os2.File,
	bytes: ^[dynamic]byte,
}

@(private)
capture_reader :: proc(t: ^thread.Thread) {
	context = runtime.default_context()
	reader := cast(^Capture_Reader)t.data
	buf: [4096]u8
	for {
		n, read_err := os2.read(reader.file, buf[:])
		if n > 0 {
			_, _ = append(reader.bytes, ..buf[:n])
		}
		if n <= 0 || read_err != nil {
			return
		}
	}
}

run_capture :: proc(args: []string, allocator := context.allocator) -> (result: Captured, err: string) {
	stdout_r, stdout_w, out_err := os2.pipe()
	if out_err != nil {
		return {}, fmt.aprintf("pipe: %v", out_err)
	}
	stderr_r, stderr_w, err_err := os2.pipe()
	if err_err != nil {
		_ = os2.close(stdout_r)
		_ = os2.close(stdout_w)
		return {}, fmt.aprintf("pipe: %v", err_err)
	}

	process: os2.Process
	start_err: os2.Error
	{
		defer os2.close(stdout_w)
		defer os2.close(stderr_w)
		process, start_err = start_desc({
			command = args,
			stdout = stdout_w,
			stderr = stderr_w,
		})
	}
	if start_err != nil {
		_ = os2.close(stdout_r)
		_ = os2.close(stderr_r)
		return {}, fmt.aprintf("start: %v", start_err)
	}

	stdout_b: [dynamic]byte
	stdout_b.allocator = allocator
	stderr_b: [dynamic]byte
	stderr_b.allocator = allocator
	reader := Capture_Reader{file = stderr_r, bytes = &stderr_b}
	reader_thread := thread.create(capture_reader)
	if reader_thread != nil {
		reader_thread.data = rawptr(&reader)
		thread.start(reader_thread)
	}

	buf: [4096]u8
	for {
		n, read_err := os2.read(stdout_r, buf[:])
		if n > 0 {
			_, _ = append(&stdout_b, ..buf[:n])
		}
		if n <= 0 || read_err != nil {
			break
		}
	}
	if reader_thread != nil {
		thread.join(reader_thread)
		thread.destroy(reader_thread)
	} else {
		for {
			n, read_err := os2.read(stderr_r, buf[:])
			if n > 0 {
				_, _ = append(&stderr_b, ..buf[:n])
			}
			if n <= 0 || read_err != nil {
				break
			}
		}
	}
	_ = os2.close(stdout_r)
	_ = os2.close(stderr_r)

	state, wait_err := os2.process_wait(process)
	_ = os2.process_close(process)
	if wait_err != nil {
		return {}, fmt.aprintf("wait: %v", wait_err)
	}
	return {state = state, stdout = stdout_b[:], stderr = stderr_b[:]}, ""
}

@(private)
drain_pipe :: proc(file: ^os2.File, out: ^[dynamic]byte, buf: []u8) {
	for {
		has, _ := os2.pipe_has_data(file)
		if !has {
			return
		}
		n, read_err := os2.read(file, buf)
		if n > 0 {
			_, _ = append(out, ..buf[:n])
		}
		if n <= 0 || read_err != nil {
			return
		}
	}
}

run_capture_deadline :: proc(
	args: []string,
	deadline: time.Duration,
	allocator := context.allocator,
) -> (
	result: Captured,
	err: string,
) {
	read_end, write_end, pipe_err := os2.pipe()
	if pipe_err != nil {
		return {}, fmt.aprintf("pipe: %v", pipe_err)
	}
	process: os2.Process
	{
		defer os2.close(write_end)
		process, pipe_err = start_desc({command = args, stdout = write_end, stderr = write_end})
	}
	if pipe_err != nil {
		_ = os2.close(read_end)
		return {}, fmt.aprintf("start: %v", pipe_err)
	}

	out: [dynamic]byte
	out.allocator = allocator
	buf: [4096]u8
	start := time.tick_now()
	state: os2.Process_State
	for {
		drain_pipe(read_end, &out, buf[:])
		wait_state, wait_err := os2.process_wait(process, 0)
		if wait_err == nil && wait_state.exited {
			state = wait_state
			break
		}
		if time.tick_since(start) >= deadline {
			_ = os2.process_kill(process)
			_, _ = os2.process_wait(process)
			_ = os2.process_close(process)
			_ = os2.close(read_end)
			return {}, fmt.aprintf("timed out after %v", deadline)
		}
		time.sleep(1 * time.Millisecond)
	}
	drain_pipe(read_end, &out, buf[:])
	_ = os2.process_close(process)
	_ = os2.close(read_end)
	return {state = state, stdout = out[:]}, ""
}
