package editor_state

import "core:testing"

import "../model"

add_clip :: proc(track: ^model.Timeline_Track, source: int, source_in, source_out, speed: f64) {
	_ = model.track_add_clip(track, source, source_in, source_out, speed)
}

source_timeline :: proc(source_count: int) -> model.Timeline {
	timeline: model.Timeline
	_ = model.timeline_add_track(&timeline, .Media)
	for index in 0 ..< source_count {
		path := index == 0 ? "a.mp4" : "b.mp4"
		_ = model.timeline_add_source(&timeline, path, 30, 1920, 1080, 30, .Absent)
	}
	return timeline
}

@(test)
test_trim_begin_requires_a_real_clip :: proc(t: ^testing.T) {
	timeline := source_timeline(1)
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	add_clip(track, 0, 0, 4, 1)

	missing := trim_begin(-1, true, 1, track.clips[0])
	testing.expect(t, missing.mode == .None, "a negative index starts no session")

	session := trim_begin(0, true, 1, track.clips[0])
	testing.expect(t, session.mode == .Start, "the start edge trims the start")
	testing.expect(t, session.anchor == 1, "the anchor is the press time")
	testing.expect(t, session.origin.source_out == 4, "the origin clip is captured")

	end := trim_begin(0, false, 2, track.clips[0])
	testing.expect(t, end.mode == .End, "the end edge trims the end")
}

@(test)
test_trim_update_moves_the_dragged_edge :: proc(t: ^testing.T) {
	timeline := source_timeline(1)
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	add_clip(track, 0, 0, 4, 1)

	session := trim_begin(0, true, 1, track.clips[0])
	update := trim_update(&session, track, timeline.sources[:], 2)
	testing.expect(t, update.changed, "a real drag reports a change")
	expect_near(t, track.clips[0].source_in, 1, "the start edge follows the drag")
	expect_near(t, update.source_time, 1, "the scrub time is the new source in")
	expect_near(t, update.playhead, 0, "the playhead snaps to the clip start")

	session = trim_begin(0, false, 1, track.clips[0])
	update = trim_update(&session, track, timeline.sources[:], 2)
	testing.expect(t, update.changed, "the end edge also changes")
	expect_near(t, track.clips[0].source_out, 5, "the end edge follows the drag")
	expect_near(t, update.source_time, 5, "the scrub time is the new source out")
	expect_near(t, update.playhead, track.clips[0].source_out - track.clips[0].source_in, "the playhead snaps to the clip end")
}

@(test)
test_trim_update_scales_with_speed :: proc(t: ^testing.T) {
	timeline := source_timeline(1)
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	add_clip(track, 0, 0, 4, 2)

	session := trim_begin(0, true, 1, track.clips[0])
	_ = trim_update(&session, track, timeline.sources[:], 1.5)
	expect_near(t, track.clips[0].source_in, 1, "half a second of output is a second of source at double speed")
}

@(test)
test_trim_update_clamps_and_waits_for_the_first_change :: proc(t: ^testing.T) {
	timeline := source_timeline(1)
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	add_clip(track, 0, 0, 4, 1)

	session := trim_begin(0, true, 1, track.clips[0])
	noop := trim_update(&session, track, timeline.sources[:], 1)
	testing.expect(t, !noop.changed, "a drag that has not left the edge does nothing")
	testing.expect(t, !session.changed, "staying on the edge is not a change")

	_ = trim_update(&session, track, timeline.sources[:], 100)
	expect_near(t, track.clips[0].source_in, 4 - model.MIN_CLIP_SECONDS, "the start cannot cross the minimum span")

	_ = trim_update(&session, track, timeline.sources[:], -100)
	expect_near(t, track.clips[0].source_in, 0, "the start stops at the source beginning")
	testing.expect(t, session.changed, "a change stays recorded after clamping")
}

@(test)
test_trim_end_commits_or_cancels_once :: proc(t: ^testing.T) {
	timeline := source_timeline(1)
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	add_clip(track, 0, 0, 4, 1)

	session := trim_begin(0, true, 1, track.clips[0])
	_ = trim_update(&session, track, timeline.sources[:], 2)
	testing.expect(t, trim_end(&session) == .Commit, "a changed drag commits")
	testing.expect(t, session.mode == .None, "the session is reset after a commit")
	testing.expect(t, trim_end(&session) == .None, "a reset session ends nothing twice")

	cancel := trim_begin(0, false, 1, track.clips[0])
	testing.expect(t, trim_end(&cancel) == .Cancel, "an untouched drag cancels")
}

@(test)
test_trim_update_rejects_a_stale_session :: proc(t: ^testing.T) {
	timeline := source_timeline(1)
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	add_clip(track, 0, 0, 4, 1)

	session := trim_begin(0, true, 1, track.clips[0])
	_ = model.track_delete(track, 0)
	testing.expect(
		t,
		!trim_update(&session, track, timeline.sources[:], 2).changed,
		"a deleted clip updates nothing",
	)
}

@(test)
test_run_end_extends_only_contiguous_same_source_clips :: proc(t: ^testing.T) {
	timeline := source_timeline(2)
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	add_clip(track, 0, 0, 2, 1)
	add_clip(track, 0, 2, 4, 1)
	add_clip(track, 1, 0, 2, 1)
	add_clip(track, 1, 2, 4, 2)

	expect_near(t, run_end(track, 0), 4, "contiguous same-source clips share one run")
	expect_near(t, run_end(track, 5), 6, "a source change starts a new run")

	gap := source_timeline(1)
	defer model.timeline_clear(&gap)
	gap_track := model.timeline_track(&gap, 0)
	add_clip(gap_track, 0, 0, 2, 1)
	add_clip(gap_track, 0, 3, 5, 1)
	expect_near(t, run_end(gap_track, 0), 2, "a source gap breaks the run")

	fast := source_timeline(1)
	defer model.timeline_clear(&fast)
	fast_track := model.timeline_track(&fast, 0)
	add_clip(fast_track, 0, 0, 2, 1)
	add_clip(fast_track, 0, 2, 4, 2)
	expect_near(t, run_end(fast_track, 0), 2, "a speed change breaks the run")

	empty: model.Timeline
	defer model.timeline_clear(&empty)
	empty_track := model.timeline_track(&empty, model.timeline_add_track(&empty, .Media))
	expect_near(t, run_end(empty_track, 3), 3, "an empty timeline has no run to extend")
}

@(test)
test_prepare_candidate_finds_the_next_source :: proc(t: ^testing.T) {
	timeline := source_timeline(2)
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	add_clip(track, 0, 0, 2, 1)
	add_clip(track, 1, 0, 2, 1)

	candidate, ok := prepare_candidate(track, timeline.sources[:], 1, 0)
	testing.expect(t, ok, "a source-changing cut inside the lead is a candidate")
	testing.expect(t, candidate.clip == 1, "the candidate is the next clip")
	expect_near(t, candidate.start, 2, "the candidate starts at the run end")
	expect_near(t, candidate.end, 4, "the candidate covers its own run")

	_, short := prepare_candidate(track, timeline.sources[:], 1, 0, lead = 0.5)
	testing.expect(t, !short, "a cut beyond the lead is not prepared")

	_, late := prepare_candidate(track, timeline.sources[:], 2.5, 1)
	testing.expect(t, !late, "the last run has no next cut")

	_, behind := prepare_candidate(track, timeline.sources[:], 0, 1)
	testing.expect(t, !behind, "a run that is already active is not prepared again")
}

@(test)
test_prepare_candidate_reaches_the_cut_after_a_contiguous_run :: proc(t: ^testing.T) {
	timeline := source_timeline(2)
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	add_clip(track, 0, 0, 2, 1)
	add_clip(track, 0, 2, 4, 1)
	add_clip(track, 1, 0, 2, 1)

	candidate, ok := prepare_candidate(track, timeline.sources[:], 1.9, 0)
	testing.expect(t, ok, "the cut after the run is prepared while the first clip is active")
	testing.expect(t, candidate.clip == 2, "the candidate is the clip after the run")
	expect_near(t, candidate.start, 4, "the candidate starts at the run end")
	expect_near(t, candidate.end, 6, "the candidate covers its own clip")
}

@(test)
test_prepare_candidate_rejects_missing_sources :: proc(t: ^testing.T) {
	timeline := source_timeline(2)
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	add_clip(track, 0, 0, 2, 1)
	add_clip(track, 1, 0, 2, 1)
	track.clips[1].source = 5

	_, ok := prepare_candidate(track, timeline.sources[:], 1, 0)
	testing.expect(t, !ok, "a clip without a source is not prepared")

	single := source_timeline(1)
	defer model.timeline_clear(&single)
	single_track := model.timeline_track(&single, 0)
	add_clip(single_track, 0, 0, 2, 1)
	_, only := prepare_candidate(single_track, single.sources[:], 0, 0)
	testing.expect(t, !only, "a single clip never prepares a cut")
}

@(test)
test_cut_action_continues_a_same_source_run :: proc(t: ^testing.T) {
	timeline := source_timeline(1)
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	add_clip(track, 0, 0, 2, 1)
	add_clip(track, 0, 2, 4, 1)

	prepared: Prepared_Run
	testing.expect(
		t,
		cut_action(track, timeline.sources[:], 0, 4, prepared, true, false, false) == .Continue_Run,
		"a live audio run crosses a contiguous cut",
	)
	testing.expect(
		t,
		cut_action(track, timeline.sources[:], 0, 2, prepared, false, false, false) == .Restart,
		"without audio the cut restarts",
	)
}

@(test)
test_cut_action_uses_a_ready_prepared_run :: proc(t: ^testing.T) {
	timeline := source_timeline(2)
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	add_clip(track, 0, 0, 2, 1)
	add_clip(track, 1, 0, 2, 1)

	prepared := Prepared_Run{valid = true, has_audio = true, clip = 1, start = 2, end = 4}
	testing.expect(
		t,
		cut_action(track, timeline.sources[:], 0, 0, prepared, false, true, true) == .Use_Prepared,
		"a ready prepared run is activated",
	)
	testing.expect(
		t,
		cut_action(track, timeline.sources[:], 0, 0, prepared, false, false, true) == .Restart,
		"an unready reader restarts",
	)
	testing.expect(
		t,
		cut_action(track, timeline.sources[:], 0, 0, prepared, false, true, false) == .Restart,
		"unready prepared audio restarts",
	)

	prepared.has_audio = false
	testing.expect(
		t,
		cut_action(track, timeline.sources[:], 0, 0, prepared, false, true, false) == .Use_Prepared,
		"a video-only prepared run needs no audio",
	)

	prepared.start = 3
	testing.expect(
		t,
		cut_action(track, timeline.sources[:], 0, 0, prepared, false, true, true) == .Restart,
		"a prepared run for another boundary is ignored",
	)
}

@(test)
test_cut_action_finishes_at_the_end :: proc(t: ^testing.T) {
	timeline := source_timeline(1)
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	add_clip(track, 0, 0, 2, 1)
	add_clip(track, 0, 2, 4, 1)

	prepared: Prepared_Run
	testing.expect(
		t,
		cut_action(track, timeline.sources[:], 1, 4, prepared, true, true, true) == .Finish,
		"the last clip finishes playback",
	)

	missing: model.Timeline
	defer model.timeline_clear(&missing)
	missing_track := model.timeline_track(&missing, model.timeline_add_track(&missing, .Media))
	testing.expect(
		t,
		cut_action(missing_track, missing.sources[:], 0, 0, prepared, false, false, false) == .Finish,
		"an empty timeline finishes",
	)
}
