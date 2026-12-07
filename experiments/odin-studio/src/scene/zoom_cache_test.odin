package scene

import "core:testing"

import "../cursor"
import "../model"

@(test)
test_zoom_cache_hits_and_rebuilds_on_a_region_edit :: proc(t: ^testing.T) {
	timeline := make_timeline(1)
	defer model.timeline_clear(&timeline)
	track := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, track, 0, 0, 4, 1)
	append(&timeline.sources[0].cursor.samples, cursor.Sample{time = 1, x = 0.2, y = 0.3})
	append(&timeline.sources[0].cursor.samples, cursor.Sample{time = 2, x = 0.8, y = 0.7})
	append(&timeline.zoom_regions, model.Zoom_Region{start = 0.5, end = 3.5, amount = 2})
	frame, _ := frame_at(&timeline, 1.5)
	layer := frame.layers[0]
	cache: Zoom_Cache
	defer zoom_cache_destroy(&cache)

	first := zoom_cache_resolve(&cache, &timeline, 1.5, layer, true)
	testing.expect(t, first.scale > 1.5, "the cache resolves the region")
	testing.expect(t, cache.valid && cache.amount == 2, "the cache keeps the region key")
	built := raw_data(cache.built.clusters)

	again := zoom_cache_resolve(&cache, &timeline, 2.0, layer, true)
	testing.expect(t, raw_data(cache.built.clusters) == built, "a key hit keeps the built clusters")
	testing.expect(t, again.scale > 1.5, "a key hit still resolves the view")

	timeline.zoom_regions[0].amount = 3
	edited := zoom_cache_resolve(&cache, &timeline, 2.0, layer, true)
	testing.expect(t, cache.amount == 3, "a region edit rebuilds the key")
	testing.expect(t, edited.scale > again.scale, "the rebuilt view follows the new amount")
}

@(test)
test_zoom_cache_is_identity_without_a_region_or_layer :: proc(t: ^testing.T) {
	timeline := make_timeline(1)
	defer model.timeline_clear(&timeline)
	track := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, track, 0, 0, 4, 1)
	frame, _ := frame_at(&timeline, 1)
	layer := frame.layers[0]
	cache: Zoom_Cache
	defer zoom_cache_destroy(&cache)

	no_region := zoom_cache_resolve(&cache, &timeline, 1, layer, true)
	testing.expect(t, no_region.scale == 1 && no_region.viewport.width == 1, "no region is identity")
	testing.expect(t, !cache.valid, "no region keeps no built clusters")

	append(&timeline.zoom_regions, model.Zoom_Region{start = 0.5, end = 3.5, amount = 2, instant = true})
	zoomed := zoom_cache_resolve(&cache, &timeline, 1, layer, true)
	testing.expect(t, zoomed.scale == 2, "the region zooms with a layer")

	no_layer := zoom_cache_resolve(&cache, &timeline, 1, {}, false)
	testing.expect(t, no_layer.scale == 1 && no_layer.viewport.width == 1, "no layer is identity")
	testing.expect(t, !cache.valid, "no layer drops the built cache")
}

@(test)
test_zoom_cache_source_rect_spans_the_viewport :: proc(t: ^testing.T) {
	timeline := make_timeline(1)
	defer model.timeline_clear(&timeline)
	track := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, track, 0, 0, 4, 1)
	append(&timeline.zoom_regions, model.Zoom_Region{start = 0.5, end = 3.5, amount = 2, instant = true})
	frame, _ := frame_at(&timeline, 1)
	cache: Zoom_Cache
	defer zoom_cache_destroy(&cache)

	view := zoom_cache_resolve(&cache, &timeline, 1, frame.layers[0], true)
	crop, active := normalized_crop(view)
	src := crop_source_rect(crop, active, 200, 100)
	expect_close(t, f64(src[0]), 50, "the source rect starts at the viewport left")
	expect_close(t, f64(src[1]), 25, "the source rect starts at the viewport top")
	expect_close(t, f64(src[2]), 100, "the source rect spans half the frame width")
	expect_close(t, f64(src[3]), 50, "the source rect spans half the frame height")
}
