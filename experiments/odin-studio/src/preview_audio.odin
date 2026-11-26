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

Preview_Audio :: struct {
	device:        ma.device,
	device_ready:  bool,
	device_failed: bool,
	ring:          []i16,
	read_frame:    u64,
	write_frame:   u64,
	active:        b32,
	stop:          b32,
	failed:        b32,
	eof:           b32,
	worker:        ^thread.Thread,
	mutex:         sync.Mutex,
	process:       os2.Process,
	has_process:   bool,
	path:          string,
	start:         f64,
	span:          f64,
	speed:         f64,
	base_output:   f64,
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
	if take < u64(frame_count) {
		rest := int(u64(frame_count) - take)
		mem.set(rawptr(&out[int(take) * PREVIEW_AUDIO_CHANNELS]), 0, rest * PREVIEW_AUDIO_CHANNELS * 2)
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
	result := ma.device_init(nil, &config, &preview_audio.device)
	if result != .SUCCESS {
		preview_audio.device_failed = true
		return false
	}
	preview_audio.device_ready = true
	return true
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

preview_audio_worker :: proc(t: ^thread.Thread) {
	context = runtime.default_context()
	audio := cast(^Preview_Audio)t.data
	if audio == nil {
		return
	}

	sync.lock(&audio.mutex)
	path := audio.path
	start := audio.start
	span := audio.span
	speed := audio.speed
	sync.unlock(&audio.mutex)

	seconds: [32]u8
	start_text := fmt.bprintf(seconds[:], "%.6f", max(start, 0))
	length_seconds: [32]u8
	length_text := fmt.bprintf(length_seconds[:], "%.6f", max(span, 0))
	channels_arg := fmt.aprintf("%d", PREVIEW_AUDIO_CHANNELS)
	rate_arg := fmt.aprintf("%d", PREVIEW_AUDIO_RATE)
	filter := preview_audio_filter(speed)
	args: [dynamic]string
	append(
		&args,
		recorder.ffmpeg_path(),
		"-hide_banner",
		"-loglevel", "error",
		"-ss", start_text,
		"-t", length_text,
		"-i", path,
		"-vn",
		"-ac", channels_arg,
		"-ar", rate_arg,
	)
	if filter != "" {
		append(&args, "-filter:a", filter)
	}
	append(&args, "-f", "s16le", "-acodec", "pcm_s16le", "-")

	stdout_r, stdout_w, pipe_err := os2.pipe()
	if pipe_err != nil {
		delete(channels_arg)
		delete(rate_arg)
		if filter != "" {
			delete(filter)
		}
		delete(args)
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
	delete(channels_arg)
	delete(rate_arg)
	if filter != "" {
		delete(filter)
	}
	delete(args)
	if start_err != nil {
		sync.atomic_store(&audio.failed, true)
		sync.atomic_store(&audio.eof, true)
		return
	}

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
	for !bool(sync.atomic_load(&audio.stop)) {
		n, read_err := os2.read(stdout_r, buffer[:])
		if n > 0 {
			samples := n / 2
			frames := samples / PREVIEW_AUDIO_CHANNELS
			if frames == 0 {
				continue
			}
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
		if read_err != nil {
			break
		}
	}

	sync.lock(&audio.mutex)
	audio.has_process = false
	sync.unlock(&audio.mutex)
	state, _ := os2.process_wait(process)
	_ = os2.process_close(process)
	if !state.exited || state.exit_code != 0 {
		sync.atomic_store(&audio.failed, true)
	}
	sync.atomic_store(&audio.eof, true)
}

preview_audio_stop :: proc() {
	audio := &preview_audio
	if !bool(audio.active) && audio.worker == nil {
		return
	}
	sync.atomic_store(&audio.active, false)
	if audio.device_ready {
		ma.device_stop(&audio.device)
	}
	sync.atomic_store(&audio.stop, true)
	sync.lock(&audio.mutex)
	if audio.has_process {
		_ = os2.process_kill(audio.process)
	}
	sync.unlock(&audio.mutex)
	if audio.worker != nil {
		thread.join(audio.worker)
		thread.destroy(audio.worker)
		audio.worker = nil
	}
	sync.atomic_store(&audio.read_frame, 0)
	sync.atomic_store(&audio.write_frame, 0)
	sync.atomic_store(&audio.stop, false)
	sync.atomic_store(&audio.failed, false)
	sync.atomic_store(&audio.eof, false)
	sync.lock(&audio.mutex)
	if audio.path != "" {
		delete(audio.path)
		audio.path = ""
	}
	sync.unlock(&audio.mutex)
}

preview_audio_play :: proc(
	path: string,
	source_start, source_end, speed, output_start: f64,
	wait_for_buffer := false,
) -> bool {
	if path == "" || source_end <= source_start {
		preview_audio_stop()
		return false
	}
	if !preview_audio_device() {
		return false
	}
	preview_audio_stop()
	if preview_audio.ring == nil {
		preview_audio.ring = make([]i16, PREVIEW_AUDIO_RING_FRAMES * PREVIEW_AUDIO_CHANNELS)
	}
	sync.atomic_store(&preview_audio.read_frame, 0)
	sync.atomic_store(&preview_audio.write_frame, 0)
	sync.atomic_store(&preview_audio.stop, false)
	sync.atomic_store(&preview_audio.failed, false)
	sync.atomic_store(&preview_audio.eof, false)

	sync.lock(&preview_audio.mutex)
	preview_audio.path = fmt.aprintf("%s", path)
	preview_audio.start = source_start
	preview_audio.span = source_end - source_start
	preview_audio.speed = max(speed, 0.01)
	preview_audio.base_output = output_start
	sync.unlock(&preview_audio.mutex)

	preview_audio.worker = thread.create(preview_audio_worker)
	if preview_audio.worker == nil {
		preview_audio_stop()
		return false
	}
	preview_audio.worker.data = rawptr(&preview_audio)
	thread.start(preview_audio.worker)
	if wait_for_buffer {
		deadline := time.now()
		for preview_audio_buffered_seconds() < 0.06 &&
		    time.since(deadline) < 250 * time.Millisecond &&
		    !bool(sync.atomic_load(&preview_audio.eof)) {
			time.sleep(3 * time.Millisecond)
		}
		if preview_audio_buffered_seconds() <= 0 && bool(sync.atomic_load(&preview_audio.eof)) {
			preview_audio_stop()
			return false
		}
	}
	sync.atomic_store(&preview_audio.active, true)
	if ma.device_start(&preview_audio.device) != .SUCCESS {
		preview_audio_stop()
		return false
	}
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
	return preview_audio.base_output + f64(read) / PREVIEW_AUDIO_RATE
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
	if !preview_audio_play(path, 0, 1.0, 1, 0, true) {
		fmt.eprintln("audio-test: device or decode start failed")
		return
	}
	defer preview_audio_stop()

	deadline := time.now()
	for time.since(deadline) < 4 * time.Second {
		if bool(sync.atomic_load(&preview_audio.failed)) {
			fmt.eprintln("audio-test: decode failed")
			return
		}
		position := preview_audio_position()
		if position > 0.1 {
			fmt.println(
				"audio-test ok position",
				position,
				"buffered",
				preview_audio_buffered_seconds(),
			)
			return
		}
		time.sleep(10 * time.Millisecond)
	}
	fmt.eprintln("audio-test: no audio position")
}
