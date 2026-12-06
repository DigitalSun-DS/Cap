package playback_engine

import "core:testing"

import "../media"
import "../model"
import "../player_state"

Fake_Frame :: struct {
	pts, dur: i64,
}

Fake :: struct {
	opened:  int,
	seeks:   int,
	reads:   int,
	closed:  int,
	open_ok: bool,
	seek_ok: bool,
	info:    Reader_Info,
	frames:  [dynamic]Fake_Frame,
	index:   int,
	fail:    bool,
	texture_ok: bool,
	textured:   int,
	last_w:     int,
}

fake_open :: proc(data: rawptr, path: string, out_w: u32) -> (bool, media.Error) {
	fake := cast(^Fake)data
	fake.opened += 1
	fake.index = 0
	fake.last_w = int(out_w)
	_ = path
	if !fake.open_ok {
		return false, media.make_error("fake open failed")
	}
	return true, {}
}

fake_info :: proc(data: rawptr) -> Reader_Info {
	return (cast(^Fake)data).info
}

fake_seek :: proc(data: rawptr, seconds: f64) -> bool {
	fake := cast(^Fake)data
	fake.seeks += 1
	if !fake.seek_ok {
		return false
	}
	fake.index = 0
	for frame, index in fake.frames {
		if f64(frame.pts) / 1e7 > seconds {
			break
		}
		fake.index = index
	}
	return true
}

fake_read :: proc(data: rawptr, dst: []u32) -> (pts, dur: i64, ok: bool) {
	fake := cast(^Fake)data
	fake.reads += 1
	if fake.fail || fake.index >= len(fake.frames) {
		return 0, 0, false
	}
	frame := fake.frames[fake.index]
	fake.index += 1
	if len(dst) > 0 {
		dst[0] = u32(frame.pts) ~ 0x5A5A_5A5A
	}
	return frame.pts, frame.dur, true
}

fake_close :: proc(data: rawptr) {
	(cast(^Fake)data).closed += 1
}

fake_read_texture :: proc(data: rawptr, dst: []u32, _: rawptr) -> (pts, dur: i64, ok: bool) {
	fake := cast(^Fake)data
	if !fake.texture_ok {
		return 0, 0, false
	}
	pts, dur, ok = fake_read(data, dst)
	if ok {
		fake.textured += 1
	}
	return
}

fake_reader :: proc(fake: ^Fake) -> Reader {
	return {
		data = rawptr(fake),
		open = fake_open,
		info = fake_info,
		seek = fake_seek,
		read = fake_read,
		read_texture = fake_read_texture,
		close = fake_close,
	}
}

make_fake :: proc() -> Fake {
	return Fake {
		open_ok = true,
		seek_ok = true,
		info = {out_w = 320, out_h = 180, fps = 30},
	}
}

make_engine :: proc(active, staged: ^Fake, stage := true) -> Engine {
	engine: Engine
	init(
		&engine,
		model.DEFAULT_PLAYBACK_CONFIG,
		stage,
		fake_reader(active),
		fake_reader(staged),
		{},
	)
	return engine
}

frame :: proc(seconds: f64, dur: f64 = 1.0 / 30.0) -> Fake_Frame {
	return {pts = i64(seconds * 1e7), dur = i64(dur * 1e7)}
}

@(test)
test_open_seeks_reads_and_queues :: proc(t: ^testing.T) {
	active := make_fake()
	staged := make_fake()
	defer delete(active.frames)
	defer delete(staged.frames)
	engine := make_engine(&active, &staged)
	defer shutdown(&engine)
	append(&active.frames, frame(0), frame(0.033))

	play(&engine, "a.mp4", 0, 1, 1920)
	result := pump(&engine, false)
	testing.expect(t, active.opened == 1, "the reader opened once")
	testing.expect(t, active.seeks == 1, "the start position was seeked once")
	testing.expect(t, result == .Opened, "the open, seek and first read ran in one pump")
	testing.expect(t, engine.queue.len == 1, "one frame waits in the queue")

	selected := select(&engine, 0)
	testing.expect(t, selected, "the queued frame presents")
	_, _, _, _, presented_ok := presented(&engine)
	testing.expect(t, presented_ok, "the presented frame is available")
}

@(test)
test_live_readers_track_the_slots :: proc(t: ^testing.T) {
	active := make_fake()
	staged := make_fake()
	defer delete(active.frames)
	defer delete(staged.frames)
	engine := make_engine(&active, &staged)

	testing.expect(t, live_readers(&engine) == 0, "a fresh engine has no readers")
	play(&engine, "a.mp4", 0, 1, 320)
	_ = pump(&engine, false)
	testing.expect(t, live_readers(&engine) == 1, "the open reader is counted")
	shutdown(&engine)
	testing.expect(t, live_readers(&engine) == 0, "shutdown closes the reader")
}

@(test)
test_queue_stops_reading_when_full :: proc(t: ^testing.T) {
	active := make_fake()
	staged := make_fake()
	defer delete(active.frames)
	defer delete(staged.frames)
	for index in 0 ..< 12 {
		append(&active.frames, frame(f64(index) / 30))
	}
	engine := make_engine(&active, &staged)
	defer shutdown(&engine)

	play(&engine, "a.mp4", 0, 1, 320)
	for _ in 0 ..< (SLOTS - 1) {
		_ = pump(&engine, false)
	}
	reads := active.reads
	_ = pump(&engine, false)
	testing.expect(t, active.reads == reads, "a full queue does not read another frame")
	testing.expect(t, engine.queue.len == SLOTS - 1, "the queue is at its read limit")
}

@(test)
test_rewind_does_not_restorm_the_seek :: proc(t: ^testing.T) {
	active := make_fake()
	staged := make_fake()
	defer delete(active.frames)
	defer delete(staged.frames)
	for index in 0 ..< 30 {
		append(&active.frames, frame(f64(index) / 10))
	}
	engine := make_engine(&active, &staged)
	defer shutdown(&engine)

	play(&engine, "a.mp4", 0, 1, 320)
	_ = pump(&engine, false)
	_ = update(&engine, 0.1, "a.mp4", 2.5, 1, true)
	seeks_before := active.seeks
	_ = update(&engine, 0.2, "a.mp4", 0, 1, false)
	testing.expect(t, active.seeks == seeks_before, "a rewind requests one seek")
	_ = update(&engine, 0.3, "a.mp4", 0, 1, false)
	testing.expect(t, active.seeks == seeks_before, "the stale frame does not request another seek")
	_ = pump(&engine, false)
	testing.expect(t, active.seeks == seeks_before + 1, "the worker performs the requested seek once")
}

@(test)
test_selection_drops_late_frames :: proc(t: ^testing.T) {
	active := make_fake()
	staged := make_fake()
	defer delete(active.frames)
	defer delete(staged.frames)
	for value in ([]f64{0, 0.1, 0.5}) {
		append(&active.frames, frame(value))
	}
	engine := make_engine(&active, &staged)
	defer shutdown(&engine)

	play(&engine, "a.mp4", 0, 1, 320)
	for _ in 0 ..< 3 {
		_ = pump(&engine, false)
	}
	_ = update(&engine, 0.5, "a.mp4", 0.5, 1, false)
	testing.expect(t, abs(presented_time(&engine) - 0.5) < 1e-6, "the newest frame presents")
	testing.expect(t, stats(&engine).drops == 2, "the two late frames were dropped")
}

@(test)
test_seek_discards_the_preseek_frame :: proc(t: ^testing.T) {
	active := make_fake()
	staged := make_fake()
	defer delete(active.frames)
	defer delete(staged.frames)
	append(&active.frames, frame(0), frame(1.0), frame(1.033))
	engine := make_engine(&active, &staged)
	defer shutdown(&engine)

	play(&engine, "a.mp4", 1.0, 1, 320)
	result := pump(&engine, false)
	testing.expect(t, result == .Skipped, "the frame before the target is skipped")
	testing.expect(t, engine.queue.len == 0, "the skipped frame was not queued")
	_ = pump(&engine, false)
	testing.expect(t, engine.queue.len == 1, "the frame at the target is queued")
	_ = update(&engine, 1.0, "a.mp4", 1.0, 1, false)
	testing.expect(t, abs(presented_time(&engine) - 1.0) < 1e-6, "the target frame presents")
}

@(test)
test_seek_keeps_the_frame_containing_the_target :: proc(t: ^testing.T) {
	active := make_fake()
	staged := make_fake()
	defer delete(active.frames)
	defer delete(staged.frames)
	append(&active.frames, frame(1.0), frame(1.033))
	engine := make_engine(&active, &staged)
	defer shutdown(&engine)

	show(&engine, "a.mp4", 1.02, 320)
	_ = pump(&engine, false)
	testing.expect(t, engine.queue.len == 1, "the frame containing the target is queued")
	if engine.queue.len == 1 {
		slot_index, _ := player_state.oldest(&engine.queue)
		testing.expect(
			t,
			abs(engine.slots[slot_index].pts - 1.0) < 1e-6,
			"a target in the second half of a frame keeps that frame",
		)
	}
	_ = pump(&engine, false)
	_ = select(&engine, 0)
	testing.expect(
		t,
		abs(presented_time(&engine) - 1.0) < 1e-6,
		"the paused selection presents the frame containing the target, not its neighbour",
	)
	testing.expect(t, engine.queue.len == 1, "the prefetch ahead of the presented frame is kept")
	testing.expect(
		t,
		engine.queue.free_len == SLOTS - 2,
		"the kept slot stays off the free list",
	)
}

@(test)
test_paused_selection_does_not_advance_through_prefetch :: proc(t: ^testing.T) {
	active := make_fake()
	staged := make_fake()
	defer delete(active.frames)
	defer delete(staged.frames)
	append(&active.frames, frame(0), frame(0.033), frame(0.066))
	engine := make_engine(&active, &staged)
	defer shutdown(&engine)

	play(&engine, "a.mp4", 0, 1, 320)
	_ = pump(&engine, false)
	_ = pump(&engine, false)
	_ = select(&engine, 0)
	testing.expect(t, abs(presented_time(&engine) - 0) < 1e-6, "the frame at the clock presents")
	testing.expect(t, engine.queue.len == 1, "one frame is prefetched ahead")

	show(&engine, "a.mp4", 0.01, 320)
	_ = update(&engine, 0.1, "a.mp4", 0.01, 1, false)
	testing.expect(
		t,
		abs(presented_time(&engine) - 0) < 1e-6,
		"a paused update keeps the presented frame instead of advancing to the prefetch",
	)
	testing.expect(t, engine.queue.len == 1, "the prefetch ahead of the paused clock is kept")
}

@(test)
test_show_seeks_when_the_target_is_neither_presented_nor_queued :: proc(t: ^testing.T) {
	active := make_fake()
	staged := make_fake()
	defer delete(active.frames)
	defer delete(staged.frames)
	append(&active.frames, frame(0), frame(0.033))
	engine := make_engine(&active, &staged)
	defer shutdown(&engine)

	play(&engine, "a.mp4", 0, 1, 320)
	_ = pump(&engine, false)
	_ = select(&engine, 0)
	seeks := active.seeks

	show(&engine, "a.mp4", 0.02, 320)
	_ = pump(&engine, false)
	testing.expect(t, active.seeks == seeks, "a target inside the presented frame does not seek")

	show(&engine, "a.mp4", 0.034, 320)
	testing.expect(t, active.seeks == seeks, "a prefetched target does not seek")

	show(&engine, "a.mp4", 5.0, 320)
	_ = pump(&engine, false)
	testing.expect(t, active.seeks == seeks + 1, "a target with no frame nearby seeks")
}

@(test)
test_held_frame_step_presents_the_prefetched_frames :: proc(t: ^testing.T) {
	active := make_fake()
	staged := make_fake()
	defer delete(active.frames)
	defer delete(staged.frames)
	for index in 0 ..< 60 {
		append(&active.frames, frame(f64(index) / 30))
	}
	engine := make_engine(&active, &staged)
	defer shutdown(&engine)

	show(&engine, "a.mp4", 0.5 / 30, 320)
	_ = pump(&engine, false)
	_ = update(&engine, 0, "a.mp4", 0.5 / 30, 1, false)
	for _ in 0 ..< SLOTS - 1 {
		_ = pump(&engine, false)
	}
	seeks := active.seeks

	for step in 1 ..< 10 {
		target := (f64(step) + 0.5) / 30
		show(&engine, "a.mp4", target, 320)
		_ = update(&engine, 0, "a.mp4", target, 1, false)
		for _ in 0 ..< 2 {
			_ = pump(&engine, false)
		}
		testing.expectf(
			t,
			abs(presented_time(&engine) - f64(step) / 30) < 1e-6,
			"step %d presents frame %d, got %.3f",
			step,
			step,
			presented_time(&engine),
		)
		testing.expect(t, engine.queue.len > 0, "the prefetch survives the paused update")
	}
	testing.expect_value(t, active.seeks, seeks)
}

@(test)
test_backward_step_walks_the_rewind_window :: proc(t: ^testing.T) {
	active := make_fake()
	staged := make_fake()
	defer delete(active.frames)
	defer delete(staged.frames)
	for index in 0 ..< 60 {
		append(&active.frames, frame(f64(index) / 30))
	}
	engine := make_engine(&active, &staged)
	defer shutdown(&engine)

	at := f64(30)
	show(&engine, "a.mp4", (at + 0.5) / 30, 320)
	_ = pump(&engine, false)
	for _ in 0 ..< SLOTS - 1 {
		_ = pump(&engine, false)
	}
	_ = update(&engine, 0, "a.mp4", (at + 0.5) / 30, 1, false)
	testing.expect(t, abs(presented_time(&engine) - at / 30) < 1e-6, "the start frame presents")
	seeks := active.seeks

	for step in 1 ..= 2 {
		target := (at - f64(step) + 0.5) / 30
		show(&engine, "a.mp4", target, 320)
		for _ in 0 ..< SLOTS - 1 {
			_ = pump(&engine, false)
		}
		_ = update(&engine, 0, "a.mp4", target, 1, false)
		testing.expectf(
			t,
			abs(presented_time(&engine) - (at - f64(step)) / 30) < 1e-6,
			"back step %d presents frame %d, got %.4f",
			step,
			int(at) - step,
			presented_time(&engine),
		)
		testing.expect_value(t, active.seeks, seeks + 1)
	}
}

@(test)
test_paused_worker_refills_the_prefetch :: proc(t: ^testing.T) {
	active := make_fake()
	staged := make_fake()
	defer delete(active.frames)
	defer delete(staged.frames)
	for index in 0 ..< 30 {
		append(&active.frames, frame(f64(index) / 30))
	}
	engine := make_engine(&active, &staged)
	defer shutdown(&engine)

	testing.expect(t, pump_waiting_locked(&engine), "an engine without an open reader parks")

	play(&engine, "a.mp4", 0, 1, 320)
	_ = pump(&engine, false)
	_ = select(&engine, 0)
	show(&engine, "a.mp4", 0, 320)
	for engine.queue.len < SLOTS - 1 {
		_ = pump(&engine, false)
	}
	testing.expect(t, pump_waiting_locked(&engine), "a full prefetch parks the worker")

	show(&engine, "a.mp4", 1.0 / 30, 320)
	testing.expect(t, !pump_waiting_locked(&engine), "a paused player with prefetch space keeps decoding")

	show(&engine, "a.mp4", 5.0, 320)
	testing.expect(t, engine.request_seek, "a target past the prefetch requests a seek")
	testing.expect(t, !pump_waiting_locked(&engine), "a pending seek wakes the worker")
}

@(test)
test_stage_switches_without_an_open :: proc(t: ^testing.T) {
	active := make_fake()
	staged := make_fake()
	defer delete(active.frames)
	defer delete(staged.frames)
	append(&active.frames, frame(0), frame(0.033))
	append(&staged.frames, frame(2.0), frame(2.033))
	engine := make_engine(&active, &staged)
	defer shutdown(&engine)

	play(&engine, "a.mp4", 0, 1, 320)
	_ = pump(&engine, false)
	stage(&engine, "b.mp4", 2.0, 320)
	testing.expect(t, stage_pump(&engine, false), "the next source is staged")
	testing.expect(t, staged_ready(&engine, "b.mp4", 2.0), "the staged frame matches the request")
	testing.expect(t, switch_to(&engine, "b.mp4", 2.0, 1, 320), "the switch is accepted")
	closed_before := active.closed
	testing.expect(t, pump(&engine, false) == .Switched, "the staged reader is taken over")
	testing.expect(t, staged.opened == 1 && staged.seeks == 1, "the staged reader opened and seeked once")
	testing.expect(t, active.opened == 1, "the incoming source is not reopened")
	testing.expect(t, engine.queue.len == 1, "the staged frame is queued")
	_ = update(&engine, 2.0, "b.mp4", 2.0, 1, false)
	testing.expect(t, abs(presented_time(&engine) - 2.0) < 1e-6, "the staged frame presents")
	testing.expect(t, active.closed == closed_before, "the old active reader is parked, not closed")

	stage(&engine, "c.mp4", 0, 320)
	_ = stage_pump(&engine, false)
	testing.expect(t, active.closed == closed_before + 1, "the next stage closes the parked reader")
	testing.expect(t, active.opened == 2, "the parked cell is reopened for the new source")
}

@(test)
test_pause_releases_the_parked_reader :: proc(t: ^testing.T) {
	active := make_fake()
	staged := make_fake()
	defer delete(active.frames)
	defer delete(staged.frames)
	append(&active.frames, frame(0), frame(0.033))
	append(&staged.frames, frame(2.0), frame(2.033))
	engine := make_engine(&active, &staged)
	defer shutdown(&engine)

	play(&engine, "a.mp4", 0, 1, 320)
	_ = pump(&engine, false)
	stage(&engine, "b.mp4", 2.0, 320)
	_ = stage_pump(&engine, false)
	_ = switch_to(&engine, "b.mp4", 2.0, 1, 320)
	_ = pump(&engine, false)
	closed_before := active.closed

	pause(&engine)
	_ = stage_pump(&engine, false)
	testing.expect(t, active.closed == closed_before + 1, "pause wakes the stage pump to close the parked reader")
	testing.expect(t, engine.staged_reader.data == rawptr(&active), "the parked cell stays reusable")
}

@(test)
test_switch_keeps_the_presenting_slot_geometry :: proc(t: ^testing.T) {
	active := make_fake()
	staged := make_fake()
	defer delete(active.frames)
	defer delete(staged.frames)
	active.info = {out_w = 320, out_h = 180, fps = 30}
	staged.info = {out_w = 640, out_h = 360, fps = 30}
	append(&active.frames, frame(0), frame(0.033))
	append(&staged.frames, frame(2.0), frame(2.033))
	engine := make_engine(&active, &staged)
	defer shutdown(&engine)

	play(&engine, "a.mp4", 0, 1, 320)
	_ = pump(&engine, false)
	_ = update(&engine, 0, "a.mp4", 0, 1, false)
	argb, width, height, _, ok := presented(&engine)
	testing.expect(t, ok && width == 320 && height == 180, "the first source presents at its own size")
	testing.expect(t, len(argb) == 320 * 180, "the first buffer matches its size")

	stage(&engine, "b.mp4", 2.0, 640)
	_ = stage_pump(&engine, false)
	_ = switch_to(&engine, "b.mp4", 2.0, 1, 640)
	_ = pump(&engine, false)

	argb, width, height, _, ok = presented(&engine)
	testing.expect(t, ok && width == 320 && height == 180, "the old frame keeps its geometry across the cut")
	testing.expect(t, len(argb) == 320 * 180, "the old frame is not resized under the draw")

	_ = update(&engine, 2.0, "b.mp4", 2.0, 1, true)
	argb, width, height, _, ok = presented(&engine)
	testing.expect(t, ok && width == 640 && height == 360, "the new source presents at its own size")
	testing.expect(t, len(argb) == 640 * 360, "the new buffer matches its size")
}

@(test)
test_replay_clears_the_error_latch :: proc(t: ^testing.T) {
	active := make_fake()
	staged := make_fake()
	defer delete(active.frames)
	defer delete(staged.frames)
	active.fail = true
	engine := make_engine(&active, &staged)
	defer shutdown(&engine)

	play(&engine, "a.mp4", 0, 1, 320)
	for _ in 0 ..< 8 {
		_ = pump(&engine, false)
	}
	testing.expect(t, failed(&engine), "eight failures surface an error")

	active.fail = false
	append(&active.frames, frame(3.0))
	play(&engine, "a.mp4", 3.0, 1, 320)
	testing.expect(t, !failed(&engine), "a replay clears the error latch")
	_ = pump(&engine, false)
	testing.expect(t, engine.queue.len == 1, "the replay reads again")
}

@(test)
test_open_failure_clears_the_seek :: proc(t: ^testing.T) {
	active := make_fake()
	staged := make_fake()
	defer delete(active.frames)
	defer delete(staged.frames)
	active.open_ok = false
	engine := make_engine(&active, &staged)
	defer shutdown(&engine)

	play(&engine, "missing.mp4", 0, 1, 320)
	testing.expect(t, seek_pending(&engine), "the play request is pending")
	testing.expect(t, pump(&engine, false) == .Failed, "the open failure is reported")
	testing.expect(t, !seek_pending(&engine), "a failed open does not leave a pending seek")
	testing.expect(t, failed(&engine), "the failure surfaces as an error")
}

@(test)
test_resize_reopens_at_the_new_width :: proc(t: ^testing.T) {
	active := make_fake()
	staged := make_fake()
	defer delete(active.frames)
	defer delete(staged.frames)
	append(&active.frames, frame(0), frame(0.033))
	engine := make_engine(&active, &staged)
	defer shutdown(&engine)

	play(&engine, "a.mp4", 0, 1, 320)
	_ = pump(&engine, false)
	_ = select(&engine, 0)
	_, _, _, _, presented_ok := presented(&engine)
	testing.expect(t, presented_ok, "the first frame presents")
	testing.expect(t, active.opened == 1 && active.last_w == 320, "the first open uses the requested width")

	testing.expect(t, !resize_width(&engine, 340), "a small pane change keeps the open reader")
	testing.expect(t, stats(&engine).resizes == 0, "a kept reader does not count a resize")
	testing.expect(t, resize_width(&engine, 640), "a large pane change requests a reopen")
	testing.expect(t, stats(&engine).resizes == 1, "the reopen counts a resize")
	_, _, _, _, kept_ok := presented(&engine)
	testing.expect(t, kept_ok, "the presented frame survives the reopen")
	_ = pump(&engine, false)
	testing.expect(t, active.opened == 2 && active.last_w == 640, "the reader reopened at the new width")
	testing.expect(t, engine.target_path == "a.mp4", "the target path survives the reopen")
	testing.expect(t, !resize_width(&engine, 641), "the new width is remembered")
	testing.expect(t, stats(&engine).resizes == 1, "a remembered width does not count another resize")
}

@(test)
test_resize_width_force_reopens_within_the_deadband :: proc(t: ^testing.T) {
	active := make_fake()
	staged := make_fake()
	defer delete(active.frames)
	defer delete(staged.frames)
	append(&active.frames, frame(0), frame(0.033))
	engine := make_engine(&active, &staged)
	defer shutdown(&engine)

	play(&engine, "a.mp4", 0, 1, 320)
	_ = pump(&engine, false)
	testing.expect(t, active.opened == 1 && active.last_w == 320, "the first open uses the requested width")

	testing.expect(t, !resize_width(&engine, 340), "a small change is ignored without force")
	testing.expect(t, resize_width(&engine, 340, true), "force reopens within the deadband")
	_ = pump(&engine, false)
	testing.expect(t, active.opened == 2 && active.last_w == 340, "the reader reopened at the forced width")
	testing.expect(t, !resize_width(&engine, 340, true), "force ignores an identical width")
	testing.expect(t, !resize_width(&engine, 0, true), "a zero width is rejected")
	testing.expect(t, stats(&engine).resizes == 1, "rejected resizes do not count")
}

@(test)
test_show_retargets_width_without_dropping_the_presented_frame :: proc(t: ^testing.T) {
	active := make_fake()
	staged := make_fake()
	defer delete(active.frames)
	defer delete(staged.frames)
	append(&active.frames, frame(0), frame(0.033))
	engine := make_engine(&active, &staged)
	defer shutdown(&engine)

	play(&engine, "a.mp4", 0, 1, 320)
	_ = pump(&engine, false)
	_ = select(&engine, 0)
	testing.expect(t, presented_valid(&engine), "the first frame presents")

	show(&engine, "a.mp4", 0, 640)
	testing.expect(t, presented_valid(&engine), "a width-only retarget keeps the presented frame")
	testing.expect(t, presented_stale(&engine), "the presented frame is marked stale until the new width arrives")

	show(&engine, "b.mp4", 0, 640)
	testing.expect(t, !presented_valid(&engine), "a path change drops the presented frame")
}

@(test)
test_read_failures_end_the_source :: proc(t: ^testing.T) {
	active := make_fake()
	staged := make_fake()
	defer delete(active.frames)
	defer delete(staged.frames)
	active.fail = true
	engine := make_engine(&active, &staged)
	defer shutdown(&engine)

	play(&engine, "a.mp4", 0, 1, 320)
	for _ in 0 ..< 8 {
		_ = pump(&engine, false)
	}
	testing.expect(t, engine.source_eof, "the source reports end of stream")
	testing.expect(t, failed(&engine), "eight failures surface an error")
	testing.expect(t, engine.queue.len == 0, "no failed read is queued")
}

@(test)
test_read_geometry_change_resizes_the_slots :: proc(t: ^testing.T) {
	active := make_fake()
	staged := make_fake()
	defer delete(active.frames)
	defer delete(staged.frames)
	append(&active.frames, frame(0))
	engine := make_engine(&active, &staged)
	defer shutdown(&engine)

	play(&engine, "a.mp4", 0, 1, 320)
	_ = pump(&engine, false)
	testing.expect(t, engine.out_w == 320 && engine.out_h == 180, "the first source sizes the slots")

	active.fail = true
	active.info = {out_w = 640, out_h = 360, fps = 30}
	result := pump(&engine, false)
	testing.expect(t, result == .Idle, "a geometry change resizes instead of failing")
	testing.expect(t, engine.out_w == 640 && engine.out_h == 360, "the slots follow the new source")
	testing.expect(t, !engine.source_eof, "a geometry change is not end of stream")

	active.fail = false
	append(&active.frames, frame(0.1))
	_ = pump(&engine, false)
	testing.expect(t, engine.queue.len == 2, "the resized source queues the next frame")
	last, has_last := player_state.newest(&engine.queue)
	testing.expect(t, has_last && engine.slots[last].w == 640 && engine.slots[last].h == 360, "the queued frame uses the new size")
}

@(test)
test_successful_geometry_change_updates_the_slot :: proc(t: ^testing.T) {
	active := make_fake()
	staged := make_fake()
	defer delete(active.frames)
	defer delete(staged.frames)
	active.info = {out_w = 640, out_h = 360, fps = 30}
	append(&active.frames, frame(0), frame(0.1))
	engine := make_engine(&active, &staged)
	defer shutdown(&engine)

	play(&engine, "a.mp4", 0, 1, 640)
	_ = pump(&engine, false)
	testing.expect(t, engine.out_w == 640, "the first frame uses the first size")

	active.info = {out_w = 320, out_h = 180, fps = 30}
	_ = pump(&engine, false)
	testing.expect(t, engine.out_w == 320 && engine.out_h == 180, "a successful smaller frame updates the geometry")
	last, has_last := player_state.newest(&engine.queue)
	testing.expect(t, has_last && engine.slots[last].w == 320 && engine.slots[last].h == 180, "the new frame carries the new size")
}

@(test)
test_engine_opens_a_fallback_source :: proc(t: ^testing.T) {
	primary := make_fake()
	secondary := make_fake()
	defer delete(primary.frames)
	defer delete(secondary.frames)
	primary.open_ok = false
	for index in 0 ..< 8 {
		append(&secondary.frames, frame(f64(index) / 30))
	}
	fallback := media.new_fallback([]media.Source{fake_reader(&primary), fake_reader(&secondary)})
	engine: Engine
	init(
		&engine,
		model.DEFAULT_PLAYBACK_CONFIG,
		false,
		media.source(&fallback),
		fake_reader(&primary),
		{},
	)
	defer shutdown(&engine)

	play(&engine, "rotated.mp4", 0, 1, 320)
	result := pump(&engine, false)
	testing.expect(t, result == .Opened, "the pump opened the fallback")
	testing.expect(t, primary.opened == 1, "the primary was tried once")
	testing.expect(t, secondary.opened == 1, "the fallback opened")
	testing.expect(t, engine.queue.len == 1, "the fallback frame is queued")
	testing.expect(t, !failed(&engine), "a working fallback is not an error")
}

@(test)
test_engine_reports_both_source_failures :: proc(t: ^testing.T) {
	primary := make_fake()
	secondary := make_fake()
	defer delete(primary.frames)
	defer delete(secondary.frames)
	primary.open_ok = false
	secondary.open_ok = false
	fallback := media.new_fallback([]media.Source{fake_reader(&primary), fake_reader(&secondary)})
	engine: Engine
	init(
		&engine,
		model.DEFAULT_PLAYBACK_CONFIG,
		false,
		media.source(&fallback),
		fake_reader(&primary),
		{},
	)
	defer shutdown(&engine)

	play(&engine, "missing.mp4", 0, 1, 320)
	testing.expect(t, pump(&engine, false) == .Failed, "both failures are reported")
	testing.expect(t, primary.opened == 1 && secondary.opened == 1, "both backends were tried")
	testing.expect(t, failed(&engine), "the error latch is set")
	testing.expect(t, !seek_pending(&engine), "no pending seek is left behind")
}

@(test)
test_a_preview_resize_reopens_the_reader :: proc(t: ^testing.T) {
	active := make_fake()
	staged := make_fake()
	defer delete(active.frames)
	defer delete(staged.frames)
	active.info = {out_w = 320, out_h = 180, fps = 30}
	append(&active.frames, frame(0), frame(1.0 / 30.0))
	engine := make_engine(&active, &staged, false)
	defer shutdown(&engine)

	play(&engine, "a.mp4", 0, 1, 320)
	testing.expect(t, pump(&engine, false) == .Opened, "the source opens")
	testing.expect_value(t, active.last_w, 320)

	active.info = {out_w = 640, out_h = 360, fps = 30}
	play(&engine, "a.mp4", 0, 1, 640)
	testing.expect(t, pump(&engine, false) == .Opened, "a wider preview reopens the source")
	testing.expect_value(t, active.last_w, 640)
	testing.expect_value(t, active.opened, 2)
}

SENTINEL_TEXTURE :: rawptr(uintptr(0xB000_0000))

fake_texture_create :: proc(_: int, _: int) -> rawptr {
	return SENTINEL_TEXTURE
}

fake_texture_destroy :: proc(_: rawptr, _: u64) {}

@(test)
test_texture_frames_present_without_argb :: proc(t: ^testing.T) {
	active := make_fake()
	active.texture_ok = true
	staged := make_fake()
	defer delete(active.frames)
	defer delete(staged.frames)
	append(&active.frames, frame(0), frame(1.0 / 30.0))
	engine: Engine
	init(
		&engine,
		model.DEFAULT_PLAYBACK_CONFIG,
		true,
		fake_reader(&active),
		fake_reader(&staged),
		{texture_create = fake_texture_create, texture_destroy = fake_texture_destroy},
	)
	defer shutdown(&engine)

	play(&engine, "a.mp4", 0, 1, 320)
	_ = pump(&engine, false)
	_ = select(&engine, 0)
	texture, key, w, h, ok := presented_texture(&engine)
	testing.expect(t, ok, "the GPU frame presents")
	testing.expect(t, texture == SENTINEL_TEXTURE, "the presented texture is the slot texture")
	testing.expect(t, key != 0, "the texture has a key")
	testing.expect(t, w == 320 && h == 180, "the texture frame carries its size")
	testing.expect(t, active.textured == 1, "the frame was read through the texture port")
	testing.expect(t, active.reads == 1, "the frame was decoded once")
}

@(test)
test_percentile_sorts_without_mutating_the_input :: proc(t: ^testing.T) {
	values := []f64{5, 1, 4, 2, 3}
	testing.expectf(t, percentile(values, 0.5) == 3, "median %v", percentile(values, 0.5))
	testing.expectf(t, percentile(values, 0) == 1, "min %v", percentile(values, 0))
	testing.expectf(t, percentile(values, 1) == 5, "max %v", percentile(values, 1))
	testing.expect(t, values[0] == 5 && values[4] == 3, "the input order is unchanged")
}

@(test)
test_stats_reads_quantiles_and_caps_samples :: proc(t: ^testing.T) {
	active := make_fake()
	staged := make_fake()
	defer delete(active.frames)
	defer delete(staged.frames)
	engine := make_engine(&active, &staged)
	defer shutdown(&engine)

	reset_stats(&engine)
	for value in ([]f64{10, 30, 20}) {
		record_decode(&engine, value)
	}
	result := stats(&engine)
	testing.expectf(t, result.decode[0] == 20, "median %v", result.decode[0])
	testing.expectf(t, result.decode[3] == 30, "max %v", result.decode[3])
	testing.expectf(t, engine.stat_decode[0] == 10, "the samples keep their order %v", engine.stat_decode[0])

	for _ in 0 ..< STAT_SAMPLE_CAP + 10 {
		stat_append(&engine.stat_decode, 1)
	}
	testing.expectf(t, len(engine.stat_decode) == STAT_SAMPLE_CAP, "capped at %d, got %d", STAT_SAMPLE_CAP, len(engine.stat_decode))
}

@(test)
test_switch_to_updates_requested_width_and_blocks_resize :: proc(t: ^testing.T) {
	active := make_fake()
	staged := make_fake()
	defer delete(active.frames)
	defer delete(staged.frames)
	staged.info = {out_w = 640, out_h = 360, fps = 30}
	append(&active.frames, frame(0), frame(0.033))
	append(&staged.frames, frame(2.0), frame(2.033))
	engine := make_engine(&active, &staged)
	defer shutdown(&engine)

	play(&engine, "a.mp4", 0, 1, 320)
	_ = pump(&engine, false)
	stage(&engine, "b.mp4", 2.0, 640)
	_ = stage_pump(&engine, false)
	testing.expect(t, switch_to(&engine, "b.mp4", 2.0, 1, 640), "the switch is accepted")
	testing.expect_value(t, engine.requested_w, 640)
	testing.expect(t, engine.request_switch, "the switch is pending")
	testing.expect(t, !resize_width(&engine, 700, true), "a resize cannot cancel a pending switch")
	testing.expect(t, engine.request_switch, "the pending switch survives the resize")
}

@(test)
test_show_width_retarget_clears_stale_queue :: proc(t: ^testing.T) {
	active := make_fake()
	staged := make_fake()
	defer delete(active.frames)
	defer delete(staged.frames)
	for index in 0 ..< 8 {
		append(&active.frames, frame(f64(index) / 10, 0.1))
	}
	engine := make_engine(&active, &staged)
	defer shutdown(&engine)

	play(&engine, "a.mp4", 0.2, 1, 320)
	for _ in 0 ..< 2 {
		_ = pump(&engine, false)
	}
	testing.expect(t, select(&engine, 0), "a frame presents")
	presented_before := presented_time(&engine)
	for _ in 0 ..< 2 {
		_ = pump(&engine, false)
	}
	testing.expect(t, engine.queue.len > 0, "future frames are queued")
	testing.expect(t, presented_valid(&engine), "the frame is presented")

	show(&engine, "a.mp4", 0.0, 640)
	testing.expect(t, presented_valid(&engine), "a width retarget keeps the presented frame")
	testing.expectf(t, engine.queue.len == 0, "queued frames %d", engine.queue.len)
	testing.expect(t, abs(presented_time(&engine) - presented_before) < 1e-6, "the presented frame is unchanged")

	_ = update(&engine, 0.1, "a.mp4", 0.0, 1, false)
	testing.expect(t, !select(&engine, 0.2), "no stale future frame is selectable")
	testing.expect(t, abs(presented_time(&engine) - presented_before) < 1e-6, "select cannot jump to a stale frame")
}

@(test)
test_paused_resize_replaces_same_timestamp_presented_frame :: proc(t: ^testing.T) {
	active := make_fake()
	staged := make_fake()
	defer delete(active.frames)
	defer delete(staged.frames)
	for index in 0 ..< 8 {
		append(&active.frames, frame(1.0 + f64(index) / 30))
	}
	engine := make_engine(&active, &staged)
	defer shutdown(&engine)

	show(&engine, "a.mp4", 1.0, 320)
	_ = pump(&engine, false)
	testing.expect(t, update(&engine, 0.0, "a.mp4", 1.0, 1, false), "the paused frame presents")
	_, w0, h0, _, ok0 := presented(&engine)
	testing.expect(t, ok0 && w0 == 320 && h0 == 180, "the first frame is 320x180")
	testing.expect(t, presented_valid(&engine), "the first frame is valid")
	testing.expect(t, !presented_stale(&engine), "the first frame is not stale")
	testing.expect(t, !seek_pending(&engine), "the first frame has no pending seek")

	testing.expect(t, resize_width(&engine, 640, true), "the paused resize requests a reopen")
	_, w_kept, _, _, kept := presented(&engine)
	testing.expect(t, kept && w_kept == 320, "the old frame stays drawable")
	testing.expect(t, presented_valid(&engine), "the old frame stays valid")
	testing.expect(t, presented_stale(&engine), "the old frame is marked stale")
	testing.expect(t, seek_pending(&engine), "the resize leaves a pending seek")

	active.info = {out_w = 640, out_h = 360, fps = 30}
	_ = pump(&engine, false)
	testing.expect(t, update(&engine, 0.0, "a.mp4", 1.0, 1, false), "the reopened frame selects at the same timestamp")
	_, w1, h1, _, ok1 := presented(&engine)
	testing.expect(t, ok1 && w1 == 640 && h1 == 360, "the presented frame is now 640x360")
	testing.expect(t, presented_valid(&engine), "the new frame is valid")
	testing.expect(t, !presented_stale(&engine), "the new frame clears the stale flag")
	testing.expect(t, !seek_pending(&engine), "the new frame clears the pending seek")
}
