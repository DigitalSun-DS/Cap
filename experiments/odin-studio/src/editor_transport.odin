package main

import "core:time"

import "base:runtime"

import "bui"
import "editor_state"
import "model"
import "scene"
import "thumbs"

editor_update_play_button :: proc() {
	if editor.play_button == nil {
		return
	}
	text: cstring = "Play"
	if editor.transport.playing {
		text = "Pause"
	}
	bui.set_str(editor.play_button, "text", text)
}

editor_sync_playhead :: proc() {
	if editor.transport.pending_audio_start {
		return
	}
	lower := 0.0
	if editor.transport.playing && editor.active_clip >= 0 &&
	   editor.active_clip < len(editor.timeline.clips) {
		lower = model.timeline_clip_start(&editor.timeline, editor.active_clip)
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

editor_player_target :: proc(path: ^string, source_time: ^f64, speed: ^f64) -> bool {
	if !editor.transport.playing {
		return false
	}
	frame, ok := scene.frame_at(&editor.timeline, editor.playhead)
	if !ok {
		return false
	}
	layer := frame.layers[0]
	source := &editor.timeline.sources[layer.source]
	path^ = source.path
	source_time^ = layer.source_time
	speed^ = layer.speed
	return true
}

editor_show_time :: proc(
	output: f64,
	exact: bool,
	hold_overlay := false,
) -> (clip_index: int, source_time: f64) {
	frame, ok := scene.frame_at(&editor.timeline, output)
	if !ok {
		return -1, 0
	}
	layer := frame.layers[0]
	clip_index = layer.clip
	source_time = layer.source_time
	editor_set_active_source(layer.source)
	editor.active_clip = clip_index
	editor.playhead = clamp(output, 0, editor_duration())
	editor.scrub_time = editor.playhead

	if exact && !editor.transport.playing {
		if !editor.scrubbing && !hold_overlay {
			editor_show_video()
		}
		source := &editor.timeline.sources[layer.source]
		player_show(source.path, layer.source_time, source.width, source.height)
		editor.last_seek = time.now()
	}
	editor_update_labels()
	editor_invalidate_timeline()
	return
}

editor_scrub_to :: proc(x: f32) {
	if editor.timeline_node == nil || len(editor.timeline.clips) == 0 {
		return
	}
	width := timeline_node_width()
	if width <= 0 {
		return
	}
	t := editor_state.scrub_target(timeline_time_at(x, width), editor_duration())
	frame, ok := scene.frame_at(&editor.timeline, t)
	if !ok {
		return
	}
	layer := frame.layers[0]
	editor_set_active_source(layer.source)
	editor.active_clip = layer.clip
	editor.playhead = t
	editor.scrub_time = t
	editor_request_scrub_frame()
	if !editor_scrub_exact_current(layer.source_time) {
		editor_state.scrub_reset_exact(&editor.scrub)
	}

	editor_update_labels()
	editor_invalidate_timeline()
}

editor_begin_scrub :: proc(x: f32) {
	if len(editor.timeline.clips) == 0 {
		return
	}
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
	set := editor_active_thumbs()
	if set != nil && thumbs.thumbs_ready(set) {
		if !editor.scrub_shown {
			editor_show_scrub()
		}
		if clip_index, source_time := model.timeline_at(&editor.timeline, editor.scrub_time); clip_index >= 0 {
			editor_refresh_thumb(source_time)
		}
	}
}

editor_end_scrub :: proc() {
	if !editor.scrubbing {
		return
	}
	_, source_time := model.timeline_at(&editor.timeline, editor.playhead)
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
	fps := 30.0
	if editor.active_source >= 0 && editor.active_source < len(editor.timeline.sources) {
		fps = f64(editor.timeline.sources[editor.active_source].fps)
	}
	switch editor_state.scrub_settle(
		&editor.scrub,
		time.now(),
		editor.transport.playing,
		player_has_frame(),
		player_presented_time(),
		fps,
		player_error(),
	) {
	case .Inactive:
		return false
	case .Wait:
		bui.BK_custom_request_frame(node, 16)
		return true
	case .Show:
		editor_show_video()
		return false
	}
	return false
}

editor_preview_audio :: proc(output: f64, wait: bool, start_audio := true) -> bool {
	run_end := editor_state.run_end(&editor.timeline, output)
	tracks := scene.audio_at(&editor.timeline, output, run_end)
	if tracks.count == 0 {
		preview_audio_stop()
		return false
	}
	clip_index, _ := model.timeline_at(&editor.timeline, output)
	if clip_index < 0 {
		preview_audio_stop()
		return false
	}
	clip := editor.timeline.clips[clip_index]
	if !preview_audio_play(
		tracks.tracks[:tracks.count],
		model.clip_speed(clip),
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

editor_prepare_candidate :: proc(candidate: editor_state.Prepare_Candidate) {
	clip := editor.timeline.clips[candidate.clip]
	source := &editor.timeline.sources[clip.source]
	tracks := scene.audio_at(&editor.timeline, candidate.start, candidate.end)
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
	player_stage(source.path, clip.source_in, source.width, source.height)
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
	editor_clear_prepared()
	player_hold_clock(false)
	duration := editor_duration()
	if duration <= 0 || len(editor.timeline.clips) == 0 {
		diag_log("editor_play_from: empty timeline")
		return
	}
	start := output
	if start >= duration - 0.01 {
		start = 0
	}
	play_start := time.tick_now()
	cut_timing_mark("editor.play_from output=%.3f", start)
	clip_index, source_time := model.timeline_at(&editor.timeline, start)
	if clip_index < 0 {
		return
	}
	clip := editor.timeline.clips[clip_index]
	set_source_start := time.tick_now()
	editor_set_active_source(clip.source)
	cut_timing_span("editor.set_active_source", set_source_start)
	if editor.video == nil {
		return
	}
	editor_show_video()
	editor.active_clip = clip_index
	editor.playhead = clamp(start, 0, duration)
	editor.audio_run_end = 0
	audio_start := time.tick_now()
	diag_mark_stage(.Play_From_Audio)
	audio_ready := editor_preview_audio(editor.playhead, wait_audio, false)
	cut_timing_span("editor.preview_audio", audio_start)
	diag_log(
		"editor_play_from audio ready=%v in %.1f ms",
		audio_ready,
		time.duration_milliseconds(time.tick_since(audio_start)),
	)
	editor_state.transport_start(&editor.transport, editor.playhead, time.now(), audio_ready)
	player_hold_clock(audio_ready)
	source := &editor.timeline.sources[clip.source]
	player_start := time.tick_now()
	diag_mark_stage(.Play_From_Player)
	player_play(source.path, source_time, model.clip_speed(clip), source.width, source.height)
	cut_timing_span("editor.player_play", player_start)
	diag_log(
		"editor_play_from player in %.1f ms",
		time.duration_milliseconds(time.tick_since(player_start)),
	)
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
	if len(editor.timeline.clips) == 0 {
		diag_log("editor_toggle_play: empty timeline")
		return
	}
	if editor.scrubbing {
		diag_log("editor_toggle_play: ending scrub")
		editor_end_scrub()
		return
	}
	if editor.transport.playing {
		editor_pause()
	} else {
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
	return player_switch(path, source_in, speed, width, height)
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

editor_cut_observations :: proc() -> (staged_ready: bool, pending_ready: bool) {
	if editor.active_clip < 0 {
		return
	}
	next := editor.active_clip + 1
	if !editor.prepared.valid || next >= len(editor.timeline.clips) {
		return
	}
	next_clip := editor.timeline.clips[next]
	if next_clip.source < 0 || next_clip.source >= len(editor.timeline.sources) {
		return
	}
	source := &editor.timeline.sources[next_clip.source]
	return player_staged_ready(source.path, next_clip.source_in),
		!editor.prepared.has_audio || preview_audio_pending_ready()
}

editor_advance_playing :: proc(action: editor_state.Cut_Action) {
	diag_log("editor_advance_playing clip=%d action=%v", editor.active_clip, action)
	cut_timing_mark("editor.advance_playing clip=%d action=%v", editor.active_clip, action)
	next := editor.active_clip + 1
	switch action {
	case .Finish:
		editor_state.transport_stop(&editor.transport)
		player_hold_clock(false)
		editor.audio_run_end = 0
		editor_clear_prepared()
		preview_audio_stop()
		player_pause()
		editor.playhead = editor_duration()
		editor_update_play_button()
		editor_update_labels()
		editor_invalidate_timeline()
	case .Continue_Run:
		editor.active_clip = next
		editor.playhead = max(editor.playhead, model.timeline_clip_start(&editor.timeline, next))
		editor_update_labels()
		editor_invalidate_timeline()
	case .Use_Prepared:
		outcome := editor_state.activate_prepared(
			editor_handoff(),
			&editor.timeline,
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
		editor_play_from(model.timeline_clip_start(&editor.timeline, next), false)
	}
}

timeline_frame :: proc "c" (_: rawptr, node: ^bui.BKNode) {
	context = runtime.default_context()
	editor_frame_calls += 1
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
			if duration > 0 {
				editor.timeline.sources[editor.active_source].duration = duration
				if len(editor.timeline.clips) == 1 {
					clip := &editor.timeline.clips[0]
					if clip.source == editor.active_source && clip.source_out <= 1.01 {
						clip.source_out = duration
					}
				}
				editor.waiting_duration = false
				model.timeline_clamp(&editor.timeline)
				editor_fit()
				editor_start_thumbs(editor.active_source)
				editor_show_time(editor.playhead, true)
			} else if bui.BK_video_state(media.video) == bui.BK_VIDEO_ERROR {
				editor.waiting_duration = false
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
		staged_ready, pending_ready := editor_cut_observations()
		plan := editor_state.tick_plan(
			&editor.timeline,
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

		clip := editor.timeline.clips[editor.active_clip]
		clip_start := model.timeline_clip_start(&editor.timeline, editor.active_clip)
		clip_end := clip_start + model.clip_duration(clip)

		if plan.has_prepare {
			editor_prepare_candidate(plan.prepare)
		}
		if plan.start_audio {
			editor_state.transport_audio_began(&editor.transport)
			player_hold_clock(false)
			if preview_audio_start_at(editor.playhead) {
				editor.playhead = clamp(editor.playhead, clip_start, clip_end)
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
				_ = editor_preview_audio(editor.playhead, true, true)
			}
		case .Follow_Wall:
			editor.playhead = plan.step.playhead
		}

		if editor.transport.playing {
			bui.BK_custom_request_frame(node, 16)
			if time.since(editor.last_label) > 100 * time.Millisecond {
				editor_update_labels()
			}
		}
		return
	}

	if editor.scrubbing {
		clip_index, source_time := model.timeline_at(&editor.timeline, editor.scrub_time)
		if clip_index >= 0 && !editor_scrub_exact_current(source_time) {
			editor_state.scrub_reset_exact(&editor.scrub)
			if editor.active_source >= 0 && editor.active_source < len(editor.timeline.sources) {
				if frame_ib, frame_at, ok := decode_take_source(editor.active_source); ok {
					editor.scrub_ib = frame_ib
					editor.scrub_serial += 1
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
		bui.BK_custom_request_frame(node, 16)
	}
}
