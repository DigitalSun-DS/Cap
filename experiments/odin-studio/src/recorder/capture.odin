package recorder

import "core:fmt"
import "core:math"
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
	DrawIconEx :: proc(
		hdc: win32.HDC,
		x, y: win32.INT,
		hIcon: win32.HICON,
		cx, cy: win32.INT,
		istep: win32.UINT,
		hbrFlickerFree: win32.HBRUSH,
		diFlags: win32.UINT,
	) -> win32.BOOL ---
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

Capture_Backend :: enum u8 {
	DXGI,
	WGC,
}

Capture :: struct {
	backend:       Capture_Backend,
	source:        Source,
	factory:       ^dxgi.IFactory1,
	adapter:       ^dxgi.IAdapter1,
	output1:       ^dxgi.IOutput1,
	device:        ^d3d11.IDevice,
	ctx:           ^d3d11.IDeviceContext,
	duplication:   ^dxgi.IOutputDuplication,
	staging:       ^d3d11.ITexture2D,
	staging_w:     int,
	staging_h:     int,
	display_index: int,
	output_origin: [2]int,
	output_size:   [2]int,
	crop:          Rect,
	fixed_crop:    bool,
	width:         int,
	height:        int,
	frame_bytes:   int,
	buffer:        []u8,
	content:       []u8,
	content_w:     int,
	content_h:     int,
	timeouts:      int,
	has_frame:     bool,
	lost:          bool,
	error:         [512]u8,
	wgc:           Wgc_Capture,
	cursor:        Cursor_Overlay,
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

capture_set_error :: proc(c: ^Capture, message: string) {
	if message == "" {
		return
	}
	n := min(len(message), len(c.error) - 1)
	copy(c.error[:n], message)
	c.error[n] = 0
	c.lost = true
}

capture_error :: proc(c: ^Capture) -> string {
	if c.error[0] == 0 {
		return ""
	}
	return string(cstring(&c.error[0]))
}

capture_content :: proc(c: ^Capture, width, height: int) -> []u8 {
	bytes := width * height * 4
	if len(c.content) < bytes {
		if c.content != nil {
			delete(c.content)
		}
		c.content = make([]u8, bytes)
	}
	c.content_w = width
	c.content_h = height
	return c.content[:bytes]
}

scale_rgba_fit :: proc(src: []u8, src_w, src_h: int, dst: []u8, dst_w, dst_h: int) {
	if src_w <= 0 || src_h <= 0 || dst_w <= 0 || dst_h <= 0 {
		return
	}
	if len(src) < src_w * src_h * 4 || len(dst) < dst_w * dst_h * 4 {
		return
	}
	mem.set(raw_data(dst), 0, dst_w * dst_h * 4)
	scale := min(f32(dst_w) / f32(src_w), f32(dst_h) / f32(src_h))
	out_w := clamp(int(f32(src_w) * scale + 0.5), 1, dst_w)
	out_h := clamp(int(f32(src_h) * scale + 0.5), 1, dst_h)
	offset_x := (dst_w - out_w) / 2
	offset_y := (dst_h - out_h) / 2
	ratio_x := f32(src_w) / f32(out_w)
	ratio_y := f32(src_h) / f32(out_h)

	for y in 0 ..< out_h {
		sample_y := (f32(y) + 0.5) * ratio_y - 0.5
		y0_raw := int(math.floor(sample_y))
		fy := sample_y - f32(y0_raw)
		if y0_raw < 0 {
			fy = 0
		}
		if y0_raw >= src_h - 1 {
			fy = 0
		}
		y0 := clamp(y0_raw, 0, src_h - 1)
		y1 := clamp(y0_raw + 1, 0, src_h - 1)
		for x in 0 ..< out_w {
			sample_x := (f32(x) + 0.5) * ratio_x - 0.5
			x0_raw := int(math.floor(sample_x))
			fx := sample_x - f32(x0_raw)
			if x0_raw < 0 {
				fx = 0
			}
			if x0_raw >= src_w - 1 {
				fx = 0
			}
			x0 := clamp(x0_raw, 0, src_w - 1)
			x1 := clamp(x0_raw + 1, 0, src_w - 1)

			index_00 := (y0 * src_w + x0) * 4
			index_01 := (y0 * src_w + x1) * 4
			index_10 := (y1 * src_w + x0) * 4
			index_11 := (y1 * src_w + x1) * 4
			out := ((offset_y + y) * dst_w + offset_x + x) * 4
			one_minus_x := 1 - fx
			one_minus_y := 1 - fy
			for channel in 0 ..< 4 {
				top := f32(src[index_00 + channel]) * one_minus_x + f32(src[index_01 + channel]) * fx
				bottom := f32(src[index_10 + channel]) * one_minus_x + f32(src[index_11 + channel]) * fx
				value := top * one_minus_y + bottom * fy
				dst[out + channel] = u8(clamp(value, 0, 255))
			}
		}
	}
}

scale_test :: proc() {
	src := []u8{
		255, 0, 0, 255,
		0, 255, 0, 255,
		0, 0, 255, 255,
		255, 255, 255, 255,
	}
	defer delete(src)
	dst := make([]u8, 4 * 8 * 4)
	defer delete(dst)
	scale_rgba_fit(src, 2, 2, dst, 4, 8)
	assert(dst[3] == 0)
	assert(dst[(7 * 4 + 3) * 4 + 3] == 0)
	assert(dst[(4 * 4 + 2) * 4 + 3] > 0)

	wide := make([]u8, 8 * 4 * 4)
	defer delete(wide)
	scale_rgba_fit(src, 2, 2, wide, 8, 4)
	assert(wide[(1 * 8 + 0) * 4 + 3] == 0)
	assert(wide[(1 * 8 + 7) * 4 + 3] == 0)
	assert(wide[(1 * 8 + 2) * 4 + 3] > 0)
	fmt.println("scale-test ok")
}

capture_lost :: proc(c: ^Capture) -> bool {
	return c.lost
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
	c.staging_w = 0
	c.staging_h = 0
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

capture_attach_input_desktop :: proc() {
	desktop := OpenInputDesktop(0, false, 0x10000000)
	if desktop == nil {
		return
	}
	_ = SetThreadDesktop(desktop)
	_ = CloseDesktop(desktop)
}

capture_wake_display :: proc() {
	_ = win32.PostMessageW(
		win32.HWND(uintptr(0xFFFF)),
		WM_SYSCOMMAND,
		win32.WPARAM(SC_MONITORPOWER),
		win32.LPARAM(-1),
	)
}

capture_target_display :: proc(source: Source) -> (index: int, err: string) {
	switch source.kind {
	case .Display:
		infos := list_displays()
		defer free_displays(infos)
		for info in infos {
			if info.index == source.display_index {
				return info.index, ""
			}
		}
		return -1, "the selected display is no longer available"

	case .Area:
		infos := list_displays()
		defer free_displays(infos)
		best := -1
		best_area := 0
		for info in infos {
			if overlap, ok := rect_intersect(source.area, info.rect); ok {
				area := rect_area(overlap)
				if area > best_area {
					best = info.index
					best_area = area
				}
			}
		}
		if best < 0 {
			return -1, "the selected area is not on an attached display"
		}
		return best, ""

	case .Window:
		rect, ok := window_rect(source.window)
		if !ok {
			return -1, "the selected window is not available"
		}
		infos := list_displays()
		defer free_displays(infos)
		best := -1
		best_area := 0
		for info in infos {
			if overlap, ok := rect_intersect(rect, info.rect); ok {
				area := rect_area(overlap)
				if area > best_area {
					best = info.index
					best_area = area
				}
			}
		}
		if best < 0 {
			return -1, "the selected window is not on an attached display"
		}
		return best, ""
	}
	return -1, "unknown capture source"
}

capture_crop_for_source :: proc(c: ^Capture) -> (Rect, string) {
	output := Rect {
		c.output_origin[0],
		c.output_origin[1],
		c.output_size[0],
		c.output_size[1],
	}

	switch c.source.kind {
	case .Display:
		return rect_even({0, 0, output.w, output.h}), ""

	case .Area:
		if overlap, ok := rect_intersect(c.source.area, output); ok {
			crop := rect_even({overlap.x - output.x, overlap.y - output.y, overlap.w, overlap.h})
			if crop.w >= 2 && crop.h >= 2 {
				return crop, ""
			}
		}
		return {}, "the selected area is outside the display"

	case .Window:
		rect, ok := window_rect(c.source.window)
		if !ok {
			return {}, "the selected window was closed"
		}
		if window_is_minimized(c.source.window) {
			return {}, "the selected window is minimized"
		}
		if overlap, ok := rect_intersect(rect, output); ok {
			crop := rect_even({overlap.x - output.x, overlap.y - output.y, overlap.w, overlap.h})
			if crop.w >= 2 && crop.h >= 2 {
				return crop, ""
			}
		}
		return {}, "the selected window is outside the display"
	}

	return {}, "unknown capture source"
}

capture_open_dxgi :: proc(c: ^Capture) -> string {
	display_index, display_err := capture_target_display(c.source)
	if display_err != "" {
		return display_err
	}
	c.display_index = display_index

	factory, factory_err := display_factory()
	if factory_err != "" {
		return factory_err
	}
	c.factory = factory

	attached := 0
	picked := false
	for ai := u32(0); !picked; ai += 1 {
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
				break
			}

			desc: dxgi.OUTPUT_DESC
			_ = output->GetDesc(&desc)
			if !desc.AttachedToDesktop {
				com_release(rawptr(output))
				continue
			}

			if attached != display_index {
				attached += 1
				com_release(rawptr(output))
				continue
			}

			raw_output1, qi_hr := com_query(rawptr(output), dxgi.IOutput1_UUID)
			com_release(rawptr(output))
			if !hr_ok(qi_hr) {
				com_release(rawptr(adapter))
				return fmt.tprintf("QueryInterface(IOutput1): 0x%x", u32(qi_hr))
			}

			c.adapter = adapter
			c.output1 = cast(^dxgi.IOutput1)raw_output1
			c.output_origin = {
				int(desc.DesktopCoordinates.left),
				int(desc.DesktopCoordinates.top),
			}
			c.output_size = {
				int(desc.DesktopCoordinates.right - desc.DesktopCoordinates.left),
				int(desc.DesktopCoordinates.bottom - desc.DesktopCoordinates.top),
			}
			picked = true
			break
		}

		if !picked {
			com_release(rawptr(adapter))
		}
	}

	if !picked {
		capture_release_device(c)
		return "the selected display is not available"
	}

	if err := capture_create_device(c); err != "" {
		capture_release_device(c)
		return err
	}

	dup_err := capture_create_duplication(c)
	for attempt in 0 ..< 10 {
		if dup_err == "" {
			break
		}
		time.sleep(100 * time.Millisecond)
		capture_wake_display()
		dup_err = capture_create_duplication(c)
	}
	if dup_err != "" {
		capture_release_device(c)
		return dup_err
	}

	crop, crop_err := capture_crop_for_source(c)
	if crop_err != "" {
		capture_release_device(c)
		return crop_err
	}
	c.crop = crop
	c.fixed_crop = c.source.kind != .Window
	c.width = crop.w
	c.height = crop.h
	c.frame_bytes = c.width * c.height * 4
	c.buffer = make([]u8, c.frame_bytes)
	c.backend = .DXGI
	cursor_init(&c.cursor)
	return ""
}

capture_open :: proc(c: ^Capture, source: Source) -> string {
	c^ = Capture {
		source  = source,
		backend = .DXGI,
	}
	_ = win32.SetProcessDpiAwarenessContext(win32.DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2)
	capture_attach_input_desktop()
	_ = SetThreadExecutionState(ES_CONTINUOUS | ES_DISPLAY_REQUIRED | ES_SYSTEM_REQUIRED)
	capture_wake_display()

	if source.kind == .Window {
		if !win32.IsWindow(source.window) {
			return "the selected window is not available"
		}
		restore_window(source.window)
		time.sleep(60 * time.Millisecond)
		if source.follow_window {
			if err := wgc_capture_open(c); err != "" {
				return fmt.tprintf("window capture: %s", err)
			}
			c.backend = .WGC
			c.fixed_crop = true
			return ""
		}
	}

	return capture_open_dxgi(c)
}

capture_prepare_staging :: proc(c: ^Capture, texture: ^d3d11.ITexture2D) -> string {
	desc: d3d11.TEXTURE2D_DESC
	texture->GetDesc(&desc)

	if c.staging != nil && c.staging_w == int(desc.Width) && c.staging_h == int(desc.Height) {
		return ""
	}

	com_release(rawptr(c.staging))
	c.staging = nil
	c.staging_w = int(desc.Width)
	c.staging_h = int(desc.Height)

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

capture_poll_dxgi :: proc(c: ^Capture, timeout_ms: u32) -> bool {
	if c.duplication == nil {
		return false
	}

	if !c.fixed_crop {
		crop, err := capture_crop_for_source(c)
		if err != "" {
			capture_set_error(c, err)
			return false
		}
		c.crop = crop
	}

	frame_info: dxgi.OUTDUPL_FRAME_INFO
	resource: ^dxgi.IResource
	hr := c.duplication->AcquireNextFrame(timeout_ms, &frame_info, &resource)

	if hr == dxgi.ERROR_WAIT_TIMEOUT {
		c.timeouts += 1
		return false
	}

	if hr == dxgi.ERROR_ACCESS_LOST || hr == dxgi.ERROR_NOT_CURRENTLY_AVAILABLE {
		if !capture_recreate(c) {
			capture_set_error(c, "capture was lost and could not be restarted")
		}
		return false
	}

	if !hr_ok(hr) {
		capture_set_error(c, fmt.tprintf("AcquireNextFrame: 0x%x", u32(hr)))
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

	if staging_err := capture_prepare_staging(c, texture); staging_err != "" {
		capture_set_error(c, staging_err)
		return false
	}

	c.ctx->CopyResource(cast(^d3d11.IResource)c.staging, cast(^d3d11.IResource)texture)

	mapped: d3d11.MAPPED_SUBRESOURCE
	hr = c.ctx->Map(cast(^d3d11.IResource)c.staging, 0, .READ, {}, &mapped)
	if !hr_ok(hr) {
		capture_set_error(c, fmt.tprintf("Map(staging): 0x%x", u32(hr)))
		return false
	}
	defer c.ctx->Unmap(cast(^d3d11.IResource)c.staging, 0)

	tex_desc: d3d11.TEXTURE2D_DESC
	texture->GetDesc(&tex_desc)
	tex_w := int(tex_desc.Width)
	tex_h := int(tex_desc.Height)
	pitch := int(mapped.RowPitch)

	copy_w := min(c.crop.w, tex_w - c.crop.x)
	copy_h := min(c.crop.h, tex_h - c.crop.y)
	if copy_w <= 0 || copy_h <= 0 {
		capture_set_error(c, "the capture region is outside the captured frame")
		return false
	}
	if pitch < copy_w * 4 {
		capture_set_error(c, "the captured frame has an unexpected row pitch")
		return false
	}

	scaled := c.crop.w != c.width || c.crop.h != c.height
	frame_w := c.crop.w
	frame_h := c.crop.h
	frame := c.buffer
	if scaled {
		frame = capture_content(c, c.crop.w, c.crop.h)
		mem.set(raw_data(frame), 0, len(frame))
	}

	for y in 0 ..< copy_h {
		dst := rawptr(uintptr(raw_data(frame)) + uintptr(y * frame_w * 4))
		src := rawptr(
			uintptr(mapped.pData) +
			uintptr((c.crop.y + y) * pitch) +
			uintptr(c.crop.x * 4),
		)
		mem.copy(dst, src, copy_w * 4)
	}

	cursor_draw(
		&c.cursor,
		frame,
		frame_w,
		frame_h,
		c.crop.w,
		c.crop.h,
		c.output_origin[0] + c.crop.x,
		c.output_origin[1] + c.crop.y,
	)
	if scaled {
		scale_rgba_fit(frame, c.crop.w, c.crop.h, c.buffer, c.width, c.height)
	}
	c.has_frame = true
	return true
}

capture_poll :: proc(c: ^Capture, timeout_ms: u32) -> bool {
	switch c.backend {
	case .WGC:
		return wgc_capture_poll(c, timeout_ms)
	case .DXGI:
		return capture_poll_dxgi(c, timeout_ms)
	}
	return false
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
	if c.backend == .WGC {
		wgc_capture_close(c)
	}
	cursor_close(&c.cursor)
	capture_release_device(c)
	_ = SetThreadExecutionState(ES_CONTINUOUS)
	c.has_frame = false
	if c.buffer != nil {
		delete(c.buffer)
		c.buffer = nil
	}
	if c.content != nil {
		delete(c.content)
		c.content = nil
	}
}
