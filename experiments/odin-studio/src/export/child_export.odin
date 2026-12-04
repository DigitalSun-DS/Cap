package export

import "core:fmt"
import "core:os"
import "core:os/os2"
import "core:strconv"
import "core:strings"
import "core:time"

import "../child"
import "../model"

CHILD_FLAG :: "--export-gpu-child"
FRAME_FLAG :: "--render-frame"
CHILD_PIPE_FLAG :: "--child-pipe"
CHILD_PROGRESS_PREFIX :: "progress "
CHILD_ERROR_PREFIX :: "error "
CHILD_EXIT_FAILED :: 1
CHILD_EXIT_CANCELLED :: 2
CHILD_CANCEL_TIMEOUT :: 10 * time.Second

Child_Output :: enum u8 {
	Video,
	Frame,
}

Child_Line :: enum {
	Other,
	Progress,
	Error,
}

child_argv :: proc(exe, project_path, output: string, kind: Child_Output, seconds: f64) -> []string {
	if kind == .Frame {
		argv := make([]string, 6, context.temp_allocator)
		argv[0] = exe
		argv[1] = FRAME_FLAG
		argv[2] = project_path
		argv[3] = output
		time_text := format_argv_seconds(seconds)
		argv[4] = strings.clone(time_text, context.temp_allocator)
		delete(time_text)
		argv[5] = CHILD_PIPE_FLAG
		return argv
	}
	argv := make([]string, 5, context.temp_allocator)
	argv[0] = exe
	argv[1] = CHILD_FLAG
	argv[2] = project_path
	argv[3] = output
	argv[4] = CHILD_PIPE_FLAG
	return argv
}

child_export_argv :: proc(exe, project_path, output: string) -> []string {
	return child_argv(exe, project_path, output, .Video, 0)
}

child_frame_argv :: proc(exe, project_path, output: string, seconds: f64) -> []string {
	return child_argv(exe, project_path, output, .Frame, seconds)
}

parse_child_line :: proc(line: string) -> (kind: Child_Line, progress: f64, message: string) {
	text := strings.trim_space(line)
	if strings.has_prefix(text, CHILD_PROGRESS_PREFIX) {
		if value, parsed := strconv.parse_f64(text[len(CHILD_PROGRESS_PREFIX):]); parsed && value >= 0 && value <= 1 {
			return .Progress, value, ""
		}
		return .Other, 0, ""
	}
	if strings.has_prefix(text, CHILD_ERROR_PREFIX) {
		return .Error, 0, strings.trim_space(text[len(CHILD_ERROR_PREFIX):])
	}
	return .Other, 0, ""
}

@(private)
take_line :: proc(buffer: ^[dynamic]u8) -> (line: string, ok: bool) {
	for value, index in buffer[:] {
		if value == '\n' {
			line = strings.clone(string(buffer[:index]))
			remaining := copy(buffer[:], buffer[index+1:])
			resize(buffer, remaining)
			return line, true
		}
	}
	return "", false
}

@(private)
remove_staging :: proc(output: string, kind: Child_Output) {
	if kind == .Frame {
		staging := fmt.aprintf("%s.partial.png", output)
		defer delete(staging)
		_ = os.remove(staging)
		return
	}
	staging := fmt.aprintf("%s.partial.mp4", output)
	defer delete(staging)
	_ = os.remove(staging)
	filter := fmt.aprintf("%s.audio.filter.txt", staging)
	defer delete(filter)
	_ = os.remove(filter)
}

@(private)
child_run :: proc(
	exe: string,
	timeline: ^model.Timeline,
	output: string,
	kind: Child_Output,
	seconds: f64,
	control: ^Render_Control,
) -> (
	ok: bool,
	err: string,
) {
	if exe == "" {
		return false, fmt.aprintf("the executable path is empty")
	}
	if timeline == nil || len(timeline.tracks) == 0 {
		return false, fmt.aprintf("the timeline is empty")
	}
	if output == "" {
		return false, fmt.aprintf("the output path is empty")
	}

	project_path := fmt.aprintf("%s.partial.capodin.json", output)
	defer delete(project_path)
	defer {
		_ = os.remove(project_path)
	}
	if saved, save_err := model.project_save(project_path, timeline, "export"); !saved {
		return false, fmt.aprintf("%s", save_err)
	}

	argv := kind == .Frame ? child_frame_argv(exe, project_path, output, seconds) : child_export_argv(exe, project_path, output)
	process, stdin, started, start_err := child.spawn_stdin_stdout(argv, true)
	if !started {
		return false, start_err
	}
	defer child.close(&process)
	defer {
		if stdin != nil {
			_ = os2.close(stdin)
		}
	}
	return child_wait(&process, stdin, control, output, kind)
}

child_export_run :: proc(
	exe: string,
	timeline: ^model.Timeline,
	output: string,
	control: ^Render_Control,
) -> (
	ok: bool,
	err: string,
) {
	return child_run(exe, timeline, output, .Video, 0, control)
}

child_frame_run :: proc(
	exe: string,
	timeline: ^model.Timeline,
	output: string,
	seconds: f64,
	control: ^Render_Control,
) -> (
	ok: bool,
	err: string,
) {
	return child_run(exe, timeline, output, .Frame, seconds, control)
}

@(private)
child_wait :: proc(
	process: ^child.Child,
	stdin: ^os2.File,
	control: ^Render_Control,
	output: string,
	output_kind := Child_Output.Video,
) -> (
	ok: bool,
	err: string,
) {
	buffer: [dynamic]u8
	defer delete(buffer)
	message: string
	defer {
		if message != "" {
			delete(message)
		}
	}
	cancel_sent := false
	killed := false
	cancelled_at: time.Tick
	chunk: [4096]u8

	for {
		has_data, exited := child.poll(process)
		if has_data {
			count, _ := child.read(process, chunk[:])
			if count > 0 {
				append(&buffer, ..chunk[:count])
				for {
					line, has_line := take_line(&buffer)
					if !has_line {
						break
					}
					line_kind, progress, text := parse_child_line(line)
					#partial switch line_kind {
					case .Progress:
						control_set_progress(control, progress)
					case .Error:
						if message != "" {
							delete(message)
						}
						message = strings.clone(text)
					}
					delete(line)
				}
				if len(buffer) > 64 * 1024 {
					resize(&buffer, 0)
				}
			}
		}
		if exited {
			break
		}
		if !cancel_sent && control_cancelled(control) {
			cancel_sent = true
			cancelled_at = time.tick_now()
			if stdin != nil {
				_, _ = os2.write(stdin, []byte{1})
			}
		}
		if cancel_sent && !killed && time.tick_since(cancelled_at) > CHILD_CANCEL_TIMEOUT {
			child.kill(process)
			killed = true
		}
		if !has_data {
			time.sleep(5 * time.Millisecond)
		}
	}

	state, wait_err := child.wait(process)
	noun := output_kind == .Frame ? "render" : "export"
	if wait_err != nil {
		child.kill(process)
		_, _ = child.wait(process, 2 * time.Second)
		remove_staging(output, output_kind)
		return false, fmt.aprintf("the %s process could not be reaped: %v", noun, wait_err)
	}
	if state.exit_code == 0 {
		return true, ""
	}
	if cancel_sent || state.exit_code == CHILD_EXIT_CANCELLED {
		remove_staging(output, output_kind)
		return false, fmt.aprintf("%s cancelled", noun)
	}
	remove_staging(output, output_kind)
	if message != "" {
		return false, fmt.aprintf("the %s process failed: %s", noun, message)
	}
	return false, fmt.aprintf("the %s process failed with exit code %d", noun, state.exit_code)
}
