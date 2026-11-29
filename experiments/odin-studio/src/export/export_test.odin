package export

import "core:math"
import "core:strings"
import "core:testing"

import "../model"
import "../scene"

expect_rate :: proc(t: ^testing.T, actual, expected: f64, label: string) {
	testing.expectf(t, abs(actual - expected) < 1e-6, "%s: got %v, want %v", label, actual, expected)
}

test_graph :: proc(t: ^testing.T, timeline: ^model.Timeline) -> string {
	segments, ok := scene.segments(timeline)
	testing.expect(t, ok, "the timeline projects segments")
	defer delete(segments)

	builder := strings.builder_make()
	defer strings.builder_destroy(&builder)
	write_filter_graph(&builder, segments, timeline.sources[:], 1920, 1080)
	return strings.clone(strings.to_string(builder))
}

@(test)
test_filter_graph_maps_three_clips :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, true)
	_ = model.timeline_add_source(&timeline, "b.mp4", 10, 1920, 1080, 30, false)
	_ = model.timeline_add_source(&timeline, "c.mp4", 10, 1920, 1080, 30, true)
	_ = model.timeline_add_clip(&timeline, 0, 1, 3, 1)
	_ = model.timeline_add_clip(&timeline, 1, 0, 2, 2)
	_ = model.timeline_add_clip(&timeline, 2, 0.5, 4.5, 0.5)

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
	_ = model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, true)
	_ = model.timeline_add_source(&timeline, "b.mp4", 10, 1920, 1080, 30, true)
	_ = model.timeline_add_clip(&timeline, 0, 1, 3, 1)
	_ = model.timeline_add_clip(&timeline, 1, 2, 4, 0.5)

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
	_ = model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, true)
	_ = model.timeline_add_clip(&timeline, 0, 0, 2, 0)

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
	_ = model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, true)
	_ = model.timeline_add_clip(&timeline, 0, 0, 2, 1)
	_ = model.timeline_add_clip(&timeline, 0, 0, 4, 2)
	_ = model.timeline_add_clip(&timeline, 0, 0, 1, 0.5)

	segments, ok := scene.segments(&timeline)
	testing.expect(t, ok, "the timeline projects segments")
	defer delete(segments)
	expect_rate(t, segments[len(segments) - 1].output_end, 6.0, "output duration")
}

@(test)
test_parse_rate_accepts_fractions_and_numbers :: proc(t: ^testing.T) {
	rate, ok := parse_rate("30000/1001")
	testing.expect(t, ok, "a fraction is accepted")
	expect_rate(t, rate, 30000.0 / 1001.0, "fraction value")

	rate, ok = parse_rate(" 60 ")
	testing.expect(t, ok, "a plain number is accepted")
	expect_rate(t, rate, 60, "number value")

	for text in ([]string{"0/1", "1/0", "abc", "-1", ""}) {
		_, invalid := parse_rate(text)
		testing.expectf(t, !invalid, "%q is rejected", text)
	}
}
