package main

import "core:c"
import "core:time"

import "bui"
import "editor_core"
import "editor_document"
import "editor_state"
import "model"
import "scene"
import "settings"
import "thumbs"

Drag_Mode :: enum {
	None,
	Scrub,
	Move,
	Track_Move,
	Zoom,
}

Media :: struct {
	video:          ^bui.BKVideo,
	video_src:      []u8,
	filmstrip:      thumbs.Thumb_Set,
	thumbs_started: bool,
	loaded:         bool,
	failed:         bool,
}

Editor :: struct {
	using document: editor_document.Document,
	media:          [dynamic]^Media,
	preview_media:  int,
	transport:      editor_state.Transport,
	audio_run_end:  f64,
	prepared:       editor_state.Prepared_Run,
	waiting_duration: bool,
	did_fit:        bool,
	project_path:   string,
	project_name:   string,
	proxy_failed_paths: [dynamic]string,
	last_edit:      time.Time,
	autosave_failed: bool,

	video:          ^bui.BKVideo,
	preview:        ^bui.BKNode,
	preview_frame:  ^bui.BKNode,
	scrub_image:    ^bui.BKNode,
	scrub_frame:    ^bui.BKNode,
	scrub_texture:  rawptr,
	scrub_key:      u64,
	scrub_frame_w:  int,
	scrub_frame_h:  int,
	timeline_node:  ^bui.BKNode,
	grip_dragging:  bool,
	grip_press_y:   f32,
	grip_start_height: f64,
	grip_max_height: f64,
	timeline_height: f64,
	timeline_clamped: bool,
	timeline_height_dirty: bool,
	play_button:    ^bui.BKNode,
	time_label:     ^bui.BKNode,
	length_label:   ^bui.BKNode,
	fit_button:     ^bui.BKNode,
	zoom_in:        ^bui.BKNode,
	zoom_out:       ^bui.BKNode,
	speed_dropdown: ^bui.BKNode,
	split_button:   ^bui.BKNode,
	delete_button:  ^bui.BKNode,
	undo_button:    ^bui.BKNode,
	redo_button:    ^bui.BKNode,
	add_video_button: ^bui.BKNode,
	add_audio_button: ^bui.BKNode,
	remove_track_button: ^bui.BKNode,
	attributes:     Attribute_Controls,
	open_project_button: ^bui.BKNode,
	save_button:    ^bui.BKNode,
	export_button:  ^bui.BKNode,
	export_progress: ^bui.BKNode,
	render_frame_button: ^bui.BKNode,

	view_start:     f64,
	view_seconds:   f64,
	timeline_draw_w: f32,
	drag_mode:      Drag_Mode,
	trim:           editor_state.Trim_Session,
	move:           editor_state.Move_Session,
	track_move:     editor_state.Track_Drag_Session,
	zoom_drag:      editor_state.Zoom_Session,
	using scrub:    editor_state.Scrub_Session,
	scrub_time:     f64,
	scrub_zoom:     scene.Zoom_Cache,
	scrub_zoom_draws: u64,
	scrub_zoom_src_min: f64,
	scrub_composed_frames: u64,
	scrub_composite_draws: u64,
	scrub_effect_draws: u64,
	scrub_program_draws: u64,
	scrub_program_effect_draws: u64,
	scrub_program_override: u64,
	scrub_layers_max: int,
	scrub_fallbacks: u64,
	scrub_fallback_shown: bool,
	playhead_drawn: editor_state.Playhead_Mark,
	playhead_moves: u64,
	last_label:     time.Time,
	last_seek:      time.Time,
	last_thumb:     int,
}

editor: Editor
editor_frame_calls: u64
timeline_class: bui.BKCustomClass
timeline_grip_class: bui.BKCustomClass
scrub_class: bui.BKCustomClass

TIMELINE_MIN_HEIGHT :: 120
TIMELINE_DEFAULT_HEIGHT :: 160
TIMELINE_GRIP_HEIGHT :: 12
PREVIEW_MIN_HEIGHT :: 160

editor_document_pause :: proc(_: rawptr) {
	if editor.transport.playing {
		editor_pause()
	}
}

editor_document_invalidate :: proc(_: rawptr) {
	editor_invalidate_timeline()
}

editor_document_ports :: proc() -> editor_document.Ports {
	return {pause = editor_document_pause, invalidate = editor_document_invalidate}
}

editor_record_edit :: proc() {
	editor.last_edit = time.now()
}

editor_stop_empty_timeline :: proc() {
	editor_state.transport_stop(&editor.transport)
	player_hold_clock(false)
	preview_audio_stop()
	player_pause()
	editor_update_play_button()
	editor_update_labels()
	editor_invalidate_timeline()
}

editor_track :: proc() -> ^model.Timeline_Track {
	return model.timeline_track(&editor.timeline, editor.track)
}

editor_track_clips :: proc() -> []model.Timeline_Clip {
	track := editor_track()
	if track == nil {
		return nil
	}
	return track.clips[:]
}

editor_clip_count :: proc() -> int {
	track := editor_track()
	if track == nil {
		return 0
	}
	return len(track.clips)
}

// A document edit is open between pointer-down and commit/cancel. Autosave and
// any other reader of the document must wait for the session to settle.
editor_editing :: proc() -> bool {
	return editor.trim.mode != .None ||
		editor.move.active ||
		editor.track_move.active ||
		editor.zoom_drag.active ||
		editor.drag_mode != .None ||
		editor.document.attribute_edit.open
}

editor_preview_layer :: proc(frame: scene.Frame) -> (scene.Layer, bool) {
	if layer, ok := editor_program_layer(frame); ok {
		return layer, true
	}
	return scene.top_layer(frame)
}

editor_duration :: proc() -> f64 {
	return model.timeline_duration(&editor.timeline)
}

editor_display_time :: proc() -> f64 {
	return editor_core.clamp_playhead(editor.playhead, editor_duration())
}

editor_reset :: proc() {
	editor_document.clear(&editor.document)
	player_drop_zoom()
	if editor.project_path != "" {
		delete(editor.project_path)
		editor.project_path = ""
	}
	if editor.project_name != "" {
		delete(editor.project_name)
		editor.project_name = ""
	}
	for path in editor.proxy_failed_paths {
		delete(path)
	}
	delete(editor.proxy_failed_paths)
	editor.proxy_failed_paths = nil
	editor.last_edit = {}
	editor.autosave_failed = false
	editor.preview_media = -1
	editor.video = nil
	editor.transport = {}
	editor.audio_run_end = 0
	editor.prepared = {}
	editor.waiting_duration = false
	editor.did_fit = false
	editor.view_start = 0
	editor.view_seconds = 1
	editor.timeline_draw_w = 0
	editor.drag_mode = .None
	editor.trim = {}
	editor.move = {}
	editor.track_move = {}
	editor.zoom_drag = {}
	editor.attributes.cache = {}
	editor.scrub = {}
	editor.scrub_texture = nil
	editor.scrub_key = 0
	editor.scrub_frame_w = 0
	editor.scrub_frame_h = 0
	editor.scrub_time = 0
	scene.zoom_cache_destroy(&editor.scrub_zoom)
	editor.scrub_zoom_draws = 0
	editor.scrub_zoom_src_min = 1
	editor.scrub_composed_frames = 0
	editor.scrub_composite_draws = 0
	editor.scrub_effect_draws = 0
	editor.scrub_program_draws = 0
	editor.scrub_program_effect_draws = 0
	editor.scrub_program_override = 0
	editor.scrub_layers_max = 0
	editor.scrub_fallbacks = 0
	editor.scrub_fallback_shown = false
	editor.playhead_drawn = {}
	editor.playhead_moves = 0
	editor.grip_dragging = false
	editor.grip_press_y = 0
	editor.grip_start_height = 0
	editor.grip_max_height = 0
	editor.timeline_clamped = false
	editor.last_label = {}
	editor.last_seek = {}
	editor.last_thumb = -1
}

editor_unload :: proc() {
	proxy_job_shutdown()
	editor_timeline_height_commit()
	editor_clear_prepared()
	preview_audio_stop()
	player_clear()
	for media in editor.media {
		if media == nil {
			continue
		}
		thumbs.thumbs_stop(&media.filmstrip)
		if media.video != nil {
			bui.BK_video_free(media.video)
			media.video = nil
		}
		if media.video_src != nil {
			delete(media.video_src)
		}
		free(media)
	}
	delete(editor.media)
	editor.media = nil

	editor_reset()

	if editor.preview != nil {
		bui.BK_node_set_video(editor.preview, nil, 0)
	}
	if editor.scrub_image != nil {
		bui.BK_node_set_image_source(editor.scrub_image, nil, bui.BK_FIT_CONTAIN)
	}
	player_hold_clock(false)
	preview_audio_stop()
	decode_release_frame()
	if editor.scrub_image != nil {
		bui.BK_node_set_imbuf(editor.scrub_image, nil)
	}
	decode_invalidate()
	editor_show_video()
	editor_update_play_button()
	editor_update_labels()
	editor_invalidate_timeline()
}

editor_init :: proc() {
	editor_document.init(&editor.document)
	saved_height := settings.app_settings.timeline_height
	height := editor_state.clamp_timeline_height(
		saved_height,
		TIMELINE_DEFAULT_HEIGHT,
		TIMELINE_MIN_HEIGHT,
		int(timeline_grip_max(f64(max(saved_height, TIMELINE_DEFAULT_HEIGHT)))),
	)
	editor.timeline_height = f64(height)
	timeline_class = bui.BKCustomClass {
		event     = timeline_event,
		frame     = timeline_frame,
		draw      = timeline_draw,
		natural_w = 0,
		natural_h = c.int(height),
	}
	if editor.scrub_image != nil {
		bui.BK_geom_set_manager(editor.scrub_image, bui.BK_GEOM_NONE)
		bui.BK_node_set_image_source(editor.scrub_image, nil, bui.BK_FIT_CONTAIN)
	}
	if editor.scrub_frame != nil {
		bui.BK_geom_set_manager(editor.scrub_frame, bui.BK_GEOM_NONE)
	}
	if editor.timeline_node != nil {
		_ = bui.BK_custom_set(editor.timeline_node, &timeline_class, nil)
		bui.BK_custom_set_cursor(editor.timeline_node, bui.BK_CURSOR_EW)
		_ = bui.BK_geom_set(editor.timeline_node, "reqheight", f64(height))
	}
	editor.last_thumb = -1
	editor.scrub_zoom_src_min = 1
	editor_update_play_button()
	editor_update_labels()
	editor_refresh_attributes()
}
