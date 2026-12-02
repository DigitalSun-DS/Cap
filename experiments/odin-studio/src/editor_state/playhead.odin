package editor_state

import "core:math"

Playhead_Mark :: struct {
	x:     i32,
	valid: bool,
}

playhead_pixel :: proc(view: View, playhead: f64, width: f32) -> i32 {
	return i32(math.round(x_at(view, playhead, width)))
}

playhead_repaint :: proc(mark: Playhead_Mark, x: i32) -> bool {
	if !mark.valid {
		return true
	}
	delta := x - mark.x
	if delta < 0 {
		delta = -delta
	}
	return delta >= 1
}
