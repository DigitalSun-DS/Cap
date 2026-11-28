package history

import "core:testing"

import "../model"

make_timeline :: proc() -> model.Timeline {
	timeline: model.Timeline
	source := model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, true)
	_ = model.timeline_add_clip(&timeline, source, 0, 5, 1, "first")
	_ = model.timeline_add_clip(&timeline, source, 5, 9, 2, "second")
	return timeline
}

@(test)
test_snapshot_round_trips_names_and_ranges :: proc(t: ^testing.T) {
	timeline := make_timeline()
	defer model.timeline_clear(&timeline)

	snapshot := take(&timeline)
	defer free(&snapshot)
	testing.expect(t, len(snapshot.clips) == 2, "every clip is captured")
	testing.expect(t, raw_data(snapshot.clips[0].name) != raw_data(timeline.clips[0].name), "the name is cloned, not shared")

	timeline.clips[0].source_out = 1
	timeline.clips[1].source_in = 2
	testing.expect(t, snapshot.clips[0].source_out == 5, "the snapshot does not follow later edits")
	testing.expect(t, snapshot.clips[1].source_in == 5, "every clip's range is frozen")
	testing.expect(t, snapshot.clips[1].name == "second", "the snapshot keeps the original name")

	apply(&snapshot, &timeline)
	testing.expect(t, len(snapshot.clips) == 0, "apply consumes the snapshot")
	testing.expect(t, len(timeline.clips) == 2, "apply restores the clips")
	testing.expect(t, timeline.clips[0].source_out == 5, "apply restores the range")
	testing.expect(t, timeline.clips[1].name == "second", "apply restores the name")
	testing.expect(t, timeline.clips[1].speed == 2, "apply restores the speed")
}

@(test)
test_push_caps_the_stack_and_drops_the_oldest :: proc(t: ^testing.T) {
	stack: [dynamic]Snapshot
	defer clear_all(&stack)

	for index in 0 ..< 5 {
		timeline: model.Timeline
		source := model.timeline_add_source(&timeline, "a.mp4", 10, 1920, 1080, 30, false)
		_ = model.timeline_add_clip(&timeline, source, 0, f64(index + 1), 1)
		push(&stack, take(&timeline), 3)
		model.timeline_clear(&timeline)
	}

	testing.expect(t, len(stack) == 3, "the stack is capped")
	testing.expect(t, stack[0].clips[0].source_out == 3, "the oldest snapshot is dropped")
	testing.expect(t, stack[2].clips[0].source_out == 5, "the newest snapshot is kept")
}

@(test)
test_clear_all_frees_every_snapshot :: proc(t: ^testing.T) {
	stack: [dynamic]Snapshot

	timeline := make_timeline()
	defer model.timeline_clear(&timeline)
	push(&stack, take(&timeline))
	apply(&stack[0], &timeline)

	clear_all(&stack)
	testing.expect(t, len(stack) == 0, "the stack is empty")
	testing.expect(t, stack == nil, "the backing store is released")
}
