package main

import "core:fmt"
import "core:math"
import "core:mem"
import "core:os/os2"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"

import "base:runtime"

import ma "vendor:miniaudio"

import "recorder"

PREVIEW_AUDIO_RATE :: 48000
PREVIEW_AUDIO_CHANNELS :: 2
PREVIEW_AUDIO_RING_FRAMES :: 96000
PREVIEW_AUDIO_PREBUFFER :: 0.25

Preview_Audio_Track :: struct {
	path:  string,
	start: f64,
	span:  f64,
	delay: f64,
	gain:  f32,
}

Preview_Audio :: struct {
	device:         ma.device,
	device_ready:   bool,
	device_running: bool,
	device_failed:  bool,
	device_name:    string,
	ring:           []i16,
	read_frame:     u64,
	write_frame:    u64,
	starved_frames: u64,
	latency_frames: u64,
	active:         b32,
	stop:           b32,
	failed:         b32,
	eof:            b32,
	worker:         ^thread.Thread,
	mutex:          sync.Mutex,
	process:        os2.Process,
	has_process:    bool,
	tracks:         [dynamic]Preview_Audio_Track,
	speed:          f64,
	output_span:    f64,
	base_output:    f64,
}

preview_audio: Preview_Audio

preview_audio_callback :: proc "c" (device: ^ma.device, output, _: rawptr, frame_count: u32) {
	audio := cast(^Preview_Audio)device.pUserData
	if audio == nil || output == nil || frame_count == 0 || audio.ring == nil {
		return
	}
	out := cast([^]i16)output
	if !bool(sync.atomic_load(&audio.active)) {
		mem.set(rawptr(out), 0, int(frame_count) * PREVIEW_AUDIO_CHANNELS * 2)
		return
	}

	read := sync.atomic_load(&audio.read_frame)
	write := sync.atomic_load(&audio.write_frame)
	available := write - read
	take := min(u64(frame_count), available)
	capacity := u64(PREVIEW_AUDIO_RING_FRAMES)
	for frame in 0 ..< take {
		source := int((read + frame) % capacity) * PREVIEW_AUDIO_CHANNELS
		target := int(frame) * PREVIEW_AUDIO_CHANNELS
		out[target + 0] = audio.ring[source + 0]
		out[target + 1] = audio.ring[source + 1]
	}
	missing := u64(frame_count) - take
	if missing > 0 {
		rest := int(missing)
		mem.set(rawptr(&out[int(take) * PREVIEW_AUDIO_CHANNELS]), 0, rest * PREVIEW_AUDIO_CHANNELS * 2)
		_ = sync.atomic_add(&audio.starved_frames, missing)
	}
	if take > 0 {
		sync.atomic_store(&audio.read_frame, read + take)
	}
}

preview_audio_device :: proc() -> bool {
	if preview_audio.device_ready {
		return true
	}
	if preview_audio.device_failed {
		return false
	}
	config := ma.device_config_init(ma.device_type.playback)
	config.playback.format = .s16
	config.playback.channels = PREVIEW_AUDIO_CHANNELS
	config.sampleRate = PREVIEW_AUDIO_RATE
	config.dataCallback = preview_audio_callback
	config.pUserData = rawptr(&preview_audio)
	device_id: ma.device_id
	if id, found := audio_device_id(.Playback, app_settings.output_device); found {
		device_id = id
		config.playback.pDeviceID = &device_id
	} else if app_settings.output_device != "" {
		fmt.eprintln("preview audio: output device not found, using default:", app_settings.output_device)
	}
	result := ma.device_init(audio_context(), &config, &preview_audio.device)
	if result != .SUCCESS {
		fmt.eprintln("preview audio: device init failed:", result)
		preview_audio.device_failed = true
		preview_audio.device_name = strings.clone(app_settings.output_device)
		return false
	}
	preview_audio.device_ready = true
	preview_audio.device_name = strings.clone(app_settings.output_device)
	latency := u64(preview_audio.device.playback.internalPeriodSizeInFrames) *
		u64(max(preview_audio.device.playback.internalPeriods, 1))
	if latency == 0 {
		latency = PREVIEW_AUDIO_RATE / 100
	}
	preview_audio.latency_frames = min(latency, PREVIEW_AUDIO_RATE / 10)
	return true
}

preview_audio_refresh_device :: proc() {
	if preview_audio.device_failed {
		if preview_audio.device_name != app_settings.output_device {
			preview_audio.device_failed = false
			delete(preview_audio.device_name)
			preview_audio.device_name = ""
		}
		return
	}
	if preview_audio.device_ready && preview_audio.device_name != app_settings.output_device {
		if preview_audio.device_running {
			_ = ma.device_stop(&preview_audio.device)
			preview_audio.device_running = false
		}
		ma.device_uninit(&preview_audio.device)
		preview_audio.device_ready = false
		preview_audio.device_failed = false
		delete(preview_audio.device_name)
		preview_audio.device_name = ""
	}
}

preview_audio_filter :: proc(speed: f64) -> string {
	if math.is_nan(speed) || math.is_inf(speed) || speed <= 0 {
		return ""
	}
	builder := strings.builder_make()
	remaining := speed
	first := true
	write_step :: proc(builder: ^strings.Builder, first: ^bool, value: f64) {
		if value <= 0 {
			return
		}
		if !first^ {
			strings.write_byte(builder, ',')
		}
		fmt.sbprintf(builder, "atempo=%.6f", value)
		first^ = false
	}
	for remaining < 0.5 {
		write_step(&builder, &first, 0.5)
		remaining /= 0.5
	}
	for remaining > 2.0 {
		write_step(&builder, &first, 2.0)
		remaining /= 2.0
	}
	if abs(remaining - 1.0) > 0.0001 {
		write_step(&builder, &first, remaining)
	}
	return strings.to_string(builder)
}

preview_audio_graph :: proc(
	tracks: []Preview_Audio_Track,
	indices: []int,
	tempo: string,
	output_span: f64,
) -> string {
	builder := strings.builder_make()
	for input_index, track_index in indices {
		track := tracks[track_index]
		fmt.sbprintf(
			&builder,
			"[%d:a]aformat=sample_fmts=fltp:sample_rates=%d:channel_layouts=stereo",
			input_index,
			PREVIEW_AUDIO_RATE,
		)
		if tempo != "" {
			strings.write_byte(&builder, ',')
			strings.write_string(&builder, tempo)
		}
		if track.gain > 0 && abs(f64(track.gain) - 1) > 0.0001 {
			fmt.sbprintf(&builder, ",volume=%.6f", track.gain)
		}
		if track.delay > 0.0005 {
			delay_ms := max(int(math.round(track.delay * 1000)), 1)
			fmt.sbprintf(&builder, ",adelay=%d|%d", delay_ms, delay_ms)
		}
		if len(indices) > 1 {
			fmt.sbprintf(&builder, "[a%d];", input_index)
		}
	}
	if len(indices) > 1 {
		for input_index in 0 ..< len(indices) {
			fmt.sbprintf(&builder, "[a%d]", input_index)
		}
		fmt.sbprintf(&builder, "amix=inputs=%d:duration=longest:dropout_transition=0:normalize=0,", len(indices))
		fmt.sbprintf(&builder, "apad=whole_dur=%.6f,atrim=0:%.6f[mix]", output_span, output_span)
	} else {
		fmt.sbprintf(&builder, ",apad=whole_dur=%.6f,atrim=0:%.6f[mix]", output_span, output_span)
	}
	return strings.to_string(builder)
}

preview_audio_worker :: proc(t: ^thread.Thread) {
	context = runtime.default_context()
	audio := cast(^Preview_Audio)t.data
	if audio == nil {
		return
	}
	diag_log("audio_worker start")

	sync.lock(&audio.mutex)
	tracks := audio.tracks[:]
	speed := audio.speed
	output_span := audio.output_span
	sync.unlock(&audio.mutex)

	valid: [3]int
	valid_count := 0
	for track, index in tracks {
		if track.path != "" && track.span > 0 && track.gain > 0 {
			valid[valid_count] = index
			valid_count += 1
		}
	}
	if valid_count == 0 {
		diag_log("audio_worker no valid tracks")
		sync.atomic_store(&audio.failed, true)
		sync.atomic_store(&audio.eof, true)
		return
	}

	owned: [dynamic]string
	defer {
		for text in owned {
			delete(text)
		}
		delete(owned)
	}
	args: [dynamic]string
	defer delete(args)

	append(&args, recorder.ffmpeg_path(), "-hide_banner", "-loglevel", "error")
	for index in valid[:valid_count] {
		track := tracks[index]
		start := fmt.aprintf("%.6f", max(track.start, 0))
		span := fmt.aprintf("%.6f", track.span)
		append(&owned, start, span)
		append(&args, "-ss", start, "-t", span, "-i", track.path)
	}

	tempo := preview_audio_filter(speed)
	defer if tempo != "" {
		delete(tempo)
	}
	graph := preview_audio_graph(tracks, valid[:valid_count], tempo, output_span)
	defer delete(graph)

	channels := fmt.aprintf("%d", PREVIEW_AUDIO_CHANNELS)
	rate := fmt.aprintf("%d", PREVIEW_AUDIO_RATE)
	append(&owned, channels, rate)
	append(
		&args,
		"-filter_complex", graph,
		"-map", "[mix]",
		"-vn",
		"-ac", channels,
		"-ar", rate,
		"-f", "s16le",
		"-acodec", "pcm_s16le",
		"-",
	)

	stdout_r, stdout_w, pipe_err := os2.pipe()
	if pipe_err != nil {
		sync.atomic_store(&audio.failed, true)
		sync.atomic_store(&audio.eof, true)
		return
	}
	defer os2.close(stdout_r)

	process: os2.Process
	start_err: os2.Error
	{
		defer os2.close(stdout_w)
		process, start_err = os2.process_start({command = args[:], stdout = stdout_w})
	}
	if start_err != nil {
		diag_log("audio_worker process start failed: %v", start_err)
		sync.atomic_store(&audio.failed, true)
		sync.atomic_store(&audio.eof, true)
		return
	}
	diag_log("audio_worker ffmpeg started pid=%d", process.pid)

	sync.lock(&audio.mutex)
	audio.process = process
	audio.has_process = true
	should_stop := bool(sync.atomic_load(&audio.stop))
	sync.unlock(&audio.mutex)
	if should_stop {
		_ = os2.process_kill(process)
	}

	buffer: [16384]u8
	capacity := u64(PREVIEW_AUDIO_RING_FRAMES)
	// Poll so stop is not held hostage by a pipe write end inherited elsewhere.
	for !bool(sync.atomic_load(&audio.stop)) {
		has_data, peek_err := os2.pipe_has_data(stdout_r)
		if peek_err != nil {
			diag_log("audio_worker pipe closed: %v", peek_err)
			break
		}
		if !has_data {
			// An inherited write end keeps PeekNamedPipe at 0 bytes after the
			// child exits, so the exit itself has to end the read loop.
			if state, wait_err := os2.process_wait(process, 0); wait_err == nil && state.exited {
				diag_log("audio_worker child exited")
				break
			}
			time.sleep(1 * time.Millisecond)
			continue
		}
		n, read_err := os2.read(stdout_r, buffer[:])
		if n > 0 {
			samples := n / 2
			frames := samples / PREVIEW_AUDIO_CHANNELS
			if frames > 0 {
				source := cast([^]i16)rawptr(&buffer[0])
				written := 0
				for written < frames && !bool(sync.atomic_load(&audio.stop)) {
					write := sync.atomic_load(&audio.write_frame)
					read := sync.atomic_load(&audio.read_frame)
					free := capacity - min(write - read, capacity)
					if free == 0 {
						time.sleep(2 * time.Millisecond)
						continue
					}
					take := min(u64(frames - written), free)
					for frame in 0 ..< take {
						target := int((write + frame) % capacity) * PREVIEW_AUDIO_CHANNELS
						index := (written + int(frame)) * PREVIEW_AUDIO_CHANNELS
						audio.ring[target + 0] = source[index + 0]
						audio.ring[target + 1] = source[index + 1]
					}
					sync.atomic_store(&audio.write_frame, write + take)
					written += int(take)
				}
			}
		}
		if read_err != nil {
			diag_log("audio_worker read stopped: %v", read_err)
			break
		}
	}
	diag_log("audio_worker loop exit stop=%v", bool(sync.atomic_load(&audio.stop)))

	state, wait_err := os2.process_wait(process, 2 * time.Second)
	if wait_err == os2.General_Error.Timeout {
		diag_log("audio_worker process wait timed out; killing pid=%d", process.pid)
		_ = os2.process_kill(process)
		state, wait_err = os2.process_wait(process)
	}
	sync.lock(&audio.mutex)
	audio.has_process = false
	sync.unlock(&audio.mutex)
	_ = os2.process_close(process)
	diag_log(
		"audio_worker finish exited=%v code=%d err=%v stop=%v",
		state.exited,
		state.exit_code,
		wait_err,
		bool(sync.atomic_load(&audio.stop)),
	)
	if wait_err != nil || !state.exited || state.exit_code != 0 {
		sync.atomic_store(&audio.failed, true)
	}
	sync.atomic_store(&audio.eof, true)
	diag_log("audio_worker exit")
}

preview_audio_tracks_clear :: proc() {
	for &track in preview_audio.tracks {
		delete(track.path)
	}
	delete(preview_audio.tracks)
	preview_audio.tracks = nil
}

preview_audio_stop :: proc() {
	audio := &preview_audio
	if !bool(audio.active) && audio.worker == nil && len(audio.tracks) == 0 &&
	   !audio.device_running {
		return
	}
	diag_mark_stage(.Audio_Stop)
	diag_log(
		"audio_stop entry active=%v worker=%v deviceRunning=%v tracks=%d",
		bool(audio.active),
		audio.worker != nil,
		audio.device_running,
		len(audio.tracks),
	)
	stop_start := time.tick_now()
	sync.atomic_store(&audio.active, false)
	if audio.device_running {
		diag_mark_stage(.Audio_Stop_Device)
		device_start := time.tick_now()
		_ = ma.device_stop(&audio.device)
		diag_log(
			"audio_stop device stopped in %.1f ms",
			time.duration_milliseconds(time.tick_since(device_start)),
		)
		audio.device_running = false
	}
	sync.atomic_store(&audio.stop, true)
	diag_mark_stage(.Audio_Stop_Kill)
	sync.lock(&audio.mutex)
	if audio.has_process {
		_ = os2.process_kill(audio.process)
	}
	sync.unlock(&audio.mutex)
	diag_mark_stage(.Audio_Stop_Join)
	diag_log("audio_stop joining worker")
	if audio.worker != nil {
		thread.join(audio.worker)
		thread.destroy(audio.worker)
		audio.worker = nil
	}
	diag_log("audio_stop worker joined")
	sync.atomic_store(&audio.read_frame, 0)
	sync.atomic_store(&audio.write_frame, 0)
	sync.atomic_store(&audio.starved_frames, 0)
	sync.atomic_store(&audio.stop, false)
	sync.atomic_store(&audio.failed, false)
	sync.atomic_store(&audio.eof, false)
	sync.lock(&audio.mutex)
	preview_audio_tracks_clear()
	audio.speed = 0
	audio.output_span = 0
	audio.base_output = 0
	sync.unlock(&audio.mutex)
	cut_timing_span("audio.stop", stop_start)
	diag_log(
		"audio_stop done in %.1f ms",
		time.duration_milliseconds(time.tick_since(stop_start)),
	)
}

preview_audio_play :: proc(
	tracks: []Preview_Audio_Track,
	speed, output_start, output_span: f64,
	wait_for_buffer := false,
	start_device := true,
) -> bool {
	if len(tracks) == 0 || output_span <= 0 {
		preview_audio_stop()
		return false
	}
	play_start := time.tick_now()
	diag_mark_stage(.Audio_Play)
	diag_log(
		"audio_play tracks=%d speed=%.3f start=%.3f span=%.3f wait=%v",
		len(tracks),
		speed,
		output_start,
		output_span,
		wait_for_buffer,
	)
	diag_mark_stage(.Audio_Play_Stop)
	preview_audio_stop()
	cut_timing_span("audio.play.stop", play_start)
	diag_log(
		"audio_play old session stopped in %.1f ms",
		time.duration_milliseconds(time.tick_since(play_start)),
	)
	cut_timing_mark("audio.play.start tracks=%d span=%.3f wait=%v", len(tracks), output_span, wait_for_buffer)
	preview_audio_refresh_device()
	if !preview_audio_device() {
		diag_log("audio_play device unavailable")
		return false
	}
	if preview_audio.ring == nil {
		preview_audio.ring = make([]i16, PREVIEW_AUDIO_RING_FRAMES * PREVIEW_AUDIO_CHANNELS)
	}
	sync.atomic_store(&preview_audio.read_frame, 0)
	sync.atomic_store(&preview_audio.write_frame, 0)
	sync.atomic_store(&preview_audio.starved_frames, 0)
	sync.atomic_store(&preview_audio.stop, false)
	sync.atomic_store(&preview_audio.failed, false)
	sync.atomic_store(&preview_audio.eof, false)

	sync.lock(&preview_audio.mutex)
	for track in tracks {
		if track.path == "" {
			continue
		}
		append(
			&preview_audio.tracks,
			Preview_Audio_Track {
				path = strings.clone(track.path),
				start = track.start,
				span = track.span,
				delay = track.delay,
				gain = track.gain,
			},
		)
	}
	preview_audio.speed = max(speed, 0.01)
	preview_audio.output_span = output_span
	preview_audio.base_output = output_start
	sync.unlock(&preview_audio.mutex)

	preview_audio.worker = thread.create(preview_audio_worker)
	if preview_audio.worker == nil {
		preview_audio_stop()
		return false
	}
	preview_audio.worker.data = rawptr(&preview_audio)
	diag_mark_stage(.Audio_Play_Spawn)
	thread.start(preview_audio.worker)
	cut_timing_span("audio.play.spawn", play_start)
	diag_log(
		"audio_play worker spawned in %.1f ms",
		time.duration_milliseconds(time.tick_since(play_start)),
	)
	if wait_for_buffer {
		diag_mark_stage(.Audio_Play_Wait)
		wait_start := time.tick_now()
		deadline := time.now()
		for preview_audio_buffered_seconds() < PREVIEW_AUDIO_PREBUFFER &&
		    time.since(deadline) < 700 * time.Millisecond &&
		    !bool(sync.atomic_load(&preview_audio.eof)) {
			time.sleep(3 * time.Millisecond)
		}
		cut_timing_mark(
			"audio.play.prebuffered %.3f s waited %.1f ms",
			preview_audio_buffered_seconds(),
			time.duration_milliseconds(time.tick_since(wait_start)),
		)
		if preview_audio_buffered_seconds() <= 0 && bool(sync.atomic_load(&preview_audio.eof)) {
			preview_audio_stop()
			return false
		}
		diag_log(
			"audio_play prebuffered %.3f s in %.1f ms",
			preview_audio_buffered_seconds(),
			time.duration_milliseconds(time.tick_since(wait_start)),
		)
	}
	if bool(sync.atomic_load(&preview_audio.failed)) {
		preview_audio_stop()
		return false
	}
	if start_device {
		diag_mark_stage(.Audio_Play_Start)
		start_ok := preview_audio_start()
		cut_timing_span("audio.play.total", play_start)
		diag_log(
			"audio_play started=%v total=%.1f ms",
			start_ok,
			time.duration_milliseconds(time.tick_since(play_start)),
		)
		return start_ok
	}
	cut_timing_span("audio.play.total", play_start)
	diag_log(
		"audio_play prepared total=%.1f ms",
		time.duration_milliseconds(time.tick_since(play_start)),
	)
	return true
}

preview_audio_start :: proc() -> bool {
	return preview_audio_start_at(preview_audio.base_output)
}

preview_audio_start_at :: proc(output_position: f64) -> bool {
	audio := &preview_audio
	start_tick := time.tick_now()
	if audio.worker == nil || bool(sync.atomic_load(&audio.failed)) {
		cut_timing_mark("audio.start_at unavailable worker=%v failed=%v", audio.worker != nil, bool(sync.atomic_load(&audio.failed)))
		return false
	}
	if audio.device_running {
		return true
	}
	if !bool(sync.atomic_load(&audio.active)) {
		read := sync.atomic_load(&audio.read_frame)
		write := sync.atomic_load(&audio.write_frame)
		wanted := u64(max(output_position - audio.base_output, 0) * PREVIEW_AUDIO_RATE)
		skip := min(wanted, write - min(read, write))
		sync.atomic_store(&audio.read_frame, read + skip)
		audio.base_output += f64(skip) / PREVIEW_AUDIO_RATE
	}
	if preview_audio_buffered_seconds() <= 0 && bool(sync.atomic_load(&audio.eof)) {
		return false
	}
	sync.atomic_store(&audio.active, true)
	device_start := time.tick_now()
	if ma.device_start(&audio.device) != .SUCCESS {
		fmt.eprintln("preview audio: device start failed")
		diag_log("audio_start device_start failed")
		preview_audio_stop()
		return false
	}
	audio.device_running = true
	diag_log(
		"audio_start device started in %.1f ms",
		time.duration_milliseconds(time.tick_since(device_start)),
	)
	cut_timing_span("audio.start_at", start_tick)
	return true
}

preview_audio_buffered_seconds :: proc() -> f64 {
	if preview_audio.ring == nil {
		return 0
	}
	write := sync.atomic_load(&preview_audio.write_frame)
	read := sync.atomic_load(&preview_audio.read_frame)
	return f64(write - min(read, write)) / PREVIEW_AUDIO_RATE
}

preview_audio_position :: proc() -> f64 {
	read := sync.atomic_load(&preview_audio.read_frame)
	if read > preview_audio.latency_frames {
		read -= preview_audio.latency_frames
	} else {
		read = 0
	}
	return preview_audio.base_output + f64(read) / PREVIEW_AUDIO_RATE
}

preview_audio_starved_seconds :: proc() -> f64 {
	return f64(sync.atomic_load(&preview_audio.starved_frames)) / PREVIEW_AUDIO_RATE
}

preview_audio_eof :: proc() -> bool {
	return bool(sync.atomic_load(&preview_audio.eof))
}

preview_audio_active :: proc() -> bool {
	return bool(sync.atomic_load(&preview_audio.active)) && !bool(sync.atomic_load(&preview_audio.failed))
}

preview_audio_shutdown :: proc() {
	preview_audio_stop()
	if preview_audio.device_ready {
		ma.device_uninit(&preview_audio.device)
		preview_audio.device_ready = false
	}
	if preview_audio.device_name != "" {
		delete(preview_audio.device_name)
		preview_audio.device_name = ""
	}
	if preview_audio.ring != nil {
		delete(preview_audio.ring)
		preview_audio.ring = nil
	}
}

preview_audio_test :: proc(path: string) {
	if path == "" {
		fmt.eprintln("audio-test: no input")
		return
	}
	tests := [1]Preview_Audio_Track {
		{path = path, start = 0, span = 1.0, delay = 0, gain = 1},
	}
	if !preview_audio_play(tests[:], 1, 0, 1.0, true) {
		fmt.eprintln("audio-test: device or decode start failed")
		return
	}
	defer preview_audio_stop()

	started := time.now()
	max_error := 0.0
	deadline := time.now()
	for time.since(deadline) < 4 * time.Second {
		if bool(sync.atomic_load(&preview_audio.failed)) {
			fmt.eprintln("audio-test: decode failed")
			return
		}
		position := preview_audio_position()
		elapsed := time.duration_seconds(time.since(started))
		error_seconds := abs(position - elapsed)
		max_error = max(max_error, error_seconds)
		if position > 0.6 {
			fmt.println(
				"audio-test ok position",
				position,
				"buffered",
				preview_audio_buffered_seconds(),
				"maxClockErrorMs",
				max_error * 1000,
			)
			return
		}
		time.sleep(10 * time.Millisecond)
	}
	fmt.eprintln("audio-test: no audio position")
}
