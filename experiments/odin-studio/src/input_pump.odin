package main

import win32 "core:sys/windows"

import "bui"

input_pumping: bool

input_dispatch_messages :: proc(hwnd: win32.HWND, lo, hi: win32.UINT) {
	msg: win32.MSG
	for win32.PeekMessageW(&msg, hwnd, lo, hi, win32.PM_REMOVE) {
		_ = win32.TranslateMessage(&msg)
		_ = win32.DispatchMessageW(&msg)
	}
}

input_dispatch_one :: proc(hwnd: win32.HWND, id: win32.UINT) {
	input_dispatch_messages(hwnd, id, id)
}

// BUI posts its next render from inside the render handler; with the player
// requesting frames at display rate that queue can run ahead of mouse, keyboard
// and activation messages until playback ends. Drain input from the frame
// callback, which BUI runs before it renders, so handlers still join this frame
// and the editor stays interactive while the preview is playing.
input_pump :: proc(win: ^bui.BKWindow) {
	if win == nil || input_pumping {
		return
	}
	hwnd := win32.HWND(bui.BK_window_handle(win))
	if hwnd == nil {
		return
	}
	input_pumping = true
	defer input_pumping = false
	input_dispatch_messages(hwnd, 0x0200, 0x020E)
	input_dispatch_messages(hwnd, win32.WM_KEYFIRST, win32.WM_KEYLAST)
	input_dispatch_one(hwnd, win32.WM_ACTIVATE)
	input_dispatch_one(hwnd, win32.WM_SETFOCUS)
	input_dispatch_one(hwnd, win32.WM_KILLFOCUS)
	input_dispatch_one(hwnd, win32.WM_MOUSEACTIVATE)
	input_dispatch_one(hwnd, win32.WM_CAPTURECHANGED)
}
