package recorder

import "core:fmt"
import "core:mem"
import "core:time"

import win32 "core:sys/windows"

import d3d11 "vendor:directx/d3d11"
import dxgi "vendor:directx/dxgi"

foreign import user32 "system:user32.lib"
foreign import kernel32 "system:kernel32.lib"

@(default_calling_convention = "system")
foreign user32 {
	OpenInputDesktop :: proc(flags: u32, inherit: win32.BOOL, desired_access: u32) -> win32.HDESK ---
	SetThreadDesktop :: proc(desktop: win32.HDESK) -> win32.BOOL ---
	CloseDesktop :: proc(desktop: win32.HDESK) -> win32.BOOL ---
}

@(default_calling_convention = "system")
foreign kernel32 {
	SetThreadExecutionState :: proc(flags: u32) -> u32 ---
}

ES_CONTINUOUS       :: 0x80000000
ES_DISPLAY_REQUIRED :: 0x00000002
ES_SYSTEM_REQUIRED  :: 0x00000001
SC_MONITORPOWER     :: 0xF170
WM_SYSCOMMAND       :: 0x0112

Capture :: struct {
	factory:     ^dxgi.IFactory1,
	adapter:     ^dxgi.IAdapter1,
	output1:     ^dxgi.IOutput1,
	device:      ^d3d11.IDevice,
	ctx:         ^d3d11.IDeviceContext,
	duplication: ^dxgi.IOutputDuplication,
	staging:     ^d3d11.ITexture2D,
	width:       int,
	height:      int,
	frame_bytes: int,
	buffer:      []u8,
	timeouts:    int,
	has_frame:   bool,
}

hr_ok :: proc(hr: dxgi.HRESULT) -> bool {
	return hr >= 0
}

com_query :: proc(obj: rawptr, iid: ^dxgi.IID) -> (rawptr, dxgi.HRESULT) {
	out: rawptr
	hr := (cast(^dxgi.IUnknown)obj)->QueryInterface(iid, &out)
	return out, hr
}

com_release :: proc(obj: rawptr) {
	if obj != nil {
		_ = (cast(^dxgi.IUnknown)obj)->Release()
	}
}

capture_release_device :: proc(c: ^Capture) {
	com_release(rawptr(c.staging))
	com_release(rawptr(c.duplication))
	com_release(rawptr(c.ctx))
	com_release(rawptr(c.device))
	com_release(rawptr(c.output1))
	com_release(rawptr(c.adapter))
	com_release(rawptr(c.factory))
	c.staging = nil
	c.duplication = nil
	c.ctx = nil
	c.device = nil
	c.output1 = nil
	c.adapter = nil
	c.factory = nil
}

capture_create_device :: proc(c: ^Capture) -> string {
	levels := [3]d3d11.FEATURE_LEVEL{._11_0, ._10_1, ._10_0}
	level: d3d11.FEATURE_LEVEL
	hr := d3d11.CreateDevice(
		cast(^dxgi.IAdapter)c.adapter,
		.UNKNOWN,
		nil,
		d3d11.CREATE_DEVICE_FLAGS{.BGRA_SUPPORT},
		&levels[0],
		u32(len(levels)),
		d3d11.SDK_VERSION,
		&c.device,
		&level,
		&c.ctx,
	)
	if !hr_ok(hr) {
		return fmt.tprintf("D3D11CreateDevice: 0x%x", u32(hr))
	}
	return ""
}

capture_create_duplication :: proc(c: ^Capture) -> string {
	c.duplication = nil
	hr := c.output1->DuplicateOutput(cast(^dxgi.IUnknown)c.device, &c.duplication)
	if hr_ok(hr) {
		return ""
	}
	first_hr := hr

	raw_output5, qi_hr := com_query(rawptr(c.output1), dxgi.IOutput5_UUID)
	if !hr_ok(qi_hr) {
		return fmt.tprintf("DuplicateOutput: 0x%x", u32(first_hr))
	}
	output5 := cast(^dxgi.IOutput5)raw_output5
	defer com_release(raw_output5)

	formats := [1]dxgi.FORMAT{.B8G8R8A8_UNORM}
	hr = output5->DuplicateOutput1(
		cast(^dxgi.IUnknown)c.device,
		0,
		u32(len(formats)),
		&formats[0],
		&c.duplication,
	)
	if !hr_ok(hr) {
		return fmt.tprintf("DuplicateOutput: 0x%x; DuplicateOutput1: 0x%x", u32(first_hr), u32(hr))
	}
	return ""
}

capture_attach_input_desktop :: proc() -> string {
	desktop := OpenInputDesktop(0, false, 0x10000000)
	if desktop == nil {
		return fmt.tprintf("OpenInputDesktop: %v", win32.GetLastError())
	}
	if !SetThreadDesktop(desktop) {
		err := win32.GetLastError()
		_ = CloseDesktop(desktop)
		return fmt.tprintf("SetThreadDesktop: %v", err)
	}
	_ = CloseDesktop(desktop)
	return ""
}

capture_wake_display :: proc() {
	_ = win32.SendMessageW(
		win32.HWND(uintptr(0xFFFF)),
		WM_SYSCOMMAND,
		win32.WPARAM(SC_MONITORPOWER),
		win32.LPARAM(-1),
	)
}

capture_open :: proc(c: ^Capture) -> string {
	_ = win32.SetProcessDpiAwarenessContext(win32.DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2)
	if err := capture_attach_input_desktop(); err != "" {
		return err
	}
	_ = SetThreadExecutionState(ES_CONTINUOUS | ES_DISPLAY_REQUIRED | ES_SYSTEM_REQUIRED)
	capture_wake_display()

	raw_factory: rawptr
	hr := dxgi.CreateDXGIFactory1(dxgi.IFactory1_UUID, &raw_factory)
	if !hr_ok(hr) {
		return fmt.tprintf("CreateDXGIFactory1: 0x%x", u32(hr))
	}
	c.factory = cast(^dxgi.IFactory1)raw_factory

	chosen := false
	last_error := "no duplicatable output"

	for ai := u32(0); !chosen; ai += 1 {
		adapter: ^dxgi.IAdapter1
		if !hr_ok(c.factory->EnumAdapters1(ai, &adapter)) {
			break
		}

		for oi := u32(0); ; oi += 1 {
			output: ^dxgi.IOutput
			ohr := adapter->EnumOutputs(oi, &output)
			if ohr == dxgi.ERROR_NOT_FOUND {
				break
			}
			if !hr_ok(ohr) {
				last_error = fmt.tprintf("EnumOutputs: 0x%x", u32(ohr))
				break
			}

			desc: dxgi.OUTPUT_DESC
			_ = output->GetDesc(&desc)
			if !desc.AttachedToDesktop {
				com_release(rawptr(output))
				continue
			}

			raw_output1, qi_hr := com_query(rawptr(output), dxgi.IOutput1_UUID)
			com_release(rawptr(output))
			if !hr_ok(qi_hr) {
				last_error = fmt.tprintf("QueryInterface(IOutput1): 0x%x", u32(qi_hr))
				continue
			}

			c.adapter = adapter
			c.output1 = cast(^dxgi.IOutput1)raw_output1

			if err := capture_create_device(c); err != "" {
				last_error = err
			} else {
				dup_err := capture_create_duplication(c)
				for attempt in 0 ..< 10 {
					if dup_err == "" {
						break
					}
					time.sleep(100 * time.Millisecond)
					capture_wake_display()
					dup_err = capture_create_duplication(c)
				}
				if dup_err == "" {
					chosen = true
					break
				}
				last_error = dup_err
				com_release(rawptr(c.ctx))
				com_release(rawptr(c.device))
				c.ctx = nil
				c.device = nil
			}

			com_release(rawptr(c.output1))
			c.output1 = nil
			c.adapter = nil
		}

		if !chosen {
			com_release(rawptr(adapter))
		}
	}

	if !chosen {
		capture_release_device(c)
		return last_error
	}

	dup_desc: dxgi.OUTDUPL_DESC
	c.duplication->GetDesc(&dup_desc)
	width := int(dup_desc.ModeDesc.Width)
	height := int(dup_desc.ModeDesc.Height)
	#partial switch dup_desc.Rotation {
	case .ROTATE90, .ROTATE270:
		width, height = height, width
	}

	desc: dxgi.OUTPUT_DESC
	_ = c.output1->GetDesc(&desc)
	desktop_width := int(desc.DesktopCoordinates.right - desc.DesktopCoordinates.left)
	desktop_height := int(desc.DesktopCoordinates.bottom - desc.DesktopCoordinates.top)
	if desktop_width > 0 && desktop_height > 0 {
		width, height = desktop_width, desktop_height
	}

	c.width = width
	c.height = height
	c.frame_bytes = width * height * 4
	c.buffer = make([]u8, c.frame_bytes)
	return ""
}

capture_poll :: proc(c: ^Capture, timeout_ms: u32) -> bool {
	if c.duplication == nil {
		return false
	}

	frame_info: dxgi.OUTDUPL_FRAME_INFO
	resource: ^dxgi.IResource
	hr := c.duplication->AcquireNextFrame(timeout_ms, &frame_info, &resource)

	if hr == dxgi.ERROR_WAIT_TIMEOUT {
		c.timeouts += 1
		return false
	}

	if hr == dxgi.ERROR_ACCESS_LOST || hr == dxgi.ERROR_NOT_CURRENTLY_AVAILABLE {
		capture_recreate(c)
		return false
	}

	if !hr_ok(hr) {
		return false
	}
	defer com_release(rawptr(resource))
	defer _ = c.duplication->ReleaseFrame()

	raw_texture, qi_hr := com_query(rawptr(resource), d3d11.ITexture2D_UUID)
	if !hr_ok(qi_hr) {
		return false
	}
	texture := cast(^d3d11.ITexture2D)raw_texture
	defer com_release(raw_texture)

	staging_err := capture_prepare_staging(c, texture)
	if staging_err != "" {
		return false
	}

	c.ctx->CopyResource(cast(^d3d11.IResource)c.staging, cast(^d3d11.IResource)texture)

	mapped: d3d11.MAPPED_SUBRESOURCE
	hr = c.ctx->Map(cast(^d3d11.IResource)c.staging, 0, .READ, {}, &mapped)
	if !hr_ok(hr) {
		return false
	}
	defer c.ctx->Unmap(cast(^d3d11.IResource)c.staging, 0)

	row_bytes := c.width * 4
	if int(mapped.RowPitch) < row_bytes {
		return false
	}
	for y in 0 ..< c.height {
		dst := rawptr(uintptr(raw_data(c.buffer)) + uintptr(y * row_bytes))
		src := rawptr(uintptr(mapped.pData) + uintptr(y * int(mapped.RowPitch)))
		mem.copy(dst, src, row_bytes)
	}
	c.has_frame = true
	return true
}

capture_prepare_staging :: proc(c: ^Capture, texture: ^d3d11.ITexture2D) -> string {
	desc: d3d11.TEXTURE2D_DESC
	texture->GetDesc(&desc)

	if c.staging != nil && c.width == int(desc.Width) && c.height == int(desc.Height) {
		return ""
	}

	com_release(rawptr(c.staging))
	c.staging = nil

	c.width = int(desc.Width)
	c.height = int(desc.Height)
	c.frame_bytes = c.width * c.height * 4
	if c.buffer != nil {
		delete(c.buffer)
	}
	c.buffer = make([]u8, c.frame_bytes)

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

	hr := c.device->CreateTexture2D(&staging_desc, nil, &c.staging)
	if !hr_ok(hr) {
		return fmt.tprintf("CreateTexture2D(staging): 0x%x", u32(hr))
	}
	return ""
}

capture_recreate :: proc(c: ^Capture) -> bool {
	com_release(rawptr(c.duplication))
	c.duplication = nil

	for attempt in 0 ..< 8 {
		if capture_create_duplication(c) == "" {
			return true
		}
		if attempt == 1 {
			com_release(rawptr(c.ctx))
			com_release(rawptr(c.device))
			c.ctx = nil
			c.device = nil
			if capture_create_device(c) != "" {
				return false
			}
		}
	}
	return false
}

capture_buffer :: proc(c: ^Capture) -> []u8 {
	if !c.has_frame {
		return nil
	}
	return c.buffer
}

capture_close :: proc(c: ^Capture) {
	capture_release_device(c)
	_ = SetThreadExecutionState(ES_CONTINUOUS)
	c.has_frame = false
	if c.buffer != nil {
		delete(c.buffer)
		c.buffer = nil
	}
}
