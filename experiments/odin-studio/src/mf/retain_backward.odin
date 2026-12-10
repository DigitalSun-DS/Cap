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
	start:       i64,
	end:         i64,
	done:        bool,
	interrupted: bool,
}

prefetch_cursor_empty :: proc() -> Prefetch_Cursor {
	return {start = -1, end = -1}
}

Prefetch_Resume :: enum u8 {
	Seek,
	Continue,
	Done,
}

// Whether this call must seek, can read forward from the current position, or
// has already completed the span. A new span needs a seek; a finished one is a
// no-op. Otherwise the reader may resume only while it is still inside the
// span, so a serve that moved it elsewhere cannot read from a stale position.
prefetch_resume :: proc(
	cursor: Prefetch_Cursor,
	span_start, span_end, position: i64,
) -> Prefetch_Resume {
	if cursor.start != span_start || cursor.end != span_end {
		return .Seek
	}
	if cursor.done {
		return .Done
	}
	if position < span_start || position >= span_end {
		return .Seek
	}
	return .Continue
}

// Why a lookback read stopped. A soft allocator stop keeps the span resumable;
// a hard stop (end of stream or error) invalidates it.
Read_Stop :: enum u8 {
	Ok,
	Allocator_Empty,
	End_Of_Stream,
	Error,
}

Backward_Port :: struct {
	userdata:  rawptr,
	seek:      proc(userdata: rawptr, target: i64) -> bool,
	// Drops delivery samples the decoder holds before a forward read; unlike a
	// seek it leaves the reader's position alone.
	resume:    proc(userdata: rawptr),
	read_next: proc(userdata: rawptr) -> (ts, dur: i64, stop: Read_Stop),
	// Receives the anchored partition request, then the physical sample.
	retain:    proc(userdata: rawptr, request, ts, dur: i64) -> bool,
	// Checked before every read: a newer request waits at most one frame.
	cancel:    proc(userdata: rawptr) -> bool,
	// The logical scrub head, or negative before the first request.
	head:      i64,
	// The reader's physical position when the call starts.
	position:  i64,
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
	switch prefetch_resume(cursor^, span_start, span_end, port.position) {
	case .Done:
		return report
	case .Seek:
		if port.seek == nil || !port.seek(port.userdata, span_start) {
			return report
		}
		cursor^ = {start = span_start, end = span_end}
	case .Continue:
		if cursor.interrupted {
			if port.resume != nil {
				port.resume(port.userdata)
			}
			cursor.interrupted = false
		}
	}
	threshold := max(retain_from, span_start)
	for _ in 0 ..< budget {
		if port.cancel != nil && port.cancel(port.userdata) {
			report.cancelled = true
			// Keep the span so the next call can resume from the position the
			// reader already holds instead of re-decoding the GOP prefix.
			cursor.interrupted = true
			break
		}
		ts, dur, stop := port.read_next(port.userdata)
		if stop != .Ok {
			if stop == .Allocator_Empty {
				// A held surface is a soft stop: keep the span so the next call
				// resumes and releases it instead of re-decoding the prefix.
				cursor.interrupted = true
			} else {
				cursor^ = prefetch_cursor_empty()
			}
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
		request := lookback_partition_request(port.head, ts)
		if !port.retain(port.userdata, request, ts, dur) {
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

// Drops the delivery samples the decoder holds before a forward read. A resume
// keeps the reader's position, so it must not reposition; releasing the samples
// is what the read loop depends on either way.
backward_reader_resume :: proc(userdata: rawptr) {
	state := cast(^Backward_Reader)userdata
	r := state.r
	release_sample(&r.held)
	release_sample(&r.pending)
	r.held_ts = -1
	r.pending_ts = -1
}

backward_reader_seek :: proc(userdata: rawptr, target: i64) -> bool {
	state := cast(^Backward_Reader)userdata
	// The decoder's allocator refuses a read while a delivery sample holds a
	// surface, so drop both before repositioning; none is held across the call.
	backward_reader_resume(userdata)
	return seek_prefetch(state.r, target)
}

backward_reader_read :: proc(userdata: rawptr) -> (ts, dur: i64, stop: Read_Stop) {
	state := cast(^Backward_Reader)userdata
	// An out-of-span sample is never retained; release it before the next read.
	release_sample(&state.sample)
	sample, actual, duration, result := read_backward_sample(state.r)
	if result != .Ok {
		return 0, 0, result
	}
	state.sample = sample
	return actual, duration, .Ok
}

backward_reader_retain :: proc(userdata: rawptr, request, ts, dur: i64) -> bool {
	state := cast(^Backward_Reader)userdata
	if state.sample == nil {
		return false
	}
	retained := retain_frame(state.r, request, state.sample, ts, dur, .Prefetch)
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
read_backward_sample :: proc(r: ^Reader) -> (sample: ^IMFSample, ts, dur: i64, stop: Read_Stop) {
	if r.reader == nil {
		return nil, 0, 0, .Error
	}
	if r.eos {
		return nil, 0, 0, .End_Of_Stream
	}
	if r.error {
		return nil, 0, 0, .Error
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
			if u32(hr) == MF_E_SAMPLEALLOCATOR_EMPTY {
				return nil, 0, 0, .Allocator_Empty
			}
			r.error = true
			return nil, 0, 0, .Error
		}
		if flags & MF_SOURCE_READERF_ERROR != 0 {
			release_sample(&frame_sample)
			r.error = true
			return nil, 0, 0, .Error
		}
		if flags & MF_SOURCE_READERF_ENDOFSTREAM != 0 {
			release_sample(&frame_sample)
			r.eos = true
			r.prefetch.done = true
			return nil, 0, 0, .End_Of_Stream
		}
		if flags & MF_SOURCE_READERF_CURRENTMEDIATYPECHANGED != 0 {
			// A prefetch never clears the window; a size change is handled by
			// the retention push itself.
			if !check_output_size(r) {
				release_sample(&frame_sample)
				r.error = true
				return nil, 0, 0, .Error
			}
		}
		if frame_sample == nil {
			continue
		}
		actual: i64
		if !succeeded(frame_sample->GetSampleTime(&actual)) {
			frame_sample->Release()
			r.error = true
			return nil, 0, 0, .Error
		}
		r.position = actual
		r.decoded_frames += 1
		note_sample(r, frame_sample, actual)
		return frame_sample, actual, retained_duration(r, frame_sample), .Ok
	}
	return nil, 0, 0, .Error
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
		resume    = backward_reader_resume,
		read_next = backward_reader_read,
		retain    = backward_reader_retain,
		cancel    = backward_reader_cancel,
		head      = r.scrub_last_ts,
		position  = r.position,
	}
	return backward_retain(port, &r.prefetch, span_start, span_end, retain_from, budget)
}
