package mf

import "core:time"

// Backward lookback prefetch: decode the previous GOP into the retention store
// as best-effort Prefetch frames while the drag consumes the current one. The
// seek is additive (it never clears the window), so the active GOP's retained
// frames survive; capacity is enforced only by eviction.
//
// The cursor continues a span across calls: the scrub worker calls this once per
// delivered frame with a small budget, so a seek per call would restart the
// lookback every time.

MF_E_SAMPLEALLOCATOR_EMPTY :: u32(0xC00D4A3E)

Prefetch_Cursor :: struct {
	start: i64,
	end:   i64,
	next:  i64,
	done:  bool,
}

prefetch_cursor_empty :: proc() -> Prefetch_Cursor {
	return {start = -1, end = -1, next = -1}
}

Prefetch_Resume :: enum u8 {
	Seek,
	Continue,
	Done,
}

// Whether this call needs a seek (new span), continues an unfinished one, or
// has already completed it.
prefetch_resume :: proc(cursor: Prefetch_Cursor, span_start, span_end: i64) -> Prefetch_Resume {
	if cursor.start != span_start || cursor.end != span_end {
		return .Seek
	}
	if cursor.done {
		return .Done
	}
	return .Continue
}

Backward_Port :: struct {
	userdata:  rawptr,
	seek:      proc(userdata: rawptr, target: i64) -> bool,
	read_next: proc(userdata: rawptr) -> (ts, dur: i64, ok: bool),
	retain:    proc(userdata: rawptr, ts, dur: i64) -> bool,
	// Checked before every read: a newer request waits at most one frame.
	cancel:    proc(userdata: rawptr) -> bool,
}

Backward_Report :: struct {
	retained:    int,
	reached_end: bool,
	cancelled:   bool,
}

// Retains up to `budget` frames in [span_start, span_end), resuming an
// unfinished span from the physical position and retaining only frames at or
// past `retain_from`. A sample at or past span_end is the boundary and is not
// retained; a rejected retain stops the run.
backward_retain :: proc(
	port: Backward_Port,
	cursor: ^Prefetch_Cursor,
	span_start, span_end, retain_from: i64,
	budget: int,
) -> Backward_Report {
	report := Backward_Report{}
	if budget <= 0 || port.read_next == nil || port.retain == nil {
		return report
	}
	switch prefetch_resume(cursor^, span_start, span_end) {
	case .Done:
		return report
	case .Seek:
		if port.seek == nil || !port.seek(port.userdata, span_start) {
			return report
		}
		cursor^ = {start = span_start, end = span_end, next = span_start}
	case .Continue:
	}
	threshold := max(retain_from, span_start)
	for _ in 0 ..< budget {
		if port.cancel != nil && port.cancel(port.userdata) {
			report.cancelled = true
			cursor^ = prefetch_cursor_empty()
			break
		}
		ts, dur, ok := port.read_next(port.userdata)
		if !ok {
			break
		}
		if ts >= span_end {
			report.reached_end = true
			cursor.done = true
			break
		}
		if ts < threshold {
			continue
		}
		if !port.retain(port.userdata, ts, dur) {
			break
		}
		report.retained += 1
	}
	return report
}

// An additive seek for lookback prefetch: it repositions the reader without
// resetting the retained window, so the active GOP's frames survive and
// capacity is enforced only by eviction. Unlike seek_100ns it never calls
// retain_keeps_seek or retention_reset.
seek_prefetch :: proc(r: ^Reader, target: i64) -> bool {
	if r.reader == nil {
		return false
	}
	copy_batch_flush(r)
	position_100ns := target
	if r.duration_100ns > 0 {
		position_100ns = clamp(position_100ns, 0, max(r.duration_100ns - 1, 0))
	}
	position := PROPVARIANT{vt = VT_I8}
	position.value.hVal = position_100ns
	null_guid: GUID
	seek_started := time.tick_now()
	if !succeeded(r.reader->SetCurrentPosition(&null_guid, &position)) {
		return false
	}
	r.seek_ns += i64(time.tick_since(seek_started))
	r.position = -1
	r.eos = false
	r.error = false
	r.after_seek = true
	r.prefetch_displaced = true
	r.seeks += 1
	return true
}

Backward_Reader :: struct {
	r:               ^Reader,
	cancel:          proc(userdata: rawptr) -> bool,
	cancel_userdata: rawptr,
	sample:          ^IMFSample,
}

backward_reader_seek :: proc(userdata: rawptr, target: i64) -> bool {
	state := cast(^Backward_Reader)userdata
	r := state.r
	copy_batch_flush(r)
	// The decoder's allocator refuses a read while a delivery sample holds a
	// surface, so drop both before repositioning; none is held across the call.
	release_sample(&r.held)
	release_sample(&r.pending)
	r.held_ts = -1
	r.pending_ts = -1
	return seek_prefetch(r, target)
}

backward_reader_read :: proc(userdata: rawptr) -> (ts, dur: i64, ok: bool) {
	state := cast(^Backward_Reader)userdata
	// An out-of-span sample is never retained; release it before the next read.
	release_sample(&state.sample)
	sample, actual, duration, found := read_backward_sample(state.r)
	if !found {
		return 0, 0, false
	}
	state.sample = sample
	state.r.prefetch.next = actual
	return actual, duration, true
}

backward_reader_retain :: proc(userdata: rawptr, ts, dur: i64) -> bool {
	state := cast(^Backward_Reader)userdata
	if state.sample == nil {
		return false
	}
	retained := retain_frame(state.r, ts, state.sample, ts, dur, .Prefetch)
	release_sample(&state.sample)
	return retained
}

backward_reader_cancel :: proc(userdata: rawptr) -> bool {
	state := cast(^Backward_Reader)userdata
	return state.cancel != nil && state.cancel(state.cancel_userdata)
}

// One sample read for lookback prefetch. The seek already happened, so this only
// reads forward; the pure loop owns the span boundary and the retain decision.
// It records the keyframe and position honestly and clears after_seek on the
// first sample.
read_backward_sample :: proc(r: ^Reader) -> (sample: ^IMFSample, ts, dur: i64, ok: bool) {
	if r.reader == nil || r.eos || r.error {
		return nil, 0, 0, false
	}
	if copy_batch_enabled(r) {
		copy_batch_flush(r)
	}
	for _ in 0 ..< 10_000 {
		stream, flags: u32
		sample_ts: i64
		frame_sample: ^IMFSample
		read_started := time.tick_now()
		hr := r.reader->ReadSample(
			MF_SOURCE_READER_FIRST_VIDEO_STREAM,
			0,
			&stream,
			&flags,
			&sample_ts,
			&frame_sample,
		)
		r.read_ns += i64(time.tick_since(read_started))
		if !succeeded(hr) {
			release_sample(&frame_sample)
			// A held surface is a soft stop for a best-effort prefetch, not a
			// reader error.
			if u32(hr) != MF_E_SAMPLEALLOCATOR_EMPTY {
				r.error = true
			}
			return nil, 0, 0, false
		}
		if flags & MF_SOURCE_READERF_ERROR != 0 {
			release_sample(&frame_sample)
			r.error = true
			return nil, 0, 0, false
		}
		if flags & MF_SOURCE_READERF_ENDOFSTREAM != 0 {
			release_sample(&frame_sample)
			r.eos = true
			r.prefetch.done = true
			return nil, 0, 0, false
		}
		if flags & MF_SOURCE_READERF_CURRENTMEDIATYPECHANGED != 0 {
			// A prefetch never clears the window; a size change is handled by
			// the retention push itself.
			if !check_output_size(r) {
				release_sample(&frame_sample)
				r.error = true
				return nil, 0, 0, false
			}
		}
		if frame_sample == nil {
			continue
		}
		actual: i64
		if !succeeded(frame_sample->GetSampleTime(&actual)) {
			frame_sample->Release()
			r.error = true
			return nil, 0, 0, false
		}
		r.position = actual
		r.decoded_frames += 1
		note_sample(r, frame_sample, actual)
		return frame_sample, actual, retained_duration(r, frame_sample), true
	}
	return nil, 0, 0, false
}

// Decodes the previous GOP as best-effort prefetch. Repeated calls for the same
// span continue the lookback from the physical position; a completed span is a
// no-op. The seek is additive, so the active GOP's retained frames survive.
retain_backward :: proc(
	r: ^Reader,
	span_start, span_end: i64,
	budget: int,
	cancel: proc(userdata: rawptr) -> bool,
	cancel_userdata: rawptr,
	retain_from := i64(-1),
) -> Backward_Report {
	if r.reader == nil || !r.retention_enabled || r.eos || r.error {
		return {}
	}
	defer {
		if copy_batch_enabled(r) {
			copy_batch_flush(r)
		}
	}
	state := Backward_Reader {
		r               = r,
		cancel          = cancel,
		cancel_userdata = cancel_userdata,
	}
	defer release_sample(&state.sample)
	port := Backward_Port {
		userdata  = rawptr(&state),
		seek      = backward_reader_seek,
		read_next = backward_reader_read,
		retain    = backward_reader_retain,
		cancel    = backward_reader_cancel,
	}
	return backward_retain(port, &r.prefetch, span_start, span_end, retain_from, budget)
}
