package export

import "core:fmt"
import "core:math"
import "core:os"
import "core:os/os2"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:time"

import "../audio_graph"
import "../ffmpeg"
import "../model"
import "../scene"

SUITE_PATH :: "src/export"

@(private="package")
error_tail_limit :: 500

@(private="package")
duration_tolerance :: 0.05

Render_Control :: struct {
	mutex:       sync.Mutex,
	progress:    f64,
	cancel:      bool,
	process:     os2.Process,
	has_process: bool,
}

Export_Options :: struct {
	bits_per_pixel: f64,
}

control_progress :: proc(control: ^Render_Control) -> f64 {
	if control == nil {
		return 0
	}
	sync.lock(&control.mutex)
	defer sync.unlock(&control.mutex)
	return clamp(control.progress, 0, 1)
}

control_cancel :: proc(control: ^Render_Control) {
	if control == nil {
		return
	}
	sync.lock(&control.mutex)
	control.cancel = true
	sync.unlock(&control.mutex)
}

control_cancelled :: proc(control: ^Render_Control) -> bool {
	if control == nil {
		return false
	}
	sync.lock(&control.mutex)
	defer sync.unlock(&control.mutex)
	return control.cancel
}

render :: proc(
	sources: []model.Timeline_Source,
	clips: []model.Timeline_Clip,
	output: string,
	options := Export_Options{},
) -> (
	ok: bool,
	err: string,
) {
	return render_controlled(sources, clips, output, nil, options)
}

render_controlled :: proc(
	sources: []model.Timeline_Source,
	clips: []model.Timeline_Clip,
	output: string,
	control: ^Render_Control,
	options := Export_Options{},
) -> (
	ok: bool,
	err: string,
) {
	if len(sources) == 0 {
		return false, fmt.aprintf("no sources to export")
	}
	if len(clips) == 0 {
		return false, fmt.aprintf("no clips to export")
	}
	if output == "" {
		return false, fmt.aprintf("output path is empty")
	}

	for clip, index in clips {
		if clip.source < 0 || clip.source >= len(sources) {
			return false, fmt.aprintf(
				"clip %d references source %d, but there are %d sources",
				index,
				clip.source,
				len(sources),
			)
		}
		if !is_finite(clip.source_in) || !is_finite(clip.source_out) {
			return false, fmt.aprintf("clip %d has a non-finite trim range", index)
		}
		if clip.source_in < 0 {
			return false, fmt.aprintf("clip %d starts before zero", index)
		}
		span := clip.source_out - clip.source_in
		if !is_finite(span) || span <= 0 {
			return false, fmt.aprintf("clip %d has a non-positive source span", index)
		}
	}

	used := make([]bool, len(sources))
	defer delete(used)
	for clip in clips {
		used[clip.source] = true
	}

	resolved := make([]model.Timeline_Source, len(sources))
	copy(resolved, sources)
	defer delete(resolved)

	for &source, index in resolved {
		if !used[index] {
			continue
		}
		if source.path == "" {
			return false, fmt.aprintf("source %d has no path", index)
		}
		if !os.exists(source.path) {
			return false, fmt.aprintf("source %d does not exist: %s", index, source.path)
		}

		if source.width <= 0 || source.height <= 0 || source.fps <= 0 {
			width, height, fps, probe_err := probe_video(source.path)
			if probe_err != "" {
				return false, probe_err
			}
			if source.width <= 0 || source.height <= 0 {
				source.width = width
				source.height = height
			}
			if source.fps <= 0 {
				source.fps = fps
			}
		}
		if !is_finite(source.duration) || source.duration <= 0 {
			duration, probe_err := probe_duration(source.path)
			if probe_err != "" {
				return false, probe_err
			}
			source.duration = duration
		}
		if !source.has_audio {
			has_audio, probe_err := probe_audio(source.path)
			if probe_err != "" {
				return false, probe_err
			}
			source.has_audio = has_audio
		}
		if source.width <= 0 || source.height <= 0 {
			return false, fmt.aprintf("source %d has no usable video size", index)
		}
	}

	for clip, index in clips {
		source := resolved[clip.source]
		if source.duration > 0 && clip.source_out > source.duration + duration_tolerance {
			return false, fmt.aprintf(
				"clip %d ends at %.3f s, beyond source %d's %.3f s",
				index,
				clip.source_out,
				clip.source,
				source.duration,
			)
		}
		if source.duration > 0 && clip.source_in >= source.duration {
			return false, fmt.aprintf(
				"clip %d starts at %.3f s, at or beyond source %d's %.3f s",
				index,
				clip.source_in,
				clip.source,
				source.duration,
			)
		}
	}

	first := resolved[clips[0].source]
	out_width := first.width & ~int(1)
	out_height := first.height & ~int(1)
	if out_width < 2 || out_height < 2 {
		return false, fmt.aprintf("the first clip's source is too small to export")
	}

	view_sources := make([dynamic]model.Timeline_Source, len(resolved), context.allocator)
	defer delete(view_sources)
	copy(view_sources[:], resolved)
	view_clips := make([dynamic]model.Timeline_Clip, len(clips), context.allocator)
	defer delete(view_clips)
	copy(view_clips[:], clips)

	segments, segments_ok := scene.segments(&model.Timeline{sources = view_sources, clips = view_clips})
	defer delete(segments)
	if !segments_ok {
		return false, fmt.aprintf("the timeline has no exportable segments")
	}

	filter_builder := strings.builder_make()
	defer strings.builder_destroy(&filter_builder)
	write_filter_graph(&filter_builder, segments, resolved[:], out_width, out_height)
	filter := strings.to_string(filter_builder)

	total_duration := segments[len(segments) - 1].output_end

	args: [dynamic]string
	defer delete(args)
	append(
		&args,
		ffmpeg.ffmpeg_path(),
		"-hide_banner",
		"-loglevel",
		"warning",
		"-progress",
		"pipe:1",
		"-nostats",
	)
	for segment in segments {
		append(&args, "-i", resolved[segment.source].path)
	}
	append(&args, "-filter_complex", filter)
	append(&args, "-map", "[vout]", "-map", "[aout]")
	kind := ffmpeg.encoder_pick()
	bitrate_args: ffmpeg.Encoder_Export_Args
	defer ffmpeg.encoder_export_args_destroy(&bitrate_args)
	if options.bits_per_pixel > 0 && first.fps > 0 {
		bitrate := int(f64(out_width * out_height * first.fps) * options.bits_per_pixel)
		if bitrate > 0 {
			bitrate_args = ffmpeg.encoder_export_bitrate_args(kind, bitrate)
		}
	}
	if len(bitrate_args.values) > 0 {
		append(&args, ..bitrate_args.values[:])
	} else {
		append(&args, ..ffmpeg.encoder_export_args(kind))
	}
	append(&args, "-c:a", "aac", "-b:a", "192k")

	fps_buf: [16]u8
	fps_arg := ""
	if first.fps > 0 {
		fps_arg = fmt.bprintf(fps_buf[:], "%d", first.fps)
		append(&args, "-fps_mode", "cfr", "-r", fps_arg)
	}
	append(&args, "-movflags", "+faststart", "-y", output)

	if control_cancelled(control) {
		return false, fmt.aprintf("export cancelled")
	}

	stdout_r, stdout_w, stdout_err := os2.pipe()
	if stdout_err != nil {
		return false, fmt.aprintf("ffmpeg stdout pipe failed: %v", stdout_err)
	}
	defer os2.close(stdout_r)

	stderr_r, stderr_w, stderr_err := os2.pipe()
	if stderr_err != nil {
		return false, fmt.aprintf("ffmpeg stderr pipe failed: %v", stderr_err)
	}
	defer os2.close(stderr_r)

	process: os2.Process
	{
		defer os2.close(stdout_w)
		defer os2.close(stderr_w)
		start_err: os2.Error
		process, start_err = os2.process_start(
			{command = args[:], stdout = stdout_w, stderr = stderr_w},
		)
		if start_err != nil {
			return false, fmt.aprintf("ffmpeg could not start: %v", start_err)
		}
	}

	if control != nil {
		sync.lock(&control.mutex)
		control.process = process
		control.has_process = true
		control.progress = 0
		sync.unlock(&control.mutex)
	}

	buf: [4096]u8
	tail_buf: [error_tail_limit]u8
	tail_len := 0
	line_buf: [128]u8
	line_len := 0

	stdout_done, stderr_done, cancelled, have_state := false, false, false, false
	state: os2.Process_State
	wait_err: os2.Error

	for !stdout_done || !stderr_done {
		drained := false

		if !stdout_done {
			has_data, peek_err := os2.pipe_has_data(stdout_r)
			if peek_err != nil {
				stdout_done = true
			} else if has_data {
				n, read_err := os2.read(stdout_r, buf[:])
				if n > 0 {
					drained = true
					line_len = consume_progress(buf[:n], line_buf[:], line_len, control, total_duration)
				}
				if read_err != nil {
					stdout_done = true
				}
			}
		}

		if !stderr_done {
			has_data, peek_err := os2.pipe_has_data(stderr_r)
			if peek_err != nil {
				stderr_done = true
			} else if has_data {
				n, read_err := os2.read(stderr_r, buf[:])
				if n > 0 {
					drained = true
					tail_len = append_stderr_tail(tail_buf[:], tail_len, buf[:n])
				}
				if read_err != nil {
					stderr_done = true
				}
			}
		}

		if control != nil && !cancelled && control_cancelled(control) {
			cancelled = true
			sync.lock(&control.mutex)
			if control.has_process {
				_ = os2.process_kill(control.process)
			}
			sync.unlock(&control.mutex)
		}

		if drained {
			continue
		}
		if stdout_done && stderr_done {
			break
		}

		time.sleep(5 * time.Millisecond)
		if !have_state {
			checked, check_err := os2.process_wait(process, timeout=0)
			if check_err == nil {
				state = checked
				have_state = true
			}
		}
		// PeekNamedPipe can keep reporting an empty pipe without an EOF once the
		// child is gone, so a zero-timeout wait decides when to stop reading.
		if have_state && state.exited {
			stdout_done = true
			stderr_done = true
		}
	}

	if !have_state {
		if !cancelled && control_cancelled(control) {
			cancelled = true
			sync.lock(&control.mutex)
			if control.has_process {
				_ = os2.process_kill(control.process)
			}
			sync.unlock(&control.mutex)
		}
		state, wait_err = os2.process_wait(process)
	}
	if control != nil {
		sync.lock(&control.mutex)
		control.has_process = false
		control.process = {}
		sync.unlock(&control.mutex)
	}
	_ = os2.process_close(process)
	if cancelled || control_cancelled(control) {
		return false, fmt.aprintf("export cancelled")
	}
	if wait_err != nil {
		return false, fmt.aprintf("ffmpeg could not be waited on: %v", wait_err)
	}
	if !state.exited {
		return false, fmt.aprintf("ffmpeg did not exit")
	}
	if state.exit_code != 0 {
		return false, process_failure("ffmpeg", state.exit_code, tail_buf[:tail_len])
	}

	if !os.exists(output) {
		return false, fmt.aprintf("ffmpeg finished but did not create %s", output)
	}
	if os.file_size_from_path(output) <= 0 {
		return false, fmt.aprintf("ffmpeg created an empty file at %s", output)
	}
	return true, ""
}

probe_media :: proc(
	path: string,
) -> (
	duration: f64,
	width, height, fps: int,
	has_audio: bool,
	err: string,
) {
	width, height, fps, err = probe_video(path)
	if err != "" {
		return
	}
	duration, err = probe_duration(path)
	if err != "" {
		return
	}
	has_audio, err = probe_audio(path)
	return
}

@(private="package")
write_filter_graph :: proc(
	builder: ^strings.Builder,
	segments: []scene.Segment,
	sources: []model.Timeline_Source,
	width, height: int,
) {
	for segment, index in segments {
		if index > 0 {
			strings.write_byte(builder, ';')
		}
		speed := segment.speed
		if !is_finite(speed) || speed <= 0 {
			speed = 1
		}
		fmt.sbprintf(
			builder,
			"[%d:v]trim=start=%.6f:end=%.6f,setpts=",
			index,
			segment.source_in,
			segment.source_out,
		)
		if speed == 1 {
			strings.write_string(builder, "PTS-STARTPTS")
		} else {
			fmt.sbprintf(builder, "(PTS-STARTPTS)/%.9f", speed)
		}
		fmt.sbprintf(
			builder,
			",scale=%d:%d:force_original_aspect_ratio=decrease,pad=%d:%d:(ow-iw)/2:(oh-ih)/2,setsar=1,format=yuv420p[v%d]",
			width,
			height,
			width,
			height,
			index,
		)

		strings.write_byte(builder, ';')
		if sources[segment.source].has_audio {
			fmt.sbprintf(
				builder,
				"[%d:a]atrim=start=%.6f:end=%.6f,asetpts=PTS-STARTPTS,aresample=48000,aformat=sample_fmts=fltp:channel_layouts=stereo",
				index,
				segment.source_in,
				segment.source_out,
			)
			write_atempo(builder, speed)
			fmt.sbprintf(builder, "[a%d]", index)
		} else {
			duration := (segment.source_out - segment.source_in) / max(speed, 0.0001)
			fmt.sbprintf(
				builder,
				"anullsrc=channel_layout=stereo:sample_rate=48000,atrim=duration=%.6f,asetpts=PTS-STARTPTS,aformat=sample_fmts=fltp:channel_layouts=stereo[a%d]",
				duration,
				index,
			)
		}
	}

	strings.write_byte(builder, ';')
	for index in 0 ..< len(segments) {
		fmt.sbprintf(builder, "[v%d]", index)
		fmt.sbprintf(builder, "[a%d]", index)
	}
	fmt.sbprintf(builder, "concat=n=%d:v=1:a=1[vout][aout]", len(segments))
}

@(private="package")
write_atempo :: proc(builder: ^strings.Builder, speed: f64) {
	factors: [64]f64
	count := audio_graph.atempo_factors(speed, factors[:])
	for factor, index in factors[:count] {
		switch {
		case index == count - 1:
			fmt.sbprintf(builder, ",atempo=%.6f", factor)
		case factor == 2:
			strings.write_string(builder, ",atempo=2")
		case factor == 0.5:
			strings.write_string(builder, ",atempo=0.5")
		case:
			fmt.sbprintf(builder, ",atempo=%.6f", factor)
		}
	}
}

@(private="package")
probe_video :: proc(path: string) -> (width, height, fps: int, err: string) {
	args := []string{
		ffmpeg.ffprobe_path(),
		"-hide_banner",
		"-loglevel", "error",
		"-select_streams", "v:0",
		"-show_entries", "stream=width,height,avg_frame_rate",
		"-of", "csv=p=0",
		path,
	}
	state, stdout, stderr, run_err := os2.process_exec({command = args}, context.allocator)
	defer delete(stdout)
	defer delete(stderr)
	if run_err != nil {
		return 0, 0, 0, fmt.aprintf("ffprobe could not start: %v", run_err)
	}
	if !state.exited || state.exit_code != 0 {
		return 0, 0, 0, process_failure("ffprobe", state.exit_code, stderr)
	}

	text := first_line(stdout)
	first_comma := strings.index_byte(text, ',')
	if first_comma < 0 {
		return 0, 0, 0, fmt.aprintf("ffprobe could not read the video size of %s", path)
	}
	parsed_width, width_ok := strconv.parse_int(strings.trim_space(text[:first_comma]), 10)

	rest := text[first_comma + 1:]
	second_comma := strings.index_byte(rest, ',')
	height_text := rest
	rate_text := ""
	if second_comma >= 0 {
		height_text = rest[:second_comma]
		rate_text = rest[second_comma + 1:]
	}

	parsed_height, height_ok := strconv.parse_int(strings.trim_space(height_text), 10)
	if !width_ok || !height_ok || parsed_width <= 0 || parsed_height <= 0 {
		return 0, 0, 0, fmt.aprintf("ffprobe could not read the video size of %s", path)
	}

	parsed_fps := 0
	if rate, rate_ok := parse_rate(rate_text); rate_ok {
		parsed_fps = int(math.round(rate))
	}
	return parsed_width, parsed_height, parsed_fps, ""
}

@(private="package")
probe_duration :: proc(path: string) -> (duration: f64, err: string) {
	args := []string{
		ffmpeg.ffprobe_path(),
		"-hide_banner",
		"-loglevel", "error",
		"-show_entries", "format=duration",
		"-of", "default=noprint_wrappers=1:nokey=1",
		path,
	}
	state, stdout, stderr, run_err := os2.process_exec({command = args}, context.allocator)
	defer delete(stdout)
	defer delete(stderr)
	if run_err != nil {
		return 0, fmt.aprintf("ffprobe could not start: %v", run_err)
	}
	if !state.exited || state.exit_code != 0 {
		return 0, process_failure("ffprobe", state.exit_code, stderr)
	}

	value, parsed := strconv.parse_f64(first_line(stdout))
	if !parsed || !is_finite(value) || value <= 0 {
		return 0, fmt.aprintf("ffprobe could not determine the duration of %s", path)
	}
	return value, ""
}

@(private="package")
probe_audio :: proc(path: string) -> (has_audio: bool, err: string) {
	args := []string{
		ffmpeg.ffprobe_path(),
		"-hide_banner",
		"-loglevel", "error",
		"-select_streams", "a:0",
		"-show_entries", "stream=index",
		"-of", "csv=p=0",
		path,
	}
	state, stdout, stderr, run_err := os2.process_exec({command = args}, context.allocator)
	defer delete(stdout)
	defer delete(stderr)
	if run_err != nil {
		return false, fmt.aprintf("ffprobe could not start: %v", run_err)
	}
	if !state.exited || state.exit_code != 0 {
		return false, process_failure("ffprobe", state.exit_code, stderr)
	}
	return first_line(stdout) != "", ""
}

@(private="package")
parse_rate :: proc(text: string) -> (rate: f64, ok: bool) {
	trimmed := strings.trim_space(text)
	if slash := strings.index_byte(trimmed, '/'); slash >= 0 {
		numerator, numerator_ok := strconv.parse_f64(strings.trim_space(trimmed[:slash]))
		denominator, denominator_ok := strconv.parse_f64(strings.trim_space(trimmed[slash + 1:]))
		if !numerator_ok || !denominator_ok || denominator == 0 {
			return 0, false
		}
		value := numerator / denominator
		if !is_finite(value) || value <= 0 {
			return 0, false
		}
		return value, true
	}

	value, parsed := strconv.parse_f64(trimmed)
	if !parsed || !is_finite(value) || value <= 0 {
		return 0, false
	}
	return value, true
}

@(private="package")
first_line :: proc(data: []byte) -> string {
	text := strings.trim_space(string(data))
	if newline := strings.index_byte(text, '\n'); newline >= 0 {
		return strings.trim_space(text[:newline])
	}
	return text
}

@(private="package")
is_finite :: proc(value: f64) -> bool {
	return !math.is_nan(value) && !math.is_inf(value)
}

@(private="package")
consume_progress :: proc(
	data: []byte,
	line: []u8,
	line_len: int,
	control: ^Render_Control,
	total: f64,
) -> int {
	remaining := line_len
	for b in data {
		if b == '\n' {
			handle_progress_line(string(line[:remaining]), control, total)
			remaining = 0
		} else if remaining < len(line) {
			line[remaining] = b
			remaining += 1
		}
	}
	return remaining
}

@(private="package")
handle_progress_line :: proc(text: string, control: ^Render_Control, total: f64) {
	if control == nil || total <= 0 {
		return
	}
	value: string
	if strings.has_prefix(text, "out_time_us=") {
		value = text[len("out_time_us="):]
	} else if strings.has_prefix(text, "out_time_ms=") {
		// FFmpeg's out_time_ms is microseconds despite the name.
		value = text[len("out_time_ms="):]
	} else {
		return
	}
	micros, parsed := strconv.parse_i64(strings.trim_space(value))
	if !parsed {
		return
	}
	seconds := max(f64(micros), 0) / 1_000_000
	sync.lock(&control.mutex)
	control.progress = clamp(seconds / total, 0, 1)
	sync.unlock(&control.mutex)
}

@(private="package")
append_stderr_tail :: proc(tail: []u8, tail_len: int, data: []byte) -> int {
	if len(data) >= len(tail) {
		copy(tail, data[len(data) - len(tail):])
		return len(tail)
	}
	keep := min(tail_len, len(tail) - len(data))
	copy(tail[:keep], tail[tail_len - keep:tail_len])
	copy(tail[keep:keep + len(data)], data)
	return keep + len(data)
}

@(private="package")
process_failure :: proc(tool: string, code: int, stderr: []byte) -> string {
	text := strings.trim_space(string(stderr))
	if text == "" {
		return fmt.aprintf("%s exited with code %d", tool, code)
	}
	if len(text) > error_tail_limit {
		text = text[len(text) - error_tail_limit:]
		if newline := strings.index_byte(text, '\n'); newline >= 0 {
			text = text[newline + 1:]
		}
	}
	return fmt.aprintf("%s exited with code %d: %s", tool, code, text)
}
