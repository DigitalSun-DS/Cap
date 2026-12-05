package main

import "bui"
import "editor_document"
import "editor_state"
import "effect"
import "harness"
import "model"
import "testargs"

RENDER_WIDTH :: 1180
RENDER_HEIGHT :: 760

render_freeze_ui :: proc() {
	app.source_mode = .Display
	set_dropdown_items(app.source_dropdown, []string{"Display 1"})
	set_dropdown_items(app.output_dropdown, []string{"Speakers"})
	set_dropdown_items(app.mic_dropdown, []string{"Microphone (default)"})
	set_dropdown_items(app.system_dropdown, []string{"Speakers (loopback)"})
	bui.set_num(app.output_dropdown, "value", 0)
	bui.set_num(app.mic_dropdown, "value", 0)
	bui.set_num(app.system_dropdown, "value", 0)
	bui.set_num(app.mic_toggle, "value", 1)
	bui.set_num(app.system_audio_toggle, "value", 0)
	bui.set_num(app.follow_toggle, "value", 1)
	bui.set_num(app.quality, "value", 0)
	bui.set_num(app.fps, "value", 1)
	set_status("Found 1 display(s), 0 window(s)")
}

render_clear_editor :: proc() {
	editor_reset()
	editor_update_labels()
	editor_update_play_button()
}

render_two_clips :: proc() {
	render_clear_editor()
	_ = model.timeline_add_source(&editor.timeline, "C:/media/intro.mp4", 4, 1920, 1080, 30, .Present)
	_ = model.timeline_add_source(&editor.timeline, "C:/media/outro.mp4", 3, 1280, 720, 30, .Absent)
	track := model.timeline_ensure_media_track(&editor.timeline)
	editor.track = track
	_ = model.track_add_clip(model.timeline_track(&editor.timeline, track), 0, 0, 4, 1, "Intro")
	_ = model.track_add_clip(model.timeline_track(&editor.timeline, track), 1, 0.5, 3, 1, "Outro")
	editor.selected = 0
	editor.active_clip = 0
	editor.playhead = 2
	editor.view_start = 0
	editor.view_seconds = editor_duration()
	editor_refresh_speed()
	editor_update_labels()
}

render_zoom :: proc() {
	append(&editor.timeline.zoom_regions, model.Zoom_Region{start = 1.2, end = 2.2, amount = 2})
	append(&editor.timeline.zoom_regions, model.Zoom_Region{start = 2.4, end = 3.2, amount = 3, instant = true})
	editor_document.select_zoom(&editor.document, 0)
	editor.playhead = 2.5
	editor.view_start = 1
	editor.view_seconds = 2.5
	editor_refresh_speed()
	editor_update_labels()
}

render_effect_attributes :: proc() {
	render_two_clips()
	clips := editor_track_clips()
	clips[0].effect = effect.grade_ref({exposure = 0.5, contrast = 1.4, saturation = 0.8})
	editor.selected = 0
	editor.zoom_selected = -1
	editor_refresh_attributes()
	editor_update_labels()
}

render_trim :: proc() {
	editor.selected = 0
	editor.trim = editor_state.trim_begin(0, false, 4, editor_track_clips()[0])
	update := editor_state.trim_update(&editor.trim, editor_track(), editor.timeline.sources[:], 3.6)
	editor.playhead = update.playhead
	editor.view_start = 0
	editor.view_seconds = editor_duration()
	editor_update_labels()
}

render_three_tracks :: proc() {
	render_clear_editor()
	_ = model.timeline_add_source(&editor.timeline, "C:/media/intro.mp4", 4, 1920, 1080, 30, .Present)
	_ = model.timeline_add_source(&editor.timeline, "C:/media/overlay.mp4", 3, 1280, 720, 30, .Present)
	base := model.timeline_ensure_media_track(&editor.timeline)
	overlay := model.timeline_add_track(&editor.timeline, .Media, "Overlay")
	audio := model.timeline_add_track(&editor.timeline, .Audio, "Music")
	editor.track = base
	_ = model.track_add_clip(model.timeline_track(&editor.timeline, base), 0, 0, 4, 1, "Intro")
	_ = model.track_add_clip(model.timeline_track(&editor.timeline, overlay), 1, 0.5, 3, 1, "Overlay")
	_ = model.track_add_clip(model.timeline_track(&editor.timeline, audio), 0, 0, 4, 1, "Music")
	model.timeline_track(&editor.timeline, audio).gain = 0.5
	model.timeline_track(&editor.timeline, audio).muted = true
	editor.selected = 0
	editor.active_clip = 0
	editor.playhead = 2
	editor.view_start = 0
	editor.view_seconds = editor_duration()
	editor_refresh_speed()
	editor_update_labels()
}

render_scene :: proc(name, pct_metric, delta_metric: string) {
	image := render_frame(RENDER_WIDTH, RENDER_HEIGHT)
	defer delete(image.pixels)
	_ = render_compare_scene(name, pct_metric, delta_metric, image)
}

run_render_test :: proc(_: ^testargs.Args, _: ^bui.BKWindow) {
	harness.test_begin("render", .Software)
	render_freeze_ui()
	render_clear_editor()
	render_scene("empty", "empty_pct", "empty_max_delta")
	render_two_clips()
	render_scene("timeline", "timeline_pct", "timeline_max_delta")
	render_zoom()
	render_scene("zoom", "zoom_pct", "zoom_max_delta")
	render_effect_attributes()
	render_scene("effect-attributes", "effect_attributes_pct", "effect_attributes_max_delta")
	render_trim()
	render_scene("trim", "trim_pct", "trim_max_delta")
	editor.trim = {}
	render_three_tracks()
	render_scene("tracks", "tracks_pct", "tracks_max_delta")
	model.timeline_clear(&editor.timeline)
	harness.test_end()
}
