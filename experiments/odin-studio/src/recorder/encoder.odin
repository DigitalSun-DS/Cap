package recorder

import "core:fmt"
import "core:os"
import "core:os/os2"
import "core:path/filepath"
import "core:strings"

import win32 "core:sys/windows"

Encoder_Kind :: enum u8 {
	Auto,
	NVENC,
	QSV,
	AMF,
	MF,
	X264,
}

Encoder :: struct {
	process:   os2.Process,
	stdin:     ^os2.File,
	log:       ^os2.File,
	path:      string,
	in_w:      int,
	in_h:      int,
	out_w:     int,
	out_h:     int,
	fps:       int,
	frames:    int,
	size_arg:  string,
	fps_arg:   string,
	scale_arg: string,
	gop_arg:   string,
	log_path:  string,
	kind:      Encoder_Kind,
	started:   bool,
}

encoder_kind_name :: proc(kind: Encoder_Kind) -> string {
	switch kind {
	case .NVENC:
		return "NVENC"
	case .QSV:
		return "Quick Sync"
	case .AMF:
		return "AMF"
	case .MF:
		return "Media Foundation"
	case .X264:
		return "x264"
	case .Auto:
		return "auto"
	}
	return "unknown"
}

encoder_kind_from_name :: proc(name: string) -> Encoder_Kind {
	switch strings.to_lower(name) {
	case "nvenc", "h264_nvenc":
		return .NVENC
	case "qsv", "h264_qsv":
		return .QSV
	case "amf", "h264_amf":
		return .AMF
	case "mf", "h264_mf":
		return .MF
	case "x264", "libx264":
		return .X264
	}
	return .Auto
}

ffmpeg_path :: proc() -> string {
	if env := os.get_env("CAP_FFMPEG"); env != "" {
		return env
	}

	exe_dir := filepath.dir(os.args[0])
	candidates := [?]string{
		filepath.join([]string{exe_dir, "ffmpeg.exe"}) or_else "",
		filepath.join([]string{exe_dir, "..", "..", "..", "target", "ffmpeg", "bin", "ffmpeg.exe"}) or_else "",
	}
	for candidate in candidates {
		if candidate != "" && os.exists(candidate) {
			return candidate
		}
	}
	return "ffmpeg"
}

ffprobe_path :: proc() -> string {
	if env := os.get_env("CAP_FFPROBE"); env != "" {
		return env
	}

	exe_dir := filepath.dir(os.args[0])
	candidates := [?]string{
		filepath.join([]string{exe_dir, "ffprobe.exe"}) or_else "",
		filepath.join([]string{exe_dir, "..", "..", "..", "target", "ffmpeg", "bin", "ffprobe.exe"}) or_else "",
	}
	for candidate in candidates {
		if candidate != "" && os.exists(candidate) {
			return candidate
		}
	}
	return "ffprobe"
}

encoder_export_nvenc := []string{"-c:v", "h264_nvenc", "-preset", "p5", "-rc", "vbr", "-cq", "20", "-b:v", "0"}
encoder_export_qsv := []string{"-c:v", "h264_qsv", "-preset", "medium", "-global_quality", "20"}
encoder_export_amf := []string{"-c:v", "h264_amf", "-quality", "balanced", "-rc", "cqp", "-qp_i", "20", "-qp_p", "22"}
encoder_export_mf := []string{"-c:v", "h264_mf", "-rate_control", "quality", "-quality", "80"}
encoder_export_x264 := []string{"-c:v", "libx264", "-preset", "medium", "-crf", "18"}

encoder_export_args :: proc(kind: Encoder_Kind) -> []string {
	switch kind {
	case .NVENC:
		return encoder_export_nvenc
	case .QSV:
		return encoder_export_qsv
	case .AMF:
		return encoder_export_amf
	case .MF:
		return encoder_export_mf
	case .X264, .Auto:
		return encoder_export_x264
	}
	return encoder_export_x264
}

Encoder_Export_Args :: struct {
	values: [dynamic]string,
	owned:  [dynamic]string,
}

encoder_export_args_destroy :: proc(args: ^Encoder_Export_Args) {
	delete(args.values)
	for text in args.owned {
		delete(text)
	}
	delete(args.owned)
}

encoder_export_bitrate_args :: proc(kind: Encoder_Kind, bitrate: int) -> (out: Encoder_Export_Args) {
	target := max(bitrate, 100_000)
	max_rate := target * 3 / 2
	buffer := target * 2
	target_text := fmt.aprintf("%d", target)
	max_text := fmt.aprintf("%d", max_rate)
	buffer_text := fmt.aprintf("%d", buffer)
	append(&out.owned, target_text, max_text, buffer_text)
	switch kind {
	case .NVENC:
		append(
			&out.values,
			"-c:v", "h264_nvenc",
			"-preset", "p4",
			"-tune", "hq",
			"-rc", "vbr",
			"-spatial-aq", "1",
			"-temporal-aq", "1",
			"-b_ref_mode", "middle",
			"-b:v", target_text,
			"-maxrate", max_text,
			"-bufsize", buffer_text,
		)
	case .QSV:
		append(
			&out.values,
			"-c:v", "h264_qsv",
			"-preset", "medium",
			"-b:v", target_text,
			"-maxrate", max_text,
			"-bufsize", buffer_text,
		)
	case .AMF:
		append(
			&out.values,
			"-c:v", "h264_amf",
			"-quality", "quality",
			"-rc", "vbr_peak",
			"-b:v", target_text,
			"-maxrate", max_text,
			"-bufsize", buffer_text,
		)
	case .MF:
		append(&out.values, "-c:v", "h264_mf", "-rate_control", "quality", "-quality", "80")
	case .X264, .Auto:
		append(
			&out.values,
			"-c:v", "libx264",
			"-preset", "medium",
			"-b:v", target_text,
			"-maxrate", max_text,
			"-bufsize", buffer_text,
		)
	}
	return
}

encoder_codec_name :: proc(kind: Encoder_Kind) -> string {
	switch kind {
	case .NVENC:
		return "h264_nvenc"
	case .QSV:
		return "h264_qsv"
	case .AMF:
		return "h264_amf"
	case .MF:
		return "h264_mf"
	case .X264:
		return "libx264"
	case .Auto:
		return "libx264"
	}
	return "libx264"
}

encoder_probe :: proc(kind: Encoder_Kind) -> bool {
	if kind == .Auto {
		return false
	}
	args := []string{
		ffmpeg_path(),
		"-hide_banner",
		"-loglevel", "error",
		"-f", "lavfi",
		"-i", "nullsrc=s=256x144:r=30",
		"-frames:v", "2",
		"-c:v", encoder_codec_name(kind),
		"-f", "null",
		"-",
	}
	state, stdout, stderr, err := os2.process_exec({command = args}, context.allocator)
	delete(stdout)
	delete(stderr)
	return err == nil && state.exited && state.exit_code == 0
}

encoder_pick :: proc() -> Encoder_Kind {
	@(static) picked: Encoder_Kind
	@(static) known: bool
	if known {
		return picked
	}
	known = true

	if env := os.get_env("CAP_ENCODER"); env != "" {
		k := encoder_kind_from_name(env)
		if k != .Auto && encoder_probe(k) {
			picked = k
			return picked
		}
	}

	for candidate in ([]Encoder_Kind{.NVENC, .QSV, .AMF, .MF, .X264}) {
		if encoder_probe(candidate) {
			picked = candidate
			return picked
		}
	}
	picked = .X264
	return picked
}

encoder_start :: proc(
	path: string,
	in_w, in_h: int,
	out_w, out_h: int,
	fps: int,
	kind: Encoder_Kind = .Auto,
) -> (enc: Encoder, err: string) {
	if in_w < 2 || in_h < 2 || out_w < 2 || out_h < 2 {
		return {}, "invalid capture size"
	}
	codec := kind
	if codec == .Auto {
		codec = encoder_pick()
	}

	pipe_read, pipe_write: win32.HANDLE
	sa := win32.SECURITY_ATTRIBUTES {
		nLength        = size_of(win32.SECURITY_ATTRIBUTES),
		bInheritHandle = true,
	}
	if !win32.CreatePipe(&pipe_read, &pipe_write, &sa, 0) {
		return {}, "ffmpeg stdin pipe: CreatePipe failed"
	}
	if !win32.SetHandleInformation(pipe_write, win32.HANDLE_FLAG_INHERIT, 0) {
		win32.CloseHandle(pipe_read)
		win32.CloseHandle(pipe_write)
		return {}, "ffmpeg stdin pipe: could not unset inherit on the write end"
	}
	stdin_r := os2.new_file(uintptr(pipe_read), "")
	stdin_w := os2.new_file(uintptr(pipe_write), "")

	log_path := fmt.aprintf("%s.log", path)
	log_file, log_err := os2.open(log_path, {.Write, .Create, .Trunc, .Inheritable})
	if log_err != nil {
		os2.close(stdin_r)
		os2.close(stdin_w)
		err_text := fmt.tprintf("ffmpeg log %s: %v", log_path, log_err)
		delete(log_path)
		return {}, err_text
	}

	size_arg := fmt.aprintf("%dx%d", in_w, in_h)
	fps_arg := fmt.aprintf("%d", fps)
	gop_arg := fmt.aprintf("%d", max(fps, 1))
	scale_arg := ""
	if out_w != in_w || out_h != in_h {
		scale_arg = fmt.aprintf("scale=%d:%d:flags=fast_bilinear,setsar=1", out_w, out_h)
	} else {
		scale_arg = fmt.aprintf("setsar=1")
	}

	args: [dynamic]string
	append(
		&args,
		ffmpeg_path(),
		"-hide_banner",
		"-loglevel", "warning",
		"-f", "rawvideo",
		"-pix_fmt", "bgra",
		"-s", size_arg,
		"-r", fps_arg,
		"-i", "-",
		"-an",
	)
	if scale_arg != "" {
		append(&args, "-vf", scale_arg)
	}

	switch codec {
	case .NVENC:
		append(
			&args,
			"-c:v", "h264_nvenc",
			"-preset", "p1",
			"-tune", "ull",
			"-rc", "vbr",
			"-cq", "23",
			"-b:v", "0",
			"-rc-lookahead", "0",
		)
	case .QSV:
		append(
			&args,
			"-c:v", "h264_qsv",
			"-preset", "veryfast",
			"-global_quality", "23",
			"-look_ahead", "0",
		)
	case .AMF:
		append(
			&args,
			"-c:v", "h264_amf",
			"-quality", "balanced",
			"-rc", "cqp",
			"-qp_i", "22",
			"-qp_p", "24",
		)
	case .MF:
		append(&args, "-c:v", "h264_mf", "-rate_control", "quality", "-quality", "70")
	case .X264:
		append(&args, "-c:v", "libx264", "-preset", "ultrafast", "-crf", "20")
	case .Auto:
		append(&args, "-c:v", "libx264", "-preset", "ultrafast", "-crf", "20")
	}

	append(
		&args,
		"-g", gop_arg,
		"-pix_fmt", "yuv420p",
		"-movflags", "+faststart",
		"-y", path,
	)

	process, start_err := os2.process_start({
		command = args[:],
		stdin   = stdin_r,
		stderr  = log_file,
	})
	delete(args)
	os2.close(stdin_r)

	if start_err != nil {
		os2.close(stdin_w)
		os2.close(log_file)
		delete(size_arg)
		delete(fps_arg)
		delete(gop_arg)
		if scale_arg != "" {
			delete(scale_arg)
		}
		err_text := fmt.tprintf("ffmpeg start: %v", start_err)
		delete(log_path)
		return {}, err_text
	}

	return Encoder {
		process = process,
		stdin = stdin_w,
		log = log_file,
		path = path,
		in_w = in_w,
		in_h = in_h,
		out_w = out_w,
		out_h = out_h,
		fps = fps,
		size_arg = size_arg,
		fps_arg = fps_arg,
		scale_arg = scale_arg,
		gop_arg = gop_arg,
		log_path = log_path,
		kind = codec,
		started = true,
	}, ""
}

encoder_write :: proc(enc: ^Encoder, pixels: []u8) -> bool {
	written := 0
	for written < len(pixels) {
		n, err := os2.write(enc.stdin, pixels[written:])
		if err != nil || n <= 0 {
			return false
		}
		written += n
	}
	enc.frames += 1
	return true
}

encoder_release_args :: proc(enc: ^Encoder) {
	delete(enc.size_arg)
	delete(enc.fps_arg)
	delete(enc.gop_arg)
	if enc.scale_arg != "" {
		delete(enc.scale_arg)
	}
	enc.size_arg = ""
	enc.fps_arg = ""
	enc.scale_arg = ""
	enc.gop_arg = ""
}

encoder_finish :: proc(enc: ^Encoder) -> (ok: bool, err: string) {
	if !enc.started {
		return false, "encoder not started"
	}
	os2.close(enc.stdin)
	enc.stdin = nil
	os2.close(enc.log)
	enc.log = nil
	state, wait_err := os2.process_wait(enc.process)
	_ = os2.process_close(enc.process)
	enc.started = false
	encoder_release_args(enc)

	err_text := ""
	if wait_err != nil {
		err_text = fmt.tprintf("ffmpeg wait: %v", wait_err)
	} else if !state.exited || state.exit_code != 0 {
		err_text = fmt.tprintf("ffmpeg exited with %d (see %s)", state.exit_code, enc.log_path)
	} else {
		_ = os.remove(enc.log_path)
	}
	delete(enc.log_path)
	enc.log_path = ""

	if err_text != "" {
		return false, err_text
	}
	return true, ""
}

encoder_abort :: proc(enc: ^Encoder) {
	if !enc.started {
		return
	}
	os2.close(enc.stdin)
	enc.stdin = nil
	_ = os2.process_kill(enc.process)
	_, _ = os2.process_wait(enc.process)
	_ = os2.process_close(enc.process)
	os2.close(enc.log)
	enc.log = nil
	enc.started = false
	encoder_release_args(enc)
	delete(enc.log_path)
	enc.log_path = ""
}

mux_audio :: proc(video: string, audio: string, output: string) -> (ok: bool, err: string) {
	args := []string{
		ffmpeg_path(),
		"-hide_banner",
		"-loglevel", "warning",
		"-i", video,
		"-i", audio,
		"-map", "0:v:0",
		"-map", "1:a:0",
		"-c:v", "copy",
		"-c:a", "aac",
		"-b:a", "160k",
		"-movflags", "+faststart",
		"-y", output,
	}
	state, stdout, stderr, run_err := os2.process_exec({command = args}, context.allocator)
	delete(stdout)
	delete(stderr)
	if run_err != nil {
		return false, fmt.tprintf("ffmpeg mux: %v", run_err)
	}
	if !state.exited || state.exit_code != 0 {
		return false, fmt.tprintf("ffmpeg mux exited with %d", state.exit_code)
	}
	return true, ""
}
