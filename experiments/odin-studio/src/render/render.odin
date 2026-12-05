package render

import "../effect"
import "../scene"

SUITE_PATH :: "src/render"

MAX_PASSES :: scene.MAX_LAYERS + 3
MAX_TARGETS :: 2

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
}

Blend :: enum {
	Replace,
	Alpha,
}

Pass :: struct {
	kind:    Pass_Kind,
	target:  int,
	input:   int,
	layer:   int,
	src:     Rect,
	dst:     Rect,
	opacity: f32,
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
	frame:            scene.Frame,
	sources:          []Source,
	zoom:             scene.Zoom_View,
	width:            int,
	height:           int,
	composite_width:  int,
	composite_height: int,
	background:       [4]f32,
}

build :: proc(input: Build) -> (graph: Graph, ok: bool) {
	if input.width <= 0 || input.height <= 0 {
		return {}, false
	}
	if (input.composite_width != 0 || input.composite_height != 0) &&
	   (input.composite_width <= 0 || input.composite_height <= 0) {
		return {}, false
	}
	graph = {
		targets = 1,
		output  = 0,
		width   = input.width,
		height  = input.height,
	}
	graph.target_width[0] = input.width
	graph.target_height[0] = input.height
	background := input.background
	if background[3] <= 0 {
		background[3] = 1
	}
	count := clamp(input.frame.count, 0, scene.MAX_LAYERS)
	start := opaque_start(input.frame, input.sources, count)
	first := first_drawable(input.frame, input.sources, start, count)
	first_opaque := first >= 0 && source_opaque(input.sources, first) &&
		input.frame.layers[first].opacity >= 1

	for index in start ..< count {
		if !source_valid(input.sources, index) && input.frame.layers[index].opacity > 0 {
			graph.invalid_layers += 1
		}
	}

	if first < 0 || !first_opaque {
		append_pass(
			&graph,
			Pass {
				kind = .Fill,
				target = 0,
				input = -1,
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
		opacity := clamp(input.frame.layers[index].opacity, 0, 1)
		if opacity <= 0 {
			continue
		}
		append_pass(
			&graph,
			Pass {
				kind = .Draw,
				target = 0,
				input = -1,
				layer = index,
				src = FULL_RECT,
				dst = FULL_RECT,
				opacity = opacity,
				blend = index == first && first_opaque ? .Replace : .Alpha,
				effect = input.frame.layers[index].effect,
			},
		)
	}

	if crop, active := zoom_crop(input.zoom); active {
		append_pass(
			&graph,
			Pass {
				kind = .Crop,
				target = 1,
				input = 0,
				layer = -1,
				src = crop,
				dst = FULL_RECT,
				opacity = 1,
				blend = .Replace,
			},
		)
		graph.targets = 2
		graph.output = 1
		graph.target_width[0] = input.width
		graph.target_height[0] = input.height
		if input.composite_width > 0 {
			graph.target_width[0] = input.composite_width
		}
		if input.composite_height > 0 {
			graph.target_height[0] = input.composite_height
		}
		graph.target_width[1] = input.width
		graph.target_height[1] = input.height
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
		if frame.layers[index].opacity >= 1 {
			return index
		}
	}
	return 0
}

opaque_start :: proc(frame: scene.Frame, sources: []Source, count: int) -> int {
	for index := count - 1; index >= 0; index -= 1 {
		if !source_valid(sources, index) || !source_opaque(sources, index) {
			continue
		}
		if frame.layers[index].opacity >= 1 {
			return index
		}
	}
	return 0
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

zoom_crop :: proc(view: scene.Zoom_View) -> (crop: Rect, active: bool) {
	width := clamp(f32(view.viewport.width), 0, 1)
	height := clamp(f32(view.viewport.height), 0, 1)
	if width <= 0 || height <= 0 {
		return {}, false
	}
	if width >= 1 && height >= 1 {
		return {}, false
	}
	x := clamp(f32(view.viewport.x), 0, 1 - width)
	y := clamp(f32(view.viewport.y), 0, 1 - height)
	return {x = x, y = y, w = width, h = height}, true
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
			if pass.target != 0 || pass.input != -1 || index != 0 {
				return "fill must be the first pass on target zero", false
			}
		case .Draw:
			if pass.input != -1 || pass.layer < 0 || pass.layer >= scene.MAX_LAYERS {
				return "draw has no source layer", false
			}
			if pass.target != 0 || cropped {
				return "draw must target the composite", false
			}
		case .Crop:
			if pass.input != 0 || pass.target != 1 || cropped || index == 0 {
				return "crop must read the composite once", false
			}
			if index != graph.count - 1 {
				return "crop must be the last pass", false
			}
			cropped = true
		}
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
