package scene

import "../audio_graph"
import "../model"

SUITE_PATH :: "src/scene"

MAX_LAYERS :: 8
MAX_AUDIO_TRACKS :: 3

Layer :: struct {
	clip:        int,
	source:      int,
	source_time: f64,
	speed:       f64,
	opacity:     f32,
	z:           int,
}

Frame :: struct {
	layers: [MAX_LAYERS]Layer,
	count:  int,
}

Segment :: struct {
	clip:         int,
	source:       int,
	source_in:    f64,
	source_out:   f64,
	speed:        f64,
	output_start: f64,
	output_end:   f64,
	has_audio:    bool,
}

segments :: proc(timeline: ^model.Timeline) -> (result: []Segment, ok: bool) {
	if timeline == nil || len(timeline.clips) == 0 {
		return nil, false
	}
	projected := make([]Segment, len(timeline.clips), context.allocator)
	for clip, index in timeline.clips {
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
			source       = clip.source,
			source_in    = clip.source_in,
			source_out   = clip.source_out,
			speed        = model.clip_speed(clip),
			output_start = model.timeline_clip_start(timeline, index),
			output_end   = model.timeline_clip_end(timeline, index),
			has_audio    = timeline.sources[clip.source].has_audio,
		}
	}
	return projected, true
}

frame_at :: proc(timeline: ^model.Timeline, output: f64) -> (frame: Frame, ok: bool) {
	index, source_time := model.timeline_at(timeline, output)
	if index < 0 {
		return {}, false
	}
	clip := timeline.clips[index]
	if clip.source < 0 || clip.source >= len(timeline.sources) {
		return {}, false
	}
	frame.layers[0] = {
		clip        = index,
		source      = clip.source,
		source_time = source_time,
		speed       = model.clip_speed(clip),
		opacity     = 1,
		z           = 0,
	}
	frame.count = 1
	return frame, true
}

Audio_Frame :: struct {
	tracks: [MAX_AUDIO_TRACKS]audio_graph.Track,
	count:  int,
}

audio_at :: proc(timeline: ^model.Timeline, output, run_end: f64) -> (frame: Audio_Frame) {
	clip_index, source_time := model.timeline_at(timeline, output)
	if clip_index < 0 {
		return
	}
	clip := timeline.clips[clip_index]
	if clip.source < 0 || clip.source >= len(timeline.sources) {
		return
	}
	source := timeline.sources[clip.source]
	speed := model.clip_speed(clip)
	source_end := clip.source_in +
		max(run_end - model.timeline_clip_start(timeline, clip_index), 0) * speed
	source_end = min(source_end, source.duration)

	if source.has_audio {
		frame.tracks[frame.count] = {
			path  = source.path,
			start = source_time,
			span  = max(source_end - source_time, 0),
			gain  = 1,
		}
		frame.count += 1
	}
	frame.count = audio_add_track(
		&frame.tracks,
		frame.count,
		source.mic,
		source.path,
		source_time,
		source_end,
		speed,
	)
	frame.count = audio_add_track(
		&frame.tracks,
		frame.count,
		source.system,
		source.path,
		source_time,
		source_end,
		speed,
	)
	return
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
