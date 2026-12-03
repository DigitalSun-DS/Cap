package mf

import "core:sync"

import d3d11 "vendor:directx/d3d11"

app_owned: bool

gpu_ready :: proc() -> bool {
	return d3d_ready() && d3d_video_device != nil && d3d_video_context != nil
}

d3d_ready :: proc() -> bool {
	return d3d_device != nil && d3d_context != nil
}

context_lock :: proc() {
	sync.lock(&d3d_context_mutex)
}

context_unlock :: proc() {
	sync.unlock(&d3d_context_mutex)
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
