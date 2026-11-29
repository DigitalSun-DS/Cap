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

timeline_action :: proc(
	timeline: ^model.Timeline,
	view: View,
	drag: Drag_Mode,
	event: Input_Event,
	width: f32,
) -> Action {
	switch event.kind {
	case .Press:
		if event.button != 1 || len(timeline.clips) == 0 {
			return {}
		}
		target := hit(timeline, view, event.x, width)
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
		target := hit(timeline, view, event.x, width)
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
	ctrl := .Ctrl in event.mods
	shift := .Shift in event.mods
	switch event.key {
	case "space":
		return {kind = .Toggle_Play, handled = true}
	case "Delete", "BackSpace":
		return {kind = .Delete_Selected, handled = true}
	case "s":
		return {kind = ctrl ? Action_Kind.Save : Action_Kind.Split, handled = true}
	case "e":
		if ctrl {
			return {kind = .Export, handled = true}
		}
	case "o":
		if ctrl {
			return {kind = .Open, handled = true}
		}
	case "z":
		if ctrl {
			return {
				kind = shift ? Action_Kind.Redo : Action_Kind.Undo,
				handled = true,
			}
		}
	case "y":
		if ctrl {
			return {kind = .Redo, handled = true}
		}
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
