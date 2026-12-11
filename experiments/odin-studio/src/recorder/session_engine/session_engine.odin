package session_engine

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:time"

import "../audio_align"
import "../pacing"
import "../session_state"

SUITE_PATH :: "src/recorder/session_engine"

CAPTURE_READY_TIMEOUT :: 5 * time.Second
NOTE_MAX :: 512
ERROR_MAX :: 256

Options :: struct {
	fps:             int,
	max_height:      int,
	sample_rate:     int,
	mic_channels:    int,
	system_channels: int,
}

Size :: struct {
	w: int,
	h: int,
}

Paths :: struct {
	video:        string,
	final:        string,
	audio:        string,
	mic_audio:    string,
	system_audio: string,
}

Ready :: enum u8 {
	Waiting,
	Ready,
	Failed,
}

Poll :: enum u8 {
	Waiting,
	Ready,
	Failed,
}

Audio_Timing :: struct {
	mic_first_ns:    i64,
	system_first_ns: i64,
	pre_roll_ns:     i64,
}

Ports :: struct {
	data: rawptr,

	spawn_capture:        proc(data: rawptr) -> bool,
	capture_ready:        proc(data: rawptr) -> Ready,
	capture_error:        proc(data: rawptr) -> string,
	capture_size:         proc(data: rawptr) -> Size,
	stop_capture_worker:  proc(data: rawptr),
	signal_go:            proc(data: rawptr, go: bool),

	start_encoder:        proc(data: rawptr, video: string, src: Size, out: Size, fps: int) -> (name: string, err: string),
	abort_encoder:        proc(data: rawptr),
	finish_encoder:       proc(data: rawptr) -> (ok: bool, err: string),
	encoder_frames:       proc(data: rawptr) -> int,
	spawn_encoder_worker: proc(data: rawptr) -> bool,
	join_encoder_worker:  proc(data: rawptr) -> (ok: bool, err: string),

	init_loop:            proc(data: rawptr, frame_bytes: int, fps: int),
	finish_loop:          proc(data: rawptr, final_frames: int),
	destroy_loop:         proc(data: rawptr),

	start_audio:          proc(data: rawptr, mic_path, system_path: string) -> (mic_err, system_err: string),
	stop_audio:           proc(data: rawptr),
	release_audio:        proc(data: rawptr),
	audio_timing:         proc(data: rawptr) -> Audio_Timing,
	audio_source_errors:  proc(data: rawptr) -> (mic_err, system_err: string),
	mic_samples:          proc(data: rawptr) -> []i16,
	system_samples:       proc(data: rawptr) -> []i16,

	write_wav:            proc(data: rawptr, path: string, samples: []i16, channels, rate: int) -> string,
	write_cursor:         proc(data: rawptr, video: string) -> string,
	mux:                  proc(data: rawptr, video, audio, final: string) -> (ok: bool, err: string),
	remux_video:          proc(data: rawptr, video, final: string) -> (ok: bool, err: string),
	remove_file:          proc(data: rawptr, path: string),

	clock_ns:             proc(data: rawptr) -> time.Tick,
}

State :: struct {
	active:           bool,
	awaiting_capture: bool,
	options:          Options,
	paths:            Paths,
	width:            int,
	height:           int,
	encoder_name:     string,
	start_ns:         time.Tick,
	deadline_ns:      time.Tick,

	capture_worker:   bool,
	encoder_started:  bool,
	encoder_worker:   bool,
	loop_ready:       bool,
	audio_started:    bool,

	note:             [NOTE_MAX]u8,
	note_len:         int,
	error:            [ERROR_MAX]u8,
	error_len:        int,
}

note_text :: proc(s: ^State) -> string {
	return string(s.note[:s.note_len])
}

error_text :: proc(s: ^State) -> string {
	return string(s.error[:s.error_len])
}

set_note :: proc(s: ^State, text: string) {
	n := min(len(text), len(s.note))
	copy(s.note[:n], text)
	s.note_len = n
}

set_error :: proc(s: ^State, format: string, args: ..any) {
	text := fmt.bprintf(s.error[:len(s.error)], format, ..args)
	s.error_len = len(text)
}

append_note :: proc(s: ^State, text: string) -> bool {
	if s.note_len + len(text) > len(s.note) {
		return false
	}
	copy(s.note[s.note_len:s.note_len + len(text)], text)
	s.note_len += len(text)
	return true
}

set_preserved_note :: proc(s: ^State, include_audio := false) {
	s.note_len = 0
	items: [4]string
	count := 0
	items[count] = s.paths.video
	count += 1
	if include_audio && s.paths.audio != "" {
		items[count] = s.paths.audio
		count += 1
	}
	if s.paths.mic_audio != "" {
		items[count] = s.paths.mic_audio
		count += 1
	}
	if s.paths.system_audio != "" {
		items[count] = s.paths.system_audio
		count += 1
	}
	append_note(s, "partial recording preserved: ")
	for index in 0 ..< count {
		before := s.note_len
		separator := ""
		if index == count - 1 && count > 1 {
			separator = " and "
		} else if index > 0 {
			separator = ", "
		}
		if !append_note(s, separator) || !append_note(s, items[index]) {
			s.note_len = before
			break
		}
	}
	if s.note_len == len("partial recording preserved: ") {
		base := filepath.base(s.paths.video)
		append_note(s, base)
	}
}

clear_error :: proc(s: ^State) {
	s.error_len = 0
}

build_paths :: proc(dir, stamp: string) -> (paths: Paths, ok: bool) {
	video_name := fmt.aprintf(".recording-%s.part.mp4", stamp)
	defer delete(video_name)
	final_name := fmt.aprintf("capture-%s.mp4", stamp)
	defer delete(final_name)
	audio_name := fmt.aprintf(".recording-%s.part.wav", stamp)
	defer delete(audio_name)
	mic_name := fmt.aprintf(".recording-%s.part-mic.wav", stamp)
	defer delete(mic_name)
	system_name := fmt.aprintf(".recording-%s.part-system.wav", stamp)
	defer delete(system_name)

	video, video_err := filepath.join({dir, video_name})
	if video_err != nil {
		return {}, false
	}
	final, final_err := filepath.join({dir, final_name})
	if final_err != nil {
		delete(video)
		return {}, false
	}
	audio, audio_err := filepath.join({dir, audio_name})
	if audio_err != nil {
		delete(video)
		delete(final)
		return {}, false
	}
	mic_audio, mic_err := filepath.join({dir, mic_name})
	if mic_err != nil {
		delete(video)
		delete(final)
		delete(audio)
		return {}, false
	}
	system_audio, system_err := filepath.join({dir, system_name})
	if system_err != nil {
		delete(video)
		delete(final)
		delete(audio)
		delete(mic_audio)
		return {}, false
	}
	return {video = video, final = final, audio = audio, mic_audio = mic_audio, system_audio = system_audio}, true
}

free_paths :: proc(s: ^State) {
	if s.paths.video != "" {
		delete(s.paths.video)
	}
	if s.paths.final != "" {
		delete(s.paths.final)
	}
	if s.paths.audio != "" {
		delete(s.paths.audio)
	}
	if s.paths.mic_audio != "" {
		delete(s.paths.mic_audio)
	}
	if s.paths.system_audio != "" {
		delete(s.paths.system_audio)
	}
	s.paths = {}
}

destroy :: proc(s: ^State) {
	free_paths(s)
	s^ = {}
}

reset :: proc(s: ^State) {
	free_paths(s)
	s.active = false
	s.awaiting_capture = false
	s.width = 0
	s.height = 0
	s.encoder_name = ""
	s.start_ns = {}
	s.deadline_ns = {}
	s.capture_worker = false
	s.encoder_started = false
	s.encoder_worker = false
	s.loop_ready = false
	s.audio_started = false
	s.note_len = 0
	s.error_len = 0
}

release_partial :: proc(s: ^State, ports: ^Ports) {
	if s.capture_worker {
		ports.stop_capture_worker(ports.data)
		s.capture_worker = false
	}
	if s.audio_started {
		ports.release_audio(ports.data)
		s.audio_started = false
	}
	if s.loop_ready {
		ports.destroy_loop(ports.data)
		s.loop_ready = false
	}
	if s.encoder_started {
		ports.abort_encoder(ports.data)
		s.encoder_started = false
	}
	if s.encoder_worker {
		ports.join_encoder_worker(ports.data)
		s.encoder_worker = false
	}
	if s.paths.video != "" {
		ports.remove_file(ports.data, s.paths.video)
	}
	if s.paths.audio != "" {
		ports.remove_file(ports.data, s.paths.audio)
	}
	if s.paths.mic_audio != "" {
		ports.remove_file(ports.data, s.paths.mic_audio)
	}
	if s.paths.system_audio != "" {
		ports.remove_file(ports.data, s.paths.system_audio)
	}
	s.awaiting_capture = false
	free_paths(s)
}

start :: proc(s: ^State, ports: ^Ports, options: Options, dir, stamp: string) -> (err: string) {
	plan := session_state.start_plan({
		fps = options.fps,
		max_height = options.max_height,
		active = s.active,
	})
	if !plan.ok {
		return plan.err
	}
	reset(s)
	opts := options
	opts.fps = plan.fps
	opts.max_height = plan.max_height
	s.options = opts

	paths, paths_ok := build_paths(dir, stamp)
	if !paths_ok {
		return "could not build the output path"
	}
	if os.exists(paths.final) {
		delete(paths.video)
		delete(paths.final)
		delete(paths.audio)
		delete(paths.mic_audio)
		delete(paths.system_audio)
		return "the recording path already exists"
	}
	s.paths = paths

	if !ports.spawn_capture(ports.data) {
		ports.stop_capture_worker(ports.data)
		free_paths(s)
		return "could not start the capture worker"
	}
	s.capture_worker = true
	s.awaiting_capture = true
	s.deadline_ns = time.tick_add(ports.clock_ns(ports.data), CAPTURE_READY_TIMEOUT)
	return ""
}

poll :: proc(s: ^State, ports: ^Ports) -> (result: Poll, err: string) {
	if !s.awaiting_capture {
		return .Ready, ""
	}
	clear_error(s)
	now := ports.clock_ns(ports.data)
	switch ports.capture_ready(ports.data) {
	case .Waiting:
		if time.tick_diff(s.deadline_ns, now) > 0 {
			release_partial(s, ports)
			set_error(s, "capture initialization timed out")
			return .Failed, error_text(s)
		}
		return .Waiting, ""
	case .Failed:
		set_error(s, "%s", ports.capture_error(ports.data))
		release_partial(s, ports)
		return .Failed, error_text(s)
	case .Ready:
	}

	src := ports.capture_size(ports.data)
	out_w, out_h := session_state.output_size(src.w, src.h, s.options.max_height)
	if out_w < 2 || out_h < 2 {
		release_partial(s, ports)
		set_error(s, "the capture source has an invalid size")
		return .Failed, error_text(s)
	}

	name, encoder_err := ports.start_encoder(ports.data, s.paths.video, src, {out_w, out_h}, s.options.fps)
	if encoder_err != "" {
		set_error(s, "%s", encoder_err)
		release_partial(s, ports)
		return .Failed, error_text(s)
	}
	s.encoder_started = true
	s.encoder_name = name
	s.width = out_w
	s.height = out_h

	ports.init_loop(ports.data, src.w * src.h * 4, s.options.fps)
	s.loop_ready = true

	mic_err, system_err := ports.start_audio(ports.data, s.paths.mic_audio, s.paths.system_audio)
	s.audio_started = true
	s.note_len = 0
	set_note(s, session_state.start_note(mic_err, system_err))

	s.start_ns = ports.clock_ns(ports.data)
	if !ports.spawn_encoder_worker(ports.data) {
		release_partial(s, ports)
		set_error(s, "could not start the encoder worker")
		return .Failed, error_text(s)
	}
	s.encoder_worker = true

	s.awaiting_capture = false
	s.active = true
	ports.signal_go(ports.data, true)
	return .Ready, ""
}

stop :: proc(s: ^State, ports: ^Ports) -> (path: string, err: string) {
	if !s.active {
		return "", "not recording"
	}
	clear_error(s)
	now := ports.clock_ns(ports.data)
	final_frames := pacing.frames_for_span(
		time.tick_diff(s.start_ns, now),
		s.options.fps,
	)
	ports.finish_loop(ports.data, final_frames)
	ports.stop_capture_worker(ports.data)
	s.capture_worker = false
	ports.stop_audio(ports.data)
	joined, join_err := ports.join_encoder_worker(ports.data)
	s.encoder_worker = false

	enc_frames := ports.encoder_frames(ports.data)
	if s.loop_ready {
		ports.destroy_loop(ports.data)
		s.loop_ready = false
	}
	if !joined {
		if s.encoder_started {
			ports.abort_encoder(ports.data)
			s.encoder_started = false
		}
		ports.release_audio(ports.data)
		s.audio_started = false
		s.active = false
		set_preserved_note(s)
		set_error(s, "%s", join_err)
		return "", error_text(s)
	}
	encoded, encoder_err := ports.finish_encoder(ports.data)
	s.encoder_started = false
	if !encoded {
		set_error(s, "%s", encoder_err)
		ports.release_audio(ports.data)
		s.audio_started = false
		s.active = false
		set_preserved_note(s)
		return "", error_text(s)
	}
	if enc_frames == 0 {
		ports.release_audio(ports.data)
		s.audio_started = false
		ports.remove_file(ports.data, s.paths.video)
		ports.remove_file(ports.data, s.paths.mic_audio)
		ports.remove_file(ports.data, s.paths.system_audio)
		s.active = false
		set_error(s, "no frames were captured")
		return "", error_text(s)
	}

	capture_note := ports.capture_error(ports.data)
	timing := ports.audio_timing(ports.data)
	mic_lead := audio_align.audio_lead_frames(timing.mic_first_ns, timing.pre_roll_ns)
	system_lead := audio_align.audio_lead_frames(timing.system_first_ns, timing.pre_roll_ns)

	mic_data := ports.mic_samples(ports.data)
	system_data := ports.system_samples(ports.data)

	mic_error := ""
	system_error := ""
	if ports.audio_source_errors != nil {
		mic_error, system_error = ports.audio_source_errors(ports.data)
	}
	if mic_error != "" {
		mic_data = nil
	}
	if system_error != "" {
		system_data = nil
	}

	mic_aligned := mic_data
	system_aligned := system_data
	mic_allocated := false
	system_allocated := false
	if len(mic_data) > 0 {
		mic_aligned, mic_allocated = audio_align.audio_align(
			mic_data,
			mic_lead,
			s.options.mic_channels,
		)
	}
	if len(system_data) > 0 {
		system_aligned, system_allocated = audio_align.audio_align(
			system_data,
			system_lead,
			s.options.system_channels,
		)
	}

	plan := session_state.stop_plan({
		fps = s.options.fps,
		encoded_frames = enc_frames,
		sample_rate = s.options.sample_rate,
		mic_channels = s.options.mic_channels,
		system_channels = s.options.system_channels,
		capture_error = capture_note,
		mic_error = mic_error,
		system_error = system_error,
		mic_aligned_samples = len(mic_aligned),
		system_aligned_samples = len(system_aligned),
	})

	samples := mic_aligned
	mixed: []i16
	if plan.use_system_mix {
		mixed = audio_align.mix_mic_system(
			mic_aligned,
			system_aligned,
			max(mic_lead, 0),
			max(system_lead, 0),
		)
		samples = mixed
	}
	samples = samples[:session_state.trimmed_samples(len(samples), plan.max_samples)]
	has_audio := plan.has_audio
	if plan.note != "" {
		set_note(s, plan.note)
	}
	if has_audio {
		wav_err := ports.write_wav(
			ports.data,
			s.paths.audio,
			samples,
			int(plan.channels),
			s.options.sample_rate,
		)
		if wav_err != "" {
			set_note(s, wav_err)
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
	ports.release_audio(ports.data)
	s.audio_started = false

	if has_audio {
		ok, mux_err := ports.mux(ports.data, s.paths.video, s.paths.audio, s.paths.final)
		if !ok {
			ports.remove_file(ports.data, s.paths.final)
			s.active = false
			set_preserved_note(s, true)
			set_error(s, "%s", mux_err)
			return "", error_text(s)
		}
		ports.remove_file(ports.data, s.paths.audio)
		ports.remove_file(ports.data, s.paths.video)
		ports.remove_file(ports.data, s.paths.mic_audio)
		ports.remove_file(ports.data, s.paths.system_audio)
	} else if ports.remux_video == nil {
		s.active = false
		set_preserved_note(s)
		set_error(s, "remux step is not wired")
		return "", error_text(s)
	} else {
		ports.remove_file(ports.data, s.paths.audio)
		ok, remux_err := ports.remux_video(ports.data, s.paths.video, s.paths.final)
		if !ok {
			ports.remove_file(ports.data, s.paths.final)
			s.active = false
			set_preserved_note(s)
			set_error(s, "%s", remux_err)
			return "", error_text(s)
		}
		ports.remove_file(ports.data, s.paths.video)
		ports.remove_file(ports.data, s.paths.mic_audio)
		ports.remove_file(ports.data, s.paths.system_audio)
	}

	if note := ports.write_cursor(ports.data, s.paths.final); note != "" {
		set_note(s, note)
	}

	s.active = false
	return s.paths.final, ""
}
