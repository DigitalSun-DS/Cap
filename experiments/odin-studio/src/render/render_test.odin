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
test_build_keeps_the_composite_size_without_a_zoom :: proc(t: ^testing.T) {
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
	testing.expect(t, graph.targets == 2 && graph.output == 1, "an explicit composite gets a final output pass")
	testing.expect(t, graph.target_width[0] == 160 && graph.target_height[0] == 120, "the composite keeps its size")
	testing.expect(t, graph.target_width[1] == 80 && graph.target_height[1] == 60, "the output target is the requested size")
	identity := graph.passes[graph.count - 1]
	testing.expect(t, identity.kind == .Crop, "the identity output pass is a crop")
	testing.expect(t, identity.input == TARGET_COMPOSITE, "the identity output pass reads the composite")
	testing.expect(t, identity.src == FULL_RECT, "the identity output pass samples the whole composite")
}

@(test)
test_composite_anchor_follows_the_program_layer :: proc(t: ^testing.T) {
	frame: scene.Frame
	frame.count = 2
	frame.layers[0] = scene.Layer{track = 2}
	frame.layers[1] = scene.Layer{track = 5, opacity = 0.5}
	sources := []Source{valid_source(), valid_source()}
	testing.expect_value(t, composite_anchor(frame, 2, sources), 0)
	testing.expect_value(t, composite_anchor(frame, 5, sources), 1)
}

@(test)
test_composite_anchor_skips_an_opaque_covered_program :: proc(t: ^testing.T) {
	frame: scene.Frame
	frame.count = 2
	frame.layers[0] = scene.Layer{track = 2, opacity = 1}
	frame.layers[1] = scene.Layer{track = 5, opacity = 1}
	sources := []Source{
		{width = 320, height = 180, valid = true, opaque = true},
		{width = 1920, height = 1080, valid = true, opaque = true},
	}
	width, height, ok := composite_extent(frame, 2, sources)
	testing.expect(t, ok, "the opaque upper layer has an extent")
	testing.expect(t, width == 1920 && height == 1080, "the anchor is the drawn layer, not the covered program")
}

@(test)
test_composite_anchor_falls_forward_past_an_invalid_program :: proc(t: ^testing.T) {
	frame: scene.Frame
	frame.count = 2
	frame.layers[0] = scene.Layer{track = 2}
	frame.layers[1] = scene.Layer{track = 5, opacity = 0.5}
	sources := []Source{
		{width = 320, height = 180, valid = false},
		{width = 1920, height = 1080, valid = true},
	}
	testing.expect_value(t, composite_anchor(frame, 2, sources), 1)
}

@(test)
test_composite_anchor_handles_a_truncated_source_list :: proc(t: ^testing.T) {
	frame: scene.Frame
	frame.count = 2
	frame.layers[0] = scene.Layer{track = 2}
	frame.layers[1] = scene.Layer{track = 5}
	testing.expect_value(t, composite_anchor(frame, 2, []Source{valid_source()}), 0)
	testing.expect_value(t, composite_anchor(frame, 2, []Source{}), -1)
}

@(test)
test_build_fits_a_transition_at_an_explicit_composite :: proc(t: ^testing.T) {
	frame := transition_frame(0.5)
	graph, ok := test_build({
		frame = frame,
		sources = []Source{valid_source(), valid_source()},
		width = 80,
		height = 60,
		composite_width = 160,
		composite_height = 120,
	})
	testing.expect(t, ok, "a transition with an explicit composite builds")
	testing.expect(t, graph.count <= MAX_PASSES, "the pass budget still holds")
	testing.expect(t, graph.targets == MAX_TARGETS && graph.output == TARGET_CROP, "the output pass follows the mix")
	testing.expect(t, graph.passes[graph.count - 1].kind == .Crop, "the output pass stays last")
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

transition_frame :: proc(progress: f32, from_source := 1) -> scene.Frame {
	frame: scene.Frame
	frame.count = 1
	frame.layers[0].opacity = 1
	frame.layers[0].transition = {
		active      = true,
		progress    = progress,
		from_source = from_source,
	}
	return frame
}

@(test)
test_build_mixes_a_transition_layer :: proc(t: ^testing.T) {
	frame := transition_frame(0.25)
	frame.layers[0].transition.from_effect = effect.grade_ref({contrast = 1.5})
	frame.layers[0].effect = effect.grade_ref({saturation = 0.5})
	sources := []Source{valid_source()}

	graph, ok := test_build({frame = frame, sources = sources, width = 320, height = 180})
	testing.expect(t, ok, "a transition graph builds")
	testing.expect(t, graph.targets == 4 && graph.output == 0, "the composite is the output with two temps")
	testing.expect(t, graph.count == 6, "a background and five transition passes")
	testing.expect(t, graph.passes[0].kind == .Fill && graph.passes[0].target == TARGET_COMPOSITE, "the background fills first")
	testing.expect(t, graph.passes[1].kind == .Fill && graph.passes[1].target == TARGET_MIX_A, "A clears before the outgoing side")
	outgoing := graph.passes[2]
	testing.expect(t, outgoing.kind == .Draw && outgoing.target == TARGET_MIX_A, "the outgoing side draws into A")
	testing.expect(t, outgoing.layer == 0, "the outgoing draw keeps the scene layer index")
	testing.expect(t, outgoing.from_source, "the outgoing draw marks its source")
	testing.expect(t, outgoing.effect.id == .Grade, "the outgoing effect rides the draw")
	testing.expect(t, graph.passes[3].kind == .Fill && graph.passes[3].target == TARGET_MIX_B, "B clears before the incoming side")
	incoming := graph.passes[4]
	testing.expect(t, incoming.kind == .Draw && incoming.target == TARGET_MIX_B, "the incoming side draws into B")
	testing.expect(t, incoming.layer == outgoing.layer, "both draws share the scene layer index")
	testing.expect(t, !incoming.from_source, "the incoming draw reads the primary source")
	testing.expect(t, incoming.effect.id == .Grade, "the incoming effect rides the draw")
	mix := graph.passes[5]
	testing.expect(t, mix.kind == .Mix && mix.target == TARGET_COMPOSITE, "the mix writes the composite")
	testing.expect(t, mix.input == TARGET_MIX_A && mix.input2 == TARGET_MIX_B, "the mix reads A then B")
	testing.expect(t, mix.mix == 0.25, "the mix carries the progress")
	testing.expect(t, mix.blend == .Alpha, "the mix blends over the composite")
}

@(test)
test_build_transition_progress_endpoints :: proc(t: ^testing.T) {
	sources := []Source{valid_source()}
	at_start, ok := test_build({frame = transition_frame(0), sources = sources, width = 8, height = 8})
	testing.expect(t, ok, "the outgoing endpoint builds")
	testing.expect(t, at_start.passes[5].mix == 0, "progress zero is pure outgoing")

	at_end, end_ok := test_build({frame = transition_frame(1), sources = sources, width = 8, height = 8})
	testing.expect(t, end_ok, "the incoming endpoint builds")
	testing.expect(t, at_end.passes[5].mix == 1, "progress one is pure incoming")
}

@(test)
test_build_falls_back_without_an_outgoing_source :: proc(t: ^testing.T) {
	frame := transition_frame(0.5, from_source = -1)
	graph, ok := test_build({frame = frame, sources = []Source{valid_source()}, width = 8, height = 8})
	testing.expect(t, ok, "a transition without an outgoing source still builds")
	testing.expect(t, graph.targets == 1, "no temps are allocated")
	testing.expect(t, graph.count == 2, "the background and the incoming draw")
	testing.expect(t, graph.passes[1].kind == .Draw, "the incoming side draws normally")
}

@(test)
test_build_allocates_transition_temps_only_when_used :: proc(t: ^testing.T) {
	frame: scene.Frame
	frame.count = 1
	frame.layers[0].opacity = 1
	frame.layers[0].transition.active = false
	graph, ok := test_build({frame = frame, sources = []Source{valid_source()}, width = 8, height = 8})
	testing.expect(t, ok, "an inactive transition builds")
	testing.expect(t, graph.targets == 1, "an inactive transition allocates no temps")
	testing.expect(t, graph.count == 1, "an inactive transition is one draw")
}

@(test)
test_build_sizes_transition_temps_from_the_composite :: proc(t: ^testing.T) {
	frame := transition_frame(0.5)
	zoom := scene.Zoom_View {
		scale = 2,
		viewport = {x = 0.25, y = 0.25, width = 0.5, height = 0.5},
	}
	graph, ok := test_build({
		frame = frame,
		sources = []Source{valid_source(), valid_source()},
		zoom = zoom,
		width = 80,
		height = 60,
		composite_width = 160,
		composite_height = 120,
	})
	testing.expect(t, ok, "the cropped transition builds")
	testing.expect(t, graph.targets == 4 && graph.output == 1, "the crop is the output")
	testing.expect(t, graph.target_width[0] == 160 && graph.target_height[0] == 120, "the composite keeps its size")
	testing.expect(t, graph.target_width[2] == 160 && graph.target_height[2] == 120, "A matches the composite size")
	testing.expect(t, graph.target_width[3] == 160 && graph.target_height[3] == 120, "B matches the composite size")
	testing.expect(t, graph.target_width[1] == 80 && graph.target_height[1] == 60, "the crop is the output size")
	testing.expect(t, graph.passes[graph.count - 1].kind == .Crop, "the crop stays last")
}

@(test)
test_build_covers_the_worst_case_pass_count :: proc(t: ^testing.T) {
	frame: scene.Frame
	frame.count = scene.MAX_LAYERS
	sources: [scene.MAX_LAYERS]Source
	for index in 0 ..< scene.MAX_LAYERS {
		frame.layers[index].opacity = 1
		frame.layers[index].transition = {
			active      = true,
			progress    = 0.5,
			from_source = index,
		}
		sources[index] = valid_source()
	}
	graph, ok := test_build({frame = frame, sources = sources[:], width = 8, height = 8})
	testing.expect(t, ok, "a full transition stack builds")
	testing.expect(t, graph.count == 1 + scene.MAX_LAYERS * 5, "every layer fits its five passes and the background")
	testing.expect(t, graph.count <= MAX_PASSES, "the pass budget covers the worst case")
}

@(test)
test_opaque_skipping_ignores_a_transition_layer :: proc(t: ^testing.T) {
	frame: scene.Frame
	frame.count = 2
	frame.layers[0].opacity = 1
	frame.layers[1].opacity = 1
	frame.layers[1].transition.active = true
	sources := []Source{valid_source(), valid_source()}
	testing.expect_value(t, opaque_start(frame, sources, frame.count), 0)
	testing.expect_value(t, opaque_index(frame), 0)

	frame.layers[0].opacity = 0.5
	testing.expect_value(t, opaque_start(frame, sources, frame.count), 0)
}

@(test)
test_opaque_index_keeps_an_opaque_layer_below_a_transition :: proc(t: ^testing.T) {
	frame: scene.Frame
	frame.count = 3
	frame.layers[0].opacity = 1
	frame.layers[1].opacity = 1
	frame.layers[1].transition.active = true
	frame.layers[2].opacity = 0.5
	testing.expect_value(t, opaque_index(frame), 0)

	frame.layers[2].opacity = 1
	testing.expect_value(t, opaque_index(frame), 2)
}

@(test)
test_validate_rejects_a_bad_mix :: proc(t: ^testing.T) {
	frame := transition_frame(0.5)
	sources := []Source{valid_source(), valid_source()}
	graph, ok := test_build({frame = frame, sources = sources, width = 8, height = 8})
	testing.expect(t, ok, "the fixture builds")
	mix_index := graph.count - 1
	testing.expect(t, graph.passes[mix_index].kind == .Mix, "the last pass is the mix")

	duplicate := graph
	duplicate.passes[mix_index].input2 = duplicate.passes[mix_index].input
	_, valid := validate(duplicate)
	testing.expect(t, !valid, "duplicate mix inputs fail")

	unwritten := graph
	unwritten.passes[mix_index].input2 = TARGET_CROP
	_, valid = validate(unwritten)
	testing.expect(t, !valid, "an unwritten mix input fails")

	self_read := graph
	self_read.passes[mix_index].input = TARGET_COMPOSITE
	_, valid = validate(self_read)
	testing.expect(t, !valid, "a mix reading its target fails")

	out_of_range := graph
	out_of_range.passes[mix_index].input2 = MAX_TARGETS
	_, valid = validate(out_of_range)
	testing.expect(t, !valid, "an out-of-range mix input fails")

	bad_progress := graph
	bad_progress.passes[mix_index].mix = 1.5
	_, valid = validate(bad_progress)
	testing.expect(t, !valid, "a mix above one fails")

	bad_target := graph
	bad_target.passes[mix_index].target = TARGET_MIX_A
	_, valid = validate(bad_target)
	testing.expect(t, !valid, "a mix writing a temp fails")
}

@(test)
test_validate_requires_a_paired_outgoing_draw :: proc(t: ^testing.T) {
	frame := transition_frame(0.5)
	graph, ok := test_build({frame = frame, sources = []Source{valid_source()}, width = 8, height = 8})
	testing.expect(t, ok, "the fixture builds")
	outgoing := 2
	incoming := 4
	mix := 5
	testing.expect(t, graph.passes[outgoing].from_source, "the fixture has an outgoing draw")
	testing.expect(t, !graph.passes[incoming].from_source, "the fixture has an incoming draw")

	orphan := graph
	orphan.passes[incoming].from_source = true
	_, valid := validate(orphan)
	testing.expect(t, !valid, "an outgoing draw without a following draw fails")

	mismatched := graph
	mismatched.passes[incoming].layer = 1
	_, valid = validate(mismatched)
	testing.expect(t, !valid, "a pair with a different layer fails")

	same_target := graph
	same_target.passes[incoming].target = TARGET_MIX_A
	_, valid = validate(same_target)
	testing.expect(t, !valid, "a pair writing one target fails")

	no_mix := graph
	no_mix.count = mix
	_, valid = validate(no_mix)
	testing.expect(t, !valid, "an outgoing draw without a mix fails")

	off_draw := graph
	off_draw.passes[0].from_source = true
	_, valid = validate(off_draw)
	testing.expect(t, !valid, "a from source off a draw fails")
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
