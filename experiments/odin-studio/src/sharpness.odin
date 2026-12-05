package main

import "core:fmt"
import "core:strings"
import "core:time"

import "harness"
import "preview_policy"

// Pane widths (16:9 boxes) a preview can land on. Full quality never upscales a
// smaller source, so each box maps to a decode width through the same policy
// the player uses.
SHARP_BOXES := [?][2]int{{480, 270}, {742, 418}, {960, 540}, {1280, 720}}
SHARP_AT :: f64(1.0)
SHARP_FPS :: f64(30)

// A test pattern decoded at the preview width loses gradient energy when the
// scaler is soft: the mean adjacent-luma step and the strongest edge both
// shrink. The FFmpeg resample of the same frame at the same width is the
// reference, so the ratio is independent of the source content.
Sharp_Metrics :: struct {
	gradient: f64,
	edge:     int,
	samples:  int,
}

sharp_luma :: proc(pixel: u32) -> int {
	r := int(pixel >> 16) & 0xFF
	g := int(pixel >> 8) & 0xFF
	b := int(pixel) & 0xFF
	return (r * 77 + g * 150 + b * 29) >> 8
}

sharp_metrics :: proc(pixels: []u32, width, height: int) -> Sharp_Metrics {
	metrics: Sharp_Metrics
	if width < 2 || height < 2 || len(pixels) < width * height {
		return metrics
	}
	total := 0
	for y in 0 ..< height - 1 {
		for x in 0 ..< width - 1 {
			at := y * width + x
			luma := sharp_luma(pixels[at])
			dx := abs(sharp_luma(pixels[at + 1]) - luma)
			dy := abs(sharp_luma(pixels[at + width]) - luma)
			total += dx + dy
			metrics.edge = max(metrics.edge, dx)
			metrics.samples += 1
		}
	}
	if metrics.samples > 0 {
		metrics.gradient = f64(total) / f64(metrics.samples * 2)
	}
	return metrics
}

sharp_metric_name :: proc(prefix: string, width: int) -> string {
	return fmt.aprintf("%s_%d", prefix, width)
}

sharp_rgb_pixels :: proc(rgb: []u8, width: int) -> (pixels: []u32, height: int) {
	height = width > 0 ? len(rgb) / (width * 3) : 0
	if height <= 0 {
		return
	}
	pixels = make([]u32, width * height)
	for index in 0 ..< len(pixels) {
		r := u32(rgb[index * 3 + 0])
		g := u32(rgb[index * 3 + 1])
		b := u32(rgb[index * 3 + 2])
		pixels[index] = 0xFF00_0000 | r << 16 | g << 8 | b
	}
	return
}

// Writes the decoded frame next to the run so a person can eyeball the
// softening the metrics report.
sharp_write_png :: proc(pixels: []u32, width, height: int, name: string) {
	if len(pixels) < width * height {
		return
	}
	rgba := make([]u8, width * height * 4)
	defer delete(rgba)
	for index in 0 ..< width * height {
		rgba[index * 4 + 0] = u8(pixels[index] >> 16)
		rgba[index * 4 + 1] = u8(pixels[index] >> 8)
		rgba[index * 4 + 2] = u8(pixels[index])
		rgba[index * 4 + 3] = 255
	}
	path := harness.test_path(name)
	defer delete(path)
	_ = render_write_png(
		{pixels = rgba, width = width, height = height},
		strings.clone_to_cstring(path, context.temp_allocator),
	)
}

// Decodes one frame at each pane width and reports the gradient energy against
// the FFmpeg resample. A width that was requested but drawn larger (a stale
// decode) shows up as a low ratio.
decode_sharpness_sweep :: proc(path: string, src_w, src_h: int) {
	if src_w <= 0 || src_h <= 0 {
		return
	}
	seen: [len(SHARP_BOXES)]int
	min_ratio := 1.0
	ratio_count := 0
	for box, box_index in SHARP_BOXES {
		width := preview_policy.preview_width(src_w, src_h, preview_width_cap, box[0], box[1], .Full)
		seen[box_index] = width
		duplicate := false
		for previous in seen[:box_index] {
			if previous == width {
				duplicate = true
			}
		}
		if duplicate {
			continue
		}
		decode_invalidate()
		decode_request(0, path, SHARP_AT, SHARP_FPS, width)
		deadline := time.now()
		for time.since(deadline) < 8 * time.Second {
			if !decode_wait(8 * time.Second) {
				break
			}
			frame, _, frame_at, ok := decode_take()
			if !ok {
				continue
			}
			if scrub_frame_index(frame_at, SHARP_FPS) < scrub_frame_index(SHARP_AT, SHARP_FPS) {
				decode_release_frame()
				continue
			}
			pixels, pixels_ok := decode_frame_argb(frame)
			shown_w, shown_h := frame.width, frame.height
			decode_release_frame()
			if !pixels_ok {
				break
			}
			measured := sharp_metrics(pixels, shown_w, shown_h)
			png_name: [32]u8
			sharp_write_png(pixels, shown_w, shown_h, fmt.bprintf(png_name[:], "sharp-%d.png", width))
			delete(pixels)
			if measured.samples == 0 {
				break
			}
			harness.test_metric(sharp_metric_name("gradient", width), measured.gradient)
			harness.test_metric(sharp_metric_name("edge", width), f64(measured.edge))

			reference, reference_ok := decode_compare_ffmpeg_frame(path, SHARP_AT, width)
			if reference_ok {
				ref_pixels, ref_h := sharp_rgb_pixels(reference, width)
				delete(reference)
				ref := sharp_metrics(ref_pixels, width, ref_h)
				delete(ref_pixels)
				if ref.gradient > 0 {
					ratio := measured.gradient / ref.gradient
					harness.test_metric(sharp_metric_name("gradient_ratio", width), ratio)
					min_ratio = min(min_ratio, ratio)
					ratio_count += 1
					fmt.println(
						"decode-test sharp",
						width,
						"x",
						shown_h,
						"gradient",
						measured.gradient,
						"reference",
						ref.gradient,
						"ratio",
						ratio,
						"edge",
						measured.edge,
						"ref edge",
						ref.edge,
					)
				}
			}
			break
		}
	}
	if ratio_count > 0 {
		harness.test_metric("gradient_ratio_min", min_ratio)
	}
}
