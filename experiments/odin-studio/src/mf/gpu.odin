package mf

import "core:fmt"
import "core:time"

import d3d11 "vendor:directx/d3d11"
import dxgi "vendor:directx/dxgi"

Frame_Gpu :: struct {
	texture: ^d3d11.ITexture2D,
	width:   u32,
	height:  u32,
}

Gpu_Debug :: struct {
	blt_hr: u32,
}

Gpu_Output :: struct {
	enumerator:     ^d3d11.IVideoProcessorEnumerator,
	processor:      ^d3d11.IVideoProcessor,
	input_view:     ^d3d11.IVideoProcessorInputView,
	input_texture:  ^d3d11.ITexture2D,
	input_sub:      u32,
	output_view:    ^d3d11.IVideoProcessorOutputView,
	output_texture: ^d3d11.ITexture2D,
	texture:        ^d3d11.ITexture2D,
	width:          u32,
	height:         u32,
	input_width:    u32,
	input_height:   u32,
	input_mips:     u32,
	input_format:   dxgi.FORMAT,
	debug:          Gpu_Debug,
	probed:         bool,
	failed:         bool,
}

create_output_texture :: proc(width, height: u32) -> (texture: ^d3d11.ITexture2D, ok: bool) {
	if d3d_device == nil || width == 0 || height == 0 {
		return nil, false
	}
	desc := d3d11.TEXTURE2D_DESC {
		Width      = width,
		Height     = height,
		MipLevels  = 1,
		ArraySize  = 1,
		Format     = .B8G8R8A8_UNORM,
		SampleDesc = dxgi.SAMPLE_DESC{Count = 1},
		Usage      = .DEFAULT,
		BindFlags  = {.RENDER_TARGET, .SHADER_RESOURCE},
	}
	if !succeeded(d3d_device->CreateTexture2D(&desc, nil, &texture)) {
		return nil, false
	}
	return texture, true
}

destroy_output_texture :: proc(texture: ^d3d11.ITexture2D) {
	if texture != nil {
		_ = texture->Release()
	}
}

gpu_views_release :: proc(g: ^Gpu_Output) {
	if g.input_view != nil {
		_ = g.input_view->Release()
		g.input_view = nil
	}
	if g.input_texture != nil {
		_ = g.input_texture->Release()
		g.input_texture = nil
	}
	if g.output_view != nil {
		_ = g.output_view->Release()
		g.output_view = nil
	}
	if g.output_texture != nil {
		_ = g.output_texture->Release()
		g.output_texture = nil
	}
}

gpu_session_release :: proc(g: ^Gpu_Output) {
	gpu_views_release(g)
	if g.processor != nil {
		_ = g.processor->Release()
		g.processor = nil
	}
	if g.enumerator != nil {
		_ = g.enumerator->Release()
		g.enumerator = nil
	}
	g.width, g.height = 0, 0
	g.input_width, g.input_height, g.input_mips = 0, 0, 0
	g.input_format = .UNKNOWN
}

gpu_release :: proc(r: ^Reader) {
	g := &r.gpu
	gpu_session_release(g)
	if g.texture != nil {
		_ = g.texture->Release()
		g.texture = nil
	}
}

gpu_fail :: proc(r: ^Reader, label: string, hr: HRESULT) {
	r.gpu.failed = true
	gpu_release(r)
	fmt.eprintf("mf: GPU frame path disabled: %s 0x%08x\n", label, u32(hr))
}

gpu_available :: proc(r: ^Reader) -> bool {
	return d3d_device != nil && d3d_context != nil && d3d_video_device != nil && !r.gpu.failed
}

plane_srv_ok :: proc(tex: ^d3d11.ITexture2D, desc: d3d11.TEXTURE2D_DESC, sub: u32, format: dxgi.FORMAT, plane: u32) -> bool {
	slice := sub / max(desc.MipLevels, 1)
	srv := SHADER_RESOURCE_VIEW_DESC1 {
		Format        = format,
		ViewDimension = .TEXTURE2DARRAY,
	}
	srv.Texture2DArray = {
		MostDetailedMip = 0,
		MipLevels       = 1,
		FirstArraySlice = slice,
		ArraySize       = 1,
		PlaneSlice      = plane,
	}
	view, hr := create_view1(cast(^d3d11.IResource)tex, &srv)
	if !succeeded(hr) {
		return false
	}
	_ = view->Release()
	return true
}

probe_hardware_desc :: proc(r: ^Reader, tex: ^d3d11.ITexture2D, sub: u32) {
	if r.gpu.probed {
		return
	}
	r.gpu.probed = true
	desc: d3d11.TEXTURE2D_DESC
	tex->GetDesc(&desc)
	shader_resource := .SHADER_RESOURCE in desc.BindFlags
	plane_srv_0: bool
	plane_srv_1: bool
	planar := desc.Format == .NV12 || desc.Format == .P010
	if planar {
		plane_srv_0 = plane_srv_ok(tex, desc, sub, .R8_UNORM, 0)
		plane_srv_1 = plane_srv_ok(tex, desc, sub, .R8G8_UNORM, 1)
	}
	fmt.printf(
		"mf: decoder texture %dx%d format=%d array=%d bind=0x%X usage=%d misc=0x%X srv=%v plane0=%v plane1=%v\n",
		desc.Width,
		desc.Height,
		u32(desc.Format),
		desc.ArraySize,
		transmute(u32)desc.BindFlags,
		u32(desc.Usage),
		transmute(u32)desc.MiscFlags,
		shader_resource,
		plane_srv_0,
		plane_srv_1,
	)
}

gpu_setup :: proc(r: ^Reader, desc: d3d11.TEXTURE2D_DESC) -> bool {
	if d3d_device == nil || d3d_video_device == nil || d3d_video_context == nil {
		return false
	}
	g := &r.gpu
	gpu_session_release(g)

	rate := dxgi.RATIONAL{Numerator = max(r.fps_n, 1), Denominator = max(r.fps_d, 1)}
	content := d3d11.VIDEO_PROCESSOR_CONTENT_DESC {
		InputFrameFormat = .PROGRESSIVE,
		InputFrameRate   = rate,
		InputWidth       = desc.Width,
		InputHeight      = desc.Height,
		OutputFrameRate  = rate,
		OutputWidth      = r.out_w,
		OutputHeight     = r.out_h,
		Usage            = .PLAYBACK_NORMAL,
	}
	hr := d3d_video_device->CreateVideoProcessorEnumerator(&content, &g.enumerator)
	if !succeeded(hr) {
		gpu_fail(r, "CreateVideoProcessorEnumerator", hr)
		return false
	}

	hr = d3d_video_device->CreateVideoProcessor(g.enumerator, 0, &g.processor)
	if !succeeded(hr) {
		gpu_fail(r, "CreateVideoProcessor", hr)
		return false
	}
	if !context_lock(current_context_class()) {
		gpu_session_release(g)
		r.error = true
		return false
	}
	d3d_video_context->VideoProcessorSetStreamFrameFormat(g.processor, 0, .PROGRESSIVE)
	if desc.Width > r.out_w || desc.Height > r.out_h {
		rect := d3d11.RECT {
			right  = i32(min(desc.Width, max(r.src_w, r.out_w))),
			bottom = i32(min(desc.Height, max(r.src_h, r.out_h))),
		}
		d3d_video_context->VideoProcessorSetStreamSourceRect(g.processor, 0, true, &rect)
	}
	context_unlock()

	g.width, g.height = r.out_w, r.out_h
	g.input_width, g.input_height = desc.Width, desc.Height
	g.input_mips = max(desc.MipLevels, 1)
	g.input_format = desc.Format
	return true
}

output_texture_ok :: proc(desc: d3d11.TEXTURE2D_DESC, width, height: u32) -> bool {
	return desc.Width == width &&
	       desc.Height == height &&
	       desc.Format == .B8G8R8A8_UNORM &&
	       .RENDER_TARGET in desc.BindFlags
}

gpu_output_view :: proc(r: ^Reader, texture: ^d3d11.ITexture2D) -> bool {
	g := &r.gpu
	desc: d3d11.TEXTURE2D_DESC
	texture->GetDesc(&desc)
	if !output_texture_ok(desc, g.width, g.height) {
		fmt.eprintf(
			"mf: GPU output texture mismatch: %ux%u format=%v render_target=%v (want %ux%u BGRA8)\n",
			desc.Width,
			desc.Height,
			desc.Format,
			.RENDER_TARGET in desc.BindFlags,
			g.width,
			g.height,
		)
		r.error = true
		g.failed = true
		return false
	}
	if g.output_view != nil && g.output_texture == texture {
		return true
	}
	if g.output_view != nil {
		_ = g.output_view->Release()
		g.output_view = nil
	}
	if g.output_texture != nil {
		_ = g.output_texture->Release()
		g.output_texture = nil
	}
	ov := d3d11.VIDEO_PROCESSOR_OUTPUT_VIEW_DESC{ViewDimension = .TEXTURE2D}
	ov.Texture2D = {MipSlice = 0}
	hr := d3d_video_device->CreateVideoProcessorOutputView(
		cast(^d3d11.IResource)texture,
		g.enumerator,
		&ov,
		&g.output_view,
	)
	if !succeeded(hr) {
		gpu_fail(r, "CreateVideoProcessorOutputView", hr)
		return false
	}
	_ = texture->AddRef()
	g.output_texture = texture
	return true
}

input_view_parts :: proc(sub, mips: u32) -> (slice, mip: u32) {
	levels := max(mips, 1)
	return sub / levels, sub % levels
}

gpu_input_view :: proc(r: ^Reader, tex: ^d3d11.ITexture2D, sub: u32) -> bool {
	g := &r.gpu
	if g.input_view != nil && g.input_texture == tex && g.input_sub == sub {
		return true
	}
	if g.input_view != nil {
		_ = g.input_view->Release()
		g.input_view = nil
	}
	if g.input_texture != nil {
		_ = g.input_texture->Release()
		g.input_texture = nil
	}
	mips := max(g.input_mips, 1)
	slice, mip := input_view_parts(sub, mips)
	iv := d3d11.VIDEO_PROCESSOR_INPUT_VIEW_DESC{ViewDimension = .TEXTURE2D}
	iv.Texture2D = {MipSlice = mip, ArraySlice = slice}
	hr := d3d_video_device->CreateVideoProcessorInputView(
		cast(^d3d11.IResource)tex,
		g.enumerator,
		&iv,
		&g.input_view,
	)
	if !succeeded(hr) {
		return false
	}
	_ = tex->AddRef()
	g.input_texture = tex
	g.input_sub = sub
	return true
}

gpu_blit :: proc(r: ^Reader) -> HRESULT {
	g := &r.gpu
	stream := d3d11.VIDEO_PROCESSOR_STREAM {
		Enable            = dxgi.BOOL(1),
		OutputIndex       = 0,
		InputFrameOrField = 0,
		pInputSurface     = g.input_view,
	}
	if !context_lock(current_context_class()) {
		return DXGI_ERROR_DEVICE_REMOVED_HR
	}
	hr := d3d_video_context->VideoProcessorBlt(g.processor, g.output_view, 0, 1, &stream)
	context_unlock()
	return hr
}

gpu_copy :: proc(r: ^Reader, tex: ^d3d11.ITexture2D, sub: u32, desc: d3d11.TEXTURE2D_DESC, target: ^d3d11.ITexture2D) -> bool {
	g := &r.gpu
	if desc.Format != .B8G8R8A8_UNORM || desc.Width != g.width || desc.Height != g.height {
		return false
	}
	target_desc: d3d11.TEXTURE2D_DESC
	target->GetDesc(&target_desc)
	if target_desc.Width != g.width || target_desc.Height != g.height ||
	   target_desc.Format != .B8G8R8A8_UNORM {
		return false
	}
	if !context_lock(current_context_class()) {
		return false
	}
	d3d_context->CopySubresourceRegion(cast(^d3d11.IResource)target, 0, 0, 0, 0, cast(^d3d11.IResource)tex, sub, nil)
	context_unlock()
	return true
}

gpu_sample_into :: proc(r: ^Reader, sample: ^IMFSample, target: ^d3d11.ITexture2D) -> bool {
	if r.gpu.failed {
		return false
	}
	tex, sub, result := dxgi_texture(sample)
	if result != .Ok {
		return false
	}
	defer tex->Release()

	desc: d3d11.TEXTURE2D_DESC
	tex->GetDesc(&desc)
	probe_hardware_desc(r, tex, sub)

	g := &r.gpu
	if g.enumerator == nil || g.processor == nil || g.width != r.out_w || g.height != r.out_h ||
	   g.input_width != desc.Width || g.input_height != desc.Height ||
	   g.input_mips != max(desc.MipLevels, 1) ||
	   g.input_format != desc.Format {
		if !gpu_setup(r, desc) {
			return false
		}
	}
	if !gpu_output_view(r, target) {
		return false
	}

	blit_started := time.tick_now()
	if gpu_input_view(r, tex, sub) {
		hr := gpu_blit(r)
		if succeeded(hr) {
			r.blit_ns += i64(time.tick_since(blit_started))
			return true
		}
		if device_check() {
			gpu_fail(r, "VideoProcessorBlt", hr)
			return false
		}
		if g.debug.blt_hr == 0 {
			g.debug.blt_hr = u32(hr)
			fmt.eprintf("mf: VideoProcessorBlt 0x%08x; falling back to a copy\n", u32(hr))
		}
	}
	if gpu_copy(r, tex, sub, desc, target) {
		r.blit_ns += i64(time.tick_since(blit_started))
		return true
	}
	gpu_fail(r, "GPU frame copy", HRESULT(g.debug.blt_hr))
	return false
}

gpu_frame :: proc(r: ^Reader, sample: ^IMFSample) -> (frame: Frame_Gpu, ok: bool) {
	g := &r.gpu
	if g.failed {
		return {}, false
	}
	if g.texture == nil {
		texture, created := create_output_texture(r.out_w, r.out_h)
		if !created {
			return {}, false
		}
		g.texture = texture
	}
	if !gpu_sample_into(r, sample, g.texture) {
		return {}, false
	}
	return Frame_Gpu{texture = g.texture, width = g.width, height = g.height}, true
}

read_next_gpu :: proc(r: ^Reader) -> (frame: Frame_Gpu, pts, dur: i64, ok: bool) {
	sample, sample_ts, duration, found := next_sample(r)
	if !found {
		return {}, 0, 0, false
	}
	defer release_sample(&sample)
	built_frame, built := gpu_frame(r, sample)
	if !built {
		return {}, 0, 0, false
	}
	return built_frame, sample_ts, duration, true
}

// A retained texture that could not be served is dropped with its window, so
// the bad entry is not served and re-failed on every request.
retain_serve_failed :: proc(r: ^Reader) {
	r.retention_failures += 1
	retain_clear(&r.retained)
	r.prefetch = prefetch_cursor_empty()
}

read_frame_into :: proc(
	r: ^Reader,
	target_seconds: f64,
	texture: ^d3d11.ITexture2D,
	width, height: u32,
) -> (
	pts, dur: i64,
	ok: bool,
) {
	if texture == nil || width != r.out_w || height != r.out_h {
		return 0, 0, false
	}
	frame, found := read_frame_sample(r, target_seconds)
	if !found {
		return 0, 0, false
	}
	if frame.texture != nil {
		if retain_copy(r, frame.texture, texture) {
			return frame.ts, frame.dur, true
		}
		// The retained texture could not be served; drop the window so the bad
		// entry is not served and re-failed on every request, and take the plain
		// seek for this one.
		retain_serve_failed(r)
		plain, plain_found := read_frame_sample(r, target_seconds, false)
		if !plain_found || plain.sample == nil {
			return 0, 0, false
		}
		if !gpu_sample_into(r, plain.sample, texture) {
			return 0, 0, false
		}
		return plain.ts, plain.dur, true
	}
	if !gpu_sample_into(r, frame.sample, texture) {
		return 0, 0, false
	}
	return frame.ts, frame.dur, true
}

read_next_into :: proc(
	r: ^Reader,
	texture: ^d3d11.ITexture2D,
	width, height: u32,
) -> (
	pts, dur: i64,
	ok: bool,
) {
	if texture == nil || width != r.out_w || height != r.out_h {
		return 0, 0, false
	}
	sample, sample_ts, duration, found := next_sample(r)
	if !found {
		return 0, 0, false
	}
	defer release_sample(&sample)
	if !gpu_sample_into(r, sample, texture) {
		return 0, 0, false
	}
	return sample_ts, duration, true
}

output_texture_argb :: proc(r: ^Reader, texture: ^d3d11.ITexture2D, width, height: u32, dst: []u32) -> bool {
	if texture == nil || len(dst) < int(width) * int(height) {
		return false
	}
	return texture_argb(r, texture, 0, cast(rawptr)raw_data(dst), int(width), int(height)) == .Ok
}
