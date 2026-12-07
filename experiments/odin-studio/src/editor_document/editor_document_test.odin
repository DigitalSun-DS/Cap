package editor_document

import "core:testing"
import "core:time"

import "../editor_core"
import "../editor_state"
import "../effect"
import "../export"
import "../model"

Event :: enum u8 {
	Pause,
	Invalidate,
}

Recorder :: struct {
	events: [dynamic]Event,
}

record_pause :: proc(data: rawptr) {
	recorder := cast(^Recorder)data
	append(&recorder.events, Event.Pause)
}

record_invalidate :: proc(data: rawptr) {
	recorder := cast(^Recorder)data
	append(&recorder.events, Event.Invalidate)
}

ports_for :: proc(recorder: ^Recorder) -> Ports {
	return Ports {
		data = recorder,
		pause = record_pause,
		invalidate = record_invalidate,
	}
}

count_events :: proc(recorder: ^Recorder, kind: Event) -> int {
	total := 0
	for event in recorder.events {
		if event == kind {
			total += 1
		}
	}
	return total
}

expect_near :: proc(t: ^testing.T, actual, expected: f64, label: string) {
	testing.expectf(t, abs(actual - expected) < 1e-9, "%s: got %v, want %v", label, actual, expected)
}

make_timeline :: proc() -> model.Timeline {
	timeline: model.Timeline
	_ = model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	program := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(program, 0, 0, 3, 1)
	upper := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(upper, 0, 0.5, 2.5, 1)
	audio := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Audio))
	_ = model.track_add_clip(audio, 0, 0, 3, 1)
	return timeline
}

make_document :: proc() -> Document {
	doc: Document
	init(&doc)
	timeline := make_timeline()
	adopt_timeline(&doc, &timeline)
	return doc
}

@(test)
test_document_sequence_edit_undo_and_export :: proc(t: ^testing.T) {
	doc := make_document()
	defer clear(&doc)

	testing.expect_value(t, doc.track, 0)
	testing.expect_value(t, doc.selected_track, 0)
	testing.expect_value(t, doc.selected, 0)
	testing.expect_value(t, doc.active_clip, 0)
	testing.expect_value(t, doc.active_source, 0)
	testing.expect_value(t, doc.zoom_selected, NO_SELECTION)
	testing.expect_value(t, len(doc.undo.items), 0)
	testing.expect_value(t, len(doc.redo.items), 0)

	recorder: Recorder
	defer delete(recorder.events)
	ports := ports_for(&recorder)

	doc.playhead = 1
	res := add_zoom(&doc, ports)
	testing.expect(t, res.changed, "adding a zoom region changes the document")
	testing.expect(t, !res.empty, "a zoom edit keeps clips")
	testing.expect_value(t, res.message, "Zoom region added")
	testing.expect_value(t, len(doc.timeline.zoom_regions), 1)
	testing.expect_value(t, doc.zoom_selected, 0)
	testing.expect_value(t, len(doc.undo.items), 1)
	testing.expect_value(t, len(recorder.events), 2)
	testing.expect_value(t, recorder.events[0], Event.Pause)
	testing.expect_value(t, recorder.events[1], Event.Invalidate)

	res = split(&doc, ports)
	testing.expect(t, res.changed, "splitting changes the document")
	testing.expect_value(t, res.message, "")
	testing.expect_value(t, len(doc.timeline.tracks[0].clips), 2)
	testing.expect_value(t, doc.selected, 1)
	testing.expect_value(t, doc.active_clip, 1)
	testing.expect_value(t, len(doc.redo.items), 0)
	testing.expect_value(t, len(doc.undo.items), 2)
	testing.expect_value(t, recorder.events[2], Event.Pause)
	testing.expect_value(t, recorder.events[3], Event.Invalidate)

	res = undo(&doc, ports)
	testing.expect(t, res.changed, "undo changes the document")
	testing.expect_value(t, res.message, "Undo")
	testing.expect_value(t, len(doc.timeline.tracks[0].clips), 1)
	testing.expect_value(t, len(doc.timeline.zoom_regions), 1)
	testing.expect(t, doc.dirty, "undo marks the document dirty")

	res = redo(&doc, ports)
	testing.expect(t, res.changed, "redo changes the document")
	testing.expect_value(t, res.message, "Redo")
	testing.expect_value(t, len(doc.timeline.tracks[0].clips), 2)

	expect_near(t, seek(&doc, 99), 3, "a seek past the duration clamps")
	expect_near(t, doc.playhead, 3, "the document playhead follows the clamp")
	expect_near(t, seek(&doc, -5), 0, "a negative seek clamps to zero")

	track := track(&doc)
	plan := editor_state.tick_plan(
		track,
		doc.timeline.sources[:],
		editor_state.Transport{playing = true},
		editor_state.Tick_Input {
			has_video = true,
			active_clip = doc.active_clip,
			playhead = doc.playhead,
		},
		time.now(),
	)
	expect_near(t, plan.clip_start, 0, "the playing plan starts at the first clip")
	expect_near(t, plan.clip_end, 1, "the playing plan ends at the split")

	render, ok := export.plan_build(&doc.timeline)
	defer export.plan_destroy(&render)
	testing.expect(t, ok, "the edited timeline builds an export plan")
	testing.expect(t, len(render.segments) > 0, "the plan holds program segments")
	testing.expect(t, len(render.layers) > 0, "the plan holds the upper media layer")
	testing.expect(t, len(render.audio) > 0, "the plan holds the audio clip")
}

@(test)
test_selection_is_exclusive_between_clip_and_zoom :: proc(t: ^testing.T) {
	doc := make_document()
	defer clear(&doc)

	recorder: Recorder
	defer delete(recorder.events)
	ports := ports_for(&recorder)

	doc.playhead = 1
	res := add_zoom(&doc, ports)
	testing.expect(t, res.changed, "adding a zoom region changes the document")
	testing.expect_value(t, doc.zoom_selected, 0)
	testing.expect_value(t, doc.selected, NO_SELECTION)

	select_clip(&doc, 0)
	testing.expect_value(t, doc.selected, 0)
	testing.expect_value(t, doc.zoom_selected, NO_SELECTION)

	select_zoom(&doc, 0)
	testing.expect_value(t, doc.zoom_selected, 0)
	testing.expect_value(t, doc.selected, NO_SELECTION)
}

@(test)
test_rejected_split_drops_the_snapshot_and_preserves_redo :: proc(t: ^testing.T) {
	doc := make_document()
	defer clear(&doc)

	recorder: Recorder
	defer delete(recorder.events)
	ports := ports_for(&recorder)

	doc.playhead = 1
	_ = split(&doc, ports)
	_ = undo(&doc, ports)
	testing.expect_value(t, len(doc.undo.items), 0)
	testing.expect_value(t, len(doc.redo.items), 1)
	invalidates := count_events(&recorder, .Invalidate)

	doc.playhead = 0
	res := split(&doc, ports)
	testing.expect(t, !res.changed, "a split outside a clip is rejected")
	testing.expect_value(t, res.message, "Split needs the playhead inside a clip")
	testing.expect_value(t, len(doc.undo.items), 0)
	testing.expect_value(t, len(doc.redo.items), 1)
	testing.expect_value(t, len(doc.timeline.tracks[0].clips), 1)
	testing.expect_value(t, count_events(&recorder, .Invalidate), invalidates)
}

@(test)
test_commit_clears_redo_and_adopting_self_is_safe :: proc(t: ^testing.T) {
	doc := make_document()
	defer clear(&doc)

	recorder: Recorder
	defer delete(recorder.events)
	ports := ports_for(&recorder)

	doc.playhead = 1
	_ = split(&doc, ports)
	_ = undo(&doc, ports)
	testing.expect_value(t, len(doc.redo.items), 1)

	doc.playhead = 0.5
	res := add_zoom(&doc, ports)
	testing.expect(t, res.changed, "a committing edit changes the document")
	testing.expect_value(t, len(doc.redo.items), 0)
	testing.expect_value(t, len(doc.undo.items), 1)
	testing.expect(t, !redo(&doc, ports).changed, "redo is gone after a commit")

	clips := clip_count(&doc)
	load := adopt_timeline(&doc, &doc.timeline)
	testing.expect_value(t, clip_count(&doc), clips)
	testing.expect_value(t, load.track, doc.track)
	testing.expect_value(t, len(doc.undo.items), 1)
}

@(test)
test_locked_track_rejects_clip_edits :: proc(t: ^testing.T) {
	doc := make_document()
	defer clear(&doc)

	recorder: Recorder
	defer delete(recorder.events)
	ports := ports_for(&recorder)

	res := set_track_locked(&doc, 0, ports)
	testing.expect(t, res.changed, "locking a track changes the document")
	testing.expect_value(t, res.message, "Track locked")
	testing.expect(t, doc.timeline.tracks[0].locked, "the track is locked")
	depth := len(doc.undo.items)
	invalidates := count_events(&recorder, .Invalidate)

	doc.playhead = 1
	res = split(&doc, ports)
	testing.expect(t, !res.changed, "a locked track rejects a split")
	testing.expect_value(t, res.message, editor_core.LOCKED_MESSAGE)

	res = delete_selected(&doc, ports)
	testing.expect(t, !res.changed, "a locked track rejects a delete")
	testing.expect_value(t, res.message, editor_core.LOCKED_MESSAGE)

	res = set_speed(&doc, 2, ports)
	testing.expect(t, !res.changed, "a locked track rejects a speed change")
	testing.expect_value(t, res.message, editor_core.LOCKED_MESSAGE)

	testing.expect_value(t, len(doc.undo.items), depth)
	testing.expect_value(t, count_events(&recorder, .Invalidate), invalidates)
}

@(test)
test_delete_and_undo_restore_the_clip :: proc(t: ^testing.T) {
	doc := make_document()
	defer clear(&doc)

	recorder: Recorder
	defer delete(recorder.events)
	ports := ports_for(&recorder)

	res := delete_selected(&doc, ports)
	testing.expect(t, res.changed, "deleting the selected clip changes the document")
	testing.expect_value(t, res.message, "Clip deleted")
	testing.expect_value(t, clip_count(&doc), 2)
	testing.expect_value(t, len(doc.timeline.tracks[0].clips), 0)
	testing.expect_value(t, doc.selected, NO_SELECTION)
	testing.expect_value(t, doc.active_clip, NO_SELECTION)
	testing.expect_value(t, len(doc.undo.items), 1)
	testing.expect_value(t, len(doc.redo.items), 0)
	testing.expect(t, doc.dirty, "a delete marks the document dirty")

	res = undo(&doc, ports)
	testing.expect(t, res.changed, "undo restores the deleted clip")
	testing.expect_value(t, res.message, "Undo")
	testing.expect_value(t, clip_count(&doc), 3)
	testing.expect_value(t, len(doc.redo.items), 1)
}

@(test)
test_move_clip_between_tracks_and_undo :: proc(t: ^testing.T) {
	doc := make_document()
	defer clear(&doc)

	recorder: Recorder
	defer delete(recorder.events)
	ports := ports_for(&recorder)

	res := move_clip(&doc, 1, 0, 1, 0, ports)
	testing.expect(t, !res.changed, "moving a clip onto itself is unchanged")
	testing.expect_value(t, res.message, "")

	res = move_clip(&doc, 0, 0, 1, 1, ports)
	testing.expect(t, res.changed, "moving a clip to another track changes the document")
	testing.expect_value(t, res.message, "Clip moved")
	testing.expect_value(t, doc.track, 1)
	testing.expect_value(t, doc.selected_track, 1)
	testing.expect_value(t, doc.selected, 1)
	testing.expect_value(t, doc.active_clip, 1)
	testing.expect_value(t, doc.active_source, 0)
	testing.expect_value(t, len(doc.timeline.tracks[0].clips), 0)
	testing.expect_value(t, len(doc.timeline.tracks[1].clips), 2)

	res = undo(&doc, ports)
	testing.expect(t, res.changed, "undo restores the clip move")
	testing.expect_value(t, len(doc.timeline.tracks[0].clips), 1)
	testing.expect_value(t, len(doc.timeline.tracks[1].clips), 1)
}

@(test)
test_replace_timeline_clears_history_and_regions :: proc(t: ^testing.T) {
	doc := make_document()
	defer clear(&doc)

	recorder: Recorder
	defer delete(recorder.events)
	ports := ports_for(&recorder)

	doc.playhead = 1
	_ = add_zoom(&doc, ports)
	testing.expect_value(t, len(doc.undo.items), 1)
	testing.expect_value(t, len(doc.timeline.zoom_regions), 1)

	doc.dirty = true
	timeline := make_timeline()
	load := adopt_timeline(&doc, &timeline)
	testing.expect_value(t, len(timeline.sources), 0)
	testing.expect_value(t, len(timeline.tracks), 0)
	testing.expect_value(t, len(doc.undo.items), 0)
	testing.expect_value(t, len(doc.redo.items), 0)
	testing.expect_value(t, len(doc.timeline.zoom_regions), 0)
	testing.expect_value(t, doc.zoom_selected, NO_SELECTION)
	testing.expect(t, doc.dirty, "replace_timeline leaves dirty to the app")
	testing.expect_value(t, load.active_source, 0)
	testing.expect(t, !load.waiting_duration, "a probed source does not wait for a duration")
	testing.expect_value(t, doc.active_source, load.active_source)
	testing.expect_value(t, doc.track, load.track)
	testing.expect_value(t, doc.selected_track, load.track)
	testing.expect_value(t, doc.selected, load.selected)
	testing.expect_value(t, doc.active_clip, load.active_clip)
	expect_near(t, doc.playhead, load.playhead, "the load playhead is applied")
}

@(test)
test_clear_is_double_call_safe :: proc(t: ^testing.T) {
	doc := make_document()
	recorder: Recorder
	defer delete(recorder.events)
	_ = add_zoom(&doc, ports_for(&recorder))

	clear(&doc)
	testing.expect_value(t, clip_count(&doc), 0)
	testing.expect_value(t, len(doc.timeline.tracks), 0)
	testing.expect_value(t, len(doc.timeline.sources), 0)
	testing.expect_value(t, len(doc.undo.items), 0)
	testing.expect_value(t, len(doc.redo.items), 0)
	testing.expect_value(t, doc.selected, NO_SELECTION)
	testing.expect_value(t, doc.active_source, NO_SELECTION)
	testing.expect_value(t, doc.zoom_selected, NO_SELECTION)
	testing.expect(t, !doc.dirty, "clear resets dirty")

	clear(&doc)
	testing.expect_value(t, clip_count(&doc), 0)
}

@(test)
test_attribute_target_precedence_and_stale_indices :: proc(t: ^testing.T) {
	doc := make_document()
	defer clear(&doc)

	testing.expect_value(t, attribute_target(&doc), Attribute_Target.None)

	doc.selected = 0
	testing.expect_value(t, attribute_target(&doc), Attribute_Target.None)

	testing.expect(t, model.clip_effect_add(&doc.timeline.tracks[0].clips[0], .Grade))
	testing.expect_value(t, attribute_target(&doc), Attribute_Target.Clip_Effect)

	doc.playhead = 1
	recorder: Recorder
	defer delete(recorder.events)
	_ = add_zoom(&doc, ports_for(&recorder))
	testing.expect_value(t, attribute_target(&doc), Attribute_Target.Zoom)

	doc.zoom_selected = 5
	doc.selected = 0
	testing.expect_value(t, attribute_target(&doc), Attribute_Target.Clip_Effect)

	doc.selected = 99
	testing.expect_value(t, attribute_target(&doc), Attribute_Target.None)

	doc.selected = 0
	doc.track = 99
	testing.expect_value(t, attribute_target(&doc), Attribute_Target.None)
}

@(test)
test_attribute_zoom_edits_coalesce_and_undo :: proc(t: ^testing.T) {
	doc := make_document()
	defer clear(&doc)

	recorder: Recorder
	defer delete(recorder.events)
	ports := ports_for(&recorder)

	doc.playhead = 1
	_ = add_zoom(&doc, ports)
	depth := len(doc.undo.items)

	res := set_zoom_amount(&doc, 3.5, ports)
	testing.expect(t, res.changed, "the amount edit changes the document")
	testing.expect_value(t, doc.timeline.zoom_regions[0].amount, 3.5)
	res = set_zoom_amount(&doc, 4, ports)
	testing.expect(t, res.changed, "a second amount edit changes the document")
	testing.expect_value(t, len(doc.undo.items), depth + 1)

	res = set_zoom_instant(&doc, true, ports)
	testing.expect(t, res.changed, "the instant edit changes the document")
	testing.expect(t, doc.timeline.zoom_regions[0].instant, "the region is instant")
	testing.expect_value(t, len(doc.undo.items), depth + 2)

	res = set_zoom_start(&doc, 0.25, ports)
	testing.expect(t, res.changed, "the start edit changes the document")
	expect_near(t, doc.timeline.zoom_regions[0].start, 0.25, "the region start moves")

	res = set_zoom_end(&doc, 2, ports)
	testing.expect(t, res.changed, "the end edit changes the document")
	expect_near(t, doc.timeline.zoom_regions[0].end, 2, "the region end moves")

	res = undo(&doc, ports)
	testing.expect(t, res.changed, "undo restores the end")
	testing.expect(t, doc.timeline.zoom_regions[0].end != 2, "the end no longer matches the edit")
}

@(test)
test_zoom_edits_keep_regions_separate :: proc(t: ^testing.T) {
	doc := make_document()
	defer clear(&doc)

	recorder: Recorder
	defer delete(recorder.events)
	ports := ports_for(&recorder)

	doc.playhead = 0.5
	_ = add_zoom(&doc, ports)
	doc.playhead = 2.5
	_ = add_zoom(&doc, ports)
	testing.expect_value(t, len(doc.timeline.zoom_regions), 2)
	expect_near(t, doc.timeline.zoom_regions[0].end, 2, "the first region ends before the second")
	expect_near(t, doc.timeline.zoom_regions[1].start, 2, "the second region starts after the first")

	doc.zoom_selected = 1
	_ = set_zoom_start(&doc, 1.5, ports)
	expect_near(t, doc.timeline.zoom_regions[1].start, 2, "the start stops at the neighbour")
	testing.expect(
		t,
		doc.timeline.zoom_regions[1].end > doc.timeline.zoom_regions[1].start,
		"the span stays positive",
	)

	doc.zoom_selected = 0
	_ = set_zoom_end(&doc, 0.5, ports)
	expect_near(t, doc.timeline.zoom_regions[0].end, 0.5, "the end moves inside its own gap")
}

@(test)
test_attribute_clip_effect_edits_and_undo :: proc(t: ^testing.T) {
	doc := make_document()
	defer clear(&doc)

	recorder: Recorder
	defer delete(recorder.events)
	ports := ports_for(&recorder)

	res := add_clip_effect(&doc, ports)
	testing.expect(t, res.changed, "adding a grade changes the document")
	testing.expect_value(t, res.message, "Grade added")
	testing.expect(t, doc.timeline.tracks[0].clips[0].effect.id == .Grade, "the clip has a grade")
	testing.expect_value(t, attribute_target(&doc), Attribute_Target.Clip_Effect)

	res = set_clip_effect_param(&doc, effect.GRADE_EXPOSURE_PARAM, 1.5, ports)
	testing.expect(t, res.changed, "the exposure edit changes the document")
	testing.expect_value(t, doc.timeline.tracks[0].clips[0].effect.params[effect.GRADE_EXPOSURE_PARAM], 1.5)

	res = set_clip_effect_param(&doc, effect.GRADE_CONTRAST_PARAM, 100, ports)
	testing.expect(t, res.changed, "an out-of-range contrast still resolves")
	testing.expect_value(
		t,
		doc.timeline.tracks[0].clips[0].effect.params[effect.GRADE_CONTRAST_PARAM],
		effect.GRADE_CONTRAST_LIMIT,
	)

	res = remove_clip_effect(&doc, ports)
	testing.expect(t, res.changed, "removing the grade changes the document")
	testing.expect(t, doc.timeline.tracks[0].clips[0].effect.id == .None, "the clip has no effect")
	testing.expect_value(t, attribute_target(&doc), Attribute_Target.None)

	res = undo(&doc, ports)
	testing.expect(t, res.changed, "undo restores the grade")
	testing.expect(t, doc.timeline.tracks[0].clips[0].effect.id == .Grade, "the grade is back")
}

@(test)
test_track_mutations_and_guards :: proc(t: ^testing.T) {
	doc := make_document()
	defer clear(&doc)

	recorder: Recorder
	defer delete(recorder.events)
	ports := ports_for(&recorder)

	res := set_track_muted(&doc, 0, ports)
	testing.expect(t, !res.changed, "a media track cannot be muted")
	testing.expect_value(t, res.message, "")

	res = set_track_hidden(&doc, 2, ports)
	testing.expect(t, !res.changed, "an audio track cannot be hidden")
	testing.expect_value(t, res.message, "")

	res = add_track(&doc, .Audio, ports)
	testing.expect(t, res.changed, "adding a track changes the document")
	testing.expect_value(t, res.message, "Audio track added")
	testing.expect_value(t, doc.selected_track, 3)
	testing.expect_value(t, len(doc.timeline.tracks), 4)
	testing.expect_value(t, len(doc.undo.items), 1)

	res = set_track_muted(&doc, 3, ports)
	testing.expect(t, res.changed, "muting an audio track changes the document")
	testing.expect_value(t, res.message, "Track muted")
	testing.expect(t, doc.timeline.tracks[3].muted, "the audio track is muted")

	res = cycle_track_gain(&doc, 3, ports)
	testing.expect(t, res.changed, "cycling gain changes the document")
	testing.expect_value(t, res.message, "Track gain 1.50x")
	expect_near(t, f64(doc.timeline.tracks[3].gain), 1.5, "the gain advances to the next preset")

	res = move_track(&doc, 3, 2, ports)
	testing.expect(t, res.changed, "moving a track changes the document")
	testing.expect_value(t, res.message, "Track moved")
	testing.expect_value(t, doc.selected_track, 2)
	testing.expect_value(t, doc.track, 0)

	res = move_track(&doc, 2, 2, ports)
	testing.expect(t, !res.changed, "moving a track onto itself is unchanged")
	testing.expect_value(t, res.message, "")

	res = remove_track(&doc, 2, ports)
	testing.expect(t, res.changed, "removing a track changes the document")
	testing.expect_value(t, res.message, "Track removed")
	testing.expect_value(t, len(doc.timeline.tracks), 3)
	testing.expect_value(t, doc.selected, NO_SELECTION)
	testing.expect_value(t, doc.active_clip, 0)

	depth := len(doc.undo.items)
	res = remove_track(&doc, 9, ports)
	testing.expect(t, !res.changed, "removing a missing track is rejected")
	testing.expect_value(t, res.message, "No track to remove")
	testing.expect_value(t, len(doc.undo.items), depth)
}

@(test)
test_transition_edit_add_set_remove_and_undo :: proc(t: ^testing.T) {
	doc := make_document()
	defer clear(&doc)

	recorder: Recorder
	defer delete(recorder.events)
	ports := ports_for(&recorder)

	res := add_clip_transition(&doc, ports)
	testing.expect(t, res.changed, "adding a transition changes the document")
	testing.expect_value(t, res.message, "Transition added")
	testing.expect(t, doc.timeline.tracks[0].clips[0].transition.id == .Crossfade, "the clip has a crossfade")
	testing.expect_value(t, attribute_target(&doc), Attribute_Target.Clip_Transition)

	res = set_clip_transition_param(&doc, effect.CROSSFADE_DURATION_PARAM, 1.5, ports)
	testing.expect(t, res.changed, "the duration edit changes the document")
	testing.expect_value(
		t,
		doc.timeline.tracks[0].clips[0].transition.params[effect.CROSSFADE_DURATION_PARAM],
		1.5,
	)

	res = set_clip_transition_param(&doc, effect.CROSSFADE_DURATION_PARAM, 100, ports)
	testing.expect(t, res.changed, "an out-of-range duration still resolves")
	testing.expect_value(
		t,
		doc.timeline.tracks[0].clips[0].transition.params[effect.CROSSFADE_DURATION_PARAM],
		effect.CROSSFADE_DURATION_MAX,
	)

	res = remove_clip_transition(&doc, ports)
	testing.expect(t, res.changed, "removing the transition changes the document")
	testing.expect(t, doc.timeline.tracks[0].clips[0].transition.id == .None, "the transition is gone")
	testing.expect_value(t, attribute_target(&doc), Attribute_Target.None)

	res = undo(&doc, ports)
	testing.expect(t, res.changed, "undo restores the transition")
	testing.expect(t, doc.timeline.tracks[0].clips[0].transition.id == .Crossfade, "the transition is back")
}

@(test)
test_camera_edit_add_set_remove_and_undo :: proc(t: ^testing.T) {
	doc := make_document()
	defer clear(&doc)

	recorder: Recorder
	defer delete(recorder.events)
	ports := ports_for(&recorder)

	res := add_clip_camera(&doc, ports)
	testing.expect(t, res.changed, "adding a camera changes the document")
	testing.expect_value(t, res.message, "Camera added")
	testing.expect(t, doc.timeline.tracks[0].clips[0].camera.id == .Camera, "the clip has a camera")
	testing.expect_value(t, attribute_target(&doc), Attribute_Target.Clip_Camera)

	res = set_clip_camera_param(&doc, effect.CAMERA_ZOOM_START_PARAM, 4, ports)
	testing.expect(t, res.changed, "the zoom edit changes the document")
	testing.expect_value(
		t,
		doc.timeline.tracks[0].clips[0].camera.params[effect.CAMERA_ZOOM_START_PARAM],
		4,
	)

	res = set_clip_camera_param(&doc, effect.CAMERA_ZOOM_START_PARAM, 100, ports)
	testing.expect(t, res.changed, "an out-of-range zoom still resolves")
	testing.expect_value(
		t,
		doc.timeline.tracks[0].clips[0].camera.params[effect.CAMERA_ZOOM_START_PARAM],
		effect.CAMERA_ZOOM_MAX,
	)

	res = set_clip_camera_param(&doc, effect.CAMERA_CENTRE_X_PARAM, 2, ports)
	testing.expect(t, res.changed, "the centre edit changes the document")
	testing.expect_value(
		t,
		doc.timeline.tracks[0].clips[0].camera.params[effect.CAMERA_CENTRE_X_PARAM],
		effect.CAMERA_CENTRE_MAX,
	)

	res = remove_clip_camera(&doc, ports)
	testing.expect(t, res.changed, "removing the camera changes the document")
	testing.expect(t, doc.timeline.tracks[0].clips[0].camera.id == .None, "the camera is gone")
	testing.expect_value(t, attribute_target(&doc), Attribute_Target.None)

	res = undo(&doc, ports)
	testing.expect(t, res.changed, "undo restores the camera")
	testing.expect(t, doc.timeline.tracks[0].clips[0].camera.id == .Camera, "the camera is back")
}

@(test)
test_attribute_slots_use_distinct_undo_keys :: proc(t: ^testing.T) {
	doc := make_document()
	defer clear(&doc)

	recorder: Recorder
	defer delete(recorder.events)
	ports := ports_for(&recorder)

	res := add_clip_effect(&doc, ports)
	testing.expect(t, res.changed, "adding a grade changes the document")
	res = add_clip_transition(&doc, ports)
	testing.expect(t, res.changed, "adding a transition changes the document")
	depth := len(doc.undo.items)

	res = set_clip_effect_param(&doc, effect.GRADE_EXPOSURE_PARAM, 1, ports)
	testing.expect(t, res.changed, "the grade edit changes the document")
	testing.expect_value(t, len(doc.undo.items), depth + 1)

	res = set_clip_transition_param(&doc, effect.CROSSFADE_DURATION_PARAM, 1, ports)
	testing.expect(t, res.changed, "the transition edit changes the document")
	testing.expect_value(t, len(doc.undo.items), depth + 2)

	res = set_clip_camera_param(&doc, effect.CAMERA_ZOOM_END_PARAM, 2, ports)
	testing.expect(t, !res.changed, "a missing camera slot rejects a parameter edit")
	testing.expect_value(t, len(doc.undo.items), depth + 2)
}

@(test)
test_attribute_abort_drops_the_snapshot_and_preserves_redo :: proc(t: ^testing.T) {
	doc := make_document()
	defer clear(&doc)

	recorder: Recorder
	defer delete(recorder.events)
	ports := ports_for(&recorder)

	_ = add_clip_effect(&doc, ports)
	_ = undo(&doc, ports)
	testing.expect_value(t, len(doc.redo.items), 1)
	depth := len(doc.undo.items)

	attribute_begin(&doc, .Clip_Transition, 0, 0)
	testing.expect_value(t, len(doc.undo.items), depth + 1)
	attribute_abort(&doc)
	testing.expect_value(t, len(doc.undo.items), depth)
	testing.expect_value(t, len(doc.redo.items), 1)
}

@(test)
test_clip_slot_rejects_params_outside_the_effect :: proc(t: ^testing.T) {
	doc := make_document()
	defer clear(&doc)

	recorder: Recorder
	defer delete(recorder.events)
	ports := ports_for(&recorder)

	_ = add_clip_transition(&doc, ports)
	depth := len(doc.undo.items)
	res := set_clip_transition_param(&doc, 1, 2, ports)
	testing.expect(t, !res.changed, "a crossfade has no second parameter")
	testing.expect_value(t, len(doc.undo.items), depth)
	testing.expect_value(t, doc.timeline.tracks[0].clips[0].transition.params[1], 0)

	_ = add_clip_camera(&doc, ports)
	res = set_clip_camera_param(&doc, effect.CAMERA_CENTRE_Y_PARAM, 0.25, ports)
	testing.expect(t, res.changed, "the camera's fourth parameter is valid")
	testing.expect_value(
		t,
		doc.timeline.tracks[0].clips[0].camera.params[effect.CAMERA_CENTRE_Y_PARAM],
		0.25,
	)

	_ = add_clip_effect(&doc, ports)
	depth = len(doc.undo.items)
	res = set_clip_effect_param(&doc, 3, 1, ports)
	testing.expect(t, !res.changed, "the grade padding parameter is rejected")
	testing.expect_value(t, len(doc.undo.items), depth)
}

@(test)
test_transition_and_camera_reject_audio_tracks :: proc(t: ^testing.T) {
	doc := make_document()
	defer clear(&doc)

	recorder: Recorder
	defer delete(recorder.events)
	ports := ports_for(&recorder)

	doc.track = 2
	doc.selected = 0
	testing.expect(t, doc.timeline.tracks[2].kind == .Audio, "the selected track is audio")
	depth := len(doc.undo.items)

	res := add_clip_transition(&doc, ports)
	testing.expect(t, !res.changed, "an audio clip cannot have a transition")
	testing.expect_value(t, res.message, "Transition applies to video clips")
	testing.expect(t, doc.timeline.tracks[2].clips[0].transition.id == .None, "no transition was added")

	res = add_clip_camera(&doc, ports)
	testing.expect(t, !res.changed, "an audio clip cannot have a camera")
	testing.expect_value(t, res.message, "Camera applies to video clips")
	testing.expect(t, doc.timeline.tracks[2].clips[0].camera.id == .None, "no camera was added")
	testing.expect_value(t, len(doc.undo.items), depth)
}
