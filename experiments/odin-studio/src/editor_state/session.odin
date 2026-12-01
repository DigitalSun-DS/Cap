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

run_continues :: proc(previous, next: model.Timeline_Clip) -> bool {
	return next.source == previous.source &&
		abs(model.clip_speed(next) - model.clip_speed(previous)) < 0.0001 &&
		abs(next.source_in - previous.source_out) < 0.0005
}

run_span :: proc(timeline: ^model.Timeline, output: f64) -> (end: f64, last: int) {
	index, _ := model.timeline_at(timeline, output)
	if index < 0 || index >= len(timeline.clips) {
		return output, -1
	}
	end = model.timeline_clip_end(timeline, index)
	last = index
	for next_index := index + 1; next_index < len(timeline.clips); next_index += 1 {
		if !run_continues(timeline.clips[next_index - 1], timeline.clips[next_index]) {
			break
		}
		end += model.clip_duration(timeline.clips[next_index])
		last = next_index
	}
	return
}

run_end :: proc(timeline: ^model.Timeline, output: f64) -> f64 {
	end, _ := run_span(timeline, output)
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
	run, last := run_span(timeline, output)
	if run <= output || run - output > lead {
		return {}, false
	}
	next := next_clip(timeline, last)
	if !next.ok || next.index <= active_clip || !boundary_at(next.start, run) {
		return {}, false
	}
	return {clip = next.index, start = next.start, end = run_end(timeline, next.start)}, true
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
	next := next_clip(timeline, active_clip)
	if next.index < 0 {
		return .Finish
	}
	if !next.ok {
		return .Restart
	}
	clip := timeline.clips[active_clip]
	following := timeline.clips[next.index]
	if audio_active &&
	   audio_run_end > next.start + CUT_BOUNDARY_TOLERANCE &&
	   run_continues(clip, following) {
		return .Continue_Run
	}
	if prepared.valid &&
	   prepared.clip == next.index &&
	   boundary_at(next.start, prepared.start) {
		if staged_ready && (!prepared.has_audio || pending_ready) {
			return .Use_Prepared
		}
	}
	return .Restart
}
