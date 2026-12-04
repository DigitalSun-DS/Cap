package scene

import "../audio_graph"
import "../effect"
import "../model"

SUITE_PATH :: "src/scene"

MAX_LAYERS :: model.MAX_MEDIA_TRACKS
MAX_AUDIO_TRACKS :: model.MAX_AUDIO_TRACKS + 3

END_EPSILON :: 1e-6

Layer :: struct {
	clip:        int,
	track:       int,
	source:      int,
	source_time: f64,
	speed:       f64,
	opacity:     f32,
	z:           int,
	effect:      effect.Ref,
}

Frame :: struct {
	layers: [MAX_LAYERS]Layer,
	count:  int,
}

Segment :: struct {
	clip:         int,
	track:        int,
	source:       int,
	source_in:    f64,
	source_out:   f64,
	speed:        f64,
	output_start: f64,
	output_end:   f64,
}

segments :: proc(timeline: ^model.Timeline) -> ([]Segment, bool) {
	return track_segments(timeline, model.timeline_media_track(timeline))
}

track_segments :: proc(
	timeline: ^model.Timeline,
	track_index: int,
) -> (result: []Segment, ok: bool) {
	track := model.timeline_track(timeline, track_index)
	if track == nil || track.kind != .Media || len(track.clips) == 0 {
		return nil, false
	}
	projected := make([]Segment, len(track.clips), context.allocator)
	for clip, index in track.clips {
		if clip.source < 0 || clip.source >= len(timeline.sources) {
			delete(projected, context.allocator)
			return nil, false
		}
		if model.clip_duration(clip) <= 0 {
			delete(projected, context.allocator)
			return nil, false
		}
		projected[index] = {
			clip         = index,
			track        = track_index,
			source       = clip.source,
			source_in    = clip.source_in,
			source_out   = clip.source_out,
			speed        = model.clip_speed(clip),
			output_start = model.track_clip_start(track, index),
			output_end   = model.track_clip_end(track, index),
		}
	}
	return projected, true
}

frame_at :: proc(timeline: ^model.Timeline, output: f64) -> (frame: Frame, ok: bool) {
	if timeline == nil {
		return {}, false
	}
	duration := model.timeline_duration(timeline)
	sample := output
	if sample >= duration {
		// The program end maps to no clip, so back off just inside it to keep the
		// final frame resolvable for tracks that reach the end.
		sample = duration - END_EPSILON
	}
	sample = max(sample, 0)

	for track_index in 0 ..< len(timeline.tracks) {
		if frame.count >= MAX_LAYERS {
			break
		}
		track := model.timeline_track(timeline, track_index)
		if track.kind != .Media || track.hidden {
			continue
		}
		clip_index, source_time := model.track_at(track, sample)
		if clip_index < 0 {
			continue
		}
		clip := track.clips[clip_index]
		if clip.source < 0 || clip.source >= len(timeline.sources) {
			continue
		}
		frame.layers[frame.count] = {
			clip        = clip_index,
			track       = track_index,
			source      = clip.source,
			source_time = source_time,
			speed       = model.clip_speed(clip),
			opacity     = 1,
			z           = frame.count,
			effect      = clip.effect,
		}
		frame.count += 1
	}
	return frame, frame.count > 0
}

// The output time a source time on one layer belongs to: the inverse of
// `frame_at` for that clip. Preview lines the other visible tracks up with the
// frame the program decoder is presenting instead of with the wall clock.
layer_output_time :: proc(
	timeline: ^model.Timeline,
	layer: Layer,
	source_time: f64,
) -> (f64, bool) {
	if timeline == nil || layer.track < 0 || layer.track >= len(timeline.tracks) {
		return 0, false
	}
	track := model.timeline_track(timeline, layer.track)
	if track == nil || layer.clip < 0 || layer.clip >= len(track.clips) {
		return 0, false
	}
	clip := track.clips[layer.clip]
	start := model.track_clip_start(track, layer.clip)
	return start + max(source_time - clip.source_in, 0) / model.clip_speed(clip), true
}

top_layer :: proc(frame: Frame) -> (Layer, bool) {
	if frame.count <= 0 {
		return {}, false
	}
	return frame.layers[frame.count - 1], true
}

layer_for_track :: proc(frame: Frame, track_index: int) -> (Layer, bool) {
	for index in 0 ..< frame.count {
		layer := frame.layers[index]
		if layer.track == track_index {
			return layer, true
		}
	}
	return {}, false
}

Audio_Frame :: struct {
	tracks: [MAX_AUDIO_TRACKS]audio_graph.Track,
	count:  int,
}

audio_at :: proc(
	timeline: ^model.Timeline,
	program_track: int,
	output, run_end: f64,
) -> (frame: Audio_Frame) {
	if timeline == nil {
		return
	}
	frame.count = audio_add_layer(&frame.tracks, 0, timeline, program_track, output, run_end)
	for track_index in 0 ..< len(timeline.tracks) {
		frame.count = audio_add_output_track(
			&frame.tracks,
			frame.count,
			timeline,
			track_index,
			output,
			run_end,
		)
	}
	return
}

audio_source_end :: proc(
	track: ^model.Timeline_Track,
	clip_index: int,
	run_end, duration: f64,
) -> f64 {
	clip := track.clips[clip_index]
	start := model.track_clip_start(track, clip_index)
	end_output := min(run_end, model.track_clip_end(track, clip_index))
	offset := max(end_output - start, 0)
	source_end := clip.source_in + offset * model.clip_speed(clip)
	return min(source_end, min(duration, clip.source_out))
}

audio_add_layer :: proc(
	tracks: ^[MAX_AUDIO_TRACKS]audio_graph.Track,
	count: int,
	timeline: ^model.Timeline,
	program_track: int,
	output, run_end: f64,
) -> int {
	track := model.timeline_track(timeline, program_track)
	if track == nil || track.kind != .Media {
		return count
	}
	clip_index, source_time := model.track_at(track, output)
	if clip_index < 0 {
		return count
	}
	clip := track.clips[clip_index]
	if clip.source < 0 || clip.source >= len(timeline.sources) {
		return count
	}
	next := count
	source := timeline.sources[clip.source]
	speed := model.clip_speed(clip)
	source_end := audio_source_end(track, clip_index, run_end, source.duration)

	if source.audio_state == .Present && next < MAX_AUDIO_TRACKS {
		tracks[next] = {
			path  = source.path,
			start = source_time,
			span  = max(source_end - source_time, 0),
			gain  = 1,
		}
		next += 1
	}
	next = audio_add_track(
		tracks,
		next,
		source.mic,
		source.path,
		source_time,
		source_end,
		speed,
	)
	next = audio_add_track(
		tracks,
		next,
		source.system,
		source.path,
		source_time,
		source_end,
		speed,
	)
	return next
}

audio_add_output_track :: proc(
	tracks: ^[MAX_AUDIO_TRACKS]audio_graph.Track,
	count: int,
	timeline: ^model.Timeline,
	track_index: int,
	output, run_end: f64,
) -> int {
	track := model.timeline_track(timeline, track_index)
	if track == nil || track.kind != .Audio || track.muted || track.gain <= 0 ||
	   count >= MAX_AUDIO_TRACKS {
		return count
	}
	clip_index, source_time := model.track_at(track, output)
	if clip_index < 0 {
		return count
	}
	clip := track.clips[clip_index]
	if clip.source < 0 || clip.source >= len(timeline.sources) {
		return count
	}
	source := timeline.sources[clip.source]
	if source.audio_state != .Present {
		return count
	}
	source_end := audio_source_end(track, clip_index, run_end, source.duration)
	tracks[count] = {
		path  = source.path,
		start = source_time,
		span  = max(source_end - source_time, 0),
		gain  = track.gain,
	}
	return count + 1
}

audio_add_track :: proc(
	tracks: ^[MAX_AUDIO_TRACKS]audio_graph.Track,
	count: int,
	track: model.Timeline_Audio_Track,
	display_path: string,
	source_time, source_out, speed: f64,
) -> int {
	if track.path == "" || track.duration <= 0 || track.gain <= 0 ||
	   track.path == display_path || count >= MAX_AUDIO_TRACKS {
		return count
	}
	position := source_time + track.start
	delay := 0.0
	if position < 0 {
		delay = -position / speed
		position = 0
	}
	end := min(track.duration, source_out + track.start)
	if end <= position {
		return count
	}
	tracks[count] = {
		path  = track.path,
		start = position,
		span  = end - position,
		delay = delay,
		gain  = track.gain,
	}
	return count + 1
}
