package mf

import "core:time"

import d3d11 "vendor:directx/d3d11"
import dxgi "vendor:directx/dxgi"

import "keyframe"
import "window"

// MF wrapper around the pure retention store. It owns one texture per
// retained frame, in the decoder output format (BGRA8, or NV12 when the scrub
// reader is opened for NV12), and hands it back to a reuse ring when the
// store evicts it, so a drag does not allocate a texture per decoded frame.
// Every texture has one owner at a time (store, ring or released) and is
// released exactly once.
//
// A retained frame is a CopySubresourceRegion into a reader-owned texture of
// the decoder surface's size and format. Serving a BGRA frame into a BGRA
// caller texture is the same 1:1 copy; serving an NV12 frame converts through
// the video processor in `gpu_texture_into`.
//
// Only the scrub worker thread mutates a Retention. A served texture is
// borrowed for the duration of the synchronous copy in the same call, so it
// needs no AddRef; the store cannot evict it while the worker is copying.

// The ring only needs the frames one push can evict; a few is slack and the
// byte cap keeps its memory bounded.
REUSE_RING_FRAMES :: 4

Entry :: struct {
	texture: ^d3d11.ITexture2D,
	bytes:   int,
}

Retention :: struct {
	store:    window.Store(Entry),
	ring:     window.Ring(Entry),
	key:      i64,
	desc:     d3d11.TEXTURE2D_DESC,
	has_desc: bool,
	limits:   window.Limits,
	// High-water mark of the reuse ring since the reader opened, reported as a
	// metric so the ring's memory bound is measured, not assumed.
	ring_peak: int,
	timing:    Retain_Timing,
}

release_texture :: proc(entry: Entry) {
	if entry.texture != nil {
		_ = entry.texture->Release()
	}
}

release_payload :: proc(value: rawptr, _: rawptr) {
	release_texture((cast(^Entry)value)^)
}

retain_configure :: proc(r: ^Retention, limits: window.Limits) {
	// A zero frame cap is auto: the window sizes itself from the real frame and
	// the keyframe index at push time. The byte cap is always the memory bound.
	r.limits = {frames = max(limits.frames, 0), bytes = max(limits.bytes, 1)}
	r.ring_peak = 0
	window.ring_configure(&r.ring, {frames = REUSE_RING_FRAMES, bytes = r.limits.bytes})
}

retain_find :: proc(r: ^Retention, target: i64) -> (index: int, found: bool) {
	return window.find(r.store.slots[:], target)
}

retain_serve :: proc(
	r: ^Retention,
	index: int,
) -> (
	texture: ^d3d11.ITexture2D,
	ts, dur: i64,
	ok: bool,
) {
	if index < 0 || index >= window.count(&r.store) {
		return nil, 0, 0, false
	}
	entry := r.store.values[index]
	if entry.texture == nil {
		return nil, 0, 0, false
	}
	return entry.texture, r.store.slots[index].ts, r.store.slots[index].dur, true
}

// Releases the retained frames and the reuse ring. Capacity of the bookkeeping
// arrays is kept for the next drag.
retain_clear :: proc(r: ^Retention) {
	for entry in r.store.values {
		release_texture(entry)
	}
	window.reset(&r.store)
	window.ring_clear(&r.ring, release_payload)
	r.has_desc = false
	r.desc = {}
	r.key = 0
}

// Releases everything and frees the bookkeeping arrays. Called from close.
retain_destroy :: proc(r: ^Retention) {
	retain_clear(r)
	window.destroy(&r.store)
	window.ring_destroy(&r.ring, release_payload)
	timing_destroy(&r.timing)
}

// An evicted texture goes back to the ring instead of being released, so the
// next decoded frame reuses it. The ring releases it when it is full.
recycle_entry :: proc(value: rawptr, userdata: rawptr) {
	entry := (cast(^Entry)value)^
	if entry.texture == nil {
		return
	}
	r := cast(^Retention)userdata
	window.ring_give(&r.ring, r.key, entry.bytes, entry, release_payload)
	r.ring_peak = max(r.ring_peak, window.ring_bytes(&r.ring))
}

texture_key :: proc(desc: d3d11.TEXTURE2D_DESC) -> i64 {
	return i64(u64(desc.Width) << 40 | u64(desc.Height) << 16 | (u64(desc.Format) & 0xffff))
}

window_format :: proc(format: dxgi.FORMAT) -> (window.Format, bool) {
	if format == .NV12 {
		return .NV12, true
	}
	if format == .B8G8R8A8_UNORM {
		return .BGRA, true
	}
	return .BGRA, false
}

// The retained allocation for a surface: the full surface size, so an aligned
// NV12 height (1088 for 1080p) is counted at its real allocation. Copies into
// the retained texture use the output size; the padding rows are never read.
surface_bytes :: proc(desc: d3d11.TEXTURE2D_DESC) -> (int, bool) {
	format, known := window_format(desc.Format)
	if !known {
		return 0, false
	}
	return window.frame_bytes(format, int(desc.Width), int(desc.Height)), true
}

retain_copy_box :: proc(r: ^Reader, desc: d3d11.TEXTURE2D_DESC) -> d3d11.BOX {
	if desc.Format == .NV12 {
		return {
			left   = 0,
			top    = 0,
			front  = 0,
			right  = min(desc.Width, r.out_w),
			bottom = min(desc.Height, r.out_h),
			back   = 1,
		}
	}
	return {left = 0, top = 0, front = 0, right = desc.Width, bottom = desc.Height, back = 1}
}

// Takes a texture from the ring or creates one. A size or format change drops
// the store and the ring first, so no old-size texture can be served; the
// lookback cursor is dropped too, since resuming past the hole would skip
// frames.
acquire_texture :: proc(
	r: ^Reader,
	desc: d3d11.TEXTURE2D_DESC,
) -> (
	^d3d11.ITexture2D,
	bool,
) {
	ret := &r.retained
	if ret.has_desc &&
	   (desc.Width != ret.desc.Width || desc.Height != ret.desc.Height || desc.Format != ret.desc.Format) {
		retention_reset(r)
	}
	if entry, ok := window.ring_take(&ret.ring, ret.key); ok {
		return entry.texture, true
	}
	if d3d_device == nil {
		return nil, false
	}
	owned_desc := desc
	owned_desc.MipLevels = 1
	owned_desc.ArraySize = 1
	owned_desc.Usage = .DEFAULT
	if desc.Format == .NV12 {
		owned_desc.BindFlags = {.SHADER_RESOURCE, .DECODER}
	} else {
		owned_desc.BindFlags = {.SHADER_RESOURCE, .RENDER_TARGET}
	}
	texture: ^d3d11.ITexture2D
	if !succeeded(d3d_device->CreateTexture2D(&owned_desc, nil, &texture)) {
		return nil, false
	}
	ret.desc = owned_desc
	ret.has_desc = true
	ret.key = texture_key(owned_desc)
	return texture, true
}

// Copies a retained frame into a caller texture. A same-format, same-size
// pair is a lossless 1:1 copy on the shared immediate context; an NV12
// retained frame into a BGRA caller texture converts through the video
// processor instead. The source is borrowed: only the scrub worker mutates
// the store and the copy completes in the same call, before any eviction
// can run.
retain_copy :: proc(r: ^Reader, source, target: ^d3d11.ITexture2D) -> bool {
	if source == nil || target == nil {
		return false
	}
	source_desc, target_desc: d3d11.TEXTURE2D_DESC
	source->GetDesc(&source_desc)
	target->GetDesc(&target_desc)
	if source_desc.Format != target_desc.Format ||
	   source_desc.Width != target_desc.Width ||
	   source_desc.Height != target_desc.Height {
		if source_desc.Format == .NV12 &&
		   target_desc.Format == .B8G8R8A8_UNORM &&
		   target_desc.Width == r.out_w &&
		   target_desc.Height == r.out_h {
			convert_started := time.tick_now()
			converted := gpu_texture_into(r, source, 0, target)
			elapsed := i64(time.tick_since(convert_started))
			r.retain_copy_ns += elapsed
			r.retain_serve_copy_ns += elapsed
			return converted
		}
		return false
	}
	lock_started := time.tick_now()
	if !context_lock(current_context_class()) {
		return false
	}
	r.retain_lock_ns += i64(time.tick_since(lock_started))
	slot := timing_begin(&r.retained.timing)
	copy_started := time.tick_now()
	d3d_context->CopySubresourceRegion(
		cast(^d3d11.IResource)target,
		0,
		0,
		0,
		0,
		cast(^d3d11.IResource)source,
		0,
		nil,
	)
	copy_elapsed := i64(time.tick_since(copy_started))
	r.retain_copy_ns += copy_elapsed
	r.retain_serve_copy_ns += copy_elapsed
	timing_end(&r.retained.timing, slot)
	lock_started = time.tick_now()
	context_unlock()
	r.retain_lock_ns += i64(time.tick_since(lock_started))
	return true
}

// The partition anchor for a lookback prefetch: the logical scrub head when one
// is set, else the sample timestamp. Lookback-only: serve and forward pushes
// pass their own request.
lookback_partition_request :: proc(head, sample_ts: i64) -> i64 {
	if head >= 0 {
		return head
	}
	return sample_ts
}

// The window partition for a request: the active GOP from the keyframe index
// containing `request` is pinned, the next few frames are the reversal reserve,
// and everything else is best-effort prefetch. Returns the partition and the
// GOP length in frames.
retain_partition :: proc(r: ^Reader, request: i64) -> (window.Partition, int) {
	span := keyframe.gop_span(&r.keyframes, request)
	if !span.has_start {
		return {}, 0
	}
	frame := window.frame_100ns(r.fps_n, r.fps_d)
	hi := span.has_end ? span.end - 1 : request
	partition := window.Partition{active = {lo = span.start, hi = hi, on = true}}
	gop_frames := 0
	if span.has_end && frame > 0 {
		gop_frames = int((span.end - span.start + frame - 1) / frame)
	}
	reserve := i64(window.REVERSAL_RESERVE_FRAMES) * max(frame, 1)
	partition.reserve = {lo = hi + 1, hi = hi + reserve, on = true}
	return partition, gop_frames
}

// Marks the GOP of a frame that is now retained, so a later backward miss can
// tell a first entry from an eviction. A frame whose GOP start is not yet in the
// keyframe index is left unrecorded and later reads as Unknown_Gop.
retain_note_gop :: proc(r: ^Reader, ts: i64) {
	span := keyframe.gop_span(&r.keyframes, ts)
	if span.has_start {
		keyframe.visited_record(&r.visited, span.start)
	}
}

retain_kind :: proc(partition: window.Partition, ts: i64) -> window.Kind {
	if window.in_range(partition.active, ts) {
		return .Active
	}
	if window.in_range(partition.reserve, ts) {
		return .Reserve
	}
	return .Prefetch
}

// Free prefetch frames in the retention window right now: the head partition's
// prefetch room minus the frames already held as prefetch. Zero when there is
// no window yet (no decoded frame) or no capacity info, so speculative lookback
// is denied rather than allowed to displace the serve head.
prefetch_free :: proc(r: ^Reader) -> int {
	ret := &r.retained
	if !ret.has_desc || ret.desc.Width == 0 || ret.desc.Height == 0 {
		return 0
	}
	frame_bytes, known := surface_bytes(ret.desc)
	if !known || frame_bytes <= 0 {
		return 0
	}
	partition, gop_frames := retain_partition(r, r.scrub_last_ts)
	if gop_frames == 0 {
		return 0
	}
	room := window.capacity(frame_bytes, gop_frames, ret.limits)
	held := 0
	for slot in ret.store.slots {
		if retain_kind(partition, slot.ts) == .Prefetch {
			held += 1
		}
	}
	return window.prefetch_free(room, held)
}

// Copies a decoded sample into a retained texture, evicting (and recycling) the
// frames farthest from the request until the store fits. `request` is the
// timestamp the user asked for, so the partition classifies this frame against
// it rather than pinning whatever frame happened to be retained. The sample
// stays owned by the caller and is not released here. A frame that cannot be
// retained is counted. Returns whether the timestamp is now retained.
retain_push :: proc(
	r: ^Reader,
	request: i64,
	sample: ^IMFSample,
	ts, dur: i64,
	class := Retain_Class.Fill,
) -> bool {
	if sample == nil {
		return false
	}
	ret := &r.retained
	if window.has(ret.store.slots[:], ts) {
		retain_note_gop(r, ts)
		return true
	}
	tex, sub, result := dxgi_texture(sample)
	if result != .Ok {
		retain_failed(r, class)
		return false
	}
	defer tex->Release()
	desc: d3d11.TEXTURE2D_DESC
	tex->GetDesc(&desc)
	bytes, known := surface_bytes(desc)
	if !known || bytes == 0 {
		retain_failed(r, class)
		return false
	}
	owned, acquired := acquire_texture(r, desc)
	if !acquired {
		retain_failed(r, class)
		return false
	}
	partition, gop_frames := retain_partition(r, request)
	capacity := window.capacity(bytes, gop_frames, ret.limits)
	lock_started := time.tick_now()
	if !context_lock(current_context_class()) {
		release_texture(Entry{texture = owned, bytes = bytes})
		r.error = true
		return false
	}
	r.retain_lock_ns += i64(time.tick_since(lock_started))
	slot := timing_begin(&ret.timing)
	copy_started := time.tick_now()
	copy_box := retain_copy_box(r, desc)
	d3d_context->CopySubresourceRegion(
		cast(^d3d11.IResource)owned,
		0,
		0,
		0,
		0,
		cast(^d3d11.IResource)tex,
		sub,
		&copy_box,
	)
	copy_elapsed := i64(time.tick_since(copy_started))
	r.retain_copy_ns += copy_elapsed
	r.retain_push_copy_ns += copy_elapsed
	timing_end(&ret.timing, slot)
	lock_started = time.tick_now()
	context_unlock()
	r.retain_lock_ns += i64(time.tick_since(lock_started))
	outcome := window.push_with(
		&ret.store,
		ts,
		dur,
		bytes,
		Entry{texture = owned, bytes = bytes},
		capacity.limits,
		{
			partition = partition,
			kind = retain_kind_for(partition, ts, class),
		},
		recycle_entry,
		rawptr(ret),
	)
	switch outcome {
	case .Stored:
		r.retained_frames += 1
		retain_note_gop(r, ts)
		return true
	case .Duplicate:
		// Already retained by another entry; the copy is redundant but the
		// texture is recycled, never double-owned.
		redundant := Entry{texture = owned, bytes = bytes}
		recycle_entry(&redundant, rawptr(ret))
		retain_note_gop(r, ts)
		return true
	case .Rejected:
		rejected := Entry{texture = owned, bytes = bytes}
		recycle_entry(&rejected, rawptr(ret))
		if class == .Fill {
			r.retention_failures += 1
		}
		return false
	}
	return false
}
