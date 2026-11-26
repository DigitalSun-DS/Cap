package export

import "core:fmt"
import "core:math"
import "core:os"
import "core:os/os2"
import "core:strconv"
import "core:strings"

import "../recorder"

Source :: struct {
	path:      string,
	duration:  f64,
	width:     int,
	height:    int,
	fps:       int,
	has_audio: bool,
}

Clip :: struct {
	source:     int,
	source_in:  f64,
	source_out: f64,
	speed:      f64,
}

@(private="package")
error_tail_limit :: 500

@(private="package")
duration_tolerance :: 0.05

render :: proc(sources: []Source, clips: []Clip, output: string) -> (ok: bool, err: string) {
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
		if !is_finite(clip.speed) || clip.speed <= 0 {
			return false, fmt.aprintf("clip %d has an invalid speed", index)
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

	resolved := make([]Source, len(sources))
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

	with_audio := true
	for clip in clips {
		if !resolved[clip.source].has_audio {
			with_audio = false
			break
		}
	}

	filter_builder := strings.builder_make()
	defer strings.builder_destroy(&filter_builder)
	write_filter_graph(&filter_builder, clips, with_audio, out_width, out_height)
	filter := strings.to_string(filter_builder)

	args: [dynamic]string
	defer delete(args)
	append(&args, recorder.ffmpeg_path(), "-hide_banner", "-loglevel", "warning")
	for clip in clips {
		append(&args, "-i", resolved[clip.source].path)
	}
	append(&args, "-filter_complex", filter)
	if with_audio {
		append(&args, "-map", "[vout]", "-map", "[aout]")
	} else {
		append(&args, "-map", "[vout]")
	}
	append(&args, ..recorder.encoder_export_args(recorder.encoder_pick()))
	if with_audio {
		append(&args, "-c:a", "aac", "-b:a", "192k")
	}

	fps_buf: [16]u8
	fps_arg := ""
	if first.fps > 0 {
		fps_arg = fmt.bprintf(fps_buf[:], "%d", first.fps)
		append(&args, "-fps_mode", "cfr", "-r", fps_arg)
	}
	append(&args, "-movflags", "+faststart", "-y", output)

	state, stdout, stderr, run_err := os2.process_exec({command = args[:]}, context.allocator)
	defer delete(stdout)
	defer delete(stderr)
	if run_err != nil {
		return false, fmt.aprintf("ffmpeg could not start: %v", run_err)
	}
	if !state.exited {
		return false, fmt.aprintf("ffmpeg did not exit")
	}
	if state.exit_code != 0 {
		return false, process_failure("ffmpeg", state.exit_code, stderr)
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
write_filter_graph :: proc(	builder: ^strings.Builder,
	clips: []Clip,
	with_audio: bool,
	width, height: int,
) {
	for clip, index in clips {
		if index > 0 {
			strings.write_byte(builder, ';')
		}
		fmt.sbprintf(
			builder,
			"[%d:v]trim=start=%.6f:end=%.6f,setpts=",
			index,
			clip.source_in,
			clip.source_out,
		)
		if clip.speed == 1 {
			strings.write_string(builder, "PTS-STARTPTS")
		} else {
			fmt.sbprintf(builder, "(PTS-STARTPTS)/%.9f", clip.speed)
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

		if with_audio {
			fmt.sbprintf(
				builder,
				";[%d:a]atrim=start=%.6f:end=%.6f,asetpts=PTS-STARTPTS",
				index,
				clip.source_in,
				clip.source_out,
			)
			write_atempo(builder, clip.speed)
			fmt.sbprintf(builder, "[a%d]", index)
		}
	}

	strings.write_byte(builder, ';')
	for index in 0 ..< len(clips) {
		fmt.sbprintf(builder, "[v%d]", index)
		if with_audio {
			fmt.sbprintf(builder, "[a%d]", index)
		}
	}
	fmt.sbprintf(
		builder,
		"concat=n=%d:v=1:a=%d[vout]",
		len(clips),
		with_audio ? 1 : 0,
	)
	if with_audio {
		strings.write_string(builder, "[aout]")
	}
}

@(private="package")
write_atempo :: proc(builder: ^strings.Builder, speed: f64) {
	if speed == 1 {
		return
	}
	// FFmpeg's atempo only accepts factors in 0.5..2.0, so chained factors cover other speeds.
	remaining := speed
	for remaining > 2 {
		strings.write_string(builder, ",atempo=2")
		remaining /= 2
	}
	for remaining < 0.5 {
		strings.write_string(builder, ",atempo=0.5")
		remaining /= 0.5
	}
	if abs(remaining - 1) > 1e-9 {
		fmt.sbprintf(builder, ",atempo=%.6f", remaining)
	}
}

@(private="package")
probe_video :: proc(path: string) -> (width, height, fps: int, err: string) {
	args := []string{
		recorder.ffprobe_path(),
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
		recorder.ffprobe_path(),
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
		recorder.ffprobe_path(),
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
