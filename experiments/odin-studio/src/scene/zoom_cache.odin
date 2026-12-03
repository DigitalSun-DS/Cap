package scene

import "../model"

// The cluster build allocates, so callers keep one cache per draw surface. A key
// hit is allocation-free; `resolve` returns identity when no region or layer
// owns the output time.
Zoom_Cache :: struct {
	valid:      bool,
	track:      int,
	clip:       int,
	source:     int,
	clip_start: f64,
	source_in:  f64,
	source_out: f64,
	speed:      f64,
	start:      f64,
	end:        f64,
	amount:     f64,
	instant:    bool,
	built:      Zoom_Timeline,
}

zoom_cache_resolve :: proc(
	cache: ^Zoom_Cache,
	timeline: ^model.Timeline,
	output: f64,
	layer: Layer,
	has_layer: bool,
) -> Zoom_View {
	if cache == nil {
		return zoom_identity()
	}
	region, _, has_region := zoom_region_at(timeline, output)
	if !has_region || !has_layer {
		zoom_cache_drop(cache)
		return zoom_identity()
	}
	clip := model.Timeline_Clip{}
	clip_start := 0.0
	if track := model.timeline_track(timeline, layer.track); track != nil &&
	   layer.clip >= 0 && layer.clip < len(track.clips) {
		clip = track.clips[layer.clip]
		clip_start = model.track_clip_start(track, layer.clip)
	}
	speed := model.clip_speed(clip)
	if !cache.valid ||
	   cache.track != layer.track ||
	   cache.clip != layer.clip ||
	   cache.source != layer.source ||
	   cache.clip_start != clip_start ||
	   cache.source_in != clip.source_in ||
	   cache.source_out != clip.source_out ||
	   cache.speed != speed ||
	   cache.start != region.start ||
	   cache.end != region.end ||
	   cache.amount != region.amount ||
	   cache.instant != region.instant {
		zoom_timeline_destroy(&cache.built)
		cache.built = zoom_timeline_build(timeline, layer, region)
		cache.valid = true
		cache.track = layer.track
		cache.clip = layer.clip
		cache.source = layer.source
		cache.clip_start = clip_start
		cache.source_in = clip.source_in
		cache.source_out = clip.source_out
		cache.speed = speed
		cache.start = region.start
		cache.end = region.end
		cache.amount = region.amount
		cache.instant = region.instant
	}
	return zoom_at(cache.built, output)
}

// Preview, scrub and export must agree on when a crop is visible and which
// layer anchors it; `scale` only leaves identity after the spring has moved.
ZOOM_ACTIVE_SCALE :: 1.0005

zoom_is_active :: proc(view: Zoom_View) -> bool {
	return view.scale > ZOOM_ACTIVE_SCALE
}

// The program layer anchors the cursor follow; a frame without one falls back
// to the top layer, exactly like the preview resolver.
zoom_view_for :: proc(
	timeline: ^model.Timeline,
	frame: Frame,
	program: Layer,
	has_program: bool,
	output: f64,
	cache: ^Zoom_Cache,
) -> Zoom_View {
	layer := program
	has_layer := has_program
	if !has_layer {
		layer, has_layer = top_layer(frame)
	}
	return zoom_cache_resolve(cache, timeline, output, layer, has_layer)
}

zoom_cache_drop :: proc(cache: ^Zoom_Cache) {
	if cache == nil {
		return
	}
	if cache.valid {
		zoom_timeline_destroy(&cache.built)
	}
	cache.valid = false
}

zoom_cache_destroy :: proc(cache: ^Zoom_Cache) {
	if cache == nil {
		return
	}
	zoom_timeline_destroy(&cache.built)
	cache^ = {}
}
