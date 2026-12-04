package export

import "core:fmt"
import "core:os"
import "core:os/os2"
import "core:strings"
import "core:testing"

import "../child"

Progress_Sink :: struct {
	value: f64,
}

sink_progress :: proc(ctx: rawptr, progress: f64) {
	sink := cast(^Progress_Sink)ctx
	sink.value = progress
}

@(test)
test_child_export_argv :: proc(t: ^testing.T) {
	argv := child_export_argv("cap-studio.exe", "out.mp4.partial.capodin.json", "out.mp4")
	testing.expect_value(t, len(argv), 4)
	testing.expect_value(t, argv[0], "cap-studio.exe")
	testing.expect_value(t, argv[1], CHILD_FLAG)
	testing.expect_value(t, argv[2], "out.mp4.partial.capodin.json")
	testing.expect_value(t, argv[3], "out.mp4")
}

@(test)
test_parse_child_line :: proc(t: ^testing.T) {
	kind, progress, message := parse_child_line("progress 0.25")
	testing.expect_value(t, kind, Child_Line.Progress)
	testing.expect_value(t, progress, 0.25)
	testing.expect_value(t, message, "")

	kind, _, message = parse_child_line("error the encoder failed")
	testing.expect_value(t, kind, Child_Line.Error)
	testing.expect_value(t, message, "the encoder failed")

	kind, _, _ = parse_child_line("ffmpeg noise on stderr")
	testing.expect_value(t, kind, Child_Line.Other)

	kind, _, _ = parse_child_line("progress nope")
	testing.expect_value(t, kind, Child_Line.Other)

	kind, _, _ = parse_child_line("progress 1.5")
	testing.expect_value(t, kind, Child_Line.Other)
}

@(test)
test_take_line_splits_and_keeps_the_remainder :: proc(t: ^testing.T) {
	buffer: [dynamic]u8
	defer delete(buffer)
	append(&buffer, ..[]u8{'a', '\n', 'b', 'c', '\n', 'd'})

	line, ok := take_line(&buffer)
	testing.expect(t, ok)
	testing.expect_value(t, line, "a")
	delete(line)
	line, ok = take_line(&buffer)
	testing.expect(t, ok)
	testing.expect_value(t, line, "bc")
	delete(line)
	_, ok = take_line(&buffer)
	testing.expect(t, !ok)
	testing.expect_value(t, string(buffer[:]), "d")
}

@(test)
test_control_progress_reaches_the_sink_clamped :: proc(t: ^testing.T) {
	control: Render_Control
	sink := Progress_Sink{}
	control.on_progress = sink_progress
	control.progress_ctx = rawptr(&sink)
	control_set_progress(&control, 0.4)
	testing.expect_value(t, sink.value, 0.4)
	testing.expect_value(t, control_progress(&control), 0.4)
	control_set_progress(&control, 2)
	testing.expect_value(t, sink.value, 1)
	testing.expect_value(t, control_progress(&control), 1)
}

@(private)
wait_child :: proc(
	t: ^testing.T,
	command: string,
	control: ^Render_Control,
	output: string,
) -> (
	ok: bool,
	err: string,
) {
	process, stdin, started, start_err := child.spawn_stdin_stdout(
		[]string{"cmd.exe", "/C", command},
		true,
	)
	if !testing.expectf(t, started, "the child starts: %s", start_err) {
		delete(start_err)
		return false, ""
	}
	defer child.close(&process)
	if stdin != nil {
		defer {
			_ = os2.close(stdin)
		}
	}
	return child_export_wait(&process, stdin, control, output)
}

@(test)
test_child_export_wait_reads_progress_and_succeeds :: proc(t: ^testing.T) {
	control: Render_Control
	ok, err := wait_child(t, "echo progress 0.5 & exit /b 0", &control, "export-child-wait-ok.mp4")
	if err != "" {
		delete(err)
	}
	testing.expect(t, ok, "a zero exit is a successful export")
	testing.expect_value(t, control_progress(&control), 0.5)
}

@(test)
test_child_export_wait_reports_the_error_line_and_cleans_staging :: proc(t: ^testing.T) {
	output := "export-child-wait-fail.mp4"
	staging := fmt.aprintf("%s.partial.mp4", output)
	defer delete(staging)
	_ = os.write_entire_file(staging, []byte{1, 2, 3})

	control: Render_Control
	ok, err := wait_child(t, "echo error boom & exit /b 1", &control, output)
	defer {
		if err != "" {
			delete(err)
		}
	}
	testing.expect(t, !ok, "a nonzero exit fails the export")
	testing.expect(t, strings.contains(err, "boom"), "the child's error line is reported")
	testing.expect(t, !os.exists(staging), "a failed child leaves no staging file")
}

@(test)
test_child_export_wait_maps_the_cancel_exit :: proc(t: ^testing.T) {
	control: Render_Control
	ok, err := wait_child(t, "exit /b 2", &control, "export-child-wait-cancel.mp4")
	if err != "" {
		delete(err)
	}
	testing.expect(t, !ok, "the cancel exit is not a successful export")
}
