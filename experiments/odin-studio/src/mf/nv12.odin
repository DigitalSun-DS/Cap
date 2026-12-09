package mf

import "core:fmt"

import d3d11 "vendor:directx/d3d11"
import dxgi "vendor:directx/dxgi"

// The encoder keeps a submitted texture until it has produced that frame's
// bitstream. The writer waits while the encoder holds more than this limit, so
// the ring always has a texture the encoder no longer reads.
NV12_RING :: 32
NV12_QUEUE_LIMIT :: NV12_RING - 8

// Output of the render core for an export frame: one BGRA source texture is
// cropped/scaled and converted to NV12 on the GPU, ready for the hardware
// encoder. Nothing is read back to system memory.
Nv12_Target :: struct {
	enumerator:    ^d3d11.IVideoProcessorEnumerator,
	processor:     ^d3d11.IVideoProcessor,
	input_view:    ^d3d11.IVideoProcessorInputView,
	input_texture: ^d3d11.ITexture2D,
	textures:      [NV12_RING]^d3d11.ITexture2D,
	output_views:  [NV12_RING]^d3d11.IVideoProcessorOutputView,
	ring:          int,
	width:         u32,
	height:        u32,
	input_width:   u32,
	input_height:  u32,
	fps_n:         u32,
	fps_d:         u32,
	supported:     bool,
}

nv12_target_init :: proc(
	t: ^Nv12_Target,
	input_width, input_height, width, height, fps_n, fps_d: u32,
) -> (ok: bool, err: string) {
	t^ = {}
	if d3d_device == nil || d3d_video_device == nil || d3d_video_context == nil {
		return false, "DXVA is unavailable"
	}
	if width == 0 || height == 0 || width % 2 != 0 || height % 2 != 0 {
		return false, fmt.aprintf("NV12 needs even output dimensions, got %dx%d", width, height)
	}
	rate := dxgi.RATIONAL{Numerator = max(fps_n, 1), Denominator = max(fps_d, 1)}
	content := d3d11.VIDEO_PROCESSOR_CONTENT_DESC {
		InputFrameFormat = .PROGRESSIVE,
		InputFrameRate   = rate,
		InputWidth       = input_width,
		InputHeight      = input_height,
		OutputFrameRate  = rate,
		OutputWidth      = width,
		OutputHeight     = height,
		Usage            = .OPTIMAL_SPEED,
	}
	hr := d3d_video_device->CreateVideoProcessorEnumerator(&content, &t.enumerator)
	if !succeeded(hr) {
		return false, fmt.aprintf("CreateVideoProcessorEnumerator 0x%08x", u32(hr))
	}
	input_flags, output_flags: u32
	_ = t.enumerator->CheckVideoProcessorFormat(.B8G8R8A8_UNORM, &input_flags)
	_ = t.enumerator->CheckVideoProcessorFormat(.NV12, &output_flags)
	if output_flags & u32(d3d11.VIDEO_PROCESSOR_FORMAT_SUPPORT.OUTPUT) == 0 {
		nv12_target_destroy(t)
		return false, "the video processor cannot output NV12"
	}
	if input_flags & u32(d3d11.VIDEO_PROCESSOR_FORMAT_SUPPORT.INPUT) == 0 {
		nv12_target_destroy(t)
		return false, "the video processor cannot input BGRA8"
	}
	hr = d3d_video_device->CreateVideoProcessor(t.enumerator, 0, &t.processor)
	if !succeeded(hr) {
		nv12_target_destroy(t)
		return false, fmt.aprintf("CreateVideoProcessor 0x%08x", u32(hr))
	}

	color := d3d11.VIDEO_PROCESSOR_COLOR_SPACE{.YCbCr_Matrix, .Nominal_Range}
	if !context_lock(current_context_class()) {
		nv12_target_destroy(t)
		return false, "the GPU device was lost"
	}
	d3d_video_context->VideoProcessorSetOutputColorSpace(t.processor, &color)
	d3d_video_context->VideoProcessorSetStreamFrameFormat(t.processor, 0, .PROGRESSIVE)
	context_unlock()

	desc := d3d11.TEXTURE2D_DESC {
		Width      = width,
		Height     = height,
		MipLevels  = 1,
		ArraySize  = 1,
		Format     = .NV12,
		SampleDesc = dxgi.SAMPLE_DESC{Count = 1},
		Usage      = .DEFAULT,
		BindFlags  = {.RENDER_TARGET, .SHADER_RESOURCE, .VIDEO_ENCODER},
	}
	for index in 0 ..< NV12_RING {
		hr = d3d_device->CreateTexture2D(&desc, nil, &t.textures[index])
		if !succeeded(hr) {
			nv12_target_destroy(t)
			return false, fmt.aprintf("CreateTexture2D NV12 0x%08x", u32(hr))
		}
		ov := d3d11.VIDEO_PROCESSOR_OUTPUT_VIEW_DESC{ViewDimension = .TEXTURE2D}
		ov.Texture2D = {MipSlice = 0}
		hr = d3d_video_device->CreateVideoProcessorOutputView(
			cast(^d3d11.IResource)t.textures[index],
			t.enumerator,
			&ov,
			&t.output_views[index],
		)
		if !succeeded(hr) {
			nv12_target_destroy(t)
			return false, fmt.aprintf("CreateVideoProcessorOutputView 0x%08x", u32(hr))
		}
	}

	t.width, t.height = width, height
	t.input_width, t.input_height = input_width, input_height
	t.fps_n, t.fps_d = fps_n, fps_d
	t.supported = true
	return true, ""
}

nv12_target_convert :: proc(
	t: ^Nv12_Target,
	source: ^d3d11.ITexture2D,
	crop: Maybe(d3d11.RECT),
) -> (
	texture: ^d3d11.ITexture2D,
	ok: bool,
) {
	if t == nil || !t.supported || source == nil || t.processor == nil {
		return nil, false
	}
	if t.input_view == nil || t.input_texture != source {
		if t.input_view != nil {
			_ = t.input_view->Release()
			t.input_view = nil
		}
		if t.input_texture != nil {
			_ = t.input_texture->Release()
			t.input_texture = nil
		}
		iv := d3d11.VIDEO_PROCESSOR_INPUT_VIEW_DESC{ViewDimension = .TEXTURE2D}
		iv.Texture2D = {MipSlice = 0, ArraySlice = 0}
		hr := d3d_video_device->CreateVideoProcessorInputView(
			cast(^d3d11.IResource)source,
			t.enumerator,
			&iv,
			&t.input_view,
		)
		if !succeeded(hr) {
			return nil, false
		}
		_ = source->AddRef()
		t.input_texture = source
	}
	stream := d3d11.VIDEO_PROCESSOR_STREAM {
		Enable            = dxgi.BOOL(1),
		OutputIndex       = 0,
		InputFrameOrField = 0,
		pInputSurface     = t.input_view,
	}
	target := t.textures[t.ring]
	view := t.output_views[t.ring]
	if !context_lock(current_context_class()) {
		return nil, false
	}
	if rect, has_rect := crop.?; has_rect {
		d3d_video_context->VideoProcessorSetStreamSourceRect(t.processor, 0, true, &rect)
	} else {
		d3d_video_context->VideoProcessorSetStreamSourceRect(t.processor, 0, false, nil)
	}
	hr := d3d_video_context->VideoProcessorBlt(t.processor, view, 0, 1, &stream)
	if succeeded(hr) {
		d3d_context->Flush()
	}
	context_unlock()
	if !succeeded(hr) {
		return nil, false
	}
	t.ring = (t.ring + 1) % NV12_RING
	return target, true
}

nv12_target_destroy :: proc(t: ^Nv12_Target) {
	if t.input_view != nil {
		_ = t.input_view->Release()
		t.input_view = nil
	}
	if t.input_texture != nil {
		_ = t.input_texture->Release()
		t.input_texture = nil
	}
	for index in 0 ..< NV12_RING {
		if t.output_views[index] != nil {
			_ = t.output_views[index]->Release()
			t.output_views[index] = nil
		}
		if t.textures[index] != nil {
			_ = t.textures[index]->Release()
			t.textures[index] = nil
		}
	}
	if t.processor != nil {
		_ = t.processor->Release()
		t.processor = nil
	}
	if t.enumerator != nil {
		_ = t.enumerator->Release()
		t.enumerator = nil
	}
	t^ = {}
}
