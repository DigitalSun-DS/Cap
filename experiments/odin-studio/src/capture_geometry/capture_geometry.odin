package capture_geometry

import "core:math"
import "core:mem"

SUITE_PATH :: "src/capture_geometry"

AREA_BORDER_WIDTH    :: 2
AREA_HANDLE_HALF     :: 4
AREA_HANDLE_MIN_SPAN :: 20
AREA_MIN_SIZE        :: 8
AREA_LABEL_PAD_X     :: 8
AREA_LABEL_PAD_Y     :: 4
AREA_LABEL_GAP       :: 6
AREA_EDGE_INSET      :: 2

Rect :: struct {
	x, y, w, h: int,
}

Edges :: struct {
	left, top, right, bottom: int,
}

edges :: proc(r: Rect) -> Edges {
	return {r.x, r.y, r.x + r.w, r.y + r.h}
}

rect :: proc(e: Edges) -> Rect {
	return {e.left, e.top, max(e.right - e.left, 0), max(e.bottom - e.top, 0)}
}

intersect :: proc(a, b: Rect) -> (Rect, bool) {
	e := Edges {
		left   = max(a.x, b.x),
		top    = max(a.y, b.y),
		right  = min(a.x + a.w, b.x + b.w),
		bottom = min(a.y + a.h, b.y + b.h),
	}
	if e.right <= e.left || e.bottom <= e.top {
		return {}, false
	}
	return rect(e), true
}

area :: proc(r: Rect) -> int {
	if r.w <= 0 || r.h <= 0 {
		return 0
	}
	return r.w * r.h
}

even :: proc(r: Rect) -> Rect {
	return {r.x, r.y, r.w & ~int(1), r.h & ~int(1)}
}

edges_empty :: proc(e: Edges) -> bool {
	return e.left >= e.right || e.top >= e.bottom
}

edges_from_points :: proc(ax, ay, bx, by: int) -> Edges {
	return {min(ax, bx), min(ay, by), max(ax, bx), max(ay, by)}
}

edges_clip :: proc(e, limit: Edges) -> Edges {
	return {
		max(e.left, limit.left),
		max(e.top, limit.top),
		min(e.right, limit.right),
		min(e.bottom, limit.bottom),
	}
}

edges_union :: proc(a, b: Edges) -> Edges {
	return {min(a.left, b.left), min(a.top, b.top), max(a.right, b.right), max(a.bottom, b.bottom)}
}

edges_expand :: proc(e: Edges, margin: int) -> Edges {
	return {e.left - margin, e.top - margin, e.right + margin, e.bottom + margin}
}

edges_translate :: proc(e: Edges, dx, dy: int) -> Edges {
	return {e.left + dx, e.top + dy, e.right + dx, e.bottom + dy}
}

edges_include :: proc(acc: ^Edges, r: Edges) {
	if edges_empty(r) {
		return
	}
	if edges_empty(acc^) {
		acc^ = r
	} else {
		acc^ = edges_union(acc^, r)
	}
}

area_handle_hit :: proc(e: Edges, x, y, half: int) -> bool {
	corners := [4][2]int {
		{e.left, e.top},
		{e.right - 1, e.top},
		{e.left, e.bottom - 1},
		{e.right - 1, e.bottom - 1},
	}
	for c in corners {
		if x >= c[0] - half && x <= c[0] + half - 1 &&
		   y >= c[1] - half && y <= c[1] + half - 1 {
			return true
		}
	}
	return false
}

area_selection_valid :: proc(e: Edges) -> bool {
	return e.right - e.left >= AREA_MIN_SIZE && e.bottom - e.top >= AREA_MIN_SIZE
}

area_selection_from_drag :: proc(
	start_x, start_y, current_x, current_y, frame_w, frame_h: int,
) -> (Edges, bool) {
	e := edges_clip(
		edges_from_points(start_x, start_y, current_x, current_y),
		{0, 0, frame_w, frame_h},
	)
	return e, area_selection_valid(e)
}

area_label_rect :: proc(s: Edges, label_w, label_h, frame_w, frame_h: int) -> Edges {
	if edges_empty(s) {
		return {}
	}
	box_w := label_w + 2 * AREA_LABEL_PAD_X
	box_h := label_h + 2 * AREA_LABEL_PAD_Y
	if box_w <= 0 || box_h <= 0 {
		return {}
	}

	lx := s.left
	ly := s.top - box_h - AREA_LABEL_GAP
	if ly < AREA_EDGE_INSET {
		ly = s.bottom + AREA_LABEL_GAP
	}
	if ly + box_h > frame_h - AREA_EDGE_INSET {
		ly = s.top + AREA_LABEL_GAP
	}
	if ly < AREA_EDGE_INSET {
		ly = AREA_EDGE_INSET
	}
	if ly + box_h > frame_h - AREA_EDGE_INSET {
		ly = frame_h - box_h - AREA_EDGE_INSET
	}
	if lx + box_w > frame_w - AREA_EDGE_INSET {
		lx = frame_w - box_w - AREA_EDGE_INSET
	}
	if lx < AREA_EDGE_INSET {
		lx = AREA_EDGE_INSET
	}
	return {lx, ly, lx + box_w, ly + box_h}
}

crop_display :: proc(output: Rect) -> (Rect, bool) {
	crop := even({0, 0, output.w, output.h})
	return crop, crop.w >= 2 && crop.h >= 2
}

crop_to_display :: proc(selected, output: Rect) -> (Rect, bool) {
	overlap, hit := intersect(selected, output)
	if !hit {
		return {}, false
	}
	crop := even({overlap.x - output.x, overlap.y - output.y, overlap.w, overlap.h})
	return crop, crop.w >= 2 && crop.h >= 2
}

best_overlap :: proc(rects: []Rect, target: Rect) -> (index: int, ok: bool) {
	best := 0
	for r, i in rects {
		overlap, hit := intersect(r, target)
		if !hit {
			continue
		}
		overlap_area := area(overlap)
		if overlap_area > best {
			index = i
			ok = true
			best = overlap_area
		}
	}
	if !ok {
		index = -1
	}
	return
}

scale_fit_rgba :: proc(src: []u8, src_w, src_h: int, dst: []u8, dst_w, dst_h: int) {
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
