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
	resumes:      int,
	seek_target:  i64,
	next_ts:      i64,
	step:         i64,
	eos_after:    int,
	soft_after:   int,
	error_after:  int,
	cancel_after: int,
	reject_at:    int,
	head:         i64,
	last_request: i64,
	position:     i64,
}

fake_backward_seek :: proc(userdata: rawptr, target: i64) -> bool {
	fake := cast(^Fake_Backward)userdata
	fake.seeks += 1
	fake.seek_target = target
	fake.next_ts = target
	fake.position = -1
	return true
}

fake_backward_resume :: proc(userdata: rawptr) {
	fake := cast(^Fake_Backward)userdata
	fake.resumes += 1
}

fake_backward_read :: proc(userdata: rawptr) -> (ts, dur: i64, stop: Read_Stop) {
	fake := cast(^Fake_Backward)userdata
	if fake.soft_after > 0 && fake.reads >= fake.soft_after {
		return 0, 0, .Allocator_Empty
	}
	if fake.eos_after > 0 && fake.reads >= fake.eos_after {
		return 0, 0, .End_Of_Stream
	}
	if fake.error_after > 0 && fake.reads >= fake.error_after {
		return 0, 0, .Error
	}
	fake.reads += 1
	ts = fake.next_ts
	fake.next_ts += fake.step
	fake.position = ts
	return ts, fake.step, .Ok
}

fake_backward_retain :: proc(userdata: rawptr, request, _: i64, _: i64) -> bool {
	fake := cast(^Fake_Backward)userdata
	fake.last_request = request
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
		resume = fake_backward_resume,
		read_next = fake_backward_read,
		retain = fake_backward_retain,
		cancel = fake_backward_cancel,
		head = fake.head,
		position = fake.position,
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
	testing.expect_value(t, cursor.start, i64(1000))
	testing.expect(t, cursor.interrupted, "the cursor survives a cancellation for a resume")
}

@(test)
test_backward_retain_keeps_a_soft_stop_and_resets_a_hard_stop :: proc(t: ^testing.T) {
	soft := Fake_Backward{step = 100, soft_after = 1}
	cursor := prefetch_cursor_empty()
	_ = backward_retain(fake_backward_port(&soft), &cursor, 1000, 5000, -1, 5)
	testing.expect_value(t, cursor.start, i64(1000))
	testing.expect(t, cursor.interrupted, "an allocator-empty stop stays resumable")

	hard := Fake_Backward{step = 100, eos_after = 1}
	cursor = prefetch_cursor_empty()
	_ = backward_retain(fake_backward_port(&hard), &cursor, 1000, 5000, -1, 5)
	testing.expect_value(t, cursor.start, i64(-1))
	testing.expect(t, !cursor.interrupted, "EOS does not leave a resumable cursor")

	failing := Fake_Backward{step = 100, error_after = 1}
	cursor = prefetch_cursor_empty()
	_ = backward_retain(fake_backward_port(&failing), &cursor, 1000, 5000, -1, 5)
	testing.expect_value(t, cursor.start, i64(-1))
	testing.expect(t, !cursor.interrupted, "an error does not leave a resumable cursor")
}

// A resume drops the delivery samples the decoder holds, exactly once for the
// first Continue after a cancel and never for an uninterrupted Continue.
@(test)
test_backward_retain_resumes_once_after_a_cancel_and_not_for_a_plain_continue :: proc(t: ^testing.T) {
	fake := Fake_Backward{step = 100, cancel_after = 2}
	cursor := prefetch_cursor_empty()
	_ = backward_retain(fake_backward_port(&fake), &cursor, 1000, 5000, -1, 5)
	testing.expect_value(t, fake.resumes, 0)

	fake.cancel_after = 0
	_ = backward_retain(fake_backward_port(&fake), &cursor, 1000, 5000, -1, 1)
	testing.expect_value(t, fake.resumes, 1)

	_ = backward_retain(fake_backward_port(&fake), &cursor, 1000, 5000, -1, 1)
	testing.expect_value(t, fake.resumes, 1)
}

@(test)
test_prefetch_resume_decides_by_span_and_position :: proc(t: ^testing.T) {
	inside := Prefetch_Cursor{start = 1000, end = 2000}
	testing.expect_value(
		t,
		prefetch_resume(prefetch_cursor_empty(), 1000, 2000, 1200),
		Prefetch_Resume.Seek,
	)
	testing.expect_value(t, prefetch_resume(inside, 1000, 2000, 1000), Prefetch_Resume.Continue)
	testing.expect_value(t, prefetch_resume(inside, 1000, 2000, 1200), Prefetch_Resume.Continue)
	testing.expect_value(t, prefetch_resume(inside, 1000, 2000, 999), Prefetch_Resume.Seek)
	testing.expect_value(t, prefetch_resume(inside, 1000, 2000, 2000), Prefetch_Resume.Seek)
	testing.expect_value(t, prefetch_resume(inside, 500, 1000, 1200), Prefetch_Resume.Seek)
	finished := Prefetch_Cursor{start = 1000, end = 2000, done = true}
	testing.expect_value(t, prefetch_resume(finished, 1000, 2000, 2500), Prefetch_Resume.Done)
}

// A cancelled lookback keeps its cursor, so the next window resumes from the
// reader position instead of seeking back to the GOP start. A serve that moves
// the reader outside the span forces exactly one seek.
@(test)
test_backward_retain_resumes_after_cancel_until_a_serve_displaces_it :: proc(t: ^testing.T) {
	fake := Fake_Backward{step = 100, cancel_after = 2}
	cursor := prefetch_cursor_empty()
	first := backward_retain(fake_backward_port(&fake), &cursor, 1000, 5000, -1, 5)
	testing.expect(t, first.cancelled, "the first window is interrupted")
	testing.expect_value(t, fake.seeks, 1)
	testing.expect(
		t,
		fake.position >= 1000 && fake.position < 5000,
		"the reader stopped inside the span",
	)

	fake.cancel_after = 0
	second := backward_retain(fake_backward_port(&fake), &cursor, 1000, 5000, -1, 2)
	testing.expect_value(t, second.retained, 2)
	testing.expect_value(t, fake.seeks, 1)

	fake.position = 9_000_000 // an intervening serve moved the reader
	_ = backward_retain(fake_backward_port(&fake), &cursor, 1000, 5000, -1, 1)
	testing.expect_value(t, fake.seeks, 2)
}

@(test)
test_backward_resume_releases_delivery_samples_without_seeking :: proc(t: ^testing.T) {
	reader := Reader{}
	source := Fake_Source{}
	reader.reader = fake_source(&source)
	held := Fake_Sample{}
	reader.held = fake_sample(&held)
	reader.held_ts = 500
	pending := Fake_Sample{}
	reader.pending = fake_sample(&pending)
	reader.pending_ts = 600

	state := Backward_Reader{r = &reader}
	backward_reader_resume(rawptr(&state))
	testing.expect(t, reader.held == nil, "held is released before a resumed read")
	testing.expect(t, reader.pending == nil, "pending is released before a resumed read")
	testing.expect_value(t, held.releases, 1)
	testing.expect_value(t, pending.releases, 1)
	testing.expect_value(t, reader.held_ts, i64(-1))
	testing.expect_value(t, reader.pending_ts, i64(-1))
	testing.expect_value(t, source.seek_count, 0)
}

@(test)
test_retention_clear_resets_the_lookback_cursor :: proc(t: ^testing.T) {
	reader := Reader{}
	defer window.destroy(&reader.retained.store)
	reader.prefetch = Prefetch_Cursor{start = 1000, end = 2000, interrupted = true}
	retention_reset(&reader)
	testing.expect_value(t, reader.prefetch.start, i64(-1))
	testing.expect(t, !reader.prefetch.interrupted, "a cleared window is not resumable")

	reader.retained.has_desc = true
	reader.retained.desc = {Width = 1, Height = 1, Format = .B8G8R8A8_UNORM}
	reader.prefetch = Prefetch_Cursor{start = 1000, end = 2000, interrupted = true}
	_, ok := acquire_texture(&reader, {Width = 2, Height = 1, Format = .B8G8R8A8_UNORM})
	testing.expect(t, !ok, "no device creates no texture")
	testing.expect_value(t, reader.prefetch.start, i64(-1))
	testing.expect(t, !reader.prefetch.interrupted, "a size change is not resumable")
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
	starve:      bool,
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
	if fake.starve {
		if sample != nil {
			sample^ = nil
		}
		return 0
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
	sample, _, _, stop := read_backward_sample(&reader)
	release_sample(&sample)
	testing.expect(t, stop == .Ok, "the prefetch reads one sample")
	testing.expect_value(t, reader.position, i64(5000000))
	testing.expect(t, reader.prefetch_displaced, "the prefetch marks the stream displaced")

	_, ok := read_frame_sample(&reader, 0.55)
	testing.expect(t, ok, "the serve decodes after repositioning")
	testing.expect_value(t, source.seek_count, 2)
	testing.expect(t, !reader.prefetch_displaced, "the serve seek settles the displacement")
}

@(test)
test_lookback_partition_request_falls_back_to_the_sample :: proc(t: ^testing.T) {
	testing.expect_value(t, lookback_partition_request(-1, 500), i64(500))
	testing.expect_value(t, lookback_partition_request(900, 500), i64(900))
	testing.expect_value(t, lookback_partition_request(900, 900), i64(900))
}

// The backward prefetch loop must hand the anchored head to the retain port;
// the adapter must not re-anchor with the physical sample it just read.
@(test)
test_backward_retain_anchors_the_prefetch_partition_on_the_scrub_head :: proc(t: ^testing.T) {
	fake := Fake_Backward{step = 100, head = 9_000_000, last_request = -2}
	cursor := prefetch_cursor_empty()
	report := backward_retain(fake_backward_port(&fake), &cursor, 1000, 1200, -1, 2)
	testing.expect_value(t, report.retained, 2)
	testing.expect_value(t, fake.last_request, i64(9_000_000))
}

// A backward prefetch reads GOP N-1 while the user's head is still in GOP N.
// The partition must anchor on the head, or every head-GOP frame beyond the
// reversal reserve becomes a rank-0 victim and a small backward serve misses.
@(test)
test_backward_prefetch_anchored_on_the_head_cannot_evict_the_head_gop :: proc(t: ^testing.T) {
	reader := Reader{}
	defer {
		window.destroy(&reader.retained.store)
		keyframe.destroy(&reader.keyframes)
	}
	keyframe.configure(&reader.keyframes, 8)
	keyframe.record(&reader.keyframes, 0)
	keyframe.record(&reader.keyframes, 5_000_000)
	keyframe.record(&reader.keyframes, 10_000_000)
	reader.fps_n, reader.fps_d = 30, 1
	reader.scrub_last_ts = 9_000_000 // head in GOP [5_000_000, 10_000_000)

	head_ts := i64(9_000_000)
	head_partition, _ := retain_partition(&reader, reader.scrub_last_ts)
	head_outcome := window.push_with(
		&reader.retained.store,
		head_ts,
		333_333,
		1,
		Entry{texture = cast(^d3d11.ITexture2D)(uintptr(1))},
		window.Limits{frames = 1, bytes = 64},
		{partition = head_partition, kind = .Active},
		nil,
		nil,
	)
	testing.expect_value(t, head_outcome, window.Push_Outcome.Stored)

	sample_ts := i64(1_000_000) // backward prefetch deep in the previous GOP
	// Anchored on the sample, the head frame sits outside the reserve and would
	// be a rank-0 eviction victim; this is the regression the anchor prevents.
	sample_partition, _ := retain_partition(&reader, sample_ts)
	testing.expect_value(t, retain_kind(sample_partition, head_ts), window.Kind.Prefetch)

	request := lookback_partition_request(reader.scrub_last_ts, sample_ts)
	testing.expect_value(t, request, head_ts)
	prefetch_partition, _ := retain_partition(&reader, request)
	outcome := window.push_with(
		&reader.retained.store,
		sample_ts,
		333_333,
		1,
		Entry{texture = cast(^d3d11.ITexture2D)(uintptr(2))},
		window.Limits{frames = 1, bytes = 64},
		{partition = prefetch_partition, kind = .Prefetch},
		nil,
		nil,
	)
	testing.expect_value(t, outcome, window.Push_Outcome.Rejected)
	index, found := retain_find(&reader.retained, head_ts)
	testing.expect(t, found, "the head GOP frame survives a backward prefetch")
	testing.expect_value(t, index, 0)
}

@(test)
test_prefetch_partition_with_an_unknown_gop_end_pins_the_head :: proc(t: ^testing.T) {
	reader := Reader{}
	defer {
		window.destroy(&reader.retained.store)
		keyframe.destroy(&reader.keyframes)
	}
	keyframe.configure(&reader.keyframes, 8)
	keyframe.record(&reader.keyframes, 0)
	keyframe.record(&reader.keyframes, 5_000_000)
	reader.fps_n, reader.fps_d = 30, 1
	reader.scrub_last_ts = 7_000_000 // trailing GOP, no recorded end

	partition, gop_frames := retain_partition(
		&reader,
		lookback_partition_request(reader.scrub_last_ts, 1_000_000),
	)
	testing.expect(t, window.in_range(partition.active, reader.scrub_last_ts), "the trailing GOP is pinned")
	testing.expect_value(t, gop_frames, 0)

	outcome := window.push_with(
		&reader.retained.store,
		1_000_000,
		333_333,
		1,
		Entry{},
		window.Limits{frames = 1, bytes = 64},
		{partition = partition, kind = .Prefetch},
		nil,
		nil,
	)
	testing.expect_value(t, outcome, window.Push_Outcome.Stored)
}

@(test)
test_prefetch_free_denies_an_unknown_gop_end :: proc(t: ^testing.T) {
	reader := Reader{}
	defer keyframe.destroy(&reader.keyframes)
	keyframe.configure(&reader.keyframes, 8)
	keyframe.record(&reader.keyframes, 0)
	keyframe.record(&reader.keyframes, 5_000_000)
	reader.retained.has_desc = true
	reader.retained.desc = {Width = 320, Height = 180, Format = .B8G8R8A8_UNORM}
	reader.retained.limits = {frames = 64, bytes = 64 * 320 * 180 * 4}
	reader.fps_n, reader.fps_d = 30, 1

	reader.scrub_last_ts = 7_000_000
	testing.expect_value(t, prefetch_free(&reader), 0)

	reader.scrub_last_ts = 4_000_000
	testing.expect(t, prefetch_free(&reader) > 0, "a known GOP end leaves prefetch room")
}

@(test)
test_next_sample_latches_an_error_when_the_read_loop_is_exhausted :: proc(t: ^testing.T) {
	reader := Reader{}
	source := Fake_Source{starve = true}
	reader.reader = fake_source(&source)

	_, _, _, ok := next_sample(&reader)

	testing.expect(t, !ok, "a starving stream returns no sample")
	testing.expect(t, reader.error, "the exhausted loop latches an error")
	testing.expect(t, !reader.eos, "exhaustion is not reported as end of stream")
}

@(test)
test_backward_read_latches_an_error_when_the_read_loop_is_exhausted :: proc(t: ^testing.T) {
	reader := Reader{}
	source := Fake_Source{starve = true}
	reader.reader = fake_source(&source)

	_, _, _, stop := read_backward_sample(&reader)

	testing.expect_value(t, stop, Read_Stop.Error)
	testing.expect(t, reader.error, "the exhausted loop latches an error")
	testing.expect(t, !reader.eos, "exhaustion is not reported as end of stream")
}
