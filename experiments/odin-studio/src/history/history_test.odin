package history

import "core:strings"
import "core:testing"

import "../cursor"
import "../model"

make_timeline :: proc() -> model.Timeline {
	timeline: model.Timeline
	source := model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	track := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(track, source, 0, 5, 1, "first")
	_ = model.track_add_clip(track, source, 5, 9, 2, "second")
	return timeline
}

@(test)
test_snapshot_round_trips_names_and_ranges :: proc(t: ^testing.T) {
	timeline := make_timeline()
	defer model.timeline_clear(&timeline)
	append(&timeline.zoom_regions, model.Zoom_Region{start = 1, end = 2.5, amount = 2.5, instant = true})

	snapshot := take(&timeline)
	defer free(&snapshot)
	testing.expect(t, len(snapshot.timeline.tracks) == 1, "the media track is captured")
	testing.expect(t, len(snapshot.timeline.tracks[0].clips) == 2, "every clip is captured")
	testing.expect(t, len(snapshot.timeline.zoom_regions) == 1, "zoom regions are captured")
	testing.expect(
		t,
		raw_data(snapshot.timeline.tracks[0].clips[0].name) != raw_data(timeline.tracks[0].clips[0].name),
		"the name is cloned, not shared",
	)

	timeline.tracks[0].clips[0].source_out = 1
	timeline.tracks[0].clips[1].source_in = 2
	append(&timeline.zoom_regions, model.Zoom_Region{start = 3, end = 4, amount = 1.5})
	testing.expect(t, snapshot.timeline.tracks[0].clips[0].source_out == 5, "the snapshot does not follow later edits")
	testing.expect(t, snapshot.timeline.tracks[0].clips[1].source_in == 5, "every clip's range is frozen")
	testing.expect(t, snapshot.timeline.tracks[0].clips[1].name == "second", "the snapshot keeps the original name")
	testing.expect(t, len(snapshot.timeline.zoom_regions) == 1, "the snapshot does not follow later regions")

	apply(&snapshot, &timeline)
	testing.expect(t, len(snapshot.timeline.tracks) == 0, "apply consumes the snapshot")
	testing.expect(t, len(timeline.tracks[0].clips) == 2, "apply restores the clips")
	testing.expect(t, timeline.tracks[0].clips[0].source_out == 5, "apply restores the range")
	testing.expect(t, timeline.tracks[0].clips[1].name == "second", "apply restores the name")
	testing.expect(t, timeline.tracks[0].clips[1].speed == 2, "apply restores the speed")
	testing.expect(t, len(timeline.zoom_regions) == 1, "apply restores the zoom regions")
	testing.expect(t, timeline.zoom_regions[0].amount == 2.5, "apply restores the zoom amount")
	testing.expect(t, timeline.zoom_regions[0].instant, "apply restores the instant flag")
}

@(test)
test_snapshot_restores_track_order_and_state :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	source := model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	media := model.timeline_add_track(&timeline, .Media, "Video")
	audio := model.timeline_add_track(&timeline, .Audio, "Music")
	_ = model.track_add_clip(model.timeline_track(&timeline, media), source, 0, 4, 1)
	_ = model.track_add_clip(model.timeline_track(&timeline, audio), source, 1, 3, 1)
	timeline.tracks[media].hidden = false
	timeline.tracks[audio].muted = true
	timeline.tracks[audio].gain = 0.5

	snapshot := take(&timeline)
	defer free(&snapshot)

	timeline.tracks[audio].muted = false
	timeline.tracks[audio].gain = 1
	timeline.tracks[media].hidden = true

	apply(&snapshot, &timeline)
	testing.expect(t, len(timeline.tracks) == 2, "both tracks are restored")
	testing.expect(t, timeline.tracks[1].kind == .Audio, "track kind and order are restored")
	testing.expect(t, timeline.tracks[1].name == "Music", "track names are restored")
	testing.expect(t, timeline.tracks[1].muted, "mute is restored")
	testing.expect(t, timeline.tracks[1].gain == 0.5, "gain is restored")
	testing.expect(t, !timeline.tracks[0].hidden, "hidden is restored")
}

@(test)
test_stack_caps_and_drops_the_oldest :: proc(t: ^testing.T) {
	stack := stack_init(3)
	defer stack_clear(&stack)

	for index in 0 ..< 5 {
		timeline: model.Timeline
		source := model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Absent)
		track := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
		_ = model.track_add_clip(track, source, 0, f64(index + 1), 1)
		stack_push(&stack, take(&timeline))
		model.timeline_clear(&timeline)
	}

	testing.expect(t, len(stack.items) == 3, "the stack is capped")
	testing.expect(t, stack.items[0].timeline.tracks[0].clips[0].source_out == 3, "the oldest snapshot is dropped")
	testing.expect(t, stack.items[2].timeline.tracks[0].clips[0].source_out == 5, "the newest snapshot is kept")
}

@(test)
test_stack_clear_frees_every_snapshot :: proc(t: ^testing.T) {
	stack := stack_init(8)

	timeline := make_timeline()
	defer model.timeline_clear(&timeline)
	stack_push(&stack, take(&timeline))

	stack_clear(&stack)
	testing.expect(t, len(stack.items) == 0, "the stack is empty")
	testing.expect(t, stack.items == nil, "the backing store is released")
	testing.expect(t, stack.limit == 8, "the cap survives a clear")
}

@(test)
test_undo_and_redo_round_trip :: proc(t: ^testing.T) {
	timeline := make_timeline()
	defer model.timeline_clear(&timeline)
	undo_s := stack_init(8)
	redo_s := stack_init(8)
	defer stack_clear(&undo_s)
	defer stack_clear(&redo_s)

	record(&undo_s, &redo_s, &timeline)
	_ = model.track_delete(model.timeline_track(&timeline, 0), 1)
	testing.expect(t, len(timeline.tracks[0].clips) == 1, "the edit removes a clip")

	testing.expect(t, undo(&undo_s, &redo_s, &timeline), "undo returns true")
	testing.expect(t, len(timeline.tracks[0].clips) == 2, "undo restores the clip")
	testing.expect(t, len(undo_s.items) == 0, "undo consumes the snapshot")
	testing.expect(t, len(redo_s.items) == 1, "undo records the current state")

	testing.expect(t, redo(&undo_s, &redo_s, &timeline), "redo returns true")
	testing.expect(t, len(timeline.tracks[0].clips) == 1, "redo reapplies the edit")
	testing.expect(t, len(redo_s.items) == 0, "redo consumes the snapshot")
	testing.expect(t, len(undo_s.items) == 1, "redo restores an undo entry")
}

@(test)
test_record_clears_the_redo_stack :: proc(t: ^testing.T) {
	timeline := make_timeline()
	defer model.timeline_clear(&timeline)
	undo_s := stack_init(8)
	redo_s := stack_init(8)
	defer stack_clear(&undo_s)
	defer stack_clear(&redo_s)

	record(&undo_s, &redo_s, &timeline)
	_ = model.track_delete(model.timeline_track(&timeline, 0), 1)
	testing.expect(t, undo(&undo_s, &redo_s, &timeline), "undo succeeds")
	testing.expect(t, len(redo_s.items) == 1, "redo holds the undone edit")

	record(&undo_s, &redo_s, &timeline)
	testing.expect(t, len(redo_s.items) == 0, "a new edit clears the redo history")
}

@(test)
test_undo_and_redo_report_an_empty_stack :: proc(t: ^testing.T) {
	timeline := make_timeline()
	defer model.timeline_clear(&timeline)
	undo_s := stack_init(8)
	redo_s := stack_init(8)
	defer stack_clear(&undo_s)
	defer stack_clear(&redo_s)

	testing.expect(t, !undo(&undo_s, &redo_s, &timeline), "undo on an empty stack fails")
	testing.expect(t, !redo(&undo_s, &redo_s, &timeline), "redo on an empty stack fails")
	testing.expect(t, len(timeline.tracks[0].clips) == 2, "a failed step leaves the timeline alone")
}

@(test)
test_stack_drop_discards_the_newest_snapshot :: proc(t: ^testing.T) {
	timeline := make_timeline()
	defer model.timeline_clear(&timeline)
	undo_s := stack_init(8)
	redo_s := stack_init(8)
	defer stack_clear(&undo_s)
	defer stack_clear(&redo_s)

	record(&undo_s, &redo_s, &timeline)
	testing.expect(t, len(undo_s.items) == 1, "the snapshot is recorded")
	stack_drop(&undo_s)
	testing.expect(t, len(undo_s.items) == 0, "the snapshot is dropped")
	stack_drop(&undo_s)
	testing.expect(t, len(undo_s.items) == 0, "dropping an empty stack is a no-op")
}

@(test)
test_push_undo_defers_the_redo_clear_to_commit :: proc(t: ^testing.T) {
	timeline := make_timeline()
	defer model.timeline_clear(&timeline)
	undo_s := stack_init(8)
	redo_s := stack_init(8)
	defer stack_clear(&undo_s)
	defer stack_clear(&redo_s)

	record(&undo_s, &redo_s, &timeline)
	_ = model.track_delete(model.timeline_track(&timeline, 0), 1)
	testing.expect(t, undo(&undo_s, &redo_s, &timeline), "undo succeeds")
	testing.expect(t, len(redo_s.items) == 1, "redo holds the undone edit")

	push_undo(&undo_s, &timeline)
	testing.expect(t, len(undo_s.items) == 1, "the pending edit is pushed")
	testing.expect(t, len(redo_s.items) == 1, "a pending edit keeps redo")

	clear_redo(&redo_s)
	testing.expect(t, len(redo_s.items) == 0, "a committed edit clears redo")
	testing.expect(t, len(undo_s.items) == 1, "the pending snapshot survives the commit")
}

@(test)
test_commit_pushes_the_snapshot_and_clears_redo :: proc(t: ^testing.T) {
	timeline := make_timeline()
	defer model.timeline_clear(&timeline)
	undo_s := stack_init(8)
	redo_s := stack_init(8)
	defer stack_clear(&undo_s)
	defer stack_clear(&redo_s)

	record(&undo_s, &redo_s, &timeline)
	_ = model.track_delete(model.timeline_track(&timeline, 0), 1)
	testing.expect(t, undo(&undo_s, &redo_s, &timeline), "undo succeeds")
	testing.expect(t, len(redo_s.items) == 1, "redo holds the undone edit")

	commit(&undo_s, &redo_s, &timeline)
	testing.expect(t, len(undo_s.items) == 1, "the commit pushes the snapshot")
	testing.expect(t, len(redo_s.items) == 0, "the commit clears redo")
}

@(test)
test_abandoned_snapshot_keeps_redo :: proc(t: ^testing.T) {
	timeline := make_timeline()
	defer model.timeline_clear(&timeline)
	undo_s := stack_init(8)
	redo_s := stack_init(8)
	defer stack_clear(&undo_s)
	defer stack_clear(&redo_s)

	record(&undo_s, &redo_s, &timeline)
	_ = model.track_delete(model.timeline_track(&timeline, 0), 1)
	testing.expect(t, undo(&undo_s, &redo_s, &timeline), "undo succeeds")

	push_undo(&undo_s, &timeline)
	stack_drop(&undo_s)
	testing.expect(t, len(undo_s.items) == 0, "the abandoned snapshot is dropped")
	testing.expect(t, len(redo_s.items) == 1, "dropping a pending edit keeps redo")
}

@(test)
test_snapshot_round_trips_the_whole_document :: proc(t: ^testing.T) {
	timeline := make_timeline()
	defer model.timeline_clear(&timeline)

	source := &timeline.sources[0]
	source.mic.path = strings.clone("mic.wav")
	source.mic.duration = 7
	source.mic.start = 1.5
	source.mic.gain = 0.5
	source.system.path = strings.clone("system.wav")
	source.system.duration = 8
	source.system.start = 0.75
	source.system.gain = 0.25
	append(&source.cursor.samples, cursor.Sample{time = 0.25, x = 0.1, y = 0.2})
	append(&source.cursor.samples, cursor.Sample{time = 0.5, x = 0.3, y = 0.4})
	append(&source.cursor.clicks, cursor.Click{time = 0.3, button = .Left})
	append(&timeline.zoom_regions, model.Zoom_Region{start = 1, end = 2.5, amount = 2.5, instant = true})

	media := &timeline.tracks[0]
	media.muted = true
	media.hidden = true
	media.locked = true
	media.gain = 0.75

	snapshot := take(&timeline)
	defer free(&snapshot)

	testing.expect(t, len(snapshot.timeline.sources) == 1, "the source is captured")
	testing.expect(t, snapshot.timeline.sources[0].mic.path == "mic.wav", "mic metadata is captured")
	testing.expect(t, snapshot.timeline.sources[0].system.path == "system.wav", "system metadata is captured")
	testing.expect(t, len(snapshot.timeline.sources[0].cursor.samples) == 2, "cursor samples are captured")
	testing.expect(t, len(snapshot.timeline.sources[0].cursor.clicks) == 1, "cursor clicks are captured")
	testing.expect(
		t,
		raw_data(snapshot.timeline.sources[0].path) != raw_data(timeline.sources[0].path),
		"the source path is cloned, not shared",
	)
	testing.expect(
		t,
		raw_data(snapshot.timeline.sources[0].cursor.samples) != raw_data(timeline.sources[0].cursor.samples),
		"the cursor track is cloned, not shared",
	)

	delete(source.path)
	source.path = strings.clone("b.mp4")
	delete(source.mic.path)
	source.mic.path = strings.clone("other-mic.wav")
	source.mic.gain = 1
	source.system.duration = 99
	cursor.track_destroy(&source.cursor)
	append(&source.cursor.samples, cursor.Sample{time = 9, x = 0.9, y = 0.9})
	delete(media.name)
	media.name = strings.clone("Renamed")
	media.muted = false
	media.hidden = false
	media.locked = false
	media.gain = 1
	delete(timeline.tracks[0].clips[0].name)
	timeline.tracks[0].clips[0].name = strings.clone("renamed")
	append(
		&timeline.sources,
		model.Timeline_Source{path = strings.clone("extra.mp4"), name = strings.clone("extra.mp4")},
	)

	testing.expect(t, snapshot.timeline.sources[0].path == "a.mp4", "the snapshot freezes the source path")
	testing.expect(t, snapshot.timeline.sources[0].mic.path == "mic.wav", "the snapshot freezes mic metadata")
	testing.expect(t, snapshot.timeline.sources[0].system.duration == 8, "the snapshot freezes system metadata")
	testing.expect(t, snapshot.timeline.sources[0].cursor.samples[0].x == 0.1, "the snapshot freezes cursor samples")
	testing.expect(t, len(snapshot.timeline.sources[0].cursor.clicks) == 1, "the snapshot freezes cursor clicks")
	testing.expect(t, snapshot.timeline.tracks[0].name == "Video 1", "the snapshot freezes track names")
	testing.expect(t, snapshot.timeline.tracks[0].locked, "the snapshot freezes track flags")
	testing.expect(t, snapshot.timeline.tracks[0].clips[0].name == "first", "the snapshot freezes clip names")

	apply(&snapshot, &timeline)
	testing.expect(t, len(snapshot.timeline.sources) == 0, "apply consumes the snapshot")
	testing.expect(t, len(timeline.sources) == 1, "apply drops the source added after the snapshot")
	testing.expect(t, timeline.sources[0].path == "a.mp4", "apply restores the source path")
	testing.expect(t, timeline.sources[0].mic.path == "mic.wav", "apply restores mic metadata")
	testing.expect(t, timeline.sources[0].mic.gain == 0.5, "apply restores the mic gain")
	testing.expect(t, timeline.sources[0].system.duration == 8, "apply restores system metadata")
	testing.expect(t, timeline.sources[0].system.gain == 0.25, "apply restores the system gain")
	testing.expect(t, len(timeline.sources[0].cursor.samples) == 2, "apply restores the cursor samples")
	testing.expect(t, timeline.sources[0].cursor.samples[1].y == 0.4, "apply restores the sample position")
	testing.expect(t, len(timeline.sources[0].cursor.clicks) == 1, "apply restores the cursor clicks")
	testing.expect(t, timeline.sources[0].cursor.clicks[0].button == .Left, "apply restores the click button")
	testing.expect(t, timeline.tracks[0].name == "Video 1", "apply restores the track name")
	testing.expect(t, timeline.tracks[0].muted, "apply restores mute")
	testing.expect(t, timeline.tracks[0].hidden, "apply restores hide")
	testing.expect(t, timeline.tracks[0].locked, "apply restores lock")
	testing.expect(t, timeline.tracks[0].gain == 0.75, "apply restores the track gain")
	testing.expect(t, timeline.tracks[0].clips[0].name == "first", "apply restores the clip name")
	testing.expect(t, len(timeline.zoom_regions) == 1, "apply restores the zoom regions")
	testing.expect(t, timeline.zoom_regions[0].amount == 2.5, "apply restores the zoom amount")
	testing.expect(t, timeline.zoom_regions[0].instant, "apply restores the zoom instant flag")
}

@(test)
test_free_after_apply_and_live_mutation_does_not_double_free :: proc(t: ^testing.T) {
	timeline := make_timeline()
	defer model.timeline_clear(&timeline)

	timeline.sources[0].mic.path = strings.clone("mic.wav")
	append(&timeline.sources[0].cursor.samples, cursor.Sample{time = 0.25, x = 0.1, y = 0.2})

	applied := take(&timeline)
	pending := take(&timeline)

	apply(&applied, &timeline)
	free(&applied)
	testing.expect(t, len(applied.timeline.sources) == 0, "freeing an applied snapshot is a no-op")

	delete(timeline.sources[0].mic.path)
	timeline.sources[0].mic.path = strings.clone("scratch.wav")
	cursor.track_destroy(&timeline.sources[0].cursor)
	_ = model.track_delete(model.timeline_track(&timeline, 0), 0)

	free(&pending)
	testing.expect(t, len(pending.timeline.sources) == 0, "free releases the snapshot document")
	testing.expect(t, len(timeline.sources) == 1, "freeing the snapshot leaves the live timeline alone")
	testing.expect(t, timeline.sources[0].mic.path == "scratch.wav", "the live timeline keeps its metadata")
	testing.expect(t, len(timeline.sources[0].cursor.samples) == 0, "the live timeline keeps its cursor")
}
