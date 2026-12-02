package editor_core

import "core:testing"

import "../model"

make_media_timeline :: proc(clip_durations: []f64) -> model.Timeline {
	timeline: model.Timeline
	source := model.timeline_add_source(&timeline, "a.mp4", 100, 1920, 1080, 30, .Present)
	track := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	offset := 0.0
	for duration in clip_durations {
		_ = model.track_add_clip(track, source, offset, offset + duration, 1)
		offset += duration
	}
	return timeline
}

media_track :: proc(timeline: ^model.Timeline) -> ^model.Timeline_Track {
	return model.timeline_track(timeline, model.timeline_media_track(timeline))
}

@(test)
test_history_clamp_bounds_selection_and_playhead :: proc(t: ^testing.T) {
	timeline := make_media_timeline([]f64{2, 4, 3})
	defer model.timeline_clear(&timeline)
	track := media_track(&timeline)

	high := history_clamp(track, 99, 99, 99, 9)
	testing.expect_value(t, high.selected, 2)
	testing.expect_value(t, high.active_clip, 2)
	testing.expect_value(t, high.playhead, 9.0)

	low := history_clamp(track, -5, -5, -1, 9)
	testing.expect_value(t, low.selected, -1)
	testing.expect_value(t, low.active_clip, 0)
	testing.expect_value(t, low.playhead, 0.0)

	empty := history_clamp(nil, 5, 5, 5, 9)
	testing.expect_value(t, empty.selected, -1)
	testing.expect_value(t, empty.active_clip, -1)
	testing.expect_value(t, empty.playhead, 5.0)
}

@(test)
test_commit_edit_reports_track_empty_and_clamps_to_program :: proc(t: ^testing.T) {
	timeline := make_media_timeline([]f64{2})
	defer model.timeline_clear(&timeline)
	track := media_track(&timeline)

	empty := commit_edit(nil, 3, 3, 3, 9)
	testing.expect(t, empty.track_empty, "a nil track is empty")
	testing.expect_value(t, empty.clamp.selected, -1)
	testing.expect_value(t, empty.clamp.active_clip, -1)
	testing.expect_value(t, empty.clamp.playhead, 3.0)

	high := commit_edit(track, 3, 3, 10, 9)
	testing.expect(t, !high.track_empty, "a track with a clip is not empty")
	testing.expect_value(t, high.clamp.selected, 0)
	testing.expect_value(t, high.clamp.active_clip, 0)
	testing.expect_value(t, high.clamp.playhead, 9.0)

	low := commit_edit(track, -1, -1, -1, 9)
	testing.expect_value(t, low.clamp.selected, 0)
	testing.expect_value(t, low.clamp.active_clip, 0)
	testing.expect_value(t, low.clamp.playhead, 0.0)
}

@(test)
test_split_guard_rejects_empty_and_edges :: proc(t: ^testing.T) {
	testing.expect_value(t, split_guard(nil, 0), Split_Status.Empty)

	timeline := make_media_timeline([]f64{4})
	defer model.timeline_clear(&timeline)
	track := media_track(&timeline)

	testing.expect_value(t, split_guard(track, 0), Split_Status.Outside)
	testing.expect_value(t, split_guard(track, 4), Split_Status.Outside)
	testing.expect_value(t, split_guard(track, 0.05), Split_Status.Outside)
	testing.expect_value(t, split_guard(track, 3.95), Split_Status.Outside)
	testing.expect_value(t, split_guard(track, 2), Split_Status.Ok)
}

@(test)
test_split_guard_matches_model_split :: proc(t: ^testing.T) {
	points := []f64{-1, 0, 0.05, 0.1, 0.2, 1, 2, 3.9, 4, 5}
	for point in points {
		timeline := make_media_timeline([]f64{4})
		track := media_track(&timeline)
		guard := split_guard(track, point)
		_, split_ok := model.track_split(track, point)
		testing.expect_value(t, guard == .Ok, split_ok)
		model.timeline_clear(&timeline)
	}
}

@(test)
test_delete_guard_and_clamp :: proc(t: ^testing.T) {
	testing.expect_value(t, delete_guard(0, 0, 0), Delete_Status.No_Selection)
	testing.expect_value(t, delete_guard(1, 1, 0), Delete_Status.Last_Clip)
	testing.expect_value(t, delete_guard(1, 2, 0), Delete_Status.Deleted)
	testing.expect_value(t, delete_guard(2, 2, 1), Delete_Status.Deleted)
	testing.expect_value(t, delete_guard(2, 2, -1), Delete_Status.No_Selection)
	testing.expect_value(t, delete_guard(2, 2, 2), Delete_Status.No_Selection)

	clamp := delete_clamp(2, 2, 10, 9)
	testing.expect_value(t, clamp.selected, 1)
	testing.expect_value(t, clamp.active_clip, 1)
	testing.expect_value(t, clamp.playhead, 9.0)

	empty := delete_clamp(0, 0, 10, 9)
	testing.expect_value(t, empty.selected, -1)
	testing.expect_value(t, empty.active_clip, -1)
	testing.expect_value(t, empty.playhead, 9.0)
}

@(test)
test_speed_change_guards_selection_and_noop :: proc(t: ^testing.T) {
	timeline := make_media_timeline([]f64{4})
	defer model.timeline_clear(&timeline)
	track := media_track(&timeline)

	testing.expect_value(t, speed_change(track, -1, 2), Speed_Status.No_Selection)
	testing.expect_value(t, speed_change(track, 5, 2), Speed_Status.No_Selection)
	testing.expect_value(t, speed_change(track, 0, 1.00001), Speed_Status.Unchanged)
	testing.expect_value(t, speed_change(track, 0, 2), Speed_Status.Apply)
}

@(test)
test_history_guard_and_messages :: proc(t: ^testing.T) {
	testing.expect(t, history_empty(0), "an empty stack reports empty")
	testing.expect(t, history_empty(-1), "a negative depth reports empty")
	testing.expect(t, !history_empty(1), "a stack with a snapshot is not empty")
	testing.expect_value(t, history_message(.Undo), "Nothing to undo")
	testing.expect_value(t, history_message(.Redo), "Nothing to redo")
}

@(test)
test_recording_load_state :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	source := model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)

	load := recording_load(&timeline, source, 10)
	testing.expect_value(t, load.track, 0)
	testing.expect_value(t, load.selected, 0)
	testing.expect_value(t, load.active_clip, 0)
	testing.expect_value(t, load.active_source, source)
	testing.expect_value(t, load.playhead, 0.0)
	testing.expect_value(t, load.clip_duration, 10.0)
	testing.expect(t, !load.waiting_duration, "a probed duration is not pending")

	short := recording_load(&timeline, source, 0)
	testing.expect_value(t, short.clip_duration, 1.0)
	testing.expect(t, short.waiting_duration, "a zero duration waits for the probe")

	partial := recording_load(&timeline, source, 0.5)
	testing.expect_value(t, partial.clip_duration, 0.5)

	missing := recording_load(nil, 0, 5)
	testing.expect_value(t, missing.track, 0)
	testing.expect_value(t, missing.clip_duration, 5.0)
}

@(test)
test_project_load_picks_first_media_track :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "audio.wav", 10, 0, 0, 0, .Present)
	video_source := model.timeline_add_source(&timeline, "video.mp4", 10, 1920, 1080, 30, .Present)
	_ = model.timeline_add_track(&timeline, .Audio)
	media := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(media, video_source, 0, 10, 1)

	load := project_load(&timeline)
	testing.expect_value(t, load.track, 1)
	testing.expect_value(t, load.active_source, video_source)
	testing.expect_value(t, load.selected, 0)
	testing.expect_value(t, load.active_clip, 0)
	testing.expect_value(t, load.playhead, 0.0)
	testing.expect(t, !load.waiting_duration, "a probed source is not pending")

	audio_only: model.Timeline
	defer model.timeline_clear(&audio_only)
	_ = model.timeline_add_source(&audio_only, "music.wav", 10, 0, 0, 0, .Present)
	_ = model.timeline_add_track(&audio_only, .Audio)
	empty := project_load(&audio_only)
	testing.expect_value(t, empty.track, 0)
	testing.expect_value(t, empty.active_source, -1)
	testing.expect(t, !empty.waiting_duration, "no active source is not pending")

	pending: model.Timeline
	defer model.timeline_clear(&pending)
	pending_source := model.timeline_add_source(&pending, "later.mp4", 0, 0, 0, 0, .Present)
	pending_media := model.timeline_track(&pending, model.timeline_add_track(&pending, .Media))
	_ = model.track_add_clip(pending_media, pending_source, 0, 1, 1)
	waiting := project_load(&pending)
	testing.expect(t, waiting.waiting_duration, "a zero-duration source waits for the probe")
}

@(test)
test_play_start_restarts_at_the_end :: proc(t: ^testing.T) {
	start, ok := play_start(5, 10, 1)
	testing.expect(t, ok, "a timeline with a clip can play")
	testing.expect_value(t, start, 5.0)

	end, end_ok := play_start(9.995, 10, 1)
	testing.expect(t, end_ok, "the end restarts instead of failing")
	testing.expect_value(t, end, 0.0)

	_, empty_ok := play_start(5, 10, 0)
	testing.expect(t, !empty_ok, "an empty timeline cannot play")

	_, zero_ok := play_start(0, 0, 1)
	testing.expect(t, !zero_ok, "a zero duration cannot play")

	negative, negative_ok := play_start(-1, 10, 1)
	testing.expect(t, negative_ok, "a negative output is clamped")
	testing.expect_value(t, negative, 0.0)
}

@(test)
test_clamp_playhead_and_duration_wait :: proc(t: ^testing.T) {
	testing.expect_value(t, clamp_playhead(-1, 10), 0.0)
	testing.expect_value(t, clamp_playhead(5, 10), 5.0)
	testing.expect_value(t, clamp_playhead(11, 10), 10.0)
	testing.expect(t, waits_for_duration(0), "a zero duration waits")
	testing.expect(t, waits_for_duration(-1), "a negative duration waits")
	testing.expect(t, !waits_for_duration(0.5), "a positive duration is ready")
}

@(test)
test_guard_messages :: proc(t: ^testing.T) {
	testing.expect_value(t, split_message(.Empty), "Split needs the playhead inside a clip")
	testing.expect_value(t, split_message(.Outside), "Split needs the playhead inside a clip")
	testing.expect_value(t, delete_message(.No_Selection), "Select a clip to delete")
	testing.expect_value(t, delete_message(.Last_Clip), "Keep at least one clip in the project")
	testing.expect_value(t, delete_message(.Deleted), "Clip deleted")
	testing.expect_value(t, speed_message(.No_Selection), "Select a clip to change its speed")
	testing.expect_value(t, speed_message(.Apply), "")
}
