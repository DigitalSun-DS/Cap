package bui

import "core:c"

foreign import bui_kit "../lib/bui_kit.lib"
foreign import bui_gpu "../lib/bui_gpu.lib"
foreign import bui_core "../lib/bui_core.lib"

BKNode :: struct {}
BKContext :: struct {}
BKWindow :: struct {}
BuiRaster :: struct {}

BK_SHIFT :: 1
BK_CTRL :: 2
BK_ALT :: 4
BK_BUTTON1 :: 8
BK_BUTTON2 :: 16
BK_BUTTON3 :: 32
BK_FROM_TOUCH :: 64

BK_CURSOR_DEFAULT :: 0
BK_CURSOR_EW :: 1
BK_CURSOR_NS :: 2
BK_CURSOR_TEXT :: 3
BK_CURSOR_CROSSHAIR :: 4
BK_CURSOR_HAND :: 5
BK_CURSOR_MOVE :: 6
BK_CURSOR_NONE :: 7
BK_CURSOR_NESW :: 8
BK_CURSOR_NWSE :: 9
BK_CURSOR_NOT_ALLOWED :: 10
BK_CURSOR_WAIT :: 11
BK_CURSOR_PROGRESS :: 12

BK_EV_CHANGE :: 1
BK_EV_CLICK :: 2
BK_EV_CALL :: 3
BK_EV_RENAME :: 4
BK_EV_ACTIVATE :: 5
BK_EV_TOGGLE :: 6
BK_EV_BROWSE :: 7
BK_EV_PRESS :: 8
BK_EV_RELEASE :: 9
BK_EV_DOUBLE :: 10
BK_EV_MOTION :: 11
BK_EV_ENTER :: 12
BK_EV_LEAVE :: 13
BK_EV_KEY :: 14
BK_EV_WHEEL :: 15
BK_EV_SUBMIT :: 16
BK_EV_VIEW :: 17
BK_EV_SCROLL :: 18
BK_EV_CONFIGURE :: 19
BK_EV_KEYRELEASE :: 20
BK_EV_AREA :: 21
BK_EV_MOVE :: 22
BK_EV_RESIZE :: 23
BK_EV_A11Y_TREE :: 24
BK_EV_A11Y_ACTION :: 25
BK_EV_GESTURE :: 26

BKHost :: struct {
	data:          rawptr,
	request:       proc "c" (data: rawptr),
	set_cursor:    proc "c" (data: rawptr, cursor: c.int),
	warp:          proc "c" (data: rawptr, x, y: c.int),
	clipboard_get: proc "c" (data: rawptr) -> cstring,
	clipboard_set: proc "c" (data: rawptr, text: cstring),
	schedule:      proc "c" (data: rawptr, ms, timer: c.int),
	emit:          proc "c" (data: rawptr, node: ^BKNode, kind: c.int, ref: rawptr, a, b: f64),
}

BKWindowCallbacks :: struct {
	data:     rawptr,
	on_timer: proc "c" (data: rawptr, win: ^BKWindow, id: c.int),
	on_close: proc "c" (data: rawptr, win: ^BKWindow) -> c.int,
	on_frame: proc "c" (data: rawptr, win: ^BKWindow),
	on_focus: proc "c" (data: rawptr, win: ^BKWindow, active: c.int),
}

foreign bui_kit {
	BK_version :: proc "c" () -> c.int ---
	BK_version_string :: proc "c" () -> cstring ---
	BK_set_theme :: proc "c" (name: cstring) -> c.int ---
	BK_theme_name :: proc "c" () -> cstring ---
	BK_set_font :: proc "c" (family: cstring) ---
	BK_set_font_size :: proc "c" (points: f32) ---
	BK_set_scale :: proc "c" (scale: f32) ---
	BK_set_animations :: proc "c" (enabled: c.int) ---
	BK_node_new :: proc "c" (kind: cstring) -> ^BKNode ---
	BK_node_free :: proc "c" (node: ^BKNode) ---
	BK_node_add :: proc "c" (parent, child: ^BKNode, index: c.int) -> c.int ---
	BK_node_child :: proc "c" (node: ^BKNode, i: c.int) -> ^BKNode ---
	BK_node_type :: proc "c" (node: ^BKNode) -> cstring ---
	BK_set_num :: proc "c" (node: ^BKNode, key: cstring, value: f64) -> c.int ---
	BK_set_str :: proc "c" (node: ^BKNode, key, value: cstring) -> c.int ---
	BK_set_strs :: proc "c" (node: ^BKNode, key: cstring, values: ^cstring, n: c.int) -> c.int ---
	BK_get_num :: proc "c" (node: ^BKNode, key: cstring) -> f64 ---
	BK_get_str :: proc "c" (node: ^BKNode, key: cstring) -> cstring ---
	BK_context_new :: proc "c" (root: ^BKNode) -> ^BKContext ---
	BK_context_free :: proc "c" (ctx: ^BKContext) ---
	BK_context_set_host :: proc "c" (ctx: ^BKContext, host: ^BKHost) ---
	BK_window_supported :: proc "c" () -> c.int ---
	BK_window_new :: proc "c" (ctx: ^BKContext, title: cstring, width, height: c.int) -> ^BKWindow ---
	BK_window_free :: proc "c" (win: ^BKWindow) ---
	BK_window_set_callbacks :: proc "c" (win: ^BKWindow, callbacks: ^BKWindowCallbacks) ---
	BK_window_show :: proc "c" (win: ^BKWindow) ---
	BK_window_set_title :: proc "c" (win: ^BKWindow, title: cstring) ---
	BK_window_set_gpu :: proc "c" (win: ^BKWindow, on: c.int) ---
	BK_window_get_size :: proc "c" (win: ^BKWindow, width, height: ^c.int) ---
	BK_window_timer :: proc "c" (win: ^BKWindow, ms: c.int) -> c.int ---
	BK_window_cancel_timer :: proc "c" (win: ^BKWindow, id: c.int) ---
	BK_window_request_frame :: proc "c" (win: ^BKWindow, vsync: c.int) ---
	BK_window_render_now :: proc "c" (win: ^BKWindow) ---
	BK_window_pump :: proc "c" () -> c.int ---
	BK_window_run :: proc "c" () ---
	BK_window_quit :: proc "c" () ---
	BK_animating :: proc "c" (ctx: ^BKContext) -> c.int ---
	BK_needs_render :: proc "c" (ctx: ^BKContext) -> c.int ---
	BK_render :: proc "c" (ctx: ^BKContext, raster: ^BuiRaster, w, h, full: c.int) -> c.int ---
	BK_timer :: proc "c" (ctx: ^BKContext, timer: c.int) ---
	BK_theme_color :: proc "c" (key: cstring, rgba: [^]f32) -> c.int ---
}

foreign bui_gpu {
	BUI_raster_create :: proc "c" (width, height: c.int) -> ^BuiRaster ---
	BUI_raster_free :: proc "c" (r: ^BuiRaster) ---
	BUI_raster_width :: proc "c" (r: ^BuiRaster) -> c.int ---
	BUI_raster_height :: proc "c" (r: ^BuiRaster) -> c.int ---
	BUI_raster_pixels :: proc "c" (r: ^BuiRaster) -> [^]u32 ---
}

is_version_at_least :: proc(major, minor, patch: c.int) -> bool {
	return BK_version() >= major * 10000 + minor * 100 + patch
}

node :: proc(kind: cstring) -> ^BKNode {
	return BK_node_new(kind)
}

add :: proc(parent, child: ^BKNode, index: c.int = -1) -> bool {
	return BK_node_add(parent, child, index) != 0
}

child :: proc(parent: ^BKNode, index: c.int) -> ^BKNode {
	return BK_node_child(parent, index)
}

set_num :: proc(n: ^BKNode, key: cstring, value: f64) -> bool {
	return BK_set_num(n, key, value) != 0
}

set_str :: proc(n: ^BKNode, key, value: cstring) -> bool {
	return BK_set_str(n, key, value) != 0
}

set_items :: proc(n: ^BKNode, items: []cstring) -> bool {
	if len(items) == 0 {
		return BK_set_strs(n, "items", nil, 0) != 0
	}
	return BK_set_strs(n, "items", &items[0], c.int(len(items))) != 0
}

get_num :: proc(n: ^BKNode, key: cstring) -> f64 {
	return BK_get_num(n, key)
}

get_str :: proc(n: ^BKNode, key: cstring) -> cstring {
	return BK_get_str(n, key)
}
