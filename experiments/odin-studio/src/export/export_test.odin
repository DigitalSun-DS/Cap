package export

import "core:math"
import "core:strings"
import "core:testing"

import "../model"
import "../scene"

expect_rate :: proc(t: ^testing.T, actual, expected: f64, label: string) {
	testing.expectf(t, abs(actual - expected) < 1e-6, "%s: got %v, want %v", label, actual, expected)
}

test_audio_graph :: proc(t: ^testing.T, timeline: ^model.Timeline) -> string {
	plan, ok := plan_build(timeline)
	testing.expect(t, ok, "the timeline builds an export plan")
	defer plan_destroy(&plan)

	builder := strings.builder_make()
	defer strings.builder_destroy(&builder)
	write_audio_graph(&builder, &plan, timeline.sources[:])
	return strings.clone(strings.to_string(builder))
}

@(test)
test_atempo_chains_out_of_range_speeds :: proc(t: ^testing.T) {
	builder: strings.Builder
	strings.builder_init(&builder)
	defer strings.builder_destroy(&builder)

	write_atempo(&builder, 1)
	testing.expect(t, strings.to_string(builder) == "", "normal speed needs no filter")

	write_atempo(&builder, 4)
	testing.expect(t, strings.contains(strings.to_string(builder), ",atempo=2,atempo=2.000000"), "fast speeds chain")

	strings.builder_reset(&builder)
	write_atempo(&builder, 0.25)
	testing.expect(t, strings.contains(strings.to_string(builder), ",atempo=0.5,atempo=0.500000"), "slow speeds chain")

	strings.builder_reset(&builder)
	write_atempo(&builder, 0)
	write_atempo(&builder, math.nan_f64())
	write_atempo(&builder, math.inf_f64(1))
	testing.expect(t, strings.to_string(builder) == "", "invalid speeds emit nothing")
}

@(test)
test_segments_output_duration_sums_speed :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	track := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(track, 0, 0, 2, 1)
	_ = model.track_add_clip(track, 0, 0, 4, 2)
	_ = model.track_add_clip(track, 0, 0, 1, 0.5)

	segments, ok := scene.segments(&timeline)
	testing.expect(t, ok, "the timeline projects segments")
	defer delete(segments)
	expect_rate(t, segments[len(segments) - 1].output_end, 6.0, "output duration")
}

add_audio_track :: proc(t: ^testing.T, timeline: ^model.Timeline, gain: f32, muted: bool) -> ^model.Timeline_Track {
	track := model.timeline_track(timeline, model.timeline_add_track(timeline, .Audio))
	testing.expect(t, track != nil, "the audio track is added")
	track.gain = gain
	track.muted = muted
	return track
}

@(test)
test_plan_takes_segments_from_the_program_track :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	base := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(base, 0, 0, 2, 1)
	upper := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(upper, 0, 0, 4, 1)
	add_audio_track(t, &timeline, 0.5, false)

	plan, ok := plan_build(&timeline)
	defer plan_destroy(&plan)
	testing.expect(t, ok, "the plan builds")
	testing.expect_value(t, plan.program_track, 0)
	testing.expect_value(t, len(plan.segments), 1)
	expect_rate(t, plan.segments[0].source_out, 2.0, "program clip end")
	expect_rate(t, plan.total_duration, 4.0, "plan reaches the longest visible track")
	testing.expect(t, plan_pads_audio(&plan), "the program audio is padded to the upper layer's end")
}

@(test)
test_plan_audio_places_tracks_in_output_time :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	base := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(base, 0, 0, 2, 1)
	_ = model.track_add_clip(base, 0, 2, 4, 1)
	music := add_audio_track(t, &timeline, 0.5, false)
	_ = model.track_add_clip(music, 0, 1, 3, 2)
	_ = model.track_add_clip(music, 0, 4, 5, 1)

	plan, ok := plan_build(&timeline)
	defer plan_destroy(&plan)
	testing.expect(t, ok, "the plan builds")
	testing.expect_value(t, len(plan.audio), 2)
	expect_rate(t, plan.audio[0].output_start, 0.0, "first audio clip start")
	expect_rate(t, plan.audio[0].output_end, 1.0, "first audio clip end")
	expect_rate(t, plan.audio[0].source_in, 1.0, "first audio clip source in")
	expect_rate(t, plan.audio[0].source_out, 3.0, "first audio clip source out")
	expect_rate(t, f64(plan.audio[0].gain), 0.5, "first audio clip gain")
	expect_rate(t, plan.audio[1].output_start, 1.0, "second audio clip start")
	expect_rate(t, plan.audio[1].speed, 1.0, "second audio clip speed")
}

@(test)
test_plan_audio_skips_unheard_tracks :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	_ = model.timeline_add_source(&timeline, "silent.mp4", 10, 1920, 1080, 30, .Absent)
	base := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(base, 0, 0, 2, 1)

	muted := add_audio_track(t, &timeline, 1, true)
	_ = model.track_add_clip(muted, 0, 0, 2, 1)
	silent_gain := add_audio_track(t, &timeline, 0, false)
	_ = model.track_add_clip(silent_gain, 0, 0, 2, 1)
	no_audio_source := add_audio_track(t, &timeline, 1, false)
	_ = model.track_add_clip(no_audio_source, 1, 0, 2, 1)
	heard := add_audio_track(t, &timeline, 0.75, false)
	_ = model.track_add_clip(heard, 0, 0, 2, 1)

	plan, ok := plan_build(&timeline)
	defer plan_destroy(&plan)
	testing.expect(t, ok, "the plan builds")
	testing.expect_value(t, len(plan.audio), 2)
	heard_only := plan_audio_heard(plan.audio, timeline.sources[:])
	testing.expect_value(t, len(heard_only), 1)
	expect_rate(t, f64(heard_only[0].gain), 0.75, "only the audible track is mixed")
}

@(test)
test_plan_audio_heard_requires_present_audio :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "present.mp4", 10, 1920, 1080, 30, .Present)
	_ = model.timeline_add_source(&timeline, "unknown.mp4", 10, 1920, 1080, 30)
	_ = model.timeline_add_source(&timeline, "absent.mp4", 10, 1920, 1080, 30, .Absent)
	base := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(base, 0, 0, 2, 1)

	present := add_audio_track(t, &timeline, 1, false)
	_ = model.track_add_clip(present, 0, 0, 2, 1)
	unknown := add_audio_track(t, &timeline, 1, false)
	_ = model.track_add_clip(unknown, 1, 0, 2, 1)
	absent := add_audio_track(t, &timeline, 1, false)
	_ = model.track_add_clip(absent, 2, 0, 2, 1)

	plan, ok := plan_build(&timeline)
	defer plan_destroy(&plan)
	testing.expect(t, ok, "the plan builds")
	heard := plan_audio_heard(plan.audio, timeline.sources[:])
	testing.expect_value(t, len(heard), 1)
	testing.expect_value(t, heard[0].source, 0)
}

@(test)
test_source_needs_probe_follows_metadata_and_audio_state :: proc(t: ^testing.T) {
	complete := model.Timeline_Source{duration = 4, width = 1920, height = 1080, fps = 30}
	present := complete
	present.audio_state = .Present
	absent := complete
	absent.audio_state = .Absent
	unknown := complete

	testing.expect(t, !source_needs_probe(present), "complete present audio does not need a probe")
	testing.expect(t, !source_needs_probe(absent), "complete absent audio does not need a probe")
	testing.expect(t, source_needs_probe(unknown), "complete unknown audio needs a probe")

	no_width := present
	no_width.width = 0
	testing.expect(t, source_needs_probe(no_width), "a missing width needs a probe")
	no_height := present
	no_height.height = 0
	testing.expect(t, source_needs_probe(no_height), "a missing height needs a probe")
	no_fps := present
	no_fps.fps = 0
	testing.expect(t, source_needs_probe(no_fps), "a missing fps needs a probe")
	nan_duration := present
	nan_duration.duration = math.nan_f64()
	testing.expect(t, source_needs_probe(nan_duration), "a non-finite duration needs a probe")
	zero_duration := present
	zero_duration.duration = 0
	testing.expect(t, source_needs_probe(zero_duration), "a zero duration needs a probe")
	negative_duration := present
	negative_duration.duration = -1
	testing.expect(t, source_needs_probe(negative_duration), "a negative duration needs a probe")
}

@(test)
test_plan_layers_project_tracks_above_the_program :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	_ = model.timeline_add_source(&timeline, "b.mp4", 10, 1920, 1080, 30, .Present)
	base := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(base, 0, 0, 2, 1)
	upper := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(upper, 1, 0, 4, 1)

	plan, ok := plan_build(&timeline)
	defer plan_destroy(&plan)
	testing.expect(t, ok, "the plan builds")
	testing.expect_value(t, len(plan.layers), 1)
	testing.expect_value(t, plan.layers[0].track, 1)
	testing.expect_value(t, len(plan.layers[0].segments), 1)
	expect_rate(t, plan.layers[0].segments[0].output_end, 4.0, "layer clip end")
	testing.expect(t, plan_has_layers(&plan), "the plan reports its layers")
}

@(test)
test_plan_layers_skip_a_fully_covered_layer :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	base := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(base, 0, 0, 2, 1)
	middle := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(middle, 0, 0, 2, 1)
	top := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(top, 0, 0, 2, 1)

	plan, ok := plan_build(&timeline)
	defer plan_destroy(&plan)
	testing.expect(t, ok, "the plan builds")
	testing.expect_value(t, len(plan.layers), 1)
	testing.expect_value(t, plan.layers[0].track, 2)
}

@(test)
test_plan_layers_keep_a_partially_covered_layer :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	base := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(base, 0, 0, 4, 1)
	middle := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(middle, 0, 0, 4, 1)
	top := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(top, 0, 0, 2, 1)

	plan, ok := plan_build(&timeline)
	defer plan_destroy(&plan)
	testing.expect(t, ok, "the plan builds")
	testing.expect_value(t, len(plan.layers), 2)
	testing.expect_value(t, plan.layers[0].track, 1)
	testing.expect_value(t, plan.layers[1].track, 2)
}

@(test)
test_plan_layers_skip_hidden_tracks :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	base := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(base, 0, 0, 2, 1)
	upper := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(upper, 0, 0, 2, 1)
	upper.hidden = true

	plan, ok := plan_build(&timeline)
	defer plan_destroy(&plan)
	testing.expect(t, ok, "the plan builds")
	testing.expect_value(t, len(plan.layers), 0)
	testing.expect(t, !plan_has_layers(&plan), "a hidden track is not a layer")
}

@(test)
test_spans_cover_merges_adjacent_ranges :: proc(t: ^testing.T) {
	spans := []Span{{start = 0, end = 1}, {start = 1, end = 2}}
	testing.expect(t, spans_cover(spans, 0, 2), "adjacent spans cover the whole range")
	testing.expect(t, spans_cover(spans, 0.5, 1.5), "a range inside the union is covered")
	testing.expect(t, !spans_cover(spans, 0.5, 2.5), "a range beyond the union is not covered")
	testing.expect(t, !spans_cover(spans, 2, 3), "an uncovered range is rejected")
}

@(test)
test_layer_clip_validation_messages :: proc(t: ^testing.T) {
	sources := []model.Timeline_Source{{path = "a.mp4", duration = 10}}
	out_of_range := scene.Segment{source = 3, source_in = 0, source_out = 1, speed = 1}
	range_err := validate_video_segment(out_of_range, sources, "layer clip", 2)
	testing.expect(t, strings.contains(range_err, "layer clip 2 references source 3"), "the layer error names the clip and source")
	delete(range_err)

	negative := scene.Segment{source = 0, source_in = -1, source_out = 1, speed = 1}
	negative_err := validate_video_segment(negative, sources, "layer clip", 0)
	testing.expect(t, strings.contains(negative_err, "layer clip 0 starts before zero"), "a negative trim fails")
	delete(negative_err)

	empty := scene.Segment{source = 0, source_in = 1, source_out = 1, speed = 1}
	empty_err := validate_video_segment(empty, sources, "layer clip", 1)
	testing.expect(t, strings.contains(empty_err, "layer clip 1 has a non-positive source span"), "an empty trim fails")
	delete(empty_err)

	overrun := scene.Segment{source = 0, source_in = 0, source_out = 30, speed = 1}
	overrun_err := segment_duration_error(overrun, sources, "layer clip", 4)
	testing.expect(t, strings.contains(overrun_err, "layer clip 4 ends at 30.000 s"), "an overrun names the layer clip")
	delete(overrun_err)
}

@(test)
test_plan_skips_an_empty_visible_track :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	base := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(base, 0, 0, 2, 1)
	_ = model.timeline_add_track(&timeline, .Media)
	upper := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(upper, 0, 0, 2, 1)

	plan, ok := plan_build(&timeline)
	defer plan_destroy(&plan)
	testing.expect(t, ok, "an empty visible track does not fail the plan")
	testing.expect_value(t, len(plan.layers), 1)
	testing.expect_value(t, plan.layers[0].track, 2)
}

@(test)
test_plan_chooses_the_first_track_with_clips :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	_ = model.timeline_add_track(&timeline, .Media)
	second := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(second, 0, 0, 2, 1)

	plan, ok := plan_build(&timeline)
	defer plan_destroy(&plan)
	testing.expect(t, ok, "the plan builds")
	testing.expect_value(t, plan.program_track, 1)
	expect_rate(t, plan.total_duration, 2.0, "the empty track adds no duration")
}

@(test)
test_plan_rejects_an_invalid_upper_track :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	base := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(base, 0, 0, 2, 1)
	upper := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(upper, 7, 0, 2, 1)

	plan, ok := plan_build(&timeline)
	defer plan_destroy(&plan)
	testing.expect(t, !ok, "a visible upper track with an invalid clip fails the plan")
	testing.expect_value(t, len(plan.layers), 0)
}

@(test)
test_plan_excludes_a_hidden_track_from_the_duration :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	base := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(base, 0, 0, 2, 1)
	hidden := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(hidden, 0, 0, 4, 1)
	hidden.hidden = true

	plan, ok := plan_build(&timeline)
	defer plan_destroy(&plan)
	testing.expect(t, ok, "the plan builds")
	expect_rate(t, plan.total_duration, 2.0, "a hidden track does not extend the export")
	testing.expect_value(t, len(plan.layers), 0)
}

@(test)
test_plan_uses_the_scene_program_track :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	_ = model.timeline_add_track(&timeline, .Audio)
	hidden := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(hidden, 0, 0, 2, 1)
	hidden.hidden = true
	visible := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(visible, 0, 0, 2, 1)

	plan, ok := plan_build(&timeline)
	defer plan_destroy(&plan)
	testing.expect(t, ok, "the plan builds")
	program, has_program := scene.program_track(&timeline)
	testing.expect(t, has_program, "the scene names a program track")
	testing.expect_value(t, plan.program_track, program)
	testing.expect_value(t, plan.program_track, 2)
}

@(test)
test_audio_graph_mixes_audio_tracks :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	_ = model.timeline_add_source(&timeline, "b.mp4", 10, 1920, 1080, 30, .Present)
	track := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(track, 0, 0, 2, 1)
	_ = model.track_add_clip(track, 1, 0, 2, 1)
	music := add_audio_track(t, &timeline, 0.5, false)
	_ = model.track_add_clip(music, 0, 0.5, 1.5, 1)
	_ = model.track_add_clip(music, 1, 0, 1, 1)

	graph := test_audio_graph(t, &timeline)
	defer delete(graph)

	testing.expect(t, strings.contains(graph, "[a0][a1]concat=n=2:v=0:a=1[aout]"), "the program audio concats without video")
	testing.expect(t, strings.contains(graph, ";[2:a]atrim=start=0.500000:end=1.500000"), "the audio clip reads its own input")
	testing.expect(t, strings.contains(graph, ",volume=0.500000"), "the track gain is applied")
	testing.expect(t, strings.contains(graph, ",adelay=1000:all=1[m1]"), "a later clip is delayed to its output time")
	testing.expect(t, strings.contains(graph, "volume=0.500000[m0]"), "a clip at zero needs no delay")
	testing.expect(t, strings.contains(graph, "[aout][m0][m1]amix=inputs=3"), "the program audio and both clips are mixed")
	testing.expect(t, strings.contains(graph, ":normalize=0"), "the mix keeps absolute gains")
	testing.expect(t, strings.contains(graph, "atrim=0:4.000000[aoutmix]"), "the mix is clamped to the output duration")
}

@(test)
test_audio_graph_is_the_audio_half_of_the_mix :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	_ = model.timeline_add_source(&timeline, "b.mp4", 10, 1920, 1080, 30, .Absent)
	track := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(track, 0, 0, 2, 1)
	_ = model.track_add_clip(track, 1, 0, 2, 1)
	music := add_audio_track(t, &timeline, 0.5, false)
	_ = model.track_add_clip(music, 0, 0.5, 1.5, 1)

	graph := test_audio_graph(t, &timeline)
	defer delete(graph)

	testing.expect(t, strings.contains(graph, "[0:a]atrim=start=0.000000:end=2.000000"), "the program audio is trimmed")
	testing.expect(t, strings.contains(graph, "anullsrc=channel_layout=stereo"), "a silent program source becomes silence")
	testing.expect(t, strings.contains(graph, "[a0][a1]concat=n=2:v=0:a=1[aout]"), "the program audio concats without video")
	testing.expect(t, strings.contains(graph, ";[2:a]atrim=start=0.500000:end=1.500000"), "the audio clip reads the input after the segments")
	testing.expect(t, strings.contains(graph, "[aout][m0]amix=inputs=2"), "the program audio and the clip are mixed")
	testing.expect(t, !strings.contains(graph, "[v0]"), "the audio graph has no video chains")
}

@(test)
test_audio_graph_pads_a_short_program :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	base := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(base, 0, 0, 2, 1)
	upper := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(upper, 0, 0, 4, 1)

	graph := test_audio_graph(t, &timeline)
	defer delete(graph)

	testing.expect(t, strings.has_suffix(graph, ";[aout]apad=whole_dur=4.000000,atrim=0:4.000000[aoutmix]"), "the program audio is padded to the visible duration")
}

@(test)
test_plan_has_audio_only_when_there_is_sound :: proc(t: ^testing.T) {	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	_ = model.timeline_add_source(&timeline, "b.mp4", 10, 1920, 1080, 30, .Absent)
	track := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(track, 0, 0, 2, 1)
	_ = model.track_add_clip(track, 1, 0, 2, 1)

	plan, ok := plan_build(&timeline)
	defer plan_destroy(&plan)
	testing.expect(t, ok, "the plan builds")
	testing.expect(t, plan_has_audio(&plan, timeline.sources[:]), "a present program source has audio")

	// Drop the audible segment: only the muted source remains.
	_ = model.track_delete(track, 0)
	plan_destroy(&plan)
	plan, ok = plan_build(&timeline)
	testing.expect(t, ok, "the plan rebuilds")
	testing.expect(t, !plan_has_audio(&plan, timeline.sources[:]), "silent sources without tracks have no audio")

	music := add_audio_track(t, &timeline, 1, false)
	_ = model.track_add_clip(music, 1, 0, 1, 1)
	plan_destroy(&plan)
	plan, ok = plan_build(&timeline)
	testing.expect(t, ok, "the plan rebuilds with a track")
	testing.expect(t, plan_has_audio(&plan, timeline.sources[:]), "an audio-track clip has audio")
}

@(test)
test_audio_feed_keeps_split_sample_frames :: proc(t: ^testing.T) {
	feed: Audio_Feed
	merged: [AUDIO_PCM_BYTES_PER_FRAME]u8
	first := []u8{1, 2, 3, 4, 5, 6}
	spans, count := audio_feed_chunk(&feed, first, merged[:])
	testing.expect_value(t, count, 1)
	testing.expect_value(t, len(spans[0].pcm), AUDIO_PCM_BYTES_PER_FRAME)
	testing.expect_value(t, spans[0].pts, i64(0))
	testing.expect_value(t, spans[0].dur, audio_pts(1))

	second := []u8{7, 8}
	spans, count = audio_feed_chunk(&feed, second, merged[:])
	testing.expect_value(t, count, 1)
	testing.expect_value(t, len(spans[0].pcm), AUDIO_PCM_BYTES_PER_FRAME)
	testing.expect_value(t, spans[0].pcm[0], u8(5))
	testing.expect_value(t, spans[0].pcm[1], u8(6))
	testing.expect_value(t, spans[0].pcm[2], u8(7))
	testing.expect_value(t, spans[0].pts, audio_pts(1))
	testing.expect_value(t, spans[0].dur, audio_pts(2) - audio_pts(1))
}

@(test)
test_audio_feed_pts_is_cumulative_and_monotonic :: proc(t: ^testing.T) {
	feed: Audio_Feed
	merged: [AUDIO_PCM_BYTES_PER_FRAME]u8
	chunk: [400]u8
	last_end: i64
	total: i64
	for _ in 0 ..< 100 {
		spans, count := audio_feed_chunk(&feed, chunk[:], merged[:])
		for span in spans[:count] {
			testing.expect_value(t, span.pts, last_end)
			last_end += span.dur
			total += i64(len(span.pcm)) / AUDIO_PCM_BYTES_PER_FRAME
		}
	}
	testing.expect_value(t, feed.frames, total)
	testing.expect_value(t, last_end, audio_pts(total))
}

@(test)
test_audio_feed_flushes_a_padded_tail :: proc(t: ^testing.T) {
	feed: Audio_Feed
	merged: [AUDIO_PCM_BYTES_PER_FRAME]u8
	chunk := []u8{1, 2, 3}
	_, count := audio_feed_chunk(&feed, chunk, merged[:])
	testing.expect_value(t, count, 0)
	span, ok := audio_feed_flush(&feed)
	testing.expect(t, ok, "the tail is padded")
	testing.expect_value(t, span.pcm[0], u8(1))
	testing.expect_value(t, span.pcm[3], u8(0))
	testing.expect_value(t, feed.carry_len, 0)
	_, ok = audio_feed_flush(&feed)
	testing.expect(t, !ok, "a flushed feed has no tail")
}
