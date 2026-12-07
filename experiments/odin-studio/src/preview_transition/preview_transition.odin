package preview_transition

import "../effect"
import "../scene"

SUITE_PATH :: "src/preview_transition"

// The identity of the transition a capture belongs to. A capture is only ever
// used for the exact clip/track/source it was taken from, so a stale texture can
// never be mixed into a different cut.
Token :: struct {
	clip:        int,
	track:       int,
	source:      int,
	from_source: int,
}

// `mixed` counts transition layers drawn with both sides; `missing` counts
// active transition layers drawn with the incoming side only.
Stats :: struct {
	mixed:   u64,
	missing: u64,
}

State :: struct {
	held:  bool,
	token: Token,
	until: f64,
	stats: Stats,
}

token_for :: proc(layer: scene.Layer) -> Token {
	return {
		clip = layer.clip,
		track = layer.track,
		source = layer.source,
		from_source = layer.transition.from_source,
	}
}

// begin records that the outgoing frame was captured for the transition that
// starts at `start`. The window is the incoming clip's crossfade, so the capture
// is dropped once output time passes its end even when no draw observes it.
begin :: proc(state: ^State, layer: scene.Layer, start: f64) {
	if !layer.transition.active {
		return
	}
	duration := f64(effect.crossfade_from_params(layer.transition.ref.params).duration)
	state.held = true
	state.token = token_for(layer)
	state.until = start + duration
}

// resolve classifies the transition layers of one published frame and reports
// which of them have a usable outgoing capture. A mismatch never invalidates a
// capture that another layer may still match; only the window end does.
resolve :: proc(state: ^State, frame: scene.Frame, output: f64, usable: []bool) {
	for index in 0 ..< min(len(usable), frame.count) {
		usable[index] = false
	}
	if state.held && output >= state.until {
		state.held = false
	}
	active := 0
	matched := 0
	for index in 0 ..< frame.count {
		layer := frame.layers[index]
		if !layer.transition.active {
			continue
		}
		active += 1
		if !state.held || state.token != token_for(layer) {
			continue
		}
		matched += 1
		if index < len(usable) {
			usable[index] = true
		}
	}
	state.stats.mixed += u64(matched)
	state.stats.missing += u64(active - matched)
}

// end drops the capture on stop, seek, source change or shutdown.
end :: proc(state: ^State) {
	state.held = false
	state.token = {}
	state.until = 0
}

reset_stats :: proc(state: ^State) {
	state.stats = {}
}
