package scene

import "core:fmt"
import "core:strings"
import "core:testing"

import "../effect"
import "../model"

make_timeline :: proc(sources: int) -> model.Timeline {
	timeline: model.Timeline
	for index in 0 ..< sources {
		path := fmt.aprintf("source-%d.mp4", index)
		defer delete(path)
		_ = model.timeline_add_source(&timeline, path, 10, 1920, 1080, 30, .Absent)
	}
	return timeline
}

add_clip :: proc(
	timeline: ^model.Timeline,
	track_index: int,
	source: int,
	source_in, source_out, speed: f64,
) -> int {
	return model.track_add_clip(
		model.timeline_track(timeline, track_index),
		source,
		source_in,
		source_out,
		speed,
	)
}

expect_close :: proc(t: ^testing.T, actual, expected: f64, label: string) {
	testing.expectf(t, abs(actual - expected) < 1e-6, "%s: got %v, want %v", label, actual, expected)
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
	track := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, track, 0, 0, 4, 1)

	frame, ok := frame_at(&timeline, 2)
	testing.expect(t, ok, "a loaded timeline has a frame")
	testing.expect(t, frame.count == 1, "the frame has one layer")
	layer := frame.layers[0]
	testing.expect(t, layer.clip == 0, "the active clip is recorded")
	testing.expect(t, layer.track == track, "the layer records its track")
	testing.expect(t, layer.source == 0, "the active source is recorded")
	testing.expect(t, abs(layer.source_time - 2) < 1e-9, "output time maps to source time")
	testing.expect(t, layer.speed == 1, "the clip speed is recorded")
	testing.expect(t, layer.opacity == 1, "a single layer is opaque")
	testing.expect(t, layer.z == 0, "a single layer is at the back")
}

@(test)
test_layer_carries_the_clip_effect :: proc(t: ^testing.T) {
	timeline := make_timeline(1)
	defer model.timeline_clear(&timeline)
	track := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, track, 0, 0, 4, 1)
	plain, _ := frame_at(&timeline, 1)
	testing.expect(t, plain.layers[0].effect.id == .None, "a clip without an effect yields none")

	grade := effect.grade_ref({exposure = 0.5, contrast = 1.5, saturation = 0.25})
	timeline.tracks[track].clips[0].effect = grade
	frame, ok := frame_at(&timeline, 1)
	testing.expect(t, ok, "the effected clip has a frame")
	layer := frame.layers[0]
	testing.expect(t, layer.effect.id == grade.id, "the layer keeps the effect id")
	testing.expect(t, layer.effect.version == grade.version, "the layer keeps the effect version")
	testing.expect(t, layer.effect.params == grade.params, "the layer keeps the effect params")
}

@(test)
test_speed_changes_source_mapping :: proc(t: ^testing.T) {
	timeline := make_timeline(1)
	defer model.timeline_clear(&timeline)
	track := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, track, 0, 1, 5, 2)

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
	track := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, track, 0, 0, 2, 1)
	_ = add_clip(&timeline, track, 1, 2, 6, 1)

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
	track := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, track, 0, 0, 4, 1)

	frame, ok := frame_at(&timeline, 99)
	testing.expect(t, ok, "past the end the last clip still has a frame")
	testing.expect(t, frame.layers[0].clip == 0, "the last clip is selected")
	testing.expect(
		t,
		abs(frame.layers[0].source_time - 4) < 1e-5,
		"the source time stays at the clip end",
	)
}

@(test)
test_two_media_tracks_stack_layers :: proc(t: ^testing.T) {
	timeline := make_timeline(2)
	defer model.timeline_clear(&timeline)
	bottom := model.timeline_add_track(&timeline, .Media)
	top := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, bottom, 0, 0, 4, 1)
	_ = add_clip(&timeline, top, 1, 0, 4, 1)

	frame, ok := frame_at(&timeline, 1)
	testing.expect(t, ok, "stacked tracks have a frame")
	testing.expect(t, frame.count == 2, "each media track contributes a layer")

	lower := frame.layers[0]
	testing.expect(t, lower.track == bottom, "the first media track is the bottom layer")
	testing.expect(t, lower.source == 0, "the bottom layer uses the first track's source")
	testing.expect(t, lower.z == 0, "the bottom layer has z zero")

	upper := frame.layers[1]
	testing.expect(t, upper.track == top, "the second media track is on top")
	testing.expect(t, upper.source == 1, "the top layer uses the second track's source")
	testing.expect(t, upper.z == 1, "the top layer's z follows its position")
	testing.expect(t, upper.opacity == 1, "every layer is opaque")
}

@(test)
test_hidden_media_track_contributes_no_layer :: proc(t: ^testing.T) {
	timeline := make_timeline(2)
	defer model.timeline_clear(&timeline)
	bottom := model.timeline_add_track(&timeline, .Media)
	top := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, bottom, 0, 0, 4, 1)
	_ = add_clip(&timeline, top, 0, 0, 4, 1)
	model.timeline_track(&timeline, top).hidden = true

	frame, ok := frame_at(&timeline, 1)
	testing.expect(t, ok, "the visible track still has a frame")
	testing.expect(t, frame.count == 1, "a hidden track contributes no layer")
	testing.expect(t, frame.layers[0].track == bottom, "the visible track is the bottom layer")
}

@(test)
test_ended_upper_track_leaves_the_lower_track :: proc(t: ^testing.T) {
	timeline := make_timeline(2)
	defer model.timeline_clear(&timeline)
	bottom := model.timeline_add_track(&timeline, .Media)
	top := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, bottom, 0, 0, 4, 1)
	_ = add_clip(&timeline, top, 0, 0, 1, 1)

	during, during_ok := frame_at(&timeline, 0.5)
	testing.expect(t, during_ok, "both tracks have a frame during the upper clip")
	testing.expect(t, during.count == 2, "both tracks contribute a layer")

	after, after_ok := frame_at(&timeline, 2)
	testing.expect(t, after_ok, "the lower track continues past the upper track")
	testing.expect(t, after.count == 1, "the ended upper track contributes no layer")
	testing.expect(t, after.layers[0].track == bottom, "the lower track is the remaining layer")
}

@(test)
test_invalid_source_is_skipped :: proc(t: ^testing.T) {
	timeline := make_timeline(1)
	defer model.timeline_clear(&timeline)
	track := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, track, 4, 0, 1, 1)

	_, ok := frame_at(&timeline, 0)
	testing.expect(t, !ok, "a clip with an invalid source has no frame")

	mixed := make_timeline(1)
	defer model.timeline_clear(&mixed)
	valid := model.timeline_add_track(&mixed, .Media)
	invalid := model.timeline_add_track(&mixed, .Media)
	_ = add_clip(&mixed, valid, 0, 0, 4, 1)
	_ = add_clip(&mixed, invalid, 7, 0, 4, 1)

	frame, mixed_ok := frame_at(&mixed, 1)
	testing.expect(t, mixed_ok, "the valid track still has a frame")
	testing.expect(t, frame.count == 1, "the invalid layer is skipped")
	testing.expect(t, frame.layers[0].track == valid, "the valid layer is kept")
}

@(test)
test_top_layer :: proc(t: ^testing.T) {
	timeline := make_timeline(2)
	defer model.timeline_clear(&timeline)
	bottom := model.timeline_add_track(&timeline, .Media)
	top := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, bottom, 0, 0, 4, 1)
	_ = add_clip(&timeline, top, 0, 0, 4, 1)

	frame, ok := frame_at(&timeline, 1)
	testing.expect(t, ok, "the stacked timeline has a frame")
	layer, has_layer := top_layer(frame)
	testing.expect(t, has_layer, "a non-empty frame has a top layer")
	testing.expect(t, layer.track == top, "the last layer is the top one")
	testing.expect(t, layer.z == frame.count - 1, "the top layer is the last position")

	single, single_ok := frame_at(&timeline, 5)
	testing.expect(t, single_ok, "the clamped end still has a frame")
	only, only_ok := top_layer(single)
	testing.expect(t, only_ok, "a single-layer frame has a top layer")
	testing.expect(t, only.track == top, "the only layer is the top one")

	_, empty_ok := top_layer(Frame{})
	testing.expect(t, !empty_ok, "an empty frame has no top layer")
}

@(test)
test_segments_match_frame_at :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	first := model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	second := model.timeline_add_source(&timeline, "b.mp4", 20, 1280, 720, 30, .Absent)
	track := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, track, first, 1, 5, 1)
	_ = add_clip(&timeline, track, second, 2, 6, 2)

	projected, ok := segments(&timeline)
	testing.expect(t, ok, "a valid timeline projects segments")
	defer delete(projected)
	testing.expect(t, len(projected) == 2, "one segment per clip")

	first_segment := projected[0]
	testing.expect(t, first_segment.clip == 0, "the first segment is the first clip")
	testing.expect(t, first_segment.track == track, "the segment records its track")
	testing.expect(t, first_segment.source == 0, "the first segment uses the first source")
	expect_close(t, first_segment.source_in, 1, "first source in")
	expect_close(t, first_segment.source_out, 5, "first source out")
	expect_close(t, first_segment.speed, 1, "first speed")
	expect_close(t, first_segment.output_start, 0, "first output start")
	expect_close(t, first_segment.output_end, 4, "first output end")

	second_segment := projected[1]
	testing.expect(t, second_segment.clip == 1, "the second segment is the second clip")
	testing.expect(t, second_segment.track == track, "the second segment is on the same track")
	testing.expect(t, second_segment.source == 1, "the second segment uses the second source")
	expect_close(t, second_segment.source_in, 2, "second source in")
	expect_close(t, second_segment.source_out, 6, "second source out")
	expect_close(t, second_segment.speed, 2, "second speed")
	expect_close(t, second_segment.output_start, 4, "second output start")
	expect_close(t, second_segment.output_end, 6, "second output end")

	for segment in projected {
		samples := []f64{
			segment.output_start,
			(segment.output_start + segment.output_end) / 2,
			segment.output_end - 1e-6,
		}
		for sample in samples {
			frame, frame_ok := frame_at(&timeline, sample)
			testing.expectf(t, frame_ok, "segment %d has a frame at %.6f", segment.clip, sample)
			layer, found := layer_for_track(frame, segment.track)
			testing.expectf(
				t,
				found,
				"segment %d draws track %d at %.6f",
				segment.clip,
				segment.track,
				sample,
			)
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
	_ = model.timeline_add_source(&invalid_source, "a.mp4", 10, 1920, 1080, 30, .Present)
	track := model.timeline_add_track(&invalid_source, .Media)
	_ = add_clip(&invalid_source, track, 4, 0, 1, 1)
	invalid_segments, invalid_ok := segments(&invalid_source)
	testing.expect(t, !invalid_ok, "a clip with an invalid source has no segments")
	testing.expect(t, len(invalid_segments) == 0, "an invalid source allocates nothing")

	zero_span: model.Timeline
	defer model.timeline_clear(&zero_span)
	_ = model.timeline_add_source(&zero_span, "a.mp4", 10, 1920, 1080, 30, .Present)
	zero_track := model.timeline_add_track(&zero_span, .Media)
	_ = add_clip(&zero_span, zero_track, 0, 2, 2, 1)
	zero_segments, zero_ok := segments(&zero_span)
	testing.expect(t, !zero_ok, "a clip with no source span has no segments")
	testing.expect(t, len(zero_segments) == 0, "a zero span allocates nothing")

	audio_only: model.Timeline
	defer model.timeline_clear(&audio_only)
	_ = model.timeline_add_source(&audio_only, "a.mp4", 10, 1920, 1080, 30, .Present)
	audio_track := model.timeline_add_track(&audio_only, .Audio)
	_ = add_clip(&audio_only, audio_track, 0, 0, 4, 1)
	_, audio_ok := segments(&audio_only)
	testing.expect(t, !audio_ok, "an audio track is not an export segment source")
}

@(test)
test_track_segments_for_second_media_track :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	first := model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, .Present)
	second := model.timeline_add_source(&timeline, "b.mp4", 20, 1280, 720, 30, .Present)
	primary := model.timeline_add_track(&timeline, .Media)
	upper := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, primary, first, 1, 5, 1)
	_ = add_clip(&timeline, upper, second, 2, 6, 2)

	primary_segments, primary_ok := segments(&timeline)
	testing.expect(t, primary_ok, "the primary media track projects segments")
	defer delete(primary_segments)
	testing.expect(t, len(primary_segments) == 1, "segments only cover the primary media track")
	testing.expect(t, primary_segments[0].track == primary, "segments record the primary track")

	upper_segments, upper_ok := track_segments(&timeline, upper)
	testing.expect(t, upper_ok, "the second media track projects segments")
	defer delete(upper_segments)
	testing.expect(t, len(upper_segments) == 1, "the second track has one segment")
	segment := upper_segments[0]
	testing.expect(t, segment.track == upper, "the segment records the second track")
	testing.expect(t, segment.clip == 0, "the segment records the clip index on its track")
	testing.expect(t, segment.source == second, "the segment uses the second source")
	expect_close(t, segment.source_in, 2, "second track source in")
	expect_close(t, segment.source_out, 6, "second track source out")
	expect_close(t, segment.speed, 2, "second track speed")
	expect_close(t, segment.output_start, 0, "second track output start")
	expect_close(t, segment.output_end, 2, "second track output end")

	frame, frame_ok := frame_at(&timeline, 1)
	testing.expect(t, frame_ok, "the stacked timeline has a frame")
	layer, found := layer_for_track(frame, upper)
	testing.expect(t, found, "the second track draws a layer")
	expected := segment.source_in + (1 - segment.output_start) * segment.speed
	expect_close(t, layer.source_time, expected, "the segment maps the same source time")

	_, missing_ok := track_segments(&timeline, 9)
	testing.expect(t, !missing_ok, "a missing track has no segments")

	empty: model.Timeline
	defer model.timeline_clear(&empty)
	_ = model.timeline_add_source(&empty, "a.mp4", 10, 1920, 1080, 30, .Present)
	empty_track := model.timeline_add_track(&empty, .Media)
	empty_segments, empty_ok := track_segments(&empty, empty_track)
	testing.expect(t, !empty_ok, "an empty track has no segments")
	testing.expect(t, len(empty_segments) == 0, "an empty track allocates nothing")
}

@(test)
test_audio_at_selects_embedded_and_cap_tracks :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	source := model.timeline_add_source(&timeline, "display.mp4", 10, 1920, 1080, 30, .Present)
	timeline.sources[source].mic = {
		path     = strings.clone("mic.wav"),
		duration = 4,
		start    = 0.5,
		gain     = 0.5,
	}
	timeline.sources[source].system = {
		path     = strings.clone("system.wav"),
		duration = 6,
		start    = -4,
		gain     = 0.25,
	}
	track := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, track, source, 1, 5, 1)

	frame := audio_at(&timeline, track, 2, 4)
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
	source := model.timeline_add_source(&timeline, "display.mp4", 10, 1920, 1080, 30, .Present)
	track := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, track, source, 1, 5, 2)

	frame := audio_at(&timeline, track, 1, 2)
	testing.expect(t, frame.count == 1, "the source has one audio track")
	expect_close(t, frame.tracks[0].start, 3, "the source time follows the clip speed")
	expect_close(t, frame.tracks[0].span, 2, "the run end maps through the speed")
}

@(test)
test_audio_at_skips_silent_and_duplicate_tracks :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	source := model.timeline_add_source(&timeline, "display.mp4", 10, 1920, 1080, 30, .Absent)
	timeline.sources[source].mic = {path = strings.clone("display.mp4"), duration = 4, gain = 1}
	timeline.sources[source].system = {path = strings.clone("system.wav"), duration = 4, gain = 0}
	track := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, track, source, 0, 4, 1)

	frame := audio_at(&timeline, track, 1, 3)
	testing.expect(t, frame.count == 0, "a silent source with muted or duplicate tracks has no audio")
}

@(test)
test_audio_at_clamps_to_source_duration :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	source := model.timeline_add_source(&timeline, "display.mp4", 3, 1920, 1080, 30, .Present)
	track := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, track, source, 0, 3, 1)

	frame := audio_at(&timeline, track, 2.5, 99)
	testing.expect(t, frame.count == 1, "the source has one audio track")
	expect_close(t, frame.tracks[0].span, 0.5, "the track stops at the source duration")
}

@(test)
test_audio_at_mixes_audio_tracks_with_gain :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	video := model.timeline_add_source(&timeline, "video.mp4", 10, 1920, 1080, 30, .Present)
	music := model.timeline_add_source(&timeline, "music.wav", 10, 0, 0, 0, .Present)
	voice := model.timeline_add_source(&timeline, "voice.wav", 10, 0, 0, 0, .Present)

	media := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, media, video, 0, 10, 1)

	music_track := model.timeline_add_track(&timeline, .Audio)
	model.timeline_track(&timeline, music_track).gain = 0.5
	_ = add_clip(&timeline, music_track, music, 0, 10, 1)

	voice_track := model.timeline_add_track(&timeline, .Audio)
	model.timeline_track(&timeline, voice_track).gain = 0.25
	_ = add_clip(&timeline, voice_track, voice, 0, 10, 1)

	muted_track := model.timeline_add_track(&timeline, .Audio)
	muted := model.timeline_track(&timeline, muted_track)
	muted.gain = 1
	muted.muted = true
	_ = add_clip(&timeline, muted_track, voice, 0, 10, 1)

	silent_track := model.timeline_add_track(&timeline, .Audio)
	model.timeline_track(&timeline, silent_track).gain = 0
	_ = add_clip(&timeline, silent_track, music, 0, 10, 1)

	frame := audio_at(&timeline, media, 2, 3)
	testing.expect(t, frame.count == 3, "the embedded, music and voice tracks are selected")

	testing.expect(t, frame.tracks[0].path == "video.mp4", "the embedded track comes first")
	expect_close(t, frame.tracks[0].start, 2, "the embedded track starts at the output time")
	expect_close(t, frame.tracks[0].span, 1, "the embedded track spans the run")
	testing.expect(t, frame.tracks[0].gain == 1, "the embedded track is at unity")

	testing.expect(t, frame.tracks[1].path == "music.wav", "the first audio track is music")
	expect_close(t, frame.tracks[1].start, 2, "the music track starts at the output time")
	expect_close(t, frame.tracks[1].span, 1, "the music track spans the run")
	testing.expect(t, frame.tracks[1].gain == 0.5, "the music track keeps its gain")

	testing.expect(t, frame.tracks[2].path == "voice.wav", "the second audio track is the voice")
	testing.expect(t, frame.tracks[2].gain == 0.25, "the voice track keeps its gain")
}

@(test)
test_audio_track_maps_clip_to_source_time :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	music := model.timeline_add_source(&timeline, "music.wav", 10, 0, 0, 0, .Present)
	track := model.timeline_add_track(&timeline, .Audio)
	_ = add_clip(&timeline, track, music, 4, 6, 2)

	frame := audio_at(&timeline, -1, 0.5, 0.75)
	testing.expect(t, frame.count == 1, "the audio track is selected")
	expect_close(t, frame.tracks[0].start, 5, "the clip source time follows the speed")
	expect_close(t, frame.tracks[0].span, 0.5, "the run maps through the clip speed")
	testing.expect(t, frame.tracks[0].gain == 1, "the track defaults to unity gain")

	past, past_ok := frame_at(&timeline, 2)
	testing.expect(t, !past_ok, "the audio track does not extend the media program")
	testing.expect(t, past.count == 0, "an audio track draws no layers")
	ended := audio_at(&timeline, -1, 1.5, 2)
	testing.expect(t, ended.count == 0, "an audio track past its end adds nothing")
}

@(test)
test_audio_uses_the_program_media_track :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	bottom_source := model.timeline_add_source(&timeline, "bottom.mp4", 10, 1920, 1080, 30, .Present)
	top_source := model.timeline_add_source(&timeline, "top.mp4", 10, 1920, 1080, 30, .Present)
	bottom := model.timeline_add_track(&timeline, .Media)
	top := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, bottom, bottom_source, 0, 10, 1)
	_ = add_clip(&timeline, top, top_source, 0, 10, 1)

	frame := audio_at(&timeline, top, 2, 3)
	testing.expect(t, frame.count == 1, "the program media track supplies the embedded audio")
	testing.expect(t, frame.tracks[0].path == "top.mp4", "the program track chooses the embedded audio")

	primary := audio_at(&timeline, model.timeline_media_track(&timeline), 2, 3)
	testing.expect(t, primary.count == 1, "the primary media track still supplies one track")
	testing.expect(t, primary.tracks[0].path == "bottom.mp4", "the primary track keeps its own audio")
}

@(test)
test_audio_program_track_off_media_keeps_output_tracks :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	video := model.timeline_add_source(&timeline, "video.mp4", 10, 1920, 1080, 30, .Present)
	music := model.timeline_add_source(&timeline, "music.wav", 10, 0, 0, 0, .Present)
	media := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, media, video, 0, 10, 1)
	audio := model.timeline_add_track(&timeline, .Audio)
	_ = add_clip(&timeline, audio, music, 0, 10, 1)

	missing := audio_at(&timeline, -1, 2, 3)
	testing.expect(t, missing.count == 1, "a missing program track still mixes the audio tracks")
	testing.expect(t, missing.tracks[0].path == "music.wav", "the audio track is the only layer")

	on_audio := audio_at(&timeline, audio, 2, 3)
	testing.expect(t, on_audio.count == 1, "a non-media program track adds no embedded layer")
	testing.expect(t, on_audio.tracks[0].path == "music.wav", "the audio track is not embedded twice")
}

@(test)
test_audio_track_span_stops_at_its_clip_end :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	video := model.timeline_add_source(&timeline, "video.mp4", 10, 1920, 1080, 30, .Present)
	music := model.timeline_add_source(&timeline, "music.wav", 10, 0, 0, 0, .Present)

	media := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, media, video, 0, 10, 1)
	audio := model.timeline_add_track(&timeline, .Audio)
	_ = add_clip(&timeline, audio, music, 4, 6, 1)

	frame := audio_at(&timeline, media, 0, 10)
	testing.expect(t, frame.count == 2, "the embedded and audio tracks are selected")
	expect_close(t, frame.tracks[0].span, 10, "the embedded track spans the whole run")
	expect_close(t, frame.tracks[1].start, 4, "the audio track starts at its clip source")
	expect_close(t, frame.tracks[1].span, 2, "the audio track stops at its own clip end")
}

@(test)
test_audio_at_rejects_invalid_input :: proc(t: ^testing.T) {
	empty: model.Timeline
	empty_frame := audio_at(&empty, -1, 0, 1)
	testing.expect(t, empty_frame.count == 0, "an empty timeline has no audio")

	invalid: model.Timeline
	defer model.timeline_clear(&invalid)
	_ = model.timeline_add_source(&invalid, "display.mp4", 10, 1920, 1080, 30, .Present)
	track := model.timeline_add_track(&invalid, .Media)
	_ = add_clip(&invalid, track, 4, 0, 1, 1)
	invalid_frame := audio_at(&invalid, track, 0, 1)
	testing.expect(t, invalid_frame.count == 0, "an invalid source has no audio")

	silent: model.Timeline
	defer model.timeline_clear(&silent)
	quiet := model.timeline_add_source(&silent, "quiet.mp4", 10, 0, 0, 0, .Absent)
	audio_track := model.timeline_add_track(&silent, .Audio)
	_ = add_clip(&silent, audio_track, quiet, 0, 10, 1)
	invalid_track := model.timeline_add_track(&silent, .Audio)
	_ = add_clip(&silent, invalid_track, 5, 0, 10, 1)
	silent_frame := audio_at(&silent, -1, 1, 2)
	testing.expect(t, silent_frame.count == 0, "silent and invalid audio clips add no tracks")
}

@(test)
test_layer_output_time_inverts_the_clip_mapping :: proc(t: ^testing.T) {
	timeline := make_timeline(2)
	defer model.timeline_clear(&timeline)
	track := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, track, 0, 0, 2, 1)
	_ = add_clip(&timeline, track, 1, 2, 6, 2)

	early, ok := frame_at(&timeline, 1)
	testing.expect(t, ok, "the first clip has a frame")
	output, mapped := layer_output_time(&timeline, early.layers[0], 1)
	testing.expect(t, mapped, "a source time maps back to output")
	expect_close(t, output, 1, "speed 1 maps one to one")

	late, _ := frame_at(&timeline, 3)
	output_back, mapped_back := layer_output_time(&timeline, late.layers[0], late.layers[0].source_time)
	testing.expect(t, mapped_back, "a fast clip maps back to output")
	expect_close(t, output_back, 3, "the second clip keeps its output offset")

	_, missing := layer_output_time(&timeline, Layer{track = 9, clip = 0}, 0)
	testing.expect(t, !missing, "a layer without a track does not map")
}

@(test)
test_transition_needs_an_adjacent_previous_clip :: proc(t: ^testing.T) {
	timeline := make_timeline(1)
	defer model.timeline_clear(&timeline)
	track := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, track, 0, 0, 4, 1)
	timeline.tracks[track].clips[0].transition = effect.crossfade_ref({duration = 1})

	frame, ok := frame_at(&timeline, 0.5)
	testing.expect(t, ok, "the first clip has a frame")
	layer := frame.layers[0]
	testing.expect(t, !layer.transition.active, "a first clip has no outgoing side")
	testing.expect(t, layer.transition.ref.id == .None, "an inactive transition carries no ref")
	testing.expect(t, layer.transition.from_source == 0, "an inactive transition has a zero from source")
}

@(test)
test_transition_window_and_outgoing_mapping :: proc(t: ^testing.T) {
	timeline := make_timeline(2)
	defer model.timeline_clear(&timeline)
	track := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, track, 0, 0, 4, 1)
	_ = add_clip(&timeline, track, 1, 2, 6, 1)
	grade := effect.grade_ref({exposure = 0.5})
	timeline.tracks[track].clips[0].effect = grade
	timeline.tracks[track].clips[1].transition = effect.crossfade_ref({duration = 2})

	at_start, ok := frame_at(&timeline, 4)
	testing.expect(t, ok, "the boundary has a frame")
	layer := at_start.layers[0]
	testing.expect(t, layer.clip == 1, "the incoming clip owns the boundary")
	testing.expect(t, layer.transition.active, "an adjacent crossfade is active at its start")
	expect_close(t, f64(layer.transition.progress), 0, "progress starts at zero")
	testing.expect(t, layer.transition.from_source == 0, "the outgoing source is the previous clip")
	expect_close(
		t,
		layer.transition.from_source_time,
		4 - END_EPSILON,
		"the outgoing time freezes at the previous last frame",
	)
	testing.expect(t, layer.transition.from_effect.id == .Grade, "the outgoing grade is carried")
	expect_close(t, layer.source_time, 2, "the incoming source time is unchanged")

	mid, _ := frame_at(&timeline, 5)
	expect_close(t, f64(mid.layers[0].transition.progress), 0.5, "progress is linear")

	at_end, _ := frame_at(&timeline, 6)
	testing.expect(
		t,
		!at_end.layers[0].transition.active,
		"the window is half-open at duration end",
	)
}

@(test)
test_transition_duration_guard :: proc(t: ^testing.T) {
	timeline := make_timeline(2)
	defer model.timeline_clear(&timeline)
	track := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, track, 0, 0, 4, 1)
	_ = add_clip(&timeline, track, 1, 2, 6, 1)

	for duration in ([]f32{0, -1}) {
		timeline.tracks[track].clips[1].transition = effect.Ref {
			id      = .Crossfade,
			version = effect.CROSSFADE_VERSION,
			params  = {duration, 0, 0, 0},
		}
		frame, _ := frame_at(&timeline, 4.5)
		testing.expectf(
			t,
			!frame.layers[0].transition.active,
			"a duration of %v is inactive",
			duration,
		)
		testing.expectf(
			t,
			frame.layers[0].transition.progress == 0,
			"a guarded duration never divides",
		)
	}
}

@(test)
test_transition_source_time_stays_inside_the_previous_clip :: proc(t: ^testing.T) {
	timeline := make_timeline(2)
	defer model.timeline_clear(&timeline)
	track := model.timeline_add_track(&timeline, .Media)
	_ = add_clip(&timeline, track, 0, 1, 3, 1)
	_ = add_clip(&timeline, track, 1, 5, 9, 1)
	timeline.tracks[track].clips[1].transition = effect.crossfade_ref({duration = 1})
	previous := timeline.tracks[track].clips[0]

	frame, _ := frame_at(&timeline, 2.5)
	got := frame.layers[0].transition.from_source_time
	testing.expect(t, got >= previous.source_in, "the outgoing time never precedes source_in")
	testing.expect(t, got <= previous.source_out, "the outgoing time never passes source_out")
	expect_close(t, got, previous.source_out - END_EPSILON, "the outgoing frame is the last one")
}

