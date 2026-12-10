package mf

import "core:testing"

import "keyframe"

// A forward-retain port fake: the read is the decode step and the retain is the
// retention copy. The port has no cache-texture operation, so a run that only
// retains cannot copy into a cache texture.
Fake_Forward :: struct {
	reads:        int,
	retains:      int,
	next_index:   int,
	cancel_after: int,
	reject_at:    int,
}

fake_forward_cancel :: proc(userdata: rawptr) -> bool {
	fake := cast(^Fake_Forward)userdata
	return fake.cancel_after > 0 && fake.reads >= fake.cancel_after
}

fake_forward_read :: proc(userdata: rawptr) -> (index: int, ts, dur: i64, ok: bool) {
	fake := cast(^Fake_Forward)userdata
	fake.reads += 1
	index = fake.next_index
	fake.next_index += 1
	return index, i64(index) * 333333, 333333, true
}

fake_forward_retain :: proc(userdata: rawptr, _: i64, _: i64, _: i64) -> bool {
	fake := cast(^Fake_Forward)userdata
	if fake.reject_at > 0 && fake.reads >= fake.reject_at {
		return false
	}
	fake.retains += 1
	return true
}

fake_forward_port :: proc(fake: ^Fake_Forward) -> Forward_Port {
	return {
		userdata = rawptr(fake),
		read_next = fake_forward_read,
		retain = fake_forward_retain,
		cancel = fake_forward_cancel,
	}
}

@(test)
test_forward_retain_retains_without_a_cache_copy :: proc(t: ^testing.T) {
	fake := Fake_Forward{}
	report := forward_retain(fake_forward_port(&fake), 1000, 5)
	testing.expect_value(t, report.retained, 5)
	testing.expect_value(t, report.last_index, 4)
	testing.expect_value(t, fake.reads, 5)
	testing.expect_value(t, fake.retains, 5)
	testing.expect(t, !report.cancelled, "an uninterrupted run is not cancelled")
}

@(test)
test_forward_retain_cancels_between_frames :: proc(t: ^testing.T) {
	fake := Fake_Forward{cancel_after = 2}
	report := forward_retain(fake_forward_port(&fake), 1000, 5)
	testing.expect_value(t, report.retained, 2)
	testing.expect_value(t, fake.reads, 2)
	testing.expect(t, report.cancelled, "the cancel predicate stopped the run")
}

@(test)
test_forward_retain_stops_on_a_rejected_push :: proc(t: ^testing.T) {
	fake := Fake_Forward{reject_at = 3}
	report := forward_retain(fake_forward_port(&fake), 1000, 5)
	testing.expect_value(t, report.retained, 2)
	testing.expect_value(t, fake.reads, 3)
	testing.expect_value(t, fake.retains, 2)
}

@(test)
test_forward_retain_needs_an_open_retaining_reader :: proc(t: ^testing.T) {
	reader := Reader{}
	report := retain_forward(&reader, 1000, 5, nil, nil)
	testing.expect_value(t, report.retained, 0)
	testing.expect_value(t, report.last_index, -1)
}

@(test)
test_forward_gop_boundary_stops_at_the_end :: proc(t: ^testing.T) {
	testing.expect(t, forward_gop_boundary(900, 1000, 100, true), "the last frame before the end is the boundary")
	testing.expect(t, forward_gop_boundary(1000, 1000, 100, true), "at the end stops")
	testing.expect(t, !forward_gop_boundary(800, 1000, 100, true), "well inside the GOP continues")
	testing.expect(t, !forward_gop_boundary(900, 0, 100, false), "an unknown end never stops")
}

@(test)
test_gop_end_comes_from_the_index :: proc(t: ^testing.T) {
	reader := Reader{}
	defer keyframe.destroy(&reader.keyframes)
	keyframe.configure(&reader.keyframes, 8)
	keyframe.record(&reader.keyframes, 100)
	_, ok := gop_end(&reader, 150)
	testing.expect(t, !ok, "a trailing GOP has no known end")
	keyframe.record(&reader.keyframes, 200)
	end, found := gop_end(&reader, 150)
	testing.expect(t, found)
	testing.expect_value(t, end, i64(200))
}

@(test)
test_forward_boundary_uses_the_request_span_not_the_position :: proc(t: ^testing.T) {
	index: keyframe.Index
	defer keyframe.destroy(&index)
	keyframe.configure(&index, 8)
	keyframe.record(&index, 0)
	keyframe.record(&index, 1_000_000)

	request_span := keyframe.gop_span(&index, 500_000)
	position_span := keyframe.gop_span(&index, 1_000_000)
	testing.expect(t, request_span.has_end, "the request's GOP end is known")
	testing.expect(t, !position_span.has_end, "the boundary keyframe's own span has no end")
	testing.expect(
		t,
		forward_gop_boundary(1_000_000, request_span.end, 333_333, request_span.has_end),
		"the request's end stops a reader parked on the boundary",
	)
	testing.expect(
		t,
		!forward_gop_boundary(500_000, request_span.end, 333_333, request_span.has_end),
		"inside the request's GOP the read continues",
	)
}

@(test)
test_frame_duration_falls_back_to_the_nominal_interval :: proc(t: ^testing.T) {
	testing.expect_value(t, frame_duration(0, 333333), i64(333333))
	testing.expect_value(t, frame_duration(-1, 333333), i64(333333))
	testing.expect_value(t, frame_duration(400000, 333333), i64(400000))
	testing.expect_value(t, frame_duration(0, 0), i64(0))
}

@(test)
test_forward_read_latches_an_error_when_the_read_loop_is_exhausted :: proc(t: ^testing.T) {
	reader := Reader{}
	source := Fake_Source{starve = true}
	reader.reader = fake_source(&source)

	_, _, _, ok := read_forward_sample(&reader, -1, false)

	testing.expect(t, !ok, "a starving stream returns no sample")
	testing.expect(t, reader.error, "the exhausted loop latches an error")
	testing.expect(t, !reader.eos, "exhaustion is not reported as end of stream")
}
