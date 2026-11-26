package main

import "base:runtime"
import "core:fmt"
import "core:os"

import win32 "core:sys/windows"

foreign import user32 "system:user32.lib"
foreign import gdi32 "system:gdi32.lib"

@(default_calling_convention="system")
foreign user32 {
	UpdateLayeredWindow :: proc(
		hwnd: win32.HWND,
		hdc_dst: win32.HDC,
		pt_dst: ^win32.POINT,
		size: ^win32.SIZE,
		hdc_src: win32.HDC,
		pt_src: ^win32.POINT,
		color_key: win32.COLORREF,
		blend: ^win32.BLENDFUNCTION,
		flags: win32.DWORD,
	) -> win32.BOOL ---
}

@(default_calling_convention="system")
foreign gdi32 {
	GdiFlush :: proc() -> win32.BOOL ---
}

ULW_ALPHA :: 0x0000_0002

CLASS_NAME    :: "OdinAreaProbe"
WINDOW_TITLE  :: "Odin Area Probe"

BORDER_WIDTH  :: 2
HANDLE_HALF   :: 4
MIN_SELECTION :: 8
LABEL_PAD_X   :: 8
LABEL_PAD_Y   :: 4
LABEL_GAP     :: 6

PIXEL_DIM    :: u32(0x8000_0000)
PIXEL_CLEAR  :: u32(0x0000_0000)
PIXEL_ACCENT :: u32(0xFF4A_9EFF)
PIXEL_WHITE  :: u32(0xFFFF_FFFF)
PIXEL_LABEL  :: u32(0xEB00_0000)

Rect :: struct {
	x0, y0, x1, y1: int,
}

rect_empty :: proc(r: Rect) -> bool {
	return r.x0 >= r.x1 || r.y0 >= r.y1
}

rect_from_points :: proc(ax, ay, bx, by: int) -> Rect {
	return Rect{min(ax, bx), min(ay, by), max(ax, bx), max(ay, by)}
}

rect_clip :: proc(r: Rect, x0, y0, x1, y1: int) -> Rect {
	return Rect{max(r.x0, x0), max(r.y0, y0), min(r.x1, x1), min(r.y1, y1)}
}

rect_union :: proc(a, b: Rect) -> Rect {
	return Rect{min(a.x0, b.x0), min(a.y0, b.y0), max(a.x1, b.x1), max(a.y1, b.y1)}
}

rect_expand :: proc(r: Rect, margin: int) -> Rect {
	return Rect{r.x0 - margin, r.y0 - margin, r.x1 + margin, r.y1 + margin}
}

App :: struct {
	hwnd:      win32.HWND,
	instance:  win32.HINSTANCE,
	screen_dc: win32.HDC,
	mem_dc:    win32.HDC,
	bmp:       win32.HBITMAP,
	old_bmp:   win32.HGDIOBJ,
	font:      win32.HFONT,
	cursor:    win32.HCURSOR,
	bits:      [^]u32,

	width:    int,
	height:   int,
	origin_x: int,
	origin_y: int,

	label_text_w: int,
	label_text_h: int,

	dragging: bool,
	drag_start_x: int,
	drag_start_y: int,

	sel:   Rect,
	label: Rect,

	done:      bool,
	cancelled: bool,
	result:    Rect,
}

app: App

client_x :: proc(lparam: win32.LPARAM) -> int {
	return int(win32.GET_X_LPARAM(lparam))
}

client_y :: proc(lparam: win32.LPARAM) -> int {
	return int(win32.GET_Y_LPARAM(lparam))
}

is_handle_pixel :: proc(x, y: int, s: Rect) -> bool {
	corners := [4][2]int{
		{s.x0, s.y0},
		{s.x1 - 1, s.y0},
		{s.x0, s.y1 - 1},
		{s.x1 - 1, s.y1 - 1},
	}
	for c in corners {
		if x >= c[0] - HANDLE_HALF && x <= c[0] + HANDLE_HALF - 1 &&
		   y >= c[1] - HANDLE_HALF && y <= c[1] + HANDLE_HALF - 1 {
			return true
		}
	}
	return false
}

paint_region :: proc(dirty: Rect) {
	r := rect_clip(dirty, 0, 0, app.width, app.height)
	if rect_empty(r) {
		return
	}

	s := app.sel
	has_selection := !rect_empty(s)
	show_handles := has_selection && s.x1 - s.x0 >= 20 && s.y1 - s.y0 >= 20

	for y in r.y0 ..< r.y1 {
		base := y * app.width
		for x in r.x0 ..< r.x1 {
			px := PIXEL_DIM
			if has_selection && x >= s.x0 && x < s.x1 && y >= s.y0 && y < s.y1 {
				if x < s.x0 + BORDER_WIDTH ||
				   x >= s.x1 - BORDER_WIDTH ||
				   y < s.y0 + BORDER_WIDTH ||
				   y >= s.y1 - BORDER_WIDTH {
					px = PIXEL_ACCENT
				} else {
					px = PIXEL_CLEAR
				}
				if show_handles && is_handle_pixel(x, y, s) {
					px = PIXEL_WHITE
				}
			}
			app.bits[base + x] = px
		}
	}

	lr := rect_clip(app.label, r.x0, r.y0, r.x1, r.y1)
	for y in lr.y0 ..< lr.y1 {
		base := y * app.width
		for x in lr.x0 ..< lr.x1 {
			app.bits[base + x] = PIXEL_LABEL
		}
	}
}

label_text_utf16 :: proc(buf: []u8, wbuf: []u16) -> []u16 {
	text := fmt.bprintf(buf, "%d x %d", app.sel.x1 - app.sel.x0, app.sel.y1 - app.sel.y0)
	return win32.utf8_to_utf16_buf(wbuf, text)
}

draw_label :: proc() {
	if rect_empty(app.label) || app.font == nil {
		return
	}

	text_buf: [64]u8
	wide_buf: [64]u16
	wide := label_text_utf16(text_buf[:], wide_buf[:])
	if len(wide) == 0 {
		return
	}

	prev_font := win32.SelectObject(app.mem_dc, win32.HGDIOBJ(app.font))
	defer win32.SelectObject(app.mem_dc, prev_font)

	_ = win32.SetBkMode(app.mem_dc, .TRANSPARENT)
	_ = win32.SetTextColor(app.mem_dc, 0x00FF_FFFF)
	_ = win32.TextOutW(
		app.mem_dc,
		win32.INT(app.label.x0 + LABEL_PAD_X),
		win32.INT(app.label.y0 + LABEL_PAD_Y),
		win32.LPCWSTR(raw_data(wide)),
		win32.INT(len(wide)),
	)
	_ = GdiFlush()

	for y in app.label.y0 ..< app.label.y1 {
		base := y * app.width
		for x in app.label.x0 ..< app.label.x1 {
			px := app.bits[base + x]
			b := px & 0xFF
			g := (px >> 8) & 0xFF
			r := (px >> 16) & 0xFF
			l := max(b, max(g, r))
			a := u32(235) + (20 * l) / 255
			app.bits[base + x] = (a << 24) | (l << 16) | (l << 8) | l
		}
	}
}

present :: proc() {
	size := win32.SIZE{cx = win32.LONG(app.width), cy = win32.LONG(app.height)}
	src := win32.POINT{x = 0, y = 0}
	blend := win32.BLENDFUNCTION{
		BlendOp             = win32.AC_SRC_OVER,
		BlendFlags          = 0,
		SourceConstantAlpha = 255,
		AlphaFormat         = win32.AC_SRC_ALPHA,
	}
	if !UpdateLayeredWindow(app.hwnd, app.screen_dc, nil, &size, app.mem_dc, &src, 0, &blend, ULW_ALPHA) {
		fmt.eprintln("UpdateLayeredWindow failed")
	}
}

measure_label :: proc() {
	if app.font == nil || app.mem_dc == nil {
		return
	}
	prev_font := win32.SelectObject(app.mem_dc, win32.HGDIOBJ(app.font))
	defer win32.SelectObject(app.mem_dc, prev_font)

	sample_wide_buf: [32]u16
	sample := win32.utf8_to_utf16_buf(sample_wide_buf[:], "9999 x 9999")
	if len(sample) == 0 {
		return
	}
	sz: win32.SIZE
	if win32.GetTextExtentPoint32W(
		app.mem_dc,
		win32.LPCWSTR(raw_data(sample)),
		win32.INT(len(sample)),
		&sz,
	) {
		app.label_text_w = int(sz.cx)
		app.label_text_h = int(sz.cy)
	}
}

label_rect_for :: proc(s: Rect) -> Rect {
	if rect_empty(s) {
		return {}
	}
	box_w := app.label_text_w + 2 * LABEL_PAD_X
	box_h := app.label_text_h + 2 * LABEL_PAD_Y
	if box_w <= 0 || box_h <= 0 {
		return {}
	}

	lx := s.x0
	ly := s.y0 - box_h - LABEL_GAP
	if ly < 2 {
		ly = s.y1 + LABEL_GAP
	}
	if ly + box_h > app.height - 2 {
		ly = s.y0 + LABEL_GAP
	}
	if ly < 2 {
		ly = 2
	}
	if ly + box_h > app.height - 2 {
		ly = app.height - box_h - 2
	}
	if lx + box_w > app.width - 2 {
		lx = app.width - box_w - 2
	}
	if lx < 2 {
		lx = 2
	}
	return Rect{lx, ly, lx + box_w, ly + box_h}
}

include_dirty :: proc(dirty: ^Rect, r: Rect) {
	if rect_empty(r) {
		return
	}
	if rect_empty(dirty^) {
		dirty^ = r
	} else {
		dirty^ = rect_union(dirty^, r)
	}
}

update_selection :: proc(local_x, local_y: int) {
	next := rect_clip(
		rect_from_points(app.drag_start_x, app.drag_start_y, local_x, local_y),
		0,
		0,
		app.width,
		app.height,
	)

	next_label := label_rect_for(next)
	if next == app.sel && next_label == app.label {
		return
	}

	dirty: Rect
	include_dirty(&dirty, rect_expand(app.sel, HANDLE_HALF + 2))
	include_dirty(&dirty, rect_expand(next, HANDLE_HALF + 2))
	include_dirty(&dirty, app.label)
	include_dirty(&dirty, next_label)

	app.sel = next
	app.label = next_label

	paint_region(dirty)
	draw_label()
	present()
}

finish_selection :: proc() {
	if app.done {
		return
	}
	app.done = true

	w := app.sel.x1 - app.sel.x0
	h := app.sel.y1 - app.sel.y0
	if w < MIN_SELECTION || h < MIN_SELECTION {
		app.cancelled = true
	} else {
		app.result = Rect{
			x0 = app.origin_x + app.sel.x0,
			y0 = app.origin_y + app.sel.y0,
			x1 = app.origin_x + app.sel.x1,
			y1 = app.origin_y + app.sel.y1,
		}
	}

	_ = win32.DestroyWindow(app.hwnd)
}

finish_cancel :: proc() {
	if app.done {
		return
	}
	app.done = true
	app.cancelled = true
	_ = win32.DestroyWindow(app.hwnd)
}

wnd_proc :: proc "system" (
	hwnd: win32.HWND,
	msg: win32.UINT,
	wparam: win32.WPARAM,
	lparam: win32.LPARAM,
) -> win32.LRESULT {
	context = runtime.default_context()

	switch msg {
	case win32.WM_SETCURSOR:
		_ = win32.SetCursor(app.cursor)
		return 1
	case win32.WM_MOUSEMOVE:
		if app.dragging {
			update_selection(client_x(lparam), client_y(lparam))
		}
		return 0
	case win32.WM_LBUTTONDOWN:
		if !app.dragging && !app.done {
			app.dragging = true
			app.drag_start_x = client_x(lparam)
			app.drag_start_y = client_y(lparam)
			app.sel = {}
			app.label = {}
			_ = win32.SetCapture(hwnd)
		}
		return 0
	case win32.WM_LBUTTONUP:
		if app.dragging && !app.done {
			_ = win32.ReleaseCapture()
			update_selection(client_x(lparam), client_y(lparam))
			app.dragging = false
			finish_selection()
		}
		return 0
	case win32.WM_RBUTTONDOWN:
		finish_cancel()
		return 0
	case win32.WM_KEYDOWN:
		if wparam == win32.VK_ESCAPE {
			finish_cancel()
			return 0
		}
		return win32.DefWindowProcW(hwnd, msg, wparam, lparam)
	case win32.WM_CLOSE:
		finish_cancel()
		return 0
	case win32.WM_DESTROY:
		win32.PostQuitMessage(0)
		return 0
	case win32.WM_ERASEBKGND:
		return 1
	case win32.WM_PAINT:
		ps: win32.PAINTSTRUCT
		_ = win32.BeginPaint(hwnd, &ps)
		_ = win32.EndPaint(hwnd, &ps)
		return 0
	case:
		return win32.DefWindowProcW(hwnd, msg, wparam, lparam)
	}
}

fail :: proc(msg: string) {
	fmt.eprintln(msg)
	os.exit(2)
}

main :: proc() {
	if !win32.SetProcessDpiAwarenessContext(win32.DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2) {
		fmt.eprintln("SetProcessDpiAwarenessContext(PER_MONITOR_AWARE_V2) failed")
	}

	vx := int(win32.GetSystemMetrics(win32.SM_XVIRTUALSCREEN))
	vy := int(win32.GetSystemMetrics(win32.SM_YVIRTUALSCREEN))
	vw := int(win32.GetSystemMetrics(win32.SM_CXVIRTUALSCREEN))
	vh := int(win32.GetSystemMetrics(win32.SM_CYVIRTUALSCREEN))
	if vw <= 0 || vh <= 0 {
		fail("virtual screen has no size")
	}
	fmt.eprintfln("virtual screen: %d,%d %dx%d", vx, vy, vw, vh)

	app.width = vw
	app.height = vh
	app.origin_x = vx
	app.origin_y = vy
	app.instance = win32.HINSTANCE(win32.GetModuleHandleW(nil))
	app.cursor = win32.LoadCursorW(nil, transmute(win32.LPCWSTR) win32.IDC_CROSS)

	wc := win32.WNDCLASSW{
		style         = win32.CS_HREDRAW | win32.CS_VREDRAW,
		lpfnWndProc   = wnd_proc,
		hInstance     = app.instance,
		hCursor       = app.cursor,
		lpszClassName = win32.L(CLASS_NAME),
	}
	if win32.RegisterClassW(&wc) == 0 {
		fail("RegisterClassW failed")
	}

	app.hwnd = win32.CreateWindowExW(
		win32.WS_EX_TOPMOST | win32.WS_EX_TOOLWINDOW | win32.WS_EX_LAYERED,
		win32.L(CLASS_NAME),
		win32.L(WINDOW_TITLE),
		win32.WS_POPUP,
		win32.INT(vx),
		win32.INT(vy),
		win32.INT(vw),
		win32.INT(vh),
		nil,
		nil,
		app.instance,
		nil,
	)
	if app.hwnd == nil {
		fail("CreateWindowExW failed")
	}

	app.screen_dc = win32.GetDC(nil)
	if app.screen_dc == nil {
		fail("GetDC(screen) failed")
	}
	app.mem_dc = win32.CreateCompatibleDC(app.screen_dc)
	if app.mem_dc == nil {
		fail("CreateCompatibleDC failed")
	}

	bmi: win32.BITMAPINFO
	bmi.bmiHeader.biSize = win32.DWORD(size_of(win32.BITMAPINFOHEADER))
	bmi.bmiHeader.biWidth = win32.LONG(vw)
	bmi.bmiHeader.biHeight = -win32.LONG(vh)
	bmi.bmiHeader.biPlanes = 1
	bmi.bmiHeader.biBitCount = 32
	bmi.bmiHeader.biCompression = win32.BI_RGB

	bits: ^rawptr
	app.bmp = win32.CreateDIBSection(app.screen_dc, &bmi, win32.DIB_RGB_COLORS, &bits, nil, 0)
	if app.bmp == nil || bits == nil {
		fail("CreateDIBSection failed")
	}
	app.bits = cast([^]u32)bits
	app.old_bmp = win32.SelectObject(app.mem_dc, win32.HGDIOBJ(app.bmp))

	app.font = win32.CreateFontW(
		-15,
		0,
		0,
		0,
		win32.FW_SEMIBOLD,
		0,
		0,
		0,
		win32.DEFAULT_CHARSET,
		0,
		0,
		win32.ANTIALIASED_QUALITY,
		0,
		win32.L("Segoe UI"),
	)
	measure_label()

	paint_region(Rect{0, 0, vw, vh})
	draw_label()
	present()

	_ = win32.ShowWindow(app.hwnd, win32.SW_SHOW)
	_ = win32.SetForegroundWindow(app.hwnd)
	_ = win32.SetFocus(app.hwnd)

	msg: win32.MSG
	for {
		ret := win32.GetMessageW(&msg, nil, 0, 0)
		if ret == 0 || ret == -1 {
			break
		}
		_ = win32.TranslateMessage(&msg)
		_ = win32.DispatchMessageW(&msg)
	}

	if app.done && !app.cancelled {
		fmt.printfln(
			"AREA %d %d %d %d",
			app.result.x0,
			app.result.y0,
			app.result.x1 - app.result.x0,
			app.result.y1 - app.result.y0,
		)
	} else {
		fmt.println("CANCELLED")
	}

	_ = win32.ReleaseCapture()
	if app.old_bmp != nil {
		_ = win32.SelectObject(app.mem_dc, app.old_bmp)
	}
	if app.bmp != nil {
		_ = win32.DeleteObject(win32.HGDIOBJ(app.bmp))
	}
	if app.font != nil {
		_ = win32.DeleteObject(win32.HGDIOBJ(app.font))
	}
	if app.mem_dc != nil {
		_ = win32.DeleteDC(app.mem_dc)
	}
	if app.screen_dc != nil {
		_ = win32.ReleaseDC(nil, app.screen_dc)
	}

	exit_code := 1
	if app.done && !app.cancelled {
		exit_code = 0
	}
	os.exit(exit_code)
}
