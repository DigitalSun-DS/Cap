package editor_state

import "../model"

CUT_PREPARE_LEAD :: 2.5

Trim_Mode :: enum {
	None,
	Start,
	End,
}

Trim_Session :: struct {
	mode:    Trim_Mode,
	clip:    int,
	anchor:  f64,
	origin:  model.Timeline_Clip,
	changed: bool,
}

Trim_Update :: struct {
	source_time: f64,
	playhead:    f64,
	changed:     bool,
}

Trim_Outcome :: enum {
	None,
	Cancel,
	Commit,
}

trim_begin :: proc(index: int, begin: bool, anchor: f64, clip: model.Timeline_Clip) -> Trim_Session {
	if index < 0 {
		return {}
	}
	return {
		mode   = begin ? .Start : .End,
		clip   = index,
		anchor = anchor,
		origin = clip,
	}
}

trim_update :: proc(session: ^Trim_Session, timeline: ^model.Timeline, now: f64) -> Trim_Update {
	if session.mode == .None || session.clip < 0 || session.clip >= len(timeline.clips) {
		return {}
	}
	delta := trim_delta(session.anchor, now, model.clip_speed(session.origin))
	applied: bool
	if session.mode == .Start {
		applied = model.timeline_trim_start(timeline, session.clip, session.origin.source_in + delta)
	} else {
		applied = model.timeline_trim_end(timeline, session.clip, session.origin.source_out + delta)
	}
	if !applied && !session.changed {
		return {}
	}
	session.changed = true
	if session.mode == .Start {
		return {
			source_time = timeline.clips[session.clip].source_in,
			playhead    = model.timeline_clip_start(timeline, session.clip),
			changed     = true,
		}
	}
	return {
		source_time = timeline.clips[session.clip].source_out,
		playhead    = model.timeline_clip_end(timeline, session.clip),
		changed     = true,
	}
}

trim_end :: proc(session: ^Trim_Session) -> Trim_Outcome {
	if session.mode == .None {
		return .None
	}
	outcome := Trim_Outcome.Cancel
	if session.changed {
		outcome = .Commit
	}
	session^ = {}
	return outcome
}

run_end :: proc(timeline: ^model.Timeline, output: f64) -> f64 {
	index, _ := model.timeline_at(timeline, output)
	if index < 0 || index >= len(timeline.clips) {
		return output
	}
	clip := timeline.clips[index]
	speed := model.clip_speed(clip)
	end := model.timeline_clip_start(timeline, index) + model.clip_duration(clip)
	for next_index := index + 1; next_index < len(timeline.clips); next_index += 1 {
		previous := timeline.clips[next_index - 1]
		next := timeline.clips[next_index]
		if next.source != previous.source ||
		   abs(model.clip_speed(next) - speed) > 0.0001 ||
		   abs(next.source_in - previous.source_out) > 0.0005 {
			break
		}
		end += model.clip_duration(next)
	}
	return end
}

Prepare_Candidate :: struct {
	clip:  int,
	start: f64,
	end:   f64,
}

prepare_candidate :: proc(
	timeline: ^model.Timeline,
	output: f64,
	active_clip: int,
	lead := CUT_PREPARE_LEAD,
) -> (candidate: Prepare_Candidate, ok: bool) {
	if len(timeline.clips) == 0 {
		return {}, false
	}
	run := run_end(timeline, output)
	if run <= output + 0.001 || run - output > lead {
		return {}, false
	}
	if run >= model.timeline_duration(timeline) - 0.01 {
		return {}, false
	}
	next, _ := model.timeline_at(timeline, run + 0.0005)
	if next <= active_clip || next >= len(timeline.clips) {
		return {}, false
	}
	start := model.timeline_clip_start(timeline, next)
	if abs(start - run) > 0.01 {
		return {}, false
	}
	clip := timeline.clips[next]
	if clip.source < 0 || clip.source >= len(timeline.sources) {
		return {}, false
	}
	end := run_end(timeline, start)
	if end <= start + 0.001 {
		return {}, false
	}
	return {clip = next, start = start, end = end}, true
}

Prepared_Run :: struct {
	valid:     bool,
	has_audio: bool,
	clip:      int,
	start:     f64,
	end:       f64,
}

Cut_Action :: enum {
	Finish,
	Continue_Run,
	Use_Prepared,
	Restart,
}

cut_action :: proc(
	timeline: ^model.Timeline,
	active_clip: int,
	audio_run_end: f64,
	prepared: Prepared_Run,
	audio_active, staged_ready, pending_ready: bool,
) -> Cut_Action {
	next := active_clip + 1
	if active_clip < 0 || next >= len(timeline.clips) {
		return .Finish
	}
	next_clip := timeline.clips[next]
	next_start := model.timeline_clip_start(timeline, next)
	clip := timeline.clips[active_clip]
	if audio_active &&
	   audio_run_end > next_start + 0.01 &&
	   next_clip.source == clip.source &&
	   abs(next_clip.source_in - clip.source_out) < 0.0005 &&
	   abs(model.clip_speed(next_clip) - model.clip_speed(clip)) < 0.0001 {
		return .Continue_Run
	}
	if prepared.valid &&
	   prepared.clip == next &&
	   abs(prepared.start - next_start) < 0.01 &&
	   next_clip.source >= 0 && next_clip.source < len(timeline.sources) {
		if staged_ready && (!prepared.has_audio || pending_ready) {
			return .Use_Prepared
		}
	}
	return .Restart
}
