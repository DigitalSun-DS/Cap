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

trim_update :: proc(
	session: ^Trim_Session,
	track: ^model.Timeline_Track,
	sources: []model.Timeline_Source,
	now: f64,
) -> Trim_Update {
	if session.mode == .None || track == nil || session.clip < 0 || session.clip >= len(track.clips) {
		return {}
	}
	delta := trim_delta(session.anchor, now, model.clip_speed(session.origin))
	applied: bool
	if session.mode == .Start {
		applied = model.track_trim_start(track, sources, session.clip, session.origin.source_in + delta)
	} else {
		applied = model.track_trim_end(track, sources, session.clip, session.origin.source_out + delta)
	}
	if !applied && !session.changed {
		return {}
	}
	session.changed = true
	if session.mode == .Start {
		return {
			source_time = track.clips[session.clip].source_in,
			playhead    = model.track_clip_start(track, session.clip),
			changed     = true,
		}
	}
	return {
		source_time = track.clips[session.clip].source_out,
		playhead    = model.track_clip_end(track, session.clip),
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

run_span :: proc(track: ^model.Timeline_Track, output: f64) -> (end: f64, last: int) {
	index, _ := model.track_at(track, output)
	if index < 0 || index >= len(track.clips) {
		return output, -1
	}
	end = model.track_clip_end(track, index)
	last = index
	for next_index := index + 1; next_index < len(track.clips); next_index += 1 {
		if !run_continues(track.clips[next_index - 1], track.clips[next_index]) {
			break
		}
		end += model.clip_duration(track.clips[next_index])
		last = next_index
	}
	return
}

run_end :: proc(track: ^model.Timeline_Track, output: f64) -> f64 {
	end, _ := run_span(track, output)
	return end
}

Prepare_Candidate :: struct {
	clip:  int,
	start: f64,
	end:   f64,
}

prepare_candidate :: proc(
	track: ^model.Timeline_Track,
	sources: []model.Timeline_Source,
	output: f64,
	active_clip: int,
	lead := CUT_PREPARE_LEAD,
) -> (candidate: Prepare_Candidate, ok: bool) {
	run, last := run_span(track, output)
	if run <= output || run - output > lead {
		return {}, false
	}
	next := next_clip(track, sources, last)
	if !next.ok || next.index <= active_clip || !boundary_at(next.start, run) {
		return {}, false
	}
	return {clip = next.index, start = next.start, end = run_end(track, next.start)}, true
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
	track: ^model.Timeline_Track,
	sources: []model.Timeline_Source,
	active_clip: int,
	audio_run_end: f64,
	prepared: Prepared_Run,
	audio_active, staged_ready, pending_ready: bool,
) -> Cut_Action {
	next := next_clip(track, sources, active_clip)
	if next.index < 0 {
		return .Finish
	}
	if !next.ok {
		return .Restart
	}
	clip := track.clips[active_clip]
	following := track.clips[next.index]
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
