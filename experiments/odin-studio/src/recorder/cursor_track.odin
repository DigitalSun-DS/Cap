package recorder

import win32 "core:sys/windows"

import "../cursor"

capture_frame_rect :: proc(c: ^Capture) -> (x, y, w, h: f64, ok: bool) {
	if c == nil {
		return 0, 0, 0, 0, false
	}
	switch c.backend {
	case .WGC:
		if rect, rect_ok := window_rect(c.source.window); rect_ok {
			w = f64(rect.w)
			h = f64(rect.h)
			if c.wgc.content_w > 0 && c.wgc.content_h > 0 {
				w = f64(c.wgc.content_w)
				h = f64(c.wgc.content_h)
			}
			return f64(rect.x), f64(rect.y), w, h, true
		}
	case .DXGI:
		if c.crop.w > 0 && c.crop.h > 0 {
			return f64(c.output_origin[0] + c.crop.x),
				f64(c.output_origin[1] + c.crop.y),
				f64(c.crop.w),
				f64(c.crop.h),
				true
		}
	}
	return 0, 0, 0, 0, false
}

capture_cursor_presses :: proc() -> cursor.Buttons {
	presses: cursor.Buttons
	if win32.GetAsyncKeyState(win32.VK_LBUTTON) & 1 != 0 {
		presses += {.Left}
	}
	if win32.GetAsyncKeyState(win32.VK_RBUTTON) & 1 != 0 {
		presses += {.Right}
	}
	if win32.GetAsyncKeyState(win32.VK_MBUTTON) & 1 != 0 {
		presses += {.Middle}
	}
	return presses
}

cursor_capture_sample :: proc(recorder: ^cursor.Recorder, c: ^Capture, elapsed_s: f64) {
	x, y, w, h, rect_ok := capture_frame_rect(c)
	if !rect_ok || w <= 0 || h <= 0 {
		return
	}

	info: win32.CURSORINFO
	info.cbSize = size_of(win32.CURSORINFO)
	if !win32.GetCursorInfo(&info) || info.flags & CURSOR_SHOWING == 0 {
		return
	}

	u := (f64(info.ptScreenPos.x) - x) / w
	v := (f64(info.ptScreenPos.y) - y) / h
	if u < -cursor.EDGE_MARGIN || u > 1 + cursor.EDGE_MARGIN ||
	   v < -cursor.EDGE_MARGIN || v > 1 + cursor.EDGE_MARGIN {
		return
	}

	_ = cursor.record(recorder, elapsed_s, u, v, capture_cursor_presses())
}
