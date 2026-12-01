package editor_state

import "core:testing"

import "../model"

Call :: enum {
	Activate,
	Stop,
	Anchor,
	Switch,
	Restart,
}

Handoff_Recorder :: struct {
	calls:     [8]Call,
	count:     int,
	audio_ok:  bool,
	switch_ok: bool,
	path:      string,
	source_in: f64,
	speed:     f64,
	width:     int,
	height:    int,
	start:     f64,
}

record :: proc(recorder: ^Handoff_Recorder, call: Call) {
	if recorder.count < len(recorder.calls) {
		recorder.calls[recorder.count] = call
		recorder.count += 1
	}
}

recorder_activate :: proc(data: rawptr, output: f64) -> bool {
	recorder := cast(^Handoff_Recorder)data
	record(recorder, .Activate)
	return recorder.audio_ok
}

recorder_stop :: proc(data: rawptr) {
	record(cast(^Handoff_Recorder)data, .Stop)
}

recorder_anchor :: proc(data: rawptr, output: f64) {
	record(cast(^Handoff_Recorder)data, .Anchor)
}

recorder_switch :: proc(
	data: rawptr,
	path: string,
	source_in: f64,
	speed: f64,
	width, height: int,
) -> bool {
	recorder := cast(^Handoff_Recorder)data
	record(recorder, .Switch)
	recorder.path = path
	recorder.source_in = source_in
	recorder.speed = speed
	recorder.width = width
	recorder.height = height
	return recorder.switch_ok
}

recorder_restart :: proc(data: rawptr, output: f64) {
	recorder := cast(^Handoff_Recorder)data
	record(recorder, .Restart)
	recorder.start = output
}

recorder_handoff :: proc(recorder: ^Handoff_Recorder) -> Handoff {
	return {
		data = rawptr(recorder),
		activate_audio = recorder_activate,
		stop_audio = recorder_stop,
		anchor_audio = recorder_anchor,
		switch_reader = recorder_switch,
		restart = recorder_restart,
	}
}

make_recorder :: proc() -> Handoff_Recorder {
	return {audio_ok = true, switch_ok = true}
}

cut_timeline :: proc() -> model.Timeline {
	timeline := source_timeline(2)
	track := model.timeline_track(&timeline, 0)
	add_clip(track, 0, 0, 4, 1)
	add_clip(track, 1, 1, 3, 1)
	return timeline
}

@(test)
test_activate_prepared_switches_audio_then_reader :: proc(t: ^testing.T) {
	timeline := cut_timeline()
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	recorder := make_recorder()
	prepared := Prepared_Run{valid = true, has_audio = true, clip = 1, start = 4, end = 6}

	outcome := activate_prepared(recorder_handoff(&recorder), track, timeline.sources[:], 0, prepared)
	testing.expect(t, outcome.kind == .Activated, "the prepared run activates")
	testing.expect(t, outcome.clip == 1, "the next clip becomes active")
	testing.expect(t, outcome.start == 4, "the outcome carries the boundary")
	testing.expect(t, outcome.end == 6, "the outcome carries the run end")
	testing.expect(t, recorder.count == 2, "audio and the reader switch run once")
	testing.expect(t, recorder.calls[0] == .Activate, "audio activates before the reader")
	testing.expect(t, recorder.calls[1] == .Switch, "the reader switches second")
	testing.expect(t, recorder.path == "b.mp4", "the switch uses the next source")
	testing.expect(t, recorder.source_in == 1, "the switch uses the clip source in")
	testing.expect(t, recorder.speed == 1, "the switch uses the clip speed")
	testing.expect(t, recorder.width == 1920 && recorder.height == 1080, "the switch uses the source size")
}

@(test)
test_audio_failure_restarts_without_switching :: proc(t: ^testing.T) {
	timeline := cut_timeline()
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	recorder := make_recorder()
	recorder.audio_ok = false
	prepared := Prepared_Run{valid = true, has_audio = true, clip = 1, start = 4, end = 6}

	outcome := activate_prepared(recorder_handoff(&recorder), track, timeline.sources[:], 0, prepared)
	testing.expect(t, outcome.kind == .Restarted, "a failed activation restarts")
	testing.expect(t, recorder.count == 2, "only the failed audio and the restart run")
	testing.expect(t, recorder.calls[0] == .Activate, "the audio was tried")
	testing.expect(t, recorder.calls[1] == .Restart, "the reader is never switched after an audio failure")
	testing.expect(t, recorder.start == 4, "the restart happens at the boundary")
}

@(test)
test_reader_failure_restarts_after_activating_audio :: proc(t: ^testing.T) {
	timeline := cut_timeline()
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	recorder := make_recorder()
	recorder.switch_ok = false
	prepared := Prepared_Run{valid = true, has_audio = true, clip = 1, start = 4, end = 6}

	outcome := activate_prepared(recorder_handoff(&recorder), track, timeline.sources[:], 0, prepared)
	testing.expect(t, outcome.kind == .Restarted, "a failed reader switch restarts")
	testing.expect(t, recorder.count == 3, "audio, switch and restart run")
	testing.expect(t, recorder.calls[2] == .Restart, "the restart follows the failed switch")
	testing.expect(t, recorder.start == 4, "the restart happens at the boundary")
}

@(test)
test_video_only_run_anchors_the_clock_instead_of_audio :: proc(t: ^testing.T) {
	timeline := cut_timeline()
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	recorder := make_recorder()
	prepared := Prepared_Run{valid = true, has_audio = false, clip = 1, start = 4, end = 6}

	outcome := activate_prepared(recorder_handoff(&recorder), track, timeline.sources[:], 0, prepared)
	testing.expect(t, outcome.kind == .Activated, "a video-only run activates")
	testing.expect(t, recorder.count == 3, "stop, anchor and switch run")
	testing.expect(t, recorder.calls[0] == .Stop, "the old audio stops")
	testing.expect(t, recorder.calls[1] == .Anchor, "the wall clock is anchored")
	testing.expect(t, recorder.calls[2] == .Switch, "the reader switches")
}

@(test)
test_invalid_prepared_run_restarts :: proc(t: ^testing.T) {
	timeline := cut_timeline()
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	recorder := make_recorder()
	prepared := Prepared_Run{valid = false, has_audio = true, clip = 1, start = 4, end = 6}

	outcome := activate_prepared(recorder_handoff(&recorder), track, timeline.sources[:], 0, prepared)
	testing.expect(t, outcome.kind == .Restarted, "an invalid prepared run restarts")
	testing.expect(t, recorder.count == 1 && recorder.calls[0] == .Restart, "only the restart runs")
	testing.expect(t, recorder.start == 4, "the restart happens at the next boundary")
}

@(test)
test_mismatched_prepared_run_restarts :: proc(t: ^testing.T) {
	timeline := cut_timeline()
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	recorder := make_recorder()
	prepared := Prepared_Run{valid = true, has_audio = true, clip = 0, start = 4, end = 6}

	outcome := activate_prepared(recorder_handoff(&recorder), track, timeline.sources[:], 0, prepared)
	testing.expect(t, outcome.kind == .Restarted, "a prepared run for another clip restarts")
	testing.expect(t, recorder.count == 1 && recorder.calls[0] == .Restart, "only the restart runs")
	testing.expect(t, recorder.start == 4, "the restart happens at the next boundary")
}

@(test)
test_end_of_timeline_restarts_without_switching :: proc(t: ^testing.T) {
	timeline := cut_timeline()
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	recorder := make_recorder()
	prepared := Prepared_Run{valid = true, has_audio = true, clip = 2, start = 6, end = 6}

	outcome := activate_prepared(recorder_handoff(&recorder), track, timeline.sources[:], 1, prepared)
	testing.expect(t, outcome.kind == .Restarted, "there is no next clip")
	testing.expect(t, recorder.count == 1 && recorder.calls[0] == .Restart, "only the restart runs")
	testing.expect(t, recorder.start == model.track_duration(track), "the restart targets the end")
}

@(test)
test_next_clip_reports_the_boundary_and_the_last_clip :: proc(t: ^testing.T) {
	timeline := source_timeline(2)
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	add_clip(track, 0, 0, 2, 1)
	add_clip(track, 1, 1, 3, 1)

	next := next_clip(track, timeline.sources[:], 0)
	testing.expect(t, next.ok, "a valid next clip is usable")
	testing.expect(t, next.index == 1, "the next index follows the active clip")
	expect_near(t, next.start, 2, "the next boundary is the clip start")

	last := next_clip(track, timeline.sources[:], 1)
	testing.expect(t, last.index == -1 && !last.ok, "the last clip has no next clip")

	empty: model.Timeline
	defer model.timeline_clear(&empty)
	empty_track := model.timeline_track(&empty, model.timeline_add_track(&empty, .Media))
	missing := next_clip(empty_track, empty.sources[:], 0)
	testing.expect(t, missing.index == -1 && !missing.ok, "an empty timeline has no next clip")
	testing.expect(
		t,
		cut_action(empty_track, empty.sources[:], 0, 0, {}, false, false, false) == .Finish,
		"an empty timeline finishes",
	)
}

@(test)
test_next_clip_requires_a_clip_longer_than_the_tolerance :: proc(t: ^testing.T) {
	timeline := source_timeline(1)
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	add_clip(track, 0, 0, 2, 1)
	add_clip(track, 0, 2, 2 + CUT_BOUNDARY_TOLERANCE, 1)

	short := next_clip(track, timeline.sources[:], 0)
	testing.expect(t, short.index == 1 && !short.ok, "a clip exactly at the tolerance is not usable")
	expect_near(t, short.start, 2, "the unusable boundary is still reported")

	track.clips[1].source_out = 2 + CUT_BOUNDARY_TOLERANCE * 2
	testing.expect(t, next_clip(track, timeline.sources[:], 0).ok, "a clip just longer than the tolerance is usable")

	track.clips[1].source = 4
	invalid := next_clip(track, timeline.sources[:], 0)
	testing.expect(t, invalid.index == -1 && !invalid.ok, "a missing source has no usable next clip")
}

@(test)
test_boundary_tolerance_is_inclusive :: proc(t: ^testing.T) {
	testing.expect(t, boundary_at(2, 2 + CUT_BOUNDARY_TOLERANCE), "a boundary at the tolerance matches")
	testing.expect(t, !boundary_at(2, 2 + CUT_BOUNDARY_TOLERANCE * 2), "a boundary past the tolerance does not match")

	timeline := source_timeline(2)
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	add_clip(track, 0, 0, 2, 1)
	add_clip(track, 1, 0, 2, 1)

	prepared := Prepared_Run {
		valid     = true,
		has_audio = false,
		clip      = 1,
		start     = 2 + CUT_BOUNDARY_TOLERANCE,
		end       = 4,
	}
	testing.expect(
		t,
		cut_action(track, timeline.sources[:], 0, 0, prepared, false, true, true) == .Use_Prepared,
		"a prepared run at the tolerance is used",
	)

	prepared.start = 2 + CUT_BOUNDARY_TOLERANCE * 2
	testing.expect(
		t,
		cut_action(track, timeline.sources[:], 0, 0, prepared, false, true, true) == .Restart,
		"a prepared run past the tolerance restarts",
	)
}

@(test)
test_next_clip_agrees_with_cut_action :: proc(t: ^testing.T) {
	timeline := source_timeline(2)
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	add_clip(track, 0, 0, 2, 1)
	add_clip(track, 1, 0, 2, 1)
	prepared := Prepared_Run{valid = true, has_audio = false, clip = 1, start = 2, end = 4}

	testing.expect(t, next_clip(track, timeline.sources[:], 0).ok, "the next clip is usable")
	testing.expect(
		t,
		cut_action(track, timeline.sources[:], 0, 0, prepared, false, true, true) == .Use_Prepared,
		"a usable next clip is used",
	)

	track.clips[1].source_out = CUT_BOUNDARY_TOLERANCE
	testing.expect(t, !next_clip(track, timeline.sources[:], 0).ok, "the next clip is too short to use")
	testing.expect(
		t,
		cut_action(track, timeline.sources[:], 0, 0, prepared, false, true, true) == .Restart,
		"an unusable next clip restarts",
	)

	testing.expect(t, next_clip(track, timeline.sources[:], 1).index == -1, "the last clip has no next clip")
	testing.expect(
		t,
		cut_action(track, timeline.sources[:], 1, 0, prepared, false, true, true) == .Finish,
		"the last clip finishes",
	)
}

