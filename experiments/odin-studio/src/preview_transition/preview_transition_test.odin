package preview_transition

import "core:testing"

import "../effect"
import "../scene"

transitional_layer :: proc(clip, track, source, from_source: int) -> scene.Layer {
	return {
		clip = clip,
		track = track,
		source = source,
		transition = {
			active = true,
			ref = effect.crossfade_ref({duration = 1.2}),
			from_source = from_source,
		},
	}
}

plain_layer :: proc(clip, track, source: int) -> scene.Layer {
	return {clip = clip, track = track, source = source}
}

frame_of :: proc(layers: ..scene.Layer) -> scene.Frame {
	frame := scene.Frame{count = len(layers)}
	for layer, index in layers {
		frame.layers[index] = layer
	}
	return frame
}

@(test)
test_begin_marks_the_matching_layer :: proc(t: ^testing.T) {
	state: State
	incoming := transitional_layer(1, 0, 1, 0)
	begin(&state, incoming, 2)
	testing.expect(t, state.held, "the capture is held")
	testing.expect(t, abs(state.until - 3.2) < 1e-4, "the window ends after the crossfade duration")

	usable: [scene.MAX_LAYERS]bool
	resolve(&state, frame_of(plain_layer(0, 1, 1), incoming), 2.5, usable[:])
	testing.expect(t, usable[1], "the transition layer uses the capture")
	testing.expect(t, !usable[0], "a plain layer has no outgoing source")
	testing.expect(t, state.held, "the capture survives a matching frame")
	testing.expect_value(t, state.stats.mixed, u64(1))
	testing.expect_value(t, state.stats.missing, u64(0))
}

@(test)
test_a_mismatch_does_not_drop_the_capture :: proc(t: ^testing.T) {
	state: State
	begin(&state, transitional_layer(1, 0, 1, 0), 2)
	usable: [scene.MAX_LAYERS]bool
	resolve(&state, frame_of(transitional_layer(4, 1, 2, 3)), 2.5, usable[:])
	testing.expect(t, state.held, "another track's transition cannot invalidate the capture")
	testing.expect(t, !usable[0], "the other transition has no capture")
	testing.expect_value(t, state.stats.missing, u64(1))

	resolve(&state, frame_of(transitional_layer(1, 0, 1, 0)), 2.6, usable[:])
	testing.expect(t, usable[0], "the original transition still matches")
	testing.expect_value(t, state.stats.mixed, u64(1))
}

@(test)
test_the_window_end_drops_the_capture :: proc(t: ^testing.T) {
	state: State
	begin(&state, transitional_layer(1, 0, 1, 0), 2)
	usable: [scene.MAX_LAYERS]bool
	resolve(&state, frame_of(transitional_layer(1, 0, 1, 0)), 3.3, usable[:])
	testing.expect(t, !state.held, "output past the window end drops the capture")
	testing.expect(t, !usable[0], "a late layer is not mixed")
	testing.expect_value(t, state.stats.missing, u64(1))
}

@(test)
test_no_transition_keeps_the_capture_inside_the_window :: proc(t: ^testing.T) {
	state: State
	begin(&state, transitional_layer(1, 0, 1, 0), 2)
	usable: [scene.MAX_LAYERS]bool
	resolve(&state, frame_of(plain_layer(0, 0, 0)), 2.2, usable[:])
	testing.expect(t, state.held, "a frame without the transition does not invalidate early")
	testing.expect_value(t, state.stats.missing, u64(0))
}

@(test)
test_end_and_reset :: proc(t: ^testing.T) {
	state: State
	begin(&state, transitional_layer(1, 0, 1, 0), 2)
	usable: [scene.MAX_LAYERS]bool
	resolve(&state, frame_of(transitional_layer(1, 0, 1, 0)), 2.5, usable[:])
	end(&state)
	testing.expect(t, !state.held, "end drops the capture")
	testing.expect_value(t, state.token, Token{})
	reset_stats(&state)
	testing.expect_value(t, state.stats, Stats{})
}

@(test)
test_inactive_transition_is_not_captured :: proc(t: ^testing.T) {
	state: State
	begin(&state, plain_layer(1, 0, 1), 2)
	testing.expect(t, !state.held, "a plain layer opens no capture")
}
