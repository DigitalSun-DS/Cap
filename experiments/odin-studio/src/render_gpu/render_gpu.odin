package render_gpu

import "core:fmt"
import "core:strings"
import "core:sync"

import d3d11 "vendor:directx/d3d11"
import d3dcompiler "vendor:directx/d3d_compiler"

import "../effect"
import "../mf"
import "../render"

KEY_BASE :: u64(1) << 44

Source :: struct {
	texture: rawptr,
	width:   int,
	height:  int,
	valid:   bool,
	owned:   bool,
	opaque:  bool,
}

Layer_Sources :: struct {
	primary: Source,
	from:    Source,
}

Target :: struct {
	texture: rawptr,
	key:     u64,
	width:   int,
	height:  int,
	slot:    int,
}

Stats :: struct {
	draws:           int,
	fills:           int,
	crops:           int,
	mixes:           int,
	effects:         int,
	pool_acquires:   int,
	pool_reuses:     int,
	shader_compiles: int,
	state_swaps:     int,
}

Blend_State :: enum {
	None,
	Replace,
	Alpha,
}

Effect_Shader :: struct {
	id: effect.Id,
	ps: ^d3d11.IPixelShader,
}

Shader_Status :: enum {
	Ready,
	No_Source,
	Missing,
}

Pool_Slot :: struct {
	texture: ^d3d11.ITexture2D,
	rtv:     ^d3d11.IRenderTargetView,
	srv:     ^d3d11.IShaderResourceView,
	width:   int,
	height:  int,
	free:    bool,
}

Source_View :: struct {
	texture: rawptr,
	srv:     ^d3d11.IShaderResourceView,
}

Device :: struct {
	device:   ^d3d11.IDevice,
	ctx:      ^d3d11.IDeviceContext,
	deferred: ^d3d11.IDeviceContext,
	info:       mf.Adapter_Info,
	stats:      Stats,
	key_seq:    u64,
	mutex:      sync.Mutex,
	ref_mutex:  sync.Mutex,
	refs:       int,
	closed:     bool,

	vs:            ^d3d11.IVertexShader,
	ps:            ^d3d11.IPixelShader,
	mix_ps:        ^d3d11.IPixelShader,
	cb:            ^d3d11.IBuffer,
	sampler:       ^d3d11.ISamplerState,
	raster:        ^d3d11.IRasterizerState,
	blend_replace: ^d3d11.IBlendState,
	blend_alpha:   ^d3d11.IBlendState,
	bound_blend:   Blend_State,
	bound_ps:      ^d3d11.IPixelShader,
	effect_shaders: [dynamic]Effect_Shader,

	pool:         [dynamic]Pool_Slot,
	source_views: [dynamic]Source_View,
	sources:      [dynamic]^d3d11.ITexture2D,
}

Frame_Constants :: struct {
	dst:    [4]f32,
	src:    [4]f32,
	params: [4]f32,
	flags:  [4]f32,
}

VERTEX_SHADER :: `cbuffer Frame : register(b0)
{
	float4 dst;
	float4 src;
	float4 params;
	float4 flags;
};

struct VSOut
{
	float4 pos : SV_POSITION;
	float2 uv : TEXCOORD0;
};

VSOut VSMain(uint id : SV_VertexID)
{
	float2 corner = float2((id == 1 || id == 3) ? 1.0 : 0.0, (id >= 2) ? 1.0 : 0.0);
	VSOut o;
	float2 placed = float2(dst.x + corner.x * dst.z, dst.y + corner.y * dst.w);
	o.pos = float4(placed.x * 2.0 - 1.0, 1.0 - placed.y * 2.0, 0.0, 1.0);
	o.uv = src.xy + corner * src.zw;
	return o;
}
`

PIXEL_SHADER :: `Texture2D tex0 : register(t0);
SamplerState samp0 : register(s0);

cbuffer Frame : register(b0)
{
	float4 dst;
	float4 src;
	float4 params;
	float4 flags;
};

struct VSOut
{
	float4 pos : SV_POSITION;
	float2 uv : TEXCOORD0;
};

float4 PSMain(VSOut input) : SV_TARGET
{
	float4 color = tex0.Sample(samp0, input.uv);
	float alpha = params.x;
	if (flags.x < 0.5) alpha *= color.a;
	return float4(color.rgb, alpha);
}
`

GRADE_PIXEL_SHADER :: `Texture2D tex0 : register(t0);
SamplerState samp0 : register(s0);

cbuffer Frame : register(b0)
{
	float4 dst;
	float4 src;
	float4 params;
	float4 flags;
};

struct VSOut
{
	float4 pos : SV_POSITION;
	float2 uv : TEXCOORD0;
};

float4 GradeMain(VSOut input) : SV_TARGET
{
	float4 color = tex0.Sample(samp0, input.uv);
	float3 rgb = color.rgb * exp2(params.y);
	rgb = (rgb - 0.5) * params.z + 0.5;
	float luma = dot(rgb, float3(0.2126, 0.7152, 0.0722));
	rgb = lerp(luma.xxx, rgb, params.w);
	float alpha = params.x;
	if (flags.x < 0.5) alpha *= color.a;
	return float4(saturate(rgb), alpha);
}
`

MIX_PIXEL_SHADER :: `Texture2D tex0 : register(t0);
Texture2D tex1 : register(t1);
SamplerState samp0 : register(s0);
SamplerState samp1 : register(s1);

cbuffer Frame : register(b0)
{
	float4 dst;
	float4 src;
	float4 params;
	float4 flags;
};

struct VSOut
{
	float4 pos : SV_POSITION;
	float2 uv : TEXCOORD0;
};

float4 MixMain(VSOut input) : SV_TARGET
{
	float4 a = tex0.Sample(samp0, input.uv);
	float4 b = tex1.Sample(samp1, input.uv);
	return lerp(a, b, params.x);
}
`

succeeded :: #force_inline proc(hr: d3d11.HRESULT) -> bool {
	return i32(hr) >= 0
}

open :: proc(preference: render.Preference, adapter_index := -1) -> (device: ^Device, err: string) {
	adapters, list_err := mf.adapter_list()
	if list_err != "" {
		return nil, list_err
	}
	defer mf.adapter_list_destroy(&adapters)

	converted := make([]render.Adapter, len(adapters), context.temp_allocator)
	for candidate, i in adapters {
		converted[i] = {
			index     = candidate.index,
			vendor_id = candidate.vendor_id,
			vram_mb   = candidate.vram_mb,
			software  = candidate.software,
		}
	}

	live_index := -1
	if mf.d3d_ready() {
		luid, has_luid := mf.device_luid()
		if !has_luid {
			return nil, "the shared D3D11 device has no adapter"
		}
		for candidate in adapters {
			if candidate.luid == luid {
				live_index = candidate.index
				break
			}
		}
		if live_index < 0 {
			return nil, "the shared D3D11 device has no matching adapter"
		}
	}

	requested := adapter_index
	if requested < 0 && preference != .Auto {
		chosen, ok := render.choose_adapter(converted, preference)
		if !ok {
			return nil, "no adapter matches the requested class"
		}
		requested = chosen
	}
	if live_index >= 0 {
		if requested >= 0 && requested != live_index {
			return nil, "the shared D3D11 device is on a different adapter"
		}
		requested = live_index
	} else if requested < 0 {
		chosen, ok := render.choose_adapter(converted, .Auto)
		if !ok {
			return nil, "no hardware adapter is available"
		}
		requested = chosen
	}

	info: mf.Adapter_Info
	matched := false
	for candidate in adapters {
		if candidate.index == requested {
			info = candidate
			matched = true
			break
		}
	}
	if !matched {
		return nil, fmt.aprintf("adapter %d is unavailable", requested)
	}
	if info.software {
		return nil, "the selected adapter is a software device"
	}

	previous_override := mf.adapter_override_get()
	if live_index < 0 {
		mf.configure_adapter(requested)
	}
	ok, init_err := mf.thread_init()
	mf.configure_adapter(previous_override)
	if !ok {
		return nil, init_err
	}
	if !mf.d3d_ready() {
		mf.thread_shutdown()
		return nil, "the D3D11 device is unavailable"
	}
	if actual, has_actual := mf.device_luid(); !has_actual || actual != info.luid {
		mf.thread_shutdown()
		return nil, "the D3D11 device is on a different adapter"
	}

	result := new(Device)
	result.device = cast(^d3d11.IDevice)mf.device_handle()
	result.ctx = cast(^d3d11.IDeviceContext)mf.context_handle()
	result.refs = 1
	result.info = info
	result.info.name = strings.clone(info.name)
	result.bound_blend = .None

	if result.device == nil || result.ctx == nil {
		destroy_objects(result)
		free(result)
		mf.thread_shutdown()
		return nil, "the D3D11 device is unavailable"
	}
	if result.device->GetFeatureLevel() < ._11_0 {
		destroy_objects(result)
		free(result)
		mf.thread_shutdown()
		return nil, "D3D11 feature level 11_0 is required"
	}

	if pipeline_err := init_pipeline(result); pipeline_err != "" {
		destroy_objects(result)
		free(result)
		mf.thread_shutdown()
		return nil, pipeline_err
	}
	if !succeeded(result.device->CreateDeferredContext(0, &result.deferred)) {
		destroy_objects(result)
		free(result)
		mf.thread_shutdown()
		return nil, "CreateDeferredContext failed"
	}
	return result, ""
}

// close is terminal: a call that starts after it returns must not use the
// device, but calls already in flight finish before the objects are destroyed.
close :: proc(device: ^Device) {
	if device == nil {
		return
	}
	sync.lock(&device.ref_mutex)
	if device.closed {
		sync.unlock(&device.ref_mutex)
		return
	}
	device.closed = true
	sync.unlock(&device.ref_mutex)
	device_release_ref(device)
}

device_retain :: proc(device: ^Device) -> bool {
	if device == nil {
		return false
	}
	sync.lock(&device.ref_mutex)
	defer sync.unlock(&device.ref_mutex)
	if device.closed {
		return false
	}
	device.refs += 1
	return true
}

device_release_ref :: proc(device: ^Device) {
	if device == nil {
		return
	}
	sync.lock(&device.ref_mutex)
	device.refs -= 1
	last := device.refs == 0
	sync.unlock(&device.ref_mutex)
	if !last {
		return
	}
	destroy_objects(device)
	mf.thread_shutdown()
	free(device)
}

adapter_info :: proc(device: ^Device) -> mf.Adapter_Info {
	if !device_retain(device) {
		return {}
	}
	defer device_release_ref(device)
	return device.info
}

feature_level :: proc(device: ^Device) -> int {
	if !device_retain(device) {
		return 0
	}
	defer device_release_ref(device)
	if device.device == nil {
		return 0
	}
	return int(device.device->GetFeatureLevel())
}

stats :: proc(device: ^Device) -> Stats {
	if !device_retain(device) {
		return {}
	}
	defer device_release_ref(device)
	sync.lock(&device.mutex)
	result := device.stats
	sync.unlock(&device.mutex)
	return result
}

create_source :: proc(device: ^Device, width, height: int, rgba: []u8) -> (Source, bool) {
	if !device_retain(device) {
		return {}, false
	}
	defer device_release_ref(device)
	if width <= 0 || height <= 0 {
		return {}, false
	}
	if len(rgba) < width * height * 4 {
		return {}, false
	}
	desc := d3d11.TEXTURE2D_DESC {
		Width      = u32(width),
		Height     = u32(height),
		MipLevels  = 1,
		ArraySize  = 1,
		Format     = .R8G8B8A8_UNORM,
		SampleDesc = {Count = 1},
		Usage      = .DEFAULT,
		BindFlags  = {.SHADER_RESOURCE},
	}
	texture: ^d3d11.ITexture2D
	sync.lock(&device.mutex)
	defer sync.unlock(&device.mutex)
	if !succeeded(device.device->CreateTexture2D(&desc, nil, &texture)) {
		return {}, false
	}
	if !mf.context_lock(mf.current_context_class()) {
		_ = texture->Release()
		return {}, false
	}
	device.ctx->UpdateSubresource(
		cast(^d3d11.IResource)texture,
		0,
		nil,
		raw_data(rgba),
		u32(width * 4),
		0,
	)
	mf.context_unlock()
	append(&device.sources, texture)
	return Source {
		texture = rawptr(texture),
		width   = width,
		height  = height,
		valid   = true,
		owned   = true,
		opaque  = false,
	}, true
}

adopt_texture :: proc(device: ^Device, texture: rawptr, width, height: int) -> (Source, bool) {
	if !device_retain(device) {
		return {}, false
	}
	defer device_release_ref(device)
	if texture == nil || width <= 0 || height <= 0 || device.device == nil {
		return {}, false
	}
	sync.lock(&device.mutex)
	defer sync.unlock(&device.mutex)
	if _, ok := source_view(device, texture); !ok {
		return {}, false
	}
	// The decoder's alpha is undefined (B8G8R8X8 content), so a draw takes its
	// opacity from the pass instead of the sampled alpha.
	return Source {
		texture = texture,
		width   = width,
		height  = height,
		valid   = true,
		owned   = false,
		opaque  = true,
	}, true
}

// A retained copy of one presented frame, outside the per-frame pool so a
// transition can read the outgoing frame while the pool is recycled.
Capture :: struct {
	texture: ^d3d11.ITexture2D,
	width:   int,
	height:  int,
	valid:   bool,
}

// Copies `source` once into a texture this device owns. The source is borrowed
// and the copy is serialized with the decoder on the shared immediate context.
capture_create :: proc(device: ^Device, source: rawptr, width, height: int) -> (Capture, bool) {
	if !device_retain(device) {
		return {}, false
	}
	defer device_release_ref(device)
	if source == nil || width <= 0 || height <= 0 || device.device == nil {
		return {}, false
	}
	texture := cast(^d3d11.ITexture2D)source
	desc: d3d11.TEXTURE2D_DESC
	texture->GetDesc(&desc)
	if int(desc.Width) != width || int(desc.Height) != height {
		return {}, false
	}
	copied := desc
	copied.MipLevels = 1
	copied.ArraySize = 1
	copied.Usage = .DEFAULT
	copied.BindFlags = {.SHADER_RESOURCE}
	copied.CPUAccessFlags = {}
	copied.MiscFlags = {}
	sync.lock(&device.mutex)
	defer sync.unlock(&device.mutex)
	captured: ^d3d11.ITexture2D
	if !succeeded(device.device->CreateTexture2D(&copied, nil, &captured)) {
		return {}, false
	}
	if !mf.context_lock(mf.current_context_class()) {
		_ = captured->Release()
		return {}, false
	}
	device.ctx->CopyResource(cast(^d3d11.IResource)captured, cast(^d3d11.IResource)texture)
	mf.context_unlock()
	return Capture{texture = captured, width = width, height = height, valid = true}, true
}

// Returns a drawable view of the capture. The view is cached like any other
// source, so repeated transition frames do no GPU work.
capture_source :: proc(device: ^Device, capture: Capture) -> Source {
	if !capture.valid {
		return {}
	}
	if !device_retain(device) {
		return {}
	}
	defer device_release_ref(device)
	sync.lock(&device.mutex)
	defer sync.unlock(&device.mutex)
	if _, ok := source_view(device, rawptr(capture.texture)); !ok {
		return {}
	}
	return {
		texture = rawptr(capture.texture),
		width = capture.width,
		height = capture.height,
		valid = true,
		owned = false,
		opaque = true,
	}
}

capture_destroy :: proc(device: ^Device, capture: ^Capture) {
	if capture == nil {
		return
	}
	if capture.texture != nil {
		if device != nil && device_retain(device) {
			sync.lock(&device.mutex)
			invalidate_source_locked(device, rawptr(capture.texture))
			_ = capture.texture->Release()
			sync.unlock(&device.mutex)
			device_release_ref(device)
		} else {
			_ = capture.texture->Release()
		}
	}
	capture^ = {}
}

forget_texture :: proc(device: ^Device, texture: rawptr) {
	if !device_retain(device) {
		return
	}
	defer device_release_ref(device)
	if texture == nil {
		return
	}
	sync.lock(&device.mutex)
	defer sync.unlock(&device.mutex)
	invalidate_source_locked(device, texture)
}

destroy_source :: proc(device: ^Device, source: Source) {
	if !device_retain(device) {
		return
	}
	defer device_release_ref(device)
	sync.lock(&device.mutex)
	defer sync.unlock(&device.mutex)
	invalidate_source_locked(device, source.texture)
	if !source.owned {
		return
	}
	for texture, index in device.sources {
		if rawptr(texture) == source.texture {
			_ = texture->Release()
			unordered_remove(&device.sources, index)
			return
		}
	}
}

invalidate_source_locked :: proc(device: ^Device, texture: rawptr) {
	for view, index in device.source_views {
		if view.texture != texture {
			continue
		}
		_ = view.srv->Release()
		unordered_remove(&device.source_views, index)
		return
	}
}

render_frame :: proc(device: ^Device, graph: render.Graph, sources: []Layer_Sources) -> (target: Target, ok: bool) {
	if !device_retain(device) {
		return {}, false
	}
	defer device_release_ref(device)
	if _, valid := render.validate(graph); !valid {
		return {}, false
	}

	sync.lock(&device.mutex)
	defer sync.unlock(&device.mutex)

	acquired: [render.MAX_TARGETS]Target
	acquired_count := 0
	for index in 0 ..< graph.targets {
		built, built_ok := device_acquire(device, graph.target_width[index], graph.target_height[index])
		if !built_ok {
			for released in 0 ..< acquired_count {
				device_release_locked(device, acquired[released])
			}
			return {}, false
		}
		acquired[index] = built
		acquired_count += 1
	}

	// A deferred context keeps the shared immediate context's BUI/mf state
	// untouched; ExecuteCommandList restores it after the frame.
	ctx := device.deferred
	ctx->RSSetState(device.raster)
	ctx->IASetInputLayout(nil)
	ctx->IASetPrimitiveTopology(.TRIANGLESTRIP)
	ctx->VSSetShader(device.vs, nil, 0)
	ctx->PSSetShader(device.ps, nil, 0)
	device.bound_ps = device.ps
	ctx->PSSetSamplers(0, 1, &device.sampler)
	ctx->VSSetConstantBuffers(0, 1, &device.cb)
	ctx->PSSetConstantBuffers(0, 1, &device.cb)
	device.bound_blend = .None

	failed := false
	bound_target := -1
	for index in 0 ..< graph.count {
		pass := graph.passes[index]
		if pass.target < 0 || pass.target >= acquired_count {
			failed = true
			break
		}
		if pass.target != bound_target {
			viewport := d3d11.VIEWPORT {
				TopLeftX = 0,
				TopLeftY = 0,
				Width    = f32(acquired[pass.target].width),
				Height   = f32(acquired[pass.target].height),
				MinDepth = 0,
				MaxDepth = 1,
			}
			ctx->RSSetViewports(1, &viewport)
			bound_target = pass.target
		}
		rtv := device.pool[acquired[pass.target].slot].rtv
		switch pass.kind {
		case .Fill:
			ctx->OMSetRenderTargets(1, &rtv, nil)
			set_blend(device, ctx, .Replace)
			color := pass.color
			ctx->ClearRenderTargetView(rtv, &color)
			device.stats.fills += 1
		case .Draw:
			if pass.layer < 0 || pass.layer >= len(sources) {
				failed = true
				break
			}
			source := sources[pass.layer].primary
			if pass.from_source {
				source = sources[pass.layer].from
			}
			if source.texture == nil || !source.valid || source.width <= 0 || source.height <= 0 {
				failed = true
				break
			}
			srv, srv_ok := source_view(device, source.texture)
			if !srv_ok {
				failed = true
				break
			}
			ps := effect_shader(device, pass.effect.id)
			if ps == nil {
				failed = true
				break
			}
			ctx->OMSetRenderTargets(1, &rtv, nil)
			ctx->PSSetShaderResources(0, 1, &srv)
			set_blend(device, ctx, pass.blend)
			set_pixel_shader(device, ctx, ps)
			update_constants(device, ctx, pass, source.opaque)
			ctx->Draw(4, 0)
			device.stats.draws += 1
			if pass.effect.id != .None {
				device.stats.effects += 1
			}
		case .Crop:
			if pass.input < 0 || pass.input >= acquired_count {
				failed = true
				break
			}
			srv := device.pool[acquired[pass.input].slot].srv
			ctx->OMSetRenderTargets(1, &rtv, nil)
			ctx->PSSetShaderResources(0, 1, &srv)
			set_blend(device, ctx, .Replace)
			set_pixel_shader(device, ctx, device.ps)
			update_constants(device, ctx, pass)
			ctx->Draw(4, 0)
			device.stats.crops += 1
		case .Mix:
			if pass.input < 0 || pass.input >= acquired_count ||
			   pass.input2 < 0 || pass.input2 >= acquired_count {
				failed = true
				break
			}
			srvs := [2]^d3d11.IShaderResourceView {
				device.pool[acquired[pass.input].slot].srv,
				device.pool[acquired[pass.input2].slot].srv,
			}
			samplers := [2]^d3d11.ISamplerState{device.sampler, device.sampler}
			ctx->OMSetRenderTargets(1, &rtv, nil)
			ctx->PSSetShaderResources(0, 2, &srvs[0])
			ctx->PSSetSamplers(0, 2, &samplers[0])
			set_blend(device, ctx, .Alpha)
			set_pixel_shader(device, ctx, device.mix_ps)
			update_constants(device, ctx, pass)
			ctx->Draw(4, 0)
			device.stats.mixes += 1
			empty_srv: ^d3d11.IShaderResourceView
			empty_sampler: ^d3d11.ISamplerState
			ctx->PSSetShaderResources(1, 1, &empty_srv)
			ctx->PSSetSamplers(1, 1, &empty_sampler)
		}
	}

	if failed {
		// The deferred context has recorded commands that must not execute with
		// the next frame's list; finish and discard them before releasing targets.
		discarded: ^d3d11.ICommandList
		if succeeded(ctx->FinishCommandList(false, &discarded)) {
			_ = discarded->Release()
		}
		for index in 0 ..< acquired_count {
			device_release_locked(device, acquired[index])
		}
		return {}, false
	}

	list: ^d3d11.ICommandList
	if !succeeded(ctx->FinishCommandList(false, &list)) {
		if list != nil {
			_ = list->Release()
		}
		for index in 0 ..< acquired_count {
			device_release_locked(device, acquired[index])
		}
		return {}, false
	}
	if !mf.context_lock(mf.current_context_class()) {
		_ = list->Release()
		for index in 0 ..< acquired_count {
			device_release_locked(device, acquired[index])
		}
		return {}, false
	}
	device.ctx->ExecuteCommandList(list, true)
	mf.context_unlock()
	_ = list->Release()

	output := acquired[graph.output]
	device.key_seq += 1
	output.key = KEY_BASE + device.key_seq
	for index in 0 ..< acquired_count {
		if index == graph.output {
			continue
		}
		device_release_locked(device, acquired[index])
	}
	return output, true
}

read_rgba :: proc(device: ^Device, target: Target) -> (pixels: []u8, ok: bool) {
	if !device_retain(device) {
		return nil, false
	}
	defer device_release_ref(device)
	if target.texture == nil || target.width <= 0 || target.height <= 0 {
		return nil, false
	}
	texture := cast(^d3d11.ITexture2D)target.texture
	staging_desc := d3d11.TEXTURE2D_DESC {
		Width          = u32(target.width),
		Height         = u32(target.height),
		MipLevels      = 1,
		ArraySize      = 1,
		Format         = .B8G8R8A8_UNORM,
		SampleDesc     = {Count = 1},
		Usage          = .STAGING,
		CPUAccessFlags = {.READ},
	}

	sync.lock(&device.mutex)
	defer sync.unlock(&device.mutex)

	staging: ^d3d11.ITexture2D
	if !succeeded(device.device->CreateTexture2D(&staging_desc, nil, &staging)) {
		return nil, false
	}
	defer _ = staging->Release()

	ctx := device.ctx
	if !mf.context_lock(mf.current_context_class()) {
		return nil, false
	}
	ctx->CopyResource(cast(^d3d11.IResource)staging, cast(^d3d11.IResource)texture)
	mapped: d3d11.MAPPED_SUBRESOURCE
	mapped_ok := succeeded(ctx->Map(cast(^d3d11.IResource)staging, 0, .READ, {}, &mapped))
	mf.context_unlock()
	if !mapped_ok {
		return nil, false
	}
	// The staging texture is private, so the swizzle runs without the shared
	// immediate context; only Unmap goes back under it.
	defer {
		if mf.context_lock(mf.current_context_class()) {
			ctx->Unmap(cast(^d3d11.IResource)staging, 0)
			mf.context_unlock()
		}
	}

	pixels = make([]u8, target.width * target.height * 4)
	row_bytes := target.width * 4
	src := cast([^]u8)mapped.pData
	pitch := int(mapped.RowPitch)
	for y in 0 ..< target.height {
		row := src[y * pitch:]
		dst := pixels[y * row_bytes:]
		for x in 0 ..< target.width {
			i := x * 4
			dst[i + 0] = row[i + 2]
			dst[i + 1] = row[i + 1]
			dst[i + 2] = row[i + 0]
			dst[i + 3] = row[i + 3]
		}
	}
	return pixels, true
}

release :: proc(device: ^Device, target: Target) {
	if !device_retain(device) {
		return
	}
	defer device_release_ref(device)
	sync.lock(&device.mutex)
	device_release_locked(device, target)
	sync.unlock(&device.mutex)
}

device_acquire :: proc(device: ^Device, width, height: int) -> (Target, bool) {
	for slot, index in device.pool {
		if !slot.free || slot.width != width || slot.height != height {
			continue
		}
		device.pool[index].free = false
		device.stats.pool_reuses += 1
		return Target{texture = rawptr(slot.texture), width = width, height = height, slot = index}, true
	}

	index := -1
	for slot, i in device.pool {
		if slot.texture == nil {
			index = i
			break
		}
	}
	if index < 0 {
		append(&device.pool, Pool_Slot{})
		index = len(device.pool) - 1
	}

	texture, created := mf.create_output_texture(u32(width), u32(height))
	if !created {
		return {}, false
	}
	rtv: ^d3d11.IRenderTargetView
	if !succeeded(device.device->CreateRenderTargetView(cast(^d3d11.IResource)texture, nil, &rtv)) {
		_ = texture->Release()
		return {}, false
	}
	srv: ^d3d11.IShaderResourceView
	if !succeeded(device.device->CreateShaderResourceView(cast(^d3d11.IResource)texture, nil, &srv)) {
		_ = rtv->Release()
		_ = texture->Release()
		return {}, false
	}
	device.pool[index] = Pool_Slot {
		texture = texture,
		rtv     = rtv,
		srv     = srv,
		width   = width,
		height  = height,
	}
	device.stats.pool_acquires += 1
	return Target{texture = rawptr(texture), width = width, height = height, slot = index}, true
}

device_release_locked :: proc(device: ^Device, target: Target) {
	if target.slot < 0 || target.slot >= len(device.pool) {
		return
	}
	slot := &device.pool[target.slot]
	if slot.texture == nil || slot.free {
		return
	}
	state: render.Pool_State
	for other in device.pool {
		if other.texture != nil && other.free {
			state.free_count += 1
			state.free_bytes += render.pool_bytes(other.width, other.height)
		}
	}
	if render.pool_keep(state, render.pool_bytes(slot.width, slot.height)) {
		slot.free = true
		return
	}
	destroy_slot(slot)
}

destroy_slot :: proc(slot: ^Pool_Slot) {
	if slot.srv != nil {
		_ = slot.srv->Release()
	}
	if slot.rtv != nil {
		_ = slot.rtv->Release()
	}
	if slot.texture != nil {
		_ = slot.texture->Release()
	}
	slot^ = {}
}

// The cache is keyed by the raw resource pointer, which an allocator can reuse;
// an owner of a texture must drop the cached view via forget_texture (or
// destroy_source for an owned source) before destroying it.
source_view :: proc(device: ^Device, texture: rawptr) -> (^d3d11.IShaderResourceView, bool) {
	for view in device.source_views {
		if view.texture == texture {
			return view.srv, true
		}
	}
	resource := cast(^d3d11.ITexture2D)texture
	srv: ^d3d11.IShaderResourceView
	if !succeeded(device.device->CreateShaderResourceView(cast(^d3d11.IResource)resource, nil, &srv)) {
		return nil, false
	}
	append(&device.source_views, Source_View{texture = texture, srv = srv})
	return srv, true
}

set_blend :: proc(device: ^Device, ctx: ^d3d11.IDeviceContext, blend: render.Blend) {
	wanted: Blend_State = blend == .Replace ? .Replace : .Alpha
	if device.bound_blend == wanted {
		return
	}
	device.bound_blend = wanted
	state := wanted == .Replace ? device.blend_replace : device.blend_alpha
	factor := [4]f32{0, 0, 0, 0}
	ctx->OMSetBlendState(state, &factor, 0xFFFFFFFF)
	device.stats.state_swaps += 1
}

set_pixel_shader :: proc(device: ^Device, ctx: ^d3d11.IDeviceContext, ps: ^d3d11.IPixelShader) {
	if device.bound_ps == ps {
		return
	}
	device.bound_ps = ps
	ctx->PSSetShader(ps, nil, 0)
}

effect_shader :: proc(device: ^Device, id: effect.Id) -> ^d3d11.IPixelShader {
	if id == .None {
		return device.ps
	}
	_, _, status := effect_shader_source(id)
	if status != .Ready {
		return nil
	}
	for shader in device.effect_shaders {
		if shader.id == id {
			return shader.ps
		}
	}
	return nil
}

effect_shader_source :: proc(id: effect.Id) -> (source: string, entry: cstring, status: Shader_Status) {
	switch id {
	case .Grade:
		return GRADE_PIXEL_SHADER, "GradeMain", .Ready
	case .Crossfade, .Camera:
		return "", nil, .No_Source
	case .None:
		return "", nil, .No_Source
	}
	return "", nil, .Missing
}

effect_constants :: proc(ref: effect.Ref) -> [4]f32 {
	switch ref.id {
	case .Grade:
		grade := effect.grade_from_params(ref.params)
		return {grade.exposure, grade.contrast, grade.saturation, 0}
	case .Crossfade, .Camera:
		return {}
	case .None:
	}
	return {}
}

update_constants :: proc(
	device: ^Device,
	ctx: ^d3d11.IDeviceContext,
	pass: render.Pass,
	force_opaque := false,
) {
	params := [4]f32{pass.opacity, 0, 0, 0}
	if pass.kind == .Mix {
		params.x = pass.mix
	}
	effect_params := effect_constants(pass.effect)
	params.y = effect_params.x
	params.z = effect_params.y
	params.w = effect_params.z
	constants := Frame_Constants {
		dst    = {pass.dst.x, pass.dst.y, pass.dst.w, pass.dst.h},
		src    = {pass.src.x, pass.src.y, pass.src.w, pass.src.h},
		params = params,
		flags  = {force_opaque ? 1 : 0, 0, 0, 0},
	}
	ctx->UpdateSubresource(
		cast(^d3d11.IResource)device.cb,
		0,
		nil,
		&constants,
		0,
		0,
	)
}

init_pipeline :: proc(device: ^Device) -> (err: string) {
	vs_blob, vs_err := compile_blob(VERTEX_SHADER, "VSMain", "vs_5_0")
	if vs_err != "" {
		return vs_err
	}
	defer _ = vs_blob->Release()
	vs_hr := device.device->CreateVertexShader(
		vs_blob->GetBufferPointer(),
		uint(vs_blob->GetBufferSize()),
		nil,
		&device.vs,
	)
	if !succeeded(vs_hr) {
		return fmt.aprintf("CreateVertexShader: 0x%08x", u32(vs_hr))
	}
	device.stats.shader_compiles += 1

	ps_blob, ps_err := compile_blob(PIXEL_SHADER, "PSMain", "ps_5_0")
	if ps_err != "" {
		return ps_err
	}
	defer _ = ps_blob->Release()
	ps_hr := device.device->CreatePixelShader(
		ps_blob->GetBufferPointer(),
		uint(ps_blob->GetBufferSize()),
		nil,
		&device.ps,
	)
	if !succeeded(ps_hr) {
		return fmt.aprintf("CreatePixelShader: 0x%08x", u32(ps_hr))
	}
	device.stats.shader_compiles += 1

	mix_blob, mix_err := compile_blob(MIX_PIXEL_SHADER, "MixMain", "ps_5_0")
	if mix_err != "" {
		return mix_err
	}
	defer _ = mix_blob->Release()
	mix_hr := device.device->CreatePixelShader(
		mix_blob->GetBufferPointer(),
		uint(mix_blob->GetBufferSize()),
		nil,
		&device.mix_ps,
	)
	if !succeeded(mix_hr) {
		return fmt.aprintf("CreatePixelShader(mix): 0x%08x", u32(mix_hr))
	}
	device.stats.shader_compiles += 1

	for cap in effect.CAPABILITIES {
		source, entry, status := effect_shader_source(cap.id)
		switch status {
		case .Ready:
		case .No_Source:
			continue
		case .Missing:
			return fmt.aprintf("no shader for effect %q", effect.name(cap.id))
		}
		blob, shader_err := compile_blob(source, entry, "ps_5_0")
		if shader_err != "" {
			return shader_err
		}
		shader: ^d3d11.IPixelShader
		shader_hr := device.device->CreatePixelShader(
			blob->GetBufferPointer(),
			uint(blob->GetBufferSize()),
			nil,
			&shader,
		)
		_ = blob->Release()
		if !succeeded(shader_hr) {
			return fmt.aprintf("CreatePixelShader(%s): 0x%08x", effect.name(cap.id), u32(shader_hr))
		}
		device.stats.shader_compiles += 1
		append(&device.effect_shaders, Effect_Shader{id = cap.id, ps = shader})
	}

	cb_desc := d3d11.BUFFER_DESC {
		ByteWidth = u32(size_of(Frame_Constants)),
		Usage     = .DEFAULT,
		BindFlags = {.CONSTANT_BUFFER},
	}
	if !succeeded(device.device->CreateBuffer(&cb_desc, nil, &device.cb)) {
		return "CreateBuffer failed"
	}

	sampler_desc := d3d11.SAMPLER_DESC {
		Filter         = .MIN_MAG_MIP_LINEAR,
		AddressU       = .CLAMP,
		AddressV       = .CLAMP,
		AddressW       = .CLAMP,
		ComparisonFunc = .ALWAYS,
		MaxLOD         = 3.402823466e38,
	}
	if !succeeded(device.device->CreateSamplerState(&sampler_desc, &device.sampler)) {
		return "CreateSamplerState failed"
	}

	raster_desc := d3d11.RASTERIZER_DESC {
		FillMode        = .SOLID,
		CullMode        = .NONE,
		DepthClipEnable = d3d11.BOOL(true),
	}
	if !succeeded(device.device->CreateRasterizerState(&raster_desc, &device.raster)) {
		return "CreateRasterizerState failed"
	}

	replace := d3d11.BLEND_DESC {}
	replace.RenderTarget[0].RenderTargetWriteMask = 0xF
	if !succeeded(device.device->CreateBlendState(&replace, &device.blend_replace)) {
		return "CreateBlendState failed"
	}

	alpha := d3d11.BLEND_DESC {}
	alpha.RenderTarget[0] = {
		BlendEnable           = d3d11.BOOL(true),
		SrcBlend              = .SRC_ALPHA,
		DestBlend             = .INV_SRC_ALPHA,
		BlendOp               = .ADD,
		SrcBlendAlpha         = .ONE,
		DestBlendAlpha        = .INV_SRC_ALPHA,
		BlendOpAlpha          = .ADD,
		RenderTargetWriteMask = 0xF,
	}
	if !succeeded(device.device->CreateBlendState(&alpha, &device.blend_alpha)) {
		return "CreateBlendState failed"
	}
	return ""
}

compile_blob :: proc(source: string, entry, target: cstring) -> (code: ^d3dcompiler.ID3DBlob, err: string) {
	errors: ^d3dcompiler.ID3DBlob
	hr := d3dcompiler.Compile(
		rawptr(raw_data(source)),
		uint(len(source)),
		nil,
		nil,
		nil,
		entry,
		target,
		0,
		0,
		&code,
		&errors,
	)
	if !succeeded(hr) {
		message := "shader compile failed"
		if errors != nil {
			pointer := errors->GetBufferPointer()
			size := int(errors->GetBufferSize())
			if pointer != nil && size > 0 {
				message = strings.clone(string((cast([^]u8)pointer)[:size]))
			}
			_ = errors->Release()
		}
		if code != nil {
			_ = code->Release()
		}
		return nil, message
	}
	if errors != nil {
		_ = errors->Release()
	}
	return code, ""
}

destroy_objects :: proc(device: ^Device) {
	if device.deferred != nil {
		_ = device.deferred->Release()
		device.deferred = nil
	}
	for index in 0 ..< len(device.pool) {
		destroy_slot(&device.pool[index])
	}
	delete(device.pool)

	for view in device.source_views {
		if view.srv != nil {
			_ = view.srv->Release()
		}
	}
	delete(device.source_views)

	for texture in device.sources {
		if texture != nil {
			_ = texture->Release()
		}
	}
	delete(device.sources)

	if device.blend_alpha != nil {
		_ = device.blend_alpha->Release()
	}
	if device.blend_replace != nil {
		_ = device.blend_replace->Release()
	}
	if device.raster != nil {
		_ = device.raster->Release()
	}
	if device.sampler != nil {
		_ = device.sampler->Release()
	}
	if device.cb != nil {
		_ = device.cb->Release()
	}
	for shader in device.effect_shaders {
		if shader.ps != nil {
			_ = shader.ps->Release()
		}
	}
	delete(device.effect_shaders)
	if device.mix_ps != nil {
		_ = device.mix_ps->Release()
	}
	if device.ps != nil {
		_ = device.ps->Release()
	}
	if device.vs != nil {
		_ = device.vs->Release()
	}
	if device.info.name != "" {
		delete(device.info.name)
	}
}
