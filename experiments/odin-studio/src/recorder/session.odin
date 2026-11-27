package recorder

import "core:fmt"
import "core:os"
import "core:os/os2"
import "core:path/filepath"
import "core:sync"
import "core:thread"
import "core:time"

import "base:runtime"

Start_Options :: struct {
	fps:           int,
	source:        Source,
	mic:           bool,
	system_audio:  bool,
	max_height:    int,
	encoder:       Encoder_Kind,
	mic_device:    string,
	system_device: string,
}

Session :: struct {
	active:        bool,
	options:       Start_Options,
	enc:           Encoder,
	mic:           Mic,
	system_audio:  System_Audio,
	capture:       Capture,
	worker:        ^thread.Thread,
	stop:          b32,
	ready:         i32,
	go:            b32,
	capture_error: [512]u8,
	encoder_name:  string,
	output_width:  int,
	output_height: int,
	frames:        int,
	started:       time.Time,
	final_path:    string,
	video_path:    string,
	audio_path:    string,
	note:          string,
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

	if err := capture_open(&session.capture, session.options.source); err != "" {
		copy(session.capture_error[:], err)
		if len(err) < len(session.capture_error) {
			session.capture_error[len(err)] = 0
		}
		sync.atomic_store(&session.ready, i32(2))
		return
	}
	sync.atomic_store(&session.ready, i32(1))

	for !sync.atomic_load(&session.go) && !sync.atomic_load(&session.stop) {
		time.sleep(1 * time.Millisecond)
	}
	if !sync.atomic_load(&session.go) {
		capture_close(&session.capture)
		return
	}

	interval := time.Second / time.Duration(max(session.options.fps, 1))
	last := time.now()
	for !sync.atomic_load(&session.stop) {
		_ = capture_poll(&session.capture, 5)

		if capture_lost(&session.capture) {
			message := capture_error(&session.capture)
			if message == "" {
				message = "capture stopped"
			}
			n := min(len(message), len(session.capture_error) - 1)
			copy(session.capture_error[:n], message)
			session.capture_error[n] = 0
			sync.atomic_store(&session.stop, true)
			break
		}

		if time.since(last) >= interval {
			frame := capture_buffer(&session.capture)
			if len(frame) == 0 {
				time.sleep(1 * time.Millisecond)
				continue
			}
			if !encoder_write(&session.enc, frame) {
				message := "the encoder stopped accepting frames"
				n := min(len(message), len(session.capture_error) - 1)
				copy(session.capture_error[:n], message)
				session.capture_error[n] = 0
				sync.atomic_store(&session.stop, true)
				break
			}
			session.frames += 1
			last = time.time_add(last, interval)

			for _ in 0 ..< 3 {
				if time.since(last) < interval {
					break
				}
				if !encoder_write(&session.enc, frame) {
					sync.atomic_store(&session.stop, true)
					break
				}
				session.frames += 1
				last = time.time_add(last, interval)
			}
			if time.since(last) >= interval {
				last = time.now()
			}
		} else {
			time.sleep(1 * time.Millisecond)
		}
	}

	capture_close(&session.capture)
}

stop_worker :: proc() {
	sync.atomic_store(&session.stop, true)
	if session.worker != nil {
		thread.join(session.worker)
		thread.destroy(session.worker)
		session.worker = nil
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

session_output_size :: proc(src_w, src_h, max_height: int) -> (int, int) {
	if src_w < 2 || src_h < 2 {
		return 0, 0
	}
	if max_height <= 0 || src_h <= max_height {
		return src_w & ~int(1), src_h & ~int(1)
	}
	out_h := max_height & ~int(1)
	out_w := (src_w * out_h / src_h) & ~int(1)
	return max(out_w, 2), max(out_h, 2)
}

session_start :: proc(options: Start_Options) -> (path: string, err: string) {
	if session.active {
		return "", "already recording"
	}
	opts := options
	opts.fps = clamp(opts.fps, 1, 120)
	if opts.max_height < 0 {
		opts.max_height = 0
	}

	session.options = opts
	session.frames = 0
	session.note = ""
	session.encoder_name = ""
	session.output_width = 0
	session.output_height = 0
	sync.atomic_store(&session.ready, i32(0))
	sync.atomic_store(&session.go, false)
	sync.atomic_store(&session.stop, false)
	session.capture_error[0] = 0

	dir := recordings_dir()
	video_path := filepath.join([]string{dir, timestamped_name(".recording", ".part.mp4")}) or_else ""
	final_path := filepath.join([]string{dir, timestamped_name("capture", ".mp4")}) or_else ""
	audio_path := filepath.join([]string{dir, timestamped_name(".recording", ".part.wav")}) or_else ""
	if video_path == "" || final_path == "" || audio_path == "" {
		return "", "could not build the output path"
	}

	session.worker = thread.create(capture_worker)
	thread.start(session.worker)

	deadline := time.now()
	for sync.atomic_load(&session.ready) == 0 && time.since(deadline) < 5*time.Second {
		time.sleep(2 * time.Millisecond)
	}
	ready := sync.atomic_load(&session.ready)
	if ready == 0 {
		stop_worker()
		return "", "capture initialization timed out"
	}
	if ready == 2 {
		stop_worker()
		return "", string(cstring(&session.capture_error[0]))
	}

	src_w := session.capture.width
	src_h := session.capture.height
	out_w, out_h := session_output_size(src_w, src_h, opts.max_height)
	if out_w < 2 || out_h < 2 {
		stop_worker()
		return "", "the capture source has an invalid size"
	}

	enc, enc_err := encoder_start(
		video_path,
		src_w,
		src_h,
		out_w,
		out_h,
		opts.fps,
		opts.encoder,
	)
	if enc_err != "" {
		stop_worker()
		return "", enc_err
	}

	if opts.mic {
		if mic_err := mic_start(&session.mic, opts.mic_device); mic_err != "" {
			session.note = mic_err
		}
	}
	if opts.system_audio {
		if system_err := system_audio_start(&session.system_audio, opts.system_device); system_err != "" {
			session.note = system_err
		}
	}

	session.enc = enc
	session.encoder_name = encoder_kind_name(enc.kind)
	session.output_width = out_w
	session.output_height = out_h
	session.final_path = final_path
	session.video_path = video_path
	session.audio_path = audio_path
	session.started = time.now()
	session.frames = 0
	session.active = true
	sync.atomic_store(&session.go, true)
	return final_path, ""
}

session_stop :: proc() -> (path: string, err: string) {
	if !session.active {
		return "", "not recording"
	}

	stop_worker()
	system_audio_stop(&session.system_audio)
	mic_stop(&session.mic)

	enc_frames := session.frames
	encoded, enc_err := encoder_finish(&session.enc)
	if !encoded {
		mic_free(&session.mic)
		system_audio_free(&session.system_audio)
		_ = os.remove(session.video_path)
		session.active = false
		return "", enc_err
	}
	if enc_frames == 0 {
		mic_free(&session.mic)
		system_audio_free(&session.system_audio)
		_ = os.remove(session.video_path)
		session.active = false
		return "", "no frames were captured"
	}

	if session.capture_error[0] != 0 {
		message := string(cstring(&session.capture_error[0]))
		if message != "" {
			session.note = message
		}
	}

	mic_data := mic_samples(&session.mic)
	system_data := system_audio_samples(&session.system_audio)
	samples := mic_data
	channels: u16 = AUDIO_CHANNELS
	mixed: []i16
	if len(system_data) > 1 {
		mixed = mix_mic_system(mic_data, system_data)
		output_frames := u64(session.frames) * AUDIO_SAMPLE_RATE / u64(max(session.options.fps, 1))
		max_samples := int(output_frames) * SYSTEM_AUDIO_CHANNELS
		if max_samples > 0 && len(mixed) > max_samples {
			mixed = mixed[:max_samples]
		}
		samples = mixed
		channels = SYSTEM_AUDIO_CHANNELS
	}
	has_audio := len(samples) > 1
	if len(mic_data) >= AUDIO_MAX_SAMPLES {
		session.note = "microphone stopped at the 10-minute buffer limit"
	}
	if len(system_data) >= SYSTEM_AUDIO_MAX_SAMPLES {
		session.note = "system audio stopped at the 10-minute buffer limit"
	}
	if has_audio {
		if wav_err := write_wav(session.audio_path, samples, channels); wav_err != nil {
			session.note = fmt.tprintf("audio: %v", wav_err)
			has_audio = false
		}
	}
	if mixed != nil {
		delete(mixed)
	}
	mic_free(&session.mic)
	system_audio_free(&session.system_audio)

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

session_encoder_name :: proc() -> string {
	return session.encoder_name
}

session_size :: proc() -> (int, int) {
	return session.output_width, session.output_height
}
