package ffmpeg

import "core:fmt"
import "core:math"
import "core:strconv"
import "core:strings"

import "../child"

ERROR_TAIL_LIMIT :: 2048

first_line :: proc(data: []byte) -> string {
	text := strings.trim_space(string(data))
	if newline := strings.index_byte(text, '\n'); newline >= 0 {
		return strings.trim_space(text[:newline])
	}
	return text
}

is_finite :: proc(value: f64) -> bool {
	return !math.is_nan(value) && !math.is_inf(value)
}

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

process_failure :: proc(tool: string, code: int, stderr: []byte) -> string {
	text := strings.trim_space(string(stderr))
	if text == "" {
		return fmt.aprintf("%s exited with code %d", tool, code)
	}
	if len(text) > ERROR_TAIL_LIMIT {
		text = text[len(text) - ERROR_TAIL_LIMIT:]
		if newline := strings.index_byte(text, '\n'); newline >= 0 {
			text = text[newline + 1:]
		}
	}
	return fmt.aprintf("%s exited with code %d: %s", tool, code, text)
}

probe_video :: proc(path: string) -> (width, height, fps: int, err: string) {
	args := []string{
		ffprobe_path(),
		"-hide_banner",
		"-loglevel", "error",
		"-select_streams", "v:0",
		"-show_entries", "stream=width,height,avg_frame_rate",
		"-of", "csv=p=0",
		path,
	}
	captured, run_err := child.run_capture(args)
	defer delete(captured.stdout)
	defer delete(captured.stderr)
	if run_err != "" {
		defer delete(run_err)
		return 0, 0, 0, fmt.aprintf("ffprobe could not start: %s", run_err)
	}
	if !captured.state.exited || captured.state.exit_code != 0 {
		return 0, 0, 0, process_failure("ffprobe", captured.state.exit_code, captured.stderr)
	}

	text := first_line(captured.stdout)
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

probe_duration :: proc(path: string) -> (duration: f64, err: string) {
	args := []string{
		ffprobe_path(),
		"-hide_banner",
		"-loglevel", "error",
		"-show_entries", "format=duration",
		"-of", "default=noprint_wrappers=1:nokey=1",
		path,
	}
	captured, run_err := child.run_capture(args)
	defer delete(captured.stdout)
	defer delete(captured.stderr)
	if run_err != "" {
		defer delete(run_err)
		return 0, fmt.aprintf("ffprobe could not start: %s", run_err)
	}
	if !captured.state.exited || captured.state.exit_code != 0 {
		return 0, process_failure("ffprobe", captured.state.exit_code, captured.stderr)
	}

	value, parsed := strconv.parse_f64(first_line(captured.stdout))
	if !parsed || !is_finite(value) || value <= 0 {
		return 0, fmt.aprintf("ffprobe could not determine the duration of %s", path)
	}
	return value, ""
}

probe_audio :: proc(path: string) -> (has_audio: bool, err: string) {
	args := []string{
		ffprobe_path(),
		"-hide_banner",
		"-loglevel", "error",
		"-select_streams", "a:0",
		"-show_entries", "stream=index",
		"-of", "csv=p=0",
		path,
	}
	captured, run_err := child.run_capture(args)
	defer delete(captured.stdout)
	defer delete(captured.stderr)
	if run_err != "" {
		defer delete(run_err)
		return false, fmt.aprintf("ffprobe could not start: %s", run_err)
	}
	if !captured.state.exited || captured.state.exit_code != 0 {
		return false, process_failure("ffprobe", captured.state.exit_code, captured.stderr)
	}
	return first_line(captured.stdout) != "", ""
}

Media_Probe :: struct {
	duration:  f64,
	width:     int,
	height:    int,
	fps:       int,
	has_audio: bool,
}

Media_Parse_Error :: enum {
	None,
	No_Video,
	No_Duration,
}

parse_media :: proc(text: string) -> (media: Media_Probe, parse_err: Media_Parse_Error) {
	active_video := false
	video_seen := false
	duration_seen := false
	rest := text
	for raw_line in strings.split_lines_iterator(&rest) {
		line := strings.trim_space(raw_line)
		equals := strings.index_byte(line, '=')
		if equals < 0 {
			continue
		}
		key := strings.trim_space(line[:equals])
		value := strings.trim_space(line[equals + 1:])
		switch key {
		case "codec_type":
			switch value {
			case "video":
				active_video = !video_seen
				video_seen = true
			case "audio":
				media.has_audio = true
				active_video = false
			case:
				active_video = false
			}
		case "width":
			if active_video {
				if parsed, ok := strconv.parse_int(value, 10); ok {
					media.width = parsed
				}
			}
		case "height":
			if active_video {
				if parsed, ok := strconv.parse_int(value, 10); ok {
					media.height = parsed
				}
			}
		case "avg_frame_rate":
			if active_video {
				if rate, ok := parse_rate(value); ok {
					media.fps = int(math.round(rate))
				}
			}
		case "duration":
			if !duration_seen {
				if parsed, ok := strconv.parse_f64(value); ok && is_finite(parsed) && parsed > 0 {
					media.duration = parsed
					duration_seen = true
				}
			}
		}
	}
	if media.width <= 0 || media.height <= 0 {
		return media, .No_Video
	}
	if media.duration <= 0 {
		return media, .No_Duration
	}
	return media, .None
}

probe_media :: proc(
	path: string,
) -> (
	duration: f64,
	width, height, fps: int,
	has_audio: bool,
	err: string,
) {
	args := []string{
		ffprobe_path(),
		"-hide_banner",
		"-loglevel", "error",
		"-show_entries", "stream=codec_type,width,height,avg_frame_rate:format=duration",
		"-of", "default=noprint_wrappers=1",
		path,
	}
	captured, run_err := child.run_capture(args)
	defer delete(captured.stdout)
	defer delete(captured.stderr)
	if run_err != "" {
		defer delete(run_err)
		return 0, 0, 0, 0, false, fmt.aprintf("ffprobe could not start: %s", run_err)
	}
	if !captured.state.exited || captured.state.exit_code != 0 {
		return 0, 0, 0, 0, false, process_failure("ffprobe", captured.state.exit_code, captured.stderr)
	}
	media, parse_err := parse_media(string(captured.stdout))
	switch parse_err {
	case .No_Video:
		return 0, 0, 0, 0, false, fmt.aprintf("ffprobe could not read the video size of %s", path)
	case .No_Duration:
		return 0, media.width, media.height, media.fps, false, fmt.aprintf(
			"ffprobe could not determine the duration of %s",
			path,
		)
	case .None:
	}
	return media.duration, media.width, media.height, media.fps, media.has_audio, ""
}
