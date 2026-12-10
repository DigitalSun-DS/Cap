package proxy_gpu

import "core:fmt"
import "core:os/os2"
import "core:strings"
import "core:time"

import dxgi "vendor:directx/dxgi"

import "../child"
import "../export"
import "../mf"
import "policy"

@(private)
configured_proxy_encoder: policy.Proxy_Encoder = .X264

configure_encoder :: proc(enc: policy.Proxy_Encoder) {
	configured_proxy_encoder = enc
}

configured_encoder :: proc() -> policy.Proxy_Encoder {
	return configured_proxy_encoder
}

hardware_h264_count :: proc(luid_hi, luid_lo: u32) -> (count: int, err: string) {
	luid := dxgi.LUID{HighPart = i32(luid_hi), LowPart = luid_lo}
	choices, choices_err := mf.encoder_choices(
		mf.MFT_CATEGORY_VIDEO_ENCODER,
		mf.MFT_ENUM_FLAG_ALL,
		mf.MFT_REGISTER_TYPE_INFO{guidMajorType = mf.MFMediaType_Video, guidSubtype = mf.MFVideoFormat_NV12},
		mf.MFT_REGISTER_TYPE_INFO{guidMajorType = mf.MFMediaType_Video, guidSubtype = mf.MFVideoFormat_H264},
		luid,
	)
	if choices_err != "" {
		return 0, choices_err
	}
	count = mf.count_hardware(choices[:])
	mf.encoder_choices_destroy(&choices)
	return count, ""
}

finalize_proxy :: proc(staging_path, proxy_path: string, control: ^export.Render_Control) -> (ok: bool, err: string) {
	if size_info, stat_err := os2.stat(staging_path, context.temp_allocator); stat_err != nil || size_info.size <= 0 {
		return false, fmt.aprintf("proxy generation wrote an empty file at %s", staging_path)
	}
	if export.control_cancelled(control) {
		return false, fmt.aprintf("proxy generation cancelled")
	}
	_ = os2.remove(proxy_path)
	if rename_err := os2.rename(staging_path, proxy_path); rename_err != nil {
		return false, fmt.aprintf("could not move the proxy into place: %v", rename_err)
	}
	export.control_set_progress(control, 1)
	return true, ""
}

generate :: proc(
	source_path, proxy_path, staging_path: string,
	width, height: int,
	fps_n, fps_d: u32,
	adapter_luid: u64,
	encoder: policy.Proxy_Encoder,
	control: ^export.Render_Control,
) -> (ok: bool, err: string) {
	if source_path == "" || proxy_path == "" || staging_path == "" {
		return false, fmt.aprintf("proxy generation needs a source, proxy and staging path")
	}
	if width <= 0 || height <= 0 || width % 2 != 0 || height % 2 != 0 {
		return false, fmt.aprintf("proxy generation needs even dimensions, got %dx%d", width, height)
	}
	if export.control_cancelled(control) {
		return false, fmt.aprintf("proxy generation cancelled")
	}

	if encoder == .X264 {
		return generate_x264(source_path, proxy_path, staging_path, width, height, control)
	}

	mf.set_context_class(.Export)
	init_ok, init_err := mf.thread_init()
	if !init_ok {
		return false, fmt.aprintf("%s", init_err)
	}
	defer mf.thread_shutdown()

	luid := dxgi.LUID{HighPart = i32(u32(adapter_luid >> 32)), LowPart = u32(adapter_luid)}
	if adapter_luid == 0 {
		device_luid, device_ok := mf.device_luid()
		if !device_ok {
			return false, fmt.aprintf("the opened device has no DXGI adapter LUID")
		}
		luid = device_luid
	}
	hardware, hardware_err := hardware_h264_count(u32(luid.HighPart), luid.LowPart)
	if hardware_err != "" {
		return false, hardware_err
	}
	if hardware == 0 {
		return false, fmt.aprintf(
			"no hardware H.264 encoder on adapter (luid %d:%d)",
			luid.HighPart,
			luid.LowPart,
		)
	}

	_ = os2.remove(staging_path)
	completed := false
	defer {
		if !completed {
			_ = os2.remove(staging_path)
		}
	}

	reader: mf.Reader
	reader_ok, reader_err := mf.open(&reader, source_path, u32(width))
	if !reader_ok {
		return false, fmt.aprintf("%s", reader_err)
	}
	defer mf.close(&reader)

	info := mf.info(&reader)
	rate_n := fps_n
	rate_d := fps_d
	if rate_n == 0 || rate_d == 0 {
		rate_n = max(info.Fps_N, 1)
		rate_d = max(info.Fps_D, 1)
	}
	total := 0
	if info.Duration > 0 {
		total = int(info.Duration * f64(rate_n) / f64(rate_d))
	}

	bitrate := policy.proxy_bitrate(width, height, rate_n, rate_d)
	writer: mf.Writer
	writer_ok, writer_err := mf.writer_open_all_intra(
		&writer,
		staging_path,
		u32(width),
		u32(height),
		rate_n,
		rate_d,
		bitrate,
		false,
	)
	if !writer_ok {
		return false, fmt.aprintf("%s", writer_err)
	}
	defer mf.writer_close(&writer)

	target: mf.Nv12_Target
	target_ok, target_err := mf.nv12_target_init(
		&target,
		info.Out_W,
		info.Out_H,
		u32(width),
		u32(height),
		rate_n,
		rate_d,
	)
	if !target_ok {
		return false, fmt.aprintf("%s", target_err)
	}
	defer mf.nv12_target_destroy(&target)

	frame_duration := mf.writer_frame_duration(rate_n, rate_d)
	frames := 0
	for {
		if export.control_cancelled(control) {
			return false, fmt.aprintf("proxy generation cancelled")
		}
		frame, _, _, frame_ok := mf.read_next_gpu(&reader)
		if !frame_ok {
			break
		}
		nv12, converted := mf.nv12_target_convert(&target, frame.texture, nil)
		if !converted {
			return false, fmt.aprintf("the RGB to NV12 conversion failed at frame %d", frames)
		}
		if !mf.writer_write_video(&writer, nv12, i64(frames) * frame_duration, frame_duration) {
			return false, fmt.aprintf("the hardware encoder rejected frame %d", frames)
		}
		frames += 1
		if total > 0 {
			export.control_set_progress(control, f64(frames) / f64(total))
		} else if frames % 30 == 0 {
			export.control_set_progress(control, 0)
		}
	}
	if reader.error {
		return false, fmt.aprintf("decoding %s failed at frame %d", source_path, frames)
	}
	if frames == 0 {
		return false, fmt.aprintf("the source %s has no decodable frame", source_path)
	}

	if finalize_ok, finalize_err := mf.writer_finalize(&writer); !finalize_ok {
		return false, fmt.aprintf("%s", finalize_err)
	}
	mf.writer_close(&writer)
	final_ok, final_err := finalize_proxy(staging_path, proxy_path, control)
	if !final_ok {
		return false, final_err
	}
	completed = true
	return true, ""
}

@(private)
probe_media_duration :: proc(source_path: string) -> f64 {
	tool := ffprobe_tool_owned()
	defer delete(tool)
	switch tool_check(tool) {
	case .Resolved:
	case .Missing_Bare_Name, .Missing_Path_Like:
		return 0
	}
	argv := policy.media_duration_args(tool, source_path)
	defer policy.free_owned_argv(argv)
	captured, run_err := child.run_capture(argv)
	defer delete(captured.stdout)
	defer delete(captured.stderr)
	if run_err != "" {
		delete(run_err)
		return 0
	}
	if !captured.state.exited || captured.state.exit_code != 0 {
		return 0
	}
	value, ok := policy.parse_duration_s(string(captured.stdout))
	return ok ? value : 0
}

@(private)
take_stderr_line :: proc(buffer: ^[dynamic]u8) -> (line: string, ok: bool) {
	for value, index in buffer[:] {
		if value == '\n' {
			line = strings.clone(string(buffer[:index]))
			remaining := copy(buffer[:], buffer[index + 1:])
			resize(buffer, remaining)
			return line, true
		}
	}
	return "", false
}

@(private)
is_ffmpeg_progress_line :: proc(line: string) -> bool {
	text := strings.trim_space(line)
	return strings.has_prefix(text, "frame=") ||
		strings.has_prefix(text, "fps=") ||
		strings.has_prefix(text, "stream_") ||
		strings.has_prefix(text, "bitrate=") ||
		strings.has_prefix(text, "total_size=") ||
		strings.has_prefix(text, "out_time") ||
		strings.has_prefix(text, "dup_frames=") ||
		strings.has_prefix(text, "drop_frames=") ||
		strings.has_prefix(text, "speed=") ||
		strings.has_prefix(text, "progress=")
}

@(private)
push_stderr_tail :: proc(tail: ^[dynamic]string, line: string) {
	append(tail, strings.clone(line))
	if len(tail^) > 4 {
		delete(tail^[0])
		copy(tail[:], tail[1:])
		resize(tail, len(tail^) - 1)
	}
}

@(private)
join_stderr_tail :: proc(tail: [dynamic]string) -> string {
	if len(tail) == 0 {
		return ""
	}
	joined := strings.join(tail[:], "\n")
	return joined
}

generate_x264 :: proc(
	source_path, proxy_path, staging_path: string,
	width, height: int,
	control: ^export.Render_Control,
) -> (ok: bool, err: string) {
	tool := ffmpeg_tool_owned()
	defer delete(tool)
	switch tool_check(tool) {
	case .Missing_Path_Like:
		return false, fmt.aprintf("ffmpeg not found at %s", tool)
	case .Missing_Bare_Name:
		return false, fmt.aprintf("ffmpeg (%s) is not on PATH", tool)
	case .Resolved:
	}

	_ = os2.remove(staging_path)
	completed := false
	defer {
		if !completed {
			_ = os2.remove(staging_path)
		}
	}

	duration_s := probe_media_duration(source_path)

	argv := policy.x264_proxy_args(tool, source_path, staging_path, width, height)
	defer policy.free_owned_argv(argv)

	proc_child, started, start_err := child.spawn_stderr_only(argv)
	if !started {
		return false, start_err
	}
	defer child.close(&proc_child)

	buffer: [dynamic]u8
	defer delete(buffer)
	tail: [dynamic]string
	defer {
		for line in tail {
			delete(line)
		}
		delete(tail)
	}
	chunk: [4096]u8
	final_state: os2.Process_State
	for {
		if export.control_cancelled(control) {
			child.kill(&proc_child)
			_, _ = child.wait(&proc_child)
			return false, fmt.aprintf("proxy generation cancelled")
		}
		has_stderr := false
		if proc_child.stderr != nil {
			peeked, peek_err := os2.pipe_has_data(proc_child.stderr)
			has_stderr = peek_err == nil && peeked
		}
		if has_stderr {
			count, _ := os2.read(proc_child.stderr, chunk[:])
			if count > 0 {
				append(&buffer, ..chunk[:count])
				for {
					line, has_line := take_stderr_line(&buffer)
					if !has_line {
						break
					}
					if frame, frame_ok := policy.progress_frame(line); frame_ok && duration_s <= 0 && frame % 30 == 0 && frame > 0 {
						export.control_set_progress(control, 0)
					}
					if us, us_ok := policy.progress_out_us(line); us_ok && duration_s > 0 {
						export.control_set_progress(control, clamp(f64(us) / (duration_s * 1e6), 0, 1))
					}
					if !is_ffmpeg_progress_line(line) {
						trimmed := strings.trim_space(line)
						if trimmed != "" {
							push_stderr_tail(&tail, trimmed)
						}
					}
					delete(line)
				}
				if len(buffer) > 64 * 1024 {
					resize(&buffer, 0)
				}
				continue
			}
		}
		state, wait_err := child.wait(&proc_child, 0)
		if wait_err == nil && state.exited {
			final_state = state
			if proc_child.stderr != nil {
				for {
					peeked, peek_err := os2.pipe_has_data(proc_child.stderr)
					if peek_err != nil || !peeked {
						break
					}
					count, _ := os2.read(proc_child.stderr, chunk[:])
					if count <= 0 {
						break
					}
					append(&buffer, ..chunk[:count])
				}
				for {
					line, has_line := take_stderr_line(&buffer)
					if !has_line {
						break
					}
					if !is_ffmpeg_progress_line(line) {
						trimmed := strings.trim_space(line)
						if trimmed != "" {
							push_stderr_tail(&tail, trimmed)
						}
					}
					delete(line)
				}
			}
			break
		}
		if !has_stderr {
			time.sleep(5 * time.Millisecond)
		}
	}

	if !final_state.exited || final_state.exit_code != 0 {
		tail_text := join_stderr_tail(tail)
		if tail_text != "" {
			defer delete(tail_text)
			return false, fmt.aprintf("ffmpeg (%s) proxy generation failed with code %d: %s", tool, final_state.exit_code, tail_text)
		}
		return false, fmt.aprintf("ffmpeg (%s) proxy generation failed with code %d", tool, final_state.exit_code)
	}

	final_ok, final_err := finalize_proxy(staging_path, proxy_path, control)
	if !final_ok {
		return false, final_err
	}
	completed = true
	return true, ""
}
