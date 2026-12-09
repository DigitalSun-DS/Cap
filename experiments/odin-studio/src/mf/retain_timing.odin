package mf

import d3d11 "vendor:directx/d3d11"

// Diagnostic GPU timing for the retention copies. Each measured copy brackets
// CopySubresourceRegion with two timestamp queries inside a timestamp-disjoint
// interval, all issued on the shared immediate context under the same lock the
// copy already holds. Results are resolved lazily with DONOTFLUSH when a ring
// slot is reused, so the drag path never blocks on the GPU for a measurement.
// Disabled by default: no query is created and no command is issued.

RETAIN_TIMING_SLOTS :: 32

retain_timing_enabled: bool

configure_retain_timing :: proc(enabled: bool) {
	retain_timing_enabled = enabled
}

Timing_Slot :: struct {
	start:    ^d3d11.IQuery,
	stop:     ^d3d11.IQuery,
	disjoint: ^d3d11.IQuery,
	pending:  bool,
}

Retain_Timing :: struct {
	ready:     bool,
	failed:    bool,
	slots:     [RETAIN_TIMING_SLOTS]Timing_Slot,
	head:      int,
	gpu_ns:    i64,
	resolved:  int,
	dropped:   int,
	disjoint:  int,
}

timing_async :: #force_inline proc(query: ^d3d11.IQuery) -> ^d3d11.IAsynchronous {
	return cast(^d3d11.IAsynchronous)query
}

timing_ensure :: proc(t: ^Retain_Timing) -> bool {
	if t.ready {
		return true
	}
	if t.failed || d3d_device == nil || d3d_context == nil {
		return false
	}
	stamp := d3d11.QUERY_DESC{Query = .TIMESTAMP}
	disjoint := d3d11.QUERY_DESC{Query = .TIMESTAMP_DISJOINT}
	for &slot in t.slots {
		if !succeeded(d3d_device->CreateQuery(&stamp, &slot.start)) ||
		   !succeeded(d3d_device->CreateQuery(&stamp, &slot.stop)) ||
		   !succeeded(d3d_device->CreateQuery(&disjoint, &slot.disjoint)) {
			t.failed = true
			return false
		}
	}
	t.ready = true
	return true
}

// timing_resolve reads a slot's queries without flushing. Any query not ready
// leaves the slot pending; the caller decides whether to keep waiting or drop
// it, so a measurement never stalls the copy path.
timing_resolve :: proc(t: ^Retain_Timing, slot: ^Timing_Slot) {
	if !slot.pending {
		return
	}
	begin_ts, end_ts: u64
	data: d3d11.QUERY_DATA_TIMESTAMP_DISJOINT
	flags := u32(d3d11.ASYNC_GETDATA_FLAGS{.DONOTFLUSH})
	if d3d_context->GetData(timing_async(slot.disjoint), &data, size_of(data), flags) != 0 ||
	   d3d_context->GetData(timing_async(slot.start), &begin_ts, size_of(begin_ts), flags) != 0 ||
	   d3d_context->GetData(timing_async(slot.stop), &end_ts, size_of(end_ts), flags) != 0 {
		return
	}
	slot.pending = false
	if data.Disjoint || data.Frequency == 0 {
		t.disjoint += 1
		return
	}
	if end_ts > begin_ts {
		t.gpu_ns += i64((end_ts - begin_ts) * 1_000_000_000 / data.Frequency)
	}
	t.resolved += 1
}

timing_begin :: proc(t: ^Retain_Timing) -> ^Timing_Slot {
	if !retain_timing_enabled || !timing_ensure(t) {
		return nil
	}
	slot := &t.slots[t.head % RETAIN_TIMING_SLOTS]
	t.head += 1
	timing_resolve(t, slot)
	if slot.pending {
		t.dropped += 1
		slot.pending = false
	}
	slot.pending = true
	d3d_context->Begin(timing_async(slot.disjoint))
	d3d_context->End(timing_async(slot.start))
	return slot
}

timing_end :: proc(t: ^Retain_Timing, slot: ^Timing_Slot) {
	if slot == nil {
		return
	}
	d3d_context->End(timing_async(slot.stop))
	d3d_context->End(timing_async(slot.disjoint))
}

timing_pending :: proc(t: ^Retain_Timing) -> int {
	return t.head - t.resolved - t.dropped - t.disjoint
}

timing_destroy :: proc(t: ^Retain_Timing) {
	for &slot in t.slots {
		if slot.start != nil {
			_ = slot.start->Release()
		}
		if slot.stop != nil {
			_ = slot.stop->Release()
		}
		if slot.disjoint != nil {
			_ = slot.disjoint->Release()
		}
	}
	t^ = {}
}
