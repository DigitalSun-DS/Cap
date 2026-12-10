package child

import "core:fmt"
import "core:os/os2"
import "core:sync"
import "core:thread"
import "core:time"

import win32 "core:sys/windows"

import "base:runtime"

SUITE_PATH :: "src/child"

Child :: struct {
	process: os2.Process,
	stdout:  ^os2.File,
	stderr:  ^os2.File,
}

@(private)
spawn_mutex: sync.Mutex

@(private)
Spawn_Streams :: struct {
	stdin:        bool,
	stdout:       bool,
	stderr:       bool,
	merge_stderr: bool,
	stderr_file:  ^os2.File,
}

@(private)
close_file :: proc(file: ^^os2.File) {
	if file^ != nil {
		_ = os2.close(file^)
		file^ = nil
	}
}

// os2.pipe marks both ends inheritable for the whole parent lifetime. Creating
// the pipe here makes the end the parent keeps non-inheritable and lets the
// caller close every child-side end while spawn_mutex still holds the process
// creation.
@(private)
create_pipe :: proc(parent_keeps_read: bool) -> (read_end, write_end: ^os2.File, err: string) {
	handles: [2]win32.HANDLE
	attrs := win32.SECURITY_ATTRIBUTES {
		nLength        = size_of(win32.SECURITY_ATTRIBUTES),
		bInheritHandle = true,
	}
	if !win32.CreatePipe(&handles[0], &handles[1], &attrs, 0) {
		return nil, nil, fmt.aprintf("pipe: %v", win32.GetLastError())
	}
	parent_end := handles[0]
	if !parent_keeps_read {
		parent_end = handles[1]
	}
	if !win32.SetHandleInformation(parent_end, win32.HANDLE_FLAG_INHERIT, 0) {
		win32.CloseHandle(handles[0])
		win32.CloseHandle(handles[1])
		return nil, nil, fmt.aprintf("pipe: could not clear inherit: %v", win32.GetLastError())
	}
	return os2.new_file(uintptr(handles[0]), ""), os2.new_file(uintptr(handles[1]), ""), ""
}

@(private)
start_locked :: proc(desc: os2.Process_Desc) -> (process: os2.Process, err: os2.Error) {
	return os2.process_start(desc)
}

start_desc :: proc(desc: os2.Process_Desc) -> (process: os2.Process, err: os2.Error) {
	sync.lock(&spawn_mutex)
	defer sync.unlock(&spawn_mutex)
	return start_locked(desc)
}

@(private)
spawn_streams :: proc(
	args: []string,
	streams: Spawn_Streams,
) -> (
	c: Child,
	stdin: ^os2.File,
	ok: bool,
	err: string,
) {
	sync.lock(&spawn_mutex)
	defer sync.unlock(&spawn_mutex)

	stdin_r: ^os2.File
	if streams.stdin {
		read_end, write_end, pipe_err := create_pipe(false)
		if pipe_err != "" {
			return {}, nil, false, pipe_err
		}
		stdin_r, stdin = read_end, write_end
	}

	stdout_r, stdout_w: ^os2.File
	if streams.stdout {
		read_end, write_end, pipe_err := create_pipe(true)
		if pipe_err != "" {
			close_file(&stdin_r)
			close_file(&stdin)
			return {}, nil, false, pipe_err
		}
		stdout_r, stdout_w = read_end, write_end
	}

	stderr_r, stderr_w: ^os2.File
	if streams.stderr {
		read_end, write_end, pipe_err := create_pipe(true)
		if pipe_err != "" {
			close_file(&stdin_r)
			close_file(&stdin)
			close_file(&stdout_r)
			close_file(&stdout_w)
			return {}, nil, false, pipe_err
		}
		stderr_r, stderr_w = read_end, write_end
	}

	defer if !ok {
		close_file(&stdin_r)
		close_file(&stdin)
		close_file(&stdout_r)
		close_file(&stdout_w)
		close_file(&stderr_r)
		close_file(&stderr_w)
	}

	desc := os2.Process_Desc{command = args}
	if stdin_r != nil {
		desc.stdin = stdin_r
	}
	if stdout_w != nil {
		desc.stdout = stdout_w
	}
	if streams.merge_stderr && stdout_w != nil {
		desc.stderr = stdout_w
	} else if stderr_w != nil {
		desc.stderr = stderr_w
	} else if streams.stderr_file != nil {
		desc.stderr = streams.stderr_file
	}

	process, start_err := start_locked(desc)

	close_file(&stdin_r)
	close_file(&stdout_w)
	close_file(&stderr_w)

	if start_err != nil {
		return {}, nil, false, fmt.aprintf("start: %v", start_err)
	}

	c = {process = process, stdout = stdout_r, stderr = stderr_r}
	stdout_r, stderr_r = nil, nil
	ok = true
	return
}

spawn :: proc(args: []string) -> (c: Child, ok: bool, err: string) {
	c, _, ok, err = spawn_streams(args, {stdout = true})
	return
}

spawn_stderr :: proc(args: []string) -> (c: Child, ok: bool, err: string) {
	c, _, ok, err = spawn_streams(args, {stdout = true, stderr = true})
	return
}

spawn_stderr_only :: proc(args: []string) -> (c: Child, ok: bool, err: string) {
	c, _, ok, err = spawn_streams(args, {stderr = true})
	return
}

spawn_stdin :: proc(
	args: []string,
	stderr: ^os2.File = nil,
) -> (
	c: Child,
	stdin: ^os2.File,
	ok: bool,
	err: string,
) {
	return spawn_streams(args, {stdin = true, stderr_file = stderr})
}

spawn_stdin_stdout :: proc(
	args: []string,
	merge_stderr := false,
) -> (
	c: Child,
	stdin: ^os2.File,
	ok: bool,
	err: string,
) {
	return spawn_streams(args, {stdin = true, stdout = true, merge_stderr = merge_stderr})
}

poll :: proc(c: ^Child) -> (has_data, exited: bool) {
	if c.stdout == nil {
		return false, true
	}
	has, peek_err := os2.pipe_has_data(c.stdout)
	if peek_err == nil && has {
		return true, false
	}
	if c.process.handle == 0 {
		return false, true
	}
	// A closing child can break the pipe before the process object is signaled;
	// only the process state ends the stream, so a peek error falls through.
	if peek_err != nil {
		if state, wait_err := os2.process_wait(c.process, 0); wait_err != nil || !state.exited {
			return false, false
		}
		return false, true
	}
	// The child can hand its write end to a descendant, so the exit state ends
	// the stream instead of a wait for EOF.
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
	if c.stderr != nil {
		_ = os2.close(c.stderr)
		c.stderr = nil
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
	c, _, started, start_err := spawn_streams(args, {stdout = true, stderr = true})
	if !started {
		return {}, start_err
	}
	defer close(&c)

	stdout_b: [dynamic]byte
	stdout_b.allocator = allocator
	stderr_b: [dynamic]byte
	stderr_b.allocator = allocator
	reader := Capture_Reader{file = c.stderr, bytes = &stderr_b}
	reader_thread := thread.create(capture_reader)
	if reader_thread != nil {
		reader_thread.data = rawptr(&reader)
		thread.start(reader_thread)
	}

	buf: [4096]u8
	for {
		n, read_err := os2.read(c.stdout, buf[:])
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
			n, read_err := os2.read(c.stderr, buf[:])
			if n > 0 {
				_, _ = append(&stderr_b, ..buf[:n])
			}
			if n <= 0 || read_err != nil {
				break
			}
		}
	}

	state, wait_err := os2.process_wait(c.process)
	if wait_err != nil {
		delete(stdout_b)
		delete(stderr_b)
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
	c, _, started, start_err := spawn_streams(args, {stdout = true, merge_stderr = true})
	if !started {
		return {}, start_err
	}
	defer close(&c)

	out: [dynamic]byte
	out.allocator = allocator
	buf: [4096]u8
	start := time.tick_now()
	state: os2.Process_State
	for {
		drain_pipe(c.stdout, &out, buf[:])
		wait_state, wait_err := os2.process_wait(c.process, 0)
		if wait_err == nil && wait_state.exited {
			state = wait_state
			break
		}
		if time.tick_since(start) >= deadline {
			_ = os2.process_kill(c.process)
			_, _ = os2.process_wait(c.process)
			delete(out)
			return {}, fmt.aprintf("timed out after %v", deadline)
		}
		time.sleep(1 * time.Millisecond)
	}
	drain_pipe(c.stdout, &out, buf[:])
	return {state = state, stdout = out[:]}, ""
}
