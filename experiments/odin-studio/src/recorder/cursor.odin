package recorder

import "core:mem"

import win32 "core:sys/windows"

CURSOR_SHOWING :: 0x00000001
DI_NORMAL      :: 0x00000003
BI_RGB         :: 0x00000000
DIB_RGB_COLORS :: 0

Cursor_Overlay :: struct {
	dc:          win32.HDC,
	dib:         win32.HBITMAP,
	old_bitmap:  win32.HGDIOBJ,
	bits:        [^]u32,
	size:        int,
	initialized: bool,
}

cursor_init :: proc(c: ^Cursor_Overlay) {
	if c.initialized {
		return
	}
	size := int(win32.GetSystemMetrics(win32.SM_CXCURSOR))
	if size <= 0 {
		size = 32
	}
	size = clamp(size, 16, 256)

	screen_dc := win32.GetDC(nil)
	if screen_dc == nil {
		return
	}
	dc := win32.CreateCompatibleDC(screen_dc)
	_ = win32.ReleaseDC(nil, screen_dc)
	if dc == nil {
		return
	}

	bmi: win32.BITMAPINFO
	bmi.bmiHeader.biSize = size_of(win32.BITMAPINFOHEADER)
	bmi.bmiHeader.biWidth = win32.LONG(size)
	bmi.bmiHeader.biHeight = -win32.LONG(size)
	bmi.bmiHeader.biPlanes = 1
	bmi.bmiHeader.biBitCount = 32
	bmi.bmiHeader.biCompression = BI_RGB

	bits: rawptr
	dib := win32.CreateDIBSection(dc, &bmi, DIB_RGB_COLORS, cast(^^win32.VOID)&bits, nil, 0)
	if dib == nil || bits == nil {
		if dib != nil {
			_ = win32.DeleteObject(win32.HGDIOBJ(dib))
		}
		_ = win32.DeleteDC(dc)
		return
	}

	c.dc = dc
	c.dib = dib
	c.old_bitmap = win32.SelectObject(dc, win32.HGDIOBJ(dib))
	c.bits = cast([^]u32)bits
	c.size = size
	c.initialized = true
}

cursor_draw :: proc(
	c: ^Cursor_Overlay,
	frame: []u8,
	frame_w, frame_h: int,
	content_w, content_h: int,
	screen_x, screen_y: int,
) {
	if !c.initialized || len(frame) == 0 {
		return
	}
	if content_w <= 0 || content_h <= 0 || frame_w <= 0 || frame_h <= 0 {
		return
	}

	info: win32.CURSORINFO
	info.cbSize = size_of(win32.CURSORINFO)
	if !win32.GetCursorInfo(&info) || info.flags & CURSOR_SHOWING == 0 {
		return
	}

	cx := int(info.ptScreenPos.x) - screen_x
	cy := int(info.ptScreenPos.y) - screen_y
	x0 := max(cx, 0)
	y0 := max(cy, 0)
	x1 := min(cx + c.size, content_w)
	y1 := min(cy + c.size, content_h)
	if x1 <= x0 || y1 <= y0 {
		return
	}

	mem.set(rawptr(c.bits), 0, c.size * c.size * 4)
	for y in y0 ..< y1 {
		dst_row := uintptr(c.bits) + uintptr((y - cy) * c.size * 4)
		dst := dst_row + uintptr((x0 - cx) * 4)
		src := uintptr(raw_data(frame)) + uintptr((y * frame_w + x0) * 4)
		mem.copy(rawptr(dst), rawptr(src), (x1 - x0) * 4)
	}

	_ = DrawIconEx(c.dc, 0, 0, win32.HICON(info.hCursor), 0, 0, 0, nil, DI_NORMAL)

	for y in y0 ..< y1 {
		dst := uintptr(raw_data(frame)) + uintptr((y * frame_w + x0) * 4)
		src_row := uintptr(c.bits) + uintptr((y - cy) * c.size * 4)
		src := src_row + uintptr((x0 - cx) * 4)
		mem.copy(rawptr(dst), rawptr(src), (x1 - x0) * 4)
	}
}

cursor_close :: proc(c: ^Cursor_Overlay) {
	if c.dc != nil {
		if c.old_bitmap != nil {
			_ = win32.SelectObject(c.dc, c.old_bitmap)
		}
		_ = win32.DeleteDC(c.dc)
	}
	if c.dib != nil {
		_ = win32.DeleteObject(win32.HGDIOBJ(c.dib))
	}
	c^ = {}
}
