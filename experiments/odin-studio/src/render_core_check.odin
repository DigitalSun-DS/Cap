package main

import "core:fmt"
import "core:math"

import "effect"
import "harness"
import "mf"
import "model"
import "render"
import "render_gpu"
import "scene"
import "testargs"

core_spec :: proc(
	frame: scene.Frame,
	zoom: scene.Zoom_View,
	width, height: int,
	composite_width := 0,
	composite_height := 0,
) -> scene.Draw_Spec {
	crop, active := scene.normalized_crop(zoom)
	return {
		valid = frame.count > 0,
		frame = frame,
		zoom = zoom,
		crop = crop,
		crop_active = active,
		width = width,
		height = height,
		composite_width = composite_width,
		composite_height = composite_height,
	}
}

render_core_runner :: proc(_: ^testargs.Args) -> harness.Runner_Result {
	harness.test_begin("render-core", .Hardware)
	mf_users_before := mf.user_count()
	mf.set_context_class(.Program)
	device, err := render_gpu.open(.Auto)
	if err != "" {
		harness.test_fail("render core: %s", err)
		harness.test_end()
		return .Done
	}
	closed := false
	defer if !closed {
		render_gpu.close(device)
	}

	info := render_gpu.adapter_info(device)
	feature := render_gpu.feature_level(device)
	fmt.printf(
		"render-core adapter=%s luid=%d:%d feature=%d\n",
		info.name,
		info.luid.HighPart,
		info.luid.LowPart,
		feature,
	)
	harness.test_detail("adapter=%s luid=%d:%d", info.name, info.luid.HighPart, info.luid.LowPart)

	total_passes := 0
	layer_count := 0
	invalid_layers := 0

	red_pixels := solid_rgba(320, 180, 255, 0, 0, 255)
	blue_pixels := solid_rgba(320, 180, 0, 0, 255, 255)
	red, red_ok := render_gpu.create_source(device, 320, 180, red_pixels)
	blue, blue_ok := render_gpu.create_source(device, 320, 180, blue_pixels)
	delete(red_pixels)
	delete(blue_pixels)

	if red_ok && blue_ok {
		layers_frame: scene.Frame
		layers_frame.count = 2
		layers_frame.layers[0].opacity = 1
		layers_frame.layers[1].opacity = 0.5
		graph, built := render.build(
			{
				spec = core_spec(layers_frame, scene.zoom_identity(), 320, 180),
				sources = []render.Source {
					{width = 320, height = 180, valid = true, opaque = true},
					{width = 320, height = 180, valid = true, opaque = true},
				},
			},
		)
		if built {
			total_passes += graph.count
			layer_count = layers_frame.count
			invalid_layers += graph.invalid_layers
			_ = harness.test_require(graph.targets == 1, "the layers graph stays on one target")
			_ = harness.test_require(graph.count == 2, "the layers graph draws two passes")
			_ = harness.test_require(pass_count(graph, .Fill) == 0, "the layers graph needs no background fill")
			target, rendered := render_gpu.render_frame(device, graph, []render_gpu.Layer_Sources{{primary = red}, {primary = blue}})
			if rendered {
				layers_pixels, read := render_gpu.read_rgba(device, target)
				if read {
					center := pixel_at(layers_pixels, 320, 160, 90)
					blended := channel_near(center.r, 128, 3) &&
						channel_near(center.g, 0, 3) &&
						channel_near(center.b, 127, 3)
					_ = harness.test_require(blended, "the translucent layer blends over red: %v", center)
					_ = render_compare_scene(
						"core-layers",
						"render_core_layers_pct",
						"render_core_layers_max_delta",
						{pixels = layers_pixels, width = 320, height = 180},
					)
					delete(layers_pixels)
				} else {
					_ = harness.test_fail("the layers target did not read back")
				}
				render_gpu.release(device, target)
			} else {
				_ = harness.test_fail("the layers frame did not render")
			}
		} else {
			_ = harness.test_fail("the layers graph did not build")
		}
	} else {
		_ = harness.test_fail("the solid sources did not upload")
	}
	render_gpu.destroy_source(device, red)
	render_gpu.destroy_source(device, blue)

	// A same-size draw must be a bit-exact copy. A one-pixel checkerboard turns
	// any half-texel offset or extra resample into gray, so the check cannot be
	// fooled by a small rounding difference.
	{
		pattern_w, pattern_h := 64, 64
		pattern := make([]u8, pattern_w * pattern_h * 4)
		defer delete(pattern)
		for y in 0 ..< pattern_h {
			for x in 0 ..< pattern_w {
				value := u8((x + y) % 2 == 0 ? 255 : 0)
				at := (y * pattern_w + x) * 4
				pattern[at + 0] = value
				pattern[at + 1] = value
				pattern[at + 2] = value
				pattern[at + 3] = 255
			}
		}
		sharp_source, sharp_ok := render_gpu.create_source(device, pattern_w, pattern_h, pattern)
		if sharp_ok {
			sharp_frame: scene.Frame
			sharp_frame.count = 1
			sharp_frame.layers[0].opacity = 1
			graph, built := render.build(
				{
					spec = core_spec(sharp_frame, scene.zoom_identity(), pattern_w, pattern_h),
					sources = []render.Source{{width = pattern_w, height = pattern_h, valid = true, opaque = true}},
				},
			)
			if built {
				target, rendered := render_gpu.render_frame(device, graph, []render_gpu.Layer_Sources{{primary = sharp_source}})
				if rendered {
					pixels, read := render_gpu.read_rgba(device, target)
					if read {
						worst := 0
						for y in 0 ..< pattern_h {
							for x in 0 ..< pattern_w {
								expected := (x + y) % 2 == 0 ? 255 : 0
								got := pixel_at(pixels, pattern_w, x, y)
								worst = max(worst, abs(int(got.r) - expected), abs(int(got.g) - expected))
							}
						}
						_ = harness.test_require(
							worst == 0,
							"a same-size draw is a bit-exact copy (worst delta %d)",
							worst,
						)
						delete(pixels)
					} else {
						_ = harness.test_fail("the sharp target did not read back")
					}
					render_gpu.release(device, target)
				} else {
					_ = harness.test_fail("the sharp frame did not render")
				}
			} else {
				_ = harness.test_fail("the sharp graph did not build")
			}
			render_gpu.destroy_source(device, sharp_source)
		} else {
			_ = harness.test_fail("the sharp source did not upload")
		}
	}

	zoom_pixels := zoom_source_rgba(320, 180)
	zoom_source, zoom_ok := render_gpu.create_source(device, 320, 180, zoom_pixels)
	delete(zoom_pixels)

	if zoom_ok {
		zoom_frame: scene.Frame
		zoom_frame.count = 1
		zoom_frame.layers[0].opacity = 1
		view := scene.Zoom_View {
			scale    = 2,
			centre   = {0.5, 0.5},
			viewport = {x = 0.25, y = 0.25, width = 0.5, height = 0.5},
		}
		graph, built := render.build(
			{
				spec = core_spec(zoom_frame, view, 320, 180),
				sources = []render.Source{{width = 320, height = 180, valid = true, opaque = true}},
			},
		)
		if built {
			total_passes += graph.count
			invalid_layers += graph.invalid_layers
			_ = harness.test_require(graph.targets == 2, "the zoom graph allocates a crop target")
			_ = harness.test_require(
				pass_count(graph, .Draw) == 1 && pass_count(graph, .Crop) == 1,
				"the zoom graph draws once and crops once",
			)
			target, rendered := render_gpu.render_frame(device, graph, []render_gpu.Layer_Sources{{primary = zoom_source}})
			if rendered {
				zoom_rgba, read := render_gpu.read_rgba(device, target)
				if read {
					cropped_corner := red_at(zoom_rgba, 320, 0, 0) &&
						red_at(zoom_rgba, 320, 319, 0) &&
						red_at(zoom_rgba, 320, 0, 179) &&
						red_at(zoom_rgba, 320, 319, 179)
					center_red := red_at(zoom_rgba, 320, 160, 90)
					stripe_excluded := red_at(zoom_rgba, 320, 48, 90)
					_ = harness.test_require(cropped_corner, "the zoom crop fills every corner with the framed source")
					_ = harness.test_require(center_red, "the zoom crop center is red")
					_ = harness.test_require(
						stripe_excluded,
						"the zoom crop excludes the source stripe outside the viewport",
					)
					_ = render_compare_scene(
						"core-zoom",
						"render_core_zoom_pct",
						"render_core_zoom_max_delta",
						{pixels = zoom_rgba, width = 320, height = 180},
					)
					delete(zoom_rgba)
				} else {
					_ = harness.test_fail("the zoom target did not read back")
				}
				render_gpu.release(device, target)
			} else {
				_ = harness.test_fail("the zoom frame did not render")
			}
		} else {
			_ = harness.test_fail("the zoom graph did not build")
		}
	} else {
		_ = harness.test_fail("the zoom source did not upload")
	}
	render_gpu.destroy_source(device, zoom_source)

	{
		composite_w, composite_h := 160, 120
		pane_w, pane_h := 80, 60
		pane_pixels := checker_rgba(composite_w, composite_h)
		pane_source, pane_ok := render_gpu.create_source(device, composite_w, composite_h, pane_pixels)
		delete(pane_pixels)
		if pane_ok {
			pane_frame: scene.Frame
			pane_frame.count = 1
			pane_frame.layers[0].opacity = 1
			pane_view := scene.Zoom_View {
				scale    = 2,
				viewport = {x = 0.25, y = 0.25, width = 0.5, height = 0.5},
			}
			pane_graph, pane_built := render.build(
				{
					spec = core_spec(
						pane_frame,
						pane_view,
						pane_w,
						pane_h,
						composite_w,
						composite_h,
					),
					sources = []render.Source{{width = composite_w, height = composite_h, valid = true, opaque = true}},
				},
			)
			if pane_built {
				total_passes += pane_graph.count
				invalid_layers += pane_graph.invalid_layers
				pane_target, pane_rendered := render_gpu.render_frame(
					device,
					pane_graph,
					[]render_gpu.Layer_Sources{{primary = pane_source}},
				)
				if pane_rendered {
					_ = harness.test_require(
						pane_target.width == pane_w && pane_target.height == pane_h,
						"the zoomed crop target is the pane size (%dx%d)",
						pane_target.width,
						pane_target.height,
					)
					pane_rgba, pane_read := render_gpu.read_rgba(device, pane_target)
					if pane_read {
						worst := 0
						for y in 0 ..< pane_h {
							for x in 0 ..< pane_w {
								got := pixel_at(pane_rgba, pane_w, x, y)
								expected := checker_value(40 + x, 30 + y)
								worst = max(
									worst,
									abs(int(got.r) - expected),
									abs(int(got.g) - expected),
								)
							}
						}
						_ = harness.test_require(
							worst <= 1,
							"the zoomed crop is not blurred or misaligned (worst delta %d)",
							worst,
						)
						delete(pane_rgba)
					} else {
						_ = harness.test_fail("the pane target did not read back")
					}
					render_gpu.release(device, pane_target)
				} else {
					_ = harness.test_fail("the pane frame did not render")
				}
			} else {
				_ = harness.test_fail("the pane graph did not build")
			}
			render_gpu.destroy_source(device, pane_source)
		} else {
			_ = harness.test_fail("the pane source did not upload")
		}
	}

	fill_pixels := solid_rgba(320, 180, 0, 0, 255, 255)
	fill_source, fill_ok := render_gpu.create_source(device, 320, 180, fill_pixels)
	delete(fill_pixels)

	if fill_ok {
		fill_frame: scene.Frame
		fill_frame.count = 1
		fill_frame.layers[0].opacity = 0.5
		graph, built := render.build(
			{
				spec = core_spec(fill_frame, scene.zoom_identity(), 320, 180),
				sources = []render.Source{{width = 320, height = 180, valid = true, opaque = true}},
			},
		)
		if built {
			total_passes += graph.count
			invalid_layers += graph.invalid_layers
			_ = harness.test_require(pass_count(graph, .Fill) == 1, "the fill graph starts with a background")
			target, rendered := render_gpu.render_frame(device, graph, []render_gpu.Layer_Sources{{primary = fill_source}})
			if rendered {
				fill_rgba, read := render_gpu.read_rgba(device, target)
				if read {
					center := pixel_at(fill_rgba, 320, 160, 90)
					filled := channel_near(center.r, 0, 3) &&
						channel_near(center.g, 0, 3) &&
						channel_near(center.b, 128, 3)
					_ = harness.test_require(filled, "the translucent layer blends over the fill: %v", center)
					_ = render_compare_scene(
						"core-fill",
						"render_core_fill_pct",
						"render_core_fill_max_delta",
						{pixels = fill_rgba, width = 320, height = 180},
					)
					delete(fill_rgba)
				} else {
					_ = harness.test_fail("the fill target did not read back")
				}
				render_gpu.release(device, target)
			} else {
				_ = harness.test_fail("the fill frame did not render")
			}
		} else {
			_ = harness.test_fail("the fill graph did not build")
		}
	} else {
		_ = harness.test_fail("the fill source did not upload")
	}
	render_gpu.destroy_source(device, fill_source)

	grade_pixels := solid_rgba(320, 180, 128, 64, 32, 255)
	grade_source, grade_ok := render_gpu.create_source(device, 320, 180, grade_pixels)
	delete(grade_pixels)

	if grade_ok {
		grade_frame: scene.Frame
		grade_frame.count = 1
		grade_frame.layers[0].opacity = 1
		grade_frame.layers[0].effect = effect.grade_ref({contrast = 1.5, saturation = 0})
		graph, built := render.build(
			{
				spec = core_spec(grade_frame, scene.zoom_identity(), 320, 180),
				sources = []render.Source{{width = 320, height = 180, valid = true, opaque = true}},
			},
		)
		if built {
			total_passes += graph.count
			invalid_layers += graph.invalid_layers
			_ = harness.test_require(
				pass_count(graph, .Draw) == 1 && graph.passes[0].effect.id == .Grade,
				"the grade graph draws once with the effect",
			)
			target, rendered := render_gpu.render_frame(device, graph, []render_gpu.Layer_Sources{{primary = grade_source}})
			if rendered {
				grade_rgba, read := render_gpu.read_rgba(device, target)
				if read {
					center := pixel_at(grade_rgba, 320, 160, 90)
					want := grade_expected(
						{f32(128) / 255, f32(64) / 255, f32(32) / 255},
						{contrast = 1.5, saturation = 0},
					)
					graded := channel_near(center.r, int(want[0] * 255 + 0.5), 3) &&
						channel_near(center.g, int(want[1] * 255 + 0.5), 3) &&
						channel_near(center.b, int(want[2] * 255 + 0.5), 3)
					_ = harness.test_require(
						graded,
						"the grade desaturates and lifts contrast: %v want %v",
						center,
						want,
					)
					_ = render_compare_scene(
						"core-grade",
						"render_core_grade_pct",
						"render_core_grade_max_delta",
						{pixels = grade_rgba, width = 320, height = 180},
					)
					delete(grade_rgba)
				} else {
					_ = harness.test_fail("the grade target did not read back")
				}
				render_gpu.release(device, target)
			} else {
				_ = harness.test_fail("the grade frame did not render")
			}
		} else {
			_ = harness.test_fail("the grade graph did not build")
		}
	} else {
		_ = harness.test_fail("the grade source did not upload")
	}
	render_gpu.destroy_source(device, grade_source)

	{
		incoming_pixels := solid_rgba(320, 180, 255, 0, 0, 255)
		outgoing_pixels := solid_rgba(320, 180, 0, 0, 255, 255)
		incoming, incoming_ok := render_gpu.create_source(device, 320, 180, incoming_pixels)
		outgoing, outgoing_ok := render_gpu.create_source(device, 320, 180, outgoing_pixels)
		delete(incoming_pixels)
		delete(outgoing_pixels)
		if incoming_ok && outgoing_ok {
			cross_timeline: model.Timeline
			_ = model.timeline_add_source(&cross_timeline, "incoming.mp4", 10, 320, 180, 30, .Absent)
			_ = model.timeline_add_source(&cross_timeline, "outgoing.mp4", 10, 320, 180, 30, .Absent)
			cross_track := model.timeline_add_track(&cross_timeline, .Media)
			track := model.timeline_track(&cross_timeline, cross_track)
			_ = model.track_add_clip(track, 0, 0, 4, 1)
			_ = model.track_add_clip(track, 1, 2, 6, 1)
			track.clips[1].transition = effect.crossfade_ref({duration = 2})
			base, frame_ok := scene.frame_at(&cross_timeline, 5)
			if frame_ok {
				from_view := outgoing
				captured: render_gpu.Capture
				blue_frame: scene.Frame
				blue_frame.count = 1
				blue_frame.layers[0].opacity = 1
				blue_graph, blue_built := render.build(
					{
						spec = core_spec(blue_frame, scene.zoom_identity(), 320, 180),
						sources = []render.Source{{width = 320, height = 180, valid = true, opaque = true}},
					},
				)
				captured_ok := false
				if blue_built {
					if blue_target, blue_rendered := render_gpu.render_frame(
						device,
						blue_graph,
						[]render_gpu.Layer_Sources{{primary = outgoing}},
					); blue_rendered {
						captured, captured_ok = render_gpu.capture_create(
							device,
							blue_target.texture,
							blue_target.width,
							blue_target.height,
						)
						render_gpu.release(device, blue_target)
					}
				}
				_ = harness.test_require(captured_ok, "the outgoing frame was captured")
				if captured_ok {
					from_view = render_gpu.capture_source(device, captured)
					_ = harness.test_require(from_view.valid, "the capture is a drawable source")
				}
				for progress, step in ([]f32{0, 0.5, 1}) {
					frame := base
					frame.layers[0].transition.progress = progress
					graph, built := render.build(
						{
							spec = core_spec(frame, scene.zoom_identity(), 320, 180),
							sources = []render.Source{{width = 320, height = 180, valid = true, opaque = true}},
						},
					)
					if !built {
						_ = harness.test_fail("the crossfade graph did not build")
						continue
					}
					if step == 1 {
						total_passes += graph.count
						invalid_layers += graph.invalid_layers
						_ = harness.test_require(
							graph.targets == 4,
							"the crossfade graph allocates the mix temps",
						)
						_ = harness.test_require(graph.count == 6, "the crossfade graph emits six passes")
						_ = harness.test_require(
							pass_sequence(
								graph,
								[]render.Pass_Kind{.Fill, .Fill, .Draw, .Fill, .Draw, .Mix},
							),
							"the crossfade graph fills, draws a pair and mixes",
						)
						_ = harness.test_require(
							graph.passes[2].from_source && !graph.passes[4].from_source,
							"only the outgoing draw reads the from source",
						)
						_ = harness.test_require(
							graph.passes[5].input == render.TARGET_MIX_A &&
							graph.passes[5].input2 == render.TARGET_MIX_B &&
							graph.passes[5].mix == 0.5,
							"the mix reads A then B at progress 0.5",
						)
					}
					target, rendered := render_gpu.render_frame(
						device,
						graph,
						[]render_gpu.Layer_Sources{{primary = incoming, from = from_view}},
					)
					if !rendered {
						_ = harness.test_fail("the crossfade frame did not render at %.2f", progress)
						continue
					}
					pixels, read := render_gpu.read_rgba(device, target)
					if read {
						center := pixel_at(pixels, 320, 160, 90)
						switch step {
						case 0:
							_ = harness.test_require(
								channel_near(center.r, 0, 1) && channel_near(center.b, 255, 1),
								"crossfade zero is the outgoing source: %v",
								center,
							)
						case 1:
							_ = harness.test_require(
								channel_near(center.r, 128, 1) &&
								channel_near(center.g, 0, 1) &&
								channel_near(center.b, 128, 1),
								"crossfade half mixes both sources: %v",
								center,
							)
							_ = render_compare_scene(
								"core-crossfade",
								"render_core_crossfade_pct",
								"render_core_crossfade_max_delta",
								{pixels = pixels, width = 320, height = 180},
							)
						case 2:
							_ = harness.test_require(
								channel_near(center.r, 255, 1) && channel_near(center.b, 0, 1),
								"crossfade one is the incoming source: %v",
								center,
							)
						}
						delete(pixels)
					} else {
						_ = harness.test_fail("the crossfade target did not read back")
					}
					render_gpu.release(device, target)
				}
				render_gpu.capture_destroy(device, &captured)
			} else {
				_ = harness.test_fail("the crossfade frame is missing")
			}
			model.timeline_clear(&cross_timeline)
		} else {
			_ = harness.test_fail("the crossfade sources did not upload")
		}
		render_gpu.destroy_source(device, incoming)
		render_gpu.destroy_source(device, outgoing)
	}

	{
		green_pixels := solid_rgba(320, 180, 0, 255, 0, 0)
		green, green_ok := render_gpu.create_source(device, 320, 180, green_pixels)
		delete(green_pixels)
		if green_ok {
			green.opaque = true
			green_frame: scene.Frame
			green_frame.count = 1
			green_frame.layers[0].opacity = 1
			graph, built := render.build(
				{
					spec = core_spec(green_frame, scene.zoom_identity(), 320, 180),
					sources = []render.Source{{width = 320, height = 180, valid = true, opaque = true}},
				},
			)
			if built {
				target, rendered := render_gpu.render_frame(
					device,
					graph,
					[]render_gpu.Layer_Sources{{primary = green}},
				)
				if rendered {
					pixels, read := render_gpu.read_rgba(device, target)
					if read {
						center := pixel_at(pixels, 320, 160, 90)
						_ = harness.test_require(
							center.a == 255 &&
							channel_near(center.r, 0, 1) &&
							channel_near(center.g, 255, 1) &&
							channel_near(center.b, 0, 1),
							"an opaque source with zero texture alpha draws opaque: %v",
							center,
						)
						delete(pixels)
					} else {
						_ = harness.test_fail("the opaque-alpha target did not read back")
					}
					render_gpu.release(device, target)
				} else {
					_ = harness.test_fail("the opaque-alpha frame did not render")
				}
			} else {
				_ = harness.test_fail("the opaque-alpha graph did not build")
			}
		} else {
			_ = harness.test_fail("the opaque-alpha source did not upload")
		}
		render_gpu.destroy_source(device, green)
	}

	measured := render_gpu.stats(device)
	render_gpu.close(device)
	closed = true
	mf_users_after := mf.user_count()
	harness.test_metric("mf_users", f64(mf_users_after - mf_users_before))
	_ = harness.test_require(
		mf_users_after == mf_users_before,
		"close released the render core's MF user",
	)
	harness.test_metric("feature_level", f64(feature))
	harness.test_metric("passes", f64(total_passes))
	harness.test_metric("layers", f64(layer_count))
	harness.test_metric("invalid_layers", f64(invalid_layers))
	harness.test_metric("draws", f64(measured.draws))
	harness.test_metric("fills", f64(measured.fills))
	harness.test_metric("crops", f64(measured.crops))
	harness.test_metric("mixes", f64(measured.mixes))
	harness.test_metric("effects", f64(measured.effects))
	harness.test_metric("pool_reuses", f64(measured.pool_reuses))
	harness.test_metric("shader_compiles", f64(measured.shader_compiles))
	harness.test_metric("state_swaps", f64(measured.state_swaps))
	fmt.printf(
		"render-core passes=%d layers=%d draws=%d fills=%d crops=%d mixes=%d effects=%d reuses=%d acquires=%d compiles=%d swaps=%d\n",
		total_passes,
		layer_count,
		measured.draws,
		measured.fills,
		measured.crops,
		measured.mixes,
		measured.effects,
		measured.pool_reuses,
		measured.pool_acquires,
		measured.shader_compiles,
		measured.state_swaps,
	)

	harness.test_end()
	return .Done
}

Pixel :: struct {
	r, g, b, a: u8,
}

pixel_at :: proc(pixels: []u8, width, x, y: int) -> Pixel {
	index := (y * width + x) * 4
	if index + 3 >= len(pixels) {
		return {}
	}
	return {r = pixels[index], g = pixels[index + 1], b = pixels[index + 2], a = pixels[index + 3]}
}

channel_near :: proc(value: u8, want, tolerance: int) -> bool {
	difference := int(value) - want
	if difference < 0 {
		difference = -difference
	}
	return difference <= tolerance
}

red_at :: proc(pixels: []u8, width, x, y: int) -> bool {
	color := pixel_at(pixels, width, x, y)
	return color.r >= 200 && color.g <= 10 && color.b <= 10
}

grade_expected :: proc(rgb: [3]f32, grade: effect.Grade) -> [3]f32 {
	color := rgb * math.pow_f32(2, grade.exposure)
	color = (color - 0.5) * grade.contrast + 0.5
	luma := 0.2126 * color[0] + 0.7152 * color[1] + 0.0722 * color[2]
	color = luma + (color - luma) * grade.saturation
	return {clamp(color[0], 0, 1), clamp(color[1], 0, 1), clamp(color[2], 0, 1)}
}

pass_count :: proc(graph: render.Graph, kind: render.Pass_Kind) -> int {
	count := 0
	for index in 0 ..< graph.count {
		if graph.passes[index].kind == kind {
			count += 1
		}
	}
	return count
}

pass_sequence :: proc(graph: render.Graph, kinds: []render.Pass_Kind) -> bool {
	if graph.count != len(kinds) {
		return false
	}
	for kind, index in kinds {
		if graph.passes[index].kind != kind {
			return false
		}
	}
	return true
}

checker_value :: proc(x, y: int) -> int {
	return (x + y) % 2 == 0 ? 255 : 0
}

checker_rgba :: proc(width, height: int) -> []u8 {
	pixels := make([]u8, width * height * 4)
	for y in 0 ..< height {
		for x in 0 ..< width {
			value := u8(checker_value(x, y))
			index := (y * width + x) * 4
			pixels[index + 0] = value
			pixels[index + 1] = value
			pixels[index + 2] = value
			pixels[index + 3] = 255
		}
	}
	return pixels
}

solid_rgba :: proc(width, height: int, r, g, b, a: u8) -> []u8 {
	pixels := make([]u8, width * height * 4)
	for index := 0; index < len(pixels); index += 4 {
		pixels[index + 0] = r
		pixels[index + 1] = g
		pixels[index + 2] = b
		pixels[index + 3] = a
	}
	return pixels
}

ZOOM_STRIPE_MIN :: 0.10
ZOOM_STRIPE_MAX :: 0.20
ZOOM_RECT_MIN :: 0.24
ZOOM_RECT_MAX :: 0.76

zoom_source_rgba :: proc(width, height: int) -> []u8 {
	pixels := make([]u8, width * height * 4)
	for y in 0 ..< height {
		for x in 0 ..< width {
			u := f64(x) / f64(width)
			v := f64(y) / f64(height)
			index := (y * width + x) * 4
			switch {
			case u >= ZOOM_STRIPE_MIN && u < ZOOM_STRIPE_MAX:
				pixels[index + 1] = 255
			case u >= ZOOM_RECT_MIN && u <= ZOOM_RECT_MAX &&
			     v >= ZOOM_RECT_MIN && v <= ZOOM_RECT_MAX:
				pixels[index + 0] = 255
			}
			pixels[index + 3] = 255
		}
	}
	return pixels
}
