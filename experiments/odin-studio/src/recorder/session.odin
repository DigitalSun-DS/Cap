package recorder

import "core:fmt"
import "core:os"
import "core:os/os2"
import "core:path/filepath"
import "core:sync"
import "core:thread"
import "core:time"

import "base:runtime"

Session :: struct {
	active:     bool,
	enc:        Encoder,
	mic:        Mic,
	capture:    Capture,
	worker:     ^thread.Thread,
	stop:       b32,
	fps:        int,
	frames:     int,
	started:    time.Time,
	final_path: string,
	video_path: string,
	audio_path: string,
	note:       string,
}

session: Session

recordings_dir :: proc() -> string {
	videos, err := os2.user_videos_dir(context.allocator)
	if err != nil {
		return ".build"
	}
	dir, join_err := filepath.join([]string{videos, "Cap Odin"})
	if join_err != nil {
		return ".build"
	}
	_ = os.make_directory(dir)
	return dir
}

capture_worker :: proc(_: ^thread.Thread) {
	context = runtime.default_context()

	interval := time.Second / time.Duration(max(session.fps, 1))
	last := time.now()
	for !sync.atomic_load(&session.stop) {
		_ = capture_poll(&session.capture, 5)

		if time.since(last) >= interval {
			frame := capture_buffer(&session.capture)
			if len(frame) == 0 {
				time.sleep(1 * time.Millisecond)
				continue
			}
			if !encoder_write(&session.enc, frame) {
				sync.atomic_store(&session.stop, true)
				break
			}
			session.frames += 1
			last = time.time_add(last, interval)
			if time.since(last) >= interval {
				last = time.now()
			}
		} else {
			time.sleep(1 * time.Millisecond)
		}
	}
}

timestamped_name :: proc(prefix: string, ext: string) -> string {
	t := time.now()
	hour, minute, second := time.clock(t)
	return fmt.aprintf(
		"%s-%04d%02d%02d-%02d%02d%02d%s",
		prefix,
		time.year(t),
		int(time.month(t)),
		time.day(t),
		hour,
		minute,
		second,
		ext,
	)
}

session_start :: proc(fps: int) -> (path: string, err: string) {
	if session.active {
		return "", "already recording"
	}
	session.fps = clamp(fps, 1, 120)
	session.frames = 0
	session.note = ""

	if err = capture_open(&session.capture); err != "" {
		return "", err
	}

	dir := recordings_dir()
	video_path := filepath.join([]string{dir, timestamped_name(".recording", ".part.mp4")}) or_else ""
	final_path := filepath.join([]string{dir, timestamped_name("capture", ".mp4")}) or_else ""
	audio_path := filepath.join([]string{dir, timestamped_name(".recording", ".part.wav")}) or_else ""
	if video_path == "" || final_path == "" || audio_path == "" {
		capture_close(&session.capture)
		return "", "could not build the output path"
	}

	enc, enc_err := encoder_start(
		video_path,
		session.capture.width,
		session.capture.height,
		session.fps,
	)
	if enc_err != "" {
		capture_close(&session.capture)
		return "", enc_err
	}

	if mic_err := mic_start(&session.mic); mic_err != "" {
		session.note = mic_err
	}

	session.enc = enc
	session.final_path = final_path
	session.video_path = video_path
	session.audio_path = audio_path
	session.started = time.now()
	session.frames = 0
	sync.atomic_store(&session.stop, false)
	session.worker = thread.create(capture_worker)
	thread.start(session.worker)
	session.active = true
	return final_path, ""
}

session_stop :: proc() -> (path: string, err: string) {
	if !session.active {
		return "", "not recording"
	}

	sync.atomic_store(&session.stop, true)
	if session.worker != nil {
		thread.join(session.worker)
		thread.destroy(session.worker)
		session.worker = nil
	}
	capture_close(&session.capture)

	encoded, enc_err := encoder_finish(&session.enc)
	if !encoded {
		mic_free(&session.mic)
		_ = os.remove(session.video_path)
		session.active = false
		return "", enc_err
	}
	if session.frames == 0 {
		mic_free(&session.mic)
		_ = os.remove(session.video_path)
		session.active = false
		return "", "no frames were captured"
	}

	mic_stop(&session.mic)
	samples := mic_samples(&session.mic)
	has_audio := len(samples) > 1
	if has_audio {
		if wav_err := write_wav(session.audio_path, samples); wav_err != nil {
			session.note = fmt.tprintf("audio: %v", wav_err)
			has_audio = false
		}
	}
	mic_free(&session.mic)

	final := session.final_path
	if has_audio {
		ok, mux_err := mux_audio(session.video_path, session.audio_path, final)
		_ = os.remove(session.audio_path)
		_ = os.remove(session.video_path)
		if !ok {
			session.active = false
			return "", mux_err
		}
	} else {
		_ = os.remove(session.audio_path)
		if rename_err := os.rename(session.video_path, final); rename_err != nil {
			session.active = false
			return "", fmt.tprintf("rename: %v", rename_err)
		}
	}

	session.active = false
	return final, ""
}

session_active :: proc() -> bool {
	return session.active
}

session_seconds :: proc() -> int {
	if !session.active {
		return 0
	}
	return int(time.duration_seconds(time.since(session.started)))
}

session_frames :: proc() -> int {
	return session.frames
}

session_note :: proc() -> string {
	return session.note
}
