package recorder

import "core:fmt"
import "core:os"
import "core:os/os2"
import "core:sync"
import "core:time"

import "../child"
import "../ffmpeg"

Encoder_Kind :: ffmpeg.Encoder_Kind
encoder_kind_name :: ffmpeg.encoder_kind_name

ENCODER_WAIT_TIMEOUT :: 30 * time.Second

CAPTURE_ENCODER_ERROR :: "no hardware H.264 encoder (NVENC, Quick Sync or AMF); software capture is not supported"

capture_encoder_available :: proc() -> bool {
	_, ok := ffmpeg.encoder_pick_capture()
	return ok
}

Encoder :: struct {
	process:    child.Child,
	stdin:      ^os2.File,
	stdin_lock: sync.Mutex,
	path:       string,
	in_w:       int,
	in_h:       int,
	out_w:      int,
	out_h:      int,
	fps:        int,
	frames:     int,
	size_arg:   string,
	fps_arg:    string,
	scale_arg:  string,
	gop_arg:    string,
	log_path:   string,
	kind:       Encoder_Kind,
	started:    bool,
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
		picked, ok := ffmpeg.encoder_pick_capture()
		if !ok {
			return {}, CAPTURE_ENCODER_ERROR
		}
		codec = picked
	} else if !ffmpeg.capture_encoder_kind(codec) {
		return {}, fmt.tprintf(
			"capture requires a hardware H.264 encoder (NVENC, Quick Sync or AMF); %s is not supported for capture",
			encoder_kind_name(codec),
		)
	}

	log_path := fmt.aprintf("%s.log", path)
	log_file, log_err := os2.open(log_path, {.Write, .Create, .Trunc, .Inheritable})
	if log_err != nil {
		err_text := fmt.tprintf("ffmpeg log %s: %v", log_path, log_err)
		delete(log_path)
		return {}, err_text
	}

	size_arg := fmt.aprintf("%dx%d", in_w, in_h)
	fps_arg := fmt.aprintf("%d", fps)
	gop_arg := fmt.aprintf("%d", max(1, fps / 2))
	scale_arg := ""
	if out_w != in_w || out_h != in_h {
		scale_arg = fmt.aprintf("scale=%d:%d:flags=fast_bilinear,setsar=1", out_w, out_h)
	} else {
		scale_arg = fmt.aprintf("setsar=1")
	}

	args: [dynamic]string
	append(
		&args,
		ffmpeg.ffmpeg_path(),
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

	append(&args, "-g", gop_arg, "-pix_fmt", "yuv420p")
	ffmpeg.append_fragmented_flags(&args)
	append(&args, "-y", path)

	spawned, stdin, started, start_err := child.spawn_stdin(args[:], log_file)
	delete(args)
	os2.close(log_file)

	if !started {
		delete(size_arg)
		delete(fps_arg)
		delete(gop_arg)
		delete(scale_arg)
		err_text := fmt.tprintf("ffmpeg start: %s", start_err)
		delete(start_err)
		_ = os.remove(log_path)
		delete(log_path)
		return {}, err_text
	}

	return Encoder {
		process = spawned,
		stdin = stdin,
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
	sync.lock(&enc.stdin_lock)
	defer sync.unlock(&enc.stdin_lock)
	if enc.stdin == nil {
		return false
	}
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
	encoder_close_stdin(enc)
	state, wait_err := child.wait(&enc.process, ENCODER_WAIT_TIMEOUT)
	timed_out := false
	if general, is_general := wait_err.(os2.General_Error); is_general && general == .Timeout {
		timed_out = true
	}
	if wait_err != nil {
		child.kill(&enc.process)
		_, _ = child.wait(&enc.process, ENCODER_WAIT_TIMEOUT)
	}
	child.close(&enc.process)
	enc.started = false
	encoder_release_args(enc)

	err_text := ""
	if timed_out {
		err_text = fmt.tprintf(
			"ffmpeg did not exit within %v and was killed (see %s)",
			ENCODER_WAIT_TIMEOUT,
			enc.log_path,
		)
	} else if wait_err != nil {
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

// Kill before taking stdin_lock: a write blocked in the pipe returns, releases
// the lock, and the handle is then closed without a concurrent writer.
encoder_abort :: proc(enc: ^Encoder) {
	if !enc.started {
		return
	}
	child.kill(&enc.process)
	encoder_close_stdin(enc)
	_, _ = child.wait(&enc.process, ENCODER_WAIT_TIMEOUT)
	child.close(&enc.process)
	enc.started = false
	encoder_release_args(enc)
	_ = os.remove(enc.log_path)
	delete(enc.log_path)
	enc.log_path = ""
}

encoder_close_stdin :: proc(enc: ^Encoder) {
	sync.lock(&enc.stdin_lock)
	defer sync.unlock(&enc.stdin_lock)
	if enc.stdin != nil {
		_ = os2.close(enc.stdin)
		enc.stdin = nil
	}
}

run_ffmpeg_finalize :: proc(args: []string, label: string) -> (ok: bool, err: string) {
	captured, run_err := child.run_capture_deadline(args, 2 * time.Minute)
	delete(captured.stdout)
	delete(captured.stderr)
	if run_err != "" {
		text := fmt.tprintf("ffmpeg %s: %s", label, run_err)
		delete(run_err)
		return false, text
	}
	if !captured.state.exited || captured.state.exit_code != 0 {
		return false, fmt.tprintf("ffmpeg %s exited with %d", label, captured.state.exit_code)
	}
	return true, ""
}

mux_audio :: proc(video: string, audio: string, output: string) -> (ok: bool, err: string) {
	args: [dynamic]string
	defer delete(args)
	append(
		&args,
		ffmpeg.ffmpeg_path(),
		"-hide_banner",
		"-loglevel", "warning",
		"-i", video,
		"-i", audio,
		"-map", "0:v:0",
		"-map", "1:a:0",
		"-c:v", "copy",
		"-c:a", "aac",
		"-b:a", "160k",
	)
	ffmpeg.append_faststart_flags(&args)
	append(&args, "-y", output)
	return run_ffmpeg_finalize(args[:], "mux")
}

remux_video :: proc(video: string, output: string) -> (ok: bool, err: string) {
	args: [dynamic]string
	defer delete(args)
	append(
		&args,
		ffmpeg.ffmpeg_path(),
		"-hide_banner",
		"-loglevel", "warning",
		"-i", video,
		"-map", "0:v:0",
		"-c:v", "copy",
	)
	ffmpeg.append_faststart_flags(&args)
	append(&args, "-y", output)
	return run_ffmpeg_finalize(args[:], "remux")
}
