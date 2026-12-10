package mf

import "core:fmt"
import "core:strings"

import win32 "core:sys/windows"
import d3d11 "vendor:directx/d3d11"
import dxgi "vendor:directx/dxgi"

foreign import mfplat "system:mfplat.lib"

// ---------------------------------------------------------------------------
// Encoder MFT capability probe
// ---------------------------------------------------------------------------

IMFActivate :: struct #raw_union {
	#subtype IMFAttributes: IMFAttributes,
	using vtbl: ^IMFActivate_VTable,
}
IMFActivate_VTable :: struct {
	using IMFAttributes_VTable: IMFAttributes_VTable,

	ActivateObject: proc "system" (this: ^IMFActivate, riid: ^GUID, out: ^rawptr) -> HRESULT,
	ShutdownObject: proc "system" (this: ^IMFActivate) -> HRESULT,
	DetachObject:   proc "system" (this: ^IMFActivate) -> HRESULT,
}

MFT_REGISTER_TYPE_INFO :: struct {
	guidMajorType: GUID,
	guidSubtype:   GUID,
}

@(default_calling_convention = "system")
foreign mfplat {
	MFTEnum2 :: proc(category: ^GUID, flags: u32, input: ^MFT_REGISTER_TYPE_INFO, output: ^MFT_REGISTER_TYPE_INFO, attributes: ^IMFAttributes, activates: ^^^IMFActivate, count: ^u32) -> HRESULT ---
	MFCreateSample :: proc(sample: ^^IMFSample) -> HRESULT ---
	MFCreateMemoryBuffer :: proc(max_length: u32, buffer: ^^IMFMediaBuffer) -> HRESULT ---
	MFCreateDXGISurfaceBuffer :: proc(riid: ^GUID, surface: ^win32.IUnknown, subresource: u32, bottom_up: win32.BOOL, buffer: ^^IMFMediaBuffer) -> HRESULT ---
}

MFT_CATEGORY_VIDEO_ENCODER := GUID{0xF79EAC7D, 0xE545, 0x4387, {0xBD, 0xEE, 0xD6, 0x47, 0xD7, 0xBD, 0xE4, 0x2A}}
MFT_CATEGORY_VIDEO_DECODER := GUID{0xD6C02D4B, 0x6833, 0x45B4, {0x97, 0x1A, 0x05, 0xA4, 0xB0, 0x4B, 0xAB, 0x91}}

MFVideoFormat_H264 := GUID{0x34363248, 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71}}
MFVideoFormat_HEVC := GUID{0x43564548, 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71}}

MFT_ENUM_HARDWARE_URL_Attribute := GUID{0x2FB866AC, 0xB078, 0x4942, {0xAB, 0x6C, 0x00, 0x3D, 0x05, 0xCD, 0xA6, 0x74}}
MFT_ENUM_HARDWARE_VENDOR_ID_Attribute := GUID{0x3AECB0CC, 0x035B, 0x4BCC, {0x81, 0x85, 0x2B, 0x8D, 0x55, 0x1E, 0xF3, 0xAF}}
MFT_FRIENDLY_NAME_Attribute := GUID{0x314FFBAE, 0x5B41, 0x4C95, {0x9C, 0x19, 0x4E, 0x7D, 0x58, 0x6F, 0xAC, 0xE3}}
MFT_ENUM_ADAPTER_LUID := GUID{0x1D39518C, 0xE220, 0x4DA8, {0xA0, 0x7F, 0xBA, 0x17, 0x25, 0x52, 0xD6, 0xB1}}

MF_MT_AVG_BITRATE := GUID{0x20332624, 0xFB0D, 0x4D9E, {0xBD, 0x0D, 0xCB, 0xF6, 0x78, 0x6C, 0x10, 0x2E}}
MF_MT_MPEG2_PROFILE := GUID{0xAD76A80B, 0x2D5C, 0x4E0B, {0xB3, 0x75, 0x64, 0xE5, 0x20, 0x13, 0x70, 0x36}}
MF_MT_MAX_KEYFRAME_SPACING := GUID{0xC16EB52B, 0x73A1, 0x476F, {0x8D, 0x62, 0x83, 0x9D, 0x6A, 0x02, 0x06, 0x52}}
CODECAPI_AVEncMPVGOPSize := GUID{0x95F31B26, 0x95A4, 0x41AA, {0x93, 0x03, 0x24, 0x6A, 0x7F, 0xC6, 0xEE, 0xF1}}

MFT_ENUM_FLAG_HARDWARE :: u32(0x0000_0004)
MFT_ENUM_FLAG_ALL :: u32(0x0000_003F)

H264_PROFILE_HIGH :: u32(100)
INTERLACE_PROGRESSIVE :: u32(2)

// ---------------------------------------------------------------------------
// Adapters
// ---------------------------------------------------------------------------

Adapter_Info :: struct {
	index:     int,
	luid:      dxgi.LUID,
	vendor_id: u32,
	name:      string,
	vram_mb:   u64,
	software:  bool,
}

adapter_list :: proc() -> (adapters: [dynamic]Adapter_Info, err: string) {
	raw_factory: rawptr
	if !succeeded(dxgi.CreateDXGIFactory1(dxgi.IFactory1_UUID, &raw_factory)) {
		return nil, "DXGI factory enumeration failed"
	}
	factory := cast(^dxgi.IFactory1)raw_factory
	defer _ = factory->Release()
	for index := 0; ; index += 1 {
		adapter: ^dxgi.IAdapter1
		if !succeeded(factory->EnumAdapters1(u32(index), &adapter)) || adapter == nil {
			break
		}
		desc: dxgi.ADAPTER_DESC1
		if succeeded(adapter->GetDesc1(&desc)) {
			name, name_err := win32.utf16_to_utf8(desc.Description[:], context.allocator)
			if name_err != nil {
				if name != "" {
					delete(name)
				}
				name = strings.clone("unknown", context.allocator)
			}
			append(&adapters, Adapter_Info{
				index = index,
				luid = desc.AdapterLuid,
				vendor_id = desc.VendorId,
				name = name,
				vram_mb = u64(desc.DedicatedVideoMemory) / (1024 * 1024),
				software = .SOFTWARE in desc.Flags,
			})
		}
		_ = adapter->Release()
	}
	if len(adapters) == 0 {
		return nil, "no DXGI adapter"
	}
	return adapters, ""
}

adapter_list_destroy :: proc(adapters: ^[dynamic]Adapter_Info) {
	for adapter in adapters {
		delete(adapter.name)
	}
	delete(adapters^)
	adapters^ = nil
}

device_luid :: proc() -> (luid: dxgi.LUID, ok: bool) {
	if d3d_device == nil {
		return {}, false
	}
	raw_dxgi: rawptr
	if !succeeded(d3d_device->QueryInterface(dxgi.IDevice_UUID, &raw_dxgi)) {
		return {}, false
	}
	dxgi_device := cast(^dxgi.IDevice)raw_dxgi
	defer _ = dxgi_device->Release()
	adapter: ^dxgi.IAdapter
	if !succeeded(dxgi_device->GetAdapter(&adapter)) || adapter == nil {
		return {}, false
	}
	defer _ = adapter->Release()
	raw_adapter1: rawptr
	if !succeeded(adapter->QueryInterface(dxgi.IAdapter1_UUID, &raw_adapter1)) {
		return {}, false
	}
	adapter1 := cast(^dxgi.IAdapter1)raw_adapter1
	defer _ = adapter1->Release()
	desc: dxgi.ADAPTER_DESC1
	if !succeeded(adapter1->GetDesc1(&desc)) {
		return {}, false
	}
	return desc.AdapterLuid, true
}

// Current local-memory usage of the adapter that owns the process device.
vram_used_mb :: proc() -> u64 {
	if d3d_device == nil {
		return 0
	}
	raw_dxgi: rawptr
	if !succeeded(d3d_device->QueryInterface(dxgi.IDevice_UUID, &raw_dxgi)) {
		return 0
	}
	dxgi_device := cast(^dxgi.IDevice)raw_dxgi
	defer _ = dxgi_device->Release()
	adapter: ^dxgi.IAdapter
	if !succeeded(dxgi_device->GetAdapter(&adapter)) || adapter == nil {
		return 0
	}
	defer _ = adapter->Release()
	raw_adapter3: rawptr
	if !succeeded(adapter->QueryInterface(dxgi.IAdapter3_UUID, &raw_adapter3)) {
		return 0
	}
	adapter3 := cast(^dxgi.IAdapter3)raw_adapter3
	defer _ = adapter3->Release()
	info: dxgi.QUERY_VIDEO_MEMORY_INFO
	if !succeeded(adapter3->QueryVideoMemoryInfo(0, .LOCAL, &info)) {
		return 0
	}
	return info.CurrentUsage / (1024 * 1024)
}

// ---------------------------------------------------------------------------
// Encoder enumeration
// ---------------------------------------------------------------------------

Encoder_Choice :: struct {
	activate:     ^IMFActivate,
	name:         string,
	hardware_url: string,
	vendor_id:    u32,
	hardware:     bool,
}

encoder_choice_destroy :: proc(choice: ^Encoder_Choice) {
	if choice.activate != nil {
		_ = choice.activate->Release()
		choice.activate = nil
	}
	delete(choice.name)
	delete(choice.hardware_url)
	choice.name = ""
	choice.hardware_url = ""
}

encoder_choices_destroy :: proc(choices: ^[dynamic]Encoder_Choice) {
	for index in 0 ..< len(choices) {
		encoder_choice_destroy(&choices[index])
	}
	delete(choices^)
	choices^ = nil
}

encoder_choices :: proc(
	category: GUID,
	flags: u32,
	input: MFT_REGISTER_TYPE_INFO,
	output: MFT_REGISTER_TYPE_INFO,
	luid: dxgi.LUID,
) -> (choices: [dynamic]Encoder_Choice, err: string) {
	attrs: ^IMFAttributes
	if succeeded(MFCreateAttributes(&attrs, 2)) {
		luid_copy := luid
		_ = attrs->SetBlob(&MFT_ENUM_ADAPTER_LUID, cast([^]u8)&luid_copy, u32(size_of(dxgi.LUID)))
	}
	defer if attrs != nil {
		_ = attrs->Release()
	}

	in_info := input
	out_info := output
	category_copy := category
	activates: ^^IMFActivate
	count: u32
	hr := MFTEnum2(&category_copy, flags, &in_info, &out_info, attrs, &activates, &count)
	if activates != nil {
		defer win32.CoTaskMemFree(rawptr(activates))
	}
	if !succeeded(hr) || count == 0 {
		return nil, fmt.aprintf("MFTEnum2 found no MFT for the requested type (0x%08x)", u32(hr))
	}
	list := cast([^]^IMFActivate)activates

	for index in 0 ..< count {
		activate := list[index]
		if activate == nil {
			continue
		}
		choice := Encoder_Choice{activate = activate, name = "unknown"}
		name_ptr: [^]u16
		name_length: u32
		if succeeded(activate->GetAllocatedString(&MFT_FRIENDLY_NAME_Attribute, &name_ptr, &name_length)) && name_ptr != nil {
			if name, name_err := win32.utf16_to_utf8(name_ptr[:name_length], context.allocator); name_err == nil {
				choice.name = name
			}
			win32.CoTaskMemFree(rawptr(name_ptr))
		}
		url_ptr: [^]u16
		url_length: u32
		if succeeded(activate->GetAllocatedString(&MFT_ENUM_HARDWARE_URL_Attribute, &url_ptr, &url_length)) && url_ptr != nil {
			if url, url_err := win32.utf16_to_utf8(url_ptr[:url_length], context.allocator); url_err == nil {
				choice.hardware_url = url
			}
			win32.CoTaskMemFree(rawptr(url_ptr))
		}
		choice.hardware = len(choice.hardware_url) > 0
		_ = activate->GetUINT32(&MFT_ENUM_HARDWARE_VENDOR_ID_Attribute, &choice.vendor_id)
		append(&choices, choice)
	}
	return choices, ""
}

count_hardware :: proc(choices: []Encoder_Choice) -> int {
	count := 0
	for choice in choices {
		if choice.hardware {
			count += 1
		}
	}
	return count
}

// ---------------------------------------------------------------------------
// Frames for the encoder
// ---------------------------------------------------------------------------

video_media_type :: proc(
	subtype: ^GUID,
	width, height, fps_n, fps_d, bitrate, profile: u32,
) -> ^IMFMediaType {
	media_type: ^IMFMediaType
	if !succeeded(MFCreateMediaType(&media_type)) {
		return nil
	}
	_ = media_type->SetGUID(&MF_MT_MAJOR_TYPE, &MFMediaType_Video)
	_ = media_type->SetGUID(&MF_MT_SUBTYPE, subtype)
	_ = media_type->SetUINT64(&MF_MT_FRAME_SIZE, u64(width) << 32 | u64(height))
	_ = media_type->SetUINT64(&MF_MT_FRAME_RATE, u64(fps_n) << 32 | u64(fps_d))
	_ = media_type->SetUINT64(&MF_MT_PIXEL_ASPECT_RATIO, u64(1) << 32 | u64(1))
	_ = media_type->SetUINT32(&MF_MT_INTERLACE_MODE, INTERLACE_PROGRESSIVE)
	if bitrate > 0 {
		_ = media_type->SetUINT32(&MF_MT_AVG_BITRATE, bitrate)
	}
	if profile > 0 {
		_ = media_type->SetUINT32(&MF_MT_MPEG2_PROFILE, profile)
	}
	return media_type
}

// Wraps a D3D11 texture as an encoder input sample. The frame stays on the
// GPU; the buffer only carries the surface handle.
dxgi_sample :: proc(texture: ^d3d11.ITexture2D, pts, duration: i64) -> (sample: ^IMFSample, ok: bool) {
	buffer: ^IMFMediaBuffer
	hr := MFCreateDXGISurfaceBuffer(&IID_ID3D11Texture2D, cast(^win32.IUnknown)texture, 0, false, &buffer)
	if !succeeded(hr) || buffer == nil {
		return nil, false
	}
	defer buffer->Release()
	max_length: u32
	if succeeded(buffer->GetMaxLength(&max_length)) {
		_ = buffer->SetCurrentLength(max_length)
	}
	hr = MFCreateSample(&sample)
	if !succeeded(hr) || sample == nil {
		return nil, false
	}
	if !succeeded(sample->AddBuffer(buffer)) {
		sample->Release()
		return nil, false
	}
	_ = sample->SetSampleTime(pts)
	_ = sample->SetSampleDuration(duration)
	return sample, true
}

device_manager_handle :: proc() -> rawptr {
	return rawptr(d3d_manager)
}

succeeded_hr :: proc(hr: HRESULT) -> bool {
	return succeeded(hr)
}
