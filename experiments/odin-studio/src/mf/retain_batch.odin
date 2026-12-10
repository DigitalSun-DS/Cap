package mf

import "core:fmt"
import "core:time"

import d3d11 "vendor:directx/d3d11"

import "window"

// Batching decouples the decode loop from the shared immediate context: the
// scrub reader records up to `copy_batch_limit` retention copies on its own
// deferred context, then submits them with one ExecuteCommandList inside one
// context turn. A push copy from a decoder surface is where MF/DXVA and the
// GPU synchronize, so the cost is per submission, not per byte; one turn for K
// copies amortizes it.
//
// The decoder's output surface ring is sized from the sample-count attributes
// the scrub reader sets on the decoder transform, so a batch can hold its
// samples across reads. If the pool is ever exhausted, the read loop settles the
// batch and retries instead of failing the read.

COPY_BATCH_MAX :: 8

// An EVENT query is complete only on S_OK. S_FALSE means the GPU has not
// reached the End yet; reusing the query in that state (or after a failed wait)
// is invalid D3D11 usage and can remove the device.
S_OK_HR :: HRESULT(0)
S_FALSE_HR :: HRESULT(1)
BATCH_WAIT_LIMIT :: 5 * time.Second
BATCH_WAIT_TIMEOUT_HR :: HRESULT(0x8007_05B4)

Batch_Wait :: enum u8 {
	Signaled,
	Not_Ready,
	Failed,
}

batch_wait_state :: proc(hr: HRESULT) -> Batch_Wait {
	switch hr {
	case S_OK_HR:
		return .Signaled
	case S_FALSE_HR:
		return .Not_Ready
	}
	return .Failed
}

// Poll one event-query result. A still-pending event is only retried until the
// deadline; at the deadline it becomes a timeout result (not a device error).
batch_wait_step :: proc(hr: HRESULT, elapsed: time.Duration) -> (state: Batch_Wait, result: HRESULT) {
	state = batch_wait_state(hr)
	if state == .Not_Ready && elapsed >= BATCH_WAIT_LIMIT {
		return .Failed, BATCH_WAIT_TIMEOUT_HR
	}
	return state, hr
}

// A retention push's role. Fill is the delivery/backward path: it may evict and
// a rejection counts against the fill-failure budget. Prefetch is the idle
// forward read: best effort, only ever evicts other prefetch frames and never
// counts a rejection, so it cannot disable later backward filling.
Retain_Class :: enum u8 {
	Fill,
	Prefetch,
}

// A retention failure only gates backward fill when it comes from the fill
// path; a speculative prefetch that cannot allocate must not disable it.
retain_failed :: proc(r: ^Reader, class: Retain_Class) {
	if class == .Fill {
		r.retention_failures += 1
	}
}

// The window role of an incoming frame: a prefetch is always best effort, so it
// can never evict the pinned active GOP or the reversal reserve.
retain_kind_for :: proc(partition: window.Partition, ts: i64, class: Retain_Class) -> window.Kind {
	if class == .Prefetch {
		return .Prefetch
	}
	return retain_kind(partition, ts)
}

copy_batch_limit: int = 6

copy_batch_clamp :: proc(k: int) -> int {
	return clamp(k, 1, COPY_BATCH_MAX)
}

configure_copy_batch :: proc(k: int) {
	copy_batch_limit = copy_batch_clamp(k)
}

copy_batch_enabled :: proc(r: ^Reader) -> bool {
	return r.retention_enabled && copy_batch_limit > 1
}

Pending_Copy :: struct {
	sample:    ^IMFSample,
	target:    ^d3d11.ITexture2D,
	ts:        i64,
	dur:       i64,
	bytes:     int,
	limits:    window.Limits,
	partition: window.Partition,
	kind:      window.Kind,
	class:     Retain_Class,
}

Copy_Batch :: struct {
	deferred: ^d3d11.IDeviceContext,
	command:  ^d3d11.ICommandList,
	event:    ^d3d11.IQuery,
	pending:  [COPY_BATCH_MAX]Pending_Copy,
	count:    int,
}

event_async :: #force_inline proc(query: ^d3d11.IQuery) -> ^d3d11.IAsynchronous {
	return cast(^d3d11.IAsynchronous)query
}

copy_batch_ensure :: proc(r: ^Reader) -> bool {
	b := &r.copy_batch
	if d3d_device == nil || d3d_context == nil {
		return false
	}
	if b.deferred == nil {
		if !succeeded(d3d_device->CreateDeferredContext(0, &b.deferred)) {
			b.deferred = nil
			return false
		}
	}
	if b.event == nil {
		desc := d3d11.QUERY_DESC{Query = .EVENT}
		if !succeeded(d3d_device->CreateQuery(&desc, &b.event)) {
			b.event = nil
			return false
		}
	}
	return true
}

// Drops an unexecuted batch. Any copies still recorded on the deferred context
// are finished and the returned command list is discarded first, so the context
// releases its references to the target textures and decoder samples before
// they are recycled or released.
copy_batch_abandon :: proc(r: ^Reader) {
	b := &r.copy_batch
	copy_batch_discard(b)
	for index in 0 ..< b.count {
		pending := &b.pending[index]
		if pending.target != nil {
			_ = pending.target->Release()
		}
		release_sample(&pending.sample)
		pending^ = {}
	}
	b.count = 0
}

// Closes the deferred recording, discarding whatever it holds. A finished but
// unexecuted command list is released the same way; nothing is submitted.
copy_batch_discard :: proc(b: ^Copy_Batch) {
	if b.command != nil {
		_ = b.command->Release()
		b.command = nil
		return
	}
	if b.count == 0 || b.deferred == nil {
		return
	}
	discarded: ^d3d11.ICommandList
	if succeeded(b.deferred->FinishCommandList(false, &discarded)) {
		if discarded != nil {
			_ = discarded->Release()
		}
	} else {
		// The deferred context still holds recorded commands that can never
		// be submitted safely; drop the context with them.
		_ = b.deferred->Release()
		b.deferred = nil
	}
}

// The retention reset the decode paths use: no pending copy may outlive the
// window it was recorded against.
retention_reset :: proc(r: ^Reader) {
	copy_batch_abandon(r)
	retain_clear(&r.retained)
	// A cleared window leaves a hole: the next lookback must re-seek instead of
	// resuming past it.
	r.prefetch = prefetch_cursor_empty()
}

copy_batch_destroy :: proc(r: ^Reader) {
	copy_batch_abandon(r)
	b := &r.copy_batch
	if b.event != nil {
		_ = b.event->Release()
		b.event = nil
	}
	if b.deferred != nil {
		_ = b.deferred->Release()
		b.deferred = nil
	}
}

// Records one retention copy instead of executing it. `request` is the
// timestamp the user asked for; the window partition is anchored on it, not on
// the frame being retained. Returns whether the timestamp is retained (or will
// be once the batch runs).
retain_enqueue :: proc(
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
		return true
	}
	if !copy_batch_ensure(r) {
		retain_failed(r, class)
		return false
	}
	tex, sub, result := dxgi_texture(sample)
	if result != .Ok {
		retain_failed(r, class)
		return false
	}
	defer tex->Release()
	desc: d3d11.TEXTURE2D_DESC
	tex->GetDesc(&desc)
	bytes := window.bgra_bytes(int(desc.Width), int(desc.Height))
	// The serve path is a 1:1 copy into a B8G8R8A8 caller texture, so only an
	// A8 decoder surface can be retained; anything else falls back to a seek.
	if bytes == 0 || desc.Format != .B8G8R8A8_UNORM {
		retain_failed(r, class)
		return false
	}
	owned, acquired := acquire_texture(r, desc)
	if !acquired {
		retain_failed(r, class)
		return false
	}
	if !copy_batch_ensure(r) {
		_ = owned->Release()
		retain_failed(r, class)
		return false
	}
	partition, gop_frames := retain_partition(r, request)
	capacity := window.capacity(bytes, gop_frames, ret.limits)
	b := &r.copy_batch
	b.deferred->CopySubresourceRegion(
		cast(^d3d11.IResource)owned,
		0,
		0,
		0,
		0,
		cast(^d3d11.IResource)tex,
		sub,
		nil,
	)
	sample->AddRef()
	b.pending[b.count] = Pending_Copy {
		sample    = sample,
		target    = owned,
		ts        = ts,
		dur       = dur,
		bytes     = bytes,
		limits    = capacity.limits,
		partition = partition,
		kind      = retain_kind_for(partition, ts, class),
		class     = class,
	}
	b.count += 1
	if b.count >= copy_batch_limit {
		copy_batch_flush(r)
	}
	return true
}

retain_frame :: proc(
	r: ^Reader,
	request: i64,
	sample: ^IMFSample,
	ts, dur: i64,
	class := Retain_Class.Fill,
) -> bool {
	if copy_batch_enabled(r) {
		return retain_enqueue(r, request, sample, ts, dur, class)
	}
	return retain_push(r, request, sample, ts, dur, class)
}

copy_batch_flush :: proc(r: ^Reader) {
	b := &r.copy_batch
	if b.count == 0 {
		return
	}
	if b.deferred == nil || b.event == nil || d3d_context == nil {
		copy_batch_abandon(r)
		return
	}
	command: ^d3d11.ICommandList
	if !succeeded(b.deferred->FinishCommandList(false, &command)) {
		if command != nil {
			_ = command->Release()
		}
		b.command = nil
		copy_batch_abandon(r)
		return
	}
	b.command = command

	lock_started := time.tick_now()
	if !context_lock(current_context_class()) {
		copy_batch_abandon(r)
		r.error = true
		return
	}
	r.retain_lock_ns += i64(time.tick_since(lock_started))
	timing := timing_begin(&r.retained.timing)
	exec_started := time.tick_now()
	d3d_context->ExecuteCommandList(b.command, false)
	exec_elapsed := i64(time.tick_since(exec_started))
	d3d_context->End(event_async(b.event))
	d3d_context->Flush()
	timing_end(&r.retained.timing, timing)
	// The batch is queued in submission order, so a later Program turn cannot
	// overtake it; polling outside the turn keeps the shared immediate context
	// free while the GPU drains.
	context_unlock()

	// The submitted command list owns the source resources now. Releasing the
	// decoder samples here lets the decoder keep producing while this thread
	// waits for the copies; holding them would deadlock the decoder against a
	// wait that its own queued work has to complete. D3D11 keeps the resource
	// alive for the queued command, and later decoder writes on the same
	// immediate context are ordered after the copy.
	for index in 0 ..< b.count {
		release_sample(&b.pending[index].sample)
	}

	wait_started := time.tick_now()
	wait_result: HRESULT
	wait_flags := u32(d3d11.ASYNC_GETDATA_FLAGS{.DONOTFLUSH})
	for {
		wait_result = d3d_context->GetData(event_async(b.event), nil, 0, wait_flags)
		state, stepped := batch_wait_step(wait_result, time.tick_since(wait_started))
		wait_result = stepped
		if state != .Not_Ready {
			break
		}
		time.sleep(time.Millisecond)
	}
	wait_elapsed := i64(time.tick_since(wait_started))
	// The wait is CPU time spent on this copy, not GPU work: the timestamp
	// queries measure the GPU duration, so counting the wait here keeps
	// copy_wait_ms = copy_ms - gpu_ms honest.
	r.retain_copy_ns += exec_elapsed + wait_elapsed
	r.retain_push_copy_ns += exec_elapsed + wait_elapsed

	_ = b.command->Release()
	b.command = nil

	if batch_wait_state(wait_result) != .Signaled {
		// The query is only reusable after a completed wait. Drop it so the
		// next batch creates a fresh one, and release (do not recycle) the
		// targets: the GPU may still reference them.
		_ = b.event->Release()
		b.event = nil
		for index in 0 ..< b.count {
			release_texture(Entry{texture = b.pending[index].target, bytes = b.pending[index].bytes})
			b.pending[index] = {}
		}
		b.count = 0
		lost := device_check()
		// A pure timeout is retryable: the batch is dropped, but the reader is
		// not poisoned for the rest of the drag. A lost device or any other
		// wait error is fatal for this session.
		r.error = lost || wait_result != BATCH_WAIT_TIMEOUT_HR
		fmt.eprintf("retention batch wait failed: 0x%08x\n", u32(wait_result))
		return
	}

	for index in 0 ..< b.count {
		pending := b.pending[index]
		outcome := window.push_with(
			&r.retained.store,
			pending.ts,
			pending.dur,
			pending.bytes,
			Entry{texture = pending.target, bytes = pending.bytes},
			pending.limits,
			{partition = pending.partition, kind = pending.kind},
			recycle_entry,
			rawptr(&r.retained),
		)
		switch outcome {
		case .Stored:
			r.retained_frames += 1
			retain_note_gop(r, pending.ts)
		case .Duplicate:
			redundant := Entry{texture = pending.target, bytes = pending.bytes}
			recycle_entry(&redundant, rawptr(&r.retained))
			retain_note_gop(r, pending.ts)
		case .Rejected:
			rejected := Entry{texture = pending.target, bytes = pending.bytes}
			recycle_entry(&rejected, rawptr(&r.retained))
			if pending.class == .Fill {
				r.retention_failures += 1
			}
		}
		b.pending[index] = {}
	}
	b.count = 0
}
