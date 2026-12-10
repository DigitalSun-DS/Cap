package mf

import "core:sync"
import "core:time"

import d3d11 "vendor:directx/d3d11"

import context_owner "./context_owner"

app_owned: bool

gpu_ready :: proc() -> bool {
	return d3d_ready() && d3d_video_device != nil && d3d_video_context != nil
}

d3d_ready :: proc() -> bool {
	return d3d_device != nil && d3d_context != nil
}

Context_Class :: context_owner.Class

Class_Stats :: struct {
	waits:       u64,
	grants:      u64,
	wait_max_ms: f64,
}

Context_Stats :: struct {
	program:   Class_Stats,
	composite: Class_Stats,
	scrub:     Class_Stats,
	export:    Class_Stats,
}

context_state: context_owner.Policy
context_initialized: bool
context_cond: sync.Cond
context_waits: [context_owner.CLASS_COUNT]u64
context_wait_max_ns: [context_owner.CLASS_COUNT]i64

// The class of the work on this thread. Each worker's thread_init hook declares
// its role once; an undeclared thread runs at the lowest class rather than
// silently outranking everyone.
@(thread_local) context_class: context_owner.Class
@(thread_local) context_declared: bool

context_initialize :: proc() {
	sync.lock(&d3d_context_mutex)
	if !context_initialized {
		context_state = context_owner.init()
		context_initialized = true
	}
	sync.unlock(&d3d_context_mutex)
}

set_context_class :: proc(class: context_owner.Class) {
	context_class = class
	context_declared = true
}

current_context_class :: proc() -> context_owner.Class {
	if !context_declared {
		return .Export
	}
	return context_class
}

context_stats_reset :: proc() {
	sync.lock(&d3d_context_mutex)
	defer sync.unlock(&d3d_context_mutex)
	context_waits = {}
	context_wait_max_ns = {}
	context_state.grants = {}
	context_state.skipped = {}
}

// Serializes the shared immediate context and hands it to the highest-priority
// waiter. A holder is never preempted, so the D3D11 section stays atomic; the
// policy orders the next owner and the mutex guards the policy.
//
// The wait is checked against device loss on a bounded interval. A removed
// device can never make progress, so waiting for a turn would only freeze the
// caller (the UI thread takes this lock every frame). On loss the policy is
// reset and `false` is returned; the caller must skip its GPU work.
CONTEXT_LOSS_CHECK :: 20 * time.Millisecond

context_lock :: proc(class: context_owner.Class) -> bool {
	sync.lock(&d3d_context_mutex)
	if !context_initialized {
		context_state = context_owner.init()
		context_initialized = true
	}
	ticket := context_owner.enter(&context_state, class)
	started := time.tick_now()
	blocked := false
	for {
		if context_owner.stale(&context_state, ticket) {
			sync.unlock(&d3d_context_mutex)
			return false
		}
		if device_lost() {
			context_owner.reset(&context_state)
			sync.cond_broadcast(&context_cond)
			sync.unlock(&d3d_context_mutex)
			return false
		}
		if context_owner.take(&context_state, ticket) {
			break
		}
		blocked = true
		woke := sync.cond_wait_with_timeout(&context_cond, &d3d_context_mutex, CONTEXT_LOSS_CHECK)
		if !woke {
			_ = device_check()
		}
	}
	if blocked {
		waited := i64(time.tick_since(started))
		context_waits[class] += 1
		context_wait_max_ns[class] = max(context_wait_max_ns[class], waited)
	}
	sync.unlock(&d3d_context_mutex)
	return true
}

context_unlock :: proc() {
	sync.lock(&d3d_context_mutex)
	class, held := context_owner.owner(&context_state)
	if held {
		context_owner.release(&context_state, class)
	}
	sync.cond_broadcast(&context_cond)
	sync.unlock(&d3d_context_mutex)
}

context_stats :: proc() -> Context_Stats {
	sync.lock(&d3d_context_mutex)
	defer sync.unlock(&d3d_context_mutex)
	stats: Context_Stats
	raw: [context_owner.CLASS_COUNT]Class_Stats
	for rank in 0 ..< context_owner.CLASS_COUNT {
		class := context_owner.Class(rank)
		raw[rank] = {
			waits       = context_waits[class],
			grants      = context_owner.grants(&context_state, class),
			wait_max_ms = f64(context_wait_max_ns[class]) / 1e6,
		}
	}
	stats.program = raw[context_owner.Class.Program]
	stats.composite = raw[context_owner.Class.Composite]
	stats.scrub = raw[context_owner.Class.Scrub]
	stats.export = raw[context_owner.Class.Export]
	return stats
}

user_count :: proc() -> int {
	sync.lock(&mf_mutex)
	defer sync.unlock(&mf_mutex)
	return mf_users
}

// Pins the shared D3D11 device for the process so the host renderer draws on
// it. The reserved user keeps thread shutdown from releasing a device the
// window still uses; balance it with shutdown_device.
init_device :: proc() -> bool {
	context_initialize()
	sync.lock(&mf_mutex)
	defer sync.unlock(&mf_mutex)
	if app_owned {
		return gpu_ready()
	}
	if mf_users == 0 {
		if !succeeded(MFStartup(MF_VERSION, MFSTARTUP_LITE)) {
			return false
		}
		if !init_d3d() {
			_ = MFShutdown()
			return false
		}
	} else if d3d_manager == nil {
		return false
	}
	app_owned = true
	mf_users += 1
	return gpu_ready()
}

shutdown_device :: proc() {
	sync.lock(&mf_mutex)
	defer sync.unlock(&mf_mutex)
	if !app_owned {
		return
	}
	app_owned = false
	if mf_users > 0 {
		mf_users -= 1
	}
	if mf_users == 0 {
		shutdown_d3d()
		_ = MFShutdown()
	}
}

device_handle :: proc() -> rawptr {
	return rawptr(d3d_device)
}

context_handle :: proc() -> rawptr {
	return rawptr(d3d_context)
}

frame_texture_create :: proc(width, height: int) -> rawptr {
	if width <= 0 || height <= 0 {
		return nil
	}
	texture, ok := create_output_texture(u32(width), u32(height))
	if !ok {
		return nil
	}
	return rawptr(texture)
}

frame_texture_destroy :: proc(texture: rawptr) {
	destroy_output_texture(cast(^d3d11.ITexture2D)texture)
}

read_next_texture :: proc(r: ^Reader, texture: rawptr) -> (pts, dur: i64, ok: bool) {
	if texture == nil || !gpu_available(r) {
		return 0, 0, false
	}
	return read_next_into(r, cast(^d3d11.ITexture2D)texture, r.out_w, r.out_h)
}

// Decodes the frame containing `seconds` into a caller-owned texture. The
// compositor drives a layer's clock with it, so it seeks only when the target
// leaves the reader's look-ahead window.
read_frame_texture :: proc(r: ^Reader, seconds: f64, texture: rawptr) -> (pts, dur: i64, ok: bool) {
	if texture == nil || !gpu_available(r) {
		return 0, 0, false
	}
	return read_frame_into(r, seconds, cast(^d3d11.ITexture2D)texture, r.out_w, r.out_h)
}
