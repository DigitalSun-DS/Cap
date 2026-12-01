package editor_state

import "core:math"

import "../model"

Input_Kind :: enum u8 {
	Press,
	Motion,
	Release,
	Wheel,
	Key,
}

Input_Mod :: enum u8 {
	Ctrl,
	Shift,
}

Input_Mods :: bit_set[Input_Mod]

Drag_Mode :: enum u8 {
	None,
	Scrub,
	Trim,
}

Input_Event :: struct {
	kind:   Input_Kind,
	x:      f32,
	button: int,
	wheel:  f32,
	key:    string,
	mods:   Input_Mods,
}

Action_Kind :: enum u8 {
	None,
	Begin_Trim,
	Begin_Scrub,
	Scrub_To,
	End_Scrub,
	Trim_To,
	End_Trim,
	Hover_Edge,
	Zoom,
	Toggle_Play,
	Delete_Selected,
	Split,
	Save,
	Export,
	Open,
	Undo,
	Redo,
	Deselect,
	Home,
	End,
	Step_Backward,
	Step_Forward,
	Pause,
}

Action :: struct {
	kind:    Action_Kind,
	index:   int,
	edge:    int,
	x:       f32,
	factor:  f64,
	step:    f64,
	handled: bool,
}

Shortcut :: struct {
	combo:  string,
	action: Action,
}

SHORTCUTS := [?]Shortcut {
	{"ctrl+z", {kind = .Undo, handled = true}},
	{"ctrl+shift+z", {kind = .Redo, handled = true}},
	{"ctrl+y", {kind = .Redo, handled = true}},
	{"ctrl+s", {kind = .Save, handled = true}},
	{"ctrl+e", {kind = .Export, handled = true}},
	{"ctrl+o", {kind = .Open, handled = true}},
	{"F9", {kind = .Pause, handled = true}},
}

shortcut_combo :: proc(event: Input_Event, buf: []u8) -> string {
	need := len(event.key)
	if .Ctrl in event.mods {
		need += len("ctrl+")
	}
	if .Shift in event.mods {
		need += len("shift+")
	}
	if need > len(buf) {
		return ""
	}
	n := 0
	if .Ctrl in event.mods {
		copy(buf[n:], "ctrl+")
		n += len("ctrl+")
	}
	if .Shift in event.mods {
		copy(buf[n:], "shift+")
		n += len("shift+")
	}
	copy(buf[n:need], event.key)
	return string(buf[:need])
}

shortcut_action :: proc(combo: string) -> (Action, bool) {
	for shortcut in SHORTCUTS {
		if shortcut.combo == combo {
			return shortcut.action, true
		}
	}
	return {}, false
}

timeline_action :: proc(
	track: ^model.Timeline_Track,
	view: View,
	drag: Drag_Mode,
	event: Input_Event,
	width: f32,
) -> Action {
	switch event.kind {
	case .Press:
		if event.button != 1 || track == nil || len(track.clips) == 0 {
			return {}
		}
		target := hit(track, view, event.x, width)
		if target.index < 0 {
			return {kind = .Begin_Scrub, index = -1, x = event.x, handled = true}
		}
		if target.edge != 0 {
			return {
				kind = .Begin_Trim,
				index = target.index,
				edge = target.edge,
				x = event.x,
				handled = true,
			}
		}
		return {kind = .Begin_Scrub, index = target.index, x = event.x, handled = true}
	case .Motion:
		switch drag {
		case .Scrub:
			return {kind = .Scrub_To, x = event.x, handled = true}
		case .Trim:
			return {kind = .Trim_To, x = event.x, handled = true}
		case .None:
		}
		target := hit(track, view, event.x, width)
		return {kind = .Hover_Edge, index = target.index, edge = target.edge}
	case .Release:
		switch drag {
		case .Scrub:
			return {kind = .End_Scrub, handled = true}
		case .Trim:
			return {kind = .End_Trim, handled = true}
		case .None:
		}
		return {}
	case .Wheel:
		return {
			kind = .Zoom,
			x = event.x,
			factor = math.pow(1.2, -f64(event.wheel)),
			handled = true,
		}
	case .Key:
		return key_action(event)
	}
	return {}
}

key_action :: proc(event: Input_Event) -> Action {
	if event.key == "" {
		return {}
	}
	buf: [64]u8
	if action, ok := shortcut_action(shortcut_combo(event, buf[:])); ok {
		return action
	}
	if .Ctrl in event.mods && .Shift in event.mods {
		unshifted := event
		unshifted.mods -= {.Shift}
		if action, ok := shortcut_action(shortcut_combo(unshifted, buf[:])); ok {
			return action
		}
	}
	shift := .Shift in event.mods
	switch event.key {
	case "space":
		return {kind = .Toggle_Play, handled = true}
	case "Delete", "BackSpace":
		return {kind = .Delete_Selected, handled = true}
	case "s":
		return {kind = .Split, handled = true}
	case "Escape":
		return {kind = .Deselect, handled = true}
	case "Home":
		return {kind = .Home, handled = true}
	case "End":
		return {kind = .End, handled = true}
	case "Left":
		return {
			kind = .Step_Backward,
			step = shift ? -1.0 : -1.0 / 30.0,
			handled = true,
		}
	case "Right":
		return {
			kind = .Step_Forward,
			step = shift ? 1.0 : 1.0 / 30.0,
			handled = true,
		}
	}
	return {}
}
