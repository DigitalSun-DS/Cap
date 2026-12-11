package recorder

import "core:fmt"
import "core:os"
import "core:os/os2"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"

import "base:runtime"

import "loop"
import "session_engine"
import "wav"

import "../cursor"

ENCODER_STOP_TIMEOUT :: 5 * time.Second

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
}

Session :: struct {
	options:        Start_Options,
	engine:         session_engine.State,
	enc:            Encoder,
	mic:            Mic,
	system_audio:   System_Audio,
	mic_back:       []i16,
	system_back:    []i16,
	mic_back_done:  bool,
	system_back_done: bool,
	capture:        Capture,
	cursor:         cursor.Recorder,
	loop:           loop.Loop,
	worker:         ^thread.Thread,
	enc_worker:     ^thread.Thread,
	stop:           b32,
	capture_failed: b32,
	encoder_done:   b32,
	ready:          i32,
	go:             b32,
	capture_error:  [512]u8,
	port_error:     [256]u8,
	device_tick:    time.Tick,
	start_tick:     time.Tick,
	started:        time.Time,
	finalize_live:  b32,
	finalize_done:  b32,
	finalize_lock:  sync.Mutex,
	finalize_worker: ^thread.Thread,
	finalize_path:  string,
	finalize_err:   string,
}

session: Session

// Returns an owned string; the caller deletes it.
recordings_dir :: proc() -> string {
	videos, err := os2.user_videos_dir(context.allocator)
	if err != nil {
		return strings.clone(".build")
	}
	defer delete(videos)
	dir, join_err := filepath.join([]string{videos, "Cap Odin"})
	if join_err != nil {
		return strings.clone(".build")
	}
	_ = os.make_directory(dir)
	return dir
}

session_stamp :: proc() -> string {
	t := time.now()
	hour, minute, second := time.clock(t)
	millisecond := time.time_to_unix_nano(t) % 1_000_000_000 / 1_000_000
	return fmt.aprintf(
		"%04d%02d%02d-%02d%02d%02d-%03d",
		time.year(t),
		int(time.month(t)),
		time.day(t),
		hour,
		minute,
		second,
		millisecond,
	)
}

capture_loop_frame :: proc(data: rawptr) -> []u8 {
	capture := cast(^Capture)data
	if capture_poll(capture, 5) && session.start_tick._nsec != 0 {
		elapsed := time.duration_seconds(time.tick_since(session.start_tick))
		cursor_capture_sample(&session.cursor, capture, elapsed)
	}
	return capture_buffer(capture)
}

capture_loop_lost :: proc(data: rawptr) -> bool {
	return capture_lost(cast(^Capture)data)
}

capture_loop_error :: proc(data: rawptr) -> string {
	return capture_error(cast(^Capture)data)
}

encoder_loop_write :: proc(data: rawptr, frame: []u8) -> bool {
	return encoder_write(cast(^Encoder)data, frame)
}

encoder_worker :: proc(_: ^thread.Thread) {
	context = runtime.default_context()
	recording := &session.loop

	if stall := session.options.encoder_stall_ms; stall > 0 {
		// Test hook: one sleep before the first write, then normal pacing.
		time.sleep(time.Duration(stall) * time.Millisecond)
	}

	encoder_loop: for {
		if sync.atomic_load(&session.capture_failed) {
			break encoder_loop
		}
		elapsed := time.duration_nanoseconds(time.tick_since(session.start_tick))
		switch loop.encoder_step(recording, elapsed) {
		case .Finished, .Failed:
			break encoder_loop
		case .Wrote:
		case .Idle:
			time.sleep(1 * time.Millisecond)
		}
	}
	loop.finish_encoder(recording)
	sync.atomic_store(&session.encoder_done, true)
}

capture_worker :: proc(_: ^thread.Thread) {
	context = runtime.default_context()

	if err := capture_open(&session.capture, session.options.source); err != "" {
		n := min(len(err), len(session.capture_error) - 1)
		copy(session.capture_error[:n], err)
		session.capture_error[n] = 0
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

	base := time.tick_now()
	capture_loop: for !sync.atomic_load(&session.stop) {
		elapsed := time.duration_nanoseconds(time.tick_since(base))
		switch loop.capture_step(&session.loop, elapsed) {
		case .Failed:
			message := loop.error_text(&session.loop)
			n := min(len(message), len(session.capture_error) - 1)
			copy(session.capture_error[:n], message)
			session.capture_error[n] = 0
			sync.atomic_store(&session.capture_failed, true)
			sync.atomic_store(&session.stop, true)
			break capture_loop
		case .Idle:
			time.sleep(1 * time.Millisecond)
		case .Pushed, .Evicted:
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

stop_encoder_worker :: proc() -> (ok: bool, err: string) {
	if session.enc_worker == nil {
		return true, ""
	}
	sync.atomic_store(&session.stop, true)
	deadline := time.tick_add(time.tick_now(), ENCODER_STOP_TIMEOUT)
	for !sync.atomic_load(&session.encoder_done) {
		if time.tick_diff(deadline, time.tick_now()) <= 0 {
			break
		}
		time.sleep(1 * time.Millisecond)
	}
	stalled := !sync.atomic_load(&session.encoder_done)
	if stalled {
		encoder_abort(&session.enc)
	}
	thread.join(session.enc_worker)
	thread.destroy(session.enc_worker)
	session.enc_worker = nil
	if stalled {
		return false, "the encoder stalled while finishing"
	}
	return true, ""
}

port_error_text :: proc(s: ^Session, format: string, args: ..any) -> string {
	text := fmt.bprintf(s.port_error[:], format, ..args)
	return text
}

session_spawn_capture :: proc(data: rawptr) -> bool {
	s := cast(^Session)data
	s.worker = thread.create(capture_worker)
	if s.worker == nil {
		return false
	}
	thread.start(s.worker)
	return true
}

session_capture_ready :: proc(data: rawptr) -> session_engine.Ready {
	s := cast(^Session)data
	switch sync.atomic_load(&s.ready) {
	case 0:
		return .Waiting
	case 1:
		return .Ready
	}
	return .Failed
}

session_capture_error :: proc(data: rawptr) -> string {
	s := cast(^Session)data
	return string(cstring(&s.capture_error[0]))
}

session_capture_size :: proc(data: rawptr) -> session_engine.Size {
	s := cast(^Session)data
	return {w = s.capture.width, h = s.capture.height}
}

session_stop_capture_worker :: proc(data: rawptr) {
	stop_worker()
}

session_signal_go :: proc(data: rawptr, go: bool) {
	s := cast(^Session)data
	sync.atomic_store(&s.go, b32(go))
}

session_start_encoder :: proc(
	data: rawptr,
	video: string,
	src, out: session_engine.Size,
	fps: int,
) -> (
	name: string,
	err: string,
) {
	s := cast(^Session)data
	enc, start_err := encoder_start(
		video,
		src.w,
		src.h,
		out.w,
		out.h,
		fps,
		s.options.encoder,
	)
	if start_err != "" {
		return "", start_err
	}
	s.enc = enc
	return encoder_kind_name(enc.kind), ""
}

session_abort_encoder :: proc(data: rawptr) {
	s := cast(^Session)data
	encoder_abort(&s.enc)
}

session_finish_encoder :: proc(data: rawptr) -> (ok: bool, err: string) {
	s := cast(^Session)data
	return encoder_finish(&s.enc)
}

session_encoder_frames :: proc(data: rawptr) -> int {
	s := cast(^Session)data
	return sync.atomic_load(&s.loop.encoded)
}

session_init_loop :: proc(data: rawptr, frame_bytes: int, fps: int) {
	s := cast(^Session)data
	loop.init(
		&s.loop,
		frame_bytes,
		fps,
		{
			data = rawptr(&s.capture),
			frame = capture_loop_frame,
			lost = capture_loop_lost,
			error = capture_loop_error,
		},
		{data = rawptr(&s.enc), write = encoder_loop_write},
	)
}

session_finish_loop :: proc(data: rawptr, final_frames: int) {
	s := cast(^Session)data
	loop.finish(&s.loop, final_frames)
}

session_destroy_loop :: proc(data: rawptr) {
	s := cast(^Session)data
	loop.destroy(&s.loop)
}

session_free_backs :: proc(s: ^Session) {
	if s.mic_back != nil {
		delete(s.mic_back)
		s.mic_back = nil
	}
	if s.system_back != nil {
		delete(s.system_back)
		s.system_back = nil
	}
	s.mic_back_done = false
	s.system_back_done = false
}

session_start_audio :: proc(data: rawptr, mic_path, system_path: string) -> (mic_err, system_err: string) {
	s := cast(^Session)data
	session_free_backs(s)
	s.device_tick = time.tick_now()
	mic_err = ""
	if s.options.mic {
		mic_err = mic_start(&s.mic, s.options.mic_device, s.device_tick, mic_path)
	}
	system_err = ""
	if s.options.system_audio {
		system_err = system_audio_start(&s.system_audio, s.options.system_device, s.device_tick, system_path)
	}
	return mic_err, system_err
}

session_stop_audio :: proc(data: rawptr) {
	s := cast(^Session)data
	system_audio_stop(&s.system_audio)
	mic_stop(&s.mic)
}

session_release_audio :: proc(data: rawptr) {
	s := cast(^Session)data
	mic_free(&s.mic)
	system_audio_free(&s.system_audio)
	session_free_backs(s)
}

session_audio_source_errors :: proc(data: rawptr) -> (mic_err, system_err: string) {
	s := cast(^Session)data
	return mic_source_error(&s.mic), system_audio_source_error(&s.system_audio)
}

session_audio_timing :: proc(data: rawptr) -> session_engine.Audio_Timing {
	s := cast(^Session)data
	pre_roll_ns := time.duration_nanoseconds(time.tick_diff(s.device_tick, s.start_tick))
	return {
		mic_first_ns = sync.atomic_load(&s.mic.first_offset_ns),
		system_first_ns = sync.atomic_load(&s.system_audio.first_offset_ns),
		pre_roll_ns = pre_roll_ns,
	}
}

session_mic_samples :: proc(data: rawptr) -> []i16 {
	s := cast(^Session)data
	if !s.mic_back_done {
		s.mic_back = mic_samples(&s.mic)
		s.mic_back_done = true
	}
	return s.mic_back
}

session_system_samples :: proc(data: rawptr) -> []i16 {
	s := cast(^Session)data
	if !s.system_back_done {
		s.system_back = system_audio_samples(&s.system_audio)
		s.system_back_done = true
	}
	return s.system_back
}

session_spawn_encoder_worker :: proc(data: rawptr) -> bool {
	s := cast(^Session)data
	s.start_tick = s.engine.start_ns
	s.enc_worker = thread.create(encoder_worker)
	if s.enc_worker == nil {
		return false
	}
	thread.start(s.enc_worker)
	return true
}

session_join_encoder_worker :: proc(data: rawptr) -> (ok: bool, err: string) {
	return stop_encoder_worker()
}

session_write_wav :: proc(
	data: rawptr,
	path: string,
	samples: []i16,
	channels: int,
	rate: int,
) -> string {
	s := cast(^Session)data
	if err := wav.write_wav(path, samples, u16(channels), u32(rate)); err != nil {
		return port_error_text(s, "audio: %v", err)
	}
	return ""
}

session_write_cursor :: proc(data: rawptr, video: string) -> string {
	s := cast(^Session)data
	if cursor.track_empty(s.cursor.track) {
		return ""
	}
	path := cursor.sidecar_path(video)
	defer delete(path)
	ok, err := cursor.write_file(path, s.cursor.track)
	if !ok {
		return port_error_text(s, "cursor: %s", err)
	}
	return ""
}

session_mux :: proc(
	data: rawptr,
	video, audio, final: string,
) -> (
	ok: bool,
	err: string,
) {
	return mux_audio(video, audio, final)
}

session_remux_video :: proc(
	data: rawptr,
	video, final: string,
) -> (
	ok: bool,
	err: string,
) {
	return remux_video(video, final)
}

session_remove_file :: proc(data: rawptr, path: string) {
	_ = os.remove(path)
}

session_clock_ns :: proc(data: rawptr) -> time.Tick {
	return time.tick_now()
}

session_ports :: proc() -> session_engine.Ports {
	return {
		data = rawptr(&session),
		spawn_capture = session_spawn_capture,
		capture_ready = session_capture_ready,
		capture_error = session_capture_error,
		capture_size = session_capture_size,
		stop_capture_worker = session_stop_capture_worker,
		signal_go = session_signal_go,
		start_encoder = session_start_encoder,
		abort_encoder = session_abort_encoder,
		finish_encoder = session_finish_encoder,
		encoder_frames = session_encoder_frames,
		spawn_encoder_worker = session_spawn_encoder_worker,
		join_encoder_worker = session_join_encoder_worker,
		init_loop = session_init_loop,
		finish_loop = session_finish_loop,
		destroy_loop = session_destroy_loop,
		start_audio = session_start_audio,
		stop_audio = session_stop_audio,
		release_audio = session_release_audio,
		audio_timing = session_audio_timing,
		audio_source_errors = session_audio_source_errors,
		mic_samples = session_mic_samples,
		system_samples = session_system_samples,
		write_wav = session_write_wav,
		write_cursor = session_write_cursor,
		mux = session_mux,
		remux_video = session_remux_video,
		remove_file = session_remove_file,
		clock_ns = session_clock_ns,
	}
}

session_start :: proc(options: Start_Options) -> (path: string, err: string) {
	if sync.atomic_load(&session.finalize_live) {
		return "", "the previous recording is still being saved"
	}
	session.options = options
	session.mic.first_offset_ns = 0
	session.mic.origin = {}
	session.system_audio.first_offset_ns = 0
	session.system_audio.origin = {}
	sync.atomic_store(&session.ready, i32(0))
	sync.atomic_store(&session.go, false)
	sync.atomic_store(&session.stop, false)
	sync.atomic_store(&session.capture_failed, false)
	sync.atomic_store(&session.encoder_done, false)
	session.capture_error[0] = 0
	cursor.recorder_reset(&session.cursor)

	dir := recordings_dir()
	defer delete(dir)
	stamp := session_stamp()
	defer delete(stamp)

	ports := session_ports()
	engine_options := session_engine.Options {
		fps             = options.fps,
		max_height      = options.max_height,
		sample_rate     = AUDIO_SAMPLE_RATE,
		mic_channels    = AUDIO_CHANNELS,
		system_channels = SYSTEM_AUDIO_CHANNELS,
	}
	if start_err := session_engine.start(&session.engine, &ports, engine_options, dir, stamp); start_err != "" {
		return "", start_err
	}

	for {
		result, poll_err := session_engine.poll(&session.engine, &ports)
		switch result {
		case .Waiting:
			time.sleep(2 * time.Millisecond)
		case .Ready:
			session.started = time.now()
			return session.engine.paths.final, ""
		case .Failed:
			return "", poll_err
		}
	}
}

session_stop :: proc() -> (path: string, err: string) {
	if sync.atomic_load(&session.finalize_live) {
		for !sync.atomic_load(&session.finalize_done) {
			time.sleep(1 * time.Millisecond)
		}
		return session_finalize_take()
	}
	if sync.atomic_load(&session.finalize_done) {
		return session_finalize_take()
	}
	stop_path, stop_err := session_stop_now()
	return strings.clone(stop_path), strings.clone(stop_err)
}

session_stop_now :: proc() -> (path: string, err: string) {
	sync.lock(&session.finalize_lock)
	defer sync.unlock(&session.finalize_lock)

	ports := session_ports()
	stop_path, stop_err := session_engine.stop(&session.engine, &ports)
	if stop_err != "" {
		return "", stop_err
	}
	return stop_path, ""
}

Finalize_Poll :: enum u8 {
	None,
	Running,
	Done,
}

session_stop_begin :: proc() -> bool {
	if sync.atomic_load(&session.finalize_live) {
		return false
	}
	if !session.engine.active && !sync.atomic_load(&session.capture_failed) {
		return false
	}
	sync.atomic_store(&session.finalize_done, false)
	sync.atomic_store(&session.finalize_live, true)
	worker := thread.create(finalize_worker)
	if worker == nil {
		sync.atomic_store(&session.finalize_live, false)
		return false
	}
	session.finalize_worker = worker
	thread.start(worker)
	return true
}

session_finalize_poll :: proc() -> Finalize_Poll {
	if sync.atomic_load(&session.finalize_done) {
		return .Done
	}
	if sync.atomic_load(&session.finalize_live) {
		return .Running
	}
	return .None
}

session_finalize_take :: proc() -> (path: string, err: string) {
	if !sync.atomic_load(&session.finalize_done) {
		return "", ""
	}
	if session.finalize_worker != nil {
		thread.join(session.finalize_worker)
		thread.destroy(session.finalize_worker)
		session.finalize_worker = nil
	}
	sync.lock(&session.finalize_lock)
	path = session.finalize_path
	err = session.finalize_err
	session.finalize_path = ""
	session.finalize_err = ""
	sync.unlock(&session.finalize_lock)
	sync.atomic_store(&session.finalize_done, false)
	sync.atomic_store(&session.finalize_live, false)
	return
}

finalize_worker :: proc(_: ^thread.Thread) {
	context = runtime.default_context()
	path, err := session_stop_now()
	sync.lock(&session.finalize_lock)
	session.finalize_path = strings.clone(path)
	session.finalize_err = strings.clone(err)
	sync.unlock(&session.finalize_lock)
	sync.atomic_store(&session.finalize_done, true)
}

session_capture_failed :: proc() -> bool {
	return bool(sync.atomic_load(&session.capture_failed))
}

session_capture_error_text :: proc() -> string {
	for value, index in session.capture_error {
		if value == 0 {
			return string(session.capture_error[:index])
		}
	}
	return string(session.capture_error[:])
}

session_stop_pending :: proc() -> bool {
	return bool(sync.atomic_load(&session.finalize_live)) && !bool(sync.atomic_load(&session.finalize_done))
}

session_active :: proc() -> bool {
	return session.engine.active
}

session_seconds :: proc() -> int {
	if !session.engine.active {
		return 0
	}
	return int(time.duration_seconds(time.since(session.started)))
}

session_stats :: proc() -> Session_Stats {
	return {
		captured_frames = sync.atomic_load(&session.loop.captured),
		encoded_frames  = sync.atomic_load(&session.loop.encoded),
		queue_drops     = sync.atomic_load(&session.loop.drops),
	}
}

session_note :: proc() -> string {
	return session_engine.note_text(&session.engine)
}

session_encoder_name :: proc() -> string {
	return session.engine.encoder_name
}

session_size :: proc() -> (int, int) {
	return session.engine.width, session.engine.height
}
