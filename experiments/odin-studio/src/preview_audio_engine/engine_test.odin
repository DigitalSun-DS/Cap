package preview_audio_engine

import "core:sync"
import "core:testing"
import "core:time"

import "../audio_ring"
import "../audio_sink"

PUMP_LIMIT :: 4096

Fake_Sink :: struct {
	opened:    bool,
	running:   bool,
	fail_open: bool,
	frames:    u64,
	latency:   u64,
	callback:  audio_sink.Callback,
	user:      rawptr,
}

fake_sink_open :: proc(
	data: rawptr,
	rate, channels: u32,
	callback: audio_sink.Callback,
	user: rawptr,
) -> (ok: bool, latency_frames: u64) {
	sink := cast(^Fake_Sink)data
	if sink == nil || sink.fail_open {
		return false, 0
	}
	sink.callback = callback
	sink.user = user
	sink.opened = true
	return true, sink.latency
}

fake_sink_start :: proc(data: rawptr) -> bool {
	sink := cast(^Fake_Sink)data
	if sink == nil {
		return false
	}
	sink.running = true
	return true
}

fake_sink_stop :: proc(data: rawptr) {
	sink := cast(^Fake_Sink)data
	if sink != nil {
		sink.running = false
	}
}

fake_sink_close :: proc(data: rawptr) {
	sink := cast(^Fake_Sink)data
	if sink != nil {
		sink.opened = false
		sink.running = false
	}
}

fake_sink_position :: proc(data: rawptr) -> u64 {
	sink := cast(^Fake_Sink)data
	if sink == nil {
		return 0
	}
	return sink.frames
}

fake_device :: proc(sink: ^Fake_Sink) -> audio_sink.Device {
	return {
		data = rawptr(sink),
		open = fake_sink_open,
		start = fake_sink_start,
		stop = fake_sink_stop,
		close = fake_sink_close,
		position = fake_sink_position,
	}
}

drain :: proc(sink: ^Fake_Sink, frames: u32) {
	if !sink.running || sink.callback == nil {
		return
	}
	buffer: [960 * CHANNELS]i16
	count := min(int(frames), len(buffer) / CHANNELS)
	sink.callback(sink.user, &buffer[0], CHANNELS, u32(count))
	sink.frames += u64(count)
}

Fake_Reader :: struct {
	spawned:    int,
	killed:     int,
	closed:     int,
	reads:      int,
	data_reads: int,
	fail_spawn: bool,
	block:      bool,
	stopped:    bool,
}

Fake_Control :: struct {
	readers:    [4]Fake_Reader,
	index:      int,
	data_reads: int,
	fail_spawn: bool,
	block:      bool,
}

fake_make :: proc(data: rawptr) -> Reader {
	control := cast(^Fake_Control)data
	if control == nil || control.index >= len(control.readers) {
		return {}
	}
	reader := &control.readers[control.index]
	control.index += 1
	reader^ = {
		data_reads = control.data_reads,
		fail_spawn = control.fail_spawn,
		block      = control.block,
	}
	return {
		data = rawptr(reader),
		spawn = fake_spawn,
		poll = fake_poll,
		read = fake_read,
		kill = fake_kill,
		wait = fake_wait,
		close = fake_close,
	}
}

fake_factory :: proc(control: ^Fake_Control) -> Reader_Factory {
	return {data = rawptr(control), make = fake_make}
}

fake_spawn :: proc(data: rawptr, tracks: []Track, speed, output_span: f64) -> bool {
	reader := cast(^Fake_Reader)data
	reader.spawned += 1
	return !reader.fail_spawn
}

fake_poll :: proc(data: rawptr) -> (has_data, exited: bool) {
	reader := cast(^Fake_Reader)data
	if reader.block && !reader.stopped {
		return false, false
	}
	if reader.reads >= reader.data_reads {
		return false, true
	}
	return true, false
}

fake_read :: proc(data: rawptr, dst: []u8) -> (n: int, ok: bool) {
	reader := cast(^Fake_Reader)data
	if reader.reads >= reader.data_reads {
		return 0, false
	}
	reader.reads += 1
	n = min(len(dst), 960 * CHANNELS * 2)
	samples := cast([^]i16)rawptr(&dst[0])
	for index in 0 ..< n / 2 {
		samples[index] = 1000
	}
	return n, true
}

fake_kill :: proc(data: rawptr) {
	reader := cast(^Fake_Reader)data
	reader.stopped = true
	reader.killed += 1
}

fake_wait :: proc(data: rawptr, timeout: time.Duration) -> (exited: bool, code: int) {
	reader := cast(^Fake_Reader)data
	if reader.stopped || reader.reads >= reader.data_reads {
		return true, reader.stopped ? 1 : 0
	}
	return false, 0
}

fake_close :: proc(data: rawptr) {
	reader := cast(^Fake_Reader)data
	reader.closed += 1
}

pump_until_buffered :: proc(engine: ^Engine, seconds: f64) -> bool {
	session := current(engine)
	for _ in 0 ..< PUMP_LIMIT {
		if buffered_seconds(engine) >= seconds {
			return true
		}
		if step(session) == .Finished {
			finish_session(session)
			break
		}
	}
	return buffered_seconds(engine) >= seconds
}

pump_pending_until_buffered :: proc(engine: ^Engine, seconds: f64) -> bool {
	session := pending_session(engine)
	if session == nil {
		return false
	}
	for _ in 0 ..< PUMP_LIMIT {
		if pending_buffered(engine) >= seconds {
			return true
		}
		if step(session) == .Finished {
			finish_session(session)
			break
		}
	}
	return pending_buffered(engine) >= seconds
}

pump_steps :: proc(session: ^Session) -> Reader_Step {
	for _ in 0 ..< PUMP_LIMIT {
		result := step(session)
		if result != .Progress {
			return result
		}
	}
	return .Progress
}

tone_track :: proc(path: string, start, span: f64) -> Track {
	return {path = path, start = start, span = span, gain = 1}
}

@(test)
test_play_fills_and_starts :: proc(t: ^testing.T) {
	control := Fake_Control{data_reads = 10000}
	sink: Fake_Sink
	engine: Engine
	init_manual(&engine, fake_factory(&control), fake_device(&sink))
	defer shutdown(&engine)

	tracks := [1]Track{tone_track("tone.wav", 0, 1)}
	testing.expect(t, play(&engine, tracks[:], 1, 0, 1.0, false, true), "the session starts")
	testing.expect(t, sink.opened, "the device opened")
	testing.expect(t, pump_until_buffered(&engine, 0.02), "the steps filled the ring")
	testing.expect(t, active(&engine), "the session is active")
	testing.expect(t, !current_failed(&engine), "the session did not fail")

	drain(&sink, 960)
	testing.expect(t, position(&engine) > 0.009, "the position advances with the device")
	testing.expect(t, starved_seconds(&engine) == 0, "the ring did not starve")
}

@(test)
test_play_waits_for_prebuffer :: proc(t: ^testing.T) {
	control := Fake_Control{data_reads = 10000}
	sink: Fake_Sink
	engine: Engine
	init_manual(&engine, fake_factory(&control), fake_device(&sink))
	defer shutdown(&engine)

	tracks := [1]Track{tone_track("tone.wav", 0, 1)}
	testing.expect(t, play(&engine, tracks[:], 1, 0, 1.0, true, false), "the session prebuffers")
	testing.expectf(
		t,
		buffered_seconds(&engine) >= PREBUFFER,
		"the prebuffer gate was met: buffered=%v prebuffer=%v",
		buffered_seconds(&engine),
		PREBUFFER,
	)
	testing.expect(t, !sink.running, "the device did not start early")
	testing.expect(t, !active(&engine), "the session is not active before the device starts")
	testing.expect(t, start(&engine), "the device starts")
	testing.expect(t, sink.running, "the device is running")
}

@(test)
test_prepare_activates_the_inactive_slot :: proc(t: ^testing.T) {
	control := Fake_Control{data_reads = 10000}
	sink: Fake_Sink
	engine: Engine
	init_manual(&engine, fake_factory(&control), fake_device(&sink))
	defer shutdown(&engine)

	first := [1]Track{tone_track("a.wav", 0, 1)}
	testing.expect(t, play(&engine, first[:], 1, 0, 1.0, true, true), "the first session plays")
	testing.expect(t, pump_until_buffered(&engine, 0.02), "the first session buffered")

	second := [1]Track{tone_track("b.wav", 0, 1)}
	testing.expect(t, prepare(&engine, second[:], 1, 0.5, 0.5), "the second session prepares")
	testing.expect(t, bool(sync.atomic_load(&engine.sessions[1].opened)), "the pending reader is open")
	testing.expect(t, pump_pending_until_buffered(&engine, 0.02), "the pending session buffered")
	testing.expect(t, pending_ready(&engine), "the buffered pending session is ready")
	testing.expect(t, activate_pending(&engine, 0.5), "the pending session activates")
	testing.expect(t, sync.atomic_load(&engine.active) == 1, "the active slot swapped")
	testing.expect(t, engine.pending == NONE, "the pending slot is cleared")
	testing.expect(t, sink.running, "the device stayed running")
	testing.expect(t, control.readers[0].killed > 0, "the old reader was stopped")

	stop(&engine)
	testing.expect(t, control.readers[0].closed == 1, "the old reader closed")
}

@(test)
test_stop_releases_both_slots :: proc(t: ^testing.T) {
	control := Fake_Control{data_reads = 10000}
	sink: Fake_Sink
	engine: Engine
	init_manual(&engine, fake_factory(&control), fake_device(&sink))
	defer shutdown(&engine)

	tracks := [1]Track{tone_track("tone.wav", 0, 1)}
	testing.expect(t, play(&engine, tracks[:], 1, 0, 1.0, false, true), "the session starts")
	testing.expect(t, pump_until_buffered(&engine, 0.02), "the session buffered")
	stop(&engine)

	testing.expect(t, !sink.running, "the device stopped")
	testing.expect(t, engine.sessions[0].worker == nil, "the worker joined")
	testing.expect(t, !bool(sync.atomic_load(&engine.sessions[0].opened)), "the reader closed")
	testing.expect(t, len(engine.sessions[0].tracks) == 0, "the tracks were freed")
	testing.expect(t, control.readers[0].closed == 1, "the reader closed")
	testing.expect(t, !active(&engine), "the session is inactive")
}

@(test)
test_spawn_failure_stops_the_session :: proc(t: ^testing.T) {
	control := Fake_Control{data_reads = 10, fail_spawn = true}
	sink: Fake_Sink
	engine: Engine
	init_manual(&engine, fake_factory(&control), fake_device(&sink))
	defer shutdown(&engine)

	tracks := [1]Track{tone_track("tone.wav", 0, 1)}
	testing.expect(t, !play(&engine, tracks[:], 1, 0, 1.0, true, true), "a failed spawn fails play")
	testing.expect(t, !active(&engine), "a failed spawn is not active")
	testing.expect(t, control.readers[0].spawned == 1, "the worker tried to spawn")
	testing.expect(t, control.readers[0].closed == 1, "the reader was closed")
}

@(test)
test_start_at_discards_to_the_position :: proc(t: ^testing.T) {
	control := Fake_Control{data_reads = 10000}
	sink: Fake_Sink
	engine: Engine
	init_manual(&engine, fake_factory(&control), fake_device(&sink))
	defer shutdown(&engine)

	tracks := [1]Track{tone_track("tone.wav", 0, 2)}
	testing.expect(t, play(&engine, tracks[:], 1, 0, 2.0, true, false), "the session prebuffers")
	testing.expect(t, pump_until_buffered(&engine, 0.6), "the ring has enough audio")
	testing.expect(t, start_at(&engine, 0.5), "the session starts at the position")

	session := current(&engine)
	discarded := f64(audio_ring.read_position(&session.ring)) / RATE
	sink.frames = audio_ring.read_position(&session.ring)
	testing.expect(t, abs(discarded - 0.5) < 1e-9, "the discard skipped half a second")
	expect_near(t, session.base_output, 0, "the base output stays at the session start")
	expect_near(
		t,
		position(&engine),
		discarded - f64(engine.sink.latency_frames) / RATE,
		"the discarded frames map the start position",
	)
	testing.expect(t, buffered_seconds(&engine) < 1.8, "the discarded audio left the ring")
	testing.expect(t, sink.running, "the device started")
}

@(test)
test_activate_requires_a_buffer :: proc(t: ^testing.T) {
	control := Fake_Control{data_reads = 10, block = true}
	sink: Fake_Sink
	engine: Engine
	init_manual(&engine, fake_factory(&control), fake_device(&sink))
	defer shutdown(&engine)

	first := [1]Track{tone_track("a.wav", 0, 1)}
	testing.expect(t, play(&engine, first[:], 1, 0, 1.0, false, false), "the first session begins")
	second := [1]Track{tone_track("b.wav", 0, 1)}
	testing.expect(t, prepare(&engine, second[:], 1, 0.5, 0.5), "the second session prepares")
	testing.expect(t, !pending_ready(&engine), "an opened empty session is not ready")
	testing.expect(t, !activate_pending(&engine, 0.5), "an empty pending session cannot activate")
	testing.expect(t, sync.atomic_load(&engine.active) == 0, "the active slot did not swap")
	testing.expect(t, engine.pending == 1, "the pending slot is kept")
}

@(test)
test_pending_readiness_matches_activation :: proc(t: ^testing.T) {
	control := Fake_Control{data_reads = 10000, block = true}
	sink: Fake_Sink
	engine: Engine
	init_manual(&engine, fake_factory(&control), fake_device(&sink))
	defer shutdown(&engine)

	first := [1]Track{tone_track("a.wav", 0, 1)}
	testing.expect(t, play(&engine, first[:], 1, 0, 1.0, false, false), "the first session begins")
	second := [1]Track{tone_track("b.wav", 0, 1)}
	testing.expect(t, prepare(&engine, second[:], 1, 0.5, 0.5), "the second session prepares")
	pending := pending_session(&engine)
	if !testing.expect(t, pending != nil, "the pending session exists") {
		return
	}
	testing.expect(t, bool(sync.atomic_load(&pending.opened)), "the pending reader opened")
	testing.expect(t, pending_buffered(&engine) == 0, "the pending ring is empty")
	testing.expect(t, !pending_ready(&engine), "an opened empty session is not ready")
	testing.expect(t, !activate_pending(&engine, 0.5), "an opened empty session cannot activate")
	testing.expect(t, sync.atomic_load(&engine.active) == 0, "the active slot did not swap")
	testing.expect(t, engine.pending == 1, "the pending slot is kept")

	control.readers[1].block = false
	testing.expect(
		t,
		pump_pending_until_buffered(&engine, MIN_ACTIVATION_BUFFERED * 2),
		"the pending session buffered",
	)
	testing.expect(t, pending_ready(&engine), "a buffered pending session is ready")
	testing.expect(t, activate_pending(&engine, 0.5), "a buffered pending session activates")
	testing.expect(t, sync.atomic_load(&engine.active) == 1, "the active slot swapped")
	testing.expect(t, engine.pending == NONE, "the pending slot is cleared")
}

@(test)
test_pending_readiness_accepts_eof :: proc(t: ^testing.T) {
	control := Fake_Control{data_reads = 10000}
	sink: Fake_Sink
	engine: Engine
	init_manual(&engine, fake_factory(&control), fake_device(&sink))
	defer shutdown(&engine)

	first := [1]Track{tone_track("a.wav", 0, 1)}
	testing.expect(t, play(&engine, first[:], 1, 0, 1.0, false, true), "the first session plays")
	testing.expect(t, pump_until_buffered(&engine, 0.02), "the first session buffered")

	control.data_reads = 0
	second := [1]Track{tone_track("b.wav", 0, 1)}
	testing.expect(t, prepare(&engine, second[:], 1, 0.5, 0.5), "the second session prepares")
	pending := pending_session(&engine)
	if !testing.expect(t, pending != nil, "the pending session exists") {
		return
	}
	testing.expect(t, pump_steps(pending) == .Finished, "the empty reader finishes")
	finish_session(pending)
	testing.expect(t, bool(sync.atomic_load(&pending.eof)), "the pending session reached eof")
	testing.expect(t, pending_buffered(&engine) == 0, "the pending ring is still empty")
	testing.expect(t, pending_ready(&engine), "eof makes an empty session ready")
	testing.expect(t, activate_pending(&engine, 0.5), "an eof-ready session activates")
	testing.expect(t, sync.atomic_load(&engine.active) == 1, "the active slot swapped")
}

@(test)
test_cancel_pending_stops_the_pending_worker :: proc(t: ^testing.T) {
	control := Fake_Control{data_reads = 10000}
	sink: Fake_Sink
	engine: Engine
	init_manual(&engine, fake_factory(&control), fake_device(&sink))
	defer shutdown(&engine)

	first := [1]Track{tone_track("a.wav", 0, 1)}
	testing.expect(t, play(&engine, first[:], 1, 0, 1.0, false, false), "the first session begins")
	second := [1]Track{tone_track("b.wav", 0, 1)}
	testing.expect(t, prepare(&engine, second[:], 1, 0.5, 0.5), "the second session prepares")
	cancel_pending(&engine)

	testing.expect(t, engine.pending == NONE, "the pending slot is cleared")
	testing.expect(t, engine.sessions[1].worker == nil, "the pending worker joined")
	testing.expect(t, !bool(sync.atomic_load(&engine.sessions[1].opened)), "the pending reader closed")
	testing.expect(t, control.readers[1].closed == 1, "the pending reader closed")
	testing.expect(t, sync.atomic_load(&engine.active) == 0, "the active slot did not move")
}

@(test)
test_device_open_failure_is_recoverable :: proc(t: ^testing.T) {
	control := Fake_Control{data_reads = 10000}
	sink := Fake_Sink{fail_open = true}
	engine: Engine
	init_manual(&engine, fake_factory(&control), fake_device(&sink))
	defer shutdown(&engine)

	tracks := [1]Track{tone_track("tone.wav", 0, 1)}
	testing.expect(t, !play(&engine, tracks[:], 1, 0, 1.0, false, true), "a failed device open fails play")
	testing.expect(t, engine.sink.failed, "the sink is latched")

	audio_sink.reset(&engine.sink)
	sink.fail_open = false
	testing.expect(t, play(&engine, tracks[:], 1, 0, 1.0, true, true), "the session recovers")
	testing.expect(t, pump_until_buffered(&engine, 0.02), "the recovered session buffered")
}

@(test)
test_position_subtracts_device_latency :: proc(t: ^testing.T) {
	control := Fake_Control{data_reads = 10000}
	sink := Fake_Sink{latency = 4800}
	engine: Engine
	init_manual(&engine, fake_factory(&control), fake_device(&sink))
	defer shutdown(&engine)

	tracks := [1]Track{tone_track("tone.wav", 0, 2)}
	testing.expect(t, play(&engine, tracks[:], 1, 0, 2.0, true, false), "the session prebuffers")
	sink.frames = 48000 + 4800
	expect_near(t, position(&engine), 1.0, "the position removes the device latency")
}

@(test)
test_empty_tracks_stop :: proc(t: ^testing.T) {
	control := Fake_Control{data_reads = 10000}
	sink: Fake_Sink
	engine: Engine
	init_manual(&engine, fake_factory(&control), fake_device(&sink))
	defer shutdown(&engine)

	testing.expect(t, !play(&engine, nil, 1, 0, 1.0, false, true), "no tracks fails play")
	testing.expect(t, !sink.running, "the device did not start")
}

@(test)
test_full_ring_idles_until_drained :: proc(t: ^testing.T) {
	control := Fake_Control{data_reads = 10000}
	sink: Fake_Sink
	engine: Engine
	init_manual(&engine, fake_factory(&control), fake_device(&sink), RATE)
	defer shutdown(&engine)

	tracks := [1]Track{tone_track("tone.wav", 0, 2)}
	testing.expect(t, play(&engine, tracks[:], 1, 0, 2.0, false, false), "the session begins")
	session := current(&engine)
	testing.expect(t, pump_steps(session) == .Idle, "a full ring reports idle")
	testing.expectf(
		t,
		audio_ring.available(&session.ring) == session.ring.frames,
		"the ring is full: %d of %d",
		audio_ring.available(&session.ring),
		session.ring.frames,
	)
	testing.expect(t, step(session) == .Idle, "a step stays idle with no room")

	buffer: [480 * CHANNELS]i16
	frames_read, missing := audio_ring.read_into(&session.ring, buffer[:])
	testing.expect(t, frames_read == 480 && missing == 0, "the drained frames were buffered")
	testing.expect(t, step(session) == .Progress, "a drained ring resumes the pending chunk")
	testing.expect(
		t,
		audio_ring.available(&session.ring) == session.ring.frames,
		"the pending chunk refilled the drained space",
	)
}

@(test)
test_eof_finishes_and_latches :: proc(t: ^testing.T) {
	control := Fake_Control{data_reads = 2}
	sink: Fake_Sink
	engine: Engine
	init_manual(&engine, fake_factory(&control), fake_device(&sink))
	defer shutdown(&engine)

	tracks := [1]Track{tone_track("tone.wav", 0, 1)}
	testing.expect(t, play(&engine, tracks[:], 1, 0, 1.0, false, false), "the session begins")
	session := current(&engine)
	testing.expect(t, pump_steps(session) == .Finished, "eof finishes the step")
	testing.expect(t, !bool(sync.atomic_load(&session.eof)), "the step alone does not latch eof")
	finish_session(session)
	testing.expect(t, bool(sync.atomic_load(&session.eof)), "finishing latches eof")
	testing.expect(t, !bool(sync.atomic_load(&session.failed)), "a clean eof is not a failure")
	testing.expect(
		t,
		audio_ring.available(&session.ring) == 2 * 960,
		"both chunks before eof were buffered",
	)
}
