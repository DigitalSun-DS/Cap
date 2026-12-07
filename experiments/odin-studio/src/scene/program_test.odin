package scene

import "core:testing"

import "../model"

@(test)
test_program_track_is_absent_on_an_empty_timeline :: proc(t: ^testing.T) {
	timeline := make_timeline(0)
	defer model.timeline_clear(&timeline)

	track, ok := program_track(&timeline)
	testing.expect(t, !ok, "an empty timeline has no program track")
	testing.expect_value(t, track, -1)

	track, ok = program_track(nil)
	testing.expect(t, !ok, "a nil timeline has no program track")
	testing.expect_value(t, track, -1)
}

@(test)
test_program_track_takes_one_visible_media_track :: proc(t: ^testing.T) {
	timeline := make_timeline(1)
	defer model.timeline_clear(&timeline)
	index := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, index, 0, 0, 4, 1)

	track, ok := program_track(&timeline)
	testing.expect(t, ok, "a visible media track is the program")
	testing.expect_value(t, track, index)
}

@(test)
test_program_track_skips_a_hidden_lower_track :: proc(t: ^testing.T) {
	timeline := make_timeline(1)
	defer model.timeline_clear(&timeline)
	hidden := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, hidden, 0, 0, 4, 1)
	timeline.tracks[hidden].hidden = true
	visible := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, visible, 0, 0, 4, 1)

	track, ok := program_track(&timeline)
	testing.expect(t, ok, "the hidden track does not hide the program")
	testing.expect_value(t, track, visible)
}

@(test)
test_program_track_is_the_lowest_of_multiple_visible_tracks :: proc(t: ^testing.T) {
	timeline := make_timeline(1)
	defer model.timeline_clear(&timeline)
	lower := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, lower, 0, 0, 4, 1)
	upper := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, upper, 0, 0, 4, 1)

	track, ok := program_track(&timeline)
	testing.expect(t, ok, "two visible tracks still have one program")
	testing.expect_value(t, track, lower)
}

@(test)
test_program_track_ignores_audio_and_empty_tracks :: proc(t: ^testing.T) {
	timeline := make_timeline(1)
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_track(&timeline, .Audio)
	empty := model.timeline_add_track(&timeline, .Media)
	media := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, media, 0, 0, 4, 1)

	track, ok := program_track(&timeline)
	testing.expect(t, ok, "an audio lane is not a program candidate")
	testing.expect_value(t, track, media)
	testing.expect(t, track != empty, "an empty media track is not a program candidate")

	timeline.tracks[media].hidden = true
	_, ok = program_track(&timeline)
	testing.expect(t, !ok, "only audio and empty media tracks leave no program")
}
