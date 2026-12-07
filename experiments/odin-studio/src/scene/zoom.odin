package scene

import "core:math"
import "core:slice"

import "../cursor"
import "../effect"
import "../model"

AUTO_START_MIN_MS :: 1.0
AUTO_PRE_MS :: 300.0
AUTO_POST_MS :: 2500.0
AUTO_END_CLAMP_MS :: 800.0
AUTO_TRAILING_CLICK_MS :: 1000.0
AUTO_MERGE_MS :: 2500.0
AUTO_MIN_MS :: 100.0

ZOOM_SPRING_HZ :: 2.0
CLUSTER_WIDTH :: 0.5
CLUSTER_HEIGHT :: 0.7
ZOOM_EPSILON :: 1e-9
ZOOM_RELEASE_SECONDS :: 0.3

Zoom_Point :: struct {
	x: f64,
	y: f64,
}

Zoom_Viewport :: struct {
	x:      f64,
	y:      f64,
	width:  f64,
	height: f64,
}

Zoom_View :: struct {
	scale:    f64,
	centre:   Zoom_Point,
	viewport: Zoom_Viewport,
}

Zoom_Cluster :: struct {
	start:  f64,
	centre: Zoom_Point,
}

Zoom_Timeline :: struct {
	region:   model.Zoom_Region,
	clusters: [dynamic]Zoom_Cluster,
}

zoom_range :: struct {
	start: f64,
	end:   f64,
}

zoom_identity :: proc() -> Zoom_View {
	return {
		scale = 1,
		centre = {x = 0.5, y = 0.5},
		viewport = {x = 0, y = 0, width = 1, height = 1},
	}
}

zoom_finite :: proc(value: f64) -> bool {
	return !math.is_nan(value) && !math.is_inf(value)
}

// Mirrors Cap's v1 auto zoom rules: a click opens a padded range, nearby ranges
// merge, and each merged range is shortened into free space at whole
// milliseconds.
auto_zoom_regions :: proc(
	clicks: []cursor.Click,
	duration: f64,
	amount: f64 = model.DEFAULT_ZOOM_AMOUNT,
) -> []model.Zoom_Region {
	duration_ms := duration * 1000
	if !zoom_finite(duration_ms) || duration_ms <= 0 {
		return nil
	}
	ranges: [dynamic]zoom_range
	defer delete(ranges)
	for click in clicks {
		time_ms := click.time * 1000
		if !zoom_finite(time_ms) || time_ms >= duration_ms - AUTO_TRAILING_CLICK_MS {
			continue
		}
		time_ms = math.floor(time_ms)
		append(
			&ranges,
			zoom_range {
				start = max(time_ms - AUTO_PRE_MS, AUTO_START_MIN_MS),
				end = min(time_ms + AUTO_POST_MS, duration_ms - AUTO_END_CLAMP_MS),
			},
		)
	}
	if len(ranges) == 0 {
		return nil
	}
	slice.sort_by(ranges[:], zoom_range_compare)
	merged := merge_zoom_ranges(ranges[:])
	defer delete(merged)

	placed: [dynamic]zoom_range
	defer delete(placed)
	for item in merged {
		start := math.floor(item.start)
		end := math.floor(item.end)
		length := max(end - start, AUTO_MIN_MS)
		if free, ok := free_zoom_range_at(placed[:], start, length, duration_ms); ok {
			insert_zoom_range(&placed, free)
		}
	}
	if len(placed) == 0 {
		return nil
	}

	count := min(len(placed), model.MAX_ZOOM_REGIONS)
	regions := make([]model.Zoom_Region, count)
	clamped_amount := model.zoom_amount(amount)
	for item, index in placed[:count] {
		regions[index] = {
			start  = item.start / 1000,
			end    = item.end / 1000,
			amount = clamped_amount,
		}
	}
	return regions
}

auto_zoom_regions_for_track :: proc(
	timeline: ^model.Timeline,
	track_index: int,
	amount: f64 = model.DEFAULT_ZOOM_AMOUNT,
) -> []model.Zoom_Region {
	if timeline == nil {
		return nil
	}
	track := model.timeline_track(timeline, track_index)
	if track == nil || track.kind != .Media || len(track.clips) == 0 {
		return nil
	}
	duration := model.track_duration(track)
	if duration <= 0 {
		return nil
	}

	clicks: [dynamic]cursor.Click
	defer delete(clicks)
	for clip, clip_index in track.clips {
		if clip.source < 0 || clip.source >= len(timeline.sources) {
			continue
		}
		start := model.track_clip_start(track, clip_index)
		speed := model.clip_speed(clip)
		for click in timeline.sources[clip.source].cursor.clicks {
			if click.time < clip.source_in || click.time > clip.source_out {
				continue
			}
			append(
				&clicks,
				cursor.Click {
					time = start + (click.time - clip.source_in) / speed,
					button = click.button,
				},
			)
		}
	}
	if len(clicks) == 0 {
		return nil
	}
	slice.sort_by(clicks[:], click_compare)
	return auto_zoom_regions(clicks[:], duration, amount)
}

zoom_range_compare :: proc(a, b: zoom_range) -> bool {
	return a.start < b.start
}

click_compare :: proc(a, b: cursor.Click) -> bool {
	return a.time < b.time
}

merge_zoom_ranges :: proc(ranges: []zoom_range) -> [dynamic]zoom_range {
	merged: [dynamic]zoom_range
	for item in ranges {
		if len(merged) > 0 && item.start <= merged[len(merged) - 1].end + AUTO_MERGE_MS {
			last := &merged[len(merged) - 1]
			last.end = max(last.end, item.end)
		} else {
			append(&merged, item)
		}
	}
	return merged
}

free_zoom_range_at :: proc(
	placed: []zoom_range,
	at, length, duration_ms: f64,
) -> (zoom_range, bool) {
	for item in placed {
		if item.start < at && item.end > at {
			return {}, false
		}
	}
	floor := 0.0
	ceiling := duration_ms
	for item in placed {
		if item.end <= at {
			floor = max(floor, item.end)
		}
		if item.start >= at {
			ceiling = min(ceiling, item.start)
		}
	}
	if ceiling - floor < AUTO_MIN_MS {
		return {}, false
	}
	end := min(ceiling, at + length)
	return {start = max(end - length, floor), end = end}, true
}

insert_zoom_range :: proc(placed: ^[dynamic]zoom_range, item: zoom_range) {
	index := len(placed^)
	for index > 0 && placed[index - 1].start > item.start {
		index -= 1
	}
	append(placed, zoom_range{})
	for i := len(placed^) - 1; i > index; i -= 1 {
		placed[i] = placed[i - 1]
	}
	placed[index] = item
}

// Build once per program layer and region; `zoom_at` is allocation-free and
// safe to call per frame, and the caller owns `zoom_timeline_destroy`.
zoom_timeline_build :: proc(
	timeline: ^model.Timeline,
	layer: Layer,
	region: model.Zoom_Region,
) -> Zoom_Timeline {
	result := Zoom_Timeline{region = region}
	if timeline == nil || layer.track < 0 || layer.track >= len(timeline.tracks) {
		return result
	}
	track := model.timeline_track(timeline, layer.track)
	if track == nil || layer.clip < 0 || layer.clip >= len(track.clips) {
		return result
	}
	clip := track.clips[layer.clip]
	if clip.source < 0 || clip.source >= len(timeline.sources) {
		return result
	}

	amount := model.zoom_amount(region.amount)
	cluster_width := CLUSTER_WIDTH / amount
	cluster_height := CLUSTER_HEIGHT / amount
	samples := timeline.sources[clip.source].cursor.samples
	clip_start := model.track_clip_start(track, layer.clip)
	speed := model.clip_speed(clip)

	min_x, max_x, min_y, max_y := 0.0, 0.0, 0.0, 0.0
	start := 0.0
	have_cluster := false
	have_last := false
	last_x, last_y := 0.0, 0.0
	clusters: [dynamic]Zoom_Cluster
	for sample in samples {
		if !zoom_finite(f64(sample.time)) || !zoom_finite(f64(sample.x)) ||
		   !zoom_finite(f64(sample.y)) {
			continue
		}
		if sample.time < clip.source_in - ZOOM_EPSILON {
			continue
		}
		// Cursor samples are time-ordered (the sidecar decode sorts them).
		if sample.time > clip.source_out + ZOOM_EPSILON {
			break
		}
		output := clip_start + max(f64(sample.time) - clip.source_in, 0) / speed
		x, y := f64(sample.x), f64(sample.y)
		if output < region.start - ZOOM_EPSILON {
			last_x, last_y = x, y
			have_last = true
			continue
		}
		if output > region.end + ZOOM_EPSILON {
			break
		}
		if !have_cluster {
			if have_last {
				min_x, max_x = last_x, last_x
				min_y, max_y = last_y, last_y
				start = region.start
			} else {
				min_x, max_x = x, x
				min_y, max_y = y, y
				start = output
			}
			have_cluster = true
		}
		next_min_x := min(min_x, x)
		next_max_x := max(max_x, x)
		next_min_y := min(min_y, y)
		next_max_y := max(max_y, y)
		if next_max_x - next_min_x <= cluster_width &&
		   next_max_y - next_min_y <= cluster_height {
			min_x, max_x = next_min_x, next_max_x
			min_y, max_y = next_min_y, next_max_y
			continue
		}
		append(
			&clusters,
			Zoom_Cluster {
				start = start,
				centre = clamp_point((min_x + max_x) * 0.5, (min_y + max_y) * 0.5),
			},
		)
		min_x, max_x = x, x
		min_y, max_y = y, y
		start = output
	}
	if !have_cluster && have_last {
		min_x, max_x = last_x, last_x
		min_y, max_y = last_y, last_y
		start = region.start
		have_cluster = true
	}
	if have_cluster {
		append(
			&clusters,
			Zoom_Cluster {
				start = start,
				centre = clamp_point((min_x + max_x) * 0.5, (min_y + max_y) * 0.5),
			},
		)
	}
	result.clusters = clusters
	return result
}

zoom_timeline_destroy :: proc(zoom: ^Zoom_Timeline) {
	if zoom == nil {
		return
	}
	delete(zoom.clusters)
	zoom^ = {}
}

// The region that owns `output`: the latest-started region whose span covers
// it, with the endpoint included. Regions are sorted by start after a clamp,
// but the scan also tolerates an unsorted list so a caller can resolve a live
// edit.
zoom_region_at :: proc(timeline: ^model.Timeline, output: f64) -> (region: model.Zoom_Region, index: int, ok: bool) {
	index = -1
	if timeline == nil || !zoom_finite(output) {
		return
	}
	for candidate, candidate_index in timeline.zoom_regions {
		if !zoom_finite(candidate.start) || !zoom_finite(candidate.end) ||
		   candidate.end <= candidate.start || output < candidate.start - ZOOM_EPSILON {
			continue
		}
		if output > candidate.end + ZOOM_EPSILON {
			continue
		}
		if index >= 0 && candidate.start < region.start {
			continue
		}
		region = candidate
		index = candidate_index
		ok = true
	}
	return
}

timeline_max_zoom :: proc(timeline: ^model.Timeline) -> f64 {
	if timeline == nil {
		return 1
	}
	best := 1.0
	for region in timeline.zoom_regions {
		if !zoom_finite(region.start) || !zoom_finite(region.end) || region.end <= region.start {
			continue
		}
		amount := model.zoom_amount(region.amount)
		if amount > best {
			best = amount
		}
	}
	return best
}

zoom_at :: proc(zoom: Zoom_Timeline, output: f64) -> Zoom_View {
	view := zoom_identity()
	region := zoom.region
	if !zoom_finite(region.start) || !zoom_finite(region.end) ||
	   region.end <= region.start || !zoom_finite(output) {
		return view
	}
	amount := model.zoom_amount(region.amount)

	if region.instant {
		if output >= region.start && output <= region.end {
			view.scale = amount
		}
	} else {
		release := min(ZOOM_RELEASE_SECONDS, 0.5 * (region.end - region.start))
		release_start := region.end - release
		out_progress := 0.0
		if window := zoom_spring(release); release > 0 && window > 0 {
			out_progress = clamp(zoom_spring(output - release_start) / window, 0, 1)
		}
		in_progress := clamp(zoom_spring(output - region.start) - out_progress, 0, 1)
		view.scale = 1 + (amount - 1) * in_progress
		if output >= region.end {
			view.scale = 1
		}
	}
	view.scale = clamp(view.scale, 1, amount)

	if len(zoom.clusters) > 0 {
		sample := min(output, region.end)
		current := 0
		for cluster, index in zoom.clusters {
			if cluster.start <= sample {
				current = index
			} else {
				break
			}
		}
		centre := zoom.clusters[0].centre
		if region.instant {
			centre = zoom.clusters[current].centre
		} else {
			for index in 1 ..= current {
				delta := Zoom_Point {
					x = zoom.clusters[index].centre.x - zoom.clusters[index - 1].centre.x,
					y = zoom.clusters[index].centre.y - zoom.clusters[index - 1].centre.y,
				}
				progress := zoom_spring(sample - zoom.clusters[index].start)
				centre.x += delta.x * progress
				centre.y += delta.y * progress
			}
		}
		view.centre = clamp_point(centre.x, centre.y)
	}

	width := 1 / view.scale
	view.viewport = {
		x      = view.centre.x * (1 - width),
		y      = view.centre.y * (1 - width),
		width  = width,
		height = width,
	}
	return view
}

zoom_spring :: proc(elapsed: f64) -> f64 {
	if elapsed <= 0 {
		return 0
	}
	x := 2 * math.PI * ZOOM_SPRING_HZ * elapsed
	return clamp(1 - (1 + x) * math.exp(-x), 0, 1)
}

clamp_point :: proc(x, y: f64) -> Zoom_Point {
	return {x = clamp(x, 0, 1), y = clamp(y, 0, 1)}
}

// Folds a camera ref over a resolved zoom view: the zoom multiplies the
// existing scale and the camera centre becomes the viewport centre, so the
// sampled rect stays inside the source. An inactive camera is identity.
camera_view :: proc(view: Zoom_View, camera: effect.Ref, progress: f32) -> Zoom_View {
	if camera.id != .Camera {
		return view
	}
	params := effect.camera_normalize(effect.camera_from_params(camera.params))
	t := clamp(progress, 0, 1)
	zoom := params.zoom_start + (params.zoom_end - params.zoom_start) * t
	if zoom <= 1 {
		return view
	}
	result := view
	result.scale = max(view.scale * f64(zoom), 1)
	result.centre = clamp_point(f64(params.centre_x), f64(params.centre_y))
	width := 1 / result.scale
	result.viewport = {
		x      = result.centre.x * (1 - width),
		y      = result.centre.y * (1 - width),
		width  = width,
		height = width,
	}
	return result
}
