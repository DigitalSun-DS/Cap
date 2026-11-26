package recorder

import "core:fmt"
import "core:mem"

import win32 "core:sys/windows"

import "base:runtime"

import dxgi "vendor:directx/dxgi"

Source_Kind :: enum u8 {
	Display,
	Window,
	Area,
}

Rect :: struct {
	x, y, w, h: int,
}

Rect_Edges :: struct {
	left, top, right, bottom: int,
}

Source :: struct {
	kind:           Source_Kind,
	display_index:  int,
	window:         win32.HWND,
	area:           Rect,
	follow_window:  bool,
}

Display_Info :: struct {
	index:    int,
	name:     string,
	rect:     Rect,
	primary:  bool,
}

Window_Info :: struct {
	hwnd:  win32.HWND,
	title: string,
	rect:  Rect,
}

rect_edges :: proc(r: Rect) -> Rect_Edges {
	return {r.x, r.y, r.x + r.w, r.y + r.h}
}

rect_from_edges :: proc(e: Rect_Edges) -> Rect {
	return {e.left, e.top, max(e.right - e.left, 0), max(e.bottom - e.top, 0)}
}

rect_intersect :: proc(a, b: Rect) -> (Rect, bool) {
	e := Rect_Edges {
		left   = max(a.x, b.x),
		top    = max(a.y, b.y),
		right  = min(a.x + a.w, b.x + b.w),
		bottom = min(a.y + a.h, b.y + b.h),
	}
	if e.right <= e.left || e.bottom <= e.top {
		return {}, false
	}
	return rect_from_edges(e), true
}

rect_area :: proc(r: Rect) -> int {
	if r.w <= 0 || r.h <= 0 {
		return 0
	}
	return r.w * r.h
}

rect_contains :: proc(r: Rect, x, y: int) -> bool {
	return x >= r.x && y >= r.y && x < r.x + r.w && y < r.y + r.h
}

rect_even :: proc(r: Rect) -> Rect {
	return {r.x, r.y, r.w & ~int(1), r.h & ~int(1)}
}

rect_is_even :: proc(r: Rect) -> bool {
	return r.x % 2 == 0 && r.y % 2 == 0 && r.w % 2 == 0 && r.h % 2 == 0
}

window_rect :: proc(hwnd: win32.HWND) -> (Rect, bool) {
	if hwnd == nil || !win32.IsWindow(hwnd) {
		return {}, false
	}
	rect: win32.RECT
	hr := win32.DwmGetWindowAttribute(
		hwnd,
		u32(win32.DWMWINDOWATTRIBUTE.DWMWA_EXTENDED_FRAME_BOUNDS),
		&rect,
		size_of(rect),
	)
	if hr < 0 || rect.right <= rect.left || rect.bottom <= rect.top {
		if !win32.GetWindowRect(hwnd, &rect) {
			return {}, false
		}
	}
	w := int(rect.right - rect.left)
	h := int(rect.bottom - rect.top)
	if w <= 0 || h <= 0 {
		return {}, false
	}
	return {int(rect.left), int(rect.top), w, h}, true
}

window_is_minimized :: proc(hwnd: win32.HWND) -> bool {
	return bool(win32.IsIconic(hwnd))
}

restore_window :: proc(hwnd: win32.HWND) {
	if hwnd == nil || !win32.IsWindow(hwnd) {
		return
	}
	if win32.IsIconic(hwnd) {
		_ = win32.ShowWindow(hwnd, win32.SW_RESTORE)
	}
	_ = win32.SetForegroundWindow(hwnd)
	_ = win32.SetWindowPos(
		hwnd,
		win32.HWND_TOP,
		0,
		0,
		0,
		0,
		win32.SWP_NOMOVE | win32.SWP_NOSIZE | win32.SWP_NOACTIVATE,
	)
}

display_factory :: proc() -> (^dxgi.IFactory1, string) {
	raw_factory: rawptr
	hr := dxgi.CreateDXGIFactory1(dxgi.IFactory1_UUID, &raw_factory)
	if !hr_ok(hr) {
		return nil, fmt.tprintf("CreateDXGIFactory1: 0x%x", u32(hr))
	}
	return cast(^dxgi.IFactory1)raw_factory, ""
}

list_displays :: proc(allocator := context.allocator) -> []Display_Info {
	factory, err := display_factory()
	if err != "" {
		return nil
	}
	defer com_release(rawptr(factory))

	items: [dynamic]Display_Info
	items.allocator = allocator
	index := 0

	for ai := u32(0); ; ai += 1 {
		adapter: ^dxgi.IAdapter1
		if !hr_ok(factory->EnumAdapters1(ai, &adapter)) {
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
			com_release(rawptr(output))
			if !desc.AttachedToDesktop {
				continue
			}

			w := int(desc.DesktopCoordinates.right - desc.DesktopCoordinates.left)
			h := int(desc.DesktopCoordinates.bottom - desc.DesktopCoordinates.top)
			if w <= 0 || h <= 0 {
				continue
			}
			x := int(desc.DesktopCoordinates.left)
			y := int(desc.DesktopCoordinates.top)
			primary := x == 0 && y == 0

			name := fmt.aprintf(
				"Display %d — %dx%d%s",
				index + 1,
				w,
				h,
				primary ? " (primary)" : "",
				allocator = allocator,
			)
			append(
				&items,
				Display_Info {
					index = index,
					name = name,
					rect = {x, y, w, h},
					primary = primary,
				},
			)
			index += 1
		}

		com_release(rawptr(adapter))
	}

	return items[:]
}

free_displays :: proc(infos: []Display_Info, allocator := context.allocator) {
	for info in infos {
		delete(info.name, allocator)
	}
	delete(infos, allocator)
}

Window_Collector :: struct {
	items:     [dynamic]Window_Info,
	allocator: mem.Allocator,
	self_pid:  win32.DWORD,
}

shell_window_classes := [?]string {
	"Progman",
	"WorkerW",
	"Shell_TrayWnd",
	"Shell_SecondaryTrayWnd",
	"Windows.UI.Core.CoreWindow",
	"ApplicationManager_DesktopShellWindow",
}

is_shell_window_class :: proc(class: string) -> bool {
	for skip in shell_window_classes {
		if class == skip {
			return true
		}
	}
	return false
}

enum_window_cb :: proc "system" (hwnd: win32.HWND, lparam: win32.LPARAM) -> win32.BOOL {
	context = runtime.default_context()

	collector := cast(^Window_Collector)uintptr(lparam)
	if collector == nil || len(collector.items) >= 64 {
		return true
	}
	if !win32.IsWindowVisible(hwnd) || win32.IsIconic(hwnd) {
		return true
	}

	pid: win32.DWORD
	_ = win32.GetWindowThreadProcessId(hwnd, &pid)
	if pid == collector.self_pid {
		return true
	}

	ex_style := u32(win32.GetWindowLongW(hwnd, win32.GWL_EXSTYLE))
	if ex_style & u32(win32.WS_EX_TOOLWINDOW) != 0 {
		return true
	}

	cloaked: win32.DWORD
	if win32.DwmGetWindowAttribute(
		   hwnd,
		   u32(win32.DWMWINDOWATTRIBUTE.DWMWA_CLOAKED),
		   &cloaked,
		   size_of(cloaked),
	   ) >= 0 &&
	   cloaked != 0 {
		return true
	}

	title_len := win32.GetWindowTextLengthW(hwnd)
	if title_len <= 0 || title_len > 512 {
		return true
	}
	title_buf: [513]u16
	n := win32.GetWindowTextW(hwnd, &title_buf[0], len(title_buf))
	if n <= 0 {
		return true
	}

	class_buf: [128]u16
	cn := win32.GetClassNameW(hwnd, &class_buf[0], len(class_buf))
	if cn > 0 {
		class, class_err := win32.utf16_to_utf8_alloc(class_buf[:cn], context.temp_allocator)
		if class_err == nil && is_shell_window_class(class) {
			return true
		}
	}

	rect, ok := window_rect(hwnd)
	if !ok || rect.w < 80 || rect.h < 50 {
		return true
	}

	title, err := win32.utf16_to_utf8_alloc(title_buf[:n], collector.allocator)
	if err != nil || len(title) == 0 {
		return true
	}

	append(&collector.items, Window_Info {hwnd = hwnd, title = title, rect = rect})
	return true
}

list_windows :: proc(allocator := context.allocator) -> []Window_Info {
	collector := Window_Collector {
		allocator = allocator,
		self_pid  = win32.GetCurrentProcessId(),
	}
	collector.items.allocator = allocator
	_ = win32.EnumWindows(enum_window_cb, win32.LPARAM(uintptr(&collector)))
	return collector.items[:]
}

free_windows :: proc(infos: []Window_Info, allocator := context.allocator) {
	for info in infos {
		delete(info.title, allocator)
	}
	delete(infos, allocator)
}

window_title :: proc(hwnd: win32.HWND, allocator := context.allocator) -> string {
	if hwnd == nil || !win32.IsWindow(hwnd) {
		return ""
	}
	title_len := win32.GetWindowTextLengthW(hwnd)
	if title_len <= 0 || title_len > 512 {
		return ""
	}
	buf: [513]u16
	n := win32.GetWindowTextW(hwnd, &buf[0], len(buf))
	if n <= 0 {
		return ""
	}
	title, err := win32.utf16_to_utf8_alloc(buf[:n], allocator)
	if err != nil {
		return ""
	}
	return title
}

source_title :: proc(source: Source, allocator := context.allocator) -> string {
	switch source.kind {
	case .Display:
		return fmt.aprintf("Display %d", source.display_index + 1, allocator = allocator)
	case .Window:
		title := window_title(source.window, allocator)
		if title == "" {
			return fmt.aprintf("Window", allocator = allocator)
		}
		return title
	case .Area:
		return fmt.aprintf(
			"Area %dx%d at %d,%d",
			source.area.w,
			source.area.h,
			source.area.x,
			source.area.y,
			allocator = allocator,
		)
	}
	return ""
}

source_from_window :: proc(hwnd: win32.HWND, follow := true) -> Source {
	return {kind = .Window, window = hwnd, follow_window = follow}
}

source_from_area :: proc(rect: Rect) -> Source {
	area := rect_even(rect)
	if area.w < 2 {
		area.w = 2
	}
	if area.h < 2 {
		area.h = 2
	}
	return {kind = .Area, area = area}
}

display_at :: proc(infos: []Display_Info, x, y: int) -> int {
	for info in infos {
		if rect_contains(info.rect, x, y) {
			return info.index
		}
	}
	return -1
}
