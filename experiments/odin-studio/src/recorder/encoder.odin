package recorder

import "core:fmt"
import "core:os"
import "core:os/os2"
import "core:path/filepath"

import win32 "core:sys/windows"

Encoder :: struct {
	process:   os2.Process,
	stdin:     ^os2.File,
	log:       ^os2.File,
	path:      string,
	width:     int,
	height:    int,
	fps:       int,
	frames:    int,
	size_arg:  string,
	fps_arg:   string,
	log_path:  string,
	started:   bool,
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

encoder_start :: proc(path: string, width, height, fps: int) -> (enc: Encoder, err: string) {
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

	size_arg := fmt.aprintf("%dx%d", width, height)
	fps_arg := fmt.aprintf("%d", fps)
	args := []string{
		ffmpeg_path(),
		"-hide_banner",
		"-loglevel", "warning",
		"-f", "rawvideo",
		"-pix_fmt", "bgra",
		"-s", size_arg,
		"-r", fps_arg,
		"-i", "-",
		"-an",
		"-c:v", "libx264",
		"-preset", "ultrafast",
		"-pix_fmt", "yuv420p",
		"-movflags", "+faststart",
		"-y", path,
	}
	process, start_err := os2.process_start({
		command = args,
		stdin   = stdin_r,
		stderr  = log_file,
	})
	os2.close(stdin_r)

	if start_err != nil {
		os2.close(stdin_w)
		os2.close(log_file)
		delete(size_arg)
		delete(fps_arg)
		err_text := fmt.tprintf("ffmpeg start: %v", start_err)
		delete(log_path)
		return {}, err_text
	}

	return Encoder {
		process = process,
		stdin = stdin_w,
		log = log_file,
		path = path,
		width = width,
		height = height,
		fps = fps,
		size_arg = size_arg,
		fps_arg = fps_arg,
		log_path = log_path,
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
	delete(enc.size_arg)
	delete(enc.fps_arg)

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
	delete(enc.size_arg)
	delete(enc.fps_arg)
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
		"-shortest",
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
