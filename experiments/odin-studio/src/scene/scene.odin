package scene

import "../model"

SUITE_PATH :: "src/scene"

MAX_LAYERS :: 8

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
