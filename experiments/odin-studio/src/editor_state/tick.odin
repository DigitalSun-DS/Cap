package editor_state

import "core:time"

import "../model"

Pause_Reason :: enum u8 {
	None,
	No_Video,
	No_Clip,
	Player_Error,
}

Tick_Input :: struct {
	has_video:             bool,
	active_clip:           int,
	playhead:              f64,
	audio_run_end:         f64,
	prepared:              Prepared_Run,
	staged_ready:          bool,
	pending_ready:         bool,
	player_error:          bool,
	player_has_frame:      bool,
	player_presented_time: f64,
	player_target:         f64,
	audio_active:          bool,
	audio_position:        f64,
	audio_buffered:        f64,
	audio_starved:         f64,
	audio_eof:             bool,
}

Tick_Plan :: struct {
	pause:       Pause_Reason,
	prepare:     Prepare_Candidate,
	has_prepare: bool,
	start_audio: bool,
	step:        Playhead_Step,
	cut:         Cut_Action,
	has_clip:    bool,
	clip_index:  int,
	clip_start:  f64,
	clip_end:    f64,
}

tick_plan :: proc(
	track: ^model.Timeline_Track,
	sources: []model.Timeline_Source,
	transport: Transport,
	input: Tick_Input,
	now: time.Time,
) -> Tick_Plan {
	plan: Tick_Plan
	if !transport.playing {
		return plan
	}
	if !input.has_video {
		plan.pause = .No_Video
		return plan
	}
	if track == nil || input.active_clip < 0 || input.active_clip >= len(track.clips) {
		plan.pause = .No_Clip
		return plan
	}
	if input.player_error {
		plan.pause = .Player_Error
		return plan
	}

	plan.has_clip = true
	plan.clip_index = input.active_clip
	plan.clip_start = model.track_clip_start(track, input.active_clip)
	plan.clip_end = plan.clip_start + model.clip_duration(track.clips[input.active_clip])

	if !input.prepared.valid {
		if candidate, ok := prepare_candidate(track, sources, input.playhead, input.active_clip); ok {
			plan.prepare = candidate
			plan.has_prepare = true
		}
	}

	state := transport
	elapsed := transport_elapsed(&state, now)
	plan.start_audio = pending_audio_due(&state, {
		presented_valid = input.player_has_frame,
		presented_pts = input.player_presented_time,
		target = input.player_target,
		buffered = input.audio_buffered,
		elapsed = elapsed,
		eof = input.audio_eof,
	})

	audio_active := input.audio_active || plan.start_audio
	plan.step = playhead_step({
		audio_active = audio_active,
		audio_position = input.audio_position,
		audio_eof = input.audio_eof,
		audio_buffered = input.audio_buffered,
		audio_starved = input.audio_starved,
		since_restart = transport_since_restart(&state, now),
		pending_start = state.pending_audio_start && !plan.start_audio,
		clip_start = plan.clip_start,
		clip_end = plan.clip_end,
		play_anchor = state.play_anchor_output,
		elapsed = elapsed,
		duration = model.track_duration(track),
	})
	if plan.step.action == .Advance {
		plan.cut = cut_action(
			track,
			sources,
			input.active_clip,
			input.audio_run_end,
			input.prepared,
			audio_active,
			input.staged_ready,
			input.pending_ready,
		)
	}
	return plan
}
