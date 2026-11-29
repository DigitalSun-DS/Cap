package scene

import "core:fmt"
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
