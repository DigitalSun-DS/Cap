package mf

import win32 "core:sys/windows"
import d3d11 "vendor:directx/d3d11"
import dxgi "vendor:directx/dxgi"

IDevice3_UUID := GUID{0xA05C8C37, 0xD2C6, 0x4732, {0xB3, 0xA0, 0x9C, 0xE0, 0xB0, 0xDC, 0x9A, 0xE6}}

TEX2D_SRV1 :: struct {
	MostDetailedMip: u32,
	MipLevels:       u32,
	PlaneSlice:      u32,
}

TEX2D_ARRAY_SRV1 :: struct {
	MostDetailedMip: u32,
	MipLevels:       u32,
	FirstArraySlice: u32,
	ArraySize:       u32,
	PlaneSlice:      u32,
}

SHADER_RESOURCE_VIEW_DESC1 :: struct {
	Format:        dxgi.FORMAT,
	ViewDimension: d3d11.SRV_DIMENSION,
	using _: struct #raw_union {
		Texture2D:      TEX2D_SRV1,
		Texture2DArray: TEX2D_ARRAY_SRV1,
	},
}

IDevice1 :: struct #raw_union {
	#subtype device: d3d11.IDevice,
	using vtbl: ^IDevice1_VTable,
}
IDevice1_VTable :: struct {
	using device_vtable:      d3d11.IDevice_VTable,
	GetImmediateContext1:     proc "system" (this: ^IDevice1, ctx: ^rawptr),
	CreateDeferredContext1:   proc "system" (this: ^IDevice1, flags: u32, ctx: ^rawptr) -> HRESULT,
	CreateBlendState1:        proc "system" (this: ^IDevice1, desc: rawptr, state: ^rawptr) -> HRESULT,
	CreateRasterizerState1:   proc "system" (this: ^IDevice1, desc: rawptr, state: ^rawptr) -> HRESULT,
	CreateDeviceContextState: proc "system" (this: ^IDevice1, flags: u32, levels: [^]rawptr, count: u32, sdk: u32, emulated: ^GUID, chosen: ^u32, state: ^rawptr) -> HRESULT,
	OpenSharedResource1:      proc "system" (this: ^IDevice1, handle: win32.HANDLE, riid: ^GUID, resource: ^rawptr) -> HRESULT,
	OpenSharedResourceByName: proc "system" (this: ^IDevice1, name: win32.LPCWSTR, access: u32, riid: ^GUID, resource: ^rawptr) -> HRESULT,
}

IDevice2 :: struct #raw_union {
	#subtype device: d3d11.IDevice,
	using vtbl: ^IDevice2_VTable,
}
IDevice2_VTable :: struct {
	using device1_vtable:               IDevice1_VTable,
	GetImmediateContext2:               proc "system" (this: ^IDevice2, ctx: ^rawptr),
	CreateDeferredContext2:             proc "system" (this: ^IDevice2, flags: u32, ctx: ^rawptr) -> HRESULT,
	GetResourceTiling:                  proc "system" (this: ^IDevice2, resource: ^d3d11.IResource, tiles: ^u32, packed: rawptr, shape: rawptr, tiling_count: ^u32, first: u32, tilings: rawptr),
	CheckMultisampleQualityLevels1:     proc "system" (this: ^IDevice2, format: dxgi.FORMAT, samples: u32, flags: u32, levels: ^u32) -> HRESULT,
}

IDevice3 :: struct #raw_union {
	#subtype device: d3d11.IDevice,
	using vtbl: ^IDevice3_VTable,
}
IDevice3_VTable :: struct {
	using device2_vtable:        IDevice2_VTable,
	CreateTexture2D1:            proc "system" (this: ^IDevice3, desc: rawptr, initial: rawptr, texture: ^rawptr) -> HRESULT,
	CreateTexture3D1:            proc "system" (this: ^IDevice3, desc: rawptr, initial: rawptr, texture: ^rawptr) -> HRESULT,
	CreateRasterizerState2:      proc "system" (this: ^IDevice3, desc: rawptr, state: ^rawptr) -> HRESULT,
	CreateShaderResourceView1:   proc "system" (this: ^IDevice3, resource: ^d3d11.IResource, desc: ^SHADER_RESOURCE_VIEW_DESC1, view: ^^d3d11.IShaderResourceView) -> HRESULT,
	CreateUnorderedAccessView1:  proc "system" (this: ^IDevice3, resource: ^d3d11.IResource, desc: rawptr, view: ^rawptr) -> HRESULT,
	CreateRenderTargetView1:     proc "system" (this: ^IDevice3, resource: ^d3d11.IResource, desc: rawptr, view: ^rawptr) -> HRESULT,
	CreateQuery1:                proc "system" (this: ^IDevice3, desc: rawptr, query: ^rawptr) -> HRESULT,
	GetImmediateContext3:        proc "system" (this: ^IDevice3, ctx: ^rawptr),
	CreateDeferredContext3:      proc "system" (this: ^IDevice3, flags: u32, ctx: ^rawptr) -> HRESULT,
	WriteToSubresource:          proc "system" (this: ^IDevice3, resource: ^d3d11.IResource, subresource: u32, box: rawptr, data: rawptr, row_pitch: u32, depth_pitch: u32),
	ReadFromSubresource:         proc "system" (this: ^IDevice3, data: rawptr, row_pitch: u32, depth_pitch: u32, resource: ^d3d11.IResource, subresource: u32, box: rawptr),
}

device3: ^IDevice3
device3_attempted: bool

video_device3 :: proc() -> ^IDevice3 {
	if device3_attempted {
		return device3
	}
	device3_attempted = true
	if d3d_device == nil {
		return nil
	}
	raw: rawptr
	if !succeeded(d3d_device->QueryInterface(&IDevice3_UUID, &raw)) {
		return nil
	}
	device3 = cast(^IDevice3)raw
	return device3
}

create_view1 :: proc(
	resource: ^d3d11.IResource,
	desc: ^SHADER_RESOURCE_VIEW_DESC1,
) -> (
	view: ^d3d11.IShaderResourceView,
	hr: HRESULT,
) {
	dev := video_device3()
	if dev == nil {
		return nil, HRESULT(0x8000_4002)
	}
	hr = dev->CreateShaderResourceView1(resource, desc, &view)
	return
}
