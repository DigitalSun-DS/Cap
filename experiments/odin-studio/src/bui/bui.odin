package bui

import "core:c"

foreign import bui_kit "../lib/bui_kit.lib"
foreign import bui_gpu "../lib/bui_gpu.lib"
foreign import bui_core "../lib/bui_core.lib"

_ :: bui_core // linked by bui_kit; this subset binds no symbol from it

BKNode :: struct {}
BKContext :: struct {}
BKWindow :: struct {}
BuiRaster :: struct {}
BKVideo :: struct {}
BKImBuf :: struct {}

BKImageStats :: struct {
	bytes, budget:      c.size_t,
	entries, pending:   c.int,
	decoded, failed:    c.int,
	cancelled, evicted: c.int,
	decode_ms:          f64,
}

BK_FIT_FILL :: 0
BK_FIT_CONTAIN :: 1
BK_FIT_COVER :: 2
BK_FIT_NONE :: 3
BK_FIT_SCALE_DOWN :: 4

BK_GEOM_NONE :: 0
BK_GEOM_PACK :: 1
BK_GEOM_GRID :: 2
BK_GEOM_PLACE :: 3

BK_VIDEO_LOADING :: 0
BK_VIDEO_PLAYING :: 1
BK_VIDEO_PAUSED :: 2
BK_VIDEO_ENDED :: 3
BK_VIDEO_ERROR :: 4

BK_CUSTOM_PRESS :: 1
BK_CUSTOM_RELEASE :: 2
BK_CUSTOM_MOTION :: 3
BK_CUSTOM_LEAVE :: 4
BK_CUSTOM_WHEEL :: 5
BK_CUSTOM_KEY :: 6
BK_CUSTOM_KEYUP :: 7
BK_CUSTOM_FOCUS :: 8
BK_CUSTOM_BLUR :: 9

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

BUI_PIXMAP_ARGB :: 0
BUI_PIXMAP_NV12_BT601 :: 1
BUI_PIXMAP_NV12_BT709 :: 2
BUI_PIXMAP_TEXTURE :: 3

BUI_IMAGE_NEAREST :: 1 << 0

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
	hit_test: proc "c" (data: rawptr, win: ^BKWindow, x, y: c.int) -> c.int,
}

BKCustomEvent :: struct {
	type:        c.int,
	x, y:        f32,
	button:      c.int,
	mods:        c.int,
	clicks:      c.int,
	wheel_x:     f32,
	wheel_y:     f32,
	text:        cstring,
	keysym:      cstring,
	touch_id:    c.int,
	touch_phase: c.int,
	magnify:     f32,
	rotate:      f32,
}

BKCustomClass :: struct {
	event:     proc "c" (data: rawptr, node: ^BKNode, e: ^BKCustomEvent) -> c.int,
	frame:     proc "c" (data: rawptr, node: ^BKNode),
	draw:      proc "c" (data: rawptr, node: ^BKNode, r: ^BuiRaster, rect: [^]c.int),
	on_free:   proc "c" (data: rawptr, node: ^BKNode),
	natural_w: c.int,
	natural_h: c.int,
}

BuiPixmap :: struct {
	px:     [^]u32,
	w, h:   c.int,
	key:    u64,
	format: c.int,
	stream: u64,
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
	BK_node_invalidate :: proc "c" (node: ^BKNode) ---
	BK_node_relayout :: proc "c" (node: ^BKNode) ---
	BK_node_rect :: proc "c" (node: ^BKNode, rect: ^c.int) ---
	BK_geom_set_manager :: proc "c" (node: ^BKNode, manager: c.int) ---
	BK_geom_set :: proc "c" (node: ^BKNode, key: cstring, value: f64) -> c.int ---
	BK_unit :: proc "c" () -> c.int ---
	BK_node_set_video :: proc "c" (node: ^BKNode, video: ^BKVideo, fit: c.int) ---
	BK_video_new :: proc "c" (src: cstring) -> ^BKVideo ---
	BK_video_free :: proc "c" (video: ^BKVideo) ---
	BK_video_play :: proc "c" (video: ^BKVideo) ---
	BK_video_pause :: proc "c" (video: ^BKVideo) ---
	BK_video_seek :: proc "c" (video: ^BKVideo, seconds: f64) ---
	BK_video_set_rate :: proc "c" (video: ^BKVideo, rate: f64) ---
	BK_video_set_loop :: proc "c" (video: ^BKVideo, loop: c.int) ---
	BK_video_set_controls :: proc "c" (video: ^BKVideo, on: c.int) ---
	BK_video_state :: proc "c" (video: ^BKVideo) -> c.int ---
	BK_video_time :: proc "c" (video: ^BKVideo) -> f64 ---
	BK_video_duration :: proc "c" (video: ^BKVideo) -> f64 ---
	BK_video_size :: proc "c" (video: ^BKVideo, w, h: ^c.int) -> c.int ---
	BK_image_poll :: proc "c" () -> c.int ---
	BK_image_stats :: proc "c" (stats: ^BKImageStats) ---
	BK_custom_set :: proc "c" (node: ^BKNode, cls: ^BKCustomClass, data: rawptr) -> c.int ---
	BK_custom_data :: proc "c" (node: ^BKNode) -> rawptr ---
	BK_custom_request_frame :: proc "c" (node: ^BKNode, ms: c.int) ---
	BK_custom_set_cursor :: proc "c" (node: ^BKNode, cursor: c.int) ---
	BK_node_set_image_source :: proc "c" (node: ^BKNode, src: cstring, fit: c.int) ---
	BK_node_set_imbuf :: proc "c" (node: ^BKNode, ib: ^BKImBuf) ---
	BK_imbuf_decode :: proc "c" (data: rawptr, len: c.size_t, max_w, max_h: c.int) -> ^BKImBuf ---
	BK_imbuf_from_argb :: proc "c" (argb: [^]u32, w, h: c.int) -> ^BKImBuf ---
	BK_imbuf_load :: proc "c" (path: cstring, max_w, max_h: c.int) -> ^BKImBuf ---
	BK_imbuf_free :: proc "c" (ib: ^BKImBuf) ---
	BK_imbuf_set_stream :: proc "c" (ib: ^BKImBuf, stream: u64) ---
	BK_imbuf_size :: proc "c" (ib: ^BKImBuf, w, h: ^c.int) -> c.int ---
	BK_imbuf_pixels :: proc "c" (ib: ^BKImBuf, frame: c.int) -> [^]u32 ---
	BK_file_dialog :: proc "c" (
		title: cstring,
		mode: c.int,
		dir: cstring,
		file: cstring,
		filters: [^]cstring,
		nfilters: c.int,
		multiple: c.int,
		r_paths: ^[^]cstring,
	) -> c.int ---
	BK_file_dialog_free :: proc "c" (paths: [^]cstring) ---
	BK_set_num :: proc "c" (node: ^BKNode, key: cstring, value: f64) -> c.int ---
	BK_set_str :: proc "c" (node: ^BKNode, key, value: cstring) -> c.int ---
	BK_set_strs :: proc "c" (node: ^BKNode, key: cstring, values: ^cstring, n: c.int) -> c.int ---
	BK_get_num :: proc "c" (node: ^BKNode, key: cstring) -> f64 ---
	BK_get_str :: proc "c" (node: ^BKNode, key: cstring) -> cstring ---
	BK_context_new :: proc "c" (root: ^BKNode) -> ^BKContext ---
	BK_context_free :: proc "c" (ctx: ^BKContext) ---
	BK_context_set_host :: proc "c" (ctx: ^BKContext, host: ^BKHost) ---
	BK_bind :: proc "c" (ctx: ^BKContext, combo: cstring, ref: rawptr) ---
	BK_window_supported :: proc "c" () -> c.int ---
	BK_window_new :: proc "c" (ctx: ^BKContext, title: cstring, width, height: c.int) -> ^BKWindow ---
	BK_window_close :: proc "c" (win: ^BKWindow) ---
	BK_window_free :: proc "c" (win: ^BKWindow) ---
	BK_window_set_callbacks :: proc "c" (win: ^BKWindow, callbacks: ^BKWindowCallbacks) ---
	BK_window_show :: proc "c" (win: ^BKWindow) ---
	BK_window_set_title :: proc "c" (win: ^BKWindow, title: cstring) ---
	BK_window_set_gpu :: proc "c" (win: ^BKWindow, on: c.int) ---
	BK_window_gpu :: proc "c" (win: ^BKWindow) -> c.int ---
	BK_window_frames :: proc "c" (win: ^BKWindow) -> c.int ---
	BK_window_get_size :: proc "c" (win: ^BKWindow, width, height: ^c.int) ---
	BK_window_handle :: proc "c" (win: ^BKWindow) -> rawptr ---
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
	BUI_raster_fill_rect :: proc "c" (r: ^BuiRaster, x, y, w, h: f32, rgba: [^]f32) ---
	BUI_raster_round_rect :: proc "c" (r: ^BuiRaster, x, y, w, h, radius: f32, rgba: [^]f32) ---
	BUI_raster_line :: proc "c" (r: ^BuiRaster, x1, y1, x2, y2, width: f32, rgba: [^]f32) ---
	BUI_raster_text :: proc "c" (r: ^BuiRaster, x, y: f32, utf8: cstring, len: c.int, size: f32, rgba: [^]f32) -> c.int ---
	BUI_raster_image :: proc "c" (r: ^BuiRaster, x, y, w, h: f32, img: ^BuiPixmap, src: [^]f32, alpha: f32, flags: c.int) ---
	BUI_raster_set_clip :: proc "c" (r: ^BuiRaster, x, y, w, h: c.int) ---
	BUI_raster_is_gpu :: proc "c" (r: ^BuiRaster) -> c.int ---
	BUI_raster_gpu_device :: proc "c" (r: ^BuiRaster) -> rawptr ---
	BUI_image_forget :: proc "c" (key: u64) ---
	BUI_gpu_set_device :: proc "c" (device, ctx: rawptr) ---
	BUI_gpu_set_default :: proc "c" (on: c.int) ---
	BUI_gpu_default :: proc "c" () -> c.int ---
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
