package headless

import "core:os"

import "../harness"
import "../model"
import "../scene"

multi_track_sample :: 0.5

Multi_Track_Shape :: struct {
	sources:      int,
	tracks:       int,
	media_tracks: int,
	audio_tracks: int,
	clips:        int,
	duration:     f64,
}

multi_track_shape :: proc(timeline: ^model.Timeline) -> Multi_Track_Shape {
	shape := Multi_Track_Shape {
		sources  = len(timeline.sources),
		tracks   = len(timeline.tracks),
		duration = model.timeline_duration(timeline),
	}
	for &track in timeline.tracks {
		shape.clips += len(track.clips)
		switch track.kind {
		case .Media:
			shape.media_tracks += 1
		case .Audio:
			shape.audio_tracks += 1
		}
	}
	return shape
}

multi_track_zoom_scale :: proc(timeline: ^model.Timeline) -> f64 {
	frame, has_frame := scene.frame_at(timeline, multi_track_sample)
	layer, has_layer := scene.layer_for_track(frame, 0)
	if !has_frame || !has_layer || len(timeline.zoom_regions) == 0 {
		return 0
	}
	zoom := scene.zoom_timeline_build(timeline, layer, timeline.zoom_regions[0])
	defer scene.zoom_timeline_destroy(&zoom)
	return scene.zoom_at(zoom, multi_track_sample).scale
}

multi_track_zoom :: proc(timeline: ^model.Timeline, label: string) -> bool {
	ok := true
	source := timeline.sources[0]
	ok = harness.test_require(len(source.cursor.samples) >= 10, "%s: %d cursor samples, expected at least 10", label, len(source.cursor.samples)) && ok
	ok = harness.test_require(len(source.cursor.clicks) >= 1, "%s: %d cursor clicks, expected at least 1", label, len(source.cursor.clicks)) && ok
	ok = harness.test_require(len(timeline.zoom_regions) >= 1, "%s: no zoom regions", label) && ok
	if !ok {
		return false
	}
	scale := multi_track_zoom_scale(timeline)
	return harness.test_require(scale > 1.5, "%s: zoom scale %.2f did not pass identity", label, scale) && ok
}

multi_track_check :: proc(timeline: ^model.Timeline, label: string) -> bool {
	shape := multi_track_shape(timeline)
	ok := true
	ok = harness.test_require(shape.sources == 2, "%s: %d sources, expected 2", label, shape.sources) && ok
	ok = harness.test_require(shape.tracks == 4, "%s: %d tracks, expected 4", label, shape.tracks) && ok
	ok = harness.test_require(shape.media_tracks == 2, "%s: %d media tracks, expected 2", label, shape.media_tracks) && ok
	ok = harness.test_require(shape.audio_tracks == 2, "%s: %d audio tracks, expected 2", label, shape.audio_tracks) && ok
	ok = harness.test_require(shape.clips == 4, "%s: %d clips, expected 4", label, shape.clips) && ok
	ok = harness.test_require(abs(shape.duration - 2) < 1e-6, "%s: duration %.3f s, expected 2 s", label, shape.duration) && ok
	if !ok {
		return false
	}

	names := [4]string{"Video 1", "Video 2", "Music", "Voice"}
	kinds := [4]model.Track_Kind{.Media, .Media, .Audio, .Audio}
	gains := [4]f32{1, 1, 0.5, 0.75}
	for want, index in names {
		track := &timeline.tracks[index]
		ok = harness.test_require(track.name == want, "%s: track %d is %q, expected %q", label, index, track.name, want) && ok
		ok = harness.test_require(track.kind == kinds[index], "%s: track %d has the wrong kind", label, index) && ok
		ok = harness.test_require(abs(track.gain - gains[index]) < 1e-6, "%s: track %d gain %.3f, expected %.3f", label, index, track.gain, gains[index]) && ok
		ok = harness.test_require(len(track.clips) == 1, "%s: track %d has %d clips, expected 1", label, index, len(track.clips)) && ok
	}
	ok = multi_track_zoom(timeline, label) && ok
	return ok
}

multi_track_layers :: proc(timeline: ^model.Timeline, frame: scene.Frame) -> bool {
	ok := true
	for layer_index in 0 ..< frame.count {
		layer := frame.layers[layer_index]
		track := model.timeline_track(timeline, layer.track)
		clip_ok := track != nil && track.kind == .Media
		ok = harness.test_require(clip_ok, "layer %d is not on a media track", layer_index) && ok
		if !clip_ok {
			continue
		}
		clip_index, source_time := model.track_at(track, multi_track_sample)
		ok = harness.test_require(
			layer.clip == clip_index && clip_index >= 0 && clip_index < len(track.clips),
			"layer %d draws clip %d, expected %d",
			layer_index,
			layer.clip,
			clip_index,
		) && ok
		if clip_index < 0 || clip_index >= len(track.clips) {
			continue
		}
		clip := track.clips[clip_index]
		ok = harness.test_require(layer.source == clip.source, "layer %d draws source %d, expected %d", layer_index, layer.source, clip.source) && ok
		ok = harness.test_require(abs(layer.source_time - source_time) < 1e-6, "layer %d source time %.3f, expected %.3f", layer_index, layer.source_time, source_time) && ok
	}
	return ok
}

multi_track_segments :: proc(timeline: ^model.Timeline, track_index: int) -> bool {
	segments, ok := scene.track_segments(timeline, track_index)
	if !harness.test_require(ok, "track %d has no segments", track_index) {
		return false
	}
	defer delete(segments)

	track := model.timeline_track(timeline, track_index)
	passed := harness.test_require(len(segments) == 1, "track %d has %d segments, expected 1", track_index, len(segments))
	if len(segments) != 1 {
		return passed
	}
	segment := segments[0]
	passed = harness.test_require(segment.source == track.clips[0].source, "track %d segment source %d, expected %d", track_index, segment.source, track.clips[0].source) && passed
	passed = harness.test_require(abs(segment.output_start) < 1e-6, "track %d output start %.3f, expected 0", track_index, segment.output_start) && passed
	passed = harness.test_require(abs(segment.output_end - 2) < 1e-6, "track %d output end %.3f, expected 2", track_index, segment.output_end) && passed
	return passed
}

multi_track_audio :: proc(timeline: ^model.Timeline) -> bool {
	ok := true
	seen := 0
	for &track, track_index in timeline.tracks {
		if track.kind != .Audio {
			continue
		}
		seen += 1
		ok = harness.test_require(!track.muted, "audio track %d is muted", track_index) && ok
		ok = harness.test_require(len(track.clips) == 1, "audio track %d has %d clips, expected 1", track_index, len(track.clips)) && ok
		gain_ok := (seen == 1 && abs(track.gain - 0.5) < 1e-6) || (seen == 2 && abs(track.gain - 0.75) < 1e-6)
		ok = harness.test_require(gain_ok, "audio track %d gain %.3f is not the fixture gain", track_index, track.gain) && ok
		if len(track.clips) != 1 {
			continue
		}
		_, source_time := model.track_at(&track, multi_track_sample)
		ok = harness.test_require(abs(source_time - 0.5) < 1e-6, "audio track %d maps %.2f s to %.3f s", track_index, multi_track_sample, source_time) && ok
		ok = harness.test_require(track.clips[0].source == seen - 1, "audio track %d uses source %d, expected %d", track_index, track.clips[0].source, seen - 1) && ok
	}
	return harness.test_require(seen == 2, "%d audio tracks, expected 2", seen) && ok
}

run_multi_track :: proc(path: string) {
	harness.test_begin("multi-track", .Software)
	if path == "" {
		harness.test_abort("pass --open-project <.capodin.json>")
		return
	}
	timeline, name, loaded, load_err := model.project_load(path)
	defer model.timeline_clear(&timeline)
	defer delete(name)
	if !harness.test_require(loaded, "project: %s", load_err) {
		harness.test_end()
		return
	}

	shape := multi_track_shape(&timeline)
	harness.test_metric("sources", f64(shape.sources))
	harness.test_metric("tracks", f64(shape.tracks))
	harness.test_metric("media_tracks", f64(shape.media_tracks))
	harness.test_metric("audio_tracks", f64(shape.audio_tracks))
	harness.test_metric("clips", f64(shape.clips))
	harness.test_metric("duration_s", shape.duration)
	harness.test_metric("cursor_samples", f64(len(timeline.sources[0].cursor.samples)))
	harness.test_metric("cursor_clicks", f64(len(timeline.sources[0].cursor.clicks)))
	harness.test_metric("zoom_regions", f64(len(timeline.zoom_regions)))
	harness.test_metric("zoom_scale", multi_track_zoom_scale(&timeline))

	if !multi_track_check(&timeline, "load") {
		harness.test_end()
		return
	}

	frame, frame_ok := scene.frame_at(&timeline, multi_track_sample)
	harness.test_metric("layers", f64(frame.count))
	if !harness.test_require(frame_ok && frame.count == 2, "scene: %d layers at %.2f s, expected 2", frame.count, multi_track_sample) {
		harness.test_end()
		return
	}
	_ = harness.test_require(frame.layers[0].track == 0 && frame.layers[1].track == 1, "the layers are not bottom-to-top in track order")
	_ = harness.test_require(multi_track_layers(&timeline, frame), "the layers do not match the model")
	for track_index in 0 ..< 2 {
		layer, found := scene.layer_for_track(frame, track_index)
		_ = harness.test_require(found && layer.track == track_index, "layer_for_track misses track %d", track_index)
		_ = harness.test_require(multi_track_segments(&timeline, track_index), "track %d segments do not match the model", track_index)
	}
	_ = harness.test_require(multi_track_audio(&timeline), "the audio tracks do not match the fixture")

	project_path := harness.test_path("multi-track.capodin.json")
	defer delete(project_path)
	defer os.remove(project_path)
	saved, save_err := model.project_save(project_path, &timeline, "multi-track")
	if !harness.test_require(saved, "save: %s", save_err) {
		harness.test_end()
		return
	}
	reloaded, reloaded_name, reloaded_ok, reloaded_err := model.project_load(project_path)
	defer model.timeline_clear(&reloaded)
	defer delete(reloaded_name)
	if !harness.test_require(reloaded_ok, "reload: %s", reloaded_err) {
		harness.test_end()
		return
	}
	harness.test_metric("audio_tracks_roundtrip", f64(multi_track_shape(&reloaded).audio_tracks))
	_ = harness.test_require(multi_track_check(&reloaded, "reload"), "the saved project does not round-trip")

	harness.test_end()
}
