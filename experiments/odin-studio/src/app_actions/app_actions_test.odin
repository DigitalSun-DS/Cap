package app_actions

import "core:strings"
import "core:testing"

@(test)
test_clamp_choice_bounds :: proc(t: ^testing.T) {
	testing.expect(t, clamp_choice(0, 0) == 0, "an empty list reports zero")
	testing.expect(t, clamp_choice(4, 0) == 0, "an empty list ignores the choice")
	testing.expect(t, clamp_choice(-3, 2) == 0, "a negative choice clamps to zero")
	testing.expect(t, clamp_choice(1, 2) == 1, "a valid choice is kept")
	testing.expect(t, clamp_choice(9, 2) == 1, "a large choice clamps to the last index")
}

@(test)
test_refreshed_choice_tracks_the_identity :: proc(t: ^testing.T) {
	ids := [3]i64{101, 202, 303}
	testing.expect(t, refreshed_choice(-1, ids[:]) == 0, "no previous selection starts at zero")
	testing.expect(t, refreshed_choice(202, ids[:]) == 1, "a surviving id keeps its index")
	testing.expect(t, refreshed_choice(303, ids[:]) == 2, "the last id keeps its index")
	testing.expect(t, refreshed_choice(404, ids[:]) == 0, "a vanished id falls back to zero")
	testing.expect(t, refreshed_choice(101, nil) == 0, "an empty list falls back to zero")
}

@(test)
test_source_index_requires_a_selectable_source :: proc(t: ^testing.T) {
	index, ok := source_index(.Display, 0, 0, 3, false)
	testing.expect(t, !ok, "no displays cannot produce a source")
	testing.expect(t, index == 0, "the failed index is zero")

	index, ok = source_index(.Display, 7, 4, 0, false)
	testing.expect(t, ok, "a display list can produce a source")
	testing.expect(t, index == 3, "the display choice clamps")

	_, ok = source_index(.Window, 0, 4, 0, true)
	testing.expect(t, !ok, "no windows cannot produce a source")

	index, ok = source_index(.Window, 1, 4, 3, false)
	testing.expect(t, ok, "a window list can produce a source")
	testing.expect(t, index == 1, "the window choice is kept")

	_, ok = source_index(.Area, 0, 4, 3, false)
	testing.expect(t, !ok, "an unset area cannot produce a source")

	_, ok = source_index(.Area, 9, 0, 0, true)
	testing.expect(t, ok, "a set area produces a source regardless of counts")
}

@(test)
test_recording_stats_text_shows_elapsed_and_counts :: proc(t: ^testing.T) {
	buf: [128]u8
	stats := Recording_Stats{captured_frames = 100, encoded_frames = 98, queue_drops = 2}
	text := recording_stats_text(buf[:], true, 65, stats)
	testing.expect(
		t,
		text == "Recording 01:05 · captured 100 · encoded 98 · drops 2",
		"an active recording shows elapsed, captured, encoded and drops",
	)

	text = recording_stats_text(buf[:], false, 65, stats)
	testing.expect(t, text == "Idle", "an inactive recording is idle regardless of stale counts")

	text = recording_stats_text(buf[:], true, 0, Recording_Stats{})
	testing.expect(
		t,
		text == "Recording 00:00 · captured 0 · encoded 0 · drops 0",
		"zero stats still render a readout",
	)

	negative := Recording_Stats{captured_frames = -3, encoded_frames = -1}
	text = recording_stats_text(buf[:], true, -5, negative)
	testing.expect(
		t,
		text == "Recording 00:00 · captured 0 · encoded 0 · drops 0",
		"negative values clamp to zero",
	)
}

@(test)
test_capture_note_text_surfaces_failure_and_note :: proc(t: ^testing.T) {
	buf: [256]u8
	note := "partial recording preserved: C:\\recordings\\capture-1.mp4"
	text := capture_note_text(buf[:], "encoder stalled", note)
	testing.expect(t, strings.contains(text, "encoder stalled"), "the failure stays visible beside the note")
	testing.expect(t, strings.contains(text, note), "the preserved-path note stays visible beside the failure")
	testing.expect(
		t,
		text == "Recording failed: encoder stalled — partial recording preserved: C:\\recordings\\capture-1.mp4",
		"failure and note render together on one line",
	)

	text = capture_note_text(buf[:], "boom", "")
	testing.expect(t, text == "Recording failed: boom", "a lone failure renders the failure text")

	text = capture_note_text(buf[:], "", "a note")
	testing.expect(t, text == "a note", "a note shows verbatim when there is no failure")

	text = capture_note_text(buf[:], "", "")
	testing.expect(t, text == "", "no failure and no note renders empty")
}

@(test)
test_device_refresh_choice_clamps_and_keeps :: proc(t: ^testing.T) {
	names := []string{"Mic A", "Mic B"}

	index, keep_current := device_refresh_choice("mic b", names)
	testing.expect(t, !keep_current, "a surviving device refreshes")
	testing.expect(t, index == 2, "a surviving device keeps its slot past the default entry")

	index, keep_current = device_refresh_choice("Mic C", names)
	testing.expect(t, !keep_current, "a vanished device still refreshes")
	testing.expect(t, index == 0, "a vanished device falls back to the system default")

	index, keep_current = device_refresh_choice("", names)
	testing.expect(t, !keep_current, "the system default refreshes")
	testing.expect(t, index == 0, "the system default stays at zero")

	index, keep_current = device_refresh_choice("Mic A", nil)
	testing.expect(t, keep_current, "an empty enumeration keeps the current selection")
	testing.expect(t, index == 0, "an empty enumeration reports zero")
	testing.expect(t, NO_AUDIO_DEVICES != "", "the empty enumeration has a status")
}

@(test)
test_missing_source_status_matches_the_mode :: proc(t: ^testing.T) {
	testing.expect(t, missing_source_status(.Display) == NO_DISPLAY, "display status")
	testing.expect(t, missing_source_status(.Window) == NO_WINDOW, "window status")
	testing.expect(t, missing_source_status(.Area) == NO_AREA, "area status")
}
