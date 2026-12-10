package mf

import "core:testing"

import d3d11 "vendor:directx/d3d11"

import "window"

@(test)
test_output_texture_requires_size_format_and_render_target :: proc(t: ^testing.T) {
	desc := d3d11.TEXTURE2D_DESC {
		Width     = 320,
		Height    = 180,
		Format    = .B8G8R8A8_UNORM,
		BindFlags = {.RENDER_TARGET},
	}
	testing.expect(t, output_texture_ok(desc, 320, 180), "a matching BGRA render target is accepted")

	wrong_width := desc
	wrong_width.Width = 640
	testing.expect(t, !output_texture_ok(wrong_width, 320, 180), "a stale width is rejected")

	wrong_format := desc
	wrong_format.Format = .B8G8R8X8_UNORM
	testing.expect(t, !output_texture_ok(wrong_format, 320, 180), "a non-BGRA texture is rejected")

	no_target := desc
	no_target.BindFlags = {.SHADER_RESOURCE}
	testing.expect(t, !output_texture_ok(no_target, 320, 180), "a texture without RENDER_TARGET is rejected")
}

@(test)
test_vp_color_space_pins_matrix_and_range :: proc(t: ^testing.T) {
	stream := proc(cs: d3d11.VIDEO_PROCESSOR_COLOR_SPACE) -> u32 {
		return transmute(u32)cs
	}
	testing.expect_value(t, stream(vp_stream_color_space(.BT709, .Limited)), u32(1 << 2 | 1 << 4))
	testing.expect_value(t, stream(vp_stream_color_space(.BT601, .Limited)), u32(1 << 4))
	testing.expect_value(t, stream(vp_stream_color_space(.BT709, .Full)), u32(1 << 2 | 2 << 4))
	testing.expect_value(t, stream(vp_stream_color_space(.BT601, .Full)), u32(2 << 4))
	testing.expect_value(t, stream(vp_output_color_space()), u32(2 << 4))
}

@(test)
test_mf_matrix_values_map_independently :: proc(t: ^testing.T) {
	mapped, ok := matrix_from_mf(0)
	testing.expect(t, !ok, "matrix 0 (unknown) provides nothing")
	testing.expect_value(t, mapped, Yuv_Matrix.BT601)
	mapped, ok = matrix_from_mf(1)
	testing.expect(t, ok, "matrix 1 is provided")
	testing.expect_value(t, mapped, Yuv_Matrix.BT709)
	mapped, ok = matrix_from_mf(2)
	testing.expect(t, ok, "matrix 2 is provided")
	testing.expect_value(t, mapped, Yuv_Matrix.BT601)
	_, ok = matrix_from_mf(99)
	testing.expect(t, !ok, "a bogus matrix provides nothing")
}

@(test)
test_mf_range_values_map_independently :: proc(t: ^testing.T) {
	nominal, ok := range_from_mf(0)
	testing.expect(t, !ok, "range 0 (unknown) provides nothing")
	testing.expect_value(t, nominal, Nominal_Range.Limited)
	nominal, ok = range_from_mf(1)
	testing.expect(t, ok, "range 1 is provided")
	testing.expect_value(t, nominal, Nominal_Range.Full)
	nominal, ok = range_from_mf(2)
	testing.expect(t, ok, "range 2 is provided")
	testing.expect_value(t, nominal, Nominal_Range.Limited)
	_, ok = range_from_mf(99)
	testing.expect(t, !ok, "a bogus range provides nothing")
}

@(test)
test_fill_captured_color_only_fills_missing_fields :: proc(t: ^testing.T) {
	reader := Reader{yuv_matrix = .BT709, nominal_range = .Limited}
	provided: Color_Provided
	fill_captured_color(&reader, &provided, 2, true, 0, false)
	testing.expect_value(t, reader.yuv_matrix, Yuv_Matrix.BT601)
	testing.expect_value(t, reader.nominal_range, Nominal_Range.Limited)
	testing.expect(t, provided.matrix_provided && !provided.range_provided, "the native type provided only the matrix")
	fill_captured_color(&reader, &provided, 1, true, 1, true)
	testing.expect_value(t, reader.yuv_matrix, Yuv_Matrix.BT601)
	testing.expect_value(t, reader.nominal_range, Nominal_Range.Full)
	fill_captured_color(&reader, &provided, 99, true, 99, true)
	testing.expect_value(t, reader.yuv_matrix, Yuv_Matrix.BT601)
	testing.expect_value(t, reader.nominal_range, Nominal_Range.Full)
}

@(test)
test_input_view_parts_split_array_slice_and_mip :: proc(t: ^testing.T) {
	slice, mip := input_view_parts(3, 2)
	testing.expect_value(t, slice, u32(1))
	testing.expect_value(t, mip, u32(1))

	slice, mip = input_view_parts(5, 1)
	testing.expect_value(t, slice, u32(5))
	testing.expect_value(t, mip, u32(0))

	slice, mip = input_view_parts(7, 0)
	testing.expect_value(t, slice, u32(7))
	testing.expect_value(t, mip, u32(0))
}

@(test)
test_surface_bytes_counts_the_aligned_allocation :: proc(t: ^testing.T) {
	nv12 := d3d11.TEXTURE2D_DESC{Width = 1920, Height = 1088, Format = .NV12}
	bytes, known := surface_bytes(nv12)
	testing.expect(t, known, "NV12 is a retainable surface format")
	testing.expect_value(t, bytes, 1920 * 1088 * 3 / 2)
	visible, _ := surface_bytes(d3d11.TEXTURE2D_DESC{Width = 1920, Height = 1080, Format = .NV12})
	testing.expect(t, bytes > visible, "the aligned height is not shrunk to the visible height")

	bgra, bgra_known := surface_bytes(d3d11.TEXTURE2D_DESC{Width = 1280, Height = 720, Format = .B8G8R8A8_UNORM})
	testing.expect(t, bgra_known, "BGRA is a retainable surface format")
	testing.expect_value(t, bgra, 1280 * 720 * 4)

	_, known = surface_bytes(d3d11.TEXTURE2D_DESC{Width = 640, Height = 360, Format = .P010})
	testing.expect(t, !known, "P010 is not retained")

	_, x8_known := window_format(.B8G8R8X8_UNORM)
	testing.expect(t, !x8_known, "B8G8R8X8 is not retained")

	reader := Reader{out_w = 1920, out_h = 1080}
	box := retain_copy_box(&reader, nv12)
	testing.expect_value(t, box.right, u32(1920))
	testing.expect_value(t, box.bottom, u32(1080))
}

@(test)
test_retain_copy_box_bgra_copies_the_full_surface :: proc(t: ^testing.T) {
	reader := Reader{out_w = 1920, out_h = 1080}
	desc := d3d11.TEXTURE2D_DESC{Width = 640, Height = 360, Format = .B8G8R8A8_UNORM}
	box := retain_copy_box(&reader, desc)
	testing.expect_value(t, box.left, u32(0))
	testing.expect_value(t, box.top, u32(0))
	testing.expect_value(t, box.front, u32(0))
	testing.expect_value(t, box.right, u32(640))
	testing.expect_value(t, box.bottom, u32(360))
	testing.expect_value(t, box.back, u32(1))
}

@(test)
test_retain_copy_box_nv12_never_exceeds_the_surface :: proc(t: ^testing.T) {
	reader := Reader{out_w = 1280, out_h = 720}
	desc := d3d11.TEXTURE2D_DESC{Width = 640, Height = 360, Format = .NV12}
	box := retain_copy_box(&reader, desc)
	testing.expect_value(t, box.right, u32(640))
	testing.expect_value(t, box.bottom, u32(360))
	testing.expect_value(t, box.back, u32(1))
}

@(test)
test_retain_serve_failure_drops_the_window_and_cursor :: proc(t: ^testing.T) {
	reader := Reader{}
	defer window.destroy(&reader.retained.store)
	outcome := window.push_with(
		&reader.retained.store,
		100,
		33,
		1,
		Entry{},
		window.Limits{frames = 4, bytes = 64},
		{},
		nil,
		nil,
	)
	testing.expect_value(t, outcome, window.Push_Outcome.Stored)
	reader.prefetch = Prefetch_Cursor{start = 100, end = 200, interrupted = true}

	retain_serve_failed(&reader)

	testing.expect_value(t, reader.retention_failures, 1)
	testing.expect_value(t, window.count(&reader.retained.store), 0)
	testing.expect_value(t, reader.prefetch.start, i64(-1))
	testing.expect(t, !reader.prefetch.interrupted, "a dropped window is not resumable")
}
