package loop

import "core:testing"

INTERVAL :: i64(33_333_333)

Fake_Source :: struct {
	buffer: []u8,
	next:   u32,
	lost:   bool,
	reason: string,
}

fake_frame :: proc(data: rawptr) -> []u8 {
	source := cast(^Fake_Source)data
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

fake_lost :: proc(data: rawptr) -> bool {
	return (cast(^Fake_Source)data).lost
}

fake_error :: proc(data: rawptr) -> string {
	return (cast(^Fake_Source)data).reason
}

Fake_Sink :: struct {
	frames: [dynamic]u32,
	fail:   bool,
}

fake_write :: proc(data: rawptr, frame: []u8) -> bool {
	sink := cast(^Fake_Sink)data
	if sink.fail || len(frame) < 4 {
		return false
	}
	value := u32(frame[0]) | u32(frame[1]) << 8 | u32(frame[2]) << 16 | u32(frame[3]) << 24
	append(&sink.frames, value)
	return true
}

make_loop :: proc(source: ^Fake_Source, sink: ^Fake_Sink) -> Loop {
	l: Loop
	init(
		&l,
		16,
		30,
		{data = rawptr(source), frame = fake_frame, lost = fake_lost, error = fake_error},
		{data = rawptr(sink), write = fake_write},
	)
	return l
}

@(test)
test_capture_pushes_only_due_frames :: proc(t: ^testing.T) {
	source := Fake_Source{buffer = make([]u8, 16)}
	defer delete(source.buffer)
	sink: Fake_Sink
	defer delete(sink.frames)
	l := make_loop(&source, &sink)
	defer destroy(&l)

	testing.expect(t, capture_step(&l, 0) == .Idle, "the first tick is not due yet")
	testing.expect(t, capture_step(&l, INTERVAL) == .Pushed, "the first interval pushes a frame")
	testing.expect(t, capture_step(&l, INTERVAL + 1_000_000) == .Idle, "a frame before the next tick waits")
	testing.expect(t, capture_step(&l, INTERVAL * 2) == .Pushed, "the second interval pushes a frame")
	testing.expect(t, l.captured == 2, "two frames were captured")
	testing.expect(t, l.drops == 0, "two frames fit without an eviction")
}

@(test)
test_capture_evicts_the_oldest_and_counts_drops :: proc(t: ^testing.T) {
	source := Fake_Source{buffer = make([]u8, 16)}
	defer delete(source.buffer)
	sink: Fake_Sink
	defer delete(sink.frames)
	l := make_loop(&source, &sink)
	defer destroy(&l)

	for tick in 1 ..= 8 {
		_ = capture_step(&l, INTERVAL * i64(tick))
	}
	testing.expectf(t, l.drops == 2, "two oldest frames were evicted, got %d", l.drops)
	testing.expect(t, l.captured == 8, "every frame was counted as captured")

	finish(&l, 6)
	for tick in 1 ..= 6 {
		testing.expect(t, encoder_step(&l, INTERVAL * i64(tick)) == .Wrote, "the queued frames encode")
	}
	testing.expect(t, len(sink.frames) == 6, "six frames were written")
	testing.expect(t, sink.frames[0] == 2, "the first two frames were evicted")
	testing.expect(t, l.encoded == 6, "the encoder claimed every output tick")
	for index in 1 ..< len(sink.frames) {
		testing.expect(t, sink.frames[index] >= sink.frames[index - 1], "frame order is preserved")
	}
}

@(test)
test_encoder_repeats_the_last_frame_for_late_ticks :: proc(t: ^testing.T) {
	source := Fake_Source{buffer = make([]u8, 16)}
	defer delete(source.buffer)
	sink: Fake_Sink
	defer delete(sink.frames)
	l := make_loop(&source, &sink)
	defer destroy(&l)

	_ = capture_step(&l, INTERVAL)
	testing.expect(t, encoder_step(&l, INTERVAL) == .Wrote, "the first tick writes the captured frame")
	testing.expect(t, encoder_step(&l, INTERVAL * 2) == .Wrote, "a late tick repeats the frame")
	testing.expect(t, encoder_step(&l, INTERVAL * 3) == .Wrote, "another late tick repeats again")
	testing.expect(t, len(sink.frames) == 3, "three output frames were written")
	testing.expect(t, sink.frames[0] == 0 && sink.frames[1] == 0 && sink.frames[2] == 0, "the same frame repeated")
	testing.expect(t, l.repeats == 2, "two ticks repeated the held frame")
	testing.expect(t, l.encoded == 3, "the encoder claimed three CFR ticks")
}

@(test)
test_encoder_stops_at_the_final_limit :: proc(t: ^testing.T) {
	source := Fake_Source{buffer = make([]u8, 16)}
	defer delete(source.buffer)
	sink: Fake_Sink
	defer delete(sink.frames)
	l := make_loop(&source, &sink)
	defer destroy(&l)

	_ = capture_step(&l, INTERVAL)
	_ = encoder_step(&l, INTERVAL)
	finish(&l, 3)
	testing.expect(t, encoder_step(&l, INTERVAL * 2) == .Wrote, "a tick after the close still writes")
	testing.expect(t, encoder_step(&l, INTERVAL * 3) == .Wrote, "the final tick writes")
	testing.expect(t, encoder_step(&l, INTERVAL * 4) == .Finished, "the final CFR limit finishes the encoder")
	testing.expect(t, len(sink.frames) == 3, "exactly the final frame count was written")
}

@(test)
test_encoder_idles_until_the_queue_is_finished :: proc(t: ^testing.T) {
	source := Fake_Source{buffer = make([]u8, 16)}
	defer delete(source.buffer)
	sink: Fake_Sink
	defer delete(sink.frames)
	l := make_loop(&source, &sink)
	defer destroy(&l)

	testing.expect(t, encoder_step(&l, INTERVAL) == .Idle, "an empty open queue waits")
	finish(&l, 0)
	testing.expect(t, encoder_step(&l, INTERVAL * 2) == .Finished, "an empty closed queue finishes")
}

@(test)
test_sink_failure_latches_and_stops_capture :: proc(t: ^testing.T) {
	source := Fake_Source{buffer = make([]u8, 16)}
	defer delete(source.buffer)
	sink := Fake_Sink{fail = true}
	defer delete(sink.frames)
	l := make_loop(&source, &sink)
	defer destroy(&l)

	_ = capture_step(&l, INTERVAL)
	testing.expect(t, encoder_step(&l, INTERVAL) == .Failed, "a sink failure fails the encoder")
	testing.expect(t, failed(&l), "the failure is latched")
	testing.expect(t, capture_step(&l, INTERVAL * 2) == .Failed, "capture stops after the encoder fails")
	testing.expect(t, error_text(&l) == "the encoder stopped accepting frames", "the failure names the encoder")
}

@(test)
test_capture_reports_source_loss_once :: proc(t: ^testing.T) {
	source := Fake_Source{buffer = make([]u8, 16), lost = true, reason = "capture stopped"}
	defer delete(source.buffer)
	sink: Fake_Sink
	defer delete(sink.frames)
	l := make_loop(&source, &sink)
	defer destroy(&l)

	testing.expect(t, capture_step(&l, INTERVAL) == .Failed, "a lost source fails the capture step")
	testing.expect(t, error_text(&l) == "capture stopped", "the source error is kept")
	testing.expect(t, capture_step(&l, INTERVAL * 2) == .Failed, "the failure stays latched")
}
