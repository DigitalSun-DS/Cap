package export

import "../model"
import "../scene"

MAX_PLAN_AUDIO_CLIPS :: 4096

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

Render_Plan :: struct {
	program_track:  int,
	segments:       []scene.Segment,
	audio:          []Audio_Clip,
	total_duration: f64,
}

plan_build :: proc(timeline: ^model.Timeline) -> (plan: Render_Plan, ok: bool) {
	plan.program_track = model.timeline_media_track(timeline)
	if plan.program_track < 0 {
		return plan, false
	}
	segments, segments_ok := scene.track_segments(timeline, plan.program_track)
	if !segments_ok || len(segments) == 0 {
		delete(segments)
		return plan, false
	}
	plan.segments = segments
	plan.total_duration = segments[len(segments) - 1].output_end
	plan.audio = plan_audio(timeline)
	return plan, true
}

plan_destroy :: proc(plan: ^Render_Plan) {
	if plan == nil {
		return
	}
	delete(plan.segments)
	delete(plan.audio)
	plan^ = {}
}

plan_mixes_audio :: proc(plan: ^Render_Plan) -> bool {
	return plan != nil && len(plan.audio) > 0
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
		if clip.source < 0 || clip.source >= len(sources) || !sources[clip.source].has_audio {
			continue
		}
		clips[kept] = clip
		kept += 1
	}
	return clips[:kept]
}
