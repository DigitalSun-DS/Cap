package scene

import "../model"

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
