package ppm

import "core:math"

SUITE_PATH :: "src/ppm"

Ppm_State :: enum {
	Ok,
	Need_More,
	Bad,
}

Ppm_Header :: struct {
	width, height: int,
	offset:        int,
}

is_ppm_space :: proc(byte: u8) -> bool {
	return byte == ' ' || byte == '\t' || byte == '\r' || byte == '\n'
}

skip_ppm_space :: proc(data: []u8, index: ^int) -> Ppm_State {
	for {
		if index^ >= len(data) {
			return .Need_More
		}
		byte := data[index^]
		if is_ppm_space(byte) {
			index^ += 1
			continue
		}
		if byte == '#' {
			for index^ < len(data) && data[index^] != '\n' {
				index^ += 1
			}
			if index^ >= len(data) {
				return .Need_More
			}
			continue
		}
		return .Ok
	}
}

parse_ppm_int :: proc(data: []u8, index: ^int, value: ^int) -> Ppm_State {
	if index^ >= len(data) {
		return .Need_More
	}
	start := index^
	result := 0
	for index^ < len(data) && data[index^] >= '0' && data[index^] <= '9' {
		result = result * 10 + int(data[index^] - '0')
		index^ += 1
	}
	if index^ == start {
		return .Bad
	}
	if index^ >= len(data) {
		return .Need_More
	}
	value^ = result
	return .Ok
}

parse_ppm_header :: proc(data: []u8) -> (header: Ppm_Header, state: Ppm_State) {
	if len(data) < 2 {
		return {}, .Need_More
	}
	if data[0] != 'P' || data[1] != '6' {
		return {}, .Bad
	}
	index := 2
	state = skip_ppm_space(data, &index)
	if state != .Ok {
		return {}, state
	}
	state = parse_ppm_int(data, &index, &header.width)
	if state != .Ok {
		return {}, state
	}
	state = skip_ppm_space(data, &index)
	if state != .Ok {
		return {}, state
	}
	state = parse_ppm_int(data, &index, &header.height)
	if state != .Ok {
		return {}, state
	}
	state = skip_ppm_space(data, &index)
	if state != .Ok {
		return {}, state
	}
	maxval := 0
	state = parse_ppm_int(data, &index, &maxval)
	if state != .Ok {
		return {}, state
	}
	if maxval != 255 {
		return {}, .Bad
	}
	if index >= len(data) {
		return {}, .Need_More
	}
	if !is_ppm_space(data[index]) {
		return {}, .Bad
	}
	index += 1
	if header.width <= 0 || header.height <= 0 {
		return {}, .Bad
	}
	header.offset = index
	return header, .Ok
}

pack_argb :: proc(dst: []u32, rgb: []u8) {
	count := min(len(dst), len(rgb) / 3)
	for index in 0 ..< count {
		base := index * 3
		dst[index] = 0xFF000000 |
			u32(rgb[base]) << 16 |
			u32(rgb[base + 1]) << 8 |
			u32(rgb[base + 2])
	}
}

Argb_Mean :: struct {
	r, g, b, luma: f64,
}

argb_mean :: proc(pixels: []u32) -> Argb_Mean {
	if len(pixels) == 0 {
		return {}
	}
	r, g, b: f64
	for pixel in pixels {
		r += f64((pixel >> 16) & 0xFF)
		g += f64((pixel >> 8) & 0xFF)
		b += f64(pixel & 0xFF)
	}
	count := f64(len(pixels)) * 255.0
	mean := Argb_Mean{r = r / count, g = g / count, b = b / count}
	mean.luma = 0.2126 * mean.r + 0.7152 * mean.g + 0.0722 * mean.b
	return mean
}

// Nearest-neighbour crop and scale, used by the export truth to reproduce a
// zoomed frame from its source. The export itself scales with FFmpeg; only
// framing is compared.
argb_resample_crop :: proc(
	dst, src: []u32,
	width, height: int,
	crop: [4]int,
) -> bool {
	if width <= 0 || height <= 0 || crop[2] <= 0 || crop[3] <= 0 {
		return false
	}
	pixels := width * height
	if len(dst) < pixels || len(src) < pixels {
		return false
	}
	x0 := clamp(crop[0], 0, width - 1)
	y0 := clamp(crop[1], 0, height - 1)
	cw := min(crop[2], width - x0)
	ch := min(crop[3], height - y0)
	if cw <= 0 || ch <= 0 {
		return false
	}
	for y in 0 ..< height {
		sy := y0 + y * ch / height
		for x in 0 ..< width {
			sx := x0 + x * cw / width
			dst[y * width + x] = src[sy * width + sx]
		}
	}
	return true
}

// Block means absorb a resampling difference while still catching a shifted
// crop: a wrong framing moves edges across whole blocks.
argb_rmse_blocks :: proc(a, b: []u32, width, height, block: int) -> f64 {
	count := min(len(a), len(b))
	if count == 0 || width <= 0 || height <= 0 || count < width * height {
		return 1
	}
	size := max(block, 1)
	sum: f64
	blocks := 0
	for by := 0; by < height; by += size {
		rows := min(size, height - by)
		for bx := 0; bx < width; bx += size {
			cols := min(size, width - bx)
			ar, ag, ab: f64
			br, bg, bb: f64
			for y in by ..< by + rows {
				for x in bx ..< bx + cols {
					index := y * width + x
					left := a[index]
					right := b[index]
					ar += f64((left >> 16) & 0xFF)
					ag += f64((left >> 8) & 0xFF)
					ab += f64(left & 0xFF)
					br += f64((right >> 16) & 0xFF)
					bg += f64((right >> 8) & 0xFF)
					bb += f64(right & 0xFF)
				}
			}
			pixels := f64(rows * cols)
			dr := (ar - br) / pixels
			dg := (ag - bg) / pixels
			db := (ab - bb) / pixels
			sum += dr * dr + dg * dg + db * db
			blocks += 1
		}
	}
	if blocks == 0 {
		return 1
	}
	return math.sqrt(sum / (f64(blocks) * 3.0)) / 255.0
}

argb_rmse :: proc(a, b: []u32) -> f64 {
	count := min(len(a), len(b))
	if count == 0 {
		return 1
	}
	sum: f64
	for index in 0 ..< count {
		left := a[index]
		right := b[index]
		dr := f64(i32((left >> 16) & 0xFF) - i32((right >> 16) & 0xFF))
		dg := f64(i32((left >> 8) & 0xFF) - i32((right >> 8) & 0xFF))
		db := f64(i32(left & 0xFF) - i32(right & 0xFF))
		sum += dr * dr + dg * dg + db * db
	}
	return math.sqrt(sum / (f64(count) * 3.0)) / 255.0
}
