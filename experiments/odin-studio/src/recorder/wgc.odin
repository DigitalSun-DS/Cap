package recorder

import "core:fmt"
import "core:mem"

import win32 "core:sys/windows"

import d3d11 "vendor:directx/d3d11"
import dxgi "vendor:directx/dxgi"

import "../capture_geometry"

foreign import winapp "system:WindowsApp.lib"

Wgc_HString :: distinct rawptr

RO_INIT_MULTITHREADED :: u32(0)

@(default_calling_convention = "system")
foreign winapp {
	RoInitialize                          :: proc(init_type: u32) -> dxgi.HRESULT ---
	RoUninitialize                        :: proc() ---
	RoGetActivationFactory                :: proc(activatable_class_id: Wgc_HString, iid: ^dxgi.IID, factory: ^rawptr) -> dxgi.HRESULT ---
	WindowsCreateString                   :: proc(source_string: [^]u16, length: u32, string: ^Wgc_HString) -> dxgi.HRESULT ---
	WindowsDeleteString                   :: proc(string: Wgc_HString) -> dxgi.HRESULT ---
	CreateDirect3D11DeviceFromDXGIDevice :: proc(dxgi_device: ^dxgi.IDevice, graphics_device: ^rawptr) -> dxgi.HRESULT ---
}

WGC_IID_INTEROP := dxgi.IID{0x3628E81B, 0x3CAC, 0x4C60, {0xB7, 0xF4, 0x23, 0xCE, 0x0E, 0x0C, 0x33, 0x56}}
WGC_IID_ITEM := dxgi.IID{0x79C3F95B, 0x31F7, 0x4EC2, {0xA4, 0x64, 0x63, 0x2E, 0xF5, 0xD3, 0x07, 0x60}}
WGC_IID_POOL := dxgi.IID{0x24EB6D22, 0x1975, 0x422E, {0x82, 0xE7, 0x78, 0x0D, 0xBD, 0x8D, 0xDF, 0x24}}
WGC_IID_POOL_STATICS2 := dxgi.IID{0x589B103F, 0x6BBC, 0x5DF5, {0xA9, 0x91, 0x02, 0xE2, 0x8B, 0x3B, 0x66, 0xD5}}
WGC_IID_FRAME := dxgi.IID{0xFA50C623, 0x38DA, 0x4B32, {0xAC, 0xF3, 0xFA, 0x97, 0x34, 0xAD, 0x80, 0x0E}}
WGC_IID_SESSION := dxgi.IID{0x814E42A9, 0xF70F, 0x4AD7, {0x93, 0x9B, 0xFD, 0xDC, 0xC6, 0xEB, 0x88, 0x0D}}
WGC_IID_SESSION2 := dxgi.IID{0x2C39AE40, 0x7D2E, 0x5044, {0x80, 0x4E, 0x8B, 0x67, 0x99, 0xD4, 0xCF, 0x9E}}
WGC_IID_SESSION3 := dxgi.IID{0xF2CDD966, 0x22AE, 0x5EA1, {0x95, 0x96, 0x3A, 0x28, 0x93, 0x44, 0xC3, 0xBE}}
WGC_IID_DXGI_ACCESS := dxgi.IID{0xA9B3D012, 0x3DF2, 0x4EE3, {0xB8, 0xD1, 0x86, 0x95, 0xF4, 0x57, 0xD3, 0xC1}}

WGC_PIXEL_FORMAT_BGRA :: i32(87)
WGC_POOL_BUFFERS :: 2

Wgc_Size :: struct {
	width:  i32,
	height: i32,
}

Wgc_Item_Interop :: struct {
	using vtbl: ^Wgc_Item_Interop_VTable,
}
Wgc_Item_Interop_VTable :: struct {
	QueryInterface:   proc "system" (this: ^Wgc_Item_Interop, iid: ^dxgi.IID, out: ^rawptr) -> dxgi.HRESULT,
	AddRef:           proc "system" (this: ^Wgc_Item_Interop) -> u32,
	Release:          proc "system" (this: ^Wgc_Item_Interop) -> u32,
	CreateForWindow:  proc "system" (this: ^Wgc_Item_Interop, window: win32.HWND, iid: ^dxgi.IID, out: ^rawptr) -> dxgi.HRESULT,
	CreateForMonitor: proc "system" (this: ^Wgc_Item_Interop, monitor: win32.HMONITOR, iid: ^dxgi.IID, out: ^rawptr) -> dxgi.HRESULT,
}

Wgc_Item :: struct {
	using vtbl: ^Wgc_Item_VTable,
}
Wgc_Item_VTable :: struct {
	QueryInterface:      proc "system" (this: ^Wgc_Item, iid: ^dxgi.IID, out: ^rawptr) -> dxgi.HRESULT,
	AddRef:              proc "system" (this: ^Wgc_Item) -> u32,
	Release:             proc "system" (this: ^Wgc_Item) -> u32,
	GetIids:             proc "system" (this: ^Wgc_Item, count: ^u32, iids: ^^dxgi.IID) -> dxgi.HRESULT,
	GetRuntimeClassName: proc "system" (this: ^Wgc_Item, name: ^Wgc_HString) -> dxgi.HRESULT,
	GetTrustLevel:       proc "system" (this: ^Wgc_Item, level: ^i32) -> dxgi.HRESULT,
	get_DisplayName:     proc "system" (this: ^Wgc_Item, value: ^Wgc_HString) -> dxgi.HRESULT,
	get_Size:            proc "system" (this: ^Wgc_Item, value: ^Wgc_Size) -> dxgi.HRESULT,
	add_Closed:          proc "system" (this: ^Wgc_Item, handler: rawptr, token: ^i64) -> dxgi.HRESULT,
	remove_Closed:       proc "system" (this: ^Wgc_Item, token: i64) -> dxgi.HRESULT,
}

Wgc_Pool :: struct {
	using vtbl: ^Wgc_Pool_VTable,
}
Wgc_Pool_VTable :: struct {
	QueryInterface:       proc "system" (this: ^Wgc_Pool, iid: ^dxgi.IID, out: ^rawptr) -> dxgi.HRESULT,
	AddRef:               proc "system" (this: ^Wgc_Pool) -> u32,
	Release:              proc "system" (this: ^Wgc_Pool) -> u32,
	GetIids:              proc "system" (this: ^Wgc_Pool, count: ^u32, iids: ^^dxgi.IID) -> dxgi.HRESULT,
	GetRuntimeClassName:  proc "system" (this: ^Wgc_Pool, name: ^Wgc_HString) -> dxgi.HRESULT,
	GetTrustLevel:        proc "system" (this: ^Wgc_Pool, level: ^i32) -> dxgi.HRESULT,
	Recreate:             proc "system" (this: ^Wgc_Pool, device: rawptr, format: i32, buffers: i32, size: u64) -> dxgi.HRESULT,
	TryGetNextFrame:      proc "system" (this: ^Wgc_Pool, out: ^^Wgc_Frame) -> dxgi.HRESULT,
	add_FrameArrived:     proc "system" (this: ^Wgc_Pool, handler: rawptr, token: ^i64) -> dxgi.HRESULT,
	remove_FrameArrived:  proc "system" (this: ^Wgc_Pool, token: i64) -> dxgi.HRESULT,
	CreateCaptureSession: proc "system" (this: ^Wgc_Pool, item: ^Wgc_Item, out: ^^Wgc_Session) -> dxgi.HRESULT,
	get_DispatcherQueue:  proc "system" (this: ^Wgc_Pool, value: ^rawptr) -> dxgi.HRESULT,
}

Wgc_Pool_Statics2 :: struct {
	using vtbl: ^Wgc_Pool_Statics2_VTable,
}
Wgc_Pool_Statics2_VTable :: struct {
	QueryInterface:      proc "system" (this: ^Wgc_Pool_Statics2, iid: ^dxgi.IID, out: ^rawptr) -> dxgi.HRESULT,
	AddRef:              proc "system" (this: ^Wgc_Pool_Statics2) -> u32,
	Release:             proc "system" (this: ^Wgc_Pool_Statics2) -> u32,
	GetIids:             proc "system" (this: ^Wgc_Pool_Statics2, count: ^u32, iids: ^^dxgi.IID) -> dxgi.HRESULT,
	GetRuntimeClassName: proc "system" (this: ^Wgc_Pool_Statics2, name: ^Wgc_HString) -> dxgi.HRESULT,
	GetTrustLevel:       proc "system" (this: ^Wgc_Pool_Statics2, level: ^i32) -> dxgi.HRESULT,
	CreateFreeThreaded:  proc "system" (this: ^Wgc_Pool_Statics2, device: rawptr, format: i32, buffers: i32, size: u64, out: ^rawptr) -> dxgi.HRESULT,
}

Wgc_Session :: struct {
	using vtbl: ^Wgc_Session_VTable,
}
Wgc_Session_VTable :: struct {
	QueryInterface:      proc "system" (this: ^Wgc_Session, iid: ^dxgi.IID, out: ^rawptr) -> dxgi.HRESULT,
	AddRef:              proc "system" (this: ^Wgc_Session) -> u32,
	Release:             proc "system" (this: ^Wgc_Session) -> u32,
	GetIids:             proc "system" (this: ^Wgc_Session, count: ^u32, iids: ^^dxgi.IID) -> dxgi.HRESULT,
	GetRuntimeClassName: proc "system" (this: ^Wgc_Session, name: ^Wgc_HString) -> dxgi.HRESULT,
	GetTrustLevel:       proc "system" (this: ^Wgc_Session, level: ^i32) -> dxgi.HRESULT,
	StartCapture:        proc "system" (this: ^Wgc_Session) -> dxgi.HRESULT,
}

Wgc_Session2 :: struct {
	using vtbl: ^Wgc_Session2_VTable,
}
Wgc_Session2_VTable :: struct {
	QueryInterface:             proc "system" (this: ^Wgc_Session2, iid: ^dxgi.IID, out: ^rawptr) -> dxgi.HRESULT,
	AddRef:                     proc "system" (this: ^Wgc_Session2) -> u32,
	Release:                    proc "system" (this: ^Wgc_Session2) -> u32,
	GetIids:                    proc "system" (this: ^Wgc_Session2, count: ^u32, iids: ^^dxgi.IID) -> dxgi.HRESULT,
	GetRuntimeClassName:        proc "system" (this: ^Wgc_Session2, name: ^Wgc_HString) -> dxgi.HRESULT,
	GetTrustLevel:              proc "system" (this: ^Wgc_Session2, level: ^i32) -> dxgi.HRESULT,
	get_IsCursorCaptureEnabled: proc "system" (this: ^Wgc_Session2, value: ^u8) -> dxgi.HRESULT,
	put_IsCursorCaptureEnabled: proc "system" (this: ^Wgc_Session2, value: u8) -> dxgi.HRESULT,
}

Wgc_Session3 :: struct {
	using vtbl: ^Wgc_Session3_VTable,
}
Wgc_Session3_VTable :: struct {
	QueryInterface:       proc "system" (this: ^Wgc_Session3, iid: ^dxgi.IID, out: ^rawptr) -> dxgi.HRESULT,
	AddRef:               proc "system" (this: ^Wgc_Session3) -> u32,
	Release:              proc "system" (this: ^Wgc_Session3) -> u32,
	GetIids:              proc "system" (this: ^Wgc_Session3, count: ^u32, iids: ^^dxgi.IID) -> dxgi.HRESULT,
	GetRuntimeClassName:  proc "system" (this: ^Wgc_Session3, name: ^Wgc_HString) -> dxgi.HRESULT,
	GetTrustLevel:        proc "system" (this: ^Wgc_Session3, level: ^i32) -> dxgi.HRESULT,
	get_IsBorderRequired: proc "system" (this: ^Wgc_Session3, value: ^u8) -> dxgi.HRESULT,
	put_IsBorderRequired: proc "system" (this: ^Wgc_Session3, value: u8) -> dxgi.HRESULT,
}

Wgc_Frame :: struct {
	using vtbl: ^Wgc_Frame_VTable,
}
Wgc_Frame_VTable :: struct {
	QueryInterface:        proc "system" (this: ^Wgc_Frame, iid: ^dxgi.IID, out: ^rawptr) -> dxgi.HRESULT,
	AddRef:                proc "system" (this: ^Wgc_Frame) -> u32,
	Release:               proc "system" (this: ^Wgc_Frame) -> u32,
	GetIids:               proc "system" (this: ^Wgc_Frame, count: ^u32, iids: ^^dxgi.IID) -> dxgi.HRESULT,
	GetRuntimeClassName:   proc "system" (this: ^Wgc_Frame, name: ^Wgc_HString) -> dxgi.HRESULT,
	GetTrustLevel:         proc "system" (this: ^Wgc_Frame, level: ^i32) -> dxgi.HRESULT,
	get_Surface:           proc "system" (this: ^Wgc_Frame, out: ^rawptr) -> dxgi.HRESULT,
	get_SystemRelativeTime: proc "system" (this: ^Wgc_Frame, out: ^i64) -> dxgi.HRESULT,
	get_ContentSize:       proc "system" (this: ^Wgc_Frame, out: ^Wgc_Size) -> dxgi.HRESULT,
}

Wgc_Dxgi_Access :: struct {
	using vtbl: ^Wgc_Dxgi_Access_VTable,
}
Wgc_Dxgi_Access_VTable :: struct {
	QueryInterface: proc "system" (this: ^Wgc_Dxgi_Access, iid: ^dxgi.IID, out: ^rawptr) -> dxgi.HRESULT,
	AddRef:         proc "system" (this: ^Wgc_Dxgi_Access) -> u32,
	Release:        proc "system" (this: ^Wgc_Dxgi_Access) -> u32,
	GetInterface:   proc "system" (this: ^Wgc_Dxgi_Access, iid: ^dxgi.IID, out: ^rawptr) -> dxgi.HRESULT,
}

Wgc_Capture :: struct {
	device:       ^d3d11.IDevice,
	ctx:          ^d3d11.IDeviceContext,
	winrt_device: rawptr,
	item:         ^Wgc_Item,
	pool:         ^Wgc_Pool,
	session:      ^Wgc_Session,
	staging:      ^d3d11.ITexture2D,
	staging_w:    int,
	staging_h:    int,
	pool_w:       int,
	pool_h:       int,
	content_w:    int,
	content_h:    int,
	ro_ready:     bool,
}

wgc_hr :: proc(hr: dxgi.HRESULT) -> string {
	return fmt.tprintf("0x%08X", u32(hr))
}

wgc_hstring :: proc(s: [^]u16) -> (Wgc_HString, dxgi.HRESULT) {
	length: u32
	for s[length] != 0 {
		length += 1
	}
	out: Wgc_HString
	hr := WindowsCreateString(s, length, &out)
	return out, hr
}

wgc_activate :: proc(class_name: [^]u16, iid: ^dxgi.IID) -> (rawptr, dxgi.HRESULT) {
	hstr, hr := wgc_hstring(class_name)
	if !hr_ok(hr) {
		return nil, hr
	}
	defer _ = WindowsDeleteString(hstr)
	factory: rawptr
	hr = RoGetActivationFactory(hstr, iid, &factory)
	return factory, hr
}

wgc_size_bits :: proc(width, height: int) -> u64 {
	return u64(u32(i32(width))) | (u64(u32(i32(height))) << 32)
}

wgc_create_device :: proc(w: ^Wgc_Capture) -> string {
	levels := [3]d3d11.FEATURE_LEVEL{._11_0, ._10_1, ._10_0}
	level: d3d11.FEATURE_LEVEL
	hr := d3d11.CreateDevice(
		nil,
		.HARDWARE,
		nil,
		d3d11.CREATE_DEVICE_FLAGS{.BGRA_SUPPORT},
		&levels[0],
		u32(len(levels)),
		d3d11.SDK_VERSION,
		&w.device,
		&level,
		&w.ctx,
	)
	if !hr_ok(hr) {
		return fmt.tprintf("D3D11CreateDevice: %s", wgc_hr(hr))
	}
	return ""
}

wgc_pool_resize :: proc(w: ^Wgc_Capture, width, height: int) -> string {
	hr := w.pool->Recreate(
		w.winrt_device,
		WGC_PIXEL_FORMAT_BGRA,
		WGC_POOL_BUFFERS,
		wgc_size_bits(width, height),
	)
	if !hr_ok(hr) {
		return fmt.tprintf("Recreate: %s", wgc_hr(hr))
	}
	w.pool_w = width
	w.pool_h = height
	return ""
}

wgc_prepare_staging :: proc(w: ^Wgc_Capture, desc: d3d11.TEXTURE2D_DESC) -> string {
	if w.staging != nil && w.staging_w == int(desc.Width) && w.staging_h == int(desc.Height) {
		return ""
	}
	com_release(rawptr(w.staging))
	w.staging = nil
	w.staging_w = int(desc.Width)
	w.staging_h = int(desc.Height)

	staging_desc := d3d11.TEXTURE2D_DESC {
		Width          = desc.Width,
		Height         = desc.Height,
		MipLevels      = 1,
		ArraySize      = 1,
		Format         = desc.Format,
		SampleDesc     = desc.SampleDesc,
		Usage          = .STAGING,
		CPUAccessFlags = {.READ},
	}
	hr := w.device->CreateTexture2D(&staging_desc, nil, &w.staging)
	if !hr_ok(hr) {
		return fmt.tprintf("CreateTexture2D(staging): %s", wgc_hr(hr))
	}
	return ""
}

wgc_capture_open :: proc(c: ^Capture) -> string {
	w := &c.wgc
	w^ = {}

	ro_hr := RoInitialize(RO_INIT_MULTITHREADED)
	if hr_ok(ro_hr) {
		w.ro_ready = true
	} else if u32(ro_hr) != 0x80010106 {
		return fmt.tprintf("RoInitialize: %s", wgc_hr(ro_hr))
	}

	if err := wgc_create_device(w); err != "" {
		wgc_capture_close(c)
		return err
	}

	raw_dxgi_device, qi_hr := com_query(rawptr(w.device), dxgi.IDevice_UUID)
	if !hr_ok(qi_hr) || raw_dxgi_device == nil {
		wgc_capture_close(c)
		return fmt.tprintf("QueryInterface(IDXGIDevice): %s", wgc_hr(qi_hr))
	}
	dxgi_device := cast(^dxgi.IDevice)raw_dxgi_device
	device_hr := CreateDirect3D11DeviceFromDXGIDevice(dxgi_device, &w.winrt_device)
	com_release(raw_dxgi_device)
	if !hr_ok(device_hr) || w.winrt_device == nil {
		wgc_capture_close(c)
		return fmt.tprintf("CreateDirect3D11DeviceFromDXGIDevice: %s", wgc_hr(device_hr))
	}

	interop_raw, interop_hr := wgc_activate(
		win32.L("Windows.Graphics.Capture.GraphicsCaptureItem"),
		&WGC_IID_INTEROP,
	)
	if !hr_ok(interop_hr) || interop_raw == nil {
		wgc_capture_close(c)
		return fmt.tprintf("GraphicsCaptureItem activation: %s", wgc_hr(interop_hr))
	}
	interop := cast(^Wgc_Item_Interop)interop_raw
	raw_item: rawptr
	item_hr := interop->CreateForWindow(c.source.window, &WGC_IID_ITEM, &raw_item)
	com_release(interop_raw)
	if !hr_ok(item_hr) || raw_item == nil {
		wgc_capture_close(c)
		return fmt.tprintf("CreateForWindow: %s", wgc_hr(item_hr))
	}
	w.item = cast(^Wgc_Item)raw_item

	item_size: Wgc_Size
	if hr := w.item->get_Size(&item_size); !hr_ok(hr) {
		wgc_capture_close(c)
		return fmt.tprintf("GraphicsCaptureItem.Size: %s", wgc_hr(hr))
	}
	width := int(item_size.width) & ~int(1)
	height := int(item_size.height) & ~int(1)
	if width < 2 || height < 2 {
		wgc_capture_close(c)
		return "the selected window has an invalid capture size"
	}

	statics_raw, statics_hr := wgc_activate(
		win32.L("Windows.Graphics.Capture.Direct3D11CaptureFramePool"),
		&WGC_IID_POOL_STATICS2,
	)
	if !hr_ok(statics_hr) || statics_raw == nil {
		wgc_capture_close(c)
		return fmt.tprintf("Direct3D11CaptureFramePool activation: %s", wgc_hr(statics_hr))
	}
	statics := cast(^Wgc_Pool_Statics2)statics_raw
	raw_pool: rawptr
	pool_hr := statics->CreateFreeThreaded(
		w.winrt_device,
		WGC_PIXEL_FORMAT_BGRA,
		WGC_POOL_BUFFERS,
		wgc_size_bits(width, height),
		&raw_pool,
	)
	com_release(statics_raw)
	if !hr_ok(pool_hr) || raw_pool == nil {
		wgc_capture_close(c)
		return fmt.tprintf("CreateFreeThreaded: %s", wgc_hr(pool_hr))
	}
	w.pool = cast(^Wgc_Pool)raw_pool
	w.pool_w = width
	w.pool_h = height

	raw_session: rawptr
	session_hr := w.pool->CreateCaptureSession(w.item, cast(^^Wgc_Session)&raw_session)
	if !hr_ok(session_hr) || raw_session == nil {
		wgc_capture_close(c)
		return fmt.tprintf("CreateCaptureSession: %s", wgc_hr(session_hr))
	}
	w.session = cast(^Wgc_Session)raw_session

	raw_session2, session2_hr := com_query(rawptr(w.session), &WGC_IID_SESSION2)
	if hr_ok(session2_hr) && raw_session2 != nil {
		session2 := cast(^Wgc_Session2)raw_session2
		_ = session2->put_IsCursorCaptureEnabled(1)
		com_release(raw_session2)
	}

	raw_session3, session3_hr := com_query(rawptr(w.session), &WGC_IID_SESSION3)
	if hr_ok(session3_hr) && raw_session3 != nil {
		session3 := cast(^Wgc_Session3)raw_session3
		_ = session3->put_IsBorderRequired(0)
		com_release(raw_session3)
	}

	start_hr := w.session->StartCapture()
	if !hr_ok(start_hr) {
		wgc_capture_close(c)
		return fmt.tprintf("StartCapture: %s", wgc_hr(start_hr))
	}

	c.width = width
	c.height = height
	c.frame_bytes = c.width * c.height * 4
	c.buffer = make([]u8, c.frame_bytes)
	return ""
}

wgc_capture_poll :: proc(c: ^Capture, timeout_ms: u32) -> bool {
	w := &c.wgc
	if w.pool == nil {
		return false
	}
	if !win32.IsWindow(c.source.window) {
		capture_set_error(c, "the selected window was closed")
		return false
	}
	if window_is_minimized(c.source.window) {
		capture_set_error(c, "the selected window was minimized")
		return false
	}

	frame: ^Wgc_Frame
	hr := w.pool->TryGetNextFrame(&frame)
	if !hr_ok(hr) {
		if u32(hr) != 0x80004005 {
			capture_set_error(c, fmt.tprintf("TryGetNextFrame: %s", wgc_hr(hr)))
		}
		return false
	}
	if frame == nil {
		return false
	}
	defer com_release(rawptr(frame))

	content: Wgc_Size
	_ = frame->get_ContentSize(&content)
	content_w := int(content.width)
	content_h := int(content.height)

	pool_w := content_w & ~int(1)
	pool_h := content_h & ~int(1)
	if pool_w >= 2 && pool_h >= 2 && (pool_w != w.pool_w || pool_h != w.pool_h) {
		// The frame pool keeps its creation size; release this frame and let the next poll read the resized pool.
		com_release(rawptr(frame))
		frame = nil
		if resize_err := wgc_pool_resize(w, pool_w, pool_h); resize_err != "" {
			capture_set_error(c, resize_err)
			return false
		}
		return false
	}

	raw_surface: rawptr
	if surface_hr := frame->get_Surface(&raw_surface); !hr_ok(surface_hr) || raw_surface == nil {
		return false
	}
	defer com_release(raw_surface)

	raw_access, access_hr := com_query(raw_surface, &WGC_IID_DXGI_ACCESS)
	if !hr_ok(access_hr) || raw_access == nil {
		return false
	}
	access := cast(^Wgc_Dxgi_Access)raw_access
	defer com_release(raw_access)

	raw_texture: rawptr
	if interface_hr := access->GetInterface(d3d11.ITexture2D_UUID, &raw_texture); !hr_ok(interface_hr) || raw_texture == nil {
		return false
	}
	texture := cast(^d3d11.ITexture2D)raw_texture
	defer com_release(raw_texture)

	desc: d3d11.TEXTURE2D_DESC
	texture->GetDesc(&desc)
	if content_w <= 0 || content_h <= 0 {
		content_w = int(desc.Width)
		content_h = int(desc.Height)
	}
	w.content_w = content_w
	w.content_h = content_h

	if err := wgc_prepare_staging(w, desc); err != "" {
		capture_set_error(c, err)
		return false
	}

	w.ctx->CopyResource(cast(^d3d11.IResource)w.staging, cast(^d3d11.IResource)texture)
	mapped: d3d11.MAPPED_SUBRESOURCE
	hr = w.ctx->Map(cast(^d3d11.IResource)w.staging, 0, .READ, {}, &mapped)
	if !hr_ok(hr) {
		capture_set_error(c, fmt.tprintf("Map(staging): %s", wgc_hr(hr)))
		return false
	}
	defer w.ctx->Unmap(cast(^d3d11.IResource)w.staging, 0)

	copy_w := min(content_w, int(desc.Width))
	copy_h := min(content_h, int(desc.Height))
	if copy_w <= 0 || copy_h <= 0 {
		return false
	}
	pitch := int(mapped.RowPitch)
	if pitch < copy_w * 4 {
		return false
	}

	scaled := copy_w != c.width || copy_h != c.height
	frame_data := c.buffer
	if scaled {
		frame_data = capture_content(c, copy_w, copy_h)
		mem.set(raw_data(frame_data), 0, len(frame_data))
	}
	for y in 0 ..< copy_h {
		dst := rawptr(uintptr(raw_data(frame_data)) + uintptr(y * copy_w * 4))
		src := rawptr(uintptr(mapped.pData) + uintptr(y * pitch))
		mem.copy(dst, src, copy_w * 4)
	}
	if scaled {
		capture_geometry.scale_fit_rgba(frame_data, copy_w, copy_h, c.buffer, c.width, c.height)
	}
	c.has_frame = true
	return true
}

wgc_capture_close :: proc(c: ^Capture) {
	w := &c.wgc
	com_release(rawptr(w.session))
	com_release(rawptr(w.pool))
	com_release(rawptr(w.item))
	com_release(w.winrt_device)
	com_release(rawptr(w.staging))
	com_release(rawptr(w.ctx))
	com_release(rawptr(w.device))
	w.session = nil
	w.pool = nil
	w.item = nil
	w.winrt_device = nil
	w.staging = nil
	w.ctx = nil
	w.device = nil
	w.staging_w = 0
	w.staging_h = 0
	w.pool_w = 0
	w.pool_h = 0
	if w.ro_ready {
		RoUninitialize()
		w.ro_ready = false
	}
}
