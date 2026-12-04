package export

import "../model"
import "../scene"

MAX_PLAN_AUDIO_CLIPS :: 4096
MAX_PLAN_LAYER_SEGMENTS :: 128

// One audio-track clip placed in output time. The program track's embedded
// audio stays in the concat chain; these are mixed on top of it.
Audio_Clip :: struct {
	source:       int,
	source_in:    f64,
	source_out:   f64,
	speed:        f64,
	output_start: f64,
	output_end:   f64,
	gain:         f32,
}

// One visible media track above the program track. Layers are ordered
// bottom-to-top, the same order `scene.frame_at` draws them in.
Layer_Segments :: struct {
	track:    int,
	segments: []scene.Segment,
}

Render_Plan :: struct {
	program_track:  int,
	segments:       []scene.Segment,
	layers:         []Layer_Segments,
	audio:          []Audio_Clip,
	total_duration: f64,
}

@(private="package")
Span :: struct {
	start: f64,
	end:   f64,
}

@(private="package")
SPAN_EPSILON :: 1e-9

plan_build :: proc(timeline: ^model.Timeline) -> (plan: Render_Plan, ok: bool) {
	program_track := first_visible_media_track(timeline)
	if program_track < 0 {
		return plan, false
	}
	segments, segments_ok := scene.track_segments(timeline, program_track)
	if !segments_ok || len(segments) == 0 {
		delete(segments)
		return plan, false
	}
	layers, layers_ok := plan_layers(timeline, program_track)
	if !layers_ok {
		delete(segments)
		return plan, false
	}
	plan.program_track = program_track
	plan.segments = segments
	plan.layers = layers
	plan.total_duration = max(
		segments[len(segments) - 1].output_end,
		timeline_visible_duration(timeline),
	)
	plan.audio = plan_audio(timeline)
	return plan, true
}

// The first media track preview can draw as its program layer.
first_visible_media_track :: proc(timeline: ^model.Timeline) -> int {
	for &track, index in timeline.tracks {
		if track.kind == .Media && !track.hidden && len(track.clips) > 0 {
			return index
		}
	}
	return -1
}

// The export runs until the longest visible media track ends, not only until
// the program track does: preview lets an upper track that outlasts the program
// play, with black underneath.
timeline_visible_duration :: proc(timeline: ^model.Timeline) -> f64 {
	total := 0.0
	for &track in timeline.tracks {
		if track.kind != .Media || track.hidden {
			continue
		}
		total = max(total, model.track_duration(&track))
	}
	return total
}

plan_destroy :: proc(plan: ^Render_Plan) {
	if plan == nil {
		return
	}
	for &layer in plan.layers {
		delete(layer.segments)
	}
	delete(plan.layers)
	delete(plan.segments)
	delete(plan.audio)
	plan^ = {}
}

plan_mixes_audio :: proc(plan: ^Render_Plan) -> bool {
	return plan != nil && len(plan.audio) > 0
}

plan_has_layers :: proc(plan: ^Render_Plan) -> bool {
	return plan != nil && len(plan.layers) > 0
}

// An upper layer may outlast the program track, so export pads the program
// audio with silence to the visible timeline duration.
plan_pads_audio :: proc(plan: ^Render_Plan) -> bool {
	if plan == nil || len(plan.segments) == 0 {
		return false
	}
	return plan.total_duration > plan.segments[len(plan.segments) - 1].output_end + SPAN_EPSILON
}

// Whether a host should write an audio stream at all: real program audio or an
// audio-track clip. A silent timeline stays video-only.
plan_has_audio :: proc(plan: ^Render_Plan, sources: []model.Timeline_Source) -> bool {
	if plan == nil {
		return false
	}
	if plan_mixes_audio(plan) {
		return true
	}
	for segment in plan.segments {
		if segment.source >= 0 && segment.source < len(sources) &&
		   sources[segment.source].audio_state == .Present {
			return true
		}
	}
	return false
}

// Projects every visible media track above the program track and drops the
// ones a higher opaque layer fully covers: preview starts its draw at the
// topmost opaque layer, so a covered layer can never be seen. Every media
// layer is opaque today (`scene.frame_at` sets opacity to 1).
@(private="package")
plan_layers :: proc(
	timeline: ^model.Timeline,
	program_track: int,
) -> (
	layers: []Layer_Segments,
	ok: bool,
) {
	collected: [dynamic]Layer_Segments
	segment_count := 0
	for track_index in 0 ..< len(timeline.tracks) {
		if track_index <= program_track {
			continue
		}
		track := model.timeline_track(timeline, track_index)
		if track == nil || track.kind != .Media || track.hidden || len(track.clips) == 0 {
			continue
		}
		segments, segments_ok := scene.track_segments(timeline, track_index)
		if !segments_ok || len(segments) == 0 {
			// A visible upper track that cannot project every clip is an error,
			// not a silently dropped layer.
			delete(segments)
			for &layer in collected {
				delete(layer.segments)
			}
			delete(collected)
			return nil, false
		}
		segment_count += len(segments)
		if segment_count > MAX_PLAN_LAYER_SEGMENTS {
			delete(segments)
			for &layer in collected {
				delete(layer.segments)
			}
			delete(collected)
			return nil, false
		}
		append(&collected, Layer_Segments{track = track_index, segments = segments})
	}

	kept := 0
	for index in 0 ..< len(collected) {
		if layer_covered(collected[:], index) {
			delete(collected[index].segments)
			continue
		}
		collected[kept] = collected[index]
		kept += 1
	}
	resize(&collected, kept)
	return collected[:], true
}

@(private="package")
layer_covered :: proc(layers: []Layer_Segments, index: int) -> bool {
	if index < 0 || index >= len(layers) || len(layers[index].segments) == 0 {
		return false
	}
	spans: [dynamic]Span
	defer delete(spans)
	for layer in layers[index + 1:] {
		for segment in layer.segments {
			append(&spans, Span{start = segment.output_start, end = segment.output_end})
		}
	}
	if len(spans) == 0 {
		return false
	}
	for segment in layers[index].segments {
		if !spans_cover(spans[:], segment.output_start, segment.output_end) {
			return false
		}
	}
	return true
}

@(private="package")
spans_cover :: proc(spans: []Span, start, end: f64) -> bool {
	if end <= start + SPAN_EPSILON {
		return true
	}
	cursor := start
	for {
		next := cursor
		for span in spans {
			if span.start <= cursor + SPAN_EPSILON && span.end > next {
				next = span.end
			}
		}
		if next <= cursor + SPAN_EPSILON {
			return false
		}
		cursor = next
		if cursor >= end - SPAN_EPSILON {
			return true
		}
	}
}

@(private="package")
plan_audio :: proc(timeline: ^model.Timeline) -> []Audio_Clip {
	clips: [dynamic]Audio_Clip
	for &track in timeline.tracks {
		if track.kind != .Audio || track.muted || track.gain <= 0 {
			continue
		}
		for clip, clip_index in track.clips {
			if len(clips) >= MAX_PLAN_AUDIO_CLIPS {
				break
			}
			append(
				&clips,
				Audio_Clip {
					source = clip.source,
					source_in = clip.source_in,
					source_out = clip.source_out,
					speed = model.clip_speed(clip),
					output_start = model.track_clip_start(&track, clip_index),
					output_end = model.track_clip_end(&track, clip_index),
					gain = track.gain,
				},
			)
		}
	}
	return clips[:]
}

// The plan is built before the sources are probed, so whether a source carries
// audio is only known here. Compacts in place.
@(private="package")
plan_audio_heard :: proc(clips: []Audio_Clip, sources: []model.Timeline_Source) -> []Audio_Clip {
	kept := 0
	for clip in clips {
		if clip.source < 0 || clip.source >= len(sources) || sources[clip.source].audio_state != .Present {
			continue
		}
		clips[kept] = clip
		kept += 1
	}
	return clips[:kept]
}
