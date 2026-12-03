package render

Range :: enum {
	Limited,
	Full,
}

Chroma_Siting :: enum {
	Center,
	Left,
}

BT709_KR :: f32(0.2126)
BT709_KB :: f32(0.0722)
BT709_KG :: f32(1 - BT709_KR - BT709_KB)

DEFAULT_CHROMA_SITING :: Chroma_Siting.Center

YUV :: struct {
	y, u, v: f32,
}

rgb_to_yuv_bt709 :: proc(r, g, b: f32, range: Range) -> YUV {
	y := BT709_KR * r + BT709_KG * g + BT709_KB * b
	cb := (b - y) / (2 * (1 - BT709_KB))
	cr := (r - y) / (2 * (1 - BT709_KR))
	switch range {
	case .Limited:
		return {y = 16.0 / 255 + y * 219.0 / 255, u = 128.0 / 255 + cb * 224.0 / 255, v = 128.0 / 255 + cr * 224.0 / 255}
	case .Full:
		return {y = y, u = 0.5 + cb, v = 0.5 + cr}
	}
	return {}
}

yuv_to_rgb_bt709 :: proc(yuv: YUV, range: Range) -> [3]f32 {
	y := yuv.y
	cb := yuv.u - 0.5
	cr := yuv.v - 0.5
	switch range {
	case .Limited:
		y = (y - 16.0 / 255) * 255.0 / 219
		cb = (yuv.u - 128.0 / 255) * 255.0 / 224
		cr = (yuv.v - 128.0 / 255) * 255.0 / 224
	case .Full:
	}
	r := y + 2 * (1 - BT709_KR) * cr
	b := y + 2 * (1 - BT709_KB) * cb
	g := (y - BT709_KR * r - BT709_KB * b) / BT709_KG
	return {r, g, b}
}

yuv8 :: proc(yuv: YUV) -> [3]u8 {
	return {quantize8(yuv.y), quantize8(yuv.u), quantize8(yuv.v)}
}

quantize8 :: proc(value: f32) -> u8 {
	return u8(clamp(value, 0, 1) * 255 + 0.5)
}

Chroma_Sample :: struct {
	x, y: f32,
}

// `block_x`/`block_y` are the top-left luma pixel of a 2x2 block. Center siting
// samples between the four luma pixels; left siting co-sites horizontally with
// the left column and stays vertically centered.
chroma_sample :: proc(block_x, block_y: int, siting: Chroma_Siting) -> Chroma_Sample {
	switch siting {
	case .Center:
		return {f32(block_x) + 0.5, f32(block_y) + 0.5}
	case .Left:
		return {f32(block_x), f32(block_y) + 0.5}
	}
	return {f32(block_x), f32(block_y)}
}
