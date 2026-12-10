package mf

import "core:testing"

import d3d11 "vendor:directx/d3d11"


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

