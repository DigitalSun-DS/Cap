package main

import "core:fmt"
import "core:mem"
import "core:os"
import "core:time"

import win32 "core:sys/windows"

import d3d11 "vendor:directx/d3d11"
import dxgi "vendor:directx/dxgi"

foreign import user32 "system:user32.lib"
foreign import kernel32 "system:kernel32.lib"

@(default_calling_convention="system")
foreign user32 {
	OpenInputDesktop  :: proc(flags: u32, inherit: win32.BOOL, desired_access: u32) -> win32.HDESK ---
	SetThreadDesktop  :: proc(desktop: win32.HDESK) -> win32.BOOL ---
	CloseDesktop      :: proc(desktop: win32.HDESK) -> win32.BOOL ---
}

@(default_calling_convention="system")
foreign kernel32 {
	SetThreadExecutionState :: proc(flags: u32) -> u32 ---
}

ES_CONTINUOUS       :: 0x80000000
ES_DISPLAY_REQUIRED :: 0x00000002
ES_SYSTEM_REQUIRED  :: 0x00000001

wake_display :: proc() {
	_ = win32.SendMessageW(win32.HWND(uintptr(0xFFFF)), 0x0112, win32.WPARAM(0xF170), win32.LPARAM(-1))
}

// Probe-only harness: the laptop panel on this machine powers down while the
// desktop keeps composing, which makes DuplicateOutput return black frames or
// fail with E_ACCESSDENIED. Driving a visible window and re-asserting display
// power keeps the capture path alive for the probe; the app should rely on real
// desktop activity and treat E_ACCESSDENIED as "display off / secure desktop".
STIMULATE :: true
stimulus_hwnd: win32.HWND

stimulus_create :: proc() {
	if !STIMULATE {
		return
	}
	instance := win32.GetModuleHandleW(nil)
	stimulus_hwnd = win32.CreateWindowExW(
		win32.WS_EX_TOPMOST | win32.WS_EX_TOOLWINDOW | win32.WS_EX_NOACTIVATE,
		win32.L("STATIC"),
		nil,
		win32.WS_POPUP | win32.WS_VISIBLE | win32.SS_BLACKRECT,
		40,
		40,
		180,
		120,
		nil,
		nil,
		win32.HINSTANCE(instance),
		nil,
	)
	if stimulus_hwnd == nil {
		fmt.eprintfln("stimulus window creation failed")
	} else {
		fmt.println("stimulus window created")
	}
}

stimulus_move :: proc(step: int) {
	if stimulus_hwnd == nil {
		return
	}
	screen_w := int(win32.GetSystemMetrics(win32.SM_CXSCREEN))
	screen_h := int(win32.GetSystemMetrics(win32.SM_CYSCREEN))
	x := (step * 37) % (screen_w - 180)
	y := (step * 53) % (screen_h - 120)
	_ = win32.SetWindowPos(
		stimulus_hwnd,
		win32.HWND_TOPMOST,
		win32.INT(x),
		win32.INT(y),
		0,
		0,
		win32.SWP_NOSIZE | win32.SWP_NOACTIVATE,
	)
}

stimulus_destroy :: proc() {
	if stimulus_hwnd != nil {
		_ = win32.DestroyWindow(stimulus_hwnd)
		stimulus_hwnd = nil
	}
}

TARGET_FRAMES       :: 90
ACQUIRE_TIMEOUT_MS :: 100
MAX_CAPTURE_SECONDS :: 20.0
OUT_DIR             :: "tools/capture_probe/out"
BMP_PATH            :: OUT_DIR + "/frame0.bmp"
FRAMES_PATH         :: OUT_DIR + "/frames.bgra"
META_PATH           :: OUT_DIR + "/meta.txt"

Session :: struct {
	factory:     ^dxgi.IFactory1,
	adapter:     ^dxgi.IAdapter1,
	output:      ^dxgi.IOutput,
	output1:     ^dxgi.IOutput1,
	device:      ^d3d11.IDevice,
	ctx:         ^d3d11.IDeviceContext,
	duplication: ^dxgi.IOutputDuplication,
	adapter_desc: dxgi.ADAPTER_DESC1,
	output_desc:  dxgi.OUTPUT_DESC,
}

Capture :: struct {
	buffer:      []u8,
	count:       int,
	target:      int,
	frame_bytes: int,
	width:       u32,
	height:      u32,
	format:      dxgi.FORMAT,
	timeouts:    int,
}

hr_ok :: proc(hr: dxgi.HRESULT) -> bool {
	return hr >= 0
}

com_query_interface :: proc(obj: rawptr, iid: ^dxgi.IID) -> (rawptr, dxgi.HRESULT) {
	out: rawptr
	hr := (cast(^dxgi.IUnknown)obj)->QueryInterface(iid, &out)
	return out, hr
}

com_release :: proc(obj: rawptr) {
	if obj == nil {
		return
	}
	_ = (cast(^dxgi.IUnknown)obj)->Release()
}

wide_to_string :: proc(buf: []u8, w: []u16) -> string {
	return win32.utf16_to_utf8_buf(buf, w)
}

format_name :: proc(f: dxgi.FORMAT) -> string {
	#partial switch f {
	case .B8G8R8A8_UNORM:
		return "B8G8R8A8_UNORM"
	case .B8G8R8X8_UNORM:
		return "B8G8R8X8_UNORM"
	case .R16G16B16A16_FLOAT:
		return "R16G16B16A16_FLOAT"
	case .R10G10B10A2_UNORM:
		return "R10G10B10A2_UNORM"
	}
	return "UNKNOWN"
}

ensure_output_dir :: proc() -> bool {
	dirs := [3]string{"tools", "tools/capture_probe", OUT_DIR}
	for dir in dirs {
		if os.exists(dir) {
			continue
		}
		if err := os.make_directory(dir); err != nil {
			fmt.eprintfln("failed to create directory", dir, err)
			return false
		}
	}
	return true
}

session_create_device :: proc(s: ^Session) -> bool {
	feature_levels := [3]d3d11.FEATURE_LEVEL{
		d3d11.FEATURE_LEVEL._11_0,
		d3d11.FEATURE_LEVEL._10_1,
		d3d11.FEATURE_LEVEL._10_0,
	}
	feature_level: d3d11.FEATURE_LEVEL

	hr := d3d11.CreateDevice(
		cast(^dxgi.IAdapter)s.adapter,
		.UNKNOWN,
		nil,
		d3d11.CREATE_DEVICE_FLAGS{.BGRA_SUPPORT},
		&feature_levels[0],
		u32(len(feature_levels)),
		d3d11.SDK_VERSION,
		&s.device,
		&feature_level,
		&s.ctx,
	)
	if !hr_ok(hr) {
		fmt.eprintfln("D3D11CreateDevice failed, hr = 0x%x", u32(hr))
		return false
	}
	fmt.println("D3D11 device created, feature level =", feature_level)
	return true
}

session_create_duplication :: proc(s: ^Session) -> bool {
	s.duplication = nil
	hr := s.output1->DuplicateOutput(cast(^dxgi.IUnknown)s.device, &s.duplication)
	if hr_ok(hr) {
		fmt.println("duplication created via IDXGIOutput1::DuplicateOutput")
		return true
	}
	fmt.eprintfln("IDXGIOutput1::DuplicateOutput failed, hr = 0x%x", u32(hr))
	if hr == dxgi.ERROR_NOT_CURRENTLY_AVAILABLE {
		fmt.eprintfln("another process may already be duplicating this output")
	}

	raw_output5, qi_hr := com_query_interface(rawptr(s.output1), dxgi.IOutput5_UUID)
	if !hr_ok(qi_hr) {
		fmt.eprintfln("QueryInterface(IDXGIOutput5) failed, hr = 0x%x", u32(qi_hr))
		return false
	}
	output5 := cast(^dxgi.IOutput5)raw_output5
	defer com_release(rawptr(output5))

	formats := [1]dxgi.FORMAT{.B8G8R8A8_UNORM}
	hr = output5->DuplicateOutput1(
		cast(^dxgi.IUnknown)s.device,
		0,
		u32(len(formats)),
		&formats[0],
		&s.duplication,
	)
	if !hr_ok(hr) {
		fmt.eprintfln("IDXGIOutput5::DuplicateOutput1 failed, hr = 0x%x", u32(hr))
		return false
	}
	fmt.println("duplication created via IDXGIOutput5::DuplicateOutput1")
	return true
}

session_init :: proc(s: ^Session, verbose := true) -> bool {
	raw_factory: rawptr
	hr := dxgi.CreateDXGIFactory1(dxgi.IFactory1_UUID, &raw_factory)
	if !hr_ok(hr) {
		fmt.eprintfln("CreateDXGIFactory1 failed, hr = 0x%x", u32(hr))
		return false
	}
	s.factory = cast(^dxgi.IFactory1)raw_factory

	adapter_count := 0
	output_count := 0
	chosen := false

	for ai := u32(0); !chosen; ai += 1 {
		adapter: ^dxgi.IAdapter1
		hr = s.factory->EnumAdapters1(ai, &adapter)
		if hr == dxgi.ERROR_NOT_FOUND {
			break
		}
		if !hr_ok(hr) {
			fmt.eprintfln("IDXGIFactory1::EnumAdapters1(%d) failed, hr = 0x%x", ai, u32(hr))
			break
		}
		adapter_count += 1

		desc: dxgi.ADAPTER_DESC1
		_ = adapter->GetDesc1(&desc)
		name_buf: [256]u8
		if verbose {
			fmt.printfln("adapter[%d]: %s", ai, wide_to_string(name_buf[:], desc.Description[:]))
		}

		for oi := u32(0); ; oi += 1 {
			output: ^dxgi.IOutput
			ohr := adapter->EnumOutputs(oi, &output)
			if ohr == dxgi.ERROR_NOT_FOUND {
				break
			}
			if !hr_ok(ohr) {
				fmt.eprintfln("IDXGIAdapter1::EnumOutputs(%d) failed, hr = 0x%x", oi, u32(ohr))
				break
			}
			output_count += 1

			output_desc: dxgi.OUTPUT_DESC
			_ = output->GetDesc(&output_desc)
			output_name_buf: [256]u8
			if verbose {
				fmt.printfln(
					"  output[%d]: %s %dx%d attached=%v rotation=%v",
					oi,
					wide_to_string(output_name_buf[:], output_desc.DeviceName[:]),
					output_desc.DesktopCoordinates.right - output_desc.DesktopCoordinates.left,
					output_desc.DesktopCoordinates.bottom - output_desc.DesktopCoordinates.top,
					output_desc.AttachedToDesktop,
					output_desc.Rotation,
				)
			}

			if chosen || !output_desc.AttachedToDesktop {
				com_release(rawptr(output))
				continue
			}

			raw_output1, qi_hr := com_query_interface(rawptr(output), dxgi.IOutput1_UUID)
			com_release(rawptr(output))
			if !hr_ok(qi_hr) {
				fmt.eprintfln("QueryInterface(IDXGIOutput1) failed, hr = 0x%x", u32(qi_hr))
				continue
			}

			s.adapter = adapter
			s.output1 = cast(^dxgi.IOutput1)raw_output1
			s.adapter_desc = desc
			s.output_desc = output_desc

			if session_create_device(s) && session_create_duplication(s) {
				chosen = true
				break
			}

			fmt.printfln("  output[%d] cannot be duplicated, trying next", oi)
			com_release(rawptr(s.duplication))
			com_release(rawptr(s.ctx))
			com_release(rawptr(s.device))
			com_release(rawptr(s.output1))
			s.duplication = nil
			s.ctx = nil
			s.device = nil
			s.output1 = nil
			s.adapter = nil
		}

		if !chosen {
			com_release(rawptr(adapter))
		}
	}

	if verbose {
		fmt.printfln("enumerated %d adapter(s), %d output(s)", adapter_count, output_count)
	}

	if !chosen {
		fmt.eprintfln("no duplicatable desktop output found")
		return false
	}

	dup_desc: dxgi.OUTDUPL_DESC
	s.duplication->GetDesc(&dup_desc)
	fmt.printfln(
		"duplication ready: %dx%d format=%d (%s) rotation=%v",
		dup_desc.ModeDesc.Width,
		dup_desc.ModeDesc.Height,
		u32(dup_desc.ModeDesc.Format),
		format_name(dup_desc.ModeDesc.Format),
		dup_desc.Rotation,
	)
	return true
}

session_destroy :: proc(s: ^Session) {
	com_release(rawptr(s.duplication))
	com_release(rawptr(s.ctx))
	com_release(rawptr(s.device))
	com_release(rawptr(s.output1))
	com_release(rawptr(s.output))
	com_release(rawptr(s.adapter))
	com_release(rawptr(s.factory))
	s.duplication = nil
	s.ctx = nil
	s.device = nil
	s.output1 = nil
	s.output = nil
	s.adapter = nil
	s.factory = nil
}

session_recreate_duplication :: proc(s: ^Session) -> bool {
	com_release(rawptr(s.duplication))
	s.duplication = nil

	for attempt in 0 ..< 8 {
		wake_display()
		if session_create_duplication(s) {
			return true
		}
		fmt.eprintfln("duplication retry %d failed", attempt + 1)
		if attempt == 1 {
			fmt.println("recreating D3D11 device")
			com_release(rawptr(s.ctx))
			com_release(rawptr(s.device))
			s.ctx = nil
			s.device = nil
			if !session_create_device(s) {
				return false
			}
		}
		time.sleep(250 * time.Millisecond)
	}
	return false
}

capture_frame :: proc(s: ^Session, resource: ^dxgi.IResource, cap: ^Capture) -> bool {
	raw_texture, hr := com_query_interface(rawptr(resource), d3d11.ITexture2D_UUID)
	texture := cast(^d3d11.ITexture2D)raw_texture
	if !hr_ok(hr) {
		fmt.eprintfln("QueryInterface(ID3D11Texture2D) failed, hr = 0x%x", u32(hr))
		return false
	}
	defer com_release(rawptr(texture))

	desc: d3d11.TEXTURE2D_DESC
	texture->GetDesc(&desc)

	if desc.Format != .B8G8R8A8_UNORM {
		fmt.eprintfln("unexpected duplication format", desc.Format)
		return false
	}

	width := int(desc.Width)
	height := int(desc.Height)
	row_bytes := width * 4
	frame_bytes := row_bytes * height

	if cap.count == 0 {
		cap.width = desc.Width
		cap.height = desc.Height
		cap.format = desc.Format
		cap.frame_bytes = frame_bytes
		cap.buffer = make([]u8, frame_bytes * cap.target)
	} else if cap.width != desc.Width || cap.height != desc.Height || cap.frame_bytes != frame_bytes {
		fmt.eprintfln("frame size changed mid-capture, dropping")
		return false
	}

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

	staging: ^d3d11.ITexture2D
	hr = s.device->CreateTexture2D(&staging_desc, nil, &staging)
	if !hr_ok(hr) {
		fmt.eprintfln("CreateTexture2D(staging) failed, hr = 0x%x", u32(hr))
		return false
	}
	defer com_release(rawptr(staging))

	s.ctx->CopyResource(cast(^d3d11.IResource)staging, cast(^d3d11.IResource)texture)

	mapped: d3d11.MAPPED_SUBRESOURCE
	hr = s.ctx->Map(
		cast(^d3d11.IResource)staging,
		0,
		.READ,
		d3d11.MAP_FLAGS{},
		&mapped,
	)
	if !hr_ok(hr) {
		fmt.eprintfln("Map(staging) failed, hr = 0x%x", u32(hr))
		return false
	}
	defer s.ctx->Unmap(cast(^d3d11.IResource)staging, 0)

	if int(mapped.RowPitch) < row_bytes {
		fmt.eprintfln("mapped row pitch is smaller than the frame row")
		return false
	}

	base := cap.count * cap.frame_bytes
	for y in 0 ..< height {
		dst := rawptr(uintptr(raw_data(cap.buffer)) + uintptr(base + y * row_bytes))
		src := rawptr(uintptr(mapped.pData) + uintptr(y * int(mapped.RowPitch)))
		mem.copy(dst, src, row_bytes)
	}
	return true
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

write_bmp :: proc(path: string, pixels: []u8, width, height: u32) -> bool {
	row_bytes := int(width) * 4
	file_size := 54 + row_bytes * int(height)
	buf := make([]u8, file_size)
	defer delete(buf)

	buf[0] = 'B'
	buf[1] = 'M'
	put_u32_le(buf, 2, u32(file_size))
	put_u32_le(buf, 10, 54)
	put_u32_le(buf, 14, 40)
	put_u32_le(buf, 18, width)
	put_u32_le(buf, 22, height)
	put_u16_le(buf, 26, 1)
	put_u16_le(buf, 28, 32)
	put_u32_le(buf, 30, 0)
	put_u32_le(buf, 34, u32(row_bytes * int(height)))

	for y in 0 ..< int(height) {
		src_off := (int(height) - 1 - y) * row_bytes
		dst_off := 54 + y * row_bytes
		copy(buf[dst_off:][:row_bytes], pixels[src_off:][:row_bytes])
	}
	return os.write_entire_file(path, buf)
}

main :: proc() {
	if !win32.SetProcessDpiAwarenessContext(win32.DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2) {
		fmt.println("SetProcessDpiAwarenessContext(PER_MONITOR_AWARE_V2) failed")
	}
	_ = SetThreadExecutionState(ES_CONTINUOUS | ES_DISPLAY_REQUIRED | ES_SYSTEM_REQUIRED)
	defer {
		_ = SetThreadExecutionState(ES_CONTINUOUS)
	}

	desktop := OpenInputDesktop(0, false, 0x10000000)
	if desktop == nil {
		fmt.println("OpenInputDesktop failed")
	} else {
		if !SetThreadDesktop(desktop) {
			fmt.println("SetThreadDesktop failed")
		}
		_ = CloseDesktop(desktop)
	}

	if !ensure_output_dir() {
		os.exit(1)
	}

	session: Session
	stimulus_create()
	defer stimulus_destroy()
	wake_display()
	ok := session_init(&session)
	if !ok {
		for attempt in 0 ..< 20 {
			session_destroy(&session)
			session = {}
			wake_display()
			time.sleep(200 * time.Millisecond)
			if session_init(&session, verbose = false) {
				ok = true
				break
			}
		}
	}
	if !ok {
		fmt.eprintfln("could not create a desktop duplication")
		session_destroy(&session)
		os.exit(1)
	}
	defer session_destroy(&session)

	cap := Capture{target = TARGET_FRAMES}
	start := time.tick_now()
	last_reported := 0
	stimulus_step := 0
	last_wake := time.tick_now()

	for cap.count < cap.target {
		elapsed_seconds := time.duration_seconds(time.tick_diff(start, time.tick_now()))
		if elapsed_seconds >= MAX_CAPTURE_SECONDS {
			fmt.println("capture time limit reached")
			break
		}

		if time.tick_diff(last_wake, time.tick_now()) >= 500 * time.Millisecond {
			wake_display()
			last_wake = time.tick_now()
		}

		stimulus_move(stimulus_step)
		stimulus_step += 1

		frame_info: dxgi.OUTDUPL_FRAME_INFO
		resource: ^dxgi.IResource
		hr := session.duplication->AcquireNextFrame(ACQUIRE_TIMEOUT_MS, &frame_info, &resource)

		if hr == dxgi.ERROR_WAIT_TIMEOUT {
			cap.timeouts += 1
			if cap.timeouts % 10 == 0 {
				fmt.printfln(
					"waiting: %d timeout(s), %d frame(s), %.1fs",
					cap.timeouts,
					cap.count,
					elapsed_seconds,
				)
			}
			continue
		}

		// DXGI_ERROR_ACCESS_LOST is 0x887A0026; 0x887A0022 is
		// DXGI_ERROR_NOT_CURRENTLY_AVAILABLE, also treated as recoverable.
		if hr == dxgi.ERROR_ACCESS_LOST || hr == dxgi.ERROR_NOT_CURRENTLY_AVAILABLE {
			fmt.printfln("acquire lost the duplication (hr = 0x%x), recreating", u32(hr))
			if !session_recreate_duplication(&session) {
				fmt.eprintfln("could not recreate duplication, stopping")
				break
			}
			continue
		}

		if !hr_ok(hr) {
			fmt.eprintfln("AcquireNextFrame failed, hr = 0x%x", u32(hr))
			break
		}

		ok := capture_frame(&session, resource, &cap)
		_ = session.duplication->ReleaseFrame()
		com_release(rawptr(resource))

		if !ok {
			fmt.eprintfln("frame capture failed")
			continue
		}

		cap.count += 1
		if cap.count == 1 {
			fmt.printfln(
				"first frame: %dx%d %s accumulated=%d protected=%v",
				cap.width,
				cap.height,
				format_name(cap.format),
				frame_info.AccumulatedFrames,
				frame_info.ProtectedContentMaskedOut,
			)
		}
		if cap.count == last_reported + 10 {
			last_reported = cap.count
			fmt.printfln("captured %d/%d frames", cap.count, cap.target)
		}
	}

	end := time.tick_now()
	elapsed_ms := time.duration_milliseconds(time.tick_diff(start, end))
	avg_fps := f64(0)
	if elapsed_ms > 0 {
		avg_fps = f64(cap.count) / (elapsed_ms / 1000.0)
	}

	bgra_bytes := cap.count * cap.frame_bytes
	bmp_bytes := 0
	first_frame_all_black := false
	if cap.count > 0 {
		first_frame_all_black = true
		for b in cap.buffer[:cap.frame_bytes] {
			if b != 0 {
				first_frame_all_black = false
				break
			}
		}
		if first_frame_all_black {
			fmt.println("warning: first frame is entirely black; the display may be off")
		}

		bmp_bytes = 54 + cap.frame_bytes
		if !write_bmp(BMP_PATH, cap.buffer[:cap.frame_bytes], cap.width, cap.height) {
			fmt.eprintfln("failed to write", BMP_PATH)
		}
	}
	if cap.count > 0 {
		if !os.write_entire_file(FRAMES_PATH, cap.buffer[:bgra_bytes]) {
			fmt.eprintfln("failed to write", FRAMES_PATH)
		}
	}

	adapter_name_buf: [256]u8
	output_name_buf: [256]u8
	adapter_name := wide_to_string(adapter_name_buf[:], session.adapter_desc.Description[:])
	output_name := wide_to_string(output_name_buf[:], session.output_desc.DeviceName[:])

	meta := fmt.tprintf(
		"adapter=%s\n" +
		"output=%s\n" +
		"width=%d\n" +
		"height=%d\n" +
		"format=%d (%s)\n" +
		"frames=%d\n" +
		"elapsed_ms=%.3f\n" +
		"avg_fps=%.3f\n" +
		"timeouts=%d\n" +
		"first_frame_all_black=%v\n" +
		"bgra_bytes=%d\n" +
		"bmp_bytes=%d\n" +
		"bytes_written=%d\n",
		adapter_name,
		output_name,
		cap.width,
		cap.height,
		u32(cap.format),
		format_name(cap.format),
		cap.count,
		elapsed_ms,
		avg_fps,
		cap.timeouts,
		first_frame_all_black,
		bgra_bytes,
		bmp_bytes,
		bgra_bytes + bmp_bytes,
	)
	if !os.write_entire_file(META_PATH, transmute([]u8)meta) {
		fmt.eprintfln("failed to write", META_PATH)
	}

	fmt.println("---- meta.txt ----")
	fmt.print(meta)
	fmt.println("------------------")
	fmt.printfln(
		"done: %d frame(s), %.1f ms, %.2f fps, %d bytes of BGRA",
		cap.count,
		elapsed_ms,
		avg_fps,
		bgra_bytes,
	)

	delete(cap.buffer)
}
