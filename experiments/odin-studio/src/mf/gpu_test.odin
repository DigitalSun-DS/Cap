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
