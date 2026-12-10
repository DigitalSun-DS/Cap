package mf

import "core:time"

import "format"
import "keyframe"
import "window"

// Forward retention prefetch: decode ahead inside the open GOP and retain the
// frames without producing a cache frame. The pure loop below is the tested
// policy; the Reader adapter fills the port with a forward ReadSample and the
// retention enqueue, so a retained frame never touches a cache texture.

Forward_Port :: struct {
	userdata:  rawptr,
	read_next: proc(userdata: rawptr) -> (index: int, ts, dur: i64, ok: bool),
	retain:    proc(userdata: rawptr, request: i64, ts, dur: i64) -> bool,
	// Checked before every read: a newer request waits at most one frame.
	cancel:    proc(userdata: rawptr) -> bool,
}

Forward_Report :: struct {
	retained:   int,
	last_index: int,
	cancelled:  bool,
}

// Retains up to `budget` frames forward. A rejected retain stops the run: the
// window is full for this partition and a prefetch must not force its way in.
forward_retain :: proc(port: Forward_Port, request: i64, budget: int) -> Forward_Report {
	report := Forward_Report{last_index = -1}
	if budget <= 0 || port.read_next == nil || port.retain == nil {
		return report
	}
	for _ in 0 ..< budget {
		if port.cancel != nil && port.cancel(port.userdata) {
			report.cancelled = true
			break
		}
		index, ts, dur, ok := port.read_next(port.userdata)
		if !ok {
			break
		}
		if !port.retain(port.userdata, request, ts, dur) {
			break
		}
		report.retained += 1
		report.last_index = index
	}
	return report
}

// The exclusive end of the GOP containing ts, from the keyframe index.
gop_end :: proc(r: ^Reader, ts: i64) -> (end: i64, ok: bool) {
	probe_gop_bounds(r, ts)
	span := keyframe.gop_span(&r.keyframes, ts)
	if !span.has_end {
		return 0, false
	}
	return span.end, true
}

// The span of the GOP immediately before the one containing ts: its start and
// exclusive end. ok=false when no previous span is known.
gop_prev :: proc(r: ^Reader, at: i64) -> (start, end: i64, ok: bool) {
	probe_gop_bounds(r, at)
	span := keyframe.previous_gop_span(&r.keyframes, at)
	if !span.has_start || !span.has_end {
		return 0, 0, false
	}
	return span.start, span.end, true
}

// Whether a forward prefetch read would cross the known GOP end. An unknown end
// never stops it; losing the exact last frame is cheaper than decoding the next
// GOP's keyframe under the wrong partition.
forward_gop_boundary :: proc(position, end: i64, frame: i64, has_end: bool) -> bool {
	if !has_end {
		return false
	}
	return position + max(frame, 1) >= end
}

// One forward sample for retention prefetch. It never seeks, so it cannot
// reopen the decoder, and it stops at the request's GOP boundary instead of
// decoding into the next GOP. The request's span decides, not the reader
// position's: after a seed the reader sits on the boundary keyframe, whose own
// span is the next GOP and has no end yet. When the end was unknown, the sample
// that completes the span is dropped instead of retained: the read has already
// recorded its keyframe, so the next prefetch sees the end. The delivery window
// (held/pending) is left alone: the retained copy is independent of it.
read_forward_sample :: proc(
	r: ^Reader,
	request_end: i64,
	has_request_end: bool,
) -> (
	sample: ^IMFSample,
	ts, dur: i64,
	ok: bool,
) {
	if r.reader == nil || r.eos || r.error {
		return nil, 0, 0, false
	}
	entry := r.position
	frame: i64
	if has_request_end {
		frame = window.frame_100ns(r.fps_n, r.fps_d)
	}
	if forward_gop_boundary(r.position, request_end, frame, has_request_end) {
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
			r.error = true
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
			// A prefetch read keeps what it already retained, but EOS gates
			// retention serving until a seek clears it, so the window is not
			// servable again without a reposition.
			return nil, 0, 0, false
		}
		if flags & MF_SOURCE_READERF_CURRENTMEDIATYPECHANGED != 0 {
			retention_reset(r)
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
		if keyframe.crossed_end(&r.keyframes, entry, actual) {
			release_sample(&frame_sample)
			return nil, 0, 0, false
		}
		return frame_sample, actual, retained_duration(r, frame_sample), true
	}
	r.error = true
	return nil, 0, 0, false
}

Forward_Reader :: struct {
	r:               ^Reader,
	request_end:     i64,
	has_request_end: bool,
	cancel:          proc(userdata: rawptr) -> bool,
	cancel_userdata: rawptr,
	sample:          ^IMFSample,
}

forward_reader_read :: proc(userdata: rawptr) -> (index: int, ts, dur: i64, ok: bool) {
	state := cast(^Forward_Reader)userdata
	sample, actual, duration, found := read_forward_sample(
		state.r,
		state.request_end,
		state.has_request_end,
	)
	if !found {
		return -1, 0, 0, false
	}
	state.sample = sample
	return int(format.frame_index(state.r.fps_n, state.r.fps_d, actual)), actual, duration, true
}

forward_reader_retain :: proc(userdata: rawptr, request: i64, ts, dur: i64) -> bool {
	state := cast(^Forward_Reader)userdata
	if state.sample == nil {
		return false
	}
	retained := retain_frame(state.r, request, state.sample, ts, dur, .Prefetch)
	release_sample(&state.sample)
	return retained
}

forward_reader_cancel :: proc(userdata: rawptr) -> bool {
	state := cast(^Forward_Reader)userdata
	return state.cancel != nil && state.cancel(state.cancel_userdata)
}

// Retains forward inside the already-open GOP. It never seeks, so it cannot
// reopen the decoder, and the cancel predicate is checked before every frame.
retain_forward :: proc(
	r: ^Reader,
	request: i64,
	budget: int,
	cancel: proc(userdata: rawptr) -> bool,
	cancel_userdata: rawptr,
) -> Forward_Report {
	if r.reader == nil || !r.retention_enabled || r.eos || r.error {
		return {last_index = -1}
	}
	defer {
		if copy_batch_enabled(r) {
			copy_batch_flush(r)
		}
	}
	state := Forward_Reader{r = r, cancel = cancel, cancel_userdata = cancel_userdata}
	state.request_end, state.has_request_end = gop_end(r, request)
	defer release_sample(&state.sample)
	port := Forward_Port {
		userdata  = rawptr(&state),
		read_next = forward_reader_read,
		retain    = forward_reader_retain,
		cancel    = forward_reader_cancel,
	}
	return forward_retain(port, request, budget)
}
