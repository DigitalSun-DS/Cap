package main

import "core:fmt"
import "core:mem"
import "core:os/os2"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"

import "base:runtime"

import ma "vendor:miniaudio"

import "audio_graph"
import "audio_ring"
import "audio_sink"
import "child"
import "ffmpeg"
import "preview_audio_state"
import "preview_policy"
import "settings"

PREVIEW_AUDIO_RATE :: audio_graph.RATE
PREVIEW_AUDIO_CHANNELS :: audio_ring.CHANNELS
PREVIEW_AUDIO_RING_FRAMES :: 96000
PREVIEW_AUDIO_PREBUFFER :: preview_policy.AUDIO_START.prebuffer

Preview_Audio_Track :: audio_graph.Track

Preview_Audio_Session :: struct {
	ring:           audio_ring.Ring,
	active:         b32,
	stop:           b32,
	failed:         b32,
	eof:            b32,
	worker:         ^thread.Thread,
	process:        os2.Process,
	has_process:    bool,
	tracks:         [dynamic]Preview_Audio_Track,
	speed:          f64,
	output_span:    f64,
	base_output:    f64,
	signed_latency: bool,
}

Preview_Sink :: struct {
	device:   ma.device,
	callback: audio_sink.Callback,
	user:     rawptr,
}

Preview_Audio :: struct {
	sink:        audio_sink.Port,
	device_name: string,
	sessions:    [2]Preview_Audio_Session,
	active:      int,
	pending:     int,
	mutex:       sync.Mutex,
}

preview_audio: Preview_Audio = {pending = -1}
preview_sink: Preview_Sink

preview_audio_current :: proc() -> ^Preview_Audio_Session {
	return &preview_audio.sessions[sync.atomic_load(&preview_audio.active)]
}

preview_audio_pending_session :: proc() -> ^Preview_Audio_Session {
	if preview_audio.pending < 0 || preview_audio.pending == preview_audio.active {
		return nil
	}
	return &preview_audio.sessions[preview_audio.pending]
}

preview_sink_device :: proc(sink: ^Preview_Sink) -> audio_sink.Device {
	return {
		data = rawptr(sink),
		open = preview_sink_open,
		start = preview_sink_start,
		stop = preview_sink_stop,
		close = preview_sink_close,
		position = preview_sink_position,
	}
}

preview_audio_sink :: proc() -> ^audio_sink.Port {
	port := &preview_audio.sink
	if port.device.open == nil {
		port.device = preview_sink_device(&preview_sink)
	}
	return port
}

preview_sink_open :: proc(
	data: rawptr,
	rate, channels: u32,
	callback: audio_sink.Callback,
	user: rawptr,
) -> (ok: bool, latency_frames: u64) {
	sink := cast(^Preview_Sink)data
	if sink == nil {
		return false, 0
	}
	sink.callback = callback
	sink.user = user
	config := ma.device_config_init(ma.device_type.playback)
	config.playback.format = .s16
	config.playback.channels = channels
	config.sampleRate = rate
	config.dataCallback = preview_audio_callback
	config.pUserData = data
	device_id: ma.device_id
	if id, found := audio_device_id(.Playback, settings.app_settings.output_device); found {
		device_id = id
		config.playback.pDeviceID = &device_id
	} else if settings.app_settings.output_device != "" {
		fmt.eprintln("preview audio: output device not found, using default:", settings.app_settings.output_device)
	}
	result := ma.device_init(audio_context(), &config, &sink.device)
	if result != .SUCCESS {
		fmt.eprintln("preview audio: device init failed:", result)
		return false, 0
	}
	return true,
		u64(sink.device.playback.internalPeriodSizeInFrames) *
		u64(max(sink.device.playback.internalPeriods, 1))
}

preview_sink_start :: proc(data: rawptr) -> bool {
	sink := cast(^Preview_Sink)data
	if sink == nil {
		return false
	}
	return ma.device_start(&sink.device) == .SUCCESS
}

preview_sink_stop :: proc(data: rawptr) {
	sink := cast(^Preview_Sink)data
	if sink == nil {
		return
	}
	ma.device_stop(&sink.device)
}

preview_sink_close :: proc(data: rawptr) {
	sink := cast(^Preview_Sink)data
	if sink == nil {
		return
	}
	ma.device_uninit(&sink.device)
}

preview_sink_position :: proc(data: rawptr) -> u64 {
	_ = data
	return audio_ring.read_position(&preview_audio_current().ring)
}

preview_audio_callback :: proc "c" (device: ^ma.device, output, _: rawptr, frame_count: u32) {
	context = runtime.default_context()
	sink := cast(^Preview_Sink)device.pUserData
	if sink == nil || sink.callback == nil || output == nil || frame_count == 0 {
		return
	}
	sink.callback(sink.user, cast([^]i16)output, device.playback.channels, frame_count)
}

preview_audio_fill :: proc "c" (user: rawptr, output: [^]i16, channels: u32, frames: u32) {
	context = runtime.default_context()
	audio := cast(^Preview_Audio)user
	if audio == nil || output == nil || frames == 0 {
		return
	}
	session := &audio.sessions[sync.atomic_load(&audio.active)]
	if session.ring.frames == 0 {
		return
	}
	if !bool(sync.atomic_load(&session.active)) {
		mem.set(rawptr(output), 0, int(frames) * int(channels) * 2)
		return
	}
	samples := output[: int(frames) * int(channels)]
	_, _ = audio_ring.read_into(&session.ring, samples)
}

preview_audio_device :: proc() -> bool {
	port := preview_audio_sink()
	if port.opened {
		return true
	}
	if port.failed {
		return false
	}
	opened := audio_sink.open(
		port,
		PREVIEW_AUDIO_RATE,
		PREVIEW_AUDIO_CHANNELS,
		preview_audio_fill,
		rawptr(&preview_audio),
	)
	if opened {
		preview_audio.device_name = strings.clone(settings.app_settings.output_device)
	}
	return opened
}

preview_audio_refresh_device :: proc() {
	port := preview_audio_sink()
	if port.failed {
		audio_sink.reset(port)
		if preview_audio.device_name != "" {
			delete(preview_audio.device_name)
			preview_audio.device_name = ""
		}
		return
	}
	if port.opened && preview_audio.device_name != settings.app_settings.output_device {
		audio_sink.reset(port)
		delete(preview_audio.device_name)
		preview_audio.device_name = ""
	}
}

preview_audio_worker :: proc(t: ^thread.Thread) {
	context = runtime.default_context()
	session := cast(^Preview_Audio_Session)t.data
	if session == nil {
		return
	}
	diag_log("audio_worker start")

	sync.lock(&preview_audio.mutex)
	tracks := session.tracks[:]
	speed := session.speed
	output_span := session.output_span
	sync.unlock(&preview_audio.mutex)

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
		sync.atomic_store(&session.failed, true)
		sync.atomic_store(&session.eof, true)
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

	append(&args, ffmpeg.ffmpeg_path(), "-hide_banner", "-loglevel", "error")
	for index in valid[:valid_count] {
		track := tracks[index]
		start := fmt.aprintf("%.6f", max(track.start, 0))
		span := fmt.aprintf("%.6f", track.span)
		append(&owned, start, span)
		append(&args, "-ss", start, "-t", span, "-i", track.path)
	}

	tempo := audio_graph.filter(speed)
	defer if tempo != "" {
		delete(tempo)
	}
	graph := audio_graph.graph(tracks, valid[:valid_count], tempo, output_span)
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

	pipe, started, start_err := child.spawn(args[:])
	if !started {
		diag_log("audio_worker process start failed: %s", start_err)
		delete(start_err)
		sync.atomic_store(&session.failed, true)
		sync.atomic_store(&session.eof, true)
		return
	}
	defer child.close(&pipe)
	diag_log("audio_worker ffmpeg started pid=%d", pipe.process.pid)

	sync.lock(&preview_audio.mutex)
	session.process = pipe.process
	session.has_process = true
	should_stop := bool(sync.atomic_load(&session.stop))
	sync.unlock(&preview_audio.mutex)
	if should_stop {
		child.kill(&pipe)
	}

	buffer: [16384]u8
	for !bool(sync.atomic_load(&session.stop)) {
		has_data, exited := child.poll(&pipe)
		if exited {
			diag_log("audio_worker child exited")
			break
		}
		if !has_data {
			time.sleep(1 * time.Millisecond)
			continue
		}
		n, read_ok := child.read(&pipe, buffer[:])
		if n > 0 {
			samples := n / 2
			frames := samples / PREVIEW_AUDIO_CHANNELS
			if frames > 0 {
				source := cast([^]i16)rawptr(&buffer[0])
				interleaved := source[: frames * PREVIEW_AUDIO_CHANNELS]
				written := 0
				for written < frames && !bool(sync.atomic_load(&session.stop)) {
					written += audio_ring.write(&session.ring, interleaved[written * PREVIEW_AUDIO_CHANNELS:])
					if written < frames {
						time.sleep(2 * time.Millisecond)
					}
				}
			}
		}
		if !read_ok {
			diag_log("audio_worker read stopped")
			break
		}
	}
	diag_log("audio_worker loop exit stop=%v", bool(sync.atomic_load(&session.stop)))

	state, wait_err := child.wait(&pipe, 2 * time.Second)
	if wait_err == os2.General_Error.Timeout {
		diag_log("audio_worker process wait timed out; killing pid=%d", pipe.process.pid)
		child.kill(&pipe)
		state, wait_err = child.wait(&pipe)
	}
	sync.lock(&preview_audio.mutex)
	session.has_process = false
	sync.unlock(&preview_audio.mutex)
	diag_log(
		"audio_worker finish exited=%v code=%d err=%v stop=%v",
		state.exited,
		state.exit_code,
		wait_err,
		bool(sync.atomic_load(&session.stop)),
	)
	if wait_err != nil || !state.exited || state.exit_code != 0 {
		sync.atomic_store(&session.failed, true)
	}
	sync.atomic_store(&session.eof, true)
	diag_log("audio_worker exit")
}

preview_audio_session_begin :: proc(
	session: ^Preview_Audio_Session,
	tracks: []Preview_Audio_Track,
	speed, output_start, output_span: f64,
) -> bool {
	sync.lock(&preview_audio.mutex)
	for track in tracks {
		if track.path == "" {
			continue
		}
		append(
			&session.tracks,
			Preview_Audio_Track {
				path = strings.clone(track.path),
				start = track.start,
				span = track.span,
				delay = track.delay,
				gain = track.gain,
			},
		)
	}
	session.speed = max(speed, 0.01)
	session.output_span = output_span
	session.base_output = output_start
	session.signed_latency = false
	sync.unlock(&preview_audio.mutex)

	if !audio_ring.init(&session.ring, PREVIEW_AUDIO_RING_FRAMES) {
		preview_audio_session_stop(session)
		return false
	}
	sync.atomic_store(&session.stop, false)
	sync.atomic_store(&session.failed, false)
	sync.atomic_store(&session.eof, false)
	sync.atomic_store(&session.active, false)
	session.worker = thread.create(preview_audio_worker)
	if session.worker == nil {
		preview_audio_session_stop(session)
		return false
	}
	session.worker.data = rawptr(session)
	thread.start(session.worker)
	return true
}

preview_audio_session_stop :: proc(session: ^Preview_Audio_Session) {
	if session.worker == nil && session.ring.frames == 0 && len(session.tracks) == 0 &&
	   !session.has_process {
		return
	}
	sync.atomic_store(&session.stop, true)
	sync.lock(&preview_audio.mutex)
	if session.has_process {
		_ = os2.process_kill(session.process)
	}
	sync.unlock(&preview_audio.mutex)
	if session.worker != nil {
		thread.join(session.worker)
		thread.destroy(session.worker)
		session.worker = nil
	}
	audio_ring.reset(&session.ring)
	sync.atomic_store(&session.stop, false)
	sync.atomic_store(&session.failed, false)
	sync.atomic_store(&session.eof, false)
	sync.atomic_store(&session.active, false)
	sync.lock(&preview_audio.mutex)
	for &track in session.tracks {
		delete(track.path)
	}
	delete(session.tracks)
	session.tracks = nil
	session.speed = 0
	session.output_span = 0
	session.base_output = 0
	sync.unlock(&preview_audio.mutex)
}

preview_audio_session_stop_async :: proc(session: ^Preview_Audio_Session) {
	sync.atomic_store(&session.stop, true)
	sync.lock(&preview_audio.mutex)
	if session.has_process {
		_ = os2.process_kill(session.process)
	}
	sync.unlock(&preview_audio.mutex)
}

preview_audio_stop :: proc() {
	audio := &preview_audio
	port := preview_audio_sink()
	current := preview_audio_current()
	current_busy := bool(sync.atomic_load(&current.active)) || current.worker != nil ||
		len(current.tracks) > 0
	pending := preview_audio_pending_session()
	pending_busy := pending != nil && (pending.worker != nil || len(pending.tracks) > 0)
	other := &audio.sessions[1 - audio.active]
	other_busy := other.worker != nil
	if !current_busy && !pending_busy && !other_busy && !port.running {
		return
	}
	diag_mark_stage(.Audio_Stop)
	diag_log(
		"audio_stop entry active=%v worker=%v deviceRunning=%v currentTracks=%d pending=%d",
		bool(sync.atomic_load(&current.active)),
		current.worker != nil,
		port.running,
		len(current.tracks),
		audio.pending,
	)
	stop_start := time.tick_now()
	sync.atomic_store(&current.active, false)
	if pending != nil {
		sync.atomic_store(&pending.active, false)
	}
	if port.running {
		diag_mark_stage(.Audio_Stop_Device)
		device_start := time.tick_now()
		audio_sink.stop(port)
		diag_log(
			"audio_stop device stopped in %.1f ms",
			time.duration_milliseconds(time.tick_since(device_start)),
		)
	}
	diag_mark_stage(.Audio_Stop_Kill)
	diag_mark_stage(.Audio_Stop_Join)
	diag_log("audio_stop joining workers")
	preview_audio_session_stop(&audio.sessions[0])
	preview_audio_session_stop(&audio.sessions[1])
	audio.pending = -1
	diag_log("audio_stop workers joined")
	cut_timing_span("audio.stop", stop_start)
	diag_log(
		"audio_stop done in %.1f ms",
		time.duration_milliseconds(time.tick_since(stop_start)),
	)
}

preview_audio_cancel_pending :: proc() {
	audio := &preview_audio
	if pending := preview_audio_pending_session(); pending != nil {
		sync.atomic_store(&pending.active, false)
		preview_audio_session_stop(pending)
	}
	audio.pending = -1
}

preview_audio_prepare :: proc(
	tracks: []Preview_Audio_Track,
	speed, output_start, output_span: f64,
) -> bool {
	if len(tracks) == 0 || output_span <= 0 {
		return false
	}
	cut_timing_mark(
		"audio.prepare.start active=%d currentActive=%v pending=%d",
		preview_audio.active,
		bool(sync.atomic_load(&preview_audio_current().active)),
		preview_audio.pending,
	)
	preview_audio_cancel_pending()
	preview_audio_refresh_device()
	if !preview_audio_device() {
		return false
	}
	slot, slot_ok := preview_audio_state.inactive_slot(preview_audio.active)
	if !slot_ok {
		return false
	}
	preview_audio_session_stop(&preview_audio.sessions[slot])
	if !preview_audio_session_begin(
		&preview_audio.sessions[slot],
		tracks,
		speed,
		output_start,
		output_span,
	) {
		preview_audio_session_stop(&preview_audio.sessions[slot])
		return false
	}
	preview_audio.pending = slot
	cut_timing_mark(
		"audio.prepared start=%.3f span=%.3f active=%d slotActive=%v",
		output_start,
		output_span,
		preview_audio.active,
		bool(sync.atomic_load(&preview_audio.sessions[slot].active)),
	)
	return true
}

preview_audio_pending_ready :: proc() -> bool {
	pending := preview_audio_pending_session()
	return pending != nil && pending.worker != nil
}

preview_audio_activate_pending :: proc(output_position: f64) -> bool {
	audio := &preview_audio
	pending := preview_audio_pending_session()
	if pending == nil {
		return false
	}
	pending_index := preview_audio.pending
	buffered := f64(audio_ring.available(&pending.ring)) / PREVIEW_AUDIO_RATE
	_, next_index, activation_ok := preview_audio_state.activate(
		sync.atomic_load(&audio.active),
		pending_index,
		pending.worker != nil,
		buffered,
		bool(sync.atomic_load(&pending.eof)),
	)
	if !activation_ok {
		return false
	}
	current := preview_audio_current()
	// The new session reports the position the listener will hear, not the
	// sample index, so the swap stays continuous with the old clock.
	pending.signed_latency = true
	sync.atomic_store(&pending.active, true)
	swap_start := time.tick_now()
	sync.atomic_store(&audio.active, next_index)
	audio.pending = -1
	sync.atomic_store(&current.active, false)
	preview_audio_session_stop_async(current)
	cut_timing_mark(
		"audio.activate at=%.3f base=%.3f buffered=%.3f",
		output_position,
		pending.base_output,
		buffered,
	)
	cut_timing_span("audio.activate.swap", swap_start)
	if audio.sink.running {
		return true
	}
	return preview_audio_start_at(output_position)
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
	current := preview_audio_current()
	if !preview_audio_session_begin(
		current,
		tracks,
		speed,
		output_start,
		output_span,
	) {
		preview_audio_stop()
		return false
	}
	diag_mark_stage(.Audio_Play_Spawn)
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
		    !bool(sync.atomic_load(&preview_audio_current().eof)) {
			time.sleep(3 * time.Millisecond)
		}
		cut_timing_mark(
			"audio.play.prebuffered %.3f s waited %.1f ms",
			preview_audio_buffered_seconds(),
			time.duration_milliseconds(time.tick_since(wait_start)),
		)
		if preview_audio_buffered_seconds() <= 0 &&
		   bool(sync.atomic_load(&preview_audio_current().eof)) {
			preview_audio_stop()
			return false
		}
		diag_log(
			"audio_play prebuffered %.3f s in %.1f ms",
			preview_audio_buffered_seconds(),
			time.duration_milliseconds(time.tick_since(wait_start)),
		)
	}
	if bool(sync.atomic_load(&preview_audio_current().failed)) {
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
	return preview_audio_start_at(preview_audio_current().base_output)
}

preview_audio_start_at :: proc(output_position: f64) -> bool {
	audio := preview_audio_current()
	start_tick := time.tick_now()
	if audio.worker == nil || bool(sync.atomic_load(&audio.failed)) {
		cut_timing_mark("audio.start_at unavailable worker=%v failed=%v", audio.worker != nil, bool(sync.atomic_load(&audio.failed)))
		return false
	}
	port := preview_audio_sink()
	if port.running {
		return true
	}
	if !bool(sync.atomic_load(&audio.active)) {
		wanted := u64(max(output_position - audio.base_output, 0) * PREVIEW_AUDIO_RATE)
		skip := audio_ring.discard(&audio.ring, wanted)
		audio.base_output += f64(skip) / PREVIEW_AUDIO_RATE
	}
	if preview_audio_buffered_seconds() <= 0 && bool(sync.atomic_load(&audio.eof)) {
		return false
	}
	sync.atomic_store(&audio.active, true)
	device_start := time.tick_now()
	if !audio_sink.start(port) {
		fmt.eprintln("preview audio: device start failed")
		diag_log("audio_start device_start failed")
		preview_audio_stop()
		return false
	}
	diag_log(
		"audio_start device started in %.1f ms",
		time.duration_milliseconds(time.tick_since(device_start)),
	)
	cut_timing_span("audio.start_at", start_tick)
	return true
}

preview_audio_buffered_seconds :: proc() -> f64 {
	return f64(audio_ring.available(&preview_audio_current().ring)) / PREVIEW_AUDIO_RATE
}

preview_audio_position :: proc() -> f64 {
	session := preview_audio_current()
	return preview_audio_state.position(
		session.base_output,
		audio_sink.position(preview_audio_sink()),
		preview_audio.sink.latency_frames,
		session.signed_latency,
		PREVIEW_AUDIO_RATE,
	)
}

preview_audio_starved_seconds :: proc() -> f64 {
	return f64(audio_ring.starved_frames(&preview_audio_current().ring)) / PREVIEW_AUDIO_RATE
}

preview_audio_eof :: proc() -> bool {
	return bool(sync.atomic_load(&preview_audio_current().eof))
}

preview_audio_active :: proc() -> bool {
	return bool(sync.atomic_load(&preview_audio_current().active)) &&
		!bool(sync.atomic_load(&preview_audio_current().failed))
}

preview_audio_shutdown :: proc() {
	preview_audio_stop()
	audio_sink.close(preview_audio_sink())
	if preview_audio.device_name != "" {
		delete(preview_audio.device_name)
		preview_audio.device_name = ""
	}
	for i in 0 ..< len(preview_audio.sessions) {
		audio_ring.clear(&preview_audio.sessions[i].ring)
	}
}

preview_audio_test :: proc(path: string) -> (ok: bool, max_error_ms: f64, buffered_s: f64) {
	if path == "" {
		return false, 0, 0
	}
	tests := [1]Preview_Audio_Track {
		{path = path, start = 0, span = 1.0, delay = 0, gain = 1},
	}
	if !preview_audio_play(tests[:], 1, 0, 1.0, true) {
		return false, 0, 0
	}
	defer preview_audio_stop()

	started := time.now()
	max_error := 0.0
	deadline := time.now()
	for time.since(deadline) < 4 * time.Second {
		if bool(sync.atomic_load(&preview_audio_current().failed)) {
			return false, max_error * 1000, 0
		}
		position := preview_audio_position()
		elapsed := time.duration_seconds(time.since(started))
		max_error = max(max_error, abs(position - elapsed))
		if position > 0.6 {
			return true, max_error * 1000, preview_audio_buffered_seconds()
		}
		time.sleep(10 * time.Millisecond)
	}
	return false, max_error * 1000, 0
}
