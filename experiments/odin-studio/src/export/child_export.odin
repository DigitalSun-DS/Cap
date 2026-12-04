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
CHILD_PROGRESS_PREFIX :: "progress "
CHILD_ERROR_PREFIX :: "error "
CHILD_EXIT_FAILED :: 1
CHILD_EXIT_CANCELLED :: 2
CHILD_CANCEL_TIMEOUT :: 10 * time.Second

Child_Line :: enum {
	Other,
	Progress,
	Error,
}

child_export_argv :: proc(exe, project_path, output: string) -> []string {
	argv := make([]string, 4, context.temp_allocator)
	argv[0] = exe
	argv[1] = CHILD_FLAG
	argv[2] = project_path
	argv[3] = output
	return argv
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
remove_staging :: proc(output: string) {
	staging := fmt.aprintf("%s.partial.mp4", output)
	defer delete(staging)
	_ = os.remove(staging)
	filter := fmt.aprintf("%s.audio.filter.txt", staging)
	defer delete(filter)
	_ = os.remove(filter)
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

	process, stdin, started, start_err := child.spawn_stdin_stdout(
		child_export_argv(exe, project_path, output),
		true,
	)
	if !started {
		return false, start_err
	}
	defer child.close(&process)
	defer {
		if stdin != nil {
			_ = os2.close(stdin)
		}
	}
	return child_export_wait(&process, stdin, control, output)
}

@(private)
child_export_wait :: proc(
	process: ^child.Child,
	stdin: ^os2.File,
	control: ^Render_Control,
	output: string,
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
					kind, progress, text := parse_child_line(line)
					#partial switch kind {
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
	if wait_err != nil {
		child.kill(process)
		_, _ = child.wait(process, 2 * time.Second)
		remove_staging(output)
		return false, fmt.aprintf("the export process could not be reaped: %v", wait_err)
	}
	if state.exit_code == 0 {
		return true, ""
	}
	if cancel_sent || state.exit_code == CHILD_EXIT_CANCELLED {
		remove_staging(output)
		return false, fmt.aprintf("export cancelled")
	}
	remove_staging(output)
	if message != "" {
		return false, fmt.aprintf("the export process failed: %s", message)
	}
	return false, fmt.aprintf("the export process failed with exit code %d", state.exit_code)
}
