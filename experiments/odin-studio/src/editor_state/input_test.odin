package editor_state

import "core:testing"
import "core:strings"

import "../model"

timeline_x :: proc(view: View, seconds: f64, width: f32) -> f32 {
	return x_at(view, seconds, width - TIMELINE_INSET * 2) + TIMELINE_INSET
}

expect_action :: proc(t: ^testing.T, action: Action, kind: Action_Kind, handled: bool, label: string) {
	testing.expectf(t, action.kind == kind, "%s: kind %v, want %v", label, action.kind, kind)
	testing.expectf(t, action.handled == handled, "%s: handled %v, want %v", label, action.handled, handled)
}

press_event :: proc(x: f32, button := 1) -> Input_Event {
	return {kind = .Press, x = x, button = button}
}

motion_event :: proc(x: f32) -> Input_Event {
	return {kind = .Motion, x = x}
}

release_event :: proc(x: f32) -> Input_Event {
	return {kind = .Release, x = x}
}

key_event :: proc(key: string, mods: Input_Mods = {}) -> Input_Event {
	return {kind = .Key, key = key, mods = mods}
}

shortcut_event :: proc(combo: string) -> Input_Event {
	event := Input_Event{kind = .Key}
	rest := combo
	for {
		index := strings.index_byte(rest, '+')
		if index < 0 {
			break
		}
		switch rest[:index] {
		case "ctrl":
			event.mods += {.Ctrl}
		case "shift":
			event.mods += {.Shift}
		}
		rest = rest[index + 1:]
	}
	event.key = rest
	return event
}

@(test)
test_action_press_starts_trim_on_edges_and_scrub_on_bodies :: proc(t: ^testing.T) {
	timeline := three_clips()
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	view := fit(model.track_duration(track))
	width := f32(800)

	start_x := timeline_x(view, 0, width)
	start := timeline_action(track, view, .None, press_event(start_x), width)
	expect_action(t, start, .Begin_Trim, true, "press on a start edge")
	testing.expectf(t, start.index == 0, "start edge index %d, want 0", start.index)
	testing.expectf(t, start.edge == -1, "start edge marker %d, want -1", start.edge)
	expect_near(t, f64(start.x), f64(start_x), "start edge position")

	end_x := timeline_x(view, 6, width)
	end := timeline_action(track, view, .None, press_event(end_x), width)
	expect_action(t, end, .Begin_Trim, true, "press on an end edge")
	testing.expectf(t, end.index == 1, "end edge index %d, want 1", end.index)
	testing.expectf(t, end.edge == 1, "end edge marker %d, want 1", end.edge)
	expect_near(t, f64(end.x), f64(end_x), "end edge position")

	body_x := timeline_x(view, 4, width)
	body := timeline_action(track, view, .None, press_event(body_x), width)
	expect_action(t, body, .Begin_Scrub, true, "press on a clip body")
	testing.expectf(t, body.index == 1, "body index %d, want 1", body.index)
	testing.expectf(t, body.edge == 0, "body edge marker %d, want 0", body.edge)
	expect_near(t, f64(body.x), f64(body_x), "body position")

	empty := timeline_action(track, view, .None, press_event(810), width)
	expect_action(t, empty, .Begin_Scrub, true, "press on the empty track")
	testing.expectf(t, empty.index == -1, "empty press index %d, want -1", empty.index)
	testing.expectf(t, empty.edge == 0, "empty press edge marker %d, want 0", empty.edge)
	expect_near(t, f64(empty.x), 810, "empty press position")
}

@(test)
test_action_press_ignores_other_buttons_and_an_empty_timeline :: proc(t: ^testing.T) {
	timeline := three_clips()
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	view := fit(model.track_duration(track))
	width := f32(800)

	other := timeline_action(track, view, .None, press_event(timeline_x(view, 0, width), 2), width)
	expect_action(t, other, .None, false, "press with the right button")

	empty: model.Timeline
	defer model.timeline_clear(&empty)
	empty_track := model.timeline_track(&empty, model.timeline_add_track(&empty, .Media))
	miss := timeline_action(empty_track, fit(0), .None, press_event(100), width)
	expect_action(t, miss, .None, false, "press with no clips")
}

@(test)
test_action_does_not_mutate_the_timeline :: proc(t: ^testing.T) {
	timeline := three_clips()
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	view := fit(model.track_duration(track))
	width := f32(800)
	before := model.track_duration(track)
	count := len(track.clips)

	_ = timeline_action(track, view, .Trim, press_event(timeline_x(view, 0, width)), width)
	_ = timeline_action(track, view, .Scrub, motion_event(120), width)
	_ = timeline_action(track, view, .Trim, motion_event(240), width)
	_ = timeline_action(track, view, .None, release_event(240), width)
	_ = timeline_action(track, view, .None, {kind = .Wheel, wheel = 1}, width)
	_ = timeline_action(track, view, .None, key_event("Delete"), width)

	testing.expectf(t, len(track.clips) == count, "clip count %d, want %d", len(track.clips), count)
	expect_near(t, model.track_duration(track), before, "timeline duration after input")
}

@(test)
test_action_motion_follows_the_drag_mode :: proc(t: ^testing.T) {
	timeline := three_clips()
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	view := fit(model.track_duration(track))
	width := f32(800)

	scrub := timeline_action(track, view, .Scrub, motion_event(300), width)
	expect_action(t, scrub, .Scrub_To, true, "motion during a scrub")
	expect_near(t, f64(scrub.x), 300, "scrub position")

	trim := timeline_action(track, view, .Trim, motion_event(320), width)
	expect_action(t, trim, .Trim_To, true, "motion during a trim")
	expect_near(t, f64(trim.x), 320, "trim position")

	edge := timeline_action(track, view, .None, motion_event(timeline_x(view, 6, width)), width)
	expect_action(t, edge, .Hover_Edge, false, "hover over an end edge")
	testing.expectf(t, edge.index == 1 && edge.edge == 1, "hover index %d edge %d, want 1 and 1", edge.index, edge.edge)

	body := timeline_action(track, view, .None, motion_event(timeline_x(view, 4, width)), width)
	expect_action(t, body, .Hover_Edge, false, "hover over a body")
	testing.expectf(t, body.index == 1 && body.edge == 0, "hover index %d edge %d, want 1 and 0", body.index, body.edge)

	empty := timeline_action(track, view, .None, motion_event(810), width)
	expect_action(t, empty, .Hover_Edge, false, "hover over the empty track")
	testing.expectf(t, empty.index == -1 && empty.edge == 0, "hover index %d edge %d, want -1 and 0", empty.index, empty.edge)
}

@(test)
test_action_release_ends_the_active_drag :: proc(t: ^testing.T) {
	timeline := three_clips()
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	view := fit(model.track_duration(track))
	width := f32(800)

	scrub := timeline_action(track, view, .Scrub, release_event(300), width)
	expect_action(t, scrub, .End_Scrub, true, "release during a scrub")

	trim := timeline_action(track, view, .Trim, release_event(300), width)
	expect_action(t, trim, .End_Trim, true, "release during a trim")

	idle := timeline_action(track, view, .None, release_event(300), width)
	expect_action(t, idle, .None, false, "release without a drag")
}

@(test)
test_action_wheel_zooms_with_the_event_delta :: proc(t: ^testing.T) {
	timeline := three_clips()
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	view := fit(model.track_duration(track))
	width := f32(800)

	near := timeline_action(track, view, .None, {kind = .Wheel, x = 300, wheel = 1}, width)
	expect_action(t, near, .Zoom, true, "wheel up")
	expect_near(t, near.factor, 1.0 / 1.2, "wheel up factor")
	expect_near(t, f64(near.x), 300, "wheel anchor")

	out := timeline_action(track, view, .None, {kind = .Wheel, x = 420, wheel = -2}, width)
	expect_action(t, out, .Zoom, true, "wheel down")
	expect_near(t, out.factor, 1.44, "wheel down factor")
	expect_near(t, f64(out.x), 420, "wheel anchor")

	empty: model.Timeline
	defer model.timeline_clear(&empty)
	empty_track := model.timeline_track(&empty, model.timeline_add_track(&empty, .Media))
	miss := timeline_action(empty_track, fit(0), .None, {kind = .Wheel, wheel = 1}, width)
	expect_action(t, miss, .Zoom, true, "wheel with no clips")
}

@(test)
test_action_keys_playback_and_edit :: proc(t: ^testing.T) {
	timeline := three_clips()
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	view := fit(model.track_duration(track))
	width := f32(800)

	expect_action(t, timeline_action(track, view, .None, key_event("space"), width), .Toggle_Play, true, "space")
	expect_action(
		t,
		timeline_action(track, view, .None, key_event("space", Input_Mods{.Ctrl, .Shift}), width),
		.Toggle_Play,
		true,
		"ctrl shift space",
	)
	expect_action(
		t,
		timeline_action(track, view, .None, key_event("Delete"), width),
		.Delete_Selected,
		true,
		"Delete",
	)
	expect_action(
		t,
		timeline_action(track, view, .None, key_event("BackSpace"), width),
		.Delete_Selected,
		true,
		"BackSpace",
	)
	expect_action(t, timeline_action(track, view, .None, key_event("s"), width), .Split, true, "s")
	expect_action(
		t,
		timeline_action(track, view, .None, key_event("s", Input_Mods{.Ctrl}), width),
		.Save,
		true,
		"ctrl s",
	)
	expect_action(
		t,
		timeline_action(track, view, .None, key_event("s", Input_Mods{.Ctrl, .Shift}), width),
		.Save,
		true,
		"ctrl shift s",
	)
}

@(test)
test_action_keys_file_and_history :: proc(t: ^testing.T) {
	timeline := three_clips()
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	view := fit(model.track_duration(track))
	width := f32(800)

	expect_action(
		t,
		timeline_action(track, view, .None, key_event("e", Input_Mods{.Ctrl}), width),
		.Export,
		true,
		"ctrl e",
	)
	expect_action(t, timeline_action(track, view, .None, key_event("e"), width), .None, false, "e")
	expect_action(
		t,
		timeline_action(track, view, .None, key_event("o", Input_Mods{.Ctrl}), width),
		.Open,
		true,
		"ctrl o",
	)
	expect_action(t, timeline_action(track, view, .None, key_event("o"), width), .None, false, "o")

	expect_action(
		t,
		timeline_action(track, view, .None, key_event("z", Input_Mods{.Ctrl}), width),
		.Undo,
		true,
		"ctrl z",
	)
	expect_action(
		t,
		timeline_action(track, view, .None, key_event("z", Input_Mods{.Ctrl, .Shift}), width),
		.Redo,
		true,
		"ctrl shift z",
	)
	expect_action(t, timeline_action(track, view, .None, key_event("z"), width), .None, false, "z")
	expect_action(
		t,
		timeline_action(track, view, .None, key_event("y", Input_Mods{.Ctrl}), width),
		.Redo,
		true,
		"ctrl y",
	)
	expect_action(t, timeline_action(track, view, .None, key_event("y"), width), .None, false, "y")
}

@(test)
test_action_keys_navigation :: proc(t: ^testing.T) {
	timeline := three_clips()
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	view := fit(model.track_duration(track))
	width := f32(800)

	expect_action(
		t,
		timeline_action(track, view, .None, key_event("Escape"), width),
		.Deselect,
		true,
		"Escape",
	)
	expect_action(t, timeline_action(track, view, .None, key_event("Home"), width), .Home, true, "Home")
	expect_action(t, timeline_action(track, view, .None, key_event("End"), width), .End, true, "End")

	back := timeline_action(track, view, .None, key_event("Left"), width)
	expect_action(t, back, .Step_Backward, true, "Left")
	expect_near(t, back.step, -1.0 / 30.0, "Left step")

	back_second := timeline_action(track, view, .None, key_event("Left", Input_Mods{.Shift}), width)
	expect_action(t, back_second, .Step_Backward, true, "shift Left")
	expect_near(t, back_second.step, -1.0, "shift Left step")

	forward := timeline_action(track, view, .None, key_event("Right"), width)
	expect_action(t, forward, .Step_Forward, true, "Right")
	expect_near(t, forward.step, 1.0 / 30.0, "Right step")

	forward_second := timeline_action(track, view, .None, key_event("Right", Input_Mods{.Shift}), width)
	expect_action(t, forward_second, .Step_Forward, true, "shift Right")
	expect_near(t, forward_second.step, 1.0, "shift Right step")

	expect_action(t, timeline_action(track, view, .None, key_event(""), width), .None, false, "empty key")
}

@(test)
test_action_leaves_unmapped_input_unhandled :: proc(t: ^testing.T) {
	timeline := three_clips()
	defer model.timeline_clear(&timeline)
	track := model.timeline_track(&timeline, 0)
	view := fit(model.track_duration(track))
	width := f32(800)

	for key in ([]string{"q", "A", "Space", "Enter", "F1", "tab"}) {
		expect_action(t, timeline_action(track, view, .None, key_event(key), width), .None, false, key)
	}
	expect_action(
		t,
		timeline_action(track, view, .None, key_event("p", Input_Mods{.Ctrl}), width),
		.None,
		false,
		"ctrl p",
	)
	expect_action(
		t,
		timeline_action(track, view, .None, {kind = Input_Kind(9)}, width),
		.None,
		false,
		"unknown input kind",
	)
}

@(test)
test_shortcut_table_resolves_through_key_action :: proc(t: ^testing.T) {
	for shortcut in SHORTCUTS {
		action := key_action(shortcut_event(shortcut.combo))
		testing.expectf(
			t,
			action == shortcut.action,
			"%s: got %v, want %v",
			shortcut.combo,
			action,
			shortcut.action,
		)
	}
	expect_action(t, key_action(key_event("space")), .Toggle_Play, true, "space")
	expect_action(t, key_action(key_event("s")), .Split, true, "s")
	expect_action(t, key_action(key_event("e")), .None, false, "e")
}
