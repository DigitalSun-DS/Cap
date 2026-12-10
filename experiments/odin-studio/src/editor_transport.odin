package main

import "core:time"

import "base:runtime"

import "bui"
import "editor_core"
import "editor_state"
import "model"
import "preview_policy"
import "project_io"
import "scene"

editor_update_play_button :: proc() {
	if editor.play_button == nil {
		return
	}
	icon: Icon = editor.transport.playing ? .Pause : .Play
	icon_set(editor.play_button, icon)
	bui.set_str(editor.play_button, "description", editor.transport.playing ? "Pause" : "Play")
}

editor_sync_playhead :: proc() {
	if editor.transport.pending_audio_start {
		return
	}
	lower := 0.0
	if editor.transport.playing && editor.active_clip >= 0 {
		if track := editor_program_track_ptr(); track != nil && editor.active_clip < len(track.clips) {
			lower = model.track_clip_start(track, editor.active_clip)
		}
	}
	position, ok := editor_state.playhead_sample(
		editor.transport.playing,
		preview_audio_active(),
		preview_audio_position(),
		lower,
		editor.transport.play_anchor_output,
		editor_state.transport_elapsed(&editor.transport, time.now()),
		editor_duration(),
	)
	if ok {
		editor.playhead = position
	}
}

// The track the transport, preview, scrub and audio mapping follow. Selection
// is an editing concern and never changes it.
editor_program_track :: proc() -> (track: int, ok: bool) {
	return scene.program_track(&editor.timeline)
}

editor_program_track_ptr :: proc() -> ^model.Timeline_Track {
	if track, ok := editor_program_track(); ok {
		return model.timeline_track(&editor.timeline, track)
	}
	return nil
}

editor_program_layer :: proc(frame: scene.Frame) -> (scene.Layer, bool) {
	track, ok := editor_program_track()
	if !ok {
		return {}, false
	}
	return scene.layer_for_track(frame, track)
}

editor_program_clip_count :: proc() -> int {
	track := editor_program_track_ptr()
	if track == nil {
		return 0
	}
	return len(track.clips)
}

// The program clip at an output time, or -1 when the program track has no clip
// there. `editor.active_clip` always carries this value.
editor_program_clip_at :: proc(output: f64) -> int {
	frame, ok := scene.frame_at(&editor.timeline, output)
	if !ok {
		return -1
	}
	layer, has_layer := editor_program_layer(frame)
	if !has_layer {
		return -1
	}
	return layer.clip
}

// A track mutation can move the program to another track. The transport is
// anchored to the old program clip, so it stops and the shown clip is
// re-derived on the new track, independent of the edit selection.
editor_reconcile_program :: proc() {
	if editor.transport.playing {
		editor_pause()
	}
	editor.active_clip = editor_program_clip_at(editor.playhead)
}

editor_player_layer :: proc() -> (scene.Layer, bool) {
	frame, ok := scene.frame_at(&editor.timeline, editor.playhead)
	if !ok {
		return {}, false
	}
	return editor_program_layer(frame)
}

editor_show_time :: proc(
	output: f64,
	exact: bool,
	hold_overlay := false,
) -> (clip_index: int, source_time: f64) {
	editor.playhead = clamp(output, 0, editor_duration())
	editor.scrub_time = editor.playhead
	frame, ok := scene.frame_at(&editor.timeline, editor.playhead)
	if !ok {
		editor.active_clip = -1
		editor_update_labels()
		editor_invalidate_timeline()
		return -1, 0
	}
	layer, has_layer := editor_preview_layer(frame)
	if !has_layer {
		editor.active_clip = -1
		editor_update_labels()
		editor_invalidate_timeline()
		return -1, 0
	}
	clip_index = layer.clip
	source_time = layer.source_time
	program_track, has_program := editor_program_track()
	if has_program && layer.track == program_track {
		editor.active_clip = clip_index
	} else {
		editor.active_clip = -1
	}

	if exact && !editor.transport.playing {
		if !editor.scrubbing && !hold_overlay {
			editor_show_video()
		}
		source := &editor.timeline.sources[layer.source]
		player_show(source.path, layer.source_time)
		editor.last_seek = time.now()
	}
	editor_update_labels()
	editor_invalidate_timeline()
	return
}

editor_scrub_to :: proc(x: f32) {
	if editor.timeline_node == nil || model.timeline_clip_count(&editor.timeline) == 0 {
		return
	}
	width := timeline_node_width()
	if width <= 0 {
		return
	}
	editor_scrub_time_to(editor_state.scrub_target(timeline_time_at(x, width), editor_duration()))
}

editor_scrub_time_to :: proc(t: f64) {
	direction := preview_policy.scrub_direction(editor.scrub_time, t)
	editor.playhead = t
	editor.scrub_time = t
	frame, ok := scene.frame_at(&editor.timeline, t)
	if !ok {
		editor.active_clip = -1
		editor_update_labels()
		editor_invalidate_timeline()
		return
	}
	layer, has_layer := editor_preview_layer(frame)
	if !has_layer {
		editor.active_clip = -1
		editor_update_labels()
		editor_invalidate_timeline()
		return
	}
	editor_set_active_source(layer.source)
	program_track, has_program := editor_program_track()
	if has_program && layer.track == program_track {
		editor.active_clip = layer.clip
	} else {
		editor.active_clip = -1
	}
	editor_request_scrub_frame(direction)
	if !editor_scrub_exact_current(layer.source_time) {
		editor_state.scrub_reset_exact(&editor.scrub)
	}

	editor_update_labels()
	editor_invalidate_timeline()
}

// Held backward steps move the scrub target instead of the player: the scrub
// session decodes asynchronously, coalesces requests and keeps its cache, so
// the preview updates continuously instead of freezing on a seek.
editor_step_hold :: proc(target: f64) {
	if !editor.scrubbing {
		_ = editor_state.scrub_begin(&editor.scrub, editor.transport.playing)
		editor.last_seek = {}
		editor.last_thumb = -1
	}
	editor_state.step_hold_request(&editor.scrub, time.now())
	editor_scrub_time_to(editor_state.scrub_target(target, editor_duration()))
}

editor_begin_scrub :: proc(x: f32) {
	if model.timeline_clip_count(&editor.timeline) == 0 {
		return
	}
	if editor.scrub_shown {
		editor_show_video()
	}
	player_composite_stats_reset()
	pause := editor_state.scrub_begin(&editor.scrub, editor.transport.playing)
	if pause {
		editor_sync_playhead()
		editor_state.transport_stop(&editor.transport)
		player_hold_clock(false)
		editor_clear_prepared()
		preview_audio_stop()
		player_pause()
		editor_update_play_button()
	}
	editor.last_seek = {}
	editor.last_thumb = -1
	editor_scrub_to(x)
}

editor_end_scrub :: proc() {
	if !editor.scrubbing {
		return
	}
	source_time := 0.0
	if frame, ok := scene.frame_at(&editor.timeline, editor.playhead); ok {
		if layer, has_layer := editor_preview_layer(frame); has_layer {
			source_time = layer.source_time
		}
	}
	end := editor_state.scrub_end(&editor.scrub, time.now(), source_time)
	_, _ = editor_show_time(editor.playhead, true, end.hold)
	if end.resume {
		editor_play_from(editor.playhead, true)
	}
	editor_update_play_button()
}

editor_settle_scrub_release :: proc(node: ^bui.BKNode) -> bool {
	if !editor.scrub_release {
		return false
	}
	frame_seconds := player_frame_seconds()
	if frame_seconds <= 0 {
		frame_seconds = 1 / 30
		if editor.active_source >= 0 && editor.active_source < len(editor.timeline.sources) {
			frame_seconds = 1 / preview_policy.rate(
				f64(editor.timeline.sources[editor.active_source].fps),
			)
		}
	}
	switch editor_state.scrub_settle(
		&editor.scrub,
		time.now(),
		editor.transport.playing,
		player_has_frame(),
		player_presented_time(),
		frame_seconds,
		player_error(),
	) {
	case .Inactive:
		return false
	case .Wait:
		bui.BK_custom_request_frame(node, 16)
		return true
	case .Show:
		editor_show_video()
		player_zoom_refresh()
		return false
	}
	return false
}

editor_preview_audio :: proc(
	output: f64,
	wait: bool,
	start_audio: bool,
	program_track: int,
	track: ^model.Timeline_Track,
) -> bool {
	if program_track < 0 || track == nil {
		preview_audio_stop()
		return false
	}
	run_end := editor_state.run_end(track, output)
	tracks := scene.audio_at(&editor.timeline, program_track, output, run_end)
	if tracks.count == 0 {
		preview_audio_stop()
		return false
	}
	frame, ok := scene.frame_at(&editor.timeline, output)
	if !ok {
		preview_audio_stop()
		return false
	}
	layer, has_layer := editor_program_layer(frame)
	if !has_layer {
		preview_audio_stop()
		return false
	}
	if !preview_audio_play(
		tracks.tracks[:tracks.count],
		layer.speed,
		output,
		max(run_end - output, 0.01),
		wait,
		false,
	) {
		return false
	}
	editor.audio_run_end = run_end
	if start_audio {
		return preview_audio_start()
	}
	return true
}

editor_clear_prepared :: proc() {
	editor.prepared = {}
}

editor_prepare_candidate :: proc(
	candidate: editor_state.Prepare_Candidate,
	program_track: int,
	track: ^model.Timeline_Track,
) {
	if program_track < 0 || track == nil || candidate.clip < 0 || candidate.clip >= len(track.clips) {
		return
	}
	clip := track.clips[candidate.clip]
	source := &editor.timeline.sources[clip.source]
	tracks := scene.audio_at(&editor.timeline, program_track, candidate.start, candidate.end)
	has_audio := tracks.count > 0
	arm_start := time.tick_now()
	cut_timing_mark(
		"editor.prepare output=%.3f audio=%.3f next=%.3f",
		editor.playhead,
		preview_audio_position(),
		candidate.start,
	)
	if has_audio {
		_ = preview_audio_prepare(
			tracks.tracks[:tracks.count],
			model.clip_speed(clip),
			candidate.start,
			candidate.end - candidate.start,
		)
	}
	cut_timing_span("editor.prepare.audio", arm_start)
	stage_start := time.tick_now()
	player_stage(source.path, clip.source_in)
	cut_timing_span("editor.prepare.stage", stage_start)
	editor.prepared = {
		valid     = true,
		has_audio = has_audio,
		clip      = candidate.clip,
		start     = candidate.start,
		end       = candidate.end,
	}
	cut_timing_mark(
		"editor.prepared clip=%d start=%.3f end=%.3f audio=%v",
		candidate.clip,
		candidate.start,
		candidate.end,
		has_audio,
	)
}

editor_play_from :: proc(output: f64, wait_audio := false) {
	diag_mark_ui()
	diag_mark_stage(.Play_From)
	diag_log("editor_play_from output=%.3f wait=%v", output, wait_audio)
	if editor_state.step_hold_active(editor.scrub) {
		editor_end_scrub()
	}
	editor_clear_prepared()
	player_hold_clock(false)
	duration := editor_duration()
	start, can_play := editor_core.play_start(output, duration, editor_program_clip_count())
	if !can_play {
		diag_log("editor_play_from: empty timeline")
		return
	}
	play_start := time.tick_now()
	cut_timing_mark("editor.play_from output=%.3f", start)
	frame, ok := scene.frame_at(&editor.timeline, start)
	if !ok {
		return
	}
	layer, has_layer := editor_program_layer(frame)
	if !has_layer {
		set_status("The program track has no clip at the playhead")
		return
	}
	set_source_start := time.tick_now()
	editor_set_active_source(layer.source)
	cut_timing_span("editor.set_active_source", set_source_start)
	if editor.video == nil {
		return
	}
	editor_show_video()
	editor.active_clip = layer.clip
	editor.playhead = start
	editor.audio_run_end = 0
	audio_start := time.tick_now()
	diag_mark_stage(.Play_From_Audio)
	audio_ready := editor_preview_audio(
		editor.playhead,
		wait_audio,
		false,
		layer.track,
		editor_program_track_ptr(),
	)
	cut_timing_span("editor.preview_audio", audio_start)
	diag_log(
		"editor_play_from audio ready=%v in %.1f ms",
		audio_ready,
		time.duration_milliseconds(time.tick_since(audio_start)),
	)
	source := &editor.timeline.sources[layer.source]
	player_start := time.tick_now()
	diag_mark_stage(.Play_From_Player)
	played := player_play(source.path, layer.source_time, layer.speed)
	cut_timing_span("editor.player_play", player_start)
	diag_log(
		"editor_play_from player in %.1f ms",
		time.duration_milliseconds(time.tick_since(player_start)),
	)
	if played {
		editor_state.transport_start(&editor.transport, editor.playhead, time.now(), audio_ready)
		player_hold_clock(audio_ready)
	} else {
		editor_state.transport_stop(&editor.transport)
		player_hold_clock(false)
	}
	editor_update_play_button()
	editor_update_labels()
	editor_invalidate_timeline()
	cut_timing_span("editor.play_from_total", play_start)
	diag_log(
		"editor_play_from done total=%.1f ms",
		time.duration_milliseconds(time.tick_since(play_start)),
	)
}

editor_pause :: proc() {
	diag_mark_ui()
	diag_mark_stage(.Pause)
	playing := editor.transport.playing
	diag_log("editor_pause entry playing=%v", playing)
	editor_state.transport_stop(&editor.transport)
	player_hold_clock(false)
	editor_clear_prepared()
	if !playing {
		preview_audio_stop()
		diag_log("editor_pause done (not playing)")
		return
	}
	diag_mark_stage(.Pause_Sync)
	editor_sync_playhead()
	diag_mark_stage(.Pause_Audio)
	diag_log("editor_pause stopping audio at %.3f", editor.playhead)
	preview_audio_stop()
	diag_log("editor_pause audio stopped")
	editor.audio_run_end = 0
	diag_mark_stage(.Pause_Player)
	player_pause()
	diag_log("editor_pause player paused")
	editor_update_play_button()
	editor_update_labels()
	editor_invalidate_timeline()
	diag_log("editor_pause done")
}

editor_toggle_play :: proc() {
	diag_mark_ui()
	diag_mark_stage(.Toggle_Play)
	diag_log("editor_toggle_play playing=%v scrubbing=%v", editor.transport.playing, editor.scrubbing)
	if editor_program_clip_count() == 0 {
		diag_log("editor_toggle_play: empty program track")
		set_status("The program track has no clips")
		return
	}
	if editor.scrubbing {
		diag_log("editor_toggle_play: ending scrub")
		editor_end_scrub()
		return
	}
	if editor.transport.playing {
		diag_log("editor_toggle_play: pausing")
		editor_pause()
	} else {
		probe := editor.playhead
		if probe >= editor_duration() - editor_core.PLAY_RESTART_EPSILON {
			probe = 0
		}
		frame, ok := scene.frame_at(&editor.timeline, probe)
		if !ok {
			set_status("The timeline has no clips")
			return
		}
		if _, has_layer := editor_program_layer(frame); !has_layer {
			set_status("The program track has no clip at the playhead")
			return
		}
		editor_play_from(editor.playhead, true)
	}
}

editor_handoff_activate :: proc(data: rawptr, output: f64) -> bool {
	return preview_audio_activate_pending(output)
}

editor_handoff_stop :: proc(data: rawptr) {
	preview_audio_stop()
}

editor_handoff_anchor :: proc(data: rawptr, output: f64) {
	editor_state.transport_resume(&editor.transport, output, time.now())
	player_hold_clock(false)
}

editor_handoff_switch :: proc(
	data: rawptr,
	path: string,
	source_in: f64,
	speed: f64,
	width, height: int,
) -> bool {
	return player_switch(path, source_in, speed)
}

editor_handoff_restart :: proc(data: rawptr, output: f64) {
	editor_play_from(output, false)
}

editor_handoff :: proc() -> editor_state.Handoff {
	return {
		activate_audio = editor_handoff_activate,
		stop_audio = editor_handoff_stop,
		anchor_audio = editor_handoff_anchor,
		switch_reader = editor_handoff_switch,
		restart = editor_handoff_restart,
	}
}

editor_cut_observations :: proc(track: ^model.Timeline_Track) -> (staged_ready: bool, pending_ready: bool) {
	next := editor_state.next_clip(track, editor.timeline.sources[:], editor.active_clip)
	if !editor.prepared.valid || !next.ok {
		return
	}
	clip := track.clips[next.index]
	source := &editor.timeline.sources[clip.source]
	return player_staged_ready(source.path, clip.source_in),
		!editor.prepared.has_audio || preview_audio_pending_ready()
}

editor_advance_playing :: proc(action: editor_state.Cut_Action) {
	diag_log("editor_advance_playing clip=%d action=%v", editor.active_clip, action)
	cut_timing_mark("editor.advance_playing clip=%d action=%v", editor.active_clip, action)
	next := editor_state.next_clip(editor_program_track_ptr(), editor.timeline.sources[:], editor.active_clip)
	switch action {
	case .Finish:
		editor_state.transport_stop(&editor.transport)
		player_hold_clock(false)
		editor.audio_run_end = 0
		editor_clear_prepared()
		preview_audio_stop()
		player_pause()
		editor.playhead = model.track_duration(editor_program_track_ptr())
		editor_update_play_button()
		editor_update_labels()
		editor_invalidate_timeline()
	case .Continue_Run:
		editor.active_clip = next.index
		editor.playhead = max(editor.playhead, next.start)
		editor_update_labels()
		editor_invalidate_timeline()
	case .Use_Prepared:
		player_begin_transition(next.start)
		outcome := editor_state.activate_prepared(
			editor_handoff(),
			editor_program_track_ptr(),
			editor.timeline.sources[:],
			editor.active_clip,
			editor.prepared,
		)
		if outcome.kind == .Activated {
			editor.active_clip = outcome.clip
			editor.playhead = max(editor.playhead, outcome.start)
			editor.audio_run_end = outcome.end
			editor_state.transport_audio_began(&editor.transport)
			player_hold_clock(false)
			editor.prepared.valid = false
			cut_timing_mark("editor.switch clip=%d start=%.3f", outcome.clip, outcome.start)
			editor_update_labels()
			editor_invalidate_timeline()
			return
		}
	case .Restart:
		editor_play_from(next.start, false)
	}
}

timeline_frame :: proc "c" (_: rawptr, node: ^bui.BKNode) {
	context = runtime.default_context()
	editor_frame_calls += 1
	timeline_reclamp_height()
	if editor.transport.playing && editor_frame_calls % 60 == 0 {
		diag_log(
			"timeline_frame playhead=%.3f active=%d pending=%v audioActive=%v audio=%.3f buffered=%.3f eof=%v",
			editor.playhead,
			editor.active_clip,
			editor.transport.pending_audio_start,
			preview_audio_active(),
			preview_audio_position(),
			preview_audio_buffered_seconds(),
			preview_audio_eof(),
		)
	}

	if editor.waiting_duration && editor.active_source >= 0 && editor.active_source < len(editor.media) {
		media := editor.media[editor.active_source]
		if media != nil && media.video != nil {
			duration := bui.BK_video_duration(media.video)
			decision := editor_state.duration_decision(
				duration,
				duration <= 0 && bui.BK_video_state(media.video) == bui.BK_VIDEO_ERROR,
			)
			if decision.adopt || decision.error {
				editor.waiting_duration = false
			}
			if decision.adopt {
				if project_io.adopt_source_duration(&editor.timeline, editor.active_source, decision.duration) {
					editor_commit_edit()
				}
				editor_fit()
				editor_start_thumbs(editor.active_source)
				editor_show_time(editor.playhead, true)
			} else if decision.error {
				set_status("The preview could not open this video")
			}
		}
		if editor.waiting_duration {
			bui.BK_custom_request_frame(node, 100)
		}
	}

	if editor_settle_scrub_release(node) {
		return
	}

	if editor.transport.playing {
		now := time.now()
		program_track, has_program := editor_program_track()
		track := model.timeline_track(&editor.timeline, program_track)
		if !has_program {
			program_track = -1
		}
		staged_ready, pending_ready := editor_cut_observations(track)
		plan := editor_state.tick_plan(
			track,
			editor.timeline.sources[:],
			editor.transport,
			{
				has_video = editor.video != nil,
				active_clip = editor.active_clip,
				playhead = editor.playhead,
				audio_run_end = editor.audio_run_end,
				prepared = editor.prepared,
				staged_ready = staged_ready,
				pending_ready = pending_ready,
				player_error = player_error(),
				player_has_frame = player_has_frame(),
				player_presented_time = player_presented_time(),
				player_target = player_target(),
				audio_active = preview_audio_active(),
				audio_position = preview_audio_position(),
				audio_buffered = preview_audio_buffered_seconds(),
				audio_starved = preview_audio_starved_seconds(),
				audio_eof = preview_audio_eof(),
			},
			now,
		)
		cut_timing_mark(
			"editor.tick pause=%v prepared=%v staged=%v pending=%v audio=%.3f step=%v",
			plan.pause,
			plan.has_prepare,
			staged_ready,
			pending_ready,
			preview_audio_position(),
			plan.step.action,
		)
		switch plan.pause {
		case .None:
		case .Player_Error:
			editor_pause()
			set_status("The preview player could not decode this source")
			return
		case .No_Video, .No_Clip:
			editor_pause()
			return
		}

		if plan.has_prepare {
			editor_prepare_candidate(plan.prepare, program_track, track)
		}
		if plan.start_audio {
			editor_state.transport_audio_began(&editor.transport)
			player_hold_clock(false)
			if preview_audio_start_at(editor.playhead) {
				editor.playhead = clamp(editor.playhead, plan.clip_start, plan.clip_end)
			}
		}

		switch plan.step.action {
		case .Hold:
		case .Advance:
			editor_advance_playing(plan.cut)
		case .Stop_Audio:
			preview_audio_stop()
		case .Follow_Audio:
			editor.playhead = plan.step.playhead
			if plan.step.restart_audio {
				editor_state.transport_mark_restart(&editor.transport, now)
				_ = editor_preview_audio(editor.playhead, true, true, program_track, track)
			}
		case .Follow_Wall:
			editor.playhead = plan.step.playhead
		}

		if editor.transport.playing {
			bui.BK_custom_request_frame(node, 16)
			editor_repaint_playhead()
			if time.since(editor.last_label) > 100 * time.Millisecond {
				editor_update_labels()
			}
		}
		return
	}

	if editor.scrubbing {
		player_publish_composite(false)
		frame, visible := scene.frame_at(&editor.timeline, editor.scrub_time)
		layer, has_layer := editor_preview_layer(frame)
		if visible && has_layer && !editor_scrub_exact_current(layer.source_time) {
			editor_state.scrub_reset_exact(&editor.scrub)
			if editor.active_source >= 0 && editor.active_source < len(editor.timeline.sources) {
				if frame, frame_at, ok := decode_take_source(editor.active_source); ok {
					editor.scrub_texture = frame.texture
					editor.scrub_key = frame.key
					editor.scrub_frame_w = frame.width
					editor.scrub_frame_h = frame.height
					if !editor.scrub_shown {
						editor_show_scrub()
					}
					if editor.scrub_frame != nil {
						bui.BK_node_invalidate(editor.scrub_frame)
					}
					editor_state.scrub_mark_exact(&editor.scrub, editor.active_source, frame_at)
				}
			}
		}
		exact := visible && has_layer && editor_scrub_exact_current(layer.source_time)
		if editor_state.step_hold_idle(editor.scrub, time.now(), exact) {
			editor_end_scrub()
			return
		}
		bui.BK_custom_request_frame(node, 16)
	}
}
