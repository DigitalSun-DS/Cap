package main

import "core:fmt"
import "core:mem"
import "core:os"
import "core:time"

import "base:runtime"

import win32 "core:sys/windows"

import d3d11 "vendor:directx/d3d11"
import dxgi "vendor:directx/dxgi"

foreign import winapp "system:WindowsApp.lib"

HSTRING :: distinct rawptr

RO_INIT_MULTITHREADED :: u32(0)

@(default_calling_convention="system")
foreign winapp {
	RoInitialize                          :: proc(init_type: u32) -> dxgi.HRESULT ---
	RoUninitialize                        :: proc() ---
	RoGetActivationFactory                :: proc(activatable_class_id: HSTRING, iid: ^dxgi.IID, factory: ^rawptr) -> dxgi.HRESULT ---
	WindowsCreateString                   :: proc(source_string: [^]u16, length: u32, string: ^HSTRING) -> dxgi.HRESULT ---
	WindowsDeleteString                   :: proc(string: HSTRING) -> dxgi.HRESULT ---
	WindowsGetStringRawBuffer             :: proc(string: HSTRING, length: ^u32) -> [^]u16 ---
	CreateDirect3D11DeviceFromDXGIDevice :: proc(dxgi_device: ^dxgi.IDevice, graphics_device: ^rawptr) -> dxgi.HRESULT ---
}

IID_IGraphicsCaptureItemInterop := &dxgi.IID{0x3628E81B, 0x3CAC, 0x4C60, {0xB7, 0xF4, 0x23, 0xCE, 0x0E, 0x0C, 0x33, 0x56}}
IID_IGraphicsCaptureItem := &dxgi.IID{0x79C3F95B, 0x31F7, 0x4EC2, {0xA4, 0x64, 0x63, 0x2E, 0xF5, 0xD3, 0x07, 0x60}}
IID_IDirect3D11CaptureFramePool := &dxgi.IID{0x24EB6D22, 0x1975, 0x422E, {0x82, 0xE7, 0x78, 0x0D, 0xBD, 0x8D, 0xDF, 0x24}}
IID_IDirect3D11CaptureFramePoolStatics := &dxgi.IID{0x7784056A, 0x67AA, 0x4D53, {0xAE, 0x54, 0x10, 0x88, 0xD5, 0xA8, 0xCA, 0x21}}
IID_IDirect3D11CaptureFramePoolStatics2 := &dxgi.IID{0x589B103F, 0x6BBC, 0x5DF5, {0xA9, 0x91, 0x02, 0xE2, 0x8B, 0x3B, 0x66, 0xD5}}
IID_IDirect3D11CaptureFrame := &dxgi.IID{0xFA50C623, 0x38DA, 0x4B32, {0xAC, 0xF3, 0xFA, 0x97, 0x34, 0xAD, 0x80, 0x0E}}
IID_IGraphicsCaptureSession := &dxgi.IID{0x814E42A9, 0xF70F, 0x4AD7, {0x93, 0x9B, 0xFD, 0xDC, 0xC6, 0xEB, 0x88, 0x0D}}
IID_IGraphicsCaptureSession2 := &dxgi.IID{0x2C39AE40, 0x7D2E, 0x5044, {0x80, 0x4E, 0x8B, 0x67, 0x99, 0xD4, 0xCF, 0x9E}}
IID_IGraphicsCaptureSession3 := &dxgi.IID{0xF2CDD966, 0x22AE, 0x5EA1, {0x95, 0x96, 0x3A, 0x28, 0x93, 0x44, 0xC3, 0xBE}}
IID_IDirect3DDxgiInterfaceAccess := &dxgi.IID{0xA9B3D012, 0x3DF2, 0x4EE3, {0xB8, 0xD1, 0x86, 0x95, 0xF4, 0x57, 0xD3, 0xC1}}

PIXEL_FORMAT_B8G8R8A8_UINT_NORMALIZED :: i32(87)

SizeInt32 :: struct {
	Width:  i32,
	Height: i32,
}

IGraphicsCaptureItemInterop :: struct {
	using vtbl: ^IGraphicsCaptureItemInterop_VTable,
}
IGraphicsCaptureItemInterop_VTable :: struct {
	QueryInterface:   proc "system" (this: ^IGraphicsCaptureItemInterop, riid: ^dxgi.IID, ppv: ^rawptr) -> dxgi.HRESULT,
	AddRef:           proc "system" (this: ^IGraphicsCaptureItemInterop) -> u32,
	Release:          proc "system" (this: ^IGraphicsCaptureItemInterop) -> u32,
	CreateForWindow:  proc "system" (this: ^IGraphicsCaptureItemInterop, window: win32.HWND, riid: ^dxgi.IID, result: ^rawptr) -> dxgi.HRESULT,
	CreateForMonitor: proc "system" (this: ^IGraphicsCaptureItemInterop, monitor: win32.HMONITOR, riid: ^dxgi.IID, result: ^rawptr) -> dxgi.HRESULT,
}

IGraphicsCaptureItem :: struct {
	using vtbl: ^IGraphicsCaptureItem_VTable,
}
IGraphicsCaptureItem_VTable :: struct {
	QueryInterface:      proc "system" (this: ^IGraphicsCaptureItem, riid: ^dxgi.IID, ppv: ^rawptr) -> dxgi.HRESULT,
	AddRef:              proc "system" (this: ^IGraphicsCaptureItem) -> u32,
	Release:             proc "system" (this: ^IGraphicsCaptureItem) -> u32,
	GetIids:             proc "system" (this: ^IGraphicsCaptureItem, count: ^u32, iids: ^^dxgi.IID) -> dxgi.HRESULT,
	GetRuntimeClassName: proc "system" (this: ^IGraphicsCaptureItem, name: ^HSTRING) -> dxgi.HRESULT,
	GetTrustLevel:       proc "system" (this: ^IGraphicsCaptureItem, level: ^i32) -> dxgi.HRESULT,
	get_DisplayName:     proc "system" (this: ^IGraphicsCaptureItem, value: ^HSTRING) -> dxgi.HRESULT,
	get_Size:            proc "system" (this: ^IGraphicsCaptureItem, value: ^SizeInt32) -> dxgi.HRESULT,
	add_Closed:          proc "system" (this: ^IGraphicsCaptureItem, handler: rawptr, token: ^i64) -> dxgi.HRESULT,
	remove_Closed:       proc "system" (this: ^IGraphicsCaptureItem, token: i64) -> dxgi.HRESULT,
}

IDirect3D11CaptureFramePool :: struct {
	using vtbl: ^IDirect3D11CaptureFramePool_VTable,
}
IDirect3D11CaptureFramePool_VTable :: struct {
	QueryInterface:        proc "system" (this: ^IDirect3D11CaptureFramePool, riid: ^dxgi.IID, ppv: ^rawptr) -> dxgi.HRESULT,
	AddRef:                proc "system" (this: ^IDirect3D11CaptureFramePool) -> u32,
	Release:               proc "system" (this: ^IDirect3D11CaptureFramePool) -> u32,
	GetIids:               proc "system" (this: ^IDirect3D11CaptureFramePool, count: ^u32, iids: ^^dxgi.IID) -> dxgi.HRESULT,
	GetRuntimeClassName:   proc "system" (this: ^IDirect3D11CaptureFramePool, name: ^HSTRING) -> dxgi.HRESULT,
	GetTrustLevel:         proc "system" (this: ^IDirect3D11CaptureFramePool, level: ^i32) -> dxgi.HRESULT,
	Recreate:              proc "system" (this: ^IDirect3D11CaptureFramePool, device: rawptr, pixel_format: i32, number_of_buffers: i32, size: u64) -> dxgi.HRESULT,
	TryGetNextFrame:       proc "system" (this: ^IDirect3D11CaptureFramePool, result: ^^IDirect3D11CaptureFrame) -> dxgi.HRESULT,
	add_FrameArrived:      proc "system" (this: ^IDirect3D11CaptureFramePool, handler: rawptr, token: ^i64) -> dxgi.HRESULT,
	remove_FrameArrived:   proc "system" (this: ^IDirect3D11CaptureFramePool, token: i64) -> dxgi.HRESULT,
	CreateCaptureSession:  proc "system" (this: ^IDirect3D11CaptureFramePool, item: ^IGraphicsCaptureItem, result: ^^IGraphicsCaptureSession) -> dxgi.HRESULT,
	get_DispatcherQueue:   proc "system" (this: ^IDirect3D11CaptureFramePool, value: ^rawptr) -> dxgi.HRESULT,
}

IDirect3D11CaptureFramePoolStatics :: struct {
	using vtbl: ^IDirect3D11CaptureFramePoolStatics_VTable,
}
IDirect3D11CaptureFramePoolStatics_VTable :: struct {
	QueryInterface:      proc "system" (this: ^IDirect3D11CaptureFramePoolStatics, riid: ^dxgi.IID, ppv: ^rawptr) -> dxgi.HRESULT,
	AddRef:              proc "system" (this: ^IDirect3D11CaptureFramePoolStatics) -> u32,
	Release:             proc "system" (this: ^IDirect3D11CaptureFramePoolStatics) -> u32,
	GetIids:             proc "system" (this: ^IDirect3D11CaptureFramePoolStatics, count: ^u32, iids: ^^dxgi.IID) -> dxgi.HRESULT,
	GetRuntimeClassName: proc "system" (this: ^IDirect3D11CaptureFramePoolStatics, name: ^HSTRING) -> dxgi.HRESULT,
	GetTrustLevel:       proc "system" (this: ^IDirect3D11CaptureFramePoolStatics, level: ^i32) -> dxgi.HRESULT,
	Create:              proc "system" (this: ^IDirect3D11CaptureFramePoolStatics, device: rawptr, pixel_format: i32, number_of_buffers: i32, size: u64, result: ^rawptr) -> dxgi.HRESULT,
}

IDirect3D11CaptureFramePoolStatics2 :: struct {
	using vtbl: ^IDirect3D11CaptureFramePoolStatics2_VTable,
}
IDirect3D11CaptureFramePoolStatics2_VTable :: struct {
	QueryInterface:      proc "system" (this: ^IDirect3D11CaptureFramePoolStatics2, riid: ^dxgi.IID, ppv: ^rawptr) -> dxgi.HRESULT,
	AddRef:              proc "system" (this: ^IDirect3D11CaptureFramePoolStatics2) -> u32,
	Release:             proc "system" (this: ^IDirect3D11CaptureFramePoolStatics2) -> u32,
	GetIids:             proc "system" (this: ^IDirect3D11CaptureFramePoolStatics2, count: ^u32, iids: ^^dxgi.IID) -> dxgi.HRESULT,
	GetRuntimeClassName: proc "system" (this: ^IDirect3D11CaptureFramePoolStatics2, name: ^HSTRING) -> dxgi.HRESULT,
	GetTrustLevel:       proc "system" (this: ^IDirect3D11CaptureFramePoolStatics2, level: ^i32) -> dxgi.HRESULT,
	CreateFreeThreaded:  proc "system" (this: ^IDirect3D11CaptureFramePoolStatics2, device: rawptr, pixel_format: i32, number_of_buffers: i32, size: u64, result: ^rawptr) -> dxgi.HRESULT,
}

IGraphicsCaptureSession :: struct {
	using vtbl: ^IGraphicsCaptureSession_VTable,
}
IGraphicsCaptureSession_VTable :: struct {
	QueryInterface:      proc "system" (this: ^IGraphicsCaptureSession, riid: ^dxgi.IID, ppv: ^rawptr) -> dxgi.HRESULT,
	AddRef:              proc "system" (this: ^IGraphicsCaptureSession) -> u32,
	Release:             proc "system" (this: ^IGraphicsCaptureSession) -> u32,
	GetIids:             proc "system" (this: ^IGraphicsCaptureSession, count: ^u32, iids: ^^dxgi.IID) -> dxgi.HRESULT,
	GetRuntimeClassName: proc "system" (this: ^IGraphicsCaptureSession, name: ^HSTRING) -> dxgi.HRESULT,
	GetTrustLevel:       proc "system" (this: ^IGraphicsCaptureSession, level: ^i32) -> dxgi.HRESULT,
	StartCapture:        proc "system" (this: ^IGraphicsCaptureSession) -> dxgi.HRESULT,
}

IGraphicsCaptureSession2 :: struct {
	using vtbl: ^IGraphicsCaptureSession2_VTable,
}
IGraphicsCaptureSession2_VTable :: struct {
	QueryInterface:            proc "system" (this: ^IGraphicsCaptureSession2, riid: ^dxgi.IID, ppv: ^rawptr) -> dxgi.HRESULT,
	AddRef:                    proc "system" (this: ^IGraphicsCaptureSession2) -> u32,
	Release:                   proc "system" (this: ^IGraphicsCaptureSession2) -> u32,
	GetIids:                   proc "system" (this: ^IGraphicsCaptureSession2, count: ^u32, iids: ^^dxgi.IID) -> dxgi.HRESULT,
	GetRuntimeClassName:       proc "system" (this: ^IGraphicsCaptureSession2, name: ^HSTRING) -> dxgi.HRESULT,
	GetTrustLevel:             proc "system" (this: ^IGraphicsCaptureSession2, level: ^i32) -> dxgi.HRESULT,
	get_IsCursorCaptureEnabled: proc "system" (this: ^IGraphicsCaptureSession2, value: ^u8) -> dxgi.HRESULT,
	put_IsCursorCaptureEnabled: proc "system" (this: ^IGraphicsCaptureSession2, value: u8) -> dxgi.HRESULT,
}

IGraphicsCaptureSession3 :: struct {
	using vtbl: ^IGraphicsCaptureSession3_VTable,
}
IGraphicsCaptureSession3_VTable :: struct {
	QueryInterface:       proc "system" (this: ^IGraphicsCaptureSession3, riid: ^dxgi.IID, ppv: ^rawptr) -> dxgi.HRESULT,
	AddRef:               proc "system" (this: ^IGraphicsCaptureSession3) -> u32,
	Release:              proc "system" (this: ^IGraphicsCaptureSession3) -> u32,
	GetIids:              proc "system" (this: ^IGraphicsCaptureSession3, count: ^u32, iids: ^^dxgi.IID) -> dxgi.HRESULT,
	GetRuntimeClassName:  proc "system" (this: ^IGraphicsCaptureSession3, name: ^HSTRING) -> dxgi.HRESULT,
	GetTrustLevel:        proc "system" (this: ^IGraphicsCaptureSession3, level: ^i32) -> dxgi.HRESULT,
	get_IsBorderRequired: proc "system" (this: ^IGraphicsCaptureSession3, value: ^u8) -> dxgi.HRESULT,
	put_IsBorderRequired: proc "system" (this: ^IGraphicsCaptureSession3, value: u8) -> dxgi.HRESULT,
}

IDirect3D11CaptureFrame :: struct {
	using vtbl: ^IDirect3D11CaptureFrame_VTable,
}
IDirect3D11CaptureFrame_VTable :: struct {
	QueryInterface:        proc "system" (this: ^IDirect3D11CaptureFrame, riid: ^dxgi.IID, ppv: ^rawptr) -> dxgi.HRESULT,
	AddRef:                proc "system" (this: ^IDirect3D11CaptureFrame) -> u32,
	Release:               proc "system" (this: ^IDirect3D11CaptureFrame) -> u32,
	GetIids:               proc "system" (this: ^IDirect3D11CaptureFrame, count: ^u32, iids: ^^dxgi.IID) -> dxgi.HRESULT,
	GetRuntimeClassName:   proc "system" (this: ^IDirect3D11CaptureFrame, name: ^HSTRING) -> dxgi.HRESULT,
	GetTrustLevel:         proc "system" (this: ^IDirect3D11CaptureFrame, level: ^i32) -> dxgi.HRESULT,
	get_Surface:           proc "system" (this: ^IDirect3D11CaptureFrame, value: ^rawptr) -> dxgi.HRESULT,
	get_SystemRelativeTime: proc "system" (this: ^IDirect3D11CaptureFrame, value: ^i64) -> dxgi.HRESULT,
	get_ContentSize:       proc "system" (this: ^IDirect3D11CaptureFrame, value: ^SizeInt32) -> dxgi.HRESULT,
}

IDirect3DDxgiInterfaceAccess :: struct {
	using vtbl: ^IDirect3DDxgiInterfaceAccess_VTable,
}
IDirect3DDxgiInterfaceAccess_VTable :: struct {
	QueryInterface: proc "system" (this: ^IDirect3DDxgiInterfaceAccess, riid: ^dxgi.IID, ppv: ^rawptr) -> dxgi.HRESULT,
	AddRef:         proc "system" (this: ^IDirect3DDxgiInterfaceAccess) -> u32,
	Release:        proc "system" (this: ^IDirect3DDxgiInterfaceAccess) -> u32,
	GetInterface:   proc "system" (this: ^IDirect3DDxgiInterfaceAccess, iid: ^dxgi.IID, value: ^rawptr) -> dxgi.HRESULT,
}

WM_CLOSE :: 0x0010
STIMULUS_INTERVAL :: 50 * time.Millisecond

MAX_CANDIDATES :: 16
MAX_FAILURES :: 16

Candidate :: struct {
	hwnd:      win32.HWND,
	title:     [256]u16,
	title_len: int,
	class:     [128]u16,
	class_len: int,
	width:     int,
	height:    int,
	minimized: bool,
}

Finder :: struct {
	items: [MAX_CANDIDATES]Candidate,
	count: int,
}

Failure :: struct {
	label: string,
	hr:    dxgi.HRESULT,
}

Probe :: struct {
	device:       ^d3d11.IDevice,
	ctx:          ^d3d11.IDeviceContext,
	winrt_device: rawptr,
	item:         ^IGraphicsCaptureItem,
	pool:         ^IDirect3D11CaptureFramePool,
	session:      ^IGraphicsCaptureSession,
	staging:      ^d3d11.ITexture2D,
	staging_w:    u32,
	staging_h:    u32,
	buffer:       []u8,
	buf_w:        int,
	buf_h:        int,
	tex_w:        int,
	tex_h:        int,
	content_w:    int,
	content_h:    int,
	failures:     [MAX_FAILURES]Failure,
	failure_count: int,
}

PixelStats :: struct {
	pixels:        int,
	non_black:     int,
	near_black:    int,
	avg_r:         f64,
	avg_g:         f64,
	avg_b:         f64,
	max_channel:   u8,
}

hr_ok :: proc(hr: dxgi.HRESULT) -> bool {
	return hr >= 0
}

hr_hex :: proc(hr: dxgi.HRESULT) -> string {
	return fmt.tprintf("0x%08X", u32(hr))
}

com_query :: proc(obj: rawptr, iid: ^dxgi.IID) -> (rawptr, dxgi.HRESULT) {
	out: rawptr
	hr := (cast(^win32.IUnknown)obj)->QueryInterface(iid, &out)
	return out, hr
}

com_release :: proc(obj: rawptr) {
	if obj == nil {
		return
	}
	_ = (cast(^win32.IUnknown)obj)->Release()
}

note_failure :: proc(p: ^Probe, label: string, hr: dxgi.HRESULT) {
	fmt.eprintfln("  FAIL %s: %s", label, hr_hex(hr))
	if p.failure_count < MAX_FAILURES {
		p.failures[p.failure_count] = {label, hr}
		p.failure_count += 1
	}
}

u16_len :: proc(s: [^]u16) -> u32 {
	n: u32 = 0
	for s[n] != 0 {
		n += 1
	}
	return n
}

hstring_from_literal :: proc(s: [^]u16) -> (HSTRING, dxgi.HRESULT) {
	out: HSTRING
	hr := WindowsCreateString(s, u16_len(s), &out)
	return out, hr
}

hstring_to_string :: proc(s: HSTRING, buf: []u8) -> string {
	if s == nil {
		return ""
	}
	length: u32
	raw := WindowsGetStringRawBuffer(s, &length)
	if raw == nil || length == 0 {
		return ""
	}
	return win32.utf16_to_utf8_buf(buf, raw[:int(length)])
}

activate_factory :: proc(class_name: [^]u16, iid: ^dxgi.IID) -> (rawptr, dxgi.HRESULT) {
	hstr, hr := hstring_from_literal(class_name)
	if !hr_ok(hr) {
		return nil, hr
	}
	defer _ = WindowsDeleteString(hstr)

	factory: rawptr
	hr = RoGetActivationFactory(hstr, iid, &factory)
	return factory, hr
}

u16_contains_ascii_ci :: proc(haystack: []u16, needle: string) -> bool {
	if len(needle) == 0 || len(haystack) < len(needle) {
		return false
	}
	for i in 0 ..= len(haystack) - len(needle) {
		match := true
		for j in 0 ..< len(needle) {
			c := haystack[i + j]
			if c >= u16('A') && c <= u16('Z') {
				c += 32
			}
			d := u16(needle[j])
			if d >= u16('A') && d <= u16('Z') {
				d += 32
			}
			if c != d {
				match = false
				break
			}
		}
		if match {
			return true
		}
	}
	return false
}

enum_windows_cb :: proc "system" (hwnd: win32.HWND, lparam: win32.LPARAM) -> win32.BOOL {
	context = runtime.default_context()
	f := cast(^Finder)uintptr(lparam)
	if f.count >= MAX_CANDIDATES {
		return win32.BOOL(0)
	}
	if !win32.IsWindowVisible(hwnd) {
		return win32.BOOL(1)
	}

	length := int(win32.GetWindowTextLengthW(hwnd))
	if length <= 0 || length >= 255 {
		return win32.BOOL(1)
	}

	c := &f.items[f.count]
	title_len := int(win32.GetWindowTextW(hwnd, raw_data(c.title[:]), 256))
	if title_len <= 0 {
		return win32.BOOL(1)
	}
	if !u16_contains_ascii_ci(c.title[:title_len], "Notepad") {
		return win32.BOOL(1)
	}

	c.hwnd = hwnd
	c.title_len = title_len
	c.class_len = int(win32.GetClassNameW(hwnd, raw_data(c.class[:]), 128))

	rect: win32.RECT
	if !win32.GetWindowRect(hwnd, &rect) {
		return win32.BOOL(1)
	}
	c.width = int(rect.right - rect.left)
	c.height = int(rect.bottom - rect.top)
	c.minimized = bool(win32.IsIconic(hwnd))
	f.count += 1
	return win32.BOOL(1)
}

find_notepad_windows :: proc(f: ^Finder) {
	f.count = 0
	_ = win32.EnumWindows(enum_windows_cb, win32.LPARAM(uintptr(f)))
}

Input_Finder :: struct {
	hwnd: win32.HWND,
}

enum_input_cb :: proc "system" (hwnd: win32.HWND, lparam: win32.LPARAM) -> win32.BOOL {
	context = runtime.default_context()
	f := cast(^Input_Finder)uintptr(lparam)
	class: [128]u16
	n := int(win32.GetClassNameW(hwnd, raw_data(class[:]), 128))
	if n > 0 {
		name := class[:n]
		if u16_contains_ascii_ci(name, "RichEdit") || u16_contains_ascii_ci(name, "Edit") {
			f.hwnd = hwnd
			return win32.BOOL(0)
		}
	}
	return win32.BOOL(1)
}

find_text_input :: proc(parent: win32.HWND) -> win32.HWND {
	f: Input_Finder
	_ = win32.EnumChildWindows(parent, enum_input_cb, win32.LPARAM(uintptr(&f)))
	return f.hwnd
}

select_candidate :: proc(f: ^Finder) -> int {
	best := -1
	best_area := 0

	for pass in 0 ..< 3 {
		for i in 0 ..< f.count {
			c := &f.items[i]
			area := c.width * c.height
			ok := false
			switch pass {
			case 0:
				ok = !c.minimized && c.width >= 300 && c.height >= 200
			case 1:
				ok = !c.minimized
			case 2:
				ok = true
			}
			if ok && area > best_area {
				best = i
				best_area = area
			}
		}
		if best >= 0 {
			return best
		}
	}
	return -1
}

candidate_name :: proc(c: ^Candidate, title_buf: []u8, class_buf: []u8) -> (title: string, class: string) {
	return win32.utf16_to_utf8_buf(title_buf, c.title[:c.title_len]),
	       win32.utf16_to_utf8_buf(class_buf, c.class[:c.class_len])
}

launch_notepad :: proc() -> (process: win32.HANDLE, pid: u32, ok: bool) {
	si: win32.STARTUPINFOW
	si.cb = u32(size_of(win32.STARTUPINFOW))
	pi: win32.PROCESS_INFORMATION
	if !win32.CreateProcessW(nil, win32.L("notepad.exe"), nil, nil, win32.BOOL(0), 0, nil, nil, &si, &pi) {
		return nil, 0, false
	}
	_ = win32.CloseHandle(pi.hThread)
	return pi.hProcess, u32(pi.dwProcessId), true
}

create_d3d_device :: proc() -> (device: ^d3d11.IDevice, ctx: ^d3d11.IDeviceContext, level: d3d11.FEATURE_LEVEL, driver: d3d11.DRIVER_TYPE, hr: dxgi.HRESULT) {
	levels := [3]d3d11.FEATURE_LEVEL{d3d11.FEATURE_LEVEL._11_0, d3d11.FEATURE_LEVEL._10_1, d3d11.FEATURE_LEVEL._10_0}
	drivers := [2]d3d11.DRIVER_TYPE{.HARDWARE, .WARP}
	for d in drivers {
		hr = d3d11.CreateDevice(
			nil,
			d,
			nil,
			d3d11.CREATE_DEVICE_FLAGS{.BGRA_SUPPORT},
			&levels[0],
			u32(len(levels)),
			d3d11.SDK_VERSION,
			&device,
			&level,
			&ctx,
		)
		if hr_ok(hr) {
			return device, ctx, level, d, hr
		}
	}
	return nil, nil, {}, .HARDWARE, hr
}

ensure_staging :: proc(p: ^Probe, desc: d3d11.TEXTURE2D_DESC) -> dxgi.HRESULT {
	if p.staging != nil && p.staging_w == desc.Width && p.staging_h == desc.Height {
		return 0
	}
	com_release(rawptr(p.staging))
	p.staging = nil

	staging_desc := d3d11.TEXTURE2D_DESC{
		Width          = desc.Width,
		Height         = desc.Height,
		MipLevels      = 1,
		ArraySize      = 1,
		Format         = desc.Format,
		SampleDesc     = desc.SampleDesc,
		Usage          = .STAGING,
		BindFlags      = {},
		CPUAccessFlags = {.READ},
		MiscFlags      = {},
	}

	hr := p.device->CreateTexture2D(&staging_desc, nil, &p.staging)
	if hr_ok(hr) {
		p.staging_w = desc.Width
		p.staging_h = desc.Height
	}
	return hr
}

ensure_buffer :: proc(p: ^Probe, width, height: int) {
	if width <= 0 || height <= 0 {
		return
	}
	if p.buffer != nil && p.buf_w == width && p.buf_h == height {
		return
	}
	if p.buffer != nil {
		delete(p.buffer)
	}
	p.buffer = make([]u8, width * height * 4)
	p.buf_w = width
	p.buf_h = height
}

copy_frame :: proc(p: ^Probe, frame: ^IDirect3D11CaptureFrame, copy_ms: ^f64) -> bool {
	content: SizeInt32
	err := frame->get_ContentSize(&content)
	if !hr_ok(err) {
		note_failure(p, "frame.get_ContentSize", err)
		return false
	}

	raw_surface: rawptr
	err = frame->get_Surface(&raw_surface)
	if !hr_ok(err) || raw_surface == nil {
		note_failure(p, "frame.get_Surface", err)
		return false
	}
	defer com_release(raw_surface)

	raw_access, qi_hr := com_query(raw_surface, IID_IDirect3DDxgiInterfaceAccess)
	if !hr_ok(qi_hr) || raw_access == nil {
		note_failure(p, "surface.QueryInterface(IDirect3DDxgiInterfaceAccess)", qi_hr)
		return false
	}
	access := cast(^IDirect3DDxgiInterfaceAccess)raw_access
	defer com_release(raw_access)

	raw_texture: rawptr
	err = access->GetInterface(d3d11.ITexture2D_UUID, &raw_texture)
	if !hr_ok(err) || raw_texture == nil {
		note_failure(p, "DxgiInterfaceAccess.GetInterface(ID3D11Texture2D)", err)
		return false
	}
	texture := cast(^d3d11.ITexture2D)raw_texture
	defer com_release(raw_texture)

	desc: d3d11.TEXTURE2D_DESC
	texture->GetDesc(&desc)

	if p.tex_w == 0 {
		p.tex_w = int(desc.Width)
		p.tex_h = int(desc.Height)
	}

	buf_w := int(content.Width)
	buf_h := int(content.Height)
	if buf_w <= 0 || buf_h <= 0 {
		buf_w = int(desc.Width)
		buf_h = int(desc.Height)
	}
	if buf_w <= 0 || buf_h <= 0 {
		fmt.eprintln("  FAIL frame has invalid content and texture size")
		return false
	}

	copy_w := min(buf_w, int(desc.Width))
	copy_h := min(buf_h, int(desc.Height))
	if copy_w <= 0 || copy_h <= 0 {
		return false
	}

	ensure_buffer(p, buf_w, buf_h)
	if p.buffer == nil {
		return false
	}
	p.content_w = buf_w
	p.content_h = buf_h

	err = ensure_staging(p, desc)
	if !hr_ok(err) {
		note_failure(p, "CreateTexture2D(staging)", err)
		return false
	}

	p.ctx->CopyResource(cast(^d3d11.IResource)p.staging, cast(^d3d11.IResource)texture)

	mapped: d3d11.MAPPED_SUBRESOURCE
	err = p.ctx->Map(cast(^d3d11.IResource)p.staging, 0, .READ, d3d11.MAP_FLAGS{}, &mapped)
	if !hr_ok(err) {
		note_failure(p, "Map(staging)", err)
		return false
	}
	defer p.ctx->Unmap(cast(^d3d11.IResource)p.staging, 0)

	row_bytes := copy_w * 4
	if int(mapped.RowPitch) < row_bytes {
		fmt.eprintfln("  FAIL mapped RowPitch %d < row bytes %d", mapped.RowPitch, row_bytes)
		return false
	}

	start := time.tick_now()
	for y in 0 ..< copy_h {
		dst := rawptr(uintptr(raw_data(p.buffer)) + uintptr(y * buf_w * 4))
		src := rawptr(uintptr(mapped.pData) + uintptr(y * int(mapped.RowPitch)))
		mem.copy(dst, src, row_bytes)
	}
	copy_ms^ += time.duration_milliseconds(time.tick_diff(start, time.tick_now()))
	return true
}

compute_stats :: proc(bgra: []u8, width, height: int, threshold: u8) -> PixelStats {
	stats: PixelStats
	stats.pixels = width * height
	if stats.pixels <= 0 || len(bgra) < stats.pixels * 4 {
		return stats
	}
	sum_r, sum_g, sum_b: u64
	for i in 0 ..< stats.pixels {
		b := bgra[i * 4 + 0]
		g := bgra[i * 4 + 1]
		r := bgra[i * 4 + 2]
		sum_r += u64(r)
		sum_g += u64(g)
		sum_b += u64(b)
		m := max(r, max(g, b))
		if m > stats.max_channel {
			stats.max_channel = m
		}
		if r > threshold || g > threshold || b > threshold {
			stats.non_black += 1
		}
		if r == 0 && g == 0 && b == 0 {
			stats.near_black += 1
		}
	}
	n := f64(stats.pixels)
	stats.avg_r = f64(sum_r) / n
	stats.avg_g = f64(sum_g) / n
	stats.avg_b = f64(sum_b) / n
	return stats
}

put_u16_le :: proc(buf: []u8, off: int, v: u16) {
	buf[off + 0] = u8(v)
	buf[off + 1] = u8(v >> 8)
}

put_u32_le :: proc(buf: []u8, off: int, v: u32) {
	buf[off + 0] = u8(v)
	buf[off + 1] = u8(v >> 8)
	buf[off + 2] = u8(v >> 16)
	buf[off + 3] = u8(v >> 24)
}

write_bmp24 :: proc(path: string, bgra: []u8, width, height: int) -> bool {
	if width <= 0 || height <= 0 {
		return false
	}
	row_bytes := width * 3
	padded := ((row_bytes + 3) / 4) * 4
	file_size := 54 + padded * height
	buf := make([]u8, file_size)
	defer delete(buf)

	buf[0] = 'B'
	buf[1] = 'M'
	put_u32_le(buf, 2, u32(file_size))
	put_u32_le(buf, 6, 0)
	put_u32_le(buf, 10, 54)
	put_u32_le(buf, 14, 40)
	put_u32_le(buf, 18, u32(width))
	put_u32_le(buf, 22, u32(height))
	put_u16_le(buf, 26, 1)
	put_u16_le(buf, 28, 24)
	put_u32_le(buf, 30, 0)
	put_u32_le(buf, 34, u32(padded * height))
	put_u32_le(buf, 38, 2835)
	put_u32_le(buf, 42, 2835)
	put_u32_le(buf, 46, 0)
	put_u32_le(buf, 50, 0)

	for y in 0 ..< height {
		src_row := (height - 1 - y) * width * 4
		dst_row := 54 + y * padded
		for x in 0 ..< width {
			src := src_row + x * 4
			dst := dst_row + x * 3
			buf[dst + 0] = bgra[src + 0]
			buf[dst + 1] = bgra[src + 1]
			buf[dst + 2] = bgra[src + 2]
		}
	}
	return os.write_entire_file(path, buf)
}

ensure_build_dir :: proc() -> bool {
	if os.exists(".build") {
		return true
	}
	if err := os.make_directory(".build"); err != nil {
		fmt.eprintfln("cannot create .build: %v", err)
		return false
	}
	return true
}

release_probe :: proc(p: ^Probe) {
	com_release(rawptr(p.session))
	com_release(rawptr(p.pool))
	com_release(rawptr(p.item))
	com_release(p.winrt_device)
	com_release(rawptr(p.staging))
	com_release(rawptr(p.ctx))
	com_release(rawptr(p.device))
	p.session = nil
	p.pool = nil
	p.item = nil
	p.winrt_device = nil
	p.staging = nil
	p.ctx = nil
	p.device = nil
	if p.buffer != nil {
		delete(p.buffer)
		p.buffer = nil
	}
}

close_launched_notepad :: proc(hwnd: win32.HWND, process: win32.HANDLE, pid: u32) {
	if process == nil {
		return
	}
	fmt.println("closing launched notepad.exe")
	if hwnd != nil {
		_ = win32.PostMessageW(hwnd, WM_CLOSE, 0, 0)
	}
	if win32.WaitForSingleObject(process, 3000) == win32.WAIT_TIMEOUT {
		fmt.println("notepad did not exit, terminating")
		_ = win32.TerminateProcess(process, 0)
		_ = win32.WaitForSingleObject(process, 1000)
	}
	_ = win32.CloseHandle(process)
	fmt.printfln("closed probe-launched notepad pid=%d", pid)
}

abort_probe :: proc(p: ^Probe, hwnd: win32.HWND, process: win32.HANDLE, pid: u32) {
	release_probe(p)
	close_launched_notepad(hwnd, process, pid)
	os.exit(1)
}

FRAME_TARGET_MS :: 2000
POLL_INTERVAL :: 5 * time.Millisecond
BMP_PATH :: ".build/wgc-probe.bmp"

main :: proc() {
	fmt.println("wgc_probe: Windows Graphics Capture top-level window probe")

	dpi_ok := win32.SetProcessDpiAwarenessContext(win32.DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2)
	fmt.printfln("dpi awareness (per-monitor v2): %v", bool(dpi_ok))

	if !ensure_build_dir() {
		os.exit(1)
	}

	ro_hr := RoInitialize(RO_INIT_MULTITHREADED)
	fmt.printfln("RoInitialize(MULTITHREADED): %s (%v)", hr_hex(ro_hr), ro_hr == 0 ? "S_OK" : "S_FALSE/already")
	if !hr_ok(ro_hr) {
		fmt.eprintfln("RoInitialize failed")
		os.exit(1)
	}
	defer RoUninitialize()

	finder: Finder
	find_notepad_windows(&finder)
	fmt.printfln("notepad windows found before launch: %d", finder.count)

	launched_process: win32.HANDLE
	launched_pid: u32

	if finder.count == 0 {
		fmt.println("no Notepad window, launching notepad.exe")
		process, pid, ok := launch_notepad()
		if !ok {
			fmt.eprintln("CreateProcessW(notepad.exe) failed")
			os.exit(1)
		}
		launched_process = process
		launched_pid = pid
		fmt.printfln("launched notepad.exe pid=%d", pid)
		for _ in 0 ..< 100 {
			time.sleep(100 * time.Millisecond)
			find_notepad_windows(&finder)
			if finder.count > 0 {
				break
			}
		}
	}
	if finder.count == 0 {
		fmt.eprintln("no visible top-level window with a title containing Notepad")
		close_launched_notepad(nil, launched_process, launched_pid)
		os.exit(1)
	}

	index := select_candidate(&finder)
	if index < 0 {
		fmt.eprintln("no usable Notepad window")
		close_launched_notepad(nil, launched_process, launched_pid)
		os.exit(1)
	}
	target := &finder.items[index]
	title_buf: [512]u8
	class_buf: [256]u8
	title, class := candidate_name(target, title_buf[:], class_buf[:])

	if target.minimized {
		fmt.println("target window is minimized, restoring")
		_ = win32.ShowWindow(target.hwnd, win32.SW_RESTORE)
		time.sleep(400 * time.Millisecond)
		rect: win32.RECT
		if win32.GetWindowRect(target.hwnd, &rect) {
			target.width = int(rect.right - rect.left)
			target.height = int(rect.bottom - rect.top)
		}
	}

	fmt.printfln(
		"target window: hwnd=%p title=%q class=%q rect=%dx%d minimized=%v",
		rawptr(target.hwnd),
		title,
		class,
		target.width,
		target.height,
		target.minimized,
	)

	probe: Probe

	device, ctx, level, driver, dev_hr := create_d3d_device()
	if !hr_ok(dev_hr) {
		fmt.eprintfln("D3D11CreateDevice failed: %s", hr_hex(dev_hr))
		abort_probe(&probe, target.hwnd, launched_process, launched_pid)
	}
	probe.device = device
	probe.ctx = ctx
	fmt.printfln("d3d11 device: driver=%v feature_level=%v hr=%s", driver, level, hr_hex(dev_hr))

	raw_dxgi_device, qi_hr := com_query(rawptr(device), dxgi.IDevice_UUID)
	if !hr_ok(qi_hr) || raw_dxgi_device == nil {
		note_failure(&probe, "QueryInterface(IDXGIDevice)", qi_hr)
		abort_probe(&probe, target.hwnd, launched_process, launched_pid)
	}
	dxgi_device := cast(^dxgi.IDevice)raw_dxgi_device

	device_hr := CreateDirect3D11DeviceFromDXGIDevice(dxgi_device, &probe.winrt_device)
	com_release(raw_dxgi_device)
	if !hr_ok(device_hr) || probe.winrt_device == nil {
		note_failure(&probe, "CreateDirect3D11DeviceFromDXGIDevice", device_hr)
		abort_probe(&probe, target.hwnd, launched_process, launched_pid)
	}
	fmt.println("winrt IDirect3DDevice: ok")

	interop, interop_hr := activate_factory(
		win32.L("Windows.Graphics.Capture.GraphicsCaptureItem"),
		IID_IGraphicsCaptureItemInterop,
	)
	if !hr_ok(interop_hr) || interop == nil {
		note_failure(&probe, "RoGetActivationFactory(GraphicsCaptureItem, IGraphicsCaptureItemInterop)", interop_hr)
		abort_probe(&probe, target.hwnd, launched_process, launched_pid)
	}
	interop_iface := cast(^IGraphicsCaptureItemInterop)interop
	raw_item: rawptr
	item_hr := interop_iface->CreateForWindow(target.hwnd, IID_IGraphicsCaptureItem, &raw_item)
	com_release(interop)
	if !hr_ok(item_hr) || raw_item == nil {
		note_failure(&probe, "IGraphicsCaptureItemInterop.CreateForWindow", item_hr)
		abort_probe(&probe, target.hwnd, launched_process, launched_pid)
	}
	probe.item = cast(^IGraphicsCaptureItem)raw_item

	item_size: SizeInt32
	item_size_hr := probe.item->get_Size(&item_size)
	if !hr_ok(item_size_hr) {
		note_failure(&probe, "item.get_Size", item_size_hr)
	}
	name_hstr: HSTRING
	name_hr := probe.item->get_DisplayName(&name_hstr)
	name_buf: [512]u8
	display_name := ""
	if hr_ok(name_hr) {
		display_name = hstring_to_string(name_hstr, name_buf[:])
		_ = WindowsDeleteString(name_hstr)
	}
	fmt.printfln("item: size=%dx%d display_name=%q", item_size.Width, item_size.Height, display_name)

	pool_class := win32.L("Windows.Graphics.Capture.Direct3D11CaptureFramePool")
	size_bits := u64(u32(item_size.Width)) | (u64(u32(item_size.Height)) << 32)

	raw_statics2, statics2_hr := activate_factory(pool_class, IID_IDirect3D11CaptureFramePoolStatics2)
	create_hr: dxgi.HRESULT = -1
	used_free_threaded := false
	force_fallback := len(os.args) > 1 && os.args[1] == "fallback"
	if force_fallback {
		fmt.println("frame pool: skipping CreateFreeThreaded (fallback requested)")
		com_release(raw_statics2)
	} else if hr_ok(statics2_hr) && raw_statics2 != nil {
		statics2 := cast(^IDirect3D11CaptureFramePoolStatics2)raw_statics2
		raw_pool: rawptr
		// WinRT passes SizeInt32 as one 8-byte aggregate; a u64 keeps the ABI obvious.
		create_hr = statics2->CreateFreeThreaded(probe.winrt_device, PIXEL_FORMAT_B8G8R8A8_UINT_NORMALIZED, 2, size_bits, &raw_pool)
		com_release(raw_statics2)
		if hr_ok(create_hr) && raw_pool != nil {
			probe.pool = cast(^IDirect3D11CaptureFramePool)raw_pool
			used_free_threaded = true
			fmt.println("frame pool: CreateFreeThreaded ok (2 buffers, B8G8R8A8UIntNormalized)")
		} else {
			note_failure(&probe, "IDirect3D11CaptureFramePoolStatics2::CreateFreeThreaded", create_hr)
		}
	} else {
		note_failure(&probe, "RoGetActivationFactory(Direct3D11CaptureFramePool, Statics2)", statics2_hr)
	}

	if probe.pool == nil {
		raw_statics, statics_hr := activate_factory(pool_class, IID_IDirect3D11CaptureFramePoolStatics)
		if !hr_ok(statics_hr) || raw_statics == nil {
			note_failure(&probe, "RoGetActivationFactory(Direct3D11CaptureFramePool, Statics)", statics_hr)
		} else {
			statics := cast(^IDirect3D11CaptureFramePoolStatics)raw_statics
			raw_pool: rawptr
			fallback_hr := statics->Create(probe.winrt_device, PIXEL_FORMAT_B8G8R8A8_UINT_NORMALIZED, 2, size_bits, &raw_pool)
			com_release(raw_statics)
			if hr_ok(fallback_hr) && raw_pool != nil {
				probe.pool = cast(^IDirect3D11CaptureFramePool)raw_pool
				fmt.printfln("frame pool: fallback Create ok (no DispatcherQueue; hr=%s)", hr_hex(fallback_hr))
			} else {
				note_failure(&probe, "IDirect3D11CaptureFramePoolStatics::Create", fallback_hr)
			}
		}
	}

	if probe.pool == nil {
		fmt.eprintln("could not create a Direct3D11CaptureFramePool")
		abort_probe(&probe, target.hwnd, launched_process, launched_pid)
	}

	raw_session: rawptr
	session_hr := probe.pool->CreateCaptureSession(probe.item, cast(^^IGraphicsCaptureSession)&raw_session)
	if !hr_ok(session_hr) || raw_session == nil {
		note_failure(&probe, "frame_pool.CreateCaptureSession", session_hr)
		abort_probe(&probe, target.hwnd, launched_process, launched_pid)
	}
	probe.session = cast(^IGraphicsCaptureSession)raw_session

	raw_session2, session2_hr := com_query(rawptr(probe.session), IID_IGraphicsCaptureSession2)
	if hr_ok(session2_hr) && raw_session2 != nil {
		session2 := cast(^IGraphicsCaptureSession2)raw_session2
		cursor_hr := session2->put_IsCursorCaptureEnabled(1)
		if hr_ok(cursor_hr) {
			fmt.println("session: cursor capture enabled (IGraphicsCaptureSession2)")
		} else {
			note_failure(&probe, "IGraphicsCaptureSession2::put_IsCursorCaptureEnabled", cursor_hr)
		}
		com_release(raw_session2)
	} else {
		note_failure(&probe, "QueryInterface(IGraphicsCaptureSession2)", session2_hr)
	}

	raw_session3, session3_hr := com_query(rawptr(probe.session), IID_IGraphicsCaptureSession3)
	if hr_ok(session3_hr) && raw_session3 != nil {
		session3 := cast(^IGraphicsCaptureSession3)raw_session3
		border_hr := session3->put_IsBorderRequired(0)
		if hr_ok(border_hr) {
			fmt.println("session: border disabled (IGraphicsCaptureSession3)")
		} else {
			note_failure(&probe, "IGraphicsCaptureSession3::put_IsBorderRequired", border_hr)
		}
		com_release(raw_session3)
	} else {
		note_failure(&probe, "QueryInterface(IGraphicsCaptureSession3)", session3_hr)
	}

	start_hr := probe.session->StartCapture()
	if !hr_ok(start_hr) {
		note_failure(&probe, "IGraphicsCaptureSession::StartCapture", start_hr)
		abort_probe(&probe, target.hwnd, launched_process, launched_pid)
	}
	fmt.println("StartCapture: ok, polling for frames")

	stimulus_hwnd: win32.HWND
	if launched_process != nil {
		stimulus_hwnd = find_text_input(target.hwnd)
		if stimulus_hwnd != nil {
			fmt.printfln("stimulus: repainting child hwnd=%p to exercise sustained frame delivery", rawptr(stimulus_hwnd))
		}
	}
	last_stimulus := time.tick_now()
	stimulus_count := 0

	start := time.tick_now()
	first_frame_at: time.Tick
	frames := 0
	polls := 0
	no_frame_polls := 0
	copy_errors := 0
	copy_ms_total: f64 = 0
	bmp_written := false
	bmp_frame := 0
	saved_stats: PixelStats
	saved_dims := [2]int{}
	first_stats: PixelStats
	first_stats_valid := false

	for {
		elapsed := time.tick_diff(start, time.tick_now())
		if elapsed >= FRAME_TARGET_MS * time.Millisecond {
			break
		}

		polls += 1
		frame: ^IDirect3D11CaptureFrame
		hr := probe.pool->TryGetNextFrame(&frame)
		if !hr_ok(hr) {
			no_frame_polls += 1
			if u32(hr) != 0x80004005 {
				fmt.eprintfln("TryGetNextFrame hr=%s", hr_hex(hr))
			}
		} else if frame == nil {
			no_frame_polls += 1
		} else {
			frames += 1
			if frames == 1 {
				first_frame_at = time.tick_now()
			}
			copy_ms: f64 = 0
			ok := copy_frame(&probe, frame, &copy_ms)
			copy_ms_total += copy_ms

			if ok && frames <= 3 {
				stats := compute_stats(probe.buffer, probe.buf_w, probe.buf_h, 8)
				if frames == 1 {
					first_stats = stats
					first_stats_valid = true
				}
				ratio := f64(stats.non_black) / f64(stats.pixels) * 100.0
				fmt.printfln(
					"frame %d: texture=%dx%d content=%dx%d nonblack=%.2f%% avg_rgb=%.1f/%.1f/%.1f max=%d copy_ms=%.3f",
					frames,
					probe.tex_w,
					probe.tex_h,
					probe.content_w,
					probe.content_h,
					ratio,
					stats.avg_r,
					stats.avg_g,
					stats.avg_b,
					stats.max_channel,
					copy_ms,
				)

				if stats.non_black > 0 && (!bmp_written || saved_stats.non_black == 0) {
					if write_bmp24(BMP_PATH, probe.buffer, probe.buf_w, probe.buf_h) {
						bmp_written = true
						bmp_frame = frames
						saved_stats = stats
						saved_dims = {probe.buf_w, probe.buf_h}
						fmt.printfln("wrote first non-black frame to %s", BMP_PATH)
					} else {
						fmt.eprintfln("failed to write %s", BMP_PATH)
					}
				}
			} else if ok && !bmp_written && frames <= 10 {
				stats := compute_stats(probe.buffer, probe.buf_w, probe.buf_h, 8)
				if stats.non_black > 0 {
					if write_bmp24(BMP_PATH, probe.buffer, probe.buf_w, probe.buf_h) {
						bmp_written = true
						bmp_frame = frames
						saved_stats = stats
						saved_dims = {probe.buf_w, probe.buf_h}
						fmt.printfln("wrote frame %d to %s", frames, BMP_PATH)
					}
				}
			}

			if !ok {
				copy_errors += 1
			}
			com_release(rawptr(frame))
		}

		time.sleep(POLL_INTERVAL)

		if stimulus_hwnd != nil {
			now := time.tick_now()
			if time.tick_diff(last_stimulus, now) >= STIMULUS_INTERVAL {
				last_stimulus = now
				_ = win32.RedrawWindow(stimulus_hwnd, nil, nil, win32.RedrawWindowFlags(0x0001 | 0x0100))
				stimulus_count += 1
			}
		}
	}

	elapsed_ms := time.duration_milliseconds(time.tick_diff(start, time.tick_now()))
	first_ms := f64(0)
	if frames > 0 {
		first_ms = time.duration_milliseconds(time.tick_diff(start, first_frame_at))
	}
	fps := 0.0
	if elapsed_ms > 0 {
		fps = f64(frames) / (elapsed_ms / 1000.0)
	}

	if !bmp_written && frames > 0 && probe.buffer != nil {
		if write_bmp24(BMP_PATH, probe.buffer, probe.buf_w, probe.buf_h) {
			bmp_written = true
			bmp_frame = frames
			saved_stats = compute_stats(probe.buffer, probe.buf_w, probe.buf_h, 8)
			saved_dims = {probe.buf_w, probe.buf_h}
			fmt.printfln("no non-black frame; wrote last frame to %s for inspection", BMP_PATH)
		}
	}

	fmt.println()
	fmt.println("---- summary ----")
	fmt.printfln("item_size: %dx%d", item_size.Width, item_size.Height)
	fmt.printfln("texture_size: %dx%d", probe.tex_w, probe.tex_h)
	fmt.printfln("content_size: %dx%d", probe.content_w, probe.content_h)
	fmt.printfln("frames_received: %d", frames)
	fmt.printfln("polls: %d (no_frame=%d)", polls, no_frame_polls)
	fmt.printfln("stimulus_repaints: %d", stimulus_count)
	fmt.printfln("copy_errors: %d", copy_errors)
	fmt.printfln("elapsed_ms: %.3f", elapsed_ms)
	fmt.printfln("first_frame_ms: %.3f", first_ms)
	fmt.printfln("avg_fps: %.3f", fps)
	fmt.printfln("free_threaded_pool: %v", used_free_threaded)
	fmt.printfln("copy_ms_total: %.3f", copy_ms_total)
	if bmp_written {
		ratio := 0.0
		if saved_stats.pixels > 0 {
			ratio = f64(saved_stats.non_black) / f64(saved_stats.pixels) * 100.0
		}
		fmt.printfln("bmp: %s (%dx%d, 24-bit, from frame %d)", BMP_PATH, saved_dims[0], saved_dims[1], bmp_frame)
		fmt.printfln(
			"bmp_nonblack: %d/%d = %.2f%% (threshold >8), avg_rgb=%.1f/%.1f/%.1f max_channel=%d",
			saved_stats.non_black,
			saved_stats.pixels,
			ratio,
			saved_stats.avg_r,
			saved_stats.avg_g,
			saved_stats.avg_b,
			saved_stats.max_channel,
		)
	} else {
		fmt.println("bmp: none written")
	}
	if first_stats_valid {
		ratio := f64(first_stats.non_black) / f64(first_stats.pixels) * 100.0
		fmt.printfln("first_frame_nonblack: %.2f%%", ratio)
	}
	if probe.failure_count > 0 {
		fmt.println("failures:")
		for i in 0 ..< probe.failure_count {
			fmt.printfln("  %s: %s", probe.failures[i].label, hr_hex(probe.failures[i].hr))
		}
	} else {
		fmt.println("failures: none")
	}
	fmt.println("-----------------")

	release_probe(&probe)
	close_launched_notepad(target.hwnd, launched_process, launched_pid)

	fmt.println("done")
}
