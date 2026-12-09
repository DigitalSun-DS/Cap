package mf

import win32 "core:sys/windows"

import "keyframe"

// Container-truth GOP boundaries from the media source's IMFSeekInfo. The
// decoder's clean-point hint is not trustworthy on every driver, so the
// nearest-keyframe query is the authority when it is available.

IMFSeekInfo :: struct #raw_union {
	#subtype IUnknown: win32.IUnknown,
	using vtbl: ^IMFSeekInfo_VTable,
}
IMFSeekInfo_VTable :: struct {
	using IUnknown_VTable: win32.IUnknown_VTable,

	GetNearestKeyFrames: proc "system" (
		this: ^IMFSeekInfo,
		time_format: ^GUID,
		start_position: ^PROPVARIANT,
		previous: ^PROPVARIANT,
		next: ^PROPVARIANT,
	) -> HRESULT,
}

IID_IMFSeekInfo := GUID{0x26AFEA53, 0xD9ED, 0x42B5, {0xAB, 0x80, 0xE6, 0x4F, 0x9E, 0xE3, 0x47, 0x79}}

// Acquires the seek-info service from the source reader. Failure is non-fatal:
// the reader keeps working from the decoder hint and the index stays coarser.
seek_info_open :: proc(r: ^Reader) {
	if r.reader == nil {
		return
	}
	null_guid: GUID
	out: rawptr
	hr := r.reader->GetServiceForStream(
		MF_SOURCE_READER_MEDIASOURCE,
		&null_guid,
		&IID_IMFSeekInfo,
		&out,
	)
	if !succeeded(hr) || out == nil {
		return
	}
	r.seek_info = cast(^IMFSeekInfo)out
}

seek_info_release :: proc(r: ^Reader) {
	if r.seek_info != nil {
		r.seek_info->Release()
		r.seek_info = nil
	}
}

// Only a VT_I8 variant carries a 100ns time; anything else is absent.
propvariant_time :: proc(v: PROPVARIANT) -> (ts: i64, ok: bool) {
	if v.vt != VT_I8 {
		return 0, false
	}
	return v.value.hVal, true
}

// Whether ts already falls inside the cached [lo, hi) probe span.
gop_probe_cached :: proc(lo, hi: i64, valid: bool, ts: i64) -> bool {
	return valid && ts >= lo && ts < hi
}

nearest_keyframes :: proc(r: ^Reader, ts: i64, prev, next: ^i64) -> (has_prev, has_next: bool) {
	start := PROPVARIANT{vt = VT_I8}
	start.value.hVal = ts
	prev_var, next_var: PROPVARIANT
	null_guid: GUID
	if !succeeded(
		r.seek_info->GetNearestKeyFrames(&null_guid, &start, &prev_var, &next_var),
	) {
		return false, false
	}
	if t, ok := propvariant_time(prev_var); ok {
		prev^ = t
		has_prev = true
	}
	if t, ok := propvariant_time(next_var); ok {
		next^ = t
		has_next = true
	}
	return
}

// Records the container's GOP boundaries around ts into the keyframe index.
// The query at ts names the GOP containing it; the query just below that
// keyframe names the previous GOP, which is what backward lookback needs.
probe_gop_bounds :: proc(r: ^Reader, ts: i64) {
	if r.seek_info == nil {
		return
	}
	if gop_probe_cached(r.gop_probe_lo, r.gop_probe_hi, r.gop_probe_valid, ts) {
		return
	}
	prev, next: i64
	has_prev, has_next := nearest_keyframes(r, ts, &prev, &next)
	if has_prev && prev >= 0 {
		keyframe.record(&r.keyframes, prev)
	}
	if has_next && next >= 0 {
		keyframe.record(&r.keyframes, next)
	}
	if has_prev && prev > 0 {
		below, after: i64
		if has_below, _ := nearest_keyframes(r, prev - 1, &below, &after); has_below && below >= 0 {
			keyframe.record(&r.keyframes, below)
		}
	}
	if has_prev && has_next {
		r.gop_probe_lo = prev
		r.gop_probe_hi = next
		r.gop_probe_valid = true
	}
}
