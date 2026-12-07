package mf

import "core:sync"

import d3d11 "vendor:directx/d3d11"

import "window"

// MF wrapper around the pure retention store. It owns one BGRA texture per
// retained frame and releases it exactly once when the store evicts or clears.
//
// The scrub reader asks for ARGB32, so the decoder hands out B8G8R8A8 surfaces
// at the drawn size. A retained frame is a 1:1 CopySubresourceRegion into a
// reader-owned texture of the same size and format, and serving is the same
// 1:1 copy into the caller texture. No video processor, no format conversion
// and no wrapper sample is involved.
//
// Only the scrub worker thread mutates a Retention. A served texture is
// borrowed for the duration of the synchronous copy in the same call, so it
// needs no AddRef; the store cannot evict it while the worker is copying.

Entry :: struct {
	texture: ^d3d11.ITexture2D,
	dur:     i64,
}

Retention :: struct {
	store: window.Store(Entry),
}

release_entry :: proc(entry: Entry) {
	if entry.texture != nil {
		_ = entry.texture->Release()
	}
}

retain_find :: proc(r: ^Retention, target: i64) -> (index: int, found: bool) {
	return window.find(r.store.slots[:r.store.count], target)
}

retain_serve :: proc(
	r: ^Retention,
	index: int,
) -> (
	texture: ^d3d11.ITexture2D,
	ts, dur: i64,
	ok: bool,
) {
	if index < 0 || index >= r.store.count {
		return nil, 0, 0, false
	}
	entry := r.store.values[index]
	if entry.texture == nil {
		return nil, 0, 0, false
	}
	return entry.texture, r.store.slots[index].ts, entry.dur, true
}

retain_clear :: proc(r: ^Retention) {
	for i in 0 ..< r.store.count {
		release_entry(r.store.values[i])
		r.store.values[i] = {}
	}
	window.clear(&r.store)
}

// Copies a retained frame into a caller texture. Both textures are the same
// BGRA size and format, so this is a lossless 1:1 copy on the shared immediate
// context. The source is borrowed: only the scrub worker mutates the store and
// the copy completes in the same call, before any eviction can run.
retain_copy :: proc(source, target: ^d3d11.ITexture2D) -> bool {
	if source == nil || target == nil {
		return false
	}
	source_desc, target_desc: d3d11.TEXTURE2D_DESC
	source->GetDesc(&source_desc)
	target->GetDesc(&target_desc)
	if source_desc.Width != target_desc.Width ||
	   source_desc.Height != target_desc.Height ||
	   source_desc.Format != target_desc.Format {
		return false
	}
	sync.lock(&d3d_context_mutex)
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
	sync.unlock(&d3d_context_mutex)
	return true
}

// Takes ownership of sample^ (which becomes nil) by copying it into an owned
// BGRA texture, evicting the oldest entries until the store fits. A frame that
// cannot be retained is released and counted. Returns whether it was retained.
retain_push :: proc(r: ^Reader, sample: ^^IMFSample, ts, dur: i64) -> bool {
	if sample^ == nil {
		return false
	}
	ret := &r.retained
	tex, sub, result := dxgi_texture(sample^)
	if result != .Ok {
		r.retention_failures += 1
		release_sample(sample)
		return false
	}
	defer tex->Release()
	desc: d3d11.TEXTURE2D_DESC
	tex->GetDesc(&desc)
	bytes := window.bgra_bytes(int(desc.Width), int(desc.Height))
	// The serve path is a 1:1 copy into a B8G8R8A8 caller texture, so only an
	// A8 decoder surface can be retained; anything else falls back to a seek.
	if bytes == 0 || desc.Format != .B8G8R8A8_UNORM || d3d_device == nil {
		r.retention_failures += 1
		release_sample(sample)
		return false
	}
	owned: ^d3d11.ITexture2D
	owned_desc := desc
	owned_desc.MipLevels = 1
	owned_desc.ArraySize = 1
	owned_desc.Usage = .DEFAULT
	owned_desc.BindFlags = {.SHADER_RESOURCE, .RENDER_TARGET}
	if !succeeded(d3d_device->CreateTexture2D(&owned_desc, nil, &owned)) {
		r.retention_failures += 1
		release_sample(sample)
		return false
	}
	sync.lock(&d3d_context_mutex)
	d3d_context->CopySubresourceRegion(
		cast(^d3d11.IResource)owned,
		0,
		0,
		0,
		0,
		cast(^d3d11.IResource)tex,
		sub,
		nil,
	)
	sync.unlock(&d3d_context_mutex)
	if !window.push(&ret.store, ts, bytes, Entry{texture = owned, dur = dur}, release_entry) {
		_ = owned->Release()
		r.retention_failures += 1
		release_sample(sample)
		return false
	}
	r.retained_frames += 1
	release_sample(sample)
	return true
}
