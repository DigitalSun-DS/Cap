package scene

import "core:fmt"
import "core:strings"
import "core:testing"

import "../model"

make_timeline :: proc(sources: int) -> model.Timeline {
	timeline: model.Timeline
	for index in 0 ..< sources {
		path := fmt.aprintf("source-%d.mp4", index)
		defer delete(path)
		_ = model.timeline_add_source(&timeline, path, 10, 1920, 1080, 30, false)
	}
	return timeline
}

@(test)
test_empty_timeline_has_no_frame :: proc(t: ^testing.T) {
	timeline := make_timeline(0)
	defer model.timeline_clear(&timeline)

	frame, ok := frame_at(&timeline, 0)
	testing.expect(t, !ok, "an empty timeline has no frame")
	testing.expect(t, frame.count == 0, "an empty frame has no layers")
}

@(test)
test_single_clip_maps_output_to_source :: proc(t: ^testing.T) {
	timeline := make_timeline(1)
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_clip(&timeline, 0, 0, 4, 1)

	frame, ok := frame_at(&timeline, 2)
	testing.expect(t, ok, "a loaded timeline has a frame")
	testing.expect(t, frame.count == 1, "the frame has one layer")
	layer := frame.layers[0]
	testing.expect(t, layer.clip == 0, "the active clip is recorded")
	testing.expect(t, layer.source == 0, "the active source is recorded")
	testing.expect(t, abs(layer.source_time - 2) < 1e-9, "output time maps to source time")
	testing.expect(t, layer.speed == 1, "the clip speed is recorded")
	testing.expect(t, layer.opacity == 1, "a single layer is opaque")
	testing.expect(t, layer.z == 0, "a single layer is at the back")
}

@(test)
test_speed_changes_source_mapping :: proc(t: ^testing.T) {
	timeline := make_timeline(1)
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_clip(&timeline, 0, 1, 5, 2)

	frame, ok := frame_at(&timeline, 0.5)
	testing.expect(t, ok, "the fast clip has a frame")
	layer := frame.layers[0]
	testing.expect(t, layer.speed == 2, "the speed is the clip speed")
	testing.expect(t, abs(layer.source_time - 2) < 1e-9, "half an output second advances the source by one")
}

@(test)
test_boundary_selects_the_next_clip :: proc(t: ^testing.T) {
	timeline := make_timeline(2)
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_clip(&timeline, 0, 0, 2, 1)
	_ = model.timeline_add_clip(&timeline, 1, 2, 6, 1)

	before, ok := frame_at(&timeline, 1.999)
	testing.expect(t, ok, "the first clip has a frame")
	testing.expect(t, before.layers[0].clip == 0, "before the boundary the first clip wins")

	at, boundary_ok := frame_at(&timeline, 2)
	testing.expect(t, boundary_ok, "the boundary has a frame")
	testing.expect(t, at.layers[0].clip == 1, "at the boundary the next clip wins")
	testing.expect(t, at.layers[0].source == 1, "the next clip uses its source")
	testing.expect(t, abs(at.layers[0].source_time - 2) < 1e-9, "the next clip starts at source_in")
}

@(test)
test_end_of_timeline_clamps_to_source_out :: proc(t: ^testing.T) {
	timeline := make_timeline(1)
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_clip(&timeline, 0, 0, 4, 1)

	frame, ok := frame_at(&timeline, 99)
	testing.expect(t, ok, "past the end the last clip still has a frame")
	testing.expect(t, frame.layers[0].clip == 0, "the last clip is selected")
	testing.expect(t, frame.layers[0].source_time == 4, "the source time clamps to source_out")
}

@(test)
test_invalid_source_is_rejected :: proc(t: ^testing.T) {
	timeline := make_timeline(1)
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_clip(&timeline, 4, 0, 1, 1)

	_, ok := frame_at(&timeline, 0)
	testing.expect(t, !ok, "a clip with an invalid source has no frame")
}

expect_close :: proc(t: ^testing.T, actual, expected: f64, label: string) {
	testing.expectf(t, abs(actual - expected) < 1e-6, "%s: got %v, want %v", label, actual, expected)
}

@(test)
test_segments_match_frame_at :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	first := model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, true)
	second := model.timeline_add_source(&timeline, "b.mp4", 20, 1280, 720, 30, false)
	_ = model.timeline_add_clip(&timeline, first, 1, 5, 1)
	_ = model.timeline_add_clip(&timeline, second, 2, 6, 2)

	projected, ok := segments(&timeline)
	testing.expect(t, ok, "a valid timeline projects segments")
	defer delete(projected)
	testing.expect(t, len(projected) == 2, "one segment per clip")

	first_segment := projected[0]
	testing.expect(t, first_segment.clip == 0, "the first segment is the first clip")
	testing.expect(t, first_segment.source == 0, "the first segment uses the first source")
	expect_close(t, first_segment.source_in, 1, "first source in")
	expect_close(t, first_segment.source_out, 5, "first source out")
	expect_close(t, first_segment.speed, 1, "first speed")
	expect_close(t, first_segment.output_start, 0, "first output start")
	expect_close(t, first_segment.output_end, 4, "first output end")
	testing.expect(t, first_segment.has_audio, "the first source has audio")

	second_segment := projected[1]
	testing.expect(t, second_segment.clip == 1, "the second segment is the second clip")
	testing.expect(t, second_segment.source == 1, "the second segment uses the second source")
	expect_close(t, second_segment.source_in, 2, "second source in")
	expect_close(t, second_segment.source_out, 6, "second source out")
	expect_close(t, second_segment.speed, 2, "second speed")
	expect_close(t, second_segment.output_start, 4, "second output start")
	expect_close(t, second_segment.output_end, 6, "second output end")
	testing.expect(t, !second_segment.has_audio, "the second source has no audio")

	for segment in projected {
		samples := []f64{
			segment.output_start,
			(segment.output_start + segment.output_end) / 2,
			segment.output_end - 1e-6,
		}
		for sample in samples {
			frame, frame_ok := frame_at(&timeline, sample)
			testing.expectf(t, frame_ok, "segment %d has a frame at %.6f", segment.clip, sample)
			layer := frame.layers[0]
			testing.expectf(
				t,
				layer.clip == segment.clip,
				"segment %d draws clip %d at %.6f, got %d",
				segment.clip,
				segment.clip,
				sample,
				layer.clip,
			)
			testing.expectf(
				t,
				layer.source == segment.source,
				"segment %d draws source %d at %.6f, got %d",
				segment.clip,
				segment.source,
				sample,
				layer.source,
			)
			expected := segment.source_in + (sample - segment.output_start) * segment.speed
			testing.expectf(
				t,
				abs(layer.source_time - expected) < 1e-6,
				"segment %d source time at %.6f: got %v, want %v",
				segment.clip,
				sample,
				layer.source_time,
				expected,
			)
		}
	}
}

@(test)
test_segments_reject_invalid_input :: proc(t: ^testing.T) {
	empty: model.Timeline
	empty_segments, empty_ok := segments(&empty)
	testing.expect(t, !empty_ok, "an empty timeline has no segments")
	testing.expect(t, len(empty_segments) == 0, "an empty timeline allocates nothing")

	invalid_source: model.Timeline
	defer model.timeline_clear(&invalid_source)
	_ = model.timeline_add_source(&invalid_source, "a.mp4", 10, 1920, 1080, 30, true)
	_ = model.timeline_add_clip(&invalid_source, 4, 0, 1, 1)
	invalid_segments, invalid_ok := segments(&invalid_source)
	testing.expect(t, !invalid_ok, "a clip with an invalid source has no segments")
	testing.expect(t, len(invalid_segments) == 0, "an invalid source allocates nothing")

	zero_span: model.Timeline
	defer model.timeline_clear(&zero_span)
	_ = model.timeline_add_source(&zero_span, "a.mp4", 10, 1920, 1080, 30, true)
	_ = model.timeline_add_clip(&zero_span, 0, 2, 2, 1)
	zero_segments, zero_ok := segments(&zero_span)
	testing.expect(t, !zero_ok, "a clip with no source span has no segments")
	testing.expect(t, len(zero_segments) == 0, "a zero span allocates nothing")
}

@(test)
test_audio_at_selects_embedded_and_cap_tracks :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	source := model.timeline_add_source(&timeline, "display.mp4", 10, 1920, 1080, 30, true)
	timeline.sources[source].mic = {path = strings.clone("mic.wav"), duration = 4, start = 0.5, gain = 0.5}
	timeline.sources[source].system = {
		path     = strings.clone("system.wav"),
		duration = 6,
		start    = -4,
		gain     = 0.25,
	}
	_ = model.timeline_add_clip(&timeline, source, 1, 5, 1)

	frame := audio_at(&timeline, 2, 4)
	testing.expect(t, frame.count == 3, "the embedded, mic and system tracks are selected")
	embedded := frame.tracks[0]
	testing.expect(t, embedded.path == "display.mp4", "the embedded track uses the source")
	expect_close(t, embedded.start, 3, "the embedded track starts at the source time")
	expect_close(t, embedded.span, 2, "the embedded track spans the run")
	testing.expect(t, embedded.gain == 1, "the embedded track is at unity")

	mic := frame.tracks[1]
	testing.expect(t, mic.path == "mic.wav", "the mic track uses the Cap path")
	expect_close(t, mic.start, 3.5, "the mic track applies its start offset")
	expect_close(t, mic.span, 0.5, "the mic track is clamped to its duration")
	testing.expect(t, mic.gain == 0.5, "the mic gain is kept")

	system := frame.tracks[2]
	testing.expect(t, system.path == "system.wav", "the system track uses the Cap path")
	expect_close(t, system.start, 0, "a negative start is clamped to zero")
	expect_close(t, system.delay, 1, "the skipped lead-in becomes a delay")
	expect_close(t, system.span, 1, "the system track spans the remaining run")
}

@(test)
test_audio_at_scales_with_clip_speed :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	source := model.timeline_add_source(&timeline, "display.mp4", 10, 1920, 1080, 30, true)
	_ = model.timeline_add_clip(&timeline, source, 1, 5, 2)

	frame := audio_at(&timeline, 1, 2)
	testing.expect(t, frame.count == 1, "the source has one audio track")
	expect_close(t, frame.tracks[0].start, 3, "the source time follows the clip speed")
	expect_close(t, frame.tracks[0].span, 2, "the run end maps through the speed")
}

@(test)
test_audio_at_skips_silent_and_duplicate_tracks :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	source := model.timeline_add_source(&timeline, "display.mp4", 10, 1920, 1080, 30, false)
	timeline.sources[source].mic = {path = strings.clone("display.mp4"), duration = 4, gain = 1}
	timeline.sources[source].system = {path = strings.clone("system.wav"), duration = 4, gain = 0}
	_ = model.timeline_add_clip(&timeline, source, 0, 4, 1)

	frame := audio_at(&timeline, 1, 3)
	testing.expect(t, frame.count == 0, "a silent source with muted or duplicate tracks has no audio")
}

@(test)
test_audio_at_clamps_to_source_duration :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	source := model.timeline_add_source(&timeline, "display.mp4", 3, 1920, 1080, 30, true)
	_ = model.timeline_add_clip(&timeline, source, 0, 3, 1)

	frame := audio_at(&timeline, 2.5, 99)
	testing.expect(t, frame.count == 1, "the source has one audio track")
	expect_close(t, frame.tracks[0].span, 0.5, "the track stops at the source duration")
}

@(test)
test_audio_at_rejects_invalid_input :: proc(t: ^testing.T) {
	empty: model.Timeline
	empty_frame := audio_at(&empty, 0, 1)
	testing.expect(t, empty_frame.count == 0, "an empty timeline has no audio")

	invalid: model.Timeline
	defer model.timeline_clear(&invalid)
	_ = model.timeline_add_source(&invalid, "display.mp4", 10, 1920, 1080, 30, true)
	_ = model.timeline_add_clip(&invalid, 4, 0, 1, 1)
	invalid_frame := audio_at(&invalid, 0, 1)
	testing.expect(t, invalid_frame.count == 0, "an invalid source has no audio")
}
