package scene

import "core:testing"

import "../cursor"
import "../effect"
import "../model"

@(test)
test_draw_spec_identity_crop :: proc(t: ^testing.T) {
	timeline := make_timeline(1)
	defer model.timeline_clear(&timeline)
	track := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, track, 0, 0, 4, 1)
	cache: Zoom_Cache
	defer zoom_cache_destroy(&cache)

	spec := draw_spec(&timeline, 1, track, &cache, 1920, 1080, 1280, 720)
	testing.expect(t, spec.valid, "the clip has a valid spec")
	testing.expect(t, !spec.crop_active, "an unzoomed view has no crop")
	testing.expect(t, spec.zoom.viewport.width == 1, "the identity viewport is full")
	testing.expect(t, spec.width == 1920 && spec.height == 1080, "the output size is recorded")
	testing.expect(
		t,
		spec.composite_width == 1280 && spec.composite_height == 720,
		"the composite size is recorded",
	)
}

@(test)
test_draw_spec_active_crop_matches_source_rect :: proc(t: ^testing.T) {
	timeline := make_timeline(1)
	defer model.timeline_clear(&timeline)
	track := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, track, 0, 0, 4, 1)
	append(&timeline.sources[0].cursor.samples, cursor.Sample{time = 1, x = 0.2, y = 0.3})
	append(&timeline.sources[0].cursor.samples, cursor.Sample{time = 2, x = 0.8, y = 0.7})
	append(
		&timeline.zoom_regions,
		model.Zoom_Region{start = 0.5, end = 3.5, amount = 2, instant = true},
	)
	cache: Zoom_Cache
	defer zoom_cache_destroy(&cache)

	spec := draw_spec(&timeline, 1, track, &cache, 200, 100, 0, 0)
	testing.expect(t, spec.valid, "the zoomed clip has a valid spec")
	testing.expect(t, spec.crop_active, "a zoomed view has a crop")
	expect_close(t, f64(spec.crop[0]), 0.1, "the crop starts at the viewport left")
	expect_close(t, f64(spec.crop[1]), 0.15, "the crop starts at the viewport top")
	expect_close(t, f64(spec.crop[2]), 0.5, "the crop spans half the width")
	expect_close(t, f64(spec.crop[3]), 0.5, "the crop spans half the height")

	rect := crop_source_rect(spec.crop, spec.crop_active, spec.width, spec.height)
	expect_close(t, f64(rect[0]), 20, "the pixel crop starts at 20")
	expect_close(t, f64(rect[1]), 15, "the pixel crop starts at 15")
	expect_close(t, f64(rect[2]), 100, "the pixel crop spans half the frame width")
	expect_close(t, f64(rect[3]), 50, "the pixel crop spans half the frame height")
}

@(test)
test_draw_spec_sub_threshold_zoom_has_no_crop :: proc(t: ^testing.T) {
	timeline := make_timeline(1)
	defer model.timeline_clear(&timeline)
	track := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, track, 0, 0, 4, 1)
	append(
		&timeline.zoom_regions,
		model.Zoom_Region{start = 0.5, end = 3.5, amount = 1.0004, instant = true},
	)
	cache: Zoom_Cache
	defer zoom_cache_destroy(&cache)

	spec := draw_spec(&timeline, 1, track, &cache, 100, 100, 0, 0)
	testing.expect(t, spec.valid, "the sub-threshold clip has a valid spec")
	expect_close(t, spec.zoom.scale, 1.0004, "the raw zoom keeps the resolved scale")
	testing.expect(t, spec.zoom.viewport.width < 1, "the viewport is slightly inset")
	testing.expect(t, !spec.crop_active, "a sub-threshold zoom does not crop")

	rect := crop_source_rect(spec.crop, spec.crop_active, spec.width, spec.height)
	testing.expect(t, rect == [4]f32{0, 0, 100, 100}, "an inactive crop is the full frame")
}

@(test)
test_draw_spec_invalid_output_records_sizes :: proc(t: ^testing.T) {
	timeline := make_timeline(0)
	defer model.timeline_clear(&timeline)
	cache: Zoom_Cache
	defer zoom_cache_destroy(&cache)

	spec := draw_spec(&timeline, 3.5, -1, &cache, 640, 360, 320, 180)
	testing.expect(t, !spec.valid, "an empty timeline has no valid spec")
	testing.expect(t, spec.frame.count == 0, "an invalid spec has no layers")
	testing.expect(t, spec.width == 640 && spec.height == 360, "the output size is still recorded")
	testing.expect(
		t,
		spec.composite_width == 320 && spec.composite_height == 180,
		"the composite size is still recorded",
	)
}

@(test)
test_draw_spec_preserves_frame_layers :: proc(t: ^testing.T) {
	timeline := make_timeline(2)
	defer model.timeline_clear(&timeline)
	bottom := model.timeline_add_track(&timeline, .Media)
	top := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, bottom, 0, 1, 5, 2)
	_ = add_clip(&timeline, top, 1, 0, 4, 1)
	grade := effect.grade_ref({exposure = 0.5})
	timeline.tracks[top].clips[0].effect = grade
	cache: Zoom_Cache
	defer zoom_cache_destroy(&cache)

	spec := draw_spec(&timeline, 1.5, top, &cache, 100, 100, 0, 0)
	frame, ok := frame_at(&timeline, 1.5)
	testing.expect(t, ok && spec.valid, "the frame is valid")
	testing.expect(t, spec.frame.count == frame.count, "the layer count is preserved")
	for layer, index in frame.layers[:frame.count] {
		got := spec.frame.layers[index]
		testing.expect(
			t,
			got.clip == layer.clip && got.track == layer.track,
			"the layer identity is preserved",
		)
		testing.expect(t, got.source == layer.source, "the layer source is preserved")
		expect_close(t, got.source_time, layer.source_time, "the source time is preserved")
		testing.expect(
			t,
			got.speed == layer.speed && got.opacity == layer.opacity && got.z == layer.z,
			"the layer plan is preserved",
		)
		testing.expect(
			t,
			got.effect.id == layer.effect.id && got.effect.version == layer.effect.version,
			"the effect is preserved",
		)
	}
	testing.expect(t, spec.frame.layers[1].effect.id == grade.id, "the top layer carries the grade")
}

@(test)
test_draw_spec_zoom_follows_the_program_layer :: proc(t: ^testing.T) {
	timeline := make_timeline(2)
	defer model.timeline_clear(&timeline)
	bottom := model.timeline_add_track(&timeline, .Media)
	top := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, bottom, 0, 0, 4, 1)
	_ = add_clip(&timeline, top, 1, 0, 4, 1)
	append(&timeline.sources[0].cursor.samples, cursor.Sample{time = 1, x = 0.1, y = 0.1})
	append(&timeline.sources[1].cursor.samples, cursor.Sample{time = 1, x = 0.9, y = 0.9})
	append(
		&timeline.zoom_regions,
		model.Zoom_Region{start = 0.5, end = 3.5, amount = 2, instant = true},
	)
	cache: Zoom_Cache
	defer zoom_cache_destroy(&cache)

	by_program := draw_spec(&timeline, 1, bottom, &cache, 100, 100, 0, 0)
	testing.expect(t, by_program.zoom.scale == 2, "the program layer resolves the zoom")
	expect_close(t, by_program.zoom.centre.x, 0.1, "the zoom follows the program layer's cursor")

	fallback := draw_spec(&timeline, 1, -1, &cache, 100, 100, 0, 0)
	expect_close(
		t,
		fallback.zoom.centre.x,
		0.9,
		"without a program layer the top layer anchors the zoom",
	)
}

@(test)
test_draw_spec_round_trips_at_a_clip_boundary :: proc(t: ^testing.T) {
	timeline := make_timeline(2)
	defer model.timeline_clear(&timeline)
	track := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, track, 0, 0, 2, 1)
	_ = add_clip(&timeline, track, 1, 2, 6, 1)
	cache: Zoom_Cache
	defer zoom_cache_destroy(&cache)

	before := draw_spec(&timeline, 1.999, track, &cache, 100, 100, 0, 0)
	testing.expect(
		t,
		before.valid && before.frame.layers[0].clip == 0,
		"before the boundary the first clip wins",
	)

	at := draw_spec(&timeline, 2, track, &cache, 100, 100, 0, 0)
	testing.expect(t, at.valid, "the boundary has a valid spec")
	layer := at.frame.layers[0]
	testing.expect(t, layer.clip == 1, "at the boundary the next clip wins")
	expect_close(t, layer.source_time, 2, "the next clip starts at source_in")

	recovered, ok := layer_output_time(&timeline, layer, layer.source_time)
	testing.expect(t, ok, "the layer maps back to an output time")
	expect_close(t, recovered, 2, "the boundary round-trips")
}

@(test)
test_camera_view_is_identity_when_inactive :: proc(t: ^testing.T) {
	view := zoom_identity()
	testing.expect(t, camera_view(view, effect.none(), 0.5) == view, "no camera leaves the view")
	testing.expect(
		t,
		camera_view(view, effect.Ref{}, 0.5) == view,
		"a zero ref leaves the view",
	)
}

@(test)
test_camera_view_default_camera_preserves_zoom :: proc(t: ^testing.T) {
	view := Zoom_View {
		scale    = 2,
		centre   = {x = 0.2, y = 0.3},
		viewport = {x = 0.1, y = 0.15, width = 0.5, height = 0.5},
	}
	camera := effect.camera_ref(effect.DEFAULT_CAMERA)
	testing.expect(
		t,
		camera_view(view, camera, 0.5) == view,
		"a default camera leaves an existing zoom view unchanged",
	)
}

@(test)
test_camera_view_lerps_zoom_and_centres :: proc(t: ^testing.T) {
	view := zoom_identity()
	camera := effect.camera_ref({zoom_start = 1, zoom_end = 3, centre_x = 0.25, centre_y = 0.75})

	half := camera_view(view, camera, 0.5)
	expect_close(t, half.scale, 2, "the camera lerps its zoom")
	expect_close(t, half.centre.x, 0.25, "the camera centre anchors x")
	expect_close(t, half.centre.y, 0.75, "the camera centre anchors y")
	expect_close(t, half.viewport.width, 0.5, "the viewport narrows with the scale")
	expect_close(t, half.viewport.x, 0.125, "x keeps the camera centre at the viewport centre")
	expect_close(t, half.viewport.y, 0.375, "y keeps the camera centre at the viewport centre")

	start := camera_view(view, camera, 0)
	expect_close(t, start.scale, 1, "progress clamps at the start zoom")
	end := camera_view(view, camera, 5)
	expect_close(t, end.scale, 3, "progress clamps at the end zoom")
}

@(test)
test_draw_spec_folds_camera_into_the_crop :: proc(t: ^testing.T) {
	timeline := make_timeline(1)
	defer model.timeline_clear(&timeline)
	track := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, track, 0, 0, 4, 1)
	timeline.tracks[track].clips[0].camera = effect.camera_ref(
		{zoom_start = 2, zoom_end = 2, centre_x = 0.25, centre_y = 0.25},
	)
	cache: Zoom_Cache
	defer zoom_cache_destroy(&cache)

	spec := draw_spec(&timeline, 1, track, &cache, 100, 100, 0, 0)
	testing.expect(t, spec.valid, "the camera clip has a valid spec")
	testing.expect(t, spec.crop_active, "a camera zoom crops")
	expect_close(t, spec.zoom.scale, 2, "the camera multiplies the zoom scale")
	expect_close(t, f64(spec.crop[0]), 0.125, "the crop follows the camera x")
	expect_close(t, f64(spec.crop[1]), 0.125, "the crop follows the camera y")
	expect_close(t, f64(spec.crop[2]), 0.5, "the crop spans the camera width")
	expect_close(t, f64(spec.crop[3]), 0.5, "the crop spans the camera height")
}

