package mf

import "core:testing"

import win32 "core:sys/windows"
import d3d11 "vendor:directx/d3d11"

import "keyframe"
import "window"

// A backward-retain port fake: the seek repositions the fake stream, the read is
// the decode step and the retain is the retention copy.
Fake_Backward :: struct {
	reads:        int,
	retains:      int,
	seeks:        int,
	seek_target:  i64,
	next_ts:      i64,
	step:         i64,
	eos_after:    int,
	cancel_after: int,
	reject_at:    int,
}

fake_backward_seek :: proc(userdata: rawptr, target: i64) -> bool {
	fake := cast(^Fake_Backward)userdata
	fake.seeks += 1
	fake.seek_target = target
	fake.next_ts = target
	return true
}

fake_backward_read :: proc(userdata: rawptr) -> (ts, dur: i64, ok: bool) {
	fake := cast(^Fake_Backward)userdata
	if fake.eos_after > 0 && fake.reads >= fake.eos_after {
		return 0, 0, false
	}
	fake.reads += 1
	ts = fake.next_ts
	fake.next_ts += fake.step
	return ts, fake.step, true
}

fake_backward_retain :: proc(userdata: rawptr, _: i64, _: i64) -> bool {
	fake := cast(^Fake_Backward)userdata
	if fake.reject_at > 0 && fake.reads >= fake.reject_at {
		return false
	}
	fake.retains += 1
	return true
}

fake_backward_cancel :: proc(userdata: rawptr) -> bool {
	fake := cast(^Fake_Backward)userdata
	return fake.cancel_after > 0 && fake.reads >= fake.cancel_after
}

fake_backward_port :: proc(fake: ^Fake_Backward) -> Backward_Port {
	return {
		userdata = rawptr(fake),
		seek = fake_backward_seek,
		read_next = fake_backward_read,
		retain = fake_backward_retain,
		cancel = fake_backward_cancel,
	}
}

@(test)
test_backward_retain_retains_the_span_and_not_the_boundary :: proc(t: ^testing.T) {
	fake := Fake_Backward{step = 100}
	cursor := prefetch_cursor_empty()
	report := backward_retain(fake_backward_port(&fake), &cursor, 1000, 1500, -1, 10)
	testing.expect_value(t, report.retained, 5)
	testing.expect(t, report.reached_end, "the boundary sample ends the span")
	testing.expect_value(t, fake.reads, 6)
	testing.expect_value(t, fake.retains, 5)
	testing.expect(t, cursor.done, "the completed span is marked done")
}

@(test)
test_backward_retain_continues_the_same_span_without_a_seek :: proc(t: ^testing.T) {
	fake := Fake_Backward{step = 100}
	cursor := prefetch_cursor_empty()
	first := backward_retain(fake_backward_port(&fake), &cursor, 1000, 2000, -1, 3)
	second := backward_retain(fake_backward_port(&fake), &cursor, 1000, 2000, -1, 3)
	testing.expect_value(t, fake.seeks, 1)
	testing.expect_value(t, first.retained, 3)
	testing.expect_value(t, second.retained, 3)
	testing.expect_value(t, fake.reads, 6)
	testing.expect_value(t, fake.retains, 6)
}

@(test)
test_backward_retain_completed_span_is_a_noop :: proc(t: ^testing.T) {
	fake := Fake_Backward{step = 100}
	cursor := prefetch_cursor_empty()
	_ = backward_retain(fake_backward_port(&fake), &cursor, 1000, 1200, -1, 5)
	reads := fake.reads
	report := backward_retain(fake_backward_port(&fake), &cursor, 1000, 1200, -1, 5)
	testing.expect_value(t, report.retained, 0)
	testing.expect_value(t, fake.reads, reads)
	testing.expect_value(t, fake.seeks, 1)
}

@(test)
test_backward_retain_new_span_seeks_again :: proc(t: ^testing.T) {
	fake := Fake_Backward{step = 100}
	cursor := prefetch_cursor_empty()
	_ = backward_retain(fake_backward_port(&fake), &cursor, 1000, 1200, -1, 5)
	_ = backward_retain(fake_backward_port(&fake), &cursor, 500, 1000, -1, 5)
	testing.expect_value(t, fake.seeks, 2)
	testing.expect_value(t, fake.seek_target, i64(500))
}

@(test)
test_backward_retain_cancels_between_frames :: proc(t: ^testing.T) {
	fake := Fake_Backward{step = 100, cancel_after = 2}
	cursor := prefetch_cursor_empty()
	report := backward_retain(fake_backward_port(&fake), &cursor, 1000, 2000, -1, 5)
	testing.expect_value(t, report.retained, 2)
	testing.expect_value(t, fake.reads, 2)
	testing.expect(t, report.cancelled, "the cancel predicate stopped the run")
	testing.expect_value(t, cursor.start, i64(-1))
}

@(test)
test_backward_retain_stops_on_a_rejected_push :: proc(t: ^testing.T) {
	fake := Fake_Backward{step = 100, reject_at = 3}
	cursor := prefetch_cursor_empty()
	report := backward_retain(fake_backward_port(&fake), &cursor, 1000, 2000, -1, 5)
	testing.expect_value(t, report.retained, 2)
	testing.expect_value(t, fake.reads, 3)
	testing.expect_value(t, fake.retains, 2)
}

@(test)
test_backward_retain_from_skips_retention_but_keeps_reading :: proc(t: ^testing.T) {
	fake := Fake_Backward{step = 100}
	cursor := prefetch_cursor_empty()
	report := backward_retain(fake_backward_port(&fake), &cursor, 1000, 1500, 1300, 10)
	testing.expect_value(t, report.retained, 2)
	testing.expect_value(t, fake.reads, 6)
	testing.expect_value(t, fake.retains, 2)
	testing.expect(t, report.reached_end, "reading continues past the skipped frames")
}

@(test)
test_backward_retain_needs_an_open_retaining_reader :: proc(t: ^testing.T) {
	reader := Reader{}
	report := retain_backward(&reader, 1000, 2000, 5, nil, nil)
	testing.expect_value(t, report.retained, 0)
	testing.expect(t, !report.reached_end && !report.cancelled, "a closed reader does nothing")
	testing.expect_value(t, reader.seeks, 0)
}

// A minimal source-reader vtable: SetCurrentPosition repositions and ReadSample
// hands out the fake sample at `next_ts`.
Fake_Source :: struct {
	reader:      IMFSourceReader,
	vtbl:        IMFSourceReader_VTable,
	seek_count:  int,
	seek_target: i64,
	read_count:  int,
	next_ts:     i64,
	output:      Fake_Sample,
}

fake_source_set_position :: proc "system" (
	this: ^IMFSourceReader,
	_: ^GUID,
	position: ^PROPVARIANT,
) -> HRESULT {
	fake := cast(^Fake_Source)this
	fake.seek_count += 1
	fake.seek_target = position.value.hVal
	return 0
}

fake_source_read_sample :: proc "system" (
	this: ^IMFSourceReader,
	_: u32,
	_: u32,
	actual_stream: ^u32,
	stream_flags: ^u32,
	timestamp: ^i64,
	sample: ^^IMFSample,
) -> HRESULT {
	fake := cast(^Fake_Source)this
	fake.read_count += 1
	ts := fake.next_ts
	fake.next_ts += 333333
	if actual_stream != nil {
		actual_stream^ = 0
	}
	if stream_flags != nil {
		stream_flags^ = 0
	}
	if timestamp != nil {
		timestamp^ = ts
	}
	if sample != nil {
		fake.output.ts = ts
		sample^ = &fake.output.sample
	}
	return 0
}

fake_source :: proc(fake: ^Fake_Source) -> ^IMFSourceReader {
	fake.vtbl.SetCurrentPosition = fake_source_set_position
	fake.vtbl.ReadSample = fake_source_read_sample
	fake.reader.vtbl = &fake.vtbl
	_ = fake_sample(&fake.output)
	return &fake.reader
}

// A minimal sample vtable: the timestamp and duration reads plus Release.
Fake_Sample :: struct {
	sample:   IMFSample,
	vtbl:     IMFSample_VTable,
	releases: int,
	ts:       i64,
	dur:      i64,
}

fake_sample_release :: proc "system" (this: ^win32.IUnknown) -> win32.ULONG {
	fake := cast(^Fake_Sample)this
	fake.releases += 1
	return 0
}

fake_sample_time :: proc "system" (this: ^IMFSample, sample_time: ^i64) -> HRESULT {
	fake := cast(^Fake_Sample)this
	sample_time^ = fake.ts
	return 0
}

fake_sample_duration :: proc "system" (this: ^IMFSample, sample_duration: ^i64) -> HRESULT {
	fake := cast(^Fake_Sample)this
	sample_duration^ = fake.dur
	return 0
}

// No attributes are present, so the clean-point read reports not-found.
fake_sample_get_uint32 :: proc "system" (this: ^IMFAttributes, _: ^GUID, _: ^u32) -> HRESULT {
	return HRESULT(0xC00D36B4)
}

fake_sample :: proc(fake: ^Fake_Sample) -> ^IMFSample {
	fake.vtbl.Release = fake_sample_release
	fake.vtbl.GetSampleTime = fake_sample_time
	fake.vtbl.GetSampleDuration = fake_sample_duration
	fake.vtbl.GetUINT32 = fake_sample_get_uint32
	fake.sample.vtbl = &fake.vtbl
	return &fake.sample
}

@(test)
test_seek_prefetch_is_additive_and_releases_delivery_samples :: proc(t: ^testing.T) {
	reader := Reader{}
	defer window.destroy(&reader.retained.store)
	source := Fake_Source{}
	reader.reader = fake_source(&source)
	outcome := window.push_with(
		&reader.retained.store,
		500,
		400,
		1,
		Entry{texture = cast(^d3d11.ITexture2D)(uintptr(1))},
		window.Limits{frames = 8, bytes = 64},
		{},
		nil,
		nil,
	)
	testing.expect_value(t, outcome, window.Push_Outcome.Stored)
	held := Fake_Sample{}
	reader.held = fake_sample(&held)
	reader.held_ts = 500
	pending := Fake_Sample{}
	reader.pending = fake_sample(&pending)
	reader.pending_ts = 600

	state := Backward_Reader{r = &reader}
	ok := backward_reader_seek(rawptr(&state), 1000)
	testing.expect(t, ok, "the fake source accepts the seek")
	testing.expect_value(t, source.seek_count, 1)
	testing.expect_value(t, source.seek_target, i64(1000))
	testing.expect_value(t, reader.position, i64(-1))
	testing.expect(t, !reader.eos, "the seek clears eos")
	testing.expect(t, !reader.error, "the seek clears error")
	testing.expect(t, reader.after_seek, "the next sample is treated as a keyframe")
	testing.expect_value(t, reader.seeks, 1)
	testing.expect_value(t, window.count(&reader.retained.store), 1)
	testing.expect_value(t, reader.retained.store.slots[0].ts, i64(500))
	testing.expect(t, reader.held == nil, "held is released before the seek")
	testing.expect(t, reader.pending == nil, "pending is released before the seek")
	testing.expect_value(t, held.releases, 1)
	testing.expect_value(t, pending.releases, 1)
}

@(test)
test_scrub_head_backward_follows_the_requests :: proc(t: ^testing.T) {
	testing.expect(t, !scrub_head_backward(-1, 100), "the first request has no head")
	testing.expect(t, scrub_head_backward(1000, 500), "a lower request is backward")
	testing.expect(t, !scrub_head_backward(1000, 1000), "the same request is not backward")
	testing.expect(t, !scrub_head_backward(1000, 1500), "a higher request is forward")
}

@(test)
test_seek_keeps_the_scrub_head :: proc(t: ^testing.T) {
	reader := Reader{}
	source := Fake_Source{}
	reader.reader = fake_source(&source)
	reader.scrub_last_ts = 1000
	ok := seek_100ns(&reader, 100)
	testing.expect(t, ok, "the fake source accepts the seek")
	testing.expect_value(t, reader.scrub_last_ts, i64(1000))
}

@(test)
test_lookback_position_still_takes_the_retention_path :: proc(t: ^testing.T) {
	reader := Reader{}
	defer window.destroy(&reader.retained.store)
	source := Fake_Source{}
	reader.reader = fake_source(&source)
	reader.retention_enabled = true
	reader.position = 0
	reader.scrub_last_ts = 1000
	texture := cast(^d3d11.ITexture2D)(uintptr(1))
	outcome := window.push_with(
		&reader.retained.store,
		500,
		400,
		1,
		Entry{texture = texture},
		window.Limits{frames = 8, bytes = 64},
		{},
		nil,
		nil,
	)
	testing.expect_value(t, outcome, window.Push_Outcome.Stored)

	frame, ok := read_frame_sample(&reader, 500.0 / 1e7)
	testing.expect(t, ok, "a retained frame covers the backward request")
	testing.expect(t, frame.texture == texture, "the retained texture is served")
	testing.expect_value(t, reader.retain_serves, 1)
	testing.expect_value(t, reader.seeks, 0)
	testing.expect_value(t, reader.scrub_last_ts, i64(500))
}

// A lookback prefetch leaves the decoder at a disposable position with no
// delivered sample to resume from, so the next serve decode must reposition:
// reading forward from the prefetch position can starve or serve the wrong
// frame.
@(test)
test_prefetch_displacement_forces_the_next_serve_to_seek :: proc(t: ^testing.T) {
	reader := Reader{}
	defer {
		release_sample(&reader.held)
		release_sample(&reader.pending)
		keyframe.destroy(&reader.keyframes)
		window.destroy(&reader.retained.store)
	}
	source := Fake_Source{next_ts = 5000000}
	reader.reader = fake_source(&source)
	reader.fps_n, reader.fps_d = 30, 1

	testing.expect(t, seek_prefetch(&reader, 1000000), "the prefetch seek succeeds")
	sample, _, _, read := read_backward_sample(&reader)
	release_sample(&sample)
	testing.expect(t, read, "the prefetch reads one sample")
	testing.expect_value(t, reader.position, i64(5000000))
	testing.expect(t, reader.prefetch_displaced, "the prefetch marks the stream displaced")

	_, ok := read_frame_sample(&reader, 0.55)
	testing.expect(t, ok, "the serve decodes after repositioning")
	testing.expect_value(t, source.seek_count, 2)
	testing.expect(t, !reader.prefetch_displaced, "the serve seek settles the displacement")
}
