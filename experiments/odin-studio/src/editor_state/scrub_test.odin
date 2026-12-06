package editor_state

import "core:testing"
import "core:time"

released_scrub :: proc(source_time: f64) -> (Scrub_Session, time.Time) {
	session: Scrub_Session
	_ = scrub_begin(&session, false)
	scrub_show(&session)
	now := time.unix(0, 0)
	_ = scrub_end(&session, now, source_time)
	return session, now
}

@(test)
test_scrub_begin_pauses_only_from_playback :: proc(t: ^testing.T) {
	playing: Scrub_Session
	testing.expect(t, scrub_begin(&playing, true), "a playing editor is paused for the drag")
	testing.expect(t, playing.scrubbing, "the session becomes active")
	testing.expect(t, playing.drag_was_playing, "the session remembers playback")
	testing.expect(t, !playing.scrub_exact, "a new drag has no exact frame")
	testing.expect(t, !playing.scrub_release, "a new drag has no pending release")

	paused: Scrub_Session
	testing.expect(t, !scrub_begin(&paused, false), "a paused editor needs no pause")
	testing.expect(t, !paused.drag_was_playing, "the session remembers that it was paused")
}

@(test)
test_step_hold_ends_after_the_last_repeat_is_shown :: proc(t: ^testing.T) {
	session: Scrub_Session
	_ = scrub_begin(&session, false)
	now := time.unix(0, 100)
	step_hold_request(&session, now)
	testing.expect(t, step_hold_active(session), "a repeat starts the hold")

	early := time.time_add(now, STEP_HOLD_IDLE / 2)
	testing.expect(t, !step_hold_idle(session, early, true), "an exact frame waits for the repeats to stop")
	testing.expect(
		t,
		!step_hold_idle(session, time.time_add(now, STEP_HOLD_IDLE * 2), false),
		"an inexact frame never idles",
	)

	later := time.time_add(now, STEP_HOLD_IDLE * 2)
	testing.expect(t, step_hold_idle(session, later, true), "the hold ends after the idle limit")

	scrub_hide(&session)
	testing.expect(t, !step_hold_active(session), "hiding the overlay ends the hold")

	step_hold_request(&session, now)
	_ = scrub_begin(&session, false)
	testing.expect(t, !step_hold_active(session), "a mouse drag takes over the session")
}

@(test)
test_scrub_target_clamps_to_the_timeline :: proc(t: ^testing.T) {
	expect_near(t, scrub_target(-1, 20), 0, "a drag before the timeline starts at zero")
	expect_near(t, scrub_target(25, 20), 20, "a drag past the end stops at the duration")
	expect_near(t, scrub_target(7.5, 20), 7.5, "an inside target is unchanged")
}

@(test)
test_scrub_frame_acceptance_uses_the_source_frame :: proc(t: ^testing.T) {
	session: Scrub_Session
	testing.expect(t, !scrub_accepts_frame(session, 0, 1, 30), "no frame is accepted before an exact frame")

	scrub_mark_exact(&session, 0, 1)
	testing.expect(t, session.scrub_exact, "the frame is marked")
	testing.expect(t, scrub_accepts_frame(session, 0, 1.02, 30), "a frame in the same source frame is accepted")
	testing.expect(t, !scrub_accepts_frame(session, 0, 1.1, 30), "another source frame is rejected")
	testing.expect(t, !scrub_accepts_frame(session, 1, 1.02, 30), "another source is rejected")

	scrub_reset_exact(&session)
	testing.expect(t, !scrub_accepts_frame(session, 0, 1.02, 30), "a reset session accepts nothing")
}

@(test)
test_scrub_end_holds_the_overlay_only_while_paused :: proc(t: ^testing.T) {
	session: Scrub_Session
	_ = scrub_begin(&session, false)
	scrub_show(&session)
	now := time.unix(0, 12)
	end := scrub_end(&session, now, 12.5)

	testing.expect(t, end.hold, "a paused drag with the overlay holds the release")
	testing.expect(t, !end.resume, "a paused drag does not resume playback")
	testing.expect(t, !session.scrubbing, "the session ends")
	testing.expect(t, session.scrub_release, "the release is pending")
	expect_near(t, session.scrub_release_time, 12.5, "the release records the source time")
	testing.expect(t, time.diff(session.scrub_release_at, now) == 0, "the release records the start")

	resumed: Scrub_Session
	_ = scrub_begin(&resumed, true)
	scrub_show(&resumed)
	end = scrub_end(&resumed, now, 3)
	testing.expect(t, !end.hold, "a drag that started in playback releases immediately")
	testing.expect(t, end.resume, "the drag resumes playback")
	testing.expect(t, !resumed.scrub_release, "no release is pending")
	testing.expect(t, !resumed.drag_was_playing, "the remembered playback is cleared")
}

@(test)
test_scrub_settle_waits_for_the_presented_frame :: proc(t: ^testing.T) {
	session, now := released_scrub(2)

	frame := 1.0 / 30
	early := scrub_settle(&session, now, false, true, 2.05, frame, false)
	testing.expect(t, early == .Wait, "a frame beyond one source frame keeps waiting")
	testing.expect(t, session.scrub_release, "the release stays pending while waiting")

	next := scrub_settle(&session, now, false, true, 2 + frame, frame, false)
	testing.expect(t, next == .Wait, "the next frame does not settle a release inside the previous frame")

	arrived := scrub_settle(&session, now, false, true, 2.0, frame, false)
	testing.expect(t, arrived == .Show, "a frame containing the release time shows the video")
	testing.expect(t, !session.scrub_release, "the settled release is cleared")
}

@(test)
test_scrub_settle_falls_back_to_errors_and_the_bound :: proc(t: ^testing.T) {
	errored, now := released_scrub(2)
	frame := 1.0 / 30
	testing.expect(t, scrub_settle(&errored, now, false, false, 0, frame, true) == .Show, "a player error shows the video")

	late, _ := released_scrub(2)
	bound := time.unix(0, i64(SCRUB_RELEASE_LIMIT))
	testing.expect(t, scrub_settle(&late, bound, false, false, 0, frame, false) == .Wait, "the bound is not reached at exactly 250 ms")
	testing.expect(t, scrub_settle(&late, time.unix(0, i64(SCRUB_RELEASE_LIMIT) + 1), false, false, 0, frame, false) == .Show, "the bound settles the release")
	testing.expect(t, !late.scrub_release, "the timed out release is cleared")

	playing, playing_now := released_scrub(2)
	testing.expect(t, scrub_settle(&playing, playing_now, true, false, 0, frame, false) == .Show, "resumed playback shows the video immediately")
	testing.expect(t, !playing.scrub_release, "playback clears the release")
}

@(test)
test_scrub_end_without_an_overlay_releases_nothing :: proc(t: ^testing.T) {
	session: Scrub_Session
	_ = scrub_begin(&session, false)
	end := scrub_end(&session, time.unix(0, 0), 4)

	testing.expect(t, !end.hold, "an unseen overlay is not held")
	testing.expect(t, !end.resume, "a paused drag does not resume")
	testing.expect(t, !session.scrub_release, "no release is recorded")
	testing.expect(t, scrub_settle(&session, time.unix(0, 0), false, true, 4, 1.0 / 30, false) == .Inactive, "there is nothing to settle")
}

@(test)
test_scrub_session_starts_inactive_and_ignores_repeats :: proc(t: ^testing.T) {
	session: Scrub_Session
	testing.expect(t, !session.scrubbing, "the session starts inactive")
	testing.expect(t, scrub_end(&session, time.unix(0, 0), 0) == Scrub_End{}, "ending an inactive session does nothing")
	testing.expect(t, scrub_settle(&session, time.unix(0, 0), false, true, 0, 1.0 / 30, false) == .Inactive, "an inactive session settles nothing")

	_ = scrub_begin(&session, false)
	scrub_show(&session)
	first := scrub_end(&session, time.unix(0, 1), 5)
	testing.expect(t, first.hold, "the first end holds the release")

	second := scrub_end(&session, time.unix(0, 2), 9)
	testing.expect(t, second == Scrub_End{}, "a repeated end does nothing")
	expect_near(t, session.scrub_release_time, 5, "the repeated end keeps the recorded time")
	testing.expect(t, time.diff(session.scrub_release_at, time.unix(0, 1)) == 0, "the repeated end keeps the recorded start")
}
