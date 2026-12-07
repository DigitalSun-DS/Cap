package editor_core

import "core:testing"

import "../model"

add_tracks :: proc(timeline: ^model.Timeline, media, audio: int) {
	for _ in 0 ..< media {
		_ = model.timeline_add_track(timeline, .Media)
	}
	for _ in 0 ..< audio {
		_ = model.timeline_add_track(timeline, .Audio)
	}
}

@(test)
test_project_load_skips_empty_media_tracks :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "clip.mp4", 2, 1920, 1080, 30, .Present)
	empty := model.timeline_add_track(&timeline, .Media)
	_ = model.timeline_add_track(&timeline, .Audio)
	populated := model.timeline_add_track(&timeline, .Media)
	_ = model.track_add_clip(model.timeline_track(&timeline, populated), 0, 0, 2, 1)

	load := project_load(&timeline)
	testing.expect_value(t, load.track, populated)
	testing.expect_value(t, load.active_source, 0)
	testing.expect_value(t, load.selected, 0)

	_ = model.track_delete(model.timeline_track(&timeline, populated), 0)
	load = project_load(&timeline)
	testing.expect_value(t, load.track, empty)
	testing.expect_value(t, load.active_source, -1)

	audio_first := model.Timeline{}
	defer model.timeline_clear(&audio_first)
	_ = model.timeline_add_track(&audio_first, .Audio)
	media := model.timeline_add_track(&audio_first, .Media)
	_ = model.timeline_add_source(&audio_first, "late.mp4", 2, 1920, 1080, 30, .Present)
	_ = model.track_add_clip(model.timeline_track(&audio_first, media), 0, 0, 2, 1)
	load = project_load(&audio_first)
	testing.expect_value(t, load.track, media)
	testing.expect_value(t, load.active_source, 0)
}

@(test)
test_track_add_guard_counts_each_kind :: proc(t: ^testing.T) {
	timeline := make_media_timeline([]f64{2})
	defer model.timeline_clear(&timeline)

	testing.expect_value(t, track_add_guard(&timeline, .Media), Track_Add_Status.Ok)
	testing.expect_value(t, track_add_guard(&timeline, .Audio), Track_Add_Status.Ok)
	testing.expect_value(t, track_add_guard(nil, .Media), Track_Add_Status.Limit)

	add_tracks(&timeline, model.MAX_MEDIA_TRACKS - 1, model.MAX_AUDIO_TRACKS)
	testing.expect_value(t, track_add_guard(&timeline, .Media), Track_Add_Status.Limit)
	testing.expect_value(t, track_add_guard(&timeline, .Audio), Track_Add_Status.Limit)
}

@(test)
test_track_remove_guard_protects_the_program_track :: proc(t: ^testing.T) {
	timeline := make_media_timeline([]f64{2})
	defer model.timeline_clear(&timeline)

	testing.expect_value(t, track_remove_guard(&timeline, -1), Track_Remove_Status.No_Track)
	testing.expect_value(t, track_remove_guard(&timeline, 0), Track_Remove_Status.Last_Media)
	testing.expect_value(t, track_remove_guard(nil, 0), Track_Remove_Status.No_Track)

	second := model.timeline_add_track(&timeline, .Media)
	testing.expect_value(t, track_remove_guard(&timeline, second), Track_Remove_Status.Ok)

	audio := model.timeline_add_track(&timeline, .Audio)
	model.timeline_track(&timeline, audio).locked = true
	testing.expect_value(t, track_remove_guard(&timeline, audio), Track_Remove_Status.Locked)
}

@(test)
test_track_move_guard_rejects_bad_and_locked_tracks :: proc(t: ^testing.T) {
	timeline := make_media_timeline([]f64{2})
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_track(&timeline, .Media)
	audio := model.timeline_add_track(&timeline, .Audio)

	testing.expect_value(t, track_move_guard(&timeline, 0, 1), Track_Move_Status.Ok)
	testing.expect_value(t, track_move_guard(&timeline, 0, 0), Track_Move_Status.Unchanged)
	testing.expect_value(t, track_move_guard(&timeline, 0, 9), Track_Move_Status.No_Track)
	testing.expect_value(t, track_move_guard(&timeline, 9, 0), Track_Move_Status.No_Track)
	model.timeline_track(&timeline, audio).locked = true
	testing.expect_value(t, track_move_guard(&timeline, 0, audio), Track_Move_Status.Locked)
	testing.expect_value(t, track_move_guard(&timeline, audio, 0), Track_Move_Status.Locked)
}

@(test)
test_clip_move_guard_checks_ranges_kinds_and_locks :: proc(t: ^testing.T) {
	timeline := make_media_timeline([]f64{2, 3})
	defer model.timeline_clear(&timeline)
	second := model.timeline_add_track(&timeline, .Media)
	audio := model.timeline_add_track(&timeline, .Audio)
	_ = model.track_add_clip(model.timeline_track(&timeline, audio), 0, 0, 2, 1)

	testing.expect_value(t, clip_move_guard(&timeline, 0, 0, second, 0), Clip_Move_Status.Ok)
	testing.expect_value(t, clip_move_guard(&timeline, 0, 0, 0, 1), Clip_Move_Status.Ok)
	testing.expect_value(t, clip_move_guard(&timeline, 0, 1, 0, 1), Clip_Move_Status.Unchanged)
	testing.expect_value(t, clip_move_guard(&timeline, 0, 9, second, 0), Clip_Move_Status.No_Source)
	testing.expect_value(t, clip_move_guard(&timeline, 0, 0, 9, 0), Clip_Move_Status.No_Destination)
	testing.expect_value(t, clip_move_guard(&timeline, 0, 0, second, 9), Clip_Move_Status.No_Destination)
	testing.expect_value(t, clip_move_guard(&timeline, 0, 0, 0, 9), Clip_Move_Status.No_Destination)
	testing.expect_value(t, clip_move_guard(&timeline, 0, 0, audio, 0), Clip_Move_Status.Not_Video)

	model.timeline_track(&timeline, second).locked = true
	testing.expect_value(t, clip_move_guard(&timeline, 0, 0, second, 0), Clip_Move_Status.Locked)
}

@(test)
test_track_after_remove_keeps_a_media_program_track :: proc(t: ^testing.T) {
	timeline := make_media_timeline([]f64{2})
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_track(&timeline, .Media)
	_ = model.timeline_add_track(&timeline, .Audio)
	_ = model.timeline_add_track(&timeline, .Media)

	// tracks: media 0, media 1, audio 2, media 3
	_ = model.timeline_remove_track(&timeline, 0)
	// tracks: media 0, audio 1, media 2
	testing.expect_value(t, track_after_remove(&timeline, 0, 1), 0)
	testing.expect_value(t, track_after_remove(&timeline, 0, 2), 2)
	testing.expect_value(t, track_after_remove(&timeline, 0, 3), 2)

	_ = model.timeline_remove_track(&timeline, 0)
	// tracks: audio 0, media 1
	testing.expect_value(t, track_after_remove(&timeline, 0, 0), 1)
	testing.expect_value(t, track_after_remove(&timeline, 0, 1), 1)

	testing.expect_value(t, track_after_remove(nil, 0, 0), -1)
	empty: model.Timeline
	defer model.timeline_clear(&empty)
	testing.expect_value(t, track_after_remove(&empty, 0, 0), -1)
}

@(test)
test_track_index_after_remove_covers_any_kind :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_track(&timeline, .Media)
	_ = model.timeline_add_track(&timeline, .Audio)
	_ = model.timeline_add_track(&timeline, .Media)

	testing.expect_value(t, track_index_after_remove(&timeline, 1, 1), 1)
	testing.expect_value(t, track_index_after_remove(&timeline, 1, 2), 1)
	testing.expect_value(t, track_index_after_remove(&timeline, 2, 0), 0)
	testing.expect_value(t, track_index_after_remove(&timeline, 0, 2), 1)
	testing.expect_value(t, track_index_after_remove(nil, 0, 0), -1)
	testing.expect_value(t, clamp_track_index(&timeline, 2), 2)
	testing.expect_value(t, clamp_track_index(&timeline, 99), 2)
	testing.expect_value(t, clamp_track_index(&timeline, -3), 0)
	testing.expect_value(t, clamp_track_index(nil, 0), -1)
}

@(test)
test_track_after_move_follows_the_active_track :: proc(t: ^testing.T) {
	testing.expect_value(t, track_after_move(0, 2, 0), 2)
	testing.expect_value(t, track_after_move(0, 2, 1), 0)
	testing.expect_value(t, track_after_move(0, 2, 2), 1)
	testing.expect_value(t, track_after_move(0, 2, 3), 3)
	testing.expect_value(t, track_after_move(3, 1, 1), 2)
	testing.expect_value(t, track_after_move(3, 1, 2), 3)
	testing.expect_value(t, track_after_move(3, 1, 0), 0)
	testing.expect_value(t, track_after_move(3, 1, 3), 1)
}

@(test)
test_track_select_requires_a_media_track :: proc(t: ^testing.T) {
	timeline := make_media_timeline([]f64{2, 4})
	defer model.timeline_clear(&timeline)
	audio := model.timeline_add_track(&timeline, .Audio)

	_, audio_ok := track_select(&timeline, audio, 0)
	testing.expect(t, !audio_ok, "an audio track is not a selectable edit track")
	_, missing_ok := track_select(&timeline, 9, 0)
	testing.expect(t, !missing_ok, "a missing track is rejected")

	first, ok := track_select(&timeline, 0, 3)
	testing.expect(t, ok, "a media track is selectable")
	testing.expect_value(t, first.track, 0)
	testing.expect_value(t, first.selected, 1)
	testing.expect_value(t, first.active_clip, 1)
	testing.expect_value(t, first.playhead, 3.0)

	past, _ := track_select(&timeline, 0, 99)
	testing.expect_value(t, past.selected, -1)
	testing.expect_value(t, past.active_clip, 0)
	testing.expect_value(t, past.playhead, 6.0)

	short := model.timeline_add_track(&timeline, .Media)
	_ = model.track_add_clip(model.timeline_track(&timeline, short), 0, 0, 2, 1)
	across, _ := track_select(&timeline, short, 5)
	testing.expect_value(t, across.track, short)
	testing.expect_value(t, across.selected, -1)
	testing.expect_value(t, across.playhead, 5.0)

	empty := model.Timeline{}
	defer model.timeline_clear(&empty)
	_ = model.timeline_add_track(&empty, .Media)
	blank, blank_ok := track_select(&empty, 0, 5)
	testing.expect(t, blank_ok, "an empty media track is selectable")
	testing.expect_value(t, blank.selected, -1)
	testing.expect_value(t, blank.active_clip, -1)
	testing.expect_value(t, blank.playhead, 0.0)
}

@(test)
test_clamp_media_track_and_edit_block :: proc(t: ^testing.T) {
	timeline := make_media_timeline([]f64{2})
	defer model.timeline_clear(&timeline)
	media := model.timeline_add_track(&timeline, .Media)
	audio := model.timeline_add_track(&timeline, .Audio)

	testing.expect_value(t, clamp_media_track(&timeline, 0), 0)
	testing.expect_value(t, clamp_media_track(&timeline, media), media)
	testing.expect_value(t, clamp_media_track(&timeline, audio), 0)
	testing.expect_value(t, clamp_media_track(&timeline, 99), 0)
	testing.expect_value(t, clamp_media_track(nil, 0), -1)

	testing.expect(t, !track_edit_blocked(nil), "a missing track is not a locked edit")
	testing.expect(t, !track_edit_blocked(model.timeline_track(&timeline, 0)), "an unlocked track allows edits")
	model.timeline_track(&timeline, 0).locked = true
	testing.expect(t, track_edit_blocked(model.timeline_track(&timeline, 0)), "a locked track blocks edits")

	audio_only: model.Timeline
	defer model.timeline_clear(&audio_only)
	_ = model.timeline_add_track(&audio_only, .Audio)
	testing.expect_value(t, clamp_media_track(&audio_only, 0), -1)
}

@(test)
test_other_visible_media_track_skips_the_excluded_lane :: proc(t: ^testing.T) {
	timeline := make_media_timeline([]f64{2})
	defer model.timeline_clear(&timeline)
	second := model.timeline_add_track(&timeline, .Media)
	_ = model.timeline_add_track(&timeline, .Audio)

	testing.expect_value(t, other_visible_media_track(&timeline, 0), second)
	testing.expect_value(t, other_visible_media_track(&timeline, second), 0)

	model.timeline_track(&timeline, 0).hidden = true
	testing.expect_value(t, other_visible_media_track(&timeline, second), -1)
	testing.expect_value(t, other_visible_media_track(nil, 0), -1)
}

@(test)
test_next_gain_cycles_the_presets :: proc(t: ^testing.T) {
	testing.expect_value(t, next_gain(1), f32(1.5))
	testing.expect_value(t, next_gain(1.5), f32(2))
	testing.expect_value(t, next_gain(2), f32(0.25))
	testing.expect_value(t, next_gain(0.26), f32(0.5))
	testing.expect_value(t, next_gain(0), f32(0.5))
}

@(test)
test_track_messages_are_fixed_and_empty_on_success :: proc(t: ^testing.T) {
	testing.expect(t, track_add_message(.Limit) != "", "the track limit has a message")
	testing.expect(t, track_add_message(.Ok) == "", "a successful add is silent")
	testing.expect(t, track_remove_message(.Last_Media) != "", "the last program track has a message")
	testing.expect(t, track_remove_message(.Locked) != "", "a locked remove has a message")
	testing.expect(t, track_remove_message(.Ok) == "", "a successful remove is silent")
	testing.expect(t, track_move_message(.No_Track) != "", "a missing move has a message")
	testing.expect(t, track_move_message(.Unchanged) == "", "an unchanged move is silent")
	testing.expect(t, clip_move_message(.Not_Video) != "", "an audio destination has a message")
	testing.expect(t, clip_move_message(.Locked) != "", "a locked clip move has a message")
	testing.expect(t, clip_move_message(.Ok) == "", "a successful clip move is silent")
}
