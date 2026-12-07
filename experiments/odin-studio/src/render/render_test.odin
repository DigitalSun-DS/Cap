package render

import "core:testing"

import "../effect"
import "../scene"

valid_source :: proc(opaque := true) -> Source {
	return {width = 320, height = 180, valid = true, opaque = opaque}
}

// The old Build fields, assembled into the spec so the tests keep exercising
// the same inputs while production code passes one spec.
Test_Build :: struct {
	frame:            scene.Frame,
	sources:          []Source,
	zoom:             scene.Zoom_View,
	width:            int,
	height:           int,
	composite_width:  int,
	composite_height: int,
	background:       [4]f32,
}

test_build :: proc(input: Test_Build) -> (Graph, bool) {
	crop, active := scene.normalized_crop(input.zoom)
	return build(
		{
			spec = {
				valid = input.frame.count > 0,
				frame = input.frame,
				zoom = input.zoom,
				crop = crop,
				crop_active = active,
				width = input.width,
				height = input.height,
				composite_width = input.composite_width,
				composite_height = input.composite_height,
			},
			sources = input.sources,
			background = input.background,
		},
	)
}

@(test)
test_build_fills_a_frame_with_no_layers :: proc(t: ^testing.T) {
	graph, ok := test_build({width = 320, height = 180, background = [4]f32{0, 0, 0, 1}})
	testing.expect(t, ok, "a gap still builds")
	testing.expect(t, graph.count == 1, "a gap is one background pass")
	testing.expect(t, graph.passes[0].kind == .Fill, "a gap fills the background")
}

@(test)
test_build_draws_layers_bottom_to_top :: proc(t: ^testing.T) {
	frame: scene.Frame
	frame.count = 2
	frame.layers[0].opacity = 1
	frame.layers[1].opacity = 0.5
	sources := []Source{valid_source(), valid_source()}

	graph, ok := test_build({frame = frame, sources = sources, width = 320, height = 180})
	testing.expect(t, ok, "the graph builds")
	testing.expect(t, graph.count == 2, "both layers draw")
	testing.expect(t, graph.targets == 1 && graph.output == 0, "the composite is the output")
	testing.expect(t, graph.passes[0].kind == .Draw && graph.passes[0].layer == 0, "the bottom layer draws first")
	testing.expect(t, graph.passes[0].blend == .Replace, "the opaque bottom replaces the background")
	testing.expect(t, graph.passes[1].layer == 1 && graph.passes[1].blend == .Alpha, "the translucent layer blends")
}

@(test)
test_opaque_index_starts_at_the_topmost_full_layer :: proc(t: ^testing.T) {
	frame: scene.Frame
	frame.count = 3
	frame.layers[0].opacity = 1
	frame.layers[1].opacity = 1
	frame.layers[2].opacity = 0.5
	testing.expect_value(t, opaque_index(frame), 1)

	frame.layers[2].opacity = 1
	testing.expect_value(t, opaque_index(frame), 2)

	frame.layers[1].opacity = 0.5
	frame.layers[2].opacity = 0.5
	testing.expect_value(t, opaque_index(frame), 0)
	testing.expect_value(t, opaque_index({}), 0)
}

@(test)
test_build_starts_at_the_topmost_opaque_layer :: proc(t: ^testing.T) {
	frame: scene.Frame
	frame.count = 3
	frame.layers[0].opacity = 1
	frame.layers[1].opacity = 1
	frame.layers[2].opacity = 0.25
	sources := []Source{valid_source(), valid_source(), valid_source()}

	graph, ok := test_build({frame = frame, sources = sources, width = 320, height = 180})
	testing.expect(t, ok, "the graph builds")
	testing.expect(t, graph.count == 2, "the covered layer is skipped")
	testing.expect(t, graph.passes[0].layer == 1, "the top opaque layer replaces the stack")
	testing.expect(t, graph.passes[1].layer == 2, "the layer above it still blends")
}

@(test)
test_build_fills_behind_a_translucent_stack :: proc(t: ^testing.T) {
	frame: scene.Frame
	frame.count = 1
	frame.layers[0].opacity = 0.5
	sources := []Source{valid_source()}

	graph, ok := test_build({
		frame = frame,
		sources = sources,
		width = 320,
		height = 180,
		background = {0, 0, 0, 1},
	})
	testing.expect(t, ok, "the graph builds")
	testing.expect(t, graph.count == 2, "the background and the layer draw")
	testing.expect(t, graph.passes[0].kind == .Fill, "the background fills first")
	testing.expect(t, graph.passes[0].color == [4]f32{0, 0, 0, 1}, "the background is the requested color")
	testing.expect(t, graph.passes[1].blend == .Alpha, "a translucent layer blends")
}

@(test)
test_build_defaults_to_an_opaque_background :: proc(t: ^testing.T) {
	frame: scene.Frame
	frame.count = 1
	frame.layers[0].opacity = 0.5
	graph, ok := test_build({frame = frame, sources = []Source{valid_source()}, width = 320, height = 180})
	testing.expect(t, ok, "the graph builds")
	testing.expect(t, graph.passes[0].kind == .Fill, "the background fills first")
	testing.expect(t, graph.passes[0].color[3] == 1, "an unset background is opaque black")
}

@(test)
test_build_does_not_start_at_a_non_opaque_source :: proc(t: ^testing.T) {
	frame: scene.Frame
	frame.count = 1
	frame.layers[0].opacity = 1
	graph, ok := test_build({
		frame = frame,
		sources = []Source{valid_source(false)},
		width = 320,
		height = 180,
	})
	testing.expect(t, ok, "the graph builds")
	testing.expect(t, graph.count == 2, "the background and the layer draw")
	testing.expect(t, graph.passes[0].kind == .Fill, "a non-opaque source still needs a base")
	testing.expect(t, graph.passes[1].blend == .Alpha, "the layer blends over the base")
}

@(test)
test_build_counts_a_missing_visible_source :: proc(t: ^testing.T) {
	frame: scene.Frame
	frame.count = 2
	frame.layers[0].opacity = 1
	frame.layers[1].opacity = 1
	missing := valid_source()
	missing.valid = false
	graph, ok := test_build({frame = frame, sources = []Source{valid_source(), missing}, width = 320, height = 180})
	testing.expect(t, ok, "the graph builds")
	testing.expect(t, graph.invalid_layers == 1, "the missing visible layer is counted")
}

@(test)
test_build_skips_a_layer_without_a_source :: proc(t: ^testing.T) {
	frame: scene.Frame
	frame.count = 2
	frame.layers[0].opacity = 1
	frame.layers[1].opacity = 0.5
	missing := valid_source()
	missing.valid = false
	sources := []Source{valid_source(), missing}

	graph, ok := test_build({frame = frame, sources = sources, width = 320, height = 180})
	testing.expect(t, ok, "the graph builds")
	testing.expect(t, graph.count == 1, "the missing layer is not drawn")
	testing.expect(t, graph.passes[0].layer == 0, "the present layer draws")
}

@(test)
test_build_adds_a_zoom_crop_after_the_composite :: proc(t: ^testing.T) {
	frame: scene.Frame
	frame.count = 1
	frame.layers[0].opacity = 1
	sources := []Source{valid_source()}
	zoom := scene.Zoom_View {
		scale   = 2,
		centre  = {0.5, 0.5},
		viewport = {x = 0.25, y = 0.25, width = 0.5, height = 0.5},
	}

	graph, ok := test_build({
		frame = frame,
		sources = sources,
		zoom = zoom,
		width = 320,
		height = 180,
	})
	testing.expect(t, ok, "the graph builds")
	testing.expect(t, graph.count == 2, "the composite and the crop draw")
	testing.expect(t, graph.targets == 2 && graph.output == 1, "the crop is the output")
	crop := graph.passes[1]
	testing.expect(t, crop.kind == .Crop && crop.input == 0 && crop.target == 1, "the crop reads the composite")
	testing.expect(t, crop.src == Rect{0.25, 0.25, 0.5, 0.5}, "the crop samples the zoom viewport")
	testing.expect(t, crop.dst == FULL_RECT, "the crop fills the target")
}

@(test)
test_build_skips_an_identity_zoom :: proc(t: ^testing.T) {
	frame: scene.Frame
	frame.count = 1
	frame.layers[0].opacity = 1
	graph, ok := test_build({
		frame = frame,
		sources = []Source{valid_source()},
		zoom = scene.zoom_identity(),
		width = 320,
		height = 180,
	})
	testing.expect(t, ok, "the graph builds")
	testing.expect(t, graph.count == 1 && graph.targets == 1, "an identity zoom adds no pass")
}

@(test)
test_build_rejects_an_empty_target :: proc(t: ^testing.T) {
	_, ok := test_build({width = 0, height = 180})
	testing.expect(t, !ok, "a zero-width target is rejected")
}

@(test)
test_validate_rejects_a_bad_target_count :: proc(t: ^testing.T) {
	frame: scene.Frame
	frame.count = 1
	frame.layers[0].opacity = 1
	graph, ok := test_build({frame = frame, sources = []Source{valid_source()}, width = 8, height = 8})
	testing.expect(t, ok, "the fixture builds")
	graph.targets = MAX_TARGETS + 1
	_, valid := validate(graph)
	testing.expect(t, !valid, "an out-of-range target count fails")
}

@(test)
test_validate_rejects_a_crop_that_is_not_last :: proc(t: ^testing.T) {
	frame: scene.Frame
	frame.count = 2
	frame.layers[0].opacity = 0.5
	frame.layers[1].opacity = 0.5
	zoom := scene.Zoom_View {
		scale = 2,
		viewport = {x = 0.25, y = 0.25, width = 0.5, height = 0.5},
	}
	graph, ok := test_build({
		frame = frame,
		sources = []Source{valid_source(), valid_source()},
		zoom = zoom,
		width = 8,
		height = 8,
	})
	testing.expect(t, ok, "the fixture builds")
	graph.passes[2] = graph.passes[1]
	graph.passes[1] = graph.passes[0]
	_, valid := validate(graph)
	testing.expect(t, !valid, "a crop before a draw fails")
}

@(test)
test_validate_rejects_a_crop_without_a_composite :: proc(t: ^testing.T) {
	graph := Graph {
		count = 1,
		targets = 2,
		output = 1,
		width = 8,
		height = 8,
	}
	graph.passes[0] = {
		kind = .Crop,
		target = 1,
		input = 0,
		layer = -1,
		src = FULL_RECT,
		dst = FULL_RECT,
		opacity = 1,
		blend = .Replace,
	}
	_, valid := validate(graph)
	testing.expect(t, !valid, "a crop with no composite fails")
}

@(test)
test_validate_rejects_an_out_of_range_rect :: proc(t: ^testing.T) {
	frame: scene.Frame
	frame.count = 1
	frame.layers[0].opacity = 1
	graph, ok := test_build({frame = frame, sources = []Source{valid_source()}, width = 8, height = 8})
	testing.expect(t, ok, "the fixture builds")
	graph.passes[0].src = Rect{0.5, 0.5, 0.75, 0.75}
	_, valid := validate(graph)
	testing.expect(t, !valid, "a rect outside the source fails")
}

@(test)
test_validate_rejects_an_out_of_range_opacity :: proc(t: ^testing.T) {
	frame: scene.Frame
	frame.count = 1
	frame.layers[0].opacity = 1
	graph, ok := test_build({frame = frame, sources = []Source{valid_source()}, width = 8, height = 8})
	testing.expect(t, ok, "the fixture builds")
	graph.passes[0].opacity = 2
	_, valid := validate(graph)
	testing.expect(t, !valid, "an opacity above one fails")
}

@(test)
test_build_carries_a_layer_effect :: proc(t: ^testing.T) {
	frame: scene.Frame
	frame.count = 1
	frame.layers[0].opacity = 1
	frame.layers[0].effect = effect.grade_ref({contrast = 1.5})
	graph, ok := test_build({frame = frame, sources = []Source{valid_source()}, width = 8, height = 8})
	testing.expect(t, ok, "the graph builds")
	testing.expect(t, graph.passes[0].kind == .Draw, "the effect rides a draw")
	testing.expect(t, graph.passes[0].effect.id == .Grade, "the layer effect reaches the pass")
	testing.expect(t, graph.passes[0].effect.params[1] == 1.5, "the parameters reach the pass")
}

@(test)
test_build_rejects_an_unsupported_effect :: proc(t: ^testing.T) {
	frame: scene.Frame
	frame.count = 1
	frame.layers[0].opacity = 1
	frame.layers[0].effect = {id = .Grade, version = effect.GRADE_VERSION + 1}
	_, ok := test_build({frame = frame, sources = []Source{valid_source()}, width = 8, height = 8})
	testing.expect(t, !ok, "an unsupported effect is a plan error")
}

@(test)
test_build_sizes_the_composite_and_crop_targets_separately :: proc(t: ^testing.T) {
	frame: scene.Frame
	frame.count = 1
	frame.layers[0].opacity = 1
	zoom := scene.Zoom_View {
		scale = 2,
		viewport = {x = 0.25, y = 0.25, width = 0.5, height = 0.5},
	}
	graph, ok := test_build({
		frame = frame,
		sources = []Source{valid_source()},
		zoom = zoom,
		width = 80,
		height = 60,
		composite_width = 160,
		composite_height = 120,
	})
	testing.expect(t, ok, "the zoomed graph builds")
	testing.expect(t, graph.targets == 2 && graph.output == 1, "the crop is the output")
	testing.expect(t, graph.target_width[0] == 160 && graph.target_height[0] == 120, "the composite keeps the source size")
	testing.expect(t, graph.target_width[1] == 80 && graph.target_height[1] == 60, "the crop target is the output size")
	testing.expect(t, graph.width == 80 && graph.height == 60, "the graph output stays the requested size")
}

@(test)
test_build_ignores_the_composite_size_without_a_zoom :: proc(t: ^testing.T) {
	frame: scene.Frame
	frame.count = 1
	frame.layers[0].opacity = 1
	graph, ok := test_build({
		frame = frame,
		sources = []Source{valid_source()},
		width = 80,
		height = 60,
		composite_width = 160,
		composite_height = 120,
	})
	testing.expect(t, ok, "the unzoomed graph builds")
	testing.expect(t, graph.targets == 1 && graph.output == 0, "the composite is the output")
	testing.expect(t, graph.target_width[0] == 80 && graph.target_height[0] == 60, "the composite is the output size")
}

@(test)
test_build_defaults_the_composite_to_the_output_size :: proc(t: ^testing.T) {
	frame: scene.Frame
	frame.count = 1
	frame.layers[0].opacity = 1
	zoom := scene.Zoom_View {
		scale = 2,
		viewport = {x = 0.25, y = 0.25, width = 0.5, height = 0.5},
	}
	graph, ok := test_build({
		frame = frame,
		sources = []Source{valid_source()},
		zoom = zoom,
		width = 80,
		height = 60,
	})
	testing.expect(t, ok, "the zoomed graph builds")
	testing.expect(t, graph.target_width[0] == 80 && graph.target_height[0] == 60, "the unset composite is the output size")
	testing.expect(t, graph.target_width[1] == 80 && graph.target_height[1] == 60, "the crop target is the output size")
}

@(test)
test_build_rejects_a_partial_composite_size :: proc(t: ^testing.T) {
	_, ok := test_build({width = 80, height = 60, composite_width = 160})
	testing.expect(t, !ok, "a composite width without a height is rejected")
	_, ok = test_build({width = 80, height = 60, composite_height = 120})
	testing.expect(t, !ok, "a composite height without a width is rejected")
}

@(test)
test_build_rejects_a_negative_composite_size :: proc(t: ^testing.T) {
	_, ok := test_build({width = 80, height = 60, composite_width = -1, composite_height = 120})
	testing.expect(t, !ok, "a negative composite size is rejected")
}

@(test)
test_validate_rejects_a_non_positive_target :: proc(t: ^testing.T) {
	frame: scene.Frame
	frame.count = 1
	frame.layers[0].opacity = 1
	graph, ok := test_build({frame = frame, sources = []Source{valid_source()}, width = 8, height = 8})
	testing.expect(t, ok, "the fixture builds")
	graph.target_width[0] = 0
	_, valid := validate(graph)
	testing.expect(t, !valid, "a zero target width fails")
}

@(test)
test_validate_rejects_a_mismatched_output_target :: proc(t: ^testing.T) {
	frame: scene.Frame
	frame.count = 1
	frame.layers[0].opacity = 1
	graph, ok := test_build({frame = frame, sources = []Source{valid_source()}, width = 8, height = 8})
	testing.expect(t, ok, "the fixture builds")
	graph.target_width[0] = 9
	_, valid := validate(graph)
	testing.expect(t, !valid, "an output target wider than the graph fails")
}

@(test)
test_validate_rejects_an_effect_off_a_draw :: proc(t: ^testing.T) {
	graph := Graph {
		count = 1,
		targets = 1,
		output = 0,
		width = 8,
		height = 8,
	}
	graph.passes[0] = {
		kind = .Fill,
		target = 0,
		input = -1,
		layer = -1,
		src = FULL_RECT,
		dst = FULL_RECT,
		opacity = 1,
		effect = effect.grade_ref(effect.DEFAULT_GRADE),
	}
	_, valid := validate(graph)
	testing.expect(t, !valid, "an effect on a fill is invalid")
}

@(test)
test_build_from_a_spec_draws_an_opaque_stack :: proc(t: ^testing.T) {
	frame: scene.Frame
	frame.count = 2
	frame.layers[0].opacity = 1
	frame.layers[0].effect = effect.grade_ref({contrast = 1.5})
	frame.layers[1].opacity = 0.5
	crop, active := scene.normalized_crop(scene.zoom_identity())
	spec := scene.Draw_Spec {
		valid = true,
		frame = frame,
		zoom = scene.zoom_identity(),
		crop = crop,
		crop_active = active,
		width = 320,
		height = 180,
	}

	graph, ok := build({spec = spec, sources = []Source{valid_source(), valid_source()}})
	testing.expect(t, ok, "the spec-driven graph builds")
	testing.expect(t, graph.count == 2, "both stacked layers draw")
	testing.expect(t, graph.passes[0].kind == .Draw && graph.passes[0].layer == 0, "the bottom layer draws first")
	testing.expect(t, graph.passes[0].blend == .Replace, "the opaque bottom replaces the background")
	testing.expect(t, graph.passes[0].effect.id == .Grade, "the bottom effect rides the draw")
	testing.expect(t, graph.passes[1].layer == 1 && graph.passes[1].blend == .Alpha, "the top layer blends")
	testing.expect(t, graph.targets == 1 && graph.output == 0, "the composite is the output")
}

@(test)
test_build_from_a_spec_crops_an_active_zoom :: proc(t: ^testing.T) {
	frame: scene.Frame
	frame.count = 1
	frame.layers[0].opacity = 1
	zoom := scene.Zoom_View {
		scale    = 2,
		centre   = {0.5, 0.5},
		viewport = {x = 0.25, y = 0.25, width = 0.5, height = 0.5},
	}
	crop, active := scene.normalized_crop(zoom)
	spec := scene.Draw_Spec {
		valid = true,
		frame = frame,
		zoom = zoom,
		crop = crop,
		crop_active = active,
		width = 320,
		height = 180,
		composite_width = 640,
		composite_height = 360,
	}

	graph, ok := build({spec = spec, sources = []Source{valid_source()}})
	testing.expect(t, ok, "the zoomed spec builds")
	testing.expect(t, graph.targets == 2 && graph.output == 1, "the crop is the output")
	crop_pass := graph.passes[graph.count - 1]
	testing.expect(t, crop_pass.kind == .Crop, "the last pass is the crop")
	testing.expect(t, crop_pass.src == Rect{0.25, 0.25, 0.5, 0.5}, "the crop samples the spec")
	testing.expect(t, graph.target_width[0] == 640 && graph.target_height[0] == 360, "the composite keeps its size")
	testing.expect(t, graph.target_width[1] == 320 && graph.target_height[1] == 180, "the crop is the output size")
}
