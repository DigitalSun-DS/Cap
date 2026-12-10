package proxy_gpu

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"

import d3d11 "vendor:directx/d3d11"

import "../child"
import "../export"
import "../mf"
import "policy"

Quality_Result :: struct {
	source_total: int,
	source_keys:  int,
	proxy_total:  int,
	proxy_keys:   int,
	psnr:         f64,
	progress:     f64,
	staging_gone: bool,
	seek_ok:      bool,
}

Quality_Failure :: enum u8 {
	None,
	Unavailable,
	Failed,
}

run_quality_check :: proc(dir: string, encoder: policy.Proxy_Encoder) -> (result: Quality_Result, failure: Quality_Failure, err: string) {
	if dir == "" {
		return {}, .Failed, fmt.aprintf("proxy quality check needs a working directory")
	}
	resolved_ffmpeg := ffmpeg_tool_owned()
	defer delete(resolved_ffmpeg)
	switch tool_check(resolved_ffmpeg) {
	case .Missing_Bare_Name:
		return {}, .Failed, fmt.aprintf("ffmpeg (%s) is not on PATH", resolved_ffmpeg)
	case .Missing_Path_Like:
		return {}, .Unavailable, fmt.aprintf("ffmpeg (%s) cannot be resolved", resolved_ffmpeg)
	case .Resolved:
	}
	resolved_ffprobe := ffprobe_tool_owned()
	defer delete(resolved_ffprobe)
	switch tool_check(resolved_ffprobe) {
	case .Missing_Bare_Name:
		return {}, .Failed, fmt.aprintf("ffprobe (%s) is not on PATH", resolved_ffprobe)
	case .Missing_Path_Like:
		return {}, .Unavailable, fmt.aprintf("ffprobe (%s) cannot be resolved", resolved_ffprobe)
	case .Resolved:
	}
	if encoder == .MF {
		if hardware_failure, hardware_err := hardware_h264_available(); hardware_failure != .None {
			return {}, hardware_failure, hardware_err
		}
	} else {
		if x264_failure, x264_err := x264_available(resolved_ffmpeg); x264_failure != .None {
			return {}, x264_failure, x264_err
		}
	}

	source := filepath.join([]string{dir, "source-640x360.mp4"}) or_else "source-640x360.mp4"
	defer delete(source)
	proxy := filepath.join([]string{dir, "source-640x360.proxy.mp4"}) or_else "source-640x360.proxy.mp4"
	defer delete(proxy)
	staging := strings.concatenate({proxy, ".partial.mp4"})
	defer delete(staging)

	synth_ok: bool
	synth_err: string
	if encoder == .MF {
		synth_ok, synth_err = synthesize_long_gop(source)
	} else {
		synth_ok, synth_err = synthesize_long_gop_x264(source, resolved_ffmpeg)
	}
	if !synth_ok {
		return {}, .Failed, synth_err
	}
	if synth_err != "" {
		delete(synth_err)
	}

	source_total, source_keys, source_probe_err := probe_keyframes(source)
	result.source_total = source_total
	result.source_keys = source_keys
	if source_probe_err != "" {
		return result, .Failed, source_probe_err
	}

	control: export.Render_Control
	gen_ok, gen_err := generate(source, proxy, staging, 320, 180, 30, 1, 0, encoder, &control)
	result.progress = export.control_progress(&control)
	result.staging_gone = !os.exists(staging)
	if !gen_ok {
		return result, .Failed, gen_err
	}
	if gen_err != "" {
		delete(gen_err)
	}

	proxy_total, proxy_keys, proxy_probe_err := probe_keyframes(proxy)
	result.proxy_total = proxy_total
	result.proxy_keys = proxy_keys
	if proxy_probe_err != "" {
		return result, .Failed, proxy_probe_err
	}

	psnr, psnr_err := probe_psnr(proxy, source)
	result.psnr = psnr
	if psnr_err != "" {
		return result, .Failed, psnr_err
	}

	if encoder == .MF {
		result.seek_ok = seek_and_decode(proxy)
	} else {
		seek_ok, seek_err := seek_and_decode_ffmpeg(proxy, resolved_ffmpeg)
		result.seek_ok = seek_ok
		if seek_err != "" {
			return result, .Failed, seek_err
		}
	}
	return result, .None, ""
}

Tool_Check :: enum u8 {
	Resolved,
	Missing_Path_Like,
	Missing_Bare_Name,
}

tool_check :: proc(tool: string) -> Tool_Check {
	if strings.contains_any(tool, "/\\") {
		return os.exists(tool) ? .Resolved : .Missing_Path_Like
	}
	path := os.get_env("PATH")
	if path == "" {
		return .Missing_Bare_Name
	}
	defer delete(path)
	for &dir in strings.split(path, ";", context.temp_allocator) {
		dir = strings.trim(strings.trim_space(dir), "\"")
		if dir == "" {
			continue
		}
		for name in ([2]string{tool, strings.concatenate({tool, ".exe"}, context.temp_allocator)}) {
			candidate := filepath.join([]string{dir, name}) or_else ""
			found := candidate != "" && os.exists(candidate)
			if candidate != "" {
				delete(candidate)
			}
			if found {
				return .Resolved
			}
		}
	}
	return .Missing_Bare_Name
}

hardware_h264_available :: proc() -> (failure: Quality_Failure, err: string) {
	mf.set_context_class(.Export)
	init_ok, init_err := mf.thread_init()
	if !init_ok {
		err_str := fmt.aprintf("%s", init_err)
		delete(init_err)
		return .Unavailable, err_str
	}
	defer mf.thread_shutdown()

	luid, device_ok := mf.device_luid()
	if !device_ok {
		return .Unavailable, fmt.aprintf("the opened device has no DXGI adapter LUID")
	}
	hardware, hardware_err := hardware_h264_count(u32(luid.HighPart), luid.LowPart)
	if hardware_err != "" {
		return .Failed, hardware_err
	}
	if hardware == 0 {
		return .Unavailable, fmt.aprintf(
			"no hardware H.264 encoder on adapter (luid %d:%d)",
			luid.HighPart,
			luid.LowPart,
		)
	}
	return .None, ""
}

x264_available :: proc(tool: string) -> (failure: Quality_Failure, err: string) {
	args := []string {
		tool,
		"-v", "error",
		"-f", "lavfi",
		"-i", "nullsrc=s=64x64",
		"-frames:v", "1",
		"-c:v", "libx264",
		"-f", "null",
		"-",
	}
	captured, run_err := child.run_capture(args)
	defer delete(captured.stdout)
	defer delete(captured.stderr)
	if run_err != "" {
		tool_err := fmt.aprintf("ffmpeg (%s) libx264 probe could not run: %s", tool, run_err)
		delete(run_err)
		return .Failed, tool_err
	}
	if captured.state.exited && captured.state.exit_code == 0 {
		return .None, ""
	}
	if policy.libx264_missing(string(captured.stderr)) {
		return .Unavailable, fmt.aprintf("ffmpeg (%s) has no libx264 encoder", tool)
	}
	return .Failed, fmt.aprintf(
		"ffmpeg (%s) libx264 probe failed with code %d: %s",
		tool,
		captured.state.exit_code,
		string(captured.stderr),
	)
}

synthesize_long_gop_x264 :: proc(path, tool: string) -> (ok: bool, err: string) {
	crf_text := fmt.aprintf("%d", policy.PROXY_X264_CRF)
	defer delete(crf_text)
	args := []string {
		tool,
		"-y",
		"-v", "error",
		"-f", "lavfi",
		"-i", "testsrc2=size=640x360:rate=30",
		"-frames:v", "30",
		"-an",
		"-vf", "format=yuv420p",
		"-c:v", "libx264",
		"-preset", policy.PROXY_X264_PRESET,
		"-crf", crf_text,
		"-g", "30",
		"-pix_fmt", "yuv420p",
		path,
	}
	captured, run_err := child.run_capture(args)
	defer delete(captured.stdout)
	defer delete(captured.stderr)
	if run_err != "" {
		tool_err := fmt.aprintf("ffmpeg (%s) could not run: %s", tool, run_err)
		delete(run_err)
		return false, tool_err
	}
	if !captured.state.exited || captured.state.exit_code != 0 {
		return false, fmt.aprintf(
			"ffmpeg (%s) synthetic source failed with code %d: %s",
			tool,
			captured.state.exit_code,
			string(captured.stderr),
		)
	}
	return true, ""
}

synthesize_long_gop :: proc(path: string) -> (ok: bool, err: string) {
	mf.set_context_class(.Export)
	init_ok, init_err := mf.thread_init()
	if !init_ok {
		return false, init_err
	}
	defer mf.thread_shutdown()

	writer: mf.Writer
	writer_ok, writer_err := mf.writer_open(&writer, path, 640, 360, 30, 1, 4_000_000, false)
	if !writer_ok {
		return false, writer_err
	}
	defer mf.writer_close(&writer)

	texture, created := mf.create_output_texture(640, 360)
	if !created {
		return false, fmt.aprintf("could not create a source texture")
	}
	defer mf.destroy_output_texture(texture)

	target: mf.Nv12_Target
	target_ok, target_err := mf.nv12_target_init(&target, 640, 360, 640, 360, 30, 1)
	if !target_ok {
		return false, target_err
	}
	defer mf.nv12_target_destroy(&target)

	context_device := cast(^d3d11.IDeviceContext)mf.context_handle()
	pixels := make([]u8, 640 * 360 * 4)
	defer delete(pixels)
	frame_duration := mf.writer_frame_duration(30, 1)
	for frame in 0 ..< 30 {
		for index := 0; index < len(pixels); index += 4 {
			pixels[index + 0] = u8((frame * 7) % 256)
			pixels[index + 1] = u8(80 + frame * 3)
			pixels[index + 2] = u8((frame * 11) % 256)
			pixels[index + 3] = 255
		}
		context_device->UpdateSubresource(
			cast(^d3d11.IResource)texture,
			0,
			nil,
			rawptr(&pixels[0]),
			640 * 4,
			0,
		)
		nv12, converted := mf.nv12_target_convert(&target, texture, nil)
		if !converted {
			return false, fmt.aprintf("source RGB to NV12 conversion failed at frame %d", frame)
		}
		if !mf.writer_write_video(&writer, nv12, i64(frame) * frame_duration, frame_duration) {
			return false, fmt.aprintf("source encoder rejected frame %d", frame)
		}
	}
	if finalize_ok, finalize_err := mf.writer_finalize(&writer); !finalize_ok {
		return false, finalize_err
	}
	return true, ""
}

probe_keyframes :: proc(path: string) -> (total, keyframes: int, err: string) {
	tool := ffprobe_tool_owned()
	defer delete(tool)
	args := []string{
		tool,
		"-hide_banner",
		"-loglevel", "error",
		"-select_streams", "v:0",
		"-count_frames",
		"-show_entries", "frame=key_frame",
		"-of", "csv=p=0",
		path,
	}
	captured, run_err := child.run_capture(args)
	defer delete(captured.stdout)
	defer delete(captured.stderr)
	if run_err != "" {
		tool_err := fmt.aprintf("ffprobe (%s) could not run: %s", tool, run_err)
		delete(run_err)
		return 0, 0, tool_err
	}
	if !captured.state.exited || captured.state.exit_code != 0 {
		return 0, 0, fmt.aprintf(
			"ffprobe (%s) failed with code %d: %s",
			tool,
			captured.state.exit_code,
			string(captured.stderr),
		)
	}
	total, keyframes = policy.keyframe_counts(string(captured.stdout))
	return total, keyframes, ""
}

probe_psnr :: proc(proxy, source: string) -> (value: f64, err: string) {
	tool := ffmpeg_tool_owned()
	defer delete(tool)
	filter := "[0:v]scale=320:180:flags=bicubic,settb=1/30,setpts=N[p];[1:v]scale=320:180:flags=bicubic,settb=1/30,setpts=N[r];[p][r]psnr"
	args := []string{
		tool,
		"-hide_banner",
		"-loglevel", "info",
		"-i", proxy,
		"-i", source,
		"-an",
		"-filter_complex", filter,
		"-f", "null",
		"-",
	}
	captured, run_err := child.run_capture(args)
	defer delete(captured.stdout)
	defer delete(captured.stderr)
	if run_err != "" {
		tool_err := fmt.aprintf("ffmpeg (%s) could not run: %s", tool, run_err)
		delete(run_err)
		return 0, tool_err
	}
	if !captured.state.exited || captured.state.exit_code != 0 {
		return 0, fmt.aprintf(
			"ffmpeg (%s) psnr failed with code %d: %s",
			tool,
			captured.state.exit_code,
			string(captured.stderr),
		)
	}
	output := string(captured.stderr)
	parsed_value, token, status := policy.psnr_average(output)
	switch status {
	case .Ok:
		return parsed_value, ""
	case .Missing:
		return 0, fmt.aprintf("ffmpeg (%s) psnr output had no average: %s", tool, output)
	case .Malformed:
		return 0, fmt.aprintf("ffmpeg (%s) psnr average %q did not parse", tool, token)
	}
	return 0, ""
}

seek_and_decode_ffmpeg :: proc(path, tool: string) -> (ok: bool, err: string) {
	args := []string {
		tool,
		"-v", "error",
		"-ss", "0.5",
		"-i", path,
		"-frames:v", "1",
		"-f", "null",
		"-",
	}
	captured, run_err := child.run_capture(args)
	defer delete(captured.stdout)
	defer delete(captured.stderr)
	if run_err != "" {
		tool_err := fmt.aprintf("ffmpeg (%s) could not run: %s", tool, run_err)
		delete(run_err)
		return false, tool_err
	}
	if !captured.state.exited || captured.state.exit_code != 0 {
		return false, fmt.aprintf(
			"ffmpeg (%s) seek decode failed with code %d: %s",
			tool,
			captured.state.exit_code,
			string(captured.stderr),
		)
	}
	return true, ""
}

seek_and_decode :: proc(path: string) -> bool {
	mf.set_context_class(.Export)
	init_ok, _ := mf.thread_init()
	if !init_ok {
		return false
	}
	defer mf.thread_shutdown()

	reader: mf.Reader
	open_ok, _ := mf.open(&reader, path, 320)
	if !open_ok {
		return false
	}
	defer mf.close(&reader)
	info := mf.info(&reader)
	if info.Out_W != 320 || info.Out_H != 180 {
		return false
	}
	if !mf.seek(&reader, 0.5) {
		return false
	}
	_, _, _, frame_ok := mf.read_next_gpu(&reader)
	return frame_ok
}
