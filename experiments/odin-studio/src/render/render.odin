package render

import "../effect"
import "../scene"

SUITE_PATH :: "src/render"

MAX_PASSES :: scene.MAX_LAYERS * 5 + 2
MAX_TARGETS :: 4

TARGET_COMPOSITE :: 0
TARGET_CROP :: 1
TARGET_MIX_A :: 2
TARGET_MIX_B :: 3

Rect :: struct {
	x, y, w, h: f32,
}

FULL_RECT :: Rect{0, 0, 1, 1}

Source :: struct {
	width, height: int,
	valid:         bool,
	opaque:        bool,
}

Pass_Kind :: enum {
	Fill,
	Draw,
	Crop,
	Mix,
}

Blend :: enum {
	Replace,
	Alpha,
}

Pass :: struct {
	kind:    Pass_Kind,
	target:  int,
	input:   int,
	input2:  int,
	layer:       int,
	from_source: bool,
	src:         Rect,
	dst:         Rect,
	opacity:     f32,
	mix:         f32,
	color:   [4]f32,
	blend:   Blend,
	effect:  effect.Ref,
}

Graph :: struct {
	passes:         [MAX_PASSES]Pass,
	count:          int,
	targets:        int,
	output:         int,
	width:          int,
	height:         int,
	target_width:   [MAX_TARGETS]int,
	target_height:  [MAX_TARGETS]int,
	invalid_layers: int,
}

Build :: struct {
	spec:       scene.Draw_Spec,
	sources:    []Source,
	background: [4]f32,
}

build :: proc(input: Build) -> (graph: Graph, ok: bool) {
	spec := input.spec
	if spec.width <= 0 || spec.height <= 0 {
		return {}, false
	}
	if (spec.composite_width != 0 || spec.composite_height != 0) &&
	   (spec.composite_width <= 0 || spec.composite_height <= 0) {
		return {}, false
	}
	graph = {
		targets = 1,
		output  = 0,
		width   = spec.width,
		height  = spec.height,
	}
	graph.target_width[0] = spec.width
	graph.target_height[0] = spec.height
	background := input.background
	if background[3] <= 0 {
		background[3] = 1
	}
	count := clamp(spec.frame.count, 0, scene.MAX_LAYERS)
	start := opaque_start(spec.frame, input.sources, count)
	first := first_drawable(spec.frame, input.sources, start, count)
	first_opaque := first >= 0 && source_opaque(input.sources, first) &&
		spec.frame.layers[first].opacity >= 1 && !spec.frame.layers[first].transition.active

	has_transition := false
	for index in start ..< count {
		layer := spec.frame.layers[index]
		if layer.opacity > 0 && source_valid(input.sources, index) && transition_ready(layer) {
			has_transition = true
			break
		}
	}

	for index in start ..< count {
		if !source_valid(input.sources, index) && spec.frame.layers[index].opacity > 0 {
			graph.invalid_layers += 1
		}
	}

	if first < 0 || !first_opaque {
		append_pass(
			&graph,
			Pass {
				kind = .Fill,
				target = TARGET_COMPOSITE,
				input = -1,
				input2 = -1,
				layer = -1,
				src = FULL_RECT,
				dst = FULL_RECT,
				opacity = 1,
				color = background,
				blend = .Replace,
			},
		)
	}

	for index in start ..< count {
		if !source_valid(input.sources, index) {
			continue
		}
		layer := spec.frame.layers[index]
		opacity := clamp(layer.opacity, 0, 1)
		if opacity <= 0 {
			continue
		}
		if transition_ready(layer) {
			mix := clamp(layer.transition.progress, 0, 1)
			append_pass(
				&graph,
				Pass {
					kind = .Fill,
					target = TARGET_MIX_A,
					input = -1,
					input2 = -1,
					layer = -1,
					src = FULL_RECT,
					dst = FULL_RECT,
					opacity = 1,
					blend = .Replace,
				},
			)
			append_pass(
				&graph,
				Pass {
					kind = .Draw,
					target = TARGET_MIX_A,
					input = -1,
					input2 = -1,
					layer = index,
					from_source = true,
					src = FULL_RECT,
					dst = FULL_RECT,
					opacity = opacity,
					blend = .Replace,
					effect = layer.transition.from_effect,
				},
			)
			append_pass(
				&graph,
				Pass {
					kind = .Fill,
					target = TARGET_MIX_B,
					input = -1,
					input2 = -1,
					layer = -1,
					src = FULL_RECT,
					dst = FULL_RECT,
					opacity = 1,
					blend = .Replace,
				},
			)
			append_pass(
				&graph,
				Pass {
					kind = .Draw,
					target = TARGET_MIX_B,
					input = -1,
					input2 = -1,
					layer = index,
					src = FULL_RECT,
					dst = FULL_RECT,
					opacity = opacity,
					blend = .Replace,
					effect = layer.effect,
				},
			)
			append_pass(
				&graph,
				Pass {
					kind = .Mix,
					target = TARGET_COMPOSITE,
					input = TARGET_MIX_A,
					input2 = TARGET_MIX_B,
					layer = -1,
					src = FULL_RECT,
					dst = FULL_RECT,
					opacity = 1,
					mix = mix,
					blend = .Alpha,
				},
			)
			continue
		}
		append_pass(
			&graph,
			Pass {
				kind = .Draw,
				target = TARGET_COMPOSITE,
				input = -1,
				input2 = -1,
				layer = index,
				src = FULL_RECT,
				dst = FULL_RECT,
				opacity = opacity,
				blend = index == first && first_opaque ? .Replace : .Alpha,
				effect = layer.effect,
			},
		)
	}

	composite_width := spec.width
	composite_height := spec.height
	if spec.composite_width > 0 {
		composite_width = spec.composite_width
	}
	if spec.composite_height > 0 {
		composite_height = spec.composite_height
	}
	graph.target_width[TARGET_COMPOSITE] = composite_width
	graph.target_height[TARGET_COMPOSITE] = composite_height
	graph.target_width[TARGET_CROP] = spec.width
	graph.target_height[TARGET_CROP] = spec.height

	if has_transition {
		graph.targets = MAX_TARGETS
		graph.target_width[TARGET_MIX_A] = composite_width
		graph.target_height[TARGET_MIX_A] = composite_height
		graph.target_width[TARGET_MIX_B] = composite_width
		graph.target_height[TARGET_MIX_B] = composite_height
	}

	// The final pass maps the intermediate composite onto the exact output
	// size. It is the crop when a zoom is active and an identity scale
	// otherwise, so an explicit composite size never leaves the graph output at
	// the intermediate resolution.
	if spec.crop_active || composite_width != spec.width || composite_height != spec.height {
		crop := FULL_RECT
		if spec.crop_active {
			crop = Rect{spec.crop[0], spec.crop[1], spec.crop[2], spec.crop[3]}
		}
		append_pass(
			&graph,
			Pass {
				kind = .Crop,
				target = TARGET_CROP,
				input = TARGET_COMPOSITE,
				input2 = -1,
				layer = -1,
				src = crop,
				dst = FULL_RECT,
				opacity = 1,
				blend = .Replace,
			},
		)
		graph.output = TARGET_CROP
		if graph.targets < TARGET_CROP + 1 {
			graph.targets = TARGET_CROP + 1
		}
	}

	if _, valid := validate(graph); !valid {
		return {}, false
	}
	return graph, true
}

append_pass :: proc(graph: ^Graph, pass: Pass) {
	if graph.count >= MAX_PASSES {
		return
	}
	graph.passes[graph.count] = pass
	graph.count += 1
}

// The topmost layer that fully covers everything below it, from metadata only.
// Export uses it to avoid decoding layers the draw plan will never read.
opaque_index :: proc(frame: scene.Frame) -> int {
	count := clamp(frame.count, 0, scene.MAX_LAYERS)
	for index := count - 1; index >= 0; index -= 1 {
		if frame.layers[index].transition.active {
			continue
		}
		if frame.layers[index].opacity >= 1 {
			return index
		}
	}
	return 0
}

// The layer that sizes the intermediate composite target: the first drawn layer
// at or above the program layer. An opaque upper layer skips the program, so
// anchoring to the program there would downscale then upscale the only visible
// layer. `sources` is indexed by layer index; a layer with no usable source is
// skipped and the first valid one wins.
composite_anchor :: proc(frame: scene.Frame, program_track: int, sources: []Source) -> int {
	count := clamp(frame.count, 0, scene.MAX_LAYERS)
	program := -1
	if index, has_program := scene.layer_index_for_track(frame, program_track); has_program {
		program = index
	}
	anchor := max(program, opaque_index(frame))
	for index in anchor ..< count {
		if source_valid(sources, index) {
			return index
		}
	}
	for index in 0 ..< anchor {
		if source_valid(sources, index) {
			return index
		}
	}
	return -1
}

// The decoded extent of the anchor layer, if there is one.
composite_extent :: proc(
	frame: scene.Frame,
	program_track: int,
	sources: []Source,
) -> (
	width, height: int,
	ok: bool,
) {
	anchor := composite_anchor(frame, program_track, sources)
	if anchor < 0 || anchor >= len(sources) {
		return 0, 0, false
	}
	return sources[anchor].width, sources[anchor].height, true
}

// Applies the anchor extent to a draw spec. Every draw path calls this instead
// of assigning the composite size itself, so the rule cannot drift.
apply_composite_anchor :: proc(
	spec: ^scene.Draw_Spec,
	frame: scene.Frame,
	program_track: int,
	sources: []Source,
) {
	if width, height, ok := composite_extent(frame, program_track, sources); ok {
		spec.composite_width = width
		spec.composite_height = height
	}
}

opaque_start :: proc(frame: scene.Frame, sources: []Source, count: int) -> int {
	for index := count - 1; index >= 0; index -= 1 {
		if frame.layers[index].transition.active {
			continue
		}
		if !source_valid(sources, index) || !source_opaque(sources, index) {
			continue
		}
		if frame.layers[index].opacity >= 1 {
			return index
		}
	}
	return 0
}

transition_ready :: proc(layer: scene.Layer) -> bool {
	transition := layer.transition
	return transition.active && transition.from_source >= 0
}

source_opaque :: proc(sources: []Source, index: int) -> bool {
	return index >= 0 && index < len(sources) && sources[index].opaque
}

first_drawable :: proc(frame: scene.Frame, sources: []Source, start, count: int) -> int {
	for index in start ..< count {
		if source_valid(sources, index) && frame.layers[index].opacity > 0 {
			return index
		}
	}
	return -1
}

source_valid :: proc(sources: []Source, index: int) -> bool {
	if index < 0 || index >= len(sources) {
		return false
	}
	source := sources[index]
	return source.valid && source.width > 0 && source.height > 0
}

next_draw :: proc(graph: Graph, start: int) -> int {
	for index in start ..< graph.count {
		if graph.passes[index].kind == .Draw {
			return index
		}
	}
	return -1
}

mix_reads :: proc(graph: Graph, start, a, b: int) -> bool {
	for index in start ..< graph.count {
		pass := graph.passes[index]
		if pass.kind != .Mix {
			continue
		}
		if (pass.input == a && pass.input2 == b) || (pass.input == b && pass.input2 == a) {
			return true
		}
	}
	return false
}

validate :: proc(graph: Graph) -> (reason: string, ok: bool) {
	if graph.width <= 0 || graph.height <= 0 {
		return "graph has no size", false
	}
	if graph.count <= 0 || graph.count > MAX_PASSES {
		return "graph has no passes", false
	}
	if graph.targets <= 0 || graph.targets > MAX_TARGETS {
		return "graph target count is out of range", false
	}
	if graph.output < 0 || graph.output >= graph.targets {
		return "graph output is out of range", false
	}
	for index in 0 ..< graph.targets {
		if graph.target_width[index] <= 0 || graph.target_height[index] <= 0 {
			return "target has no size", false
		}
	}
	if graph.target_width[graph.output] != graph.width ||
	   graph.target_height[graph.output] != graph.height {
		return "graph output size does not match the output target", false
	}
	cropped := false
	written: [MAX_TARGETS]bool
	for index in 0 ..< graph.count {
		pass := graph.passes[index]
		if pass.target < 0 || pass.target >= graph.targets {
			return "pass target is out of range", false
		}
		if pass.opacity < 0 || pass.opacity > 1 {
			return "pass opacity is out of range", false
		}
		if !rect_valid(pass.src) || !rect_valid(pass.dst) {
			return "pass rect is out of range", false
		}
		if pass.from_source && pass.kind != .Draw {
			return "an outgoing source is only valid on a draw", false
		}
		if pass.effect.id != .None {
			if pass.kind != .Draw {
				return "effect is only valid on a draw pass", false
			}
			if !effect.supported(pass.effect.id, pass.effect.version) {
				return "draw effect is unsupported", false
			}
		}
		switch pass.kind {
		case .Fill:
			if pass.input != -1 || pass.layer != -1 {
				return "fill has an input", false
			}
			if pass.target == TARGET_COMPOSITE && written[pass.target] {
				return "the background fill must be first on the composite", false
			}
		case .Draw:
			if pass.input != -1 || pass.layer < 0 || pass.layer >= scene.MAX_LAYERS {
				return "draw has no source layer", false
			}
			if cropped {
				return "draw must not follow the crop", false
			}
			if pass.target != TARGET_COMPOSITE && !written[pass.target] {
				return "draw must target the composite or a filled temp", false
			}
			if pass.from_source {
				if pass.target == TARGET_COMPOSITE {
					return "an outgoing draw must target a temp", false
				}
				pair := next_draw(graph, index + 1)
				if pair < 0 {
					return "an outgoing draw has no incoming pair", false
				}
				incoming := graph.passes[pair]
				if incoming.from_source || incoming.layer != pass.layer ||
				   incoming.target == pass.target {
					return "an outgoing draw is not paired with its incoming draw", false
				}
				if !mix_reads(graph, pair + 1, pass.target, incoming.target) {
					return "an outgoing draw has no following mix", false
				}
			}
		case .Mix:
			if pass.layer != -1 {
				return "mix has no source layer", false
			}
			if pass.target != TARGET_COMPOSITE {
				return "mix must write the composite", false
			}
			if pass.input < 0 || pass.input >= graph.targets ||
			   pass.input2 < 0 || pass.input2 >= graph.targets {
				return "mix input is out of range", false
			}
			if pass.input == pass.input2 {
				return "mix inputs are not distinct", false
			}
			if pass.input == pass.target || pass.input2 == pass.target {
				return "mix reads the target it writes", false
			}
			if !written[pass.input] || !written[pass.input2] {
				return "mix reads an unwritten target", false
			}
			if pass.mix < 0 || pass.mix > 1 {
				return "mix is out of range", false
			}
		case .Crop:
			if pass.input != TARGET_COMPOSITE || pass.target != TARGET_CROP || cropped || index == 0 {
				return "crop must read the composite once", false
			}
			if index != graph.count - 1 {
				return "crop must be the last pass", false
			}
			cropped = true
		}
		written[pass.target] = true
	}
	last := graph.passes[graph.count - 1]
	if last.kind == .Crop && graph.output != 1 {
		return "graph output is not the crop", false
	}
	if last.kind != .Crop && graph.output != 0 {
		return "graph output is not the composite", false
	}
	return "", true
}

rect_valid :: proc(rect: Rect) -> bool {
	if rect.w < 0 || rect.h < 0 || rect.w > 1 || rect.h > 1 {
		return false
	}
	return rect.x >= 0 && rect.y >= 0 && rect.x + rect.w <= 1.0001 && rect.y + rect.h <= 1.0001
}
