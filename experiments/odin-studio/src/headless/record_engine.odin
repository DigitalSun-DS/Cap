package headless

import "../harness"
import "../proc_metrics"
import record_loop "../recorder/loop"

RECORD_ENGINE_INTERVAL :: i64(33_333_333)
RECORD_ENGINE_FRAMES :: 300
RECORD_ENGINE_FRAME_BYTES :: 16
RECORD_ENGINE_STALL_TICKS :: 30

Record_Engine_Source :: struct {
	buffer: []u8,
	next:   u32,
}

record_engine_frame :: proc(data: rawptr) -> []u8 {
	source := cast(^Record_Engine_Source)data
	if len(source.buffer) < 4 {
		return nil
	}
	value := source.next
	source.buffer[0] = u8(value)
	source.buffer[1] = u8(value >> 8)
	source.buffer[2] = u8(value >> 16)
	source.buffer[3] = u8(value >> 24)
	source.next += 1
	return source.buffer
}

Record_Engine_Sink :: struct {
	frames: [dynamic]u32,
}

record_engine_write :: proc(data: rawptr, frame: []u8) -> bool {
	sink := cast(^Record_Engine_Sink)data
	if len(frame) < 4 {
		return false
	}
	value := u32(frame[0]) | u32(frame[1]) << 8 | u32(frame[2]) << 16 | u32(frame[3]) << 24
	append(&sink.frames, value)
	return true
}

run_record_engine_baseline :: proc() -> (written: int, repeats: int, drops: u64) {
	source := Record_Engine_Source{buffer = make([]u8, RECORD_ENGINE_FRAME_BYTES)}
	sink: Record_Engine_Sink
	defer delete(source.buffer)
	defer delete(sink.frames)

	l: record_loop.Loop
	record_loop.init(
		&l,
		RECORD_ENGINE_FRAME_BYTES,
		30,
		{data = rawptr(&source), frame = record_engine_frame},
		{data = rawptr(&sink), write = record_engine_write},
	)
	defer record_loop.destroy(&l)

	for tick in 1 ..= RECORD_ENGINE_FRAMES {
		elapsed := RECORD_ENGINE_INTERVAL * i64(tick)
		_ = record_loop.capture_step(&l, elapsed)
		_ = record_loop.encoder_step(&l, elapsed)
	}
	record_loop.finish(&l, RECORD_ENGINE_FRAMES)
	tick := RECORD_ENGINE_FRAMES + 1
	for record_loop.encoder_step(&l, RECORD_ENGINE_INTERVAL * i64(tick)) == .Wrote {
		tick += 1
	}
	return len(sink.frames), int(l.repeats), l.drops
}

run_record_engine_stall :: proc() -> (written: int, repeats: int, drops: u64, captured: int) {
	source := Record_Engine_Source{buffer = make([]u8, RECORD_ENGINE_FRAME_BYTES)}
	sink: Record_Engine_Sink
	defer delete(source.buffer)
	defer delete(sink.frames)

	l: record_loop.Loop
	record_loop.init(
		&l,
		RECORD_ENGINE_FRAME_BYTES,
		30,
		{data = rawptr(&source), frame = record_engine_frame},
		{data = rawptr(&sink), write = record_engine_write},
	)
	defer record_loop.destroy(&l)

	for tick in 1 ..= RECORD_ENGINE_FRAMES {
		elapsed := RECORD_ENGINE_INTERVAL * i64(tick)
		_ = record_loop.capture_step(&l, elapsed)
		if tick <= RECORD_ENGINE_STALL_TICKS {
			continue
		}
		_ = record_loop.encoder_step(&l, elapsed)
	}
	record_loop.finish(&l, RECORD_ENGINE_FRAMES)
	tick := RECORD_ENGINE_FRAMES + 1
	for record_loop.encoder_step(&l, RECORD_ENGINE_INTERVAL * i64(tick)) == .Wrote {
		tick += 1
	}
	return len(sink.frames), int(l.repeats), l.drops, l.captured
}

run_record_engine :: proc() {
	harness.test_begin("record-engine", .Software)
	base_written, base_repeats, base_drops := run_record_engine_baseline()
	stall_written, stall_repeats, stall_drops, stall_captured := run_record_engine_stall()

	harness.test_metric("base_frames", f64(base_written))
	harness.test_metric("base_repeats", f64(base_repeats))
	harness.test_metric("base_drops", f64(base_drops))
	harness.test_metric("stall_frames", f64(stall_written))
	harness.test_metric("stall_repeats", f64(stall_repeats))
	harness.test_metric("stall_drops", f64(stall_drops))
	harness.test_metric("stall_captured", f64(stall_captured))
	harness.test_metric("peak_rss_mb", proc_metrics.peak_rss_mb())
	harness.test_metric("cpu_s", proc_metrics.cpu_seconds())

	_ = harness.test_require(base_written == RECORD_ENGINE_FRAMES, "the baseline encoded %d of %d frames", base_written, RECORD_ENGINE_FRAMES)
	_ = harness.test_require(base_repeats == 0, "the baseline repeated %d frames", base_repeats)
	_ = harness.test_require(base_drops == 0, "the baseline dropped %d frames", base_drops)
	_ = harness.test_require(stall_written == RECORD_ENGINE_FRAMES, "the stalled run encoded %d of %d frames", stall_written, RECORD_ENGINE_FRAMES)
	_ = harness.test_require(stall_drops > 0, "the stalled run did not evict a frame")
	_ = harness.test_require(stall_repeats > 0, "the stalled run did not repeat a frame")
	_ = harness.test_require(stall_captured == RECORD_ENGINE_FRAMES, "capture stopped under the stall")
	harness.test_end()
}
