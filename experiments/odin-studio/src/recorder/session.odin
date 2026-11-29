package recorder

import "core:fmt"
import "core:os"
import "core:os/os2"
import "core:path/filepath"
import "core:sync"
import "core:thread"
import "core:time"

import "base:runtime"

import "audio_align"
import "pacing"

Start_Options :: struct {
	fps:              int,
	source:           Source,
	mic:              bool,
	system_audio:     bool,
	max_height:       int,
	encoder:          Encoder_Kind,
	mic_device:       string,
	system_device:    string,
	encoder_stall_ms: int,
}

Session_Stats :: struct {
	captured_frames: int,
	encoded_frames:  int,
	queue_drops:     u64,
	mic_start_ms:    f64,
	system_start_ms: f64,
}

Session :: struct {
	active:          bool,
	options:         Start_Options,
	enc:             Encoder,
	mic:             Mic,
	system_audio:    System_Audio,
	capture:         Capture,
	queue:           Frame_Queue,
	worker:          ^thread.Thread,
	enc_worker:      ^thread.Thread,
	stop:            b32,
	ready:           i32,
	go:              b32,
	encoder_failed:  b32,
	capture_error:   [512]u8,
	encoder_name:    string,
	output_width:    int,
	output_height:   int,
	captured_frames: int,
	encoded_frames:  int,
	queue_drops:     u64,
	device_tick:     time.Tick,
	start_tick:      time.Tick,
	started:         time.Time,
	final_path:      string,
	video_path:      string,
	audio_path:      string,
	note:            string,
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

encoder_worker :: proc(_: ^thread.Thread) {
	context = runtime.default_context()
	q := &session.queue

	if stall := session.options.encoder_stall_ms; stall > 0 {
		// Test hook: one sleep before the first write, then normal pacing.
		time.sleep(time.Duration(stall) * time.Millisecond)
	}

	last_slot := -1
	frame_slot := -1
	frame_index: u64
	have_frame := false

	for !sync.atomic_load(&session.encoder_failed) {
		if !have_frame {
			if entry, ok := frame_queue_take(q); ok {
				frame_slot = entry.slot
				frame_index = entry.index
				have_frame = true
			}
		}

		if !have_frame && last_slot < 0 {
			if frame_queue_finished(q) {
				break
			}
			time.sleep(1 * time.Millisecond)
			continue
		}

		target := pacing.frames_for_span(time.tick_since(session.start_tick), session.options.fps)
		index, claimed := frame_queue_claim(q, target)
		if !claimed {
			if frame_queue_finished(q) {
				break
			}
			time.sleep(1 * time.Millisecond)
			continue
		}

		use_frame := have_frame && (frame_index <= u64(index) || last_slot < 0)
		source := use_frame ? frame_slot : last_slot
		if source < 0 {
			continue
		}
		if !encoder_write(&session.enc, q.buffers[source]) {
			sync.atomic_store(&session.encoder_failed, true)
			break
		}
		_ = sync.atomic_add(&session.encoded_frames, 1)
		if use_frame {
			if last_slot >= 0 {
				frame_queue_release(q, last_slot)
			}
			last_slot = frame_slot
			have_frame = false
		}
	}

	if have_frame {
		frame_queue_release(q, frame_slot)
	}
	if last_slot >= 0 {
		frame_queue_release(q, last_slot)
	}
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
	interval_ns := time.duration_nanoseconds(interval)
	base := time.tick_now()
	last_ns: i64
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

		if sync.atomic_load(&session.encoder_failed) {
			message := "the encoder stopped accepting frames"
			n := min(len(message), len(session.capture_error) - 1)
			copy(session.capture_error[:n], message)
			session.capture_error[n] = 0
			sync.atomic_store(&session.stop, true)
			break
		}

		due, next_last_ns := pacing.tick_due(
			time.duration_nanoseconds(time.tick_since(base)),
			last_ns,
			interval_ns,
		)
		if due {
			frame := capture_buffer(&session.capture)
			if len(frame) == 0 {
				time.sleep(1 * time.Millisecond)
				continue
			}
			dropped, queued := frame_queue_push(&session.queue, frame)
			if dropped {
				_ = sync.atomic_add(&session.queue_drops, 1)
			}
			if queued {
				_ = sync.atomic_add(&session.captured_frames, 1)
			}
			last_ns = next_last_ns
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

stop_encoder_worker :: proc() {
	if session.enc_worker != nil {
		thread.join(session.enc_worker)
		thread.destroy(session.enc_worker)
		session.enc_worker = nil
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
	session.note = ""
	session.encoder_name = ""
	session.output_width = 0
	session.output_height = 0
	session.captured_frames = 0
	session.encoded_frames = 0
	session.queue_drops = 0
	session.mic.first_offset_ns = 0
	session.mic.origin = {}
	session.system_audio.first_offset_ns = 0
	session.system_audio.origin = {}
	sync.atomic_store(&session.ready, i32(0))
	sync.atomic_store(&session.go, false)
	sync.atomic_store(&session.stop, false)
	sync.atomic_store(&session.encoder_failed, false)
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

	session.enc = enc
	session.encoder_name = encoder_kind_name(enc.kind)
	session.output_width = out_w
	session.output_height = out_h
	session.final_path = final_path
	session.video_path = video_path
	session.audio_path = audio_path
	frame_queue_init(&session.queue, src_w * src_h * 4)

	session.device_tick = time.tick_now()
	if opts.mic {
		if mic_err := mic_start(&session.mic, opts.mic_device, session.device_tick); mic_err != "" {
			session.note = mic_err
		}
	}
	if opts.system_audio {
		if system_err := system_audio_start(
			&session.system_audio,
			opts.system_device,
			session.device_tick,
		); system_err != "" {
			session.note = system_err
		}
	}

	session.start_tick = time.tick_now()
	session.started = time.now()
	session.enc_worker = thread.create(encoder_worker)
	if session.enc_worker == nil {
		stop_worker()
		mic_free(&session.mic)
		system_audio_free(&session.system_audio)
		frame_queue_destroy(&session.queue)
		encoder_abort(&session.enc)
		return "", "could not start the encoder worker"
	}
	thread.start(session.enc_worker)
	session.active = true
	sync.atomic_store(&session.go, true)
	return final_path, ""
}

session_stop :: proc() -> (path: string, err: string) {
	if !session.active {
		return "", "not recording"
	}

	stop_tick := time.tick_now()
	final_frames := pacing.frames_for_span(
		time.tick_diff(session.start_tick, stop_tick),
		session.options.fps,
	)
	_ = frame_queue_finish(&session.queue, final_frames)
	stop_worker()
	system_audio_stop(&session.system_audio)
	mic_stop(&session.mic)
	stop_encoder_worker()

	frame_queue_destroy(&session.queue)
	enc_frames := sync.atomic_load(&session.encoded_frames)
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

	pre_roll_ns := time.duration_nanoseconds(time.tick_diff(session.device_tick, session.start_tick))
	mic_lead := audio_align.audio_lead_frames(
		sync.atomic_load(&session.mic.first_offset_ns),
		pre_roll_ns,
	)
	system_lead := audio_align.audio_lead_frames(
		sync.atomic_load(&session.system_audio.first_offset_ns),
		pre_roll_ns,
	)

	mic_data := mic_samples(&session.mic)
	system_data := system_audio_samples(&session.system_audio)
	mic_full := len(mic_data) >= AUDIO_MAX_SAMPLES
	system_full := len(system_data) >= SYSTEM_AUDIO_MAX_SAMPLES

	mic_aligned := mic_data
	system_aligned := system_data
	mic_allocated := false
	system_allocated := false
	if len(mic_data) > 0 {
		mic_aligned, mic_allocated = audio_align.audio_align(mic_data, mic_lead, AUDIO_CHANNELS)
	}
	if len(system_data) > 0 {
		system_aligned, system_allocated = audio_align.audio_align(
			system_data,
			system_lead,
			SYSTEM_AUDIO_CHANNELS,
		)
	}

	samples := mic_aligned
	channels: u16 = AUDIO_CHANNELS
	mixed: []i16
	if len(system_aligned) > 1 {
		mixed = audio_align.mix_mic_system(
			mic_aligned,
			system_aligned,
			max(mic_lead, 0),
			max(system_lead, 0),
		)
		samples = mixed
		channels = SYSTEM_AUDIO_CHANNELS
	}
	output_frames := u64(enc_frames) * AUDIO_SAMPLE_RATE / u64(max(session.options.fps, 1))
	max_samples := int(output_frames) * int(channels)
	if max_samples > 0 && len(samples) > max_samples {
		samples = samples[:max_samples]
	}
	has_audio := len(samples) > 1
	if mic_full {
		session.note = "microphone stopped at the 10-minute buffer limit"
	}
	if system_full {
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
	if mic_allocated {
		delete(mic_aligned)
	}
	if system_allocated {
		delete(system_aligned)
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
	return sync.atomic_load(&session.encoded_frames)
}

session_stats :: proc() -> Session_Stats {
	pre_roll := time.tick_diff(session.device_tick, session.start_tick)
	return {
		captured_frames = sync.atomic_load(&session.captured_frames),
		encoded_frames  = sync.atomic_load(&session.encoded_frames),
		queue_drops     = sync.atomic_load(&session.queue_drops),
		mic_start_ms    = audio_align.audio_start_ms(
			sync.atomic_load(&session.mic.first_offset_ns),
			time.duration_nanoseconds(pre_roll),
		),
		system_start_ms = audio_align.audio_start_ms(
			sync.atomic_load(&session.system_audio.first_offset_ns),
			time.duration_nanoseconds(pre_roll),
		),
	}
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
