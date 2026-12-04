package export

import "core:math"
import "core:strings"
import "core:testing"

import "../cursor"
import "../model"
import "../scene"

expect_rate :: proc(t: ^testing.T, actual, expected: f64, label: string) {
	testing.expectf(t, abs(actual - expected) < 1e-6, "%s: got %v, want %v", label, actual, expected)
}

test_graph :: proc(t: ^testing.T, timeline: ^model.Timeline) -> string {
	return test_graph_at(t, timeline, 30)
}

test_graph_at :: proc(t: ^testing.T, timeline: ^model.Timeline, fps: int) -> string {
	plan, ok := plan_build(timeline)
	testing.expect(t, ok, "the timeline builds an export plan")
	defer plan_destroy(&plan)

	zoom, _ := build_zoom_chunks(timeline, plan.program_track, plan.total_duration, 1920, 1080, fps)
	defer delete(zoom)

	builder := strings.builder_make()
	defer strings.builder_destroy(&builder)
	write_filter_graph(&builder, &plan, timeline.sources[:], zoom[:], 1920, 1080, fps)
	return strings.clone(strings.to_string(builder))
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
test_filter_graph_maps_three_clips :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	_ = model.timeline_add_source(&timeline, "b.mp4", 10, 1920, 1080, 30, .Absent)
	_ = model.timeline_add_source(&timeline, "c.mp4", 10, 1920, 1080, 30, .Present)
	track := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(track, 0, 1, 3, 1)
	_ = model.track_add_clip(track, 1, 0, 2, 2)
	_ = model.track_add_clip(track, 2, 0.5, 4.5, 0.5)

	graph := test_graph(t, &timeline)
	defer delete(graph)

	testing.expect(t, strings.contains(graph, "[0:v]trim=start=1.000000:end=3.000000,setpts=PTS-STARTPTS"), "first clip trims and resets pts")
	testing.expect(t, strings.contains(graph, "[1:v]trim=start=0.000000:end=2.000000,setpts=(PTS-STARTPTS)/2.000000000"), "second clip applies speed")
	testing.expect(t, strings.contains(graph, "anullsrc=channel_layout=stereo:sample_rate=48000,atrim=duration=1.000000"), "missing audio is filled")
	testing.expect(t, strings.contains(graph, "[0:a]atrim=start=1.000000:end=3.000000"), "first clip trims audio")
	testing.expect(t, strings.contains(graph, "[2:a]atrim=start=0.500000:end=4.500000"), "third clip trims audio")
	testing.expect(t, strings.contains(graph, "concat=n=3:v=1:a=1[vout][aout]"), "the graph concats every clip")
}

@(test)
test_filter_graph_splits_two_sources_into_clips :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	_ = model.timeline_add_source(&timeline, "b.mp4", 10, 1920, 1080, 30, .Present)
	track := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(track, 0, 1, 3, 1)
	_ = model.track_add_clip(track, 1, 2, 4, 0.5)

	graph := test_graph(t, &timeline)
	defer delete(graph)

	testing.expect(t, strings.contains(graph, "[0:v]trim=start=1.000000:end=3.000000"), "the first source keeps its trim")
	testing.expect(t, strings.contains(graph, "[1:v]trim=start=2.000000:end=4.000000"), "the second source keeps its trim")
	testing.expect(t, strings.contains(graph, "[0:a]atrim=start=1.000000:end=3.000000"), "the first source keeps its audio trim")
	testing.expect(t, strings.contains(graph, "[1:a]atrim=start=2.000000:end=4.000000"), "the second source keeps its audio trim")
	testing.expect(t, strings.contains(graph, "concat=n=2:v=1:a=1[vout][aout]"), "two segments concat into two inputs")
}

@(test)
test_filter_graph_guards_invalid_speed :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	track := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(track, 0, 0, 2, 0)

	graph := test_graph(t, &timeline)
	defer delete(graph)

	testing.expect(t, strings.contains(graph, "[0:v]trim=start=0.000000:end=2.000000,setpts=PTS-STARTPTS"), "a zero speed falls back to normal speed")
	testing.expect(t, !strings.contains(graph, "atempo="), "a zero speed emits no atempo")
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
test_filter_graph_overlays_upper_layers :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	_ = model.timeline_add_source(&timeline, "b.mp4", 10, 1920, 1080, 30, .Present)
	base := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(base, 0, 0, 2, 1)
	upper := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(upper, 1, 0, 1, 1)
	_ = model.track_add_clip(upper, 1, 1, 2, 1)
	music := add_audio_track(t, &timeline, 1, false)
	_ = model.track_add_clip(music, 0, 0, 2, 1)

	graph := test_graph(t, &timeline)
	defer delete(graph)

	testing.expect(t, strings.contains(graph, "concat=n=1:v=1:a=1[vprog][aout]"), "the program concat feeds the overlay")
	testing.expect(t, strings.contains(graph, "[1:v]trim=start=0.000000:end=1.000000,setpts=PTS-STARTPTS+0.000000/TB"), "the first layer clip starts at output zero")
	testing.expect(t, strings.contains(graph, "[2:v]trim=start=1.000000:end=2.000000,setpts=PTS-STARTPTS+1.000000/TB"), "the second layer clip is shifted to its output time")
	testing.expect(t, strings.contains(graph, ";[vprog][l0]overlay=eof_action=pass:enable='between(t,0.000000,1.000000)'[vlay0]"), "the first overlay enables over its span")
	testing.expect(t, strings.contains(graph, ";[vlay0][l1]overlay=eof_action=pass:enable='between(t,1.000000,2.000000)'[vout]"), "the last overlay closes the chain")
	testing.expect(t, strings.contains(graph, ";[3:a]atrim=start=0.000000:end=2.000000"), "the audio input index follows the layer inputs")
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
test_filter_graph_overlays_use_the_layer_speed :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	base := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(base, 0, 0, 2, 1)
	upper := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(upper, 0, 0, 1, 1)
	_ = model.track_add_clip(upper, 0, 0, 2, 2)

	graph := test_graph(t, &timeline)
	defer delete(graph)

	testing.expect(t, strings.contains(graph, "[2:v]trim=start=0.000000:end=2.000000,setpts=(PTS-STARTPTS)/2.000000000+1.000000/TB"), "a sped-up layer clip retimes before it is offset to its output start")
	testing.expect(t, strings.contains(graph, "enable='between(t,1.000000,2.000000)'"), "the enabled span follows the retimed clip")
}

@(test)
test_filter_graph_pads_for_a_long_upper_layer :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	base := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(base, 0, 0, 2, 1)
	upper := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(upper, 0, 0, 4, 1)

	graph := test_graph(t, &timeline)
	defer delete(graph)

	testing.expect(t, strings.contains(graph, "fps=30,tpad=stop_mode=add:stop_duration=2.000000:color=black[vbase]"), "the program base is padded with black to the upper layer's end")
	testing.expect(t, strings.contains(graph, ";[vbase][l0]overlay="), "the overlay chain starts from the padded base")
	testing.expect(t, strings.contains(graph, ";[aout]apad=whole_dur=4.000000,atrim=0:4.000000[aoutmix]"), "the program audio is padded to the same duration")
}

@(test)
test_filter_graph_pads_without_a_frame_rate :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	base := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(base, 0, 0, 2, 1)
	upper := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(upper, 0, 0, 4, 1)

	graph := test_graph_at(t, &timeline, 0)
	defer delete(graph)

	testing.expect(t, strings.contains(graph, ";[vprog]tpad=stop_mode=add:stop_duration=2.000000:color=black[vbase]"), "an unknown frame rate keeps the fallback graph")
	testing.expect(t, !strings.contains(graph, "fps=0,tpad="), "an unknown frame rate is not emitted")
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
test_plan_uses_the_first_visible_media_track :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	hidden := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(hidden, 0, 0, 2, 1)
	hidden.hidden = true
	visible := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(visible, 0, 0, 2, 1)

	plan, ok := plan_build(&timeline)
	defer plan_destroy(&plan)
	testing.expect(t, ok, "the plan builds")
	testing.expect_value(t, plan.program_track, 1)
}

@(test)
test_filter_graph_straight_cut_is_unchanged :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	track := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(track, 0, 0, 2, 1)

	graph := test_graph(t, &timeline)
	defer delete(graph)

	want := "[0:v]trim=start=0.000000:end=2.000000,setpts=PTS-STARTPTS," +
		"scale=1920:1080:force_original_aspect_ratio=decrease," +
		"pad=1920:1080:(ow-iw)/2:(oh-ih)/2,setsar=1,format=yuv420p[v0];" +
		"[0:a]atrim=start=0.000000:end=2.000000,asetpts=PTS-STARTPTS,aresample=48000," +
		"aformat=sample_fmts=fltp:channel_layouts=stereo[a0];" +
		"[v0][a0]concat=n=1:v=1:a=1[vout][aout]"
	testing.expect_value(t, graph, want)
}

@(test)
test_filter_graph_mixes_audio_tracks :: proc(t: ^testing.T) {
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

	graph := test_graph(t, &timeline)
	defer delete(graph)

	testing.expect(t, strings.contains(graph, "concat=n=2:v=1:a=1[vout][aout]"), "the program track still concats")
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
test_zoom_crop_rect_is_even_and_inside_the_frame :: proc(t: ^testing.T) {
	identity := zoom_crop_rect(scene.Zoom_View{scale = 1, viewport = {width = 1, height = 1}}, 1920, 1080)
	testing.expect_value(t, identity, [4]int{})

	centred := zoom_crop_rect(
		scene.Zoom_View{scale = 2, viewport = {x = 0.1, y = 0.2, width = 0.5, height = 0.5}},
		1920,
		1080,
	)
	testing.expect_value(t, centred, [4]int{192, 216, 960, 540})

	odd := zoom_crop_rect(
		scene.Zoom_View{scale = 3, viewport = {x = 0.11, y = 0.13, width = 0.333, height = 0.333}},
		1920,
		1080,
	)
	testing.expect(t, odd[2] % 2 == 0, "the crop width is even")
	testing.expect(t, odd[3] % 2 == 0, "the crop height is even")
	testing.expect(t, odd[0] >= 0 && odd[0] + odd[2] <= 1920, "the crop stays inside the width")
	testing.expect(t, odd[1] >= 0 && odd[1] + odd[3] <= 1080, "the crop stays inside the height")
}

@(test)
test_zoom_chunks_require_a_picture_change :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	track := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(track, 0, 0, 2, 1)
	append(&timeline.zoom_regions, model.Zoom_Region{start = 0.5, end = 1.5, amount = 1})

	plan, ok := plan_build(&timeline)
	defer plan_destroy(&plan)
	testing.expect(t, ok, "the plan builds")
	chunks, has_zoom := build_zoom_chunks(&timeline, plan.program_track, plan.total_duration, 1920, 1080, 30)
	defer delete(chunks)
	testing.expect(t, !has_zoom, "a one-times region changes no pixels")
	testing.expect_value(t, len(chunks), 0)

	no_rate, has_rate := build_zoom_chunks(&timeline, plan.program_track, plan.total_duration, 1920, 1080, 0)
	defer delete(no_rate)
	testing.expect(t, !has_rate, "an unknown frame rate keeps the fast path")
}

@(test)
test_zoom_chunks_cover_the_timeline_with_effect_spans :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	append(&timeline.sources[0].cursor.samples, cursor.Sample{time = 0.4, x = 0.1, y = 0.1})
	append(&timeline.sources[0].cursor.samples, cursor.Sample{time = 1.4, x = 0.9, y = 0.9})
	track := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(track, 0, 0, 2, 1)
	append(&timeline.zoom_regions, model.Zoom_Region{start = 0.5, end = 1.5, amount = 2})

	plan, ok := plan_build(&timeline)
	defer plan_destroy(&plan)
	testing.expect(t, ok, "the plan builds")
	chunks, has_zoom := build_zoom_chunks(&timeline, plan.program_track, plan.total_duration, 1920, 1080, 30)
	defer delete(chunks)
	testing.expect(t, has_zoom, "the region is an effect")
	testing.expect(t, len(chunks) >= 2, "there is a passthrough span and at least one crop span")

	total_frames := 60
	frame := 0
	effect := 0
	for chunk, index in chunks {
		testing.expect_value(t, chunk.start_frame, frame)
		end := chunk.end_frame
		if index == len(chunks) - 1 {
			testing.expect_value(t, end, -1)
			end = total_frames
		}
		testing.expect(t, end > chunk.start_frame, "a chunk covers at least one frame")
		if zoom_chunk_is_effect(chunk) {
			testing.expect(t, end - chunk.start_frame >= 1, "a crop chunk covers a frame")
			effect += 1
			testing.expect(t, chunk.crop[2] <= 1920 && chunk.crop[3] <= 1080, "the crop fits the frame")
			testing.expect(t, chunk.crop[0] + chunk.crop[2] <= 1920, "the crop x fits the frame")
			testing.expect(t, chunk.crop[1] + chunk.crop[3] <= 1080, "the crop y fits the frame")
		} else {
			testing.expect(t, end - chunk.start_frame >= 2, "a passthrough chunk needs no padding")
		}
		frame = end
	}
	testing.expect_value(t, frame, total_frames)
	testing.expect(t, effect > 0, "a region produces crop spans")

	first := chunks[0]
	testing.expect(t, !zoom_chunk_is_effect(first), "the span before the region is a passthrough")
}

@(test)
test_zoom_chunks_scan_only_the_region_on_a_long_timeline :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "a.mp4", 70, 1920, 1080, 30, .Present)
	append(&timeline.sources[0].cursor.samples, cursor.Sample{time = 10.4, x = 0.2, y = 0.3})
	append(&timeline.sources[0].cursor.samples, cursor.Sample{time = 11.6, x = 0.8, y = 0.7})
	track := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(track, 0, 0, 60, 1)
	append(&timeline.zoom_regions, model.Zoom_Region{start = 10, end = 12, amount = 2})

	plan, ok := plan_build(&timeline)
	defer plan_destroy(&plan)
	testing.expect(t, ok, "the plan builds")
	chunks, has_zoom := build_zoom_chunks(&timeline, plan.program_track, plan.total_duration, 1920, 1080, 30)
	defer delete(chunks)
	testing.expect(t, has_zoom, "the region is an effect")
	testing.expect(t, len(chunks) < 120, "a short zoom does not chunk the whole timeline")

	first := chunks[0]
	testing.expect_value(t, first.start_frame, 0)
	testing.expect_value(t, first.end_frame, 300)
	testing.expect(t, !zoom_chunk_is_effect(first), "the lead-in is one passthrough chunk")
	testing.expect_value(t, chunks[len(chunks) - 1].end_frame, -1)
}

@(test)
test_zoom_chunks_merge_a_one_frame_span :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	track := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(track, 0, 0, 2, 1)
	append(&timeline.zoom_regions, model.Zoom_Region{start = 0.2, end = 0.2333, amount = 2, instant = true})

	plan, ok := plan_build(&timeline)
	defer plan_destroy(&plan)
	testing.expect(t, ok, "the plan builds")
	chunks, has_zoom := build_zoom_chunks(&timeline, plan.program_track, plan.total_duration, 1920, 1080, 30)
	defer delete(chunks)
	testing.expect(t, has_zoom, "a one-frame zoom keeps its frame")
	crop_count := 0
	effect_index := -1
	for chunk, index in chunks {
		end := chunk.end_frame
		if index == len(chunks) - 1 {
			end = 60
		}
		testing.expect(t, end > chunk.start_frame, "a chunk covers a frame")
		if !zoom_chunk_is_effect(chunk) {
			continue
		}
		crop_count += 1
		effect_index = index
	}
	testing.expect_value(t, crop_count, 1)
	testing.expect(t, effect_index >= 0 && effect_index + 1 < len(chunks), "the merged span has a neighbour")
	if effect_index >= 0 && effect_index + 1 < len(chunks) {
		testing.expect_value(t, chunks[effect_index].end_frame - chunks[effect_index].start_frame, 1)
		testing.expect_value(t, chunks[effect_index + 1].start_frame, chunks[effect_index].end_frame)
		testing.expect_value(t, chunks[effect_index + 1].end_frame - chunks[effect_index + 1].start_frame, 1)
		testing.expect(t, chunks[effect_index + 1].active, "the absorbed frame stays in the zoomed run")
	}
}

@(test)
test_zoom_chunk_crop_matches_scene_at_the_midpoint :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	append(&timeline.sources[0].cursor.samples, cursor.Sample{time = 0.6, x = 0.2, y = 0.25})
	append(&timeline.sources[0].cursor.samples, cursor.Sample{time = 1.4, x = 0.8, y = 0.75})
	track := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(track, 0, 0, 2, 1)
	append(&timeline.zoom_regions, model.Zoom_Region{start = 0.5, end = 1.5, amount = 2})

	plan, ok := plan_build(&timeline)
	defer plan_destroy(&plan)
	testing.expect(t, ok, "the plan builds")
	chunks, has_zoom := build_zoom_chunks(&timeline, plan.program_track, plan.total_duration, 1920, 1080, 30)
	defer delete(chunks)
	testing.expect(t, has_zoom, "the region is an effect")

	chunk, index := chunks[0], 0
	for candidate, candidate_index in chunks {
		if zoom_chunk_is_effect(candidate) {
			chunk = candidate
			index = candidate_index
			break
		}
	}
	testing.expect(t, index != 0 || zoom_chunk_is_effect(chunk), "an effect chunk exists")

	frame, frame_ok := scene.frame_at(&timeline, (f64(chunk.start_frame) + 0.5) / 30.0)
	testing.expect(t, frame_ok, "the program frame resolves")
	layer, has_layer := scene.layer_for_track(frame, plan.program_track)
	testing.expect(t, has_layer, "the program layer resolves")
	built := scene.zoom_timeline_build(&timeline, layer, timeline.zoom_regions[0])
	defer scene.zoom_timeline_destroy(&built)

	end := chunk.end_frame
	if end < 0 {
		end = 60
	}
	mid := (chunk.start_frame + end - 1) / 2
	view := scene.zoom_at(built, (f64(mid) + 0.5) / 30.0)
	testing.expect_value(t, chunk.crop, zoom_crop_rect(view, 1920, 1080))
}

@(test)
test_zoom_crop_rect_odd_frame_stays_identity :: proc(t: ^testing.T) {
	identity := zoom_crop_rect(
		scene.Zoom_View{scale = 1, viewport = {width = 1, height = 1}},
		1919,
		1079,
	)
	testing.expect_value(t, identity, [4]int{})

	zoomed := zoom_crop_rect(
		scene.Zoom_View{scale = 2, viewport = {x = 0.1, y = 0.1, width = 0.5, height = 0.5}},
		1919,
		1079,
	)
	testing.expect(t, zoomed[2] % 2 == 0 && zoomed[3] % 2 == 0, "odd frames still crop on even pixels")
	testing.expect(t, zoomed[0] >= 0 && zoomed[0] + zoomed[2] <= 1919, "the odd crop stays inside the width")
	testing.expect(t, zoomed[1] >= 0 && zoomed[1] + zoomed[3] <= 1079, "the odd crop stays inside the height")
}

@(test)
test_zoom_chunks_bound_the_total_split :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "a.mp4", 70, 1920, 1080, 30, .Present)
	append(&timeline.sources[0].cursor.samples, cursor.Sample{time = 0.5, x = 0.2, y = 0.2})
	append(&timeline.sources[0].cursor.samples, cursor.Sample{time = 59, x = 0.8, y = 0.8})
	track := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(track, 0, 0, 60, 1)
	append(&timeline.zoom_regions, model.Zoom_Region{start = 0.5, end = 59, amount = 2})

	plan, ok := plan_build(&timeline)
	defer plan_destroy(&plan)
	testing.expect(t, ok, "the plan builds")
	chunks, has_zoom := build_zoom_chunks(&timeline, plan.program_track, plan.total_duration, 1920, 1080, 30)
	defer delete(chunks)
	testing.expect(t, has_zoom, "the region is an effect")
	testing.expect(t, len(chunks) <= MAX_ZOOM_CHUNKS, "the split stays inside the cap")
}

@(test)
test_zoom_chunks_bound_many_regions :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "a.mp4", 300, 1920, 1080, 30, .Present)
	append(&timeline.sources[0].cursor.samples, cursor.Sample{time = 0.5, x = 0.2, y = 0.2})
	append(&timeline.sources[0].cursor.samples, cursor.Sample{time = 254, x = 0.8, y = 0.8})
	track := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(track, 0, 0, 256, 1)
	for index in 0 ..< 128 {
		start := f64(index) * 2
		append(
			&timeline.zoom_regions,
			model.Zoom_Region{start = start, end = start + 1, amount = 2, instant = true},
		)
	}

	plan, ok := plan_build(&timeline)
	defer plan_destroy(&plan)
	testing.expect(t, ok, "the plan builds")
	chunks, has_zoom := build_zoom_chunks(&timeline, plan.program_track, plan.total_duration, 1920, 1080, 30)
	defer delete(chunks)
	testing.expect(t, has_zoom, "the regions are an effect")
	testing.expect(t, len(chunks) <= MAX_ZOOM_CHUNKS, "many regions still fit the split cap")
}

@(test)
test_filter_graph_adds_the_zoom_stage :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	append(&timeline.sources[0].cursor.samples, cursor.Sample{time = 0.5, x = 0.2, y = 0.3})
	append(&timeline.sources[0].cursor.samples, cursor.Sample{time = 1.5, x = 0.8, y = 0.7})
	track := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(track, 0, 0, 2, 1)
	append(&timeline.zoom_regions, model.Zoom_Region{start = 0.5, end = 1.5, amount = 2})

	graph := test_graph(t, &timeline)
	defer delete(graph)

	testing.expect(t, strings.contains(graph, "concat=n=1:v=1:a=1[vcomp][aout]"), "the program feeds the zoom stage")
	testing.expect(t, strings.contains(graph, ";[vcomp]split="), "the composed picture is split into chunks")
	testing.expect(t, strings.contains(graph, ",crop="), "a chunk crops the zoom rect")
	testing.expect(t, strings.contains(graph, ",scale=1920:1080,setsar=1"), "the crop is scaled back to the output")
	testing.expect(t, strings.contains(graph, ",tpad=stop_mode=clone:stop=1"), "a one-frame run chunk is padded for concat")
	testing.expect(t, strings.contains(graph, "select='not(mod(n,2))'"), "the padding clones are selected out")
	testing.expect(t, strings.contains(graph, "setpts=N/(30*TB)"), "the zoom span returns to the output rate")
	testing.expect(t, strings.contains(graph, "concat=n=") && strings.contains(graph, ":v=1:a=0[vout]"), "the chunks rejoin at vout")
	testing.expect(t, strings.contains(graph, "[vout]"), "the zoom stage emits vout")
	testing.expect(t, !strings.contains(graph, "[aout][m"), "zoom adds no audio stage")
}

@(test)
test_filter_graph_single_zoom_chunk_skips_split :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 1, .Present)
	track := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(track, 0, 0, 1, 1)
	append(&timeline.zoom_regions, model.Zoom_Region{start = 0, end = 1, amount = 2, instant = true})

	graph := test_graph_at(t, &timeline, 1)
	defer delete(graph)
	testing.expect(t, strings.contains(graph, ";[vcomp]trim=start_frame=0"), "one chunk trims the composed stream")
	testing.expect(t, !strings.contains(graph, "[vcomp]split="), "one chunk needs no split")
	testing.expect(t, strings.contains(graph, ",crop="), "the single chunk still crops")
	testing.expect(t, strings.contains(graph, ",tpad=stop_mode=clone:stop=1"), "the single frame is padded for concat")
	testing.expect(t, strings.contains(graph, "select='not(mod(n,2))'"), "the padding clone is selected out")
	testing.expect(t, strings.contains(graph, "setpts=N/(1*TB)"), "the single chunk returns to the output rate")
	testing.expect(t, strings.contains(graph, "[vout]"), "the single chunk emits vout")
}

@(test)
test_zoom_stage_pads_a_run_chunk_without_a_crop :: proc(t: ^testing.T) {
	chunks := []Zoom_Chunk {
		{start_frame = 0, end_frame = 1, active = true},
		{start_frame = 1, end_frame = 2, active = true},
		{start_frame = 2, end_frame = -1},
	}
	builder := strings.builder_make()
	defer strings.builder_destroy(&builder)
	write_zoom_stage(&builder, chunks, 1920, 1080, 30, 60)
	graph := strings.to_string(builder)

	testing.expect(t, strings.contains(graph, "[zs0]trim=start_frame=0:end_frame=1,setpts=PTS-STARTPTS,tpad=stop_mode=clone:stop=1"), "an identity crop in a run is still padded")
	testing.expect(t, strings.contains(graph, "[zs1]trim=start_frame=1:end_frame=2,setpts=PTS-STARTPTS,tpad=stop_mode=clone:stop=1"), "every run chunk is padded")
	testing.expect(t, strings.contains(graph, "concat=n=2:v=1:a=0[zc0]"), "the run chunks join before the select")
	testing.expect(t, strings.contains(graph, "[zs2]trim=start_frame=2,setpts=PTS-STARTPTS[z2]"), "a trailing passthrough runs to EOF")
	testing.expect(t, !strings.contains(graph, ",fps="), "no chunk is retimed")
}

@(test)
test_zoom_stage_falls_back_past_the_chunk_cap :: proc(t: ^testing.T) {
	chunks := []Zoom_Chunk {
		{start_frame = 0, end_frame = 30},
		{start_frame = 30, end_frame = 32, crop = {10, 10, 100, 100}, active = true},
		{start_frame = 32, end_frame = -1},
	}
	builder := strings.builder_make()
	defer strings.builder_destroy(&builder)
	write_zoom_stage(&builder, chunks, 1920, 1080, 30, 60)
	graph := strings.to_string(builder)

	testing.expect(t, strings.contains(graph, "[vcomp]split=3"), "the widened step still splits")
	testing.expect(t, !strings.contains(graph, "tpad=stop_mode=clone"), "the widened step is not padded")
	testing.expect(t, !strings.contains(graph, "select="), "the widened step is not selected")
	testing.expect(t, strings.contains(graph, "concat=n=3:v=1:a=0[vout]"), "the widened step joins every chunk")
}

@(test)
test_filter_graph_zoom_consumes_the_composed_layers :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	_ = model.timeline_add_source(&timeline, "b.mp4", 10, 1920, 1080, 30, .Present)
	append(&timeline.sources[0].cursor.samples, cursor.Sample{time = 0.5, x = 0.2, y = 0.3})
	append(&timeline.sources[0].cursor.samples, cursor.Sample{time = 1.5, x = 0.8, y = 0.7})
	base := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(base, 0, 0, 2, 1)
	upper := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(upper, 1, 0, 2, 1)
	append(&timeline.zoom_regions, model.Zoom_Region{start = 0.5, end = 1.5, amount = 2})

	graph := test_graph(t, &timeline)
	defer delete(graph)

	testing.expect(t, strings.contains(graph, "concat=n=1:v=1:a=1[vprog][aout]"), "the overlay chain starts at vprog")
	testing.expect(t, strings.contains(graph, "[l0]overlay=eof_action=pass:enable='between(t,0.000000,2.000000)'[vcomp]"), "the last overlay emits the composed picture")
	testing.expect(t, strings.contains(graph, ";[vcomp]split="), "zoom runs after the layers are composed")
}

@(test)
test_audio_mix_base_skips_the_layer_inputs :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	_ = model.timeline_add_source(&timeline, "b.mp4", 10, 1920, 1080, 30, .Present)
	base := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(base, 0, 0, 2, 1)
	upper := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(upper, 1, 0, 2, 1)
	music := add_audio_track(t, &timeline, 1, false)
	_ = model.track_add_clip(music, 0, 0, 1, 1)

	graph := test_graph(t, &timeline)
	defer delete(graph)

	testing.expect(t, strings.contains(graph, ";[2:a]atrim=start=0.000000"), "the audio clip reads the input after the segment and the layer")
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
