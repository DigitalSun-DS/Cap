package editor_state

import "core:math"

import "../model"
import "../preview_policy"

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
	Move,
	Track_Move,
	Zoom,
}

Input_Event :: struct {
	kind:   Input_Kind,
	x:      f32,
	y:      f32,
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
	Begin_Move,
	Move_To,
	End_Move,
	Track_Move_To,
	End_Track_Move,
	Deselect_Zoom,
	Begin_Zoom,
	Zoom_To,
	End_Zoom,
	Select_Track,
	Toggle_Track_Mute,
	Toggle_Track_Hidden,
	Toggle_Track_Locked,
	Cycle_Track_Gain,
	Hover_Edge,
	Zoom,
	Toggle_Play,
	Delete_Selected,
	Split,
	Save,
	Export,
	Render_Frame,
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
	track:   int,
	index:   int,
	edge:    int,
	x:       f32,
	y:       f32,
	time:    f64,
	factor:  f64,
	step:    f64,
	frames:  int,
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
	{"ctrl+shift+e", {kind = .Render_Frame, handled = true}},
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

header_action :: proc(hit: Surface_Hit, x, y: f32) -> Action {
	switch hit.part {
	case .Label:
		return {kind = .Select_Track, track = hit.track, x = x, y = y, handled = true}
	case .Mute:
		return {kind = .Toggle_Track_Mute, track = hit.track, handled = true}
	case .Hidden:
		return {kind = .Toggle_Track_Hidden, track = hit.track, handled = true}
	case .Locked:
		return {kind = .Toggle_Track_Locked, track = hit.track, handled = true}
	case .Gain:
		return {kind = .Cycle_Track_Gain, track = hit.track, handled = true}
	case .None:
	}
	return {}
}

timeline_action :: proc(
	timeline: ^model.Timeline,
	layout: Layout,
	view: View,
	drag: Drag_Mode,
	event: Input_Event,
	width: f32,
) -> Action {
	switch event.kind {
	case .Press:
		if event.button != 1 || timeline == nil || len(timeline.tracks) == 0 {
			return {}
		}
		target := surface_hit(timeline, layout, view, event.x, event.y, width)
		has_clips := model.timeline_clip_count(timeline) > 0
		switch target.surface {
		case .Ruler:
			if !has_clips {
				return {}
			}
			return {kind = .Begin_Scrub, track = -1, index = -1, x = event.x, y = event.y, handled = true}
		case .Zoom:
			if target.region < 0 {
				return {kind = .Deselect_Zoom, handled = true}
			}
			return {
				kind = .Begin_Zoom,
				index = target.region,
				edge = target.edge,
				x = event.x,
				y = event.y,
				time = time_at(view, event.x - layout.header_width, width - layout.header_width),
				handled = true,
			}
		case .Header:
			return header_action(target, event.x, event.y)
		case .Track:
			if target.clip < 0 {
				if !has_clips {
					return {}
				}
				return {kind = .Begin_Scrub, index = -1, track = target.track, x = event.x, y = event.y, handled = true}
			}
			if target.edge != 0 {
				return {
					kind = .Begin_Trim,
					track = target.track,
					index = target.clip,
					edge = target.edge,
					x = event.x,
					y = event.y,
					handled = true,
				}
			}
			return {
				kind = .Begin_Move,
				track = target.track,
				index = target.clip,
				x = event.x,
				y = event.y,
				time = time_at(view, event.x - layout.header_width, width - layout.header_width),
				handled = true,
			}
		case .None:
		}
		return {}
	case .Motion:
		switch drag {
		case .Scrub:
			return {kind = .Scrub_To, x = event.x, y = event.y, handled = true}
		case .Trim:
			return {kind = .Trim_To, x = event.x, y = event.y, handled = true}
		case .Move:
			return {kind = .Move_To, x = event.x, y = event.y, handled = true}
		case .Track_Move:
			return {kind = .Track_Move_To, y = event.y, handled = true}
		case .Zoom:
			return {kind = .Zoom_To, x = event.x, handled = true}
		case .None:
		}
		target := surface_hit(timeline, layout, view, event.x, event.y, width)
		return {kind = .Hover_Edge, track = target.track, index = target.clip, edge = target.edge}
	case .Release:
		switch drag {
		case .Scrub:
			return {kind = .End_Scrub, handled = true}
		case .Trim:
			return {kind = .End_Trim, handled = true}
		case .Move:
			return {kind = .End_Move, handled = true}
		case .Track_Move:
			return {kind = .End_Track_Move, handled = true}
		case .Zoom:
			return {kind = .End_Zoom, handled = true}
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
			step = shift ? -1.0 : 0,
			frames = shift ? 0 : -1,
			handled = true,
		}
	case "Right":
		return {
			kind = .Step_Forward,
			step = shift ? 1.0 : 0,
			frames = shift ? 0 : 1,
			handled = true,
		}
	}
	return {}
}

// The target sits mid-frame so the displayed frame index moves by exactly
// `frames` at any rate, including from an existing mid-frame playhead.
frame_step_time :: proc(at, fps: f64, frames: int) -> f64 {
	index := preview_policy.frame_index(at, fps) + frames
	if index < 0 {
		return 0
	}
	return (f64(index) + 0.5) / preview_policy.rate(fps)
}

step_target :: proc(at, fps: f64, action: Action) -> f64 {
	if action.frames != 0 {
		return frame_step_time(at, fps, action.frames)
	}
	return at + action.step
}

// A backward step can only be served by a seek, so a repeat that arrives while
// the previous seek is still in flight would chase the playhead and drop its
// frame. Wait for the pending frame instead; forward steps walk the prefetch.
step_blocked :: proc(kind: Action_Kind, seek_pending: bool) -> bool {
	return kind == .Step_Backward && seek_pending
}
