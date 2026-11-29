package main

import "bui"
import "editor_state"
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
	model.timeline_clear(&editor.timeline)
	editor.selected = -1
	editor.active_clip = -1
	editor.active_source = -1
	editor.preview_media = -1
	editor.playhead = 0
	editor.audio_run_end = 0
	editor.prepared = {}
	editor.waiting_duration = false
	editor.view_start = 0
	editor.view_seconds = 1
	editor.timeline_draw_w = 0
	editor.drag_mode = .None
	editor.trim = {}
	editor.scrub = {}
	editor.scrub_time = 0
	editor.transport = {}
	editor_update_labels()
	editor_update_play_button()
}

render_two_clips :: proc() {
	render_clear_editor()
	_ = model.timeline_add_source(&editor.timeline, "C:/media/intro.mp4", 4, 1920, 1080, 30, true)
	_ = model.timeline_add_source(&editor.timeline, "C:/media/outro.mp4", 3, 1280, 720, 30, false)
	_ = model.timeline_add_clip(&editor.timeline, 0, 0, 4, 1, "Intro")
	_ = model.timeline_add_clip(&editor.timeline, 1, 0.5, 3, 1, "Outro")
	editor.selected = 0
	editor.active_clip = 0
	editor.playhead = 2
	editor.view_start = 0
	editor.view_seconds = model.timeline_duration(&editor.timeline)
	editor_refresh_speed()
	editor_update_labels()
}

render_zoom :: proc() {
	editor.selected = 1
	editor.playhead = 2.5
	editor.view_start = 1
	editor.view_seconds = 2.5
	editor_refresh_speed()
	editor_update_labels()
}

render_trim :: proc() {
	editor.selected = 0
	editor.trim = editor_state.trim_begin(0, false, 4, editor.timeline.clips[0])
	update := editor_state.trim_update(&editor.trim, &editor.timeline, 3.6)
	editor.playhead = update.playhead
	editor.view_start = 0
	editor.view_seconds = model.timeline_duration(&editor.timeline)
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
	render_trim()
	render_scene("trim", "trim_pct", "trim_max_delta")
	editor.trim = {}
	model.timeline_clear(&editor.timeline)
	harness.test_end()
}
