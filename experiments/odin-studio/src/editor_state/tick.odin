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
}

tick_plan :: proc(
	timeline: ^model.Timeline,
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
	if input.active_clip < 0 || input.active_clip >= len(timeline.clips) {
		plan.pause = .No_Clip
		return plan
	}
	if input.player_error {
		plan.pause = .Player_Error
		return plan
	}

	if !input.prepared.valid {
		if candidate, ok := prepare_candidate(timeline, input.playhead, input.active_clip); ok {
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

	clip_start := model.timeline_clip_start(timeline, input.active_clip)
	clip_end := clip_start + model.clip_duration(timeline.clips[input.active_clip])
	audio_active := input.audio_active || plan.start_audio
	plan.step = playhead_step({
		audio_active = audio_active,
		audio_position = input.audio_position,
		audio_eof = input.audio_eof,
		audio_buffered = input.audio_buffered,
		audio_starved = input.audio_starved,
		since_restart = transport_since_restart(&state, now),
		pending_start = state.pending_audio_start && !plan.start_audio,
		clip_start = clip_start,
		clip_end = clip_end,
		play_anchor = state.play_anchor_output,
		elapsed = elapsed,
		duration = model.timeline_duration(timeline),
	})
	if plan.step.action == .Advance {
		plan.cut = cut_action(
			timeline,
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
