package headless

import "core:fmt"
import "core:math"
import "core:time"

import "../child"
import "../ffmpeg"
import "../media"
import "../media_ffmpeg"
import "../model"
import "../ppm"
import "../scene"

EXPORT_TRUTH_SAMPLES :: 3
EXPORT_SAMPLE_FRACTIONS := [EXPORT_TRUTH_SAMPLES]f64{0.25, 0.6, 0.9}

Export_Truth :: struct {
	luma:      f64,
	rmse:      f64,
	boundary:  f64,
	audio_db:  f64,
	has_audio: bool,
}

read_frame_at :: proc(path: string, at: f64, width: int, pixels: []u32) -> (w, h: int, ok: bool) {
	session: media_ffmpeg.Session
	defer media_ffmpeg.session_close(&session)
	opened, open_err := media_ffmpeg.session_open_at(&session, path, width, at)
	if !opened {
		fmt.eprintfln("export truth: open %s at %.3f: %s", path, at, media.error_text(&open_err))
		return 0, 0, false
	}
	info := media_ffmpeg.session_info(&session)
	if len(pixels) < info.out_w * info.out_h {
		fmt.eprintfln("export truth: %s frame does not fit the sample buffer", path)
		return 0, 0, false
	}
	_, _, read_ok := media_ffmpeg.session_read(&session, pixels)
	if !read_ok {
		fmt.eprintfln("export truth: %s has no frame at %.3f", path, at)
	}
	return info.out_w, info.out_h, read_ok
}

audio_rms_db :: proc(path: string) -> (db: f64, ok: bool) {
	args := []string{
		ffmpeg.ffmpeg_path(),
		"-hide_banner",
		"-loglevel", "error",
		"-i", path,
		"-vn",
		"-ac", "1",
		"-ar", "8000",
		"-f", "s16le",
		"-",
	}
	process, started, spawn_err := child.spawn(args)
	if !started {
		fmt.eprintfln("export truth: audio pipe: %s", spawn_err)
		delete(spawn_err)
		return 0, false
	}
	defer child.close(&process)

	sum: f64
	count: int
	buffer: [8192]u8
	misses := 0
	for {
		has_data, exited := child.poll(&process)
		if has_data {
			misses = 0
			n, _ := child.read(&process, buffer[:])
			samples := n / 2
			for index in 0 ..< samples {
				value := i16(u16(buffer[index * 2]) | u16(buffer[index * 2 + 1]) << 8)
				sum += f64(value) * f64(value)
				count += 1
			}
		}
		if exited {
			break
		}
		if !has_data {
			if misses < 64 {
				time.sleep(0)
				misses += 1
			} else {
				time.sleep(1 * time.Millisecond)
			}
		}
	}
	if count == 0 {
		return 0, false
	}
	rms := math.sqrt(sum / f64(count)) / 32768.0
	return 20 * math.log10(max(rms, 1e-9)), true
}

export_truth :: proc(
	timeline: ^model.Timeline,
	output: string,
	width, height: int,
) -> (truth: Export_Truth, ok: bool) {
	if width < 2 || height < 2 {
		return {}, false
	}
	total := model.timeline_duration(timeline)
	if total <= 0 {
		return {}, false
	}

	pixels := width * height
	output_frame := make([]u32, pixels)
	defer delete(output_frame)
	source_frame := make([]u32, pixels)
	defer delete(source_frame)
	first := make([]u32, pixels)
	defer delete(first)
	last := make([]u32, pixels)
	defer delete(last)

	for fraction, index in EXPORT_SAMPLE_FRACTIONS {
		at := total * fraction
		out_w, out_h, out_ok := read_frame_at(output, at, width, output_frame)
		if !out_ok || out_w != width || out_h != height {
			fmt.eprintfln(
				"export truth: output frame at %.3f is %dx%d, want %dx%d",
				at,
				out_w,
				out_h,
				width,
				height,
			)
			return {}, false
		}
		if index == 0 {
			copy(first, output_frame)
			truth.luma = ppm.argb_mean(output_frame).luma
		}
		if index == EXPORT_TRUTH_SAMPLES - 1 {
			copy(last, output_frame)
		}

		frame, frame_ok := scene.frame_at(timeline, at)
		if !frame_ok || frame.count == 0 {
			fmt.eprintfln("export truth: the timeline has no frame at %.3f", at)
			return {}, false
		}
		layer, has_layer := scene.layer_for_track(frame, model.timeline_media_track(timeline))
		if !has_layer {
			fmt.eprintfln("export truth: the media track has no layer at %.3f", at)
			return {}, false
		}
		if layer.source < 0 || layer.source >= len(timeline.sources) {
			fmt.eprintfln("export truth: frame at %.3f names source %d", at, layer.source)
			return {}, false
		}
		source_path := timeline.sources[layer.source].path
		src_w, src_h, src_ok := read_frame_at(source_path, layer.source_time, width, source_frame)
		if !src_ok || src_w != width || src_h != height {
			fmt.eprintfln(
				"export truth: source %s frame at %.3f is %dx%d, want %dx%d",
				source_path,
				layer.source_time,
				src_w,
				src_h,
				width,
				height,
			)
			return {}, false
		}
		truth.rmse = max(truth.rmse, ppm.argb_rmse(output_frame, source_frame))
	}

	truth.boundary = ppm.argb_rmse(first, last)

	truth.audio_db, truth.has_audio = audio_rms_db(output)
	return truth, true
}
