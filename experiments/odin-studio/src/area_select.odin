package main

import "base:runtime"
import "core:fmt"

import win32 "core:sys/windows"

import "recorder"

foreign import user32 "system:user32.lib"
foreign import gdi32 "system:gdi32.lib"

@(default_calling_convention = "system")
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

@(default_calling_convention = "system")
foreign gdi32 {
	GdiFlush :: proc() -> win32.BOOL ---
}

ULW_ALPHA :: 0x0000_0002

AREA_CLASS_NAME    :: "OdinAreaSelect"
AREA_WINDOW_TITLE  :: "Select area"
BORDER_WIDTH       :: 2
HANDLE_HALF        :: 4
MIN_SELECTION      :: 8
LABEL_PAD_X        :: 8
LABEL_PAD_Y        :: 4
LABEL_GAP          :: 6

PIXEL_DIM    :: u32(0x8000_0000)
PIXEL_CLEAR  :: u32(0x0000_0000)
PIXEL_ACCENT :: u32(0xFF4A_9EFF)
PIXEL_WHITE  :: u32(0xFFFF_FFFF)
PIXEL_LABEL  :: u32(0xEB00_0000)

Pick_Rect :: struct {
	x0, y0, x1, y1: int,
}

pick_rect_empty :: proc(r: Pick_Rect) -> bool {
	return r.x0 >= r.x1 || r.y0 >= r.y1
}

pick_rect_from_points :: proc(ax, ay, bx, by: int) -> Pick_Rect {
	return {min(ax, bx), min(ay, by), max(ax, bx), max(ay, by)}
}

pick_rect_clip :: proc(r: Pick_Rect, x0, y0, x1, y1: int) -> Pick_Rect {
	return {max(r.x0, x0), max(r.y0, y0), min(r.x1, x1), min(r.y1, y1)}
}

pick_rect_union :: proc(a, b: Pick_Rect) -> Pick_Rect {
	return {min(a.x0, b.x0), min(a.y0, b.y0), max(a.x1, b.x1), max(a.y1, b.y1)}
}

pick_rect_expand :: proc(r: Pick_Rect, margin: int) -> Pick_Rect {
	return {r.x0 - margin, r.y0 - margin, r.x1 + margin, r.y1 + margin}
}

Area_Picker :: struct {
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

	dragging:     bool,
	drag_start_x: int,
	drag_start_y: int,

	sel:   Pick_Rect,
	label: Pick_Rect,

	done:      bool,
	cancelled: bool,
	result:    Pick_Rect,
}

area_picker: Area_Picker
area_class_registered: bool

area_client_x :: proc(lparam: win32.LPARAM) -> int {
	return int(win32.GET_X_LPARAM(lparam))
}

area_client_y :: proc(lparam: win32.LPARAM) -> int {
	return int(win32.GET_Y_LPARAM(lparam))
}

area_is_handle_pixel :: proc(x, y: int, s: Pick_Rect) -> bool {
	corners := [4][2]int {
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

area_paint_region :: proc(dirty: Pick_Rect) {
	r := pick_rect_clip(dirty, 0, 0, area_picker.width, area_picker.height)
	if pick_rect_empty(r) {
		return
	}

	s := area_picker.sel
	has_selection := !pick_rect_empty(s)
	show_handles := has_selection && s.x1 - s.x0 >= 20 && s.y1 - s.y0 >= 20

	for y in r.y0 ..< r.y1 {
		base := y * area_picker.width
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
				if show_handles && area_is_handle_pixel(x, y, s) {
					px = PIXEL_WHITE
				}
			}
			area_picker.bits[base + x] = px
		}
	}

	lr := pick_rect_clip(area_picker.label, r.x0, r.y0, r.x1, r.y1)
	for y in lr.y0 ..< lr.y1 {
		base := y * area_picker.width
		for x in lr.x0 ..< lr.x1 {
			area_picker.bits[base + x] = PIXEL_LABEL
		}
	}
}

area_label_text :: proc(buf: []u8, wbuf: []u16) -> []u16 {
	text := fmt.bprintf(buf, "%d x %d", area_picker.sel.x1 - area_picker.sel.x0, area_picker.sel.y1 - area_picker.sel.y0)
	return win32.utf8_to_utf16_buf(wbuf, text)
}

area_draw_label :: proc() {
	if pick_rect_empty(area_picker.label) || area_picker.font == nil {
		return
	}

	text_buf: [64]u8
	wide_buf: [64]u16
	wide := area_label_text(text_buf[:], wide_buf[:])
	if len(wide) == 0 {
		return
	}

	prev_font := win32.SelectObject(area_picker.mem_dc, win32.HGDIOBJ(area_picker.font))
	defer win32.SelectObject(area_picker.mem_dc, prev_font)

	_ = win32.SetBkMode(area_picker.mem_dc, .TRANSPARENT)
	_ = win32.SetTextColor(area_picker.mem_dc, 0x00FF_FFFF)
	_ = win32.TextOutW(
		area_picker.mem_dc,
		win32.INT(area_picker.label.x0 + LABEL_PAD_X),
		win32.INT(area_picker.label.y0 + LABEL_PAD_Y),
		win32.LPCWSTR(raw_data(wide)),
		win32.INT(len(wide)),
	)
	_ = GdiFlush()

	for y in area_picker.label.y0 ..< area_picker.label.y1 {
		base := y * area_picker.width
		for x in area_picker.label.x0 ..< area_picker.label.x1 {
			px := area_picker.bits[base + x]
			b := px & 0xFF
			g := (px >> 8) & 0xFF
			r := (px >> 16) & 0xFF
			l := max(b, max(g, r))
			a := u32(235) + (20 * l) / 255
			area_picker.bits[base + x] = (a << 24) | (l << 16) | (l << 8) | l
		}
	}
}

area_present :: proc() {
	size := win32.SIZE{cx = win32.LONG(area_picker.width), cy = win32.LONG(area_picker.height)}
	src := win32.POINT{x = 0, y = 0}
	blend := win32.BLENDFUNCTION {
		BlendOp             = win32.AC_SRC_OVER,
		BlendFlags          = 0,
		SourceConstantAlpha = 255,
		AlphaFormat         = win32.AC_SRC_ALPHA,
	}
	_ = UpdateLayeredWindow(
		area_picker.hwnd,
		area_picker.screen_dc,
		nil,
		&size,
		area_picker.mem_dc,
		&src,
		0,
		&blend,
		ULW_ALPHA,
	)
}

area_measure_label :: proc() {
	if area_picker.font == nil || area_picker.mem_dc == nil {
		return
	}
	prev_font := win32.SelectObject(area_picker.mem_dc, win32.HGDIOBJ(area_picker.font))
	defer win32.SelectObject(area_picker.mem_dc, prev_font)

	sample_wide_buf: [32]u16
	sample := win32.utf8_to_utf16_buf(sample_wide_buf[:], "9999 x 9999")
	if len(sample) == 0 {
		return
	}
	sz: win32.SIZE
	if win32.GetTextExtentPoint32W(
		area_picker.mem_dc,
		win32.LPCWSTR(raw_data(sample)),
		win32.INT(len(sample)),
		&sz,
	) {
		area_picker.label_text_w = int(sz.cx)
		area_picker.label_text_h = int(sz.cy)
	}
}

area_label_rect :: proc(s: Pick_Rect) -> Pick_Rect {
	if pick_rect_empty(s) {
		return {}
	}
	box_w := area_picker.label_text_w + 2 * LABEL_PAD_X
	box_h := area_picker.label_text_h + 2 * LABEL_PAD_Y
	if box_w <= 0 || box_h <= 0 {
		return {}
	}

	lx := s.x0
	ly := s.y0 - box_h - LABEL_GAP
	if ly < 2 {
		ly = s.y1 + LABEL_GAP
	}
	if ly + box_h > area_picker.height - 2 {
		ly = s.y0 + LABEL_GAP
	}
	if ly < 2 {
		ly = 2
	}
	if ly + box_h > area_picker.height - 2 {
		ly = area_picker.height - box_h - 2
	}
	if lx + box_w > area_picker.width - 2 {
		lx = area_picker.width - box_w - 2
	}
	if lx < 2 {
		lx = 2
	}
	return {lx, ly, lx + box_w, ly + box_h}
}

area_include_dirty :: proc(dirty: ^Pick_Rect, r: Pick_Rect) {
	if pick_rect_empty(r) {
		return
	}
	if pick_rect_empty(dirty^) {
		dirty^ = r
	} else {
		dirty^ = pick_rect_union(dirty^, r)
	}
}

area_update_selection :: proc(local_x, local_y: int) {
	next := pick_rect_clip(
		pick_rect_from_points(area_picker.drag_start_x, area_picker.drag_start_y, local_x, local_y),
		0,
		0,
		area_picker.width,
		area_picker.height,
	)

	next_label := area_label_rect(next)
	if next == area_picker.sel && next_label == area_picker.label {
		return
	}

	dirty: Pick_Rect
	area_include_dirty(&dirty, pick_rect_expand(area_picker.sel, HANDLE_HALF + 2))
	area_include_dirty(&dirty, pick_rect_expand(next, HANDLE_HALF + 2))
	area_include_dirty(&dirty, area_picker.label)
	area_include_dirty(&dirty, next_label)

	area_picker.sel = next
	area_picker.label = next_label

	area_paint_region(dirty)
	area_draw_label()
	area_present()
}

area_finish_selection :: proc() {
	if area_picker.done {
		return
	}
	area_picker.done = true

	w := area_picker.sel.x1 - area_picker.sel.x0
	h := area_picker.sel.y1 - area_picker.sel.y0
	if w < MIN_SELECTION || h < MIN_SELECTION {
		area_picker.cancelled = true
	} else {
		area_picker.result = {
			x0 = area_picker.origin_x + area_picker.sel.x0,
			y0 = area_picker.origin_y + area_picker.sel.y0,
			x1 = area_picker.origin_x + area_picker.sel.x1,
			y1 = area_picker.origin_y + area_picker.sel.y1,
		}
	}

	_ = win32.DestroyWindow(area_picker.hwnd)
}

area_finish_cancel :: proc() {
	if area_picker.done {
		return
	}
	area_picker.done = true
	area_picker.cancelled = true
	_ = win32.DestroyWindow(area_picker.hwnd)
}

area_wnd_proc :: proc "system" (
	hwnd: win32.HWND,
	msg: win32.UINT,
	wparam: win32.WPARAM,
	lparam: win32.LPARAM,
) -> win32.LRESULT {
	context = runtime.default_context()

	switch msg {
	case win32.WM_SETCURSOR:
		_ = win32.SetCursor(area_picker.cursor)
		return 1
	case win32.WM_MOUSEMOVE:
		if area_picker.dragging {
			area_update_selection(area_client_x(lparam), area_client_y(lparam))
		}
		return 0
	case win32.WM_LBUTTONDOWN:
		if !area_picker.dragging && !area_picker.done {
			area_picker.dragging = true
			area_picker.drag_start_x = area_client_x(lparam)
			area_picker.drag_start_y = area_client_y(lparam)
			area_picker.sel = {}
			area_picker.label = {}
			_ = win32.SetCapture(hwnd)
		}
		return 0
	case win32.WM_LBUTTONUP:
		if area_picker.dragging && !area_picker.done {
			_ = win32.ReleaseCapture()
			area_update_selection(area_client_x(lparam), area_client_y(lparam))
			area_picker.dragging = false
			area_finish_selection()
		}
		return 0
	case win32.WM_RBUTTONDOWN:
		area_finish_cancel()
		return 0
	case win32.WM_KEYDOWN:
		if wparam == win32.VK_ESCAPE {
			area_finish_cancel()
			return 0
		}
		return win32.DefWindowProcW(hwnd, msg, wparam, lparam)
	case win32.WM_CLOSE:
		area_finish_cancel()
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

area_cleanup :: proc() {
	_ = win32.ReleaseCapture()
	if area_picker.old_bmp != nil {
		_ = win32.SelectObject(area_picker.mem_dc, area_picker.old_bmp)
	}
	if area_picker.bmp != nil {
		_ = win32.DeleteObject(win32.HGDIOBJ(area_picker.bmp))
	}
	if area_picker.font != nil {
		_ = win32.DeleteObject(win32.HGDIOBJ(area_picker.font))
	}
	if area_picker.mem_dc != nil {
		_ = win32.DeleteDC(area_picker.mem_dc)
	}
	if area_picker.screen_dc != nil {
		_ = win32.ReleaseDC(nil, area_picker.screen_dc)
	}
	area_picker = {}
}

select_area :: proc() -> (rect: recorder.Rect, ok: bool) {
	_ = win32.SetProcessDpiAwarenessContext(win32.DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2)
	vx := int(win32.GetSystemMetrics(win32.SM_XVIRTUALSCREEN))
	vy := int(win32.GetSystemMetrics(win32.SM_YVIRTUALSCREEN))
	vw := int(win32.GetSystemMetrics(win32.SM_CXVIRTUALSCREEN))
	vh := int(win32.GetSystemMetrics(win32.SM_CYVIRTUALSCREEN))
	if vw <= 0 || vh <= 0 {
		fmt.eprintln("area: virtual screen has no size")
		return {}, false
	}

	area_picker.width = vw
	area_picker.height = vh
	area_picker.origin_x = vx
	area_picker.origin_y = vy
	area_picker.instance = win32.HINSTANCE(win32.GetModuleHandleW(nil))
	area_picker.cursor = win32.LoadCursorW(nil, transmute(win32.LPCWSTR) win32.IDC_CROSS)

	if !area_class_registered {
		wc := win32.WNDCLASSW {
			style         = win32.CS_HREDRAW | win32.CS_VREDRAW,
			lpfnWndProc   = area_wnd_proc,
			hInstance     = area_picker.instance,
			hCursor       = area_picker.cursor,
			lpszClassName = win32.L(AREA_CLASS_NAME),
		}
		if win32.RegisterClassW(&wc) == 0 {
			fmt.eprintln("area: RegisterClassW failed")
			area_picker = {}
			return {}, false
		}
		area_class_registered = true
	}

	area_picker.hwnd = win32.CreateWindowExW(
		win32.WS_EX_TOPMOST | win32.WS_EX_TOOLWINDOW | win32.WS_EX_LAYERED,
		win32.L(AREA_CLASS_NAME),
		win32.L(AREA_WINDOW_TITLE),
		win32.WS_POPUP,
		win32.INT(vx),
		win32.INT(vy),
		win32.INT(vw),
		win32.INT(vh),
		nil,
		nil,
		area_picker.instance,
		nil,
	)
	if area_picker.hwnd == nil {
		fmt.eprintln("area: CreateWindowExW failed")
		area_picker = {}
		return {}, false
	}

	area_picker.screen_dc = win32.GetDC(nil)
	if area_picker.screen_dc == nil {
		fmt.eprintln("area: GetDC failed")
		area_cleanup()
		return {}, false
	}
	area_picker.mem_dc = win32.CreateCompatibleDC(area_picker.screen_dc)
	if area_picker.mem_dc == nil {
		fmt.eprintln("area: CreateCompatibleDC failed")
		area_cleanup()
		return {}, false
	}

	bmi: win32.BITMAPINFO
	bmi.bmiHeader.biSize = win32.DWORD(size_of(win32.BITMAPINFOHEADER))
	bmi.bmiHeader.biWidth = win32.LONG(vw)
	bmi.bmiHeader.biHeight = -win32.LONG(vh)
	bmi.bmiHeader.biPlanes = 1
	bmi.bmiHeader.biBitCount = 32
	bmi.bmiHeader.biCompression = win32.BI_RGB

	bits: ^rawptr
	area_picker.bmp = win32.CreateDIBSection(
		area_picker.screen_dc,
		&bmi,
		win32.DIB_RGB_COLORS,
		&bits,
		nil,
		0,
	)
	if area_picker.bmp == nil || bits == nil {
		fmt.eprintln("area: CreateDIBSection failed")
		area_cleanup()
		return {}, false
	}
	area_picker.bits = cast([^]u32)bits
	area_picker.old_bmp = win32.SelectObject(area_picker.mem_dc, win32.HGDIOBJ(area_picker.bmp))

	area_picker.font = win32.CreateFontW(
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
	area_measure_label()

	area_paint_region({0, 0, vw, vh})
	area_draw_label()
	area_present()

	_ = win32.ShowWindow(area_picker.hwnd, win32.SW_SHOW)
	_ = win32.SetForegroundWindow(area_picker.hwnd)
	_ = win32.SetFocus(area_picker.hwnd)

	msg: win32.MSG
	for {
		ret := win32.GetMessageW(&msg, nil, 0, 0)
		if ret == 0 || ret == -1 {
			break
		}
		_ = win32.TranslateMessage(&msg)
		_ = win32.DispatchMessageW(&msg)
	}

	if area_picker.done && !area_picker.cancelled {
		rect = {
			x = area_picker.result.x0,
			y = area_picker.result.y0,
			w = area_picker.result.x1 - area_picker.result.x0,
			h = area_picker.result.y1 - area_picker.result.y0,
		}
		ok = true
	}

	area_cleanup()
	return
}
