package editor_state

import "core:testing"

@(test)
test_playhead_pixel_quantizes_the_drawn_position :: proc(t: ^testing.T) {
	view := make_view(0, 10)
	testing.expect_value(t, playhead_pixel(view, 0, 100), i32(0))
	testing.expect_value(t, playhead_pixel(view, 5, 100), i32(50))
	testing.expect_value(t, playhead_pixel(view, 10, 100), i32(100))
	testing.expect_value(t, playhead_pixel(make_view(5, 10), 5, 100), i32(0))
}

@(test)
test_playhead_repaint_needs_a_whole_pixel :: proc(t: ^testing.T) {
	mark := Playhead_Mark{x = 20, valid = true}
	testing.expect(t, !playhead_repaint(mark, 20), "the same pixel does not repaint")
	testing.expect(t, playhead_repaint(mark, 21), "moving right repaints")
	testing.expect(t, playhead_repaint(mark, 19), "moving left repaints")
	testing.expect(t, playhead_repaint({}, 20), "an unset mark repaints the first time")
}
