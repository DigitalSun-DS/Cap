package editor_state

import "../model"

CUT_BOUNDARY_TOLERANCE :: 0.01

Next_Clip :: struct {
	index: int,
	start: f64,
	ok:    bool,
}

next_clip :: proc(
	track: ^model.Timeline_Track,
	sources: []model.Timeline_Source,
	active: int,
) -> Next_Clip {
	index := active + 1
	if track == nil || active < 0 || index >= len(track.clips) {
		return {index = -1}
	}
	clip := track.clips[index]
	if clip.source < 0 || clip.source >= len(sources) {
		return {index = -1}
	}
	start := model.track_clip_start(track, index)
	if model.clip_duration(clip) <= CUT_BOUNDARY_TOLERANCE {
		return {index = index, start = start}
	}
	return {index = index, start = start, ok = true}
}

boundary_at :: proc(start, boundary: f64) -> bool {
	return abs(start - boundary) <= CUT_BOUNDARY_TOLERANCE
}

Prepared_Kind :: enum {
	Activated,
	Restarted,
}

Prepared_Outcome :: struct {
	kind:  Prepared_Kind,
	clip:  int,
	start: f64,
	end:   f64,
}

Handoff :: struct {
	data:           rawptr,
	activate_audio: proc(data: rawptr, output: f64) -> bool,
	stop_audio:     proc(data: rawptr),
	anchor_audio:   proc(data: rawptr, output: f64),
	switch_reader:  proc(data: rawptr, path: string, source_in: f64, speed: f64, width, height: int) -> bool,
	restart:        proc(data: rawptr, output: f64),
}

activate_prepared :: proc(
	handoff: Handoff,
	track: ^model.Timeline_Track,
	sources: []model.Timeline_Source,
	active_clip: int,
	prepared: Prepared_Run,
) -> Prepared_Outcome {
	candidate := next_clip(track, sources, active_clip)
	start := candidate.start
	if candidate.index < 0 {
		start = model.track_duration(track)
	}
	outcome := Prepared_Outcome {
		kind  = .Restarted,
		start = start,
	}
	usable := candidate.ok &&
		prepared.valid &&
		prepared.clip == candidate.index &&
		boundary_at(candidate.start, prepared.start)
	activated := false
	if usable {
		next := track.clips[candidate.index]
		source := &sources[next.source]
		audio_ok := true
		if prepared.has_audio {
			if handoff.activate_audio != nil {
				audio_ok = handoff.activate_audio(handoff.data, candidate.start)
			} else {
				audio_ok = false
			}
		} else {
			if handoff.stop_audio != nil {
				handoff.stop_audio(handoff.data)
			}
			if handoff.anchor_audio != nil {
				handoff.anchor_audio(handoff.data, candidate.start)
			}
		}

		switched := false
		if audio_ok && handoff.switch_reader != nil {
			switched = handoff.switch_reader(
				handoff.data,
				source.path,
				next.source_in,
				model.clip_speed(next),
				source.width,
				source.height,
			)
		}
		if switched {
			outcome = {
				kind  = .Activated,
				clip  = candidate.index,
				start = candidate.start,
				end   = prepared.end,
			}
			activated = true
		}
	}
	if !activated && handoff.restart != nil {
		handoff.restart(handoff.data, start)
	}
	return outcome
}

