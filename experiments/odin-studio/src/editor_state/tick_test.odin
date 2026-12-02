package editor_state

import "core:testing"

import "../model"

tick_timeline :: proc(different_sources: bool) -> model.Timeline {
	timeline: model.Timeline
	_ = model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, true)
	track := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	if different_sources {
		_ = model.timeline_add_source(&timeline, "b.mp4", 10, 1920, 1080, 30, true)
		_ = model.track_add_clip(track, 0, 0, 4, 1)
		_ = model.track_add_clip(track, 1, 0, 4, 1)
	} else {
		_ = model.track_add_clip(track, 0, 0, 4, 1)
		_ = model.track_add_clip(track, 0, 4, 8, 1)
	}
	return timeline
}

tick_playing :: proc(anchor: f64, now: f64, pending: bool) -> Transport {
	transport: Transport
	transport_start(&transport, anchor, transport_time(now), pending)
	return transport
}

@(test)
test_tick_plan_is_inert_while_paused :: proc(t: ^testing.T) {
	timeline := tick_timeline(false)
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	transport: Transport

	plan := tick_plan(
		track,
		timeline.sources[:],
		transport,
		{has_video = true, active_clip = 0, playhead = 1},
		transport_time(1),
	)
	testing.expect(t, plan.pause == .None, "a paused transport reports no pause")
	testing.expect(t, !plan.has_prepare, "a paused transport does not prepare")
	testing.expect(t, !plan.start_audio, "a paused transport does not start audio")
	testing.expect(t, plan.step.action == .Hold, "a paused transport holds")
	testing.expect(t, !plan.has_clip, "a paused transport resolves no clip")
}

@(test)
test_tick_plan_pauses_without_video_or_clip :: proc(t: ^testing.T) {
	timeline := tick_timeline(false)
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	transport := tick_playing(0, 0, false)

	plan := tick_plan(track, timeline.sources[:], transport, {has_video = false, active_clip = 0}, transport_time(0.1))
	testing.expect(t, plan.pause == .No_Video, "a missing video pauses")
	testing.expect(t, !plan.has_clip, "a missing video resolves no clip")

	plan = tick_plan(track, timeline.sources[:], transport, {has_video = true, active_clip = -1}, transport_time(0.1))
	testing.expect(t, plan.pause == .No_Clip, "a missing clip pauses")
	testing.expect(t, !plan.has_clip, "a missing clip is not resolved")

	plan = tick_plan(
		track,
		timeline.sources[:],
		transport,
		{has_video = true, active_clip = 0, player_error = true},
		transport_time(0.1),
	)
	testing.expect(t, plan.pause == .Player_Error, "a player error pauses")
	testing.expect(t, !plan.has_clip, "a player error resolves no clip")
}

@(test)
test_tick_plan_prepares_a_source_cut_within_the_lead :: proc(t: ^testing.T) {
	timeline := tick_timeline(true)
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	transport := tick_playing(1.7, 1.7, false)

	plan := tick_plan(
		track,
		timeline.sources[:],
		transport,
		{has_video = true, active_clip = 0, playhead = 1.7},
		transport_time(1.7),
	)
	testing.expect(t, plan.has_prepare, "a cut inside the lead prepares")
	testing.expect(t, plan.prepare.clip == 1, "the next clip is prepared")
	testing.expect(t, plan.prepare.start == 4, "the prepared run starts at the cut")
	testing.expect(t, plan.prepare.end == 8, "the prepared run spans the next clip")
}

@(test)
test_tick_plan_does_not_prepare_outside_the_lead_or_when_prepared :: proc(t: ^testing.T) {
	timeline := tick_timeline(true)
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	transport := tick_playing(1.4, 1.4, false)

	plan := tick_plan(
		track,
		timeline.sources[:],
		transport,
		{has_video = true, active_clip = 0, playhead = 1.4},
		transport_time(1.4),
	)
	testing.expect(t, !plan.has_prepare, "a cut outside the lead does not prepare")

	prepared := Prepared_Run{valid = true, clip = 1, start = 4, end = 8}
	plan = tick_plan(
		track,
		timeline.sources[:],
		transport,
		{has_video = true, active_clip = 0, playhead = 1.7, prepared = prepared},
		transport_time(1.7),
	)
	testing.expect(t, !plan.has_prepare, "an armed run is not prepared again")
}

@(test)
test_tick_plan_waits_for_a_pending_audio_start :: proc(t: ^testing.T) {
	timeline := tick_timeline(false)
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	transport := tick_playing(0, 10, true)
	input := Tick_Input {
		has_video            = true,
		active_clip          = 0,
		player_has_frame     = true,
		player_presented_time = 0,
		player_target        = 0,
		audio_buffered       = 1,
	}

	plan := tick_plan(track, timeline.sources[:], transport, input, transport_time(10.01))
	testing.expect(t, !plan.start_audio, "a pending start waits for the minimum elapsed time")
	testing.expect(t, plan.step.action == .Hold, "the playhead holds while audio is pending")

	plan = tick_plan(track, timeline.sources[:], transport, input, transport_time(10.1))
	testing.expect(t, plan.start_audio, "a presented frame past the minimum starts audio")
	testing.expect(t, plan.step.action == .Follow_Wall, "the released step follows the wall anchor")
	testing.expect(t, abs(plan.step.playhead - 0.1) < 1e-9, "the wall playhead advances")
}

@(test)
test_tick_plan_starts_audio_at_the_max_wait :: proc(t: ^testing.T) {
	timeline := tick_timeline(false)
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	transport := tick_playing(0, 20, true)

	plan := tick_plan(
		track,
		timeline.sources[:],
		transport,
		{has_video = true, active_clip = 0},
		transport_time(20.6),
	)
	testing.expect(t, plan.start_audio, "the max wait starts audio without a frame")
	testing.expect(t, plan.step.action == .Follow_Wall, "the released step follows the wall anchor")
}

@(test)
test_tick_plan_advances_a_contiguous_run :: proc(t: ^testing.T) {
	timeline := tick_timeline(false)
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	transport := tick_playing(3.9, 0, false)

	plan := tick_plan(
		track,
		timeline.sources[:],
		transport,
		{
			has_video = true,
			active_clip = 0,
			audio_active = true,
			audio_position = 3.96,
			audio_run_end = 8,
		},
		transport_time(0.1),
	)
	testing.expect(t, plan.step.action == .Advance, "the audio end advances the clip")
	testing.expect(t, plan.cut == .Continue_Run, "a contiguous run continues without a cut")
}

@(test)
test_tick_plan_uses_a_prepared_cut :: proc(t: ^testing.T) {
	timeline := tick_timeline(true)
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	transport := tick_playing(3.9, 0, false)
	prepared := Prepared_Run{valid = true, has_audio = true, clip = 1, start = 4, end = 8}

	plan := tick_plan(
		track,
		timeline.sources[:],
		transport,
		{
			has_video = true,
			active_clip = 0,
			audio_active = true,
			audio_position = 3.96,
			audio_run_end = 4,
			prepared = prepared,
			staged_ready = true,
			pending_ready = true,
		},
		transport_time(0.1),
	)
	testing.expect(t, plan.step.action == .Advance, "the audio end advances the clip")
	testing.expect(t, plan.cut == .Use_Prepared, "a staged reader and audio session are used")

	plan = tick_plan(
		track,
		timeline.sources[:],
		transport,
		{
			has_video = true,
			active_clip = 0,
			audio_active = true,
			audio_position = 3.96,
			audio_run_end = 4,
			prepared = prepared,
			staged_ready = true,
			pending_ready = false,
		},
		transport_time(0.1),
	)
	testing.expect(t, plan.cut == .Restart, "an unready audio session restarts the cut")
}

@(test)
test_tick_plan_restarts_without_a_prepared_run :: proc(t: ^testing.T) {
	timeline := tick_timeline(true)
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	transport := tick_playing(3.9, 0, false)

	plan := tick_plan(
		track,
		timeline.sources[:],
		transport,
		{
			has_video = true,
			active_clip = 0,
			audio_active = true,
			audio_position = 3.96,
		},
		transport_time(0.1),
	)
	testing.expect(t, plan.step.action == .Advance, "the audio end advances the clip")
	testing.expect(t, plan.cut == .Restart, "an unarmed source cut restarts playback")
}

@(test)
test_tick_plan_finishes_at_the_last_clip :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, true)
	track := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(track, 0, 0, 4, 1)
	transport := tick_playing(3.9, 0, false)

	plan := tick_plan(
		track,
		timeline.sources[:],
		transport,
		{
			has_video = true,
			active_clip = 0,
			audio_active = true,
			audio_position = 3.96,
		},
		transport_time(0.1),
	)
	testing.expect(t, plan.step.action == .Advance, "the audio end advances the clip")
	testing.expect(t, plan.cut == .Finish, "the last clip finishes playback")
}

@(test)
test_tick_plan_passes_the_audio_restart_flag :: proc(t: ^testing.T) {
	timeline := tick_timeline(false)
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	transport := tick_playing(1, 0, false)
	transport_mark_restart(&transport, transport_time(0))

	plan := tick_plan(
		track,
		timeline.sources[:],
		transport,
		{
			has_video = true,
			active_clip = 0,
			audio_active = true,
			audio_position = 1,
			audio_starved = 0.2,
		},
		transport_time(1.1),
	)
	testing.expect(t, plan.step.action == .Follow_Audio, "audio remains the clock")
	testing.expect(t, plan.step.restart_audio, "a starved restart passes through")
}

@(test)
test_tick_plan_start_audio_advances_a_contiguous_run :: proc(t: ^testing.T) {
	timeline := tick_timeline(false)
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	transport := tick_playing(3.9, 0, true)

	plan := tick_plan(
		track,
		timeline.sources[:],
		transport,
		{
			has_video = true,
			active_clip = 0,
			player_has_frame = true,
			player_presented_time = 0,
			player_target = 0,
			audio_position = 3.96,
			audio_buffered = 1,
			audio_run_end = 8,
		},
		transport_time(0.1),
	)
	testing.expect(t, plan.start_audio, "the pending start is due")
	testing.expect(t, plan.step.action == .Advance, "the started audio drives the same tick")
	testing.expect(t, plan.cut == .Continue_Run, "the started audio keeps the run contiguous")
}

@(test)
test_tick_plan_prepares_then_uses_the_prepared_cut :: proc(t: ^testing.T) {
	timeline := tick_timeline(true)
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	transport := tick_playing(1.7, 1.7, false)

	first := tick_plan(
		track,
		timeline.sources[:],
		transport,
		{has_video = true, active_clip = 0, playhead = 1.7},
		transport_time(1.7),
	)
	testing.expect(t, first.has_prepare, "the first tick arms the next source")
	testing.expect(t, first.step.action != .Advance, "the first tick does not cut")

	prepared := Prepared_Run {
		valid     = true,
		has_audio = false,
		clip      = first.prepare.clip,
		start     = first.prepare.start,
		end       = first.prepare.end,
	}
	second := tick_plan(
		track,
		timeline.sources[:],
		transport,
		{
			has_video = true,
			active_clip = 0,
			playhead = 3.9,
			prepared = prepared,
			staged_ready = true,
		},
		transport_time(4),
	)
	testing.expect(t, second.step.action == .Advance, "the boundary advances")
	testing.expect(t, second.cut == .Use_Prepared, "the armed run is used at the boundary")
}

@(test)
test_tick_plan_never_prepares_at_the_cut_boundary :: proc(t: ^testing.T) {
	timeline := tick_timeline(true)
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	transport := tick_playing(3.9, 0, false)

	plan := tick_plan(
		track,
		timeline.sources[:],
		transport,
		{
			has_video = true,
			active_clip = 0,
			playhead = 4,
			audio_active = true,
			audio_position = 3.96,
		},
		transport_time(0.1),
	)
	testing.expect(t, !plan.has_prepare, "a cut at the boundary is not prepared in the same tick")
	testing.expect(t, plan.step.action == .Advance, "the boundary still advances")
}

@(test)
test_tick_plan_reports_the_active_clip_span :: proc(t: ^testing.T) {
	timeline := tick_timeline(false)
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	transport := tick_playing(5, 0, false)

	plan := tick_plan(
		track,
		timeline.sources[:],
		transport,
		{has_video = true, active_clip = 1, playhead = 5},
		transport_time(0.1),
	)
	testing.expect(t, plan.has_clip, "a playing tick resolves its clip")
	testing.expect(t, plan.clip_index == 1, "the plan names the active clip")
	testing.expect(t, abs(plan.clip_start - 4) < 1e-9, "the plan carries the clip start")
	testing.expect(t, abs(plan.clip_end - 8) < 1e-9, "the plan carries the clip end")

	transport = tick_playing(3.9, 0, false)
	plan = tick_plan(
		track,
		timeline.sources[:],
		transport,
		{
			has_video = true,
			active_clip = 0,
			audio_active = true,
			audio_position = 3.96,
			audio_run_end = 8,
		},
		transport_time(0.1),
	)
	testing.expect(t, plan.step.action == .Advance, "the audio end advances the clip")
	testing.expect(t, plan.cut == .Continue_Run, "a contiguous run keeps its cut")
	testing.expect(t, plan.clip_index == 0, "an advancing tick keeps the leaving clip")
	testing.expect(t, abs(plan.clip_start) < 1e-9, "the advancing clip starts at zero")
	testing.expect(t, abs(plan.clip_end - 4) < 1e-9, "the advancing clip ends at the boundary")
}
