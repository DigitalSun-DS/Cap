package job

import "core:strings"
import "core:time"

SUITE_PATH :: "src/job"

AUTOSAVE_SECONDS :: 2.0

State :: enum {
	Idle,
	Running,
	Finished,
}

Port :: struct {
	ctx:       rawptr,
	control:   rawptr,
	run:       proc(ctx: rawptr, control: rawptr) -> (ok: bool, err: string),
	cancel:    proc(ctx: rawptr, control: rawptr),
	progress:  proc(ctx: rawptr, control: rawptr) -> f64,
	cancelled: proc(ctx: rawptr, control: rawptr) -> bool,
}

Engine :: struct {
	state:        State,
	ok:           bool,
	cancel_latch: bool,
	output:       string,
	error:        string,
	started_ns:   i64,
	port:         Port,
}

bind :: proc(e: ^Engine, port: Port) {
	if e == nil {
		return
	}
	e.port = port
}

active :: proc(e: ^Engine) -> bool {
	return e != nil && e.state != .Idle
}

start :: proc(e: ^Engine, output: string) -> (ok: bool, err: string) {
	if e == nil {
		return false, "no export job"
	}
	if e.state != .Idle {
		return false, "an export is already running"
	}
	if output == "" {
		return false, "no output path"
	}
	next_output := strings.clone(output)
	free_completion(e)
	e.output = next_output
	e.ok = false
	e.cancel_latch = false
	e.started_ns = 0
	e.state = .Running
	return true, ""
}

begin :: proc(e: ^Engine, now_ns: i64) {
	if e == nil || e.state != .Running {
		return
	}
	e.started_ns = now_ns
}

finish :: proc(e: ^Engine, ok: bool, err: string) {
	if e == nil || e.state != .Running {
		return
	}
	message: string
	if err != "" {
		message = strings.clone(err)
	}
	if e.error != "" {
		delete(e.error)
	}
	e.error = message
	e.ok = ok
	e.state = .Finished
}

request_cancel :: proc(e: ^Engine) {
	if e == nil {
		return
	}
	e.cancel_latch = true
	port_cancel(&e.port)
}

cancel_requested :: proc(e: ^Engine) -> bool {
	if e == nil {
		return false
	}
	return e.cancel_latch || port_cancelled(&e.port)
}

progress :: proc(e: ^Engine) -> f64 {
	if !active(e) {
		return 0
	}
	return clamp(port_progress(&e.port), 0, 1)
}

elapsed_seconds :: proc(e: ^Engine, now_ns: i64) -> int {
	if !active(e) || e.started_ns == 0 {
		return 0
	}
	delta := now_ns - e.started_ns
	if delta <= 0 {
		return 0
	}
	return int(time.duration_seconds(time.Duration(delta)))
}

take :: proc(e: ^Engine) -> (
	finished: bool,
	ok: bool,
	output: string,
	message: string,
	cancelled: bool,
) {
	if e == nil || e.state != .Finished {
		return false, false, "", "", false
	}
	cancelled = cancel_requested(e)
	ok = e.ok
	output = e.output
	message = e.error
	e.output = ""
	e.error = ""
	e.state = .Idle
	e.ok = false
	e.cancel_latch = false
	e.started_ns = 0
	return true, ok, output, message, cancelled
}

shutdown :: proc(e: ^Engine) {
	if e == nil {
		return
	}
	if e.state != .Idle {
		request_cancel(e)
	}
	free_completion(e)
	e.state = .Idle
	e.ok = false
	e.cancel_latch = false
	e.started_ns = 0
}

destroy :: proc(e: ^Engine) {
	if e == nil {
		return
	}
	free_completion(e)
	e.state = .Idle
	e.ok = false
	e.cancel_latch = false
	e.started_ns = 0
}

port_run :: proc(port: ^Port) -> (ok: bool, err: string) {
	if port == nil || port.run == nil {
		return false, ""
	}
	return port.run(port.ctx, port.control)
}

port_cancel :: proc(port: ^Port) {
	if port == nil || port.cancel == nil {
		return
	}
	port.cancel(port.ctx, port.control)
}

port_progress :: proc(port: ^Port) -> f64 {
	if port == nil || port.progress == nil {
		return 0
	}
	return port.progress(port.ctx, port.control)
}

port_cancelled :: proc(port: ^Port) -> bool {
	if port == nil || port.cancelled == nil {
		return false
	}
	return port.cancelled(port.ctx, port.control)
}

autosave_due :: proc(last_edit_ns, now_ns: i64, dirty, saving, editing, has_path: bool) -> bool {
	if !dirty || saving || editing || !has_path || last_edit_ns == 0 {
		return false
	}
	delta := now_ns - last_edit_ns
	if delta <= 0 {
		return false
	}
	return time.duration_seconds(time.Duration(delta)) >= AUTOSAVE_SECONDS
}

free_completion :: proc(e: ^Engine) {
	if e.output != "" {
		delete(e.output)
		e.output = ""
	}
	if e.error != "" {
		delete(e.error)
		e.error = ""
	}
}
