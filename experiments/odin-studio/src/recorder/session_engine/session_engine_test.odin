package session_engine

import "core:strings"
import "core:testing"
import "core:time"

Event :: enum u8 {
	Spawn_Capture,
	Capture_Ready,
	Capture_Error,
	Capture_Size,
	Stop_Capture_Worker,
	Signal_Go,
	Start_Encoder,
	Abort_Encoder,
	Finish_Encoder,
	Encoder_Frames,
	Spawn_Encoder_Worker,
	Join_Encoder_Worker,
	Init_Loop,
	Finish_Loop,
	Destroy_Loop,
	Start_Audio,
	Stop_Audio,
	Release_Audio,
	Audio_Timing,
	Audio_Source_Errors,
	Mic_Samples,
	System_Samples,
	Write_Wav,
	Write_Cursor,
	Mux,
	Remux_Video,
	Remove_File,
}

Fake :: struct {
	events:        [dynamic]Event,
	ready_script:  []Ready,
	ready_index:   int,
	clock:         time.Tick,
	spawn_ok:      bool,
	capture_err:   string,
	src:           Size,
	encoder_err:   string,
	encoder_name:  string,
	spawn_worker:  bool,
	mic_err:       string,
	system_err:    string,
	mic_first_ns:  i64,
	system_first_ns: i64,
	pre_roll_ns:   i64,
	mic_data:      []i16,
	system_data:   []i16,
	enc_frames:    int,
	join_ok:       bool,
	join_err:      string,
	finish_ok:     bool,
	finish_err:    string,
	wav_err:       string,
	mic_status_err: string,
	system_status_err: string,
	started_mic_path: string,
	started_system_path: string,
	cursor_note:   string,
	mux_ok:        bool,
	mux_err:       string,
	remux_ok:      bool,
	remux_err:     string,
	written_wav:   bool,
	muxed:         bool,
	remuxed:       bool,
	removed:       [8]string,
	removed_count: int,
}

record :: proc(f: ^Fake, event: Event) {
	append(&f.events, event)
}

fake_ports :: proc() -> Ports {
	return {
		spawn_capture = fake_spawn,
		capture_ready = fake_ready,
		capture_error = fake_capture_error,
		capture_size = fake_size,
		stop_capture_worker = fake_stop_capture,
		signal_go = fake_go,
		start_encoder = fake_start_encoder,
		abort_encoder = fake_abort_encoder,
		finish_encoder = fake_finish_encoder,
		encoder_frames = fake_encoder_frames,
		spawn_encoder_worker = fake_spawn_encoder_worker,
		join_encoder_worker = fake_join_encoder_worker,
		init_loop = fake_init_loop,
		finish_loop = fake_finish_loop,
		destroy_loop = fake_destroy_loop,
		start_audio = fake_start_audio,
		stop_audio = fake_stop_audio,
		release_audio = fake_release_audio,
		audio_timing = fake_audio_timing,
		audio_source_errors = fake_audio_source_errors,
		mic_samples = fake_mic_samples,
		system_samples = fake_system_samples,
		write_wav = fake_write_wav,
		write_cursor = fake_write_cursor,
		mux = fake_mux,
		remux_video = fake_remux_video,
		remove_file = fake_remove_file,
		clock_ns = fake_clock,
	}
}

READY_SCRIPT := [1]Ready{.Ready}

new_fake :: proc() -> Fake {
	return Fake {
		spawn_ok = true,
		src = {1920, 1080},
		encoder_name = "x264",
		spawn_worker = true,
		join_ok = true,
		finish_ok = true,
		mux_ok = true,
		remux_ok = true,
		ready_script = READY_SCRIPT[:],
	}
}

attach :: proc(f: ^Fake, ports: ^Ports) {
	ports.data = rawptr(f)
}

fake_spawn :: proc(data: rawptr) -> bool {
	f := cast(^Fake)data
	record(f, .Spawn_Capture)
	return f.spawn_ok
}

fake_ready :: proc(data: rawptr) -> Ready {
	f := cast(^Fake)data
	record(f, .Capture_Ready)
	if len(f.ready_script) == 0 {
		return .Waiting
	}
	index := min(f.ready_index, len(f.ready_script) - 1)
	f.ready_index += 1
	return f.ready_script[index]
}

fake_capture_error :: proc(data: rawptr) -> string {
	f := cast(^Fake)data
	record(f, .Capture_Error)
	return f.capture_err
}

fake_size :: proc(data: rawptr) -> Size {
	f := cast(^Fake)data
	record(f, .Capture_Size)
	return f.src
}

fake_stop_capture :: proc(data: rawptr) {
	record(cast(^Fake)data, .Stop_Capture_Worker)
}

fake_go :: proc(data: rawptr, go: bool) {
	record(cast(^Fake)data, .Signal_Go)
}

fake_start_encoder :: proc(
	data: rawptr,
	video: string,
	src, out: Size,
	fps: int,
) -> (
	name: string,
	err: string,
) {
	f := cast(^Fake)data
	record(f, .Start_Encoder)
	return f.encoder_name, f.encoder_err
}

fake_abort_encoder :: proc(data: rawptr) {
	record(cast(^Fake)data, .Abort_Encoder)
}

fake_finish_encoder :: proc(data: rawptr) -> (ok: bool, err: string) {
	f := cast(^Fake)data
	record(f, .Finish_Encoder)
	return f.finish_ok, f.finish_err
}

fake_encoder_frames :: proc(data: rawptr) -> int {
	f := cast(^Fake)data
	record(f, .Encoder_Frames)
	return f.enc_frames
}

fake_spawn_encoder_worker :: proc(data: rawptr) -> bool {
	f := cast(^Fake)data
	record(f, .Spawn_Encoder_Worker)
	return f.spawn_worker
}

fake_join_encoder_worker :: proc(data: rawptr) -> (ok: bool, err: string) {
	f := cast(^Fake)data
	record(f, .Join_Encoder_Worker)
	return f.join_ok, f.join_err
}

fake_init_loop :: proc(data: rawptr, frame_bytes: int, fps: int) {
	record(cast(^Fake)data, .Init_Loop)
}

fake_finish_loop :: proc(data: rawptr, final_frames: int) {
	record(cast(^Fake)data, .Finish_Loop)
}

fake_destroy_loop :: proc(data: rawptr) {
	record(cast(^Fake)data, .Destroy_Loop)
}

fake_start_audio :: proc(data: rawptr, mic_path, system_path: string) -> (mic_err, system_err: string) {
	f := cast(^Fake)data
	record(f, .Start_Audio)
	f.started_mic_path = mic_path
	f.started_system_path = system_path
	return f.mic_err, f.system_err
}

fake_audio_source_errors :: proc(data: rawptr) -> (mic_err, system_err: string) {
	f := cast(^Fake)data
	record(f, .Audio_Source_Errors)
	return f.mic_status_err, f.system_status_err
}

fake_stop_audio :: proc(data: rawptr) {
	record(cast(^Fake)data, .Stop_Audio)
}

fake_release_audio :: proc(data: rawptr) {
	record(cast(^Fake)data, .Release_Audio)
}

fake_audio_timing :: proc(data: rawptr) -> Audio_Timing {
	f := cast(^Fake)data
	record(f, .Audio_Timing)
	return {
		mic_first_ns = f.mic_first_ns,
		system_first_ns = f.system_first_ns,
		pre_roll_ns = f.pre_roll_ns,
	}
}

fake_mic_samples :: proc(data: rawptr) -> []i16 {
	f := cast(^Fake)data
	record(f, .Mic_Samples)
	return f.mic_data
}

fake_system_samples :: proc(data: rawptr) -> []i16 {
	f := cast(^Fake)data
	record(f, .System_Samples)
	return f.system_data
}

fake_write_wav :: proc(
	data: rawptr,
	path: string,
	samples: []i16,
	channels: int,
	rate: int,
) -> string {
	f := cast(^Fake)data
	record(f, .Write_Wav)
	f.written_wav = true
	return f.wav_err
}

fake_write_cursor :: proc(data: rawptr, video: string) -> string {
	f := cast(^Fake)data
	record(f, .Write_Cursor)
	return f.cursor_note
}

fake_mux :: proc(data: rawptr, video, audio, final: string) -> (ok: bool, err: string) {
	f := cast(^Fake)data
	record(f, .Mux)
	f.muxed = true
	return f.mux_ok, f.mux_err
}

fake_remux_video :: proc(data: rawptr, video, final: string) -> (ok: bool, err: string) {
	f := cast(^Fake)data
	record(f, .Remux_Video)
	f.remuxed = true
	return f.remux_ok, f.remux_err
}

fake_remove_file :: proc(data: rawptr, path: string) {
	f := cast(^Fake)data
	record(f, .Remove_File)
	if f.removed_count < len(f.removed) {
		f.removed[f.removed_count] = path
		f.removed_count += 1
	}
}

fake_clock :: proc(data: rawptr) -> time.Tick {
	f := cast(^Fake)data
	return f.clock
}

test_options :: proc() -> Options {
	return {
		fps = 30,
		max_height = 0,
		sample_rate = 48000,
		mic_channels = 1,
		system_channels = 2,
	}
}

expect_events :: proc(t: ^testing.T, f: ^Fake, expected: []Event) {
	if !testing.expectf(t, len(f.events) == len(expected), "events: got %v, want %v", f.events[:], expected) {
		return
	}
	for event, index in expected {
		testing.expectf(t, f.events[index] == event, "event %d: got %v, want %v", index, f.events[index], event)
	}
}

removed_contains :: proc(f: ^Fake, needle: string) -> bool {
	for index in 0 ..< f.removed_count {
		if strings.contains(f.removed[index], needle) {
			return true
		}
	}
	return false
}

has_event :: proc(f: ^Fake, want: Event) -> bool {
	for event in f.events {
		if event == want {
			return true
		}
	}
	return false
}

start_ready :: proc(t: ^testing.T, f: ^Fake, ports: ^Ports, s: ^State) {
	err := start(s, ports, test_options(), "C:/cap", "20260101-120000")
	if !testing.expectf(t, err == "", "start: %s", err) {
		return
	}
	result, poll_err := poll(s, ports)
	if !testing.expectf(t, result == .Ready, "poll: %v (%s)", result, poll_err) {
		return
	}
}

@(test)
test_build_paths_names_the_partials_and_final :: proc(t: ^testing.T) {
	paths, ok := build_paths("C:/cap", "20260101-120000")
	testing.expect(t, ok, "the paths build")
	defer {
		delete(paths.video)
		delete(paths.final)
		delete(paths.audio)
		delete(paths.mic_audio)
		delete(paths.system_audio)
	}
	testing.expect(t, strings.contains(paths.video, ".recording-20260101-120000.part.mp4"), "the video partial")
	testing.expect(t, strings.contains(paths.audio, ".recording-20260101-120000.part.wav"), "the audio partial")
	testing.expect(t, strings.contains(paths.mic_audio, ".recording-20260101-120000.part-mic.wav"), "the streamed mic partial")
	testing.expect(t, strings.contains(paths.system_audio, ".recording-20260101-120000.part-system.wav"), "the streamed system partial")
	testing.expect(t, strings.contains(paths.final, "capture-20260101-120000.mp4"), "the final name")
	testing.expect(t, !strings.contains(paths.final, ".part."), "the final name is not a partial")
}

@(test)
test_a_stopped_session_can_start_again :: proc(t: ^testing.T) {
	f := new_fake()
	defer delete(f.events)
	state: State
	defer destroy(&state)
	ports := fake_ports()
	attach(&f, &ports)
	start_ready(t, &f, &ports, &state)
	_, _ = stop(&state, &ports)

	err := start(&state, &ports, test_options(), "C:/cap", "20260101-120000")
	testing.expect(t, err == "", "a stopped session can start again")
}

@(test)
test_start_refuses_while_active :: proc(t: ^testing.T) {
	f := new_fake()
	defer delete(f.events)
	state: State
	defer destroy(&state)
	ports := fake_ports()
	attach(&f, &ports)
	start_ready(t, &f, &ports, &state)

	clear(&f.events)
	err := start(&state, &ports, test_options(), "C:/cap", "20260101-120001")
	testing.expectf(t, err == "already recording", "got %q", err)
	testing.expect(t, len(f.events) == 0, "a refused start touches no devices")
}

@(test)
test_capture_spawn_failure_stops_the_worker :: proc(t: ^testing.T) {
	f := new_fake()
	f.spawn_ok = false
	defer delete(f.events)
	state: State
	defer destroy(&state)
	ports := fake_ports()
	attach(&f, &ports)

	err := start(&state, &ports, test_options(), "C:/cap", "20260101-120000")
	testing.expect(t, strings.contains(err, "capture worker"), "got %q")
	testing.expect(t, state.paths.final == "", "a failed start frees the paths")
}

@(test)
test_capture_timeout_releases_the_worker :: proc(t: ^testing.T) {
	f := new_fake()
	f.ready_script = nil
	defer delete(f.events)
	state: State
	defer destroy(&state)
	ports := fake_ports()
	attach(&f, &ports)

	err := start(&state, &ports, test_options(), "C:/cap", "20260101-120000")
	testing.expect(t, err == "", "start returns before the capture is ready")
	result, poll_err := poll(&state, &ports)
	testing.expect(t, result == .Waiting, "the first poll waits")
	f.clock = time.tick_add(f.clock, CAPTURE_READY_TIMEOUT + time.Second)
	result, poll_err = poll(&state, &ports)
	testing.expectf(t, result == .Failed && strings.contains(poll_err, "timed out"), "got %v %q", result, poll_err)
	testing.expect(t, has_event(&f, .Stop_Capture_Worker), "the worker is stopped")
	testing.expect(t, f.removed_count == 4, "the partial paths are removed")
	testing.expect(t, state.paths.final == "", "the timeout frees the paths")
}

@(test)
test_capture_failure_reports_the_capture_error :: proc(t: ^testing.T) {
	f := new_fake()
	f.ready_script = []Ready{.Failed}
	f.capture_err = "display duplication lost"
	defer delete(f.events)
	state: State
	defer destroy(&state)
	ports := fake_ports()
	attach(&f, &ports)

	_ = start(&state, &ports, test_options(), "C:/cap", "20260101-120000")
	result, poll_err := poll(&state, &ports)
	testing.expect(t, result == .Failed, "a failed capture fails the start")
	testing.expectf(t, poll_err == "display duplication lost", "got %q", poll_err)
	testing.expect(t, state.paths.final == "", "a failed capture frees the paths")
}

@(test)
test_invalid_capture_size_releases_the_worker :: proc(t: ^testing.T) {
	f := new_fake()
	f.src = {1, 1}
	defer delete(f.events)
	state: State
	defer destroy(&state)
	ports := fake_ports()
	attach(&f, &ports)

	_ = start(&state, &ports, test_options(), "C:/cap", "20260101-120000")
	result, poll_err := poll(&state, &ports)
	testing.expect(t, result == .Failed, "an invalid size fails the start")
	testing.expectf(t, strings.contains(poll_err, "invalid size"), "got %q", poll_err)
	testing.expect(t, has_event(&f, .Stop_Capture_Worker), "the worker is stopped")
	testing.expect(t, f.removed_count == 4, "the partial paths are removed")
}

@(test)
test_encoder_start_failure_stops_the_capture_worker :: proc(t: ^testing.T) {
	f := new_fake()
	f.encoder_err = "no hardware encoder"
	defer delete(f.events)
	state: State
	defer destroy(&state)
	ports := fake_ports()
	attach(&f, &ports)

	_ = start(&state, &ports, test_options(), "C:/cap", "20260101-120000")
	result, poll_err := poll(&state, &ports)
	testing.expect(t, result == .Failed, "an encoder failure fails the start")
	testing.expectf(t, poll_err == "no hardware encoder", "got %q", poll_err)
	expect_events(t, &f, []Event{
		.Spawn_Capture,
		.Capture_Ready,
		.Capture_Size,
		.Start_Encoder,
		.Stop_Capture_Worker,
		.Remove_File,
		.Remove_File,
		.Remove_File,
		.Remove_File,
	})
}

@(test)
test_encoder_worker_failure_releases_every_partial :: proc(t: ^testing.T) {
	f := new_fake()
	f.spawn_worker = false
	defer delete(f.events)
	state: State
	defer destroy(&state)
	ports := fake_ports()
	attach(&f, &ports)

	_ = start(&state, &ports, test_options(), "C:/cap", "20260101-120000")
	result, poll_err := poll(&state, &ports)
	testing.expect(t, result == .Failed, "a missing encoder worker fails the start")
	testing.expectf(t, strings.contains(poll_err, "encoder worker"), "got %q", poll_err)
	tail := f.events[len(f.events) - 8:]
	testing.expect(t, tail[0] == .Stop_Capture_Worker, "capture stops first")
	testing.expect(t, tail[1] == .Release_Audio, "audio releases second")
	testing.expect(t, tail[2] == .Destroy_Loop, "the loop destroys third")
	testing.expect(t, tail[3] == .Abort_Encoder, "the encoder aborts fourth")
	testing.expect(t, tail[4] == .Remove_File, "the partial video is removed")
	testing.expect(t, tail[5] == .Remove_File, "the mixed audio is removed")
	testing.expect(t, tail[6] == .Remove_File, "the streamed mic partial is removed")
	testing.expect(t, tail[7] == .Remove_File, "the streamed system partial is removed")
}

@(test)
test_stop_writes_audio_and_muxes :: proc(t: ^testing.T) {
	f := new_fake()
	f.mic_data = make([]i16, 4800)
	defer delete(f.mic_data)
	f.enc_frames = 30
	defer delete(f.events)
	state: State
	defer destroy(&state)
	ports := fake_ports()
	attach(&f, &ports)
	start_ready(t, &f, &ports, &state)

	path, err := stop(&state, &ports)
	testing.expectf(t, err == "", "stop: %s", err)
	testing.expect(t, strings.contains(path, "capture-20260101-120000.mp4"), "stop returns the final path")
	testing.expect(t, !state.active, "the session is idle after a stop")
	testing.expect(t, f.written_wav, "the audio is written")
	testing.expect(t, f.muxed, "the audio is muxed")
	testing.expectf(t, f.removed_count == 4, "all partials are removed, got %d", f.removed_count)
	expect_events(t, &f, []Event{
		.Spawn_Capture,
		.Capture_Ready,
		.Capture_Size,
		.Start_Encoder,
		.Init_Loop,
		.Start_Audio,
		.Spawn_Encoder_Worker,
		.Signal_Go,
		.Finish_Loop,
		.Stop_Capture_Worker,
		.Stop_Audio,
		.Join_Encoder_Worker,
		.Encoder_Frames,
		.Destroy_Loop,
		.Finish_Encoder,
		.Capture_Error,
		.Audio_Timing,
		.Mic_Samples,
		.System_Samples,
		.Audio_Source_Errors,
		.Write_Wav,
		.Release_Audio,
		.Mux,
		.Remove_File,
		.Remove_File,
		.Remove_File,
		.Remove_File,
		.Write_Cursor,
	})
}

@(test)
test_stop_without_audio_remuxes_the_video :: proc(t: ^testing.T) {
	f := new_fake()
	f.enc_frames = 30
	defer delete(f.events)
	state: State
	defer destroy(&state)
	ports := fake_ports()
	attach(&f, &ports)
	start_ready(t, &f, &ports, &state)

	path, err := stop(&state, &ports)
	testing.expectf(t, err == "", "stop: %s", err)
	testing.expect(t, strings.contains(path, "capture-20260101-120000.mp4"), "stop returns the final path")
	testing.expect(t, !f.written_wav, "no audio is written")
	testing.expect(t, !f.muxed, "nothing is muxed with audio")
	testing.expect(t, f.remuxed, "the fragmented video is remuxed to faststart")
	testing.expectf(t, f.removed_count == 4, "all partials are removed after the remux, got %d", f.removed_count)
	testing.expect(t, has_event(&f, .Write_Cursor), "the cursor sidecar is written after the remux")
}

@(test)
test_cursor_sidecar_note_reaches_the_state :: proc(t: ^testing.T) {
	f := new_fake()
	f.enc_frames = 30
	f.cursor_note = "could not save the cursor track"
	defer delete(f.events)
	state: State
	defer destroy(&state)
	ports := fake_ports()
	attach(&f, &ports)
	start_ready(t, &f, &ports, &state)

	path, err := stop(&state, &ports)
	testing.expectf(t, err == "", "stop still succeeds: %s", err)
	testing.expect(t, strings.contains(path, "capture-20260101-120000.mp4"), "the recording path survives")
	testing.expect_value(t, note_text(&state), "could not save the cursor track")
}

@(test)
test_encoder_finish_failure_preserves_the_partial :: proc(t: ^testing.T) {
	f := new_fake()
	f.finish_ok = false
	f.finish_err = "encoder exited with 1"
	f.enc_frames = 30
	defer delete(f.events)
	state: State
	defer destroy(&state)
	ports := fake_ports()
	attach(&f, &ports)
	start_ready(t, &f, &ports, &state)

	_, err := stop(&state, &ports)
	testing.expectf(t, err == "encoder exited with 1", "got %q", err)
	testing.expect(t, !state.active, "a failed finish leaves the session idle")
	testing.expectf(t, f.removed_count == 0, "the fragmented partial is preserved, got %d removals", f.removed_count)
	testing.expectf(t, strings.contains(note_text(&state), "partial recording preserved"), "the note surfaces the preservation, got %q", note_text(&state))
	testing.expect(t, strings.contains(note_text(&state), ".recording-20260101-120000.part.mp4"), "the note names the preserved partial")
	testing.expect(t, strings.contains(note_text(&state), ".recording-20260101-120000.part-mic.wav"), "the note names the streamed mic partial")
	testing.expect(t, strings.contains(note_text(&state), ".recording-20260101-120000.part-system.wav"), "the note names the streamed system partial")
}

@(test)
test_encoder_stall_fails_the_stop :: proc(t: ^testing.T) {
	f := new_fake()
	f.enc_frames = 30
	f.join_ok = false
	f.join_err = "the encoder stalled while finishing"
	defer delete(f.events)
	state: State
	defer destroy(&state)
	ports := fake_ports()
	attach(&f, &ports)
	start_ready(t, &f, &ports, &state)

	_, err := stop(&state, &ports)
	testing.expectf(t, err == "the encoder stalled while finishing", "got %q", err)
	testing.expect(t, !state.active, "a stalled encoder leaves the session idle")
	testing.expect(t, !has_event(&f, .Finish_Encoder), "a stalled encoder is not finished")
	testing.expect(t, has_event(&f, .Abort_Encoder), "a stalled encoder is aborted")
	testing.expect(t, has_event(&f, .Release_Audio), "a stalled encoder releases the audio")
	testing.expectf(t, f.removed_count == 0, "the fragmented partial is preserved, got %d removals", f.removed_count)
	testing.expectf(t, strings.contains(note_text(&state), "partial recording preserved"), "the note surfaces the preservation, got %q", note_text(&state))
	testing.expect(t, strings.contains(note_text(&state), ".recording-20260101-120000.part.mp4"), "the note names the preserved partial")
	testing.expect(t, strings.contains(note_text(&state), ".recording-20260101-120000.part-mic.wav"), "the note names the streamed mic partial")
	testing.expect(t, strings.contains(note_text(&state), ".recording-20260101-120000.part-system.wav"), "the note names the streamed system partial")
}

@(test)
test_zero_frames_removes_the_partial :: proc(t: ^testing.T) {
	f := new_fake()
	f.enc_frames = 0
	defer delete(f.events)
	state: State
	defer destroy(&state)
	ports := fake_ports()
	attach(&f, &ports)
	start_ready(t, &f, &ports, &state)

	_, err := stop(&state, &ports)
	testing.expectf(t, err == "no frames were captured", "got %q", err)
	testing.expectf(t, f.removed_count == 3, "the video and streamed partials are removed, got %d", f.removed_count)
	testing.expect(t, strings.contains(f.removed[0], ".recording-20260101-120000.part.mp4"), "the removed file is the video")
	testing.expect(t, !strings.contains(note_text(&state), "preserved"), "zero frames are not preserved")
}

@(test)
test_mux_failure_preserves_video_and_audio_partials :: proc(t: ^testing.T) {
	f := new_fake()
	f.mux_ok = false
	f.mux_err = "ffmpeg mux failed"
	f.mic_data = make([]i16, 4800)
	defer delete(f.mic_data)
	f.enc_frames = 30
	defer delete(f.events)
	state: State
	defer destroy(&state)
	ports := fake_ports()
	attach(&f, &ports)
	start_ready(t, &f, &ports, &state)

	_, err := stop(&state, &ports)
	testing.expectf(t, err == "ffmpeg mux failed", "got %q", err)
	testing.expectf(t, f.removed_count == 1, "only the failed final attempt is removed, got %d", f.removed_count)
	testing.expect(t, removed_contains(&f, "capture-20260101-120000.mp4"), "the failed final attempt is removed")
	testing.expect(t, !removed_contains(&f, ".part.wav"), "the mixed audio partial is preserved")
	testing.expect(t, !removed_contains(&f, ".part.mp4"), "the fragmented video partial is preserved")
	testing.expectf(t, strings.contains(note_text(&state), "partial recording preserved"), "the note surfaces the preservation, got %q", note_text(&state))
	testing.expect(t, strings.contains(note_text(&state), ".recording-20260101-120000.part.mp4"), "the note names the preserved video")
	testing.expect(t, strings.contains(note_text(&state), ".recording-20260101-120000.part.wav"), "the note names the preserved audio")
	testing.expect(t, strings.contains(note_text(&state), ".recording-20260101-120000.part-mic.wav"), "the note names the streamed mic partial")
	testing.expect(t, strings.contains(note_text(&state), ".recording-20260101-120000.part-system.wav"), "the note names the streamed system partial")
}

@(test)
test_mic_failure_keeps_the_system_audio :: proc(t: ^testing.T) {
	f := new_fake()
	f.mic_data = make([]i16, 4800)
	defer delete(f.mic_data)
	f.system_data = make([]i16, 9600)
	defer delete(f.system_data)
	f.mic_status_err = "microphone audio readback failed"
	f.enc_frames = 30
	defer delete(f.events)
	state: State
	defer destroy(&state)
	ports := fake_ports()
	attach(&f, &ports)
	start_ready(t, &f, &ports, &state)

	path, err := stop(&state, &ports)
	testing.expectf(t, err == "", "stop: %s", err)
	testing.expect(t, strings.contains(path, "capture-20260101-120000.mp4"), "stop returns the final path")
	testing.expect(t, f.written_wav, "the surviving system audio is written")
	testing.expect(t, f.muxed, "the surviving system audio is muxed")
	testing.expect(t, !f.remuxed, "the survivor path does not remux")
	testing.expectf(t, note_text(&state) == "microphone audio readback failed", "the mic error becomes the note, got %q", note_text(&state))
}

@(test)
test_system_failure_keeps_the_microphone_audio :: proc(t: ^testing.T) {
	f := new_fake()
	f.mic_data = make([]i16, 4800)
	defer delete(f.mic_data)
	f.system_data = make([]i16, 9600)
	defer delete(f.system_data)
	f.system_status_err = "system audio write failed"
	f.enc_frames = 30
	defer delete(f.events)
	state: State
	defer destroy(&state)
	ports := fake_ports()
	attach(&f, &ports)
	start_ready(t, &f, &ports, &state)

	path, err := stop(&state, &ports)
	testing.expectf(t, err == "", "stop: %s", err)
	testing.expect(t, strings.contains(path, "capture-20260101-120000.mp4"), "stop returns the final path")
	testing.expect(t, f.written_wav, "the surviving microphone audio is written")
	testing.expect(t, f.muxed, "the surviving microphone audio is muxed")
	testing.expect(t, !f.remuxed, "the survivor path does not remux")
	testing.expectf(t, note_text(&state) == "system audio write failed", "the system error becomes the note, got %q", note_text(&state))
}

@(test)
test_both_sources_failed_remuxes_without_audio :: proc(t: ^testing.T) {
	f := new_fake()
	f.mic_data = make([]i16, 4800)
	defer delete(f.mic_data)
	f.system_data = make([]i16, 9600)
	defer delete(f.system_data)
	f.mic_status_err = "microphone audio write failed"
	f.system_status_err = "system audio write failed"
	f.enc_frames = 30
	defer delete(f.events)
	state: State
	defer destroy(&state)
	ports := fake_ports()
	attach(&f, &ports)
	start_ready(t, &f, &ports, &state)

	path, err := stop(&state, &ports)
	testing.expectf(t, err == "", "stop: %s", err)
	testing.expect(t, strings.contains(path, "capture-20260101-120000.mp4"), "stop returns the final path")
	testing.expect(t, !f.written_wav, "no mixed wav is written when both sources failed")
	testing.expect(t, !f.muxed, "nothing is muxed when both sources failed")
	testing.expect(t, f.remuxed, "the video is remuxed without audio")
	testing.expectf(t, note_text(&state) == "system audio write failed", "the system error wins the note, got %q", note_text(&state))
}

@(test)
test_writer_open_failure_surfaces_as_the_start_note :: proc(t: ^testing.T) {
	f := new_fake()
	f.mic_err = "microphone audio: permission denied"
	f.system_err = "system audio: permission denied"
	defer delete(f.events)
	state: State
	defer destroy(&state)
	ports := fake_ports()
	attach(&f, &ports)
	start_ready(t, &f, &ports, &state)

	testing.expect(t, strings.contains(f.started_mic_path, ".recording-20260101-120000.part-mic.wav"), "the mic writer opens at the streamed partial")
	testing.expect(t, strings.contains(f.started_system_path, ".recording-20260101-120000.part-system.wav"), "the system writer opens at the streamed partial")
	testing.expectf(t, note_text(&state) == "system audio: permission denied", "the system error wins the start note, got %q", note_text(&state))
}

@(test)
test_remux_failure_preserves_the_video_partial :: proc(t: ^testing.T) {
	f := new_fake()
	f.remux_ok = false
	f.remux_err = "ffmpeg remux failed"
	f.enc_frames = 30
	defer delete(f.events)
	state: State
	defer destroy(&state)
	ports := fake_ports()
	attach(&f, &ports)
	start_ready(t, &f, &ports, &state)

	_, err := stop(&state, &ports)
	testing.expectf(t, err == "ffmpeg remux failed", "got %q", err)
	testing.expect(t, !state.active, "a failed remux leaves the session idle")
	testing.expect(t, removed_contains(&f, ".part.wav"), "the audio partial is removed")
	testing.expect(t, removed_contains(&f, "capture-20260101-120000.mp4"), "the failed final attempt is removed")
	testing.expect(t, !removed_contains(&f, ".part.mp4"), "the fragmented video partial is preserved")
	testing.expect(t, !removed_contains(&f, "part-mic.wav"), "the streamed mic partial remains on disk")
	testing.expectf(t, strings.contains(note_text(&state), "partial recording preserved"), "the note surfaces the preservation, got %q", note_text(&state))
	testing.expect(t, strings.contains(note_text(&state), ".recording-20260101-120000.part-mic.wav"), "the note names the streamed mic partial")
}

@(test)
test_nil_remux_port_errors_loudly_and_preserves :: proc(t: ^testing.T) {
	f := new_fake()
	f.enc_frames = 30
	defer delete(f.events)
	state: State
	defer destroy(&state)
	ports := fake_ports()
	ports.remux_video = nil
	attach(&f, &ports)
	start_ready(t, &f, &ports, &state)

	_, err := stop(&state, &ports)
	testing.expectf(t, err == "remux step is not wired", "got %q", err)
	testing.expect(t, !state.active, "an unwired remux leaves the session idle")
	testing.expectf(t, f.removed_count == 0, "nothing is removed, got %d removals", f.removed_count)
	testing.expect(t, !f.remuxed, "the remux is never invoked")
	testing.expect(t, strings.contains(note_text(&state), "partial recording preserved"), "the note surfaces the preservation")
	testing.expect(t, strings.contains(note_text(&state), ".recording-20260101-120000.part.mp4"), "the note names the preserved partial")
	testing.expect(t, strings.contains(note_text(&state), ".recording-20260101-120000.part-mic.wav"), "the note names the streamed mic partial")
}

@(test)
test_wav_failure_falls_back_to_remux :: proc(t: ^testing.T) {
	f := new_fake()
	f.mic_data = make([]i16, 4800)
	defer delete(f.mic_data)
	f.wav_err = "disk full"
	f.enc_frames = 30
	defer delete(f.events)
	state: State
	defer destroy(&state)
	ports := fake_ports()
	attach(&f, &ports)
	start_ready(t, &f, &ports, &state)

	path, err := stop(&state, &ports)
	testing.expectf(t, err == "", "stop: %s", err)
	testing.expect(t, strings.contains(path, "capture-20260101-120000.mp4"), "stop returns the final path")
	testing.expect(t, f.written_wav, "the wav write is attempted")
	testing.expect(t, !f.muxed, "nothing is muxed after a wav failure")
	testing.expect(t, f.remuxed, "the fragmented video is remuxed instead")
	testing.expectf(t, note_text(&state) == "disk full", "the wav error becomes the note, got %q", note_text(&state))
}

@(test)
test_preserved_note_survives_a_long_path :: proc(t: ^testing.T) {
	f := new_fake()
	f.enc_frames = 30
	f.join_ok = false
	f.join_err = "the encoder stalled while finishing"
	defer delete(f.events)
	state: State
	defer destroy(&state)
	ports := fake_ports()
	attach(&f, &ports)

	dir_builder: strings.Builder
	strings.builder_init(&dir_builder)
	defer strings.builder_destroy(&dir_builder)
	for _ in 0 ..< 30 {
		strings.write_string(&dir_builder, "ten-chars-")
	}
	dir := strings.to_string(dir_builder)
	testing.expect(t, len(dir) > 256, "the directory alone overflows the old note size")

	err := start(&state, &ports, test_options(), dir, "20260101-120000")
	testing.expectf(t, err == "", "start: %s", err)
	result, poll_err := poll(&state, &ports)
	testing.expectf(t, result == .Ready, "poll: %v (%s)", result, poll_err)

	_, stop_err := stop(&state, &ports)
	testing.expectf(t, stop_err == "the encoder stalled while finishing", "got %q", stop_err)
	testing.expect(t, strings.has_suffix(note_text(&state), ".recording-20260101-120000.part.mp4"), "the preserved note keeps the full partial name")
}

repeated_dir :: proc(count: int) -> string {
	builder: strings.Builder
	strings.builder_init(&builder)
	defer strings.builder_destroy(&builder)
	for _ in 0 ..< count {
		strings.write_byte(&builder, 'a')
	}
	return strings.clone(strings.to_string(builder))
}

start_and_stall :: proc(t: ^testing.T, f: ^Fake, ports: ^Ports, s: ^State, dir: string) {
	err := start(s, ports, test_options(), dir, "20260101-120000")
	testing.expectf(t, err == "", "start: %s", err)
	result, poll_err := poll(s, ports)
	testing.expectf(t, result == .Ready, "poll: %v (%s)", result, poll_err)
	_, stop_err := stop(s, ports)
	testing.expectf(t, stop_err == "the encoder stalled while finishing", "got %q", stop_err)
}

@(test)
test_preserved_note_exact_fit_is_accepted :: proc(t: ^testing.T) {
	f := new_fake()
	f.enc_frames = 30
	f.join_ok = false
	f.join_err = "the encoder stalled while finishing"
	defer delete(f.events)
	state: State
	defer destroy(&state)
	ports := fake_ports()
	attach(&f, &ports)

	dir := repeated_dir(447)
	defer delete(dir)
	start_and_stall(t, &f, &ports, &state, dir)
	testing.expectf(t, len(note_text(&state)) == NOTE_MAX, "the note exactly fills the buffer, got %d", len(note_text(&state)))
	testing.expect(t, strings.has_suffix(note_text(&state), ".recording-20260101-120000.part.mp4"), "the exact-fit note is not truncated")
}

@(test)
test_preserved_note_falls_back_to_the_basename :: proc(t: ^testing.T) {
	f := new_fake()
	f.enc_frames = 30
	f.join_ok = false
	f.join_err = "the encoder stalled while finishing"
	defer delete(f.events)
	state: State
	defer destroy(&state)
	ports := fake_ports()
	attach(&f, &ports)

	dir := repeated_dir(600)
	defer delete(dir)
	start_and_stall(t, &f, &ports, &state, dir)
	testing.expectf(t, note_text(&state) == "partial recording preserved: .recording-20260101-120000.part.mp4", "the note falls back to the basename, got %q", note_text(&state))
}

@(test)
test_stop_plan_note_reaches_the_state :: proc(t: ^testing.T) {
	f := new_fake()
	f.mic_data = make([]i16, 100)
	defer delete(f.mic_data)
	f.capture_err = "capture stopped early"
	f.enc_frames = 30
	defer delete(f.events)
	state: State
	defer destroy(&state)
	ports := fake_ports()
	attach(&f, &ports)
	start_ready(t, &f, &ports, &state)

	_, _ = stop(&state, &ports)
	testing.expect(t, strings.contains(note_text(&state), "capture stopped early"), "the stop note is kept")
}

@(test)
test_stop_when_idle_reports_not_recording :: proc(t: ^testing.T) {
	f := new_fake()
	defer delete(f.events)
	state: State
	defer destroy(&state)
	ports := fake_ports()
	attach(&f, &ports)

	_, err := stop(&state, &ports)
	testing.expectf(t, err == "not recording", "got %q", err)
	testing.expect(t, len(f.events) == 0, "an idle stop touches no devices")
}
