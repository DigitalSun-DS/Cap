package preview_audio_engine

import "core:mem"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"

import "base:runtime"

import "../audio_graph"
import "../audio_ring"
import "../audio_sink"
import "../playback_engine"

SUITE_PATH :: "src/preview_audio_engine"

RATE :: audio_graph.RATE
CHANNELS :: audio_ring.CHANNELS
DEFAULT_RING_FRAMES :: 96000
PREBUFFER :: playback_engine.AUDIO_START.prebuffer
PREBUFFER_WAIT :: 700 * time.Millisecond

Track :: audio_graph.Track

Reader :: struct {
	data:  rawptr,
	spawn: proc(data: rawptr, tracks: []Track, speed, output_span: f64) -> bool,
	poll:  proc(data: rawptr) -> (has_data, exited: bool),
	read:  proc(data: rawptr, dst: []u8) -> (n: int, ok: bool),
	kill:  proc(data: rawptr),
	wait:  proc(data: rawptr, timeout: time.Duration) -> (exited: bool, code: int),
	close: proc(data: rawptr),
}

Reader_Factory :: struct {
	data: rawptr,
	make: proc(data: rawptr) -> Reader,
}

Session :: struct {
	engine:         ^Engine,
	ring:           audio_ring.Ring,
	active:         b32,
	stop:           b32,
	failed:         b32,
	eof:            b32,
	started:        b32,
	worker:         ^thread.Thread,
	reader:         Reader,
	tracks:         [dynamic]Track,
	speed:          f64,
	output_span:    f64,
	base_output:    f64,
	signed_latency: bool,
}

Engine :: struct {
	sink:        audio_sink.Port,
	sessions:    [SLOTS]Session,
	active:      int,
	pending:     int,
	mutex:       sync.Mutex,
	factory:     Reader_Factory,
	ring_frames: int,
}

init :: proc(
	engine: ^Engine,
	factory: Reader_Factory,
	device: audio_sink.Device,
	ring_frames := DEFAULT_RING_FRAMES,
) {
	// Sessions keep a back-pointer to the engine; the engine must stay addressable after init.
	engine.pending = NONE
	engine.factory = factory
	engine.ring_frames = max(ring_frames, RATE)
	engine.sink.device = device
	for &session in engine.sessions {
		session.engine = engine
	}
}

shutdown :: proc(engine: ^Engine) {
	stop(engine)
	for &session in engine.sessions {
		audio_ring.clear(&session.ring)
	}
	audio_sink.close(&engine.sink)
}

sink :: proc(engine: ^Engine) -> ^audio_sink.Port {
	return &engine.sink
}

current :: proc(engine: ^Engine) -> ^Session {
	return &engine.sessions[sync.atomic_load(&engine.active)]
}

pending_session :: proc(engine: ^Engine) -> ^Session {
	if engine.pending == NONE || engine.pending == sync.atomic_load(&engine.active) {
		return nil
	}
	return &engine.sessions[engine.pending]
}

fill :: proc "c" (user: rawptr, output: [^]i16, channels: u32, frames: u32) {
	context = runtime.default_context()
	engine := cast(^Engine)user
	if engine == nil || output == nil || frames == 0 {
		return
	}
	session := &engine.sessions[sync.atomic_load(&engine.active)]
	if session.ring.frames == 0 {
		return
	}
	if !bool(sync.atomic_load(&session.active)) {
		zero_fill(output, channels, frames)
		return
	}
	samples := output[: int(frames) * int(channels)]
	_, _ = audio_ring.read_into(&session.ring, samples)
}

zero_fill :: proc(output: [^]i16, channels, frames: u32) {
	mem.set(rawptr(output), 0, int(frames) * int(channels) * 2)
}

open_device :: proc(engine: ^Engine) -> bool {
	return audio_sink.open(&engine.sink, RATE, CHANNELS, fill, rawptr(engine))
}

begin :: proc(
	engine: ^Engine,
	session: ^Session,
	tracks: []Track,
	speed, output_start, output_span: f64,
) -> bool {
	sync.lock(&engine.mutex)
	for track in tracks {
		if track.path == "" {
			continue
		}
		append(
			&session.tracks,
			Track {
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
	sync.unlock(&engine.mutex)

	if !audio_ring.init(&session.ring, engine.ring_frames) {
		session_stop(engine, session)
		return false
	}
	sync.atomic_store(&session.stop, false)
	sync.atomic_store(&session.failed, false)
	sync.atomic_store(&session.eof, false)
	sync.atomic_store(&session.active, false)
	sync.atomic_store(&session.started, false)
	if engine.factory.make == nil {
		session_stop(engine, session)
		return false
	}
	session.reader = engine.factory.make(engine.factory.data)
	if session.reader.spawn == nil {
		session_stop(engine, session)
		return false
	}
	session.engine = engine
	session.worker = thread.create(worker)
	if session.worker == nil {
		session_stop(engine, session)
		return false
	}
	session.worker.data = rawptr(session)
	thread.start(session.worker)
	return true
}

worker :: proc(t: ^thread.Thread) {
	context = runtime.default_context()
	session := cast(^Session)t.data
	if session == nil || session.engine == nil {
		return
	}
	engine := session.engine

	sync.lock(&engine.mutex)
	tracks := session.tracks[:]
	speed := session.speed
	output_span := session.output_span
	sync.unlock(&engine.mutex)

	if !session.reader.spawn(session.reader.data, tracks, speed, output_span) {
		sync.atomic_store(&session.failed, true)
		sync.atomic_store(&session.eof, true)
		return
	}

	sync.lock(&engine.mutex)
	sync.atomic_store(&session.started, true)
	should_stop := bool(sync.atomic_load(&session.stop))
	sync.unlock(&engine.mutex)
	if should_stop {
		session.reader.kill(session.reader.data)
	}

	buffer: [16384]u8
	for !bool(sync.atomic_load(&session.stop)) {
		has_data, exited := session.reader.poll(session.reader.data)
		if exited {
			break
		}
		if !has_data {
			time.sleep(1 * time.Millisecond)
			continue
		}
		n, read_ok := session.reader.read(session.reader.data, buffer[:])
		if n > 0 {
			samples := n / 2
			frames := samples / CHANNELS
			if frames > 0 {
				source := cast([^]i16)rawptr(&buffer[0])
				interleaved := source[: frames * CHANNELS]
				written := 0
				for written < frames && !bool(sync.atomic_load(&session.stop)) {
					written += audio_ring.write(&session.ring, interleaved[written * CHANNELS:])
					if written < frames {
						time.sleep(2 * time.Millisecond)
					}
				}
			}
		}
		if !read_ok {
			break
		}
	}

	exited, code := session.reader.wait(session.reader.data, 2 * time.Second)
	if !exited {
		session.reader.kill(session.reader.data)
		exited, code = session.reader.wait(session.reader.data, 2 * time.Second)
	}
	sync.lock(&engine.mutex)
	sync.atomic_store(&session.started, false)
	sync.unlock(&engine.mutex)
	if !exited || code != 0 {
		sync.atomic_store(&session.failed, true)
	}
	sync.atomic_store(&session.eof, true)
}

session_stop :: proc(engine: ^Engine, session: ^Session) {
	if session.worker == nil && session.ring.frames == 0 && len(session.tracks) == 0 &&
	   session.reader.data == nil {
		return
	}
	sync.atomic_store(&session.stop, true)
	sync.lock(&engine.mutex)
	if bool(sync.atomic_load(&session.started)) && session.reader.kill != nil {
		session.reader.kill(session.reader.data)
	}
	sync.unlock(&engine.mutex)
	if session.worker != nil {
		thread.join(session.worker)
		thread.destroy(session.worker)
		session.worker = nil
	}
	if session.reader.close != nil {
		session.reader.close(session.reader.data)
	}
	session.reader = {}
	audio_ring.reset(&session.ring)
	sync.atomic_store(&session.stop, false)
	sync.atomic_store(&session.failed, false)
	sync.atomic_store(&session.eof, false)
	sync.atomic_store(&session.active, false)
	sync.atomic_store(&session.started, false)
	sync.lock(&engine.mutex)
	for &track in session.tracks {
		delete(track.path)
	}
	delete(session.tracks)
	session.tracks = nil
	session.speed = 0
	session.output_span = 0
	session.base_output = 0
	session.signed_latency = false
	sync.unlock(&engine.mutex)
}

session_stop_async :: proc(engine: ^Engine, session: ^Session) {
	sync.atomic_store(&session.stop, true)
	sync.lock(&engine.mutex)
	if bool(sync.atomic_load(&session.started)) && session.reader.kill != nil {
		session.reader.kill(session.reader.data)
	}
	sync.unlock(&engine.mutex)
}

stop :: proc(engine: ^Engine) {
	current_session := current(engine)
	pending := pending_session(engine)
	current_busy := bool(sync.atomic_load(&current_session.active)) ||
		current_session.worker != nil || len(current_session.tracks) > 0
	pending_busy := pending != nil && (pending.worker != nil || len(pending.tracks) > 0)
	other := &engine.sessions[1 - sync.atomic_load(&engine.active)]
	other_busy := other.worker != nil
	if !current_busy && !pending_busy && !other_busy && !engine.sink.running {
		return
	}
	sync.atomic_store(&current_session.active, false)
	if pending != nil {
		sync.atomic_store(&pending.active, false)
	}
	if engine.sink.running {
		audio_sink.stop(&engine.sink)
	}
	session_stop(engine, &engine.sessions[0])
	session_stop(engine, &engine.sessions[1])
	engine.pending = NONE
}

cancel_pending :: proc(engine: ^Engine) {
	if pending := pending_session(engine); pending != nil {
		sync.atomic_store(&pending.active, false)
		session_stop(engine, pending)
	}
	engine.pending = NONE
}

prepare :: proc(
	engine: ^Engine,
	tracks: []Track,
	speed, output_start, output_span: f64,
) -> bool {
	if len(tracks) == 0 || output_span <= 0 {
		return false
	}
	cancel_pending(engine)
	if !open_device(engine) {
		return false
	}
	slot, slot_ok := inactive_slot(sync.atomic_load(&engine.active))
	if !slot_ok {
		return false
	}
	session_stop(engine, &engine.sessions[slot])
	if !begin(engine, &engine.sessions[slot], tracks, speed, output_start, output_span) {
		session_stop(engine, &engine.sessions[slot])
		return false
	}
	engine.pending = slot
	return true
}

pending_ready :: proc(engine: ^Engine) -> bool {
	pending := pending_session(engine)
	return pending != nil && pending.worker != nil
}

activate_pending :: proc(engine: ^Engine, output_position: f64) -> bool {
	pending := pending_session(engine)
	if pending == nil {
		return false
	}
	pending_index := engine.pending
	buffered := f64(audio_ring.available(&pending.ring)) / RATE
	_, next_index, activation_ok := activate(
		sync.atomic_load(&engine.active),
		pending_index,
		pending.worker != nil,
		buffered,
		bool(sync.atomic_load(&pending.eof)),
	)
	if !activation_ok {
		return false
	}
	previous := current(engine)
	pending.signed_latency = true
	sync.atomic_store(&pending.active, true)
	sync.atomic_store(&engine.active, next_index)
	engine.pending = NONE
	sync.atomic_store(&previous.active, false)
	session_stop_async(engine, previous)
	if engine.sink.running {
		return true
	}
	return start_at(engine, output_position)
}

play :: proc(
	engine: ^Engine,
	tracks: []Track,
	speed, output_start, output_span: f64,
	wait_for_buffer := false,
	start_device := true,
) -> bool {
	if len(tracks) == 0 || output_span <= 0 {
		stop(engine)
		return false
	}
	stop(engine)
	if !open_device(engine) {
		return false
	}
	current_session := current(engine)
	if !begin(engine, current_session, tracks, speed, output_start, output_span) {
		stop(engine)
		return false
	}
	if wait_for_buffer {
		deadline := time.now()
		for buffered_seconds(engine) < PREBUFFER &&
		    time.since(deadline) < PREBUFFER_WAIT &&
		    !bool(sync.atomic_load(&current_session.eof)) {
			time.sleep(3 * time.Millisecond)
		}
		if buffered_seconds(engine) <= 0 && bool(sync.atomic_load(&current_session.eof)) {
			stop(engine)
			return false
		}
	}
	if bool(sync.atomic_load(&current_session.failed)) {
		stop(engine)
		return false
	}
	if start_device {
		return start(engine)
	}
	return true
}

start :: proc(engine: ^Engine) -> bool {
	return start_at(engine, current(engine).base_output)
}

start_at :: proc(engine: ^Engine, output_position: f64) -> bool {
	session := current(engine)
	if session.worker == nil || bool(sync.atomic_load(&session.failed)) {
		return false
	}
	if engine.sink.running {
		return true
	}
	if !bool(sync.atomic_load(&session.active)) {
		wanted := u64(max(output_position - session.base_output, 0) * RATE)
		skip := audio_ring.discard(&session.ring, wanted)
		session.base_output += f64(skip) / RATE
	}
	if buffered_seconds(engine) <= 0 && bool(sync.atomic_load(&session.eof)) {
		return false
	}
	sync.atomic_store(&session.active, true)
	if !audio_sink.start(&engine.sink) {
		stop(engine)
		return false
	}
	return true
}

buffered_seconds :: proc(engine: ^Engine) -> f64 {
	return f64(audio_ring.available(&current(engine).ring)) / RATE
}

position :: proc(engine: ^Engine) -> f64 {
	session := current(engine)
	return clock_position(
		session.base_output,
		audio_sink.position(&engine.sink),
		engine.sink.latency_frames,
		session.signed_latency,
		RATE,
	)
}

starved_seconds :: proc(engine: ^Engine) -> f64 {
	return f64(audio_ring.starved_frames(&current(engine).ring)) / RATE
}

eof :: proc(engine: ^Engine) -> bool {
	return bool(sync.atomic_load(&current(engine).eof))
}

active :: proc(engine: ^Engine) -> bool {
	session := current(engine)
	return bool(sync.atomic_load(&session.active)) && !bool(sync.atomic_load(&session.failed))
}

current_failed :: proc(engine: ^Engine) -> bool {
	return bool(sync.atomic_load(&current(engine).failed))
}

read_position :: proc(engine: ^Engine) -> u64 {
	return audio_ring.read_position(&current(engine).ring)
}
