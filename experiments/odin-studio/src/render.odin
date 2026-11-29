package main

import "core:c"
import "core:fmt"
import "core:os/os2"
import "core:strings"

import stbi "vendor:stb/image"

import "bui"
import "harness"
import "render_check"

Render_Image :: struct {
	pixels: []u8,
	width:  int,
	height: int,
}

RENDER_TOLERANCE :: u8(8)
RENDER_PCT_LIMIT :: 0.35
RENDER_DELTA_LIMIT :: 128

render_frame :: proc(width, height: int) -> Render_Image {
	raster := bui.BUI_raster_create(c.int(width), c.int(height))
	if raster == nil {
		return {}
	}
	defer bui.BUI_raster_free(raster)
	bui.BK_render(app.ctx, raster, c.int(width), c.int(height), 1)

	w := int(bui.BUI_raster_width(raster))
	h := int(bui.BUI_raster_height(raster))
	src := bui.BUI_raster_pixels(raster)
	if w <= 0 || h <= 0 || src == nil {
		return {}
	}

	pixels := make([]u8, w * h * 4)
	bg: [4]f32
	bui.BK_theme_color("region_bg", &bg[0])
	for y in 0 ..< h {
		for x in 0 ..< w {
			pixel := src[y * w + x]
			a := u32((pixel >> 24) & 0xff)
			if a == 0 {
				a = 255
			}
			r := u32((pixel >> 16) & 0xff)
			g := u32((pixel >> 8) & 0xff)
			b := u32(pixel & 0xff)
			inv := 255 - a
			i := (y * w + x) * 4
			pixels[i + 0] = u8(min(r + u32(bg[0] * 255) * inv / 255, 255))
			pixels[i + 1] = u8(min(g + u32(bg[1] * 255) * inv / 255, 255))
			pixels[i + 2] = u8(min(b + u32(bg[2] * 255) * inv / 255, 255))
			pixels[i + 3] = 255
		}
	}
	return {pixels = pixels, width = w, height = h}
}

render_write_png :: proc(image: Render_Image, path: cstring) -> bool {
	if image.pixels == nil {
		return false
	}
	return stbi.write_png(
		path,
		c.int(image.width),
		c.int(image.height),
		4,
		raw_data(image.pixels),
		c.int(image.width * 4),
	) != 0
}

render_load_png :: proc(path: cstring) -> (image: Render_Image, ok: bool) {
	w, h, channels: c.int
	data := stbi.load(path, &w, &h, &channels, 4)
	if data == nil || w <= 0 || h <= 0 {
		return {}, false
	}
	defer stbi.image_free(rawptr(data))
	count := int(w) * int(h) * 4
	pixels := make([]u8, count)
	copy(pixels, data[:count])
	return {pixels = pixels, width = int(w), height = int(h)}, true
}

render_compare_scene :: proc(
	name, pct_metric, delta_metric: string,
	image: Render_Image,
) -> bool {
	if image.pixels == nil {
		return harness.test_fail("%s render produced no raster", name)
	}

	actual_name := fmt.aprintf("render-%s.png", name)
	defer delete(actual_name)
	actual := harness.test_path(actual_name)
	defer delete(actual)
	if !render_write_png(image, strings.clone_to_cstring(actual, context.temp_allocator)) {
		return harness.test_fail("%s render could not write %s", name, actual)
	}

	goldens := harness.goldens_dir()
	defer delete(goldens)
	baseline := fmt.aprintf("%s/%s.png", goldens, name)
	defer delete(baseline)

	if harness.goldens_update() {
		_ = os2.make_directory_all(goldens)
		if !render_write_png(image, strings.clone_to_cstring(baseline, context.temp_allocator)) {
			return harness.test_fail("%s could not write %s", name, baseline)
		}
		harness.test_metric(pct_metric, 0)
		harness.test_metric(delta_metric, 0)
		harness.test_detail("%s golden updated", name)
		return true
	}

	base, loaded := render_load_png(strings.clone_to_cstring(baseline, context.temp_allocator))
	if !loaded {
		harness.test_metric(pct_metric, 100)
		harness.test_metric(delta_metric, 255)
		return harness.test_fail(
			"%s golden missing: %s (set CAP_UPDATE_GOLDENS=1 to record)",
			name,
			baseline,
		)
	}
	defer delete(base.pixels)

	if base.width != image.width || base.height != image.height {
		harness.test_metric(pct_metric, 100)
		harness.test_metric(delta_metric, 255)
		return harness.test_fail(
			"%s render is %dx%d but the golden is %dx%d",
			name,
			image.width,
			image.height,
			base.width,
			base.height,
		)
	}

	diff, compared := render_check.compare(
		base.pixels,
		image.pixels,
		image.width,
		image.height,
		RENDER_TOLERANCE,
	)
	if !compared {
		return harness.test_fail("%s image buffers do not match", name)
	}
	harness.test_metric(pct_metric, diff.changed_pct)
	harness.test_metric(delta_metric, f64(diff.max_delta))

	diff_name := fmt.aprintf("render-%s-diff.png", name)
	defer delete(diff_name)
	diff_path := harness.test_path(diff_name)
	defer delete(diff_path)
	if pixels, ok := render_check.diff_image(
		base.pixels,
		image.pixels,
		image.width,
		image.height,
		RENDER_TOLERANCE,
	); ok {
		defer delete(pixels)
		_ = render_write_png(
			{pixels = pixels, width = image.width, height = image.height},
			strings.clone_to_cstring(diff_path, context.temp_allocator),
		)
	}

	if diff.changed_pct > RENDER_PCT_LIMIT || diff.max_delta > RENDER_DELTA_LIMIT {
		return harness.test_fail(
			"%s differs: %.3f%% pixels, max delta %d (actual %s, diff %s)",
			name,
			diff.changed_pct,
			diff.max_delta,
			actual,
			diff_path,
		)
	}
	return true
}

render_shot :: proc(width, height: c.int, path: cstring) {
	image := render_frame(int(width), int(height))
	if image.pixels == nil {
		fmt.eprintln("raster create failed")
		return
	}
	defer delete(image.pixels)
	ok := render_write_png(image, path)
	fmt.println("shot", string(path), "ok", ok)
}
