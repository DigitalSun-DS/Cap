package format

import "core:math"

SUITE_PATH :: "src/mf/format"

TICKS_PER_SECOND :: i64(10_000_000)

frame_index :: proc(fps_n, fps_d: u32, timestamp_100ns: i64) -> i64 {
	n := i64(max(fps_n, 1))
	d := i64(max(fps_d, 1))
	return (timestamp_100ns * n + (d * TICKS_PER_SECOND) / 2) / (d * TICKS_PER_SECOND)
}

output_size :: proc(out_w, src_w, src_h, par_n, par_d: u32) -> (width, height: u32) {
	width = max(out_w, 2)
	sw := max(src_w, 1)
	sh := max(src_h, 1)
	n := max(par_n, 1)
	d := max(par_d, 1)
	h := int(math.round(f64(width) * f64(sh) * f64(d) / (f64(sw) * f64(n))))
	h &~= 1
	height = u32(max(h, 2))
	return
}

size_matches :: proc(packed_size: u64, out_w, out_h: u32) -> bool {
	return u32(packed_size >> 32) == out_w && u32(packed_size) == out_h
}

pack_rgb24_row :: proc(dst: []u8, src: [^]u8, width: int) {
	for x in 0 ..< width {
		s := x * 4
		d := dst[x * 3:]
		d[0] = src[s + 2]
		d[1] = src[s + 1]
		d[2] = src[s]
	}
}

pack_argb_row :: proc(dst: []u32, src: [^]u8, width: int) {
	for x in 0 ..< width {
		s := x * 4
		dst[x] = 0xFF00_0000 |
			(u32(src[s + 2]) << 16) |
			(u32(src[s + 1]) << 8) |
			u32(src[s])
	}
}

rotation_supported :: proc(rotation: u32) -> bool {
	return rotation == 0
}
