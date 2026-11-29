package editor_state

import "../model"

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
	timeline: ^model.Timeline,
	active_clip: int,
	prepared: Prepared_Run,
) -> Prepared_Outcome {
	next := active_clip + 1
	if active_clip < 0 || next >= len(timeline.clips) {
		outcome := Prepared_Outcome {
			kind  = .Restarted,
			start = model.timeline_duration(timeline),
		}
		if handoff.restart != nil {
			handoff.restart(handoff.data, outcome.start)
		}
		return outcome
	}
	next_start := model.timeline_clip_start(timeline, next)
	if !prepared.valid {
		outcome := Prepared_Outcome {
			kind  = .Restarted,
			start = next_start,
		}
		if handoff.restart != nil {
			handoff.restart(handoff.data, outcome.start)
		}
		return outcome
	}
	if prepared.clip != next {
		outcome := Prepared_Outcome {
			kind  = .Restarted,
			start = next_start,
		}
		if handoff.restart != nil {
			handoff.restart(handoff.data, outcome.start)
		}
		return outcome
	}
	next_clip := timeline.clips[next]
	if next_clip.source < 0 || next_clip.source >= len(timeline.sources) {
		outcome := Prepared_Outcome {
			kind  = .Restarted,
			start = next_start,
		}
		if handoff.restart != nil {
			handoff.restart(handoff.data, outcome.start)
		}
		return outcome
	}
	source := &timeline.sources[next_clip.source]
	outcome := Prepared_Outcome {
		clip  = next,
		start = next_start,
		end   = prepared.end,
	}

	audio_ok := true
	if prepared.has_audio {
		if handoff.activate_audio != nil {
			audio_ok = handoff.activate_audio(handoff.data, next_start)
		} else {
			audio_ok = false
		}
	} else {
		if handoff.stop_audio != nil {
			handoff.stop_audio(handoff.data)
		}
		if handoff.anchor_audio != nil {
			handoff.anchor_audio(handoff.data, next_start)
		}
	}

	switched := false
	if audio_ok && handoff.switch_reader != nil {
		switched = handoff.switch_reader(
			handoff.data,
			source.path,
			next_clip.source_in,
			model.clip_speed(next_clip),
			source.width,
			source.height,
		)
	}
	if switched {
		outcome.kind = .Activated
		return outcome
	}
	outcome.kind = .Restarted
	if handoff.restart != nil {
		handoff.restart(handoff.data, next_start)
	}
	return outcome
}
