package composite

import "core:fmt"
import "core:testing"

import "../media"
import "../model"
import "../scene"

Fake :: struct {
	opened:  int,
	closed:  int,
	reads:   int,
	read_at: f64,
	open_ok: bool,
	read_ok: bool,
	out_w:   int,
	out_h:   int,
}

fake_open :: proc(data: rawptr, _: string, _: u32) -> (bool, media.Error) {
	fake := cast(^Fake)data
	fake.opened += 1
	if !fake.open_ok {
		return false, media.make_error("fake layer open failed")
	}
	return true, {}
}

fake_info :: proc(data: rawptr) -> media.Info {
	fake := cast(^Fake)data
	return {out_w = fake.out_w, out_h = fake.out_h, fps = 30, hardware = true}
}

fake_read_at_texture :: proc(
	data: rawptr,
	seconds: f64,
	_: []u32,
	texture: rawptr,
) -> (
	pts, dur: i64,
	ok: bool,
) {
	fake := cast(^Fake)data
	if !fake.read_ok || texture == nil {
		return 0, 0, false
	}
	fake.reads += 1
	fake.read_at = seconds
	return i64(seconds * 1e7), i64(1e7 / 30), true
}

fake_close :: proc(data: rawptr) {
	(cast(^Fake)data).closed += 1
}

fake_source :: proc(fake: ^Fake) -> media.Source {
	return {
		data = rawptr(fake),
		open = fake_open,
		info = fake_info,
		read_at_texture = fake_read_at_texture,
		close = fake_close,
	}
}

make_fake :: proc() -> Fake {
	return {
		open_ok = true,
		read_ok = true,
		out_w = 320,
		out_h = 180,
	}
}

SENTINEL_TEXTURE :: rawptr(uintptr(0xB000_0000))

fake_texture_create :: proc(_: int, _: int) -> rawptr {
	return SENTINEL_TEXTURE
}

fake_texture_destroy :: proc(_: rawptr, _: u64) {}

make_service :: proc(first, second: ^Fake) -> Service {
	service: Service
	init(
		&service,
		1280,
		{fake_source(first), fake_source(second)},
		{texture_create = fake_texture_create, texture_destroy = fake_texture_destroy},
	)
	return service
}

make_timeline :: proc(sources: int) -> model.Timeline {
	timeline: model.Timeline
	for index in 0 ..< sources {
		path := fmt.aprintf("source-%d.mp4", index)
		defer delete(path)
		_ = model.timeline_add_source(&timeline, path, 10, 1920, 1080, 30, false)
	}
	return timeline
}

add_clip :: proc(timeline: ^model.Timeline, track, source: int, source_in, source_out: f64) {
	_ = model.track_add_clip(
		model.timeline_track(timeline, track),
		source,
		source_in,
		source_out,
		1,
	)
}

cover :: proc(track, source: int, at: f64) -> Cover {
	return {
		track = track,
		source = source,
		source_time = at,
		fps = 30,
		opacity = 1,
		path = fmt.aprintf("source-%d.mp4", source, allocator = context.temp_allocator),
	}
}

@(test)
test_plan_takes_the_topmost_layers_above_the_program :: proc(t: ^testing.T) {
	timeline := make_timeline(3)
	defer model.timeline_clear(&timeline)
	bottom := model.timeline_add_track(&timeline, .Media)
	middle := model.timeline_add_track(&timeline, .Media)
	top := model.timeline_add_track(&timeline, .Media)
	add_clip(&timeline, bottom, 0, 0, 4)
	add_clip(&timeline, middle, 1, 0, 4)
	add_clip(&timeline, top, 2, 0, 4)

	frame, ok := scene.frame_at(&timeline, 1)
	testing.expect(t, ok, "the stack has a frame")
	covers: [FOLLOWERS]Cover
	count := plan(&timeline, frame, bottom, &covers)
	testing.expect(t, count == 2, "the bounded pool takes two layers")
	testing.expect(t, covers[0].track == top, "the top layer is decoded first")
	testing.expect(t, covers[1].track == middle, "the next layer down follows")
	testing.expect(t, covers[0].source_time == 1, "the layer carries its source time")
	testing.expect(t, abs(covers[0].opacity - 1) < 1e-6, "the layer keeps its opacity")
}

@(test)
test_plan_drops_the_bottom_of_a_tall_stack :: proc(t: ^testing.T) {
	timeline := make_timeline(4)
	defer model.timeline_clear(&timeline)
	for index in 0 ..< 4 {
		track := model.timeline_add_track(&timeline, .Media)
		add_clip(&timeline, track, index, 0, 4)
	}

	frame, _ := scene.frame_at(&timeline, 1)
	covers: [FOLLOWERS]Cover
	count := plan(&timeline, frame, 0, &covers)
	testing.expect(t, count == FOLLOWERS, "the pool is bounded")
	testing.expect(t, covers[0].track == 3, "the highest layer survives")
	testing.expect(t, covers[1].track == 2, "the layer below it survives")
}

@(test)
test_plan_skips_a_program_layer_in_the_middle :: proc(t: ^testing.T) {
	timeline := make_timeline(3)
	defer model.timeline_clear(&timeline)
	for index in 0 ..< 3 {
		track := model.timeline_add_track(&timeline, .Media)
		add_clip(&timeline, track, index, 0, 4)
	}

	frame, _ := scene.frame_at(&timeline, 1)
	covers: [FOLLOWERS]Cover
	count := plan(&timeline, frame, 1, &covers)
	testing.expect(t, count == 1, "only the layer above the program is covered")
	testing.expect(t, covers[0].track == 2, "the layer above the program is covered")
}

@(test)
test_plan_leaves_a_topmost_program_uncovered :: proc(t: ^testing.T) {
	timeline := make_timeline(2)
	defer model.timeline_clear(&timeline)
	bottom := model.timeline_add_track(&timeline, .Media)
	top := model.timeline_add_track(&timeline, .Media)
	add_clip(&timeline, bottom, 0, 0, 4)
	add_clip(&timeline, top, 1, 0, 4)

	frame, _ := scene.frame_at(&timeline, 1)
	covers: [FOLLOWERS]Cover
	count := plan(&timeline, frame, top, &covers)
	testing.expect(t, count == 0, "a layer under an opaque program is not decoded")
}

@(test)
test_a_covered_layer_decodes_once_per_frame :: proc(t: ^testing.T) {
	first := make_fake()
	second := make_fake()
	service := make_service(&first, &second)
	defer shutdown(&service)

	update(&service, []Cover{cover(1, 0, 1.0)})
	testing.expect(t, step(&service, 0), "the layer decodes")
	testing.expect(t, first.opened == 1 && first.reads == 1, "one open and one read")

	decoded, ok := layer(&service, 1)
	testing.expect(t, ok, "the decoded frame is presented")
	testing.expect(t, decoded.width == 320 && decoded.height == 180, "the frame reports its size")
	testing.expect(t, decoded.texture == SENTINEL_TEXTURE, "the frame is a GPU texture")
	first_key := decoded.key
	testing.expect(t, first_key > KEY_BASE, "compositor keys sit above the player's range")

	update(&service, []Cover{cover(1, 0, 1.001)})
	testing.expect(t, !step(&service, 0), "a target inside the same frame is not decoded again")
	again, _ := layer(&service, 1)
	testing.expect(t, again.key == first_key, "the frame stays presented")

	update(&service, []Cover{cover(1, 0, 1.04)})
	testing.expect(t, step(&service, 0), "the next frame decodes")
	next, _ := layer(&service, 1)
	testing.expect(t, next.key != first_key, "the next frame swaps to the other texture")
	testing.expect(t, first.reads == 2, "the reader advanced")
}

@(test)
test_clearing_the_cover_stops_decoding :: proc(t: ^testing.T) {
	first := make_fake()
	second := make_fake()
	service := make_service(&first, &second)
	defer shutdown(&service)

	update(&service, []Cover{cover(2, 0, 0.5)})
	_ = step(&service, 0)
	playing_stats := stats(&service)
	testing.expect(t, playing_stats.live == 1, "one layer is live")

	update(&service, nil)
	testing.expect(t, !step(&service, 0), "an uncovered slot is idle")
	_, ok := layer(&service, 2)
	testing.expect(t, !ok, "an uncovered layer is not drawn")
}

@(test)
test_a_read_failure_reports_its_track_and_latches :: proc(t: ^testing.T) {
	first := make_fake()
	first.read_ok = false
	second := make_fake()
	service := make_service(&first, &second)
	defer shutdown(&service)

	update(&service, []Cover{cover(1, 0, 0.5)})
	testing.expect(t, !step(&service, 0), "a failed read delivers nothing")
	track, failed := failed(&service)
	testing.expect(t, failed && track == 1, "the failed track is reported")
	testing.expect(t, !step(&service, 0), "the failure latches instead of spinning")
	testing.expect(t, first.reads == 0, "no frame was read")

	first.read_ok = true
	update(&service, []Cover{cover(1, 1, 0.5)})
	testing.expect(t, step(&service, 0), "a new source clears the failure")
	_, ok := layer(&service, 1)
	testing.expect(t, ok, "the recovered layer draws")
}

@(test)
test_a_follower_moves_to_the_slot_of_its_track :: proc(t: ^testing.T) {
	first := make_fake()
	second := make_fake()
	service := make_service(&first, &second)
	defer shutdown(&service)

	update(&service, []Cover{cover(1, 0, 0.5), cover(2, 0, 0.5)})
	testing.expect(t, step(&service, 0) && step(&service, 1), "both layers decode")
	testing.expect(t, stats(&service).live == 2, "two layers are live")

	update(&service, []Cover{cover(2, 0, 0.5)})
	testing.expect(t, !step(&service, 0) && !step(&service, 1), "only the covered track stays due")
	_, stale := layer(&service, 1)
	testing.expect(t, !stale, "the dropped track is not drawn")
	if survivor, ok := layer(&service, 2); ok {
		testing.expect(t, survivor.track == 2, "the surviving track keeps its decoder")
	} else {
		testing.expect(t, false, "the surviving track still draws")
	}
}

@(test)
test_a_source_change_reuses_the_pooled_textures :: proc(t: ^testing.T) {
	first := make_fake()
	second := make_fake()
	service := make_service(&first, &second)
	defer shutdown(&service)

	update(&service, []Cover{cover(1, 0, 0.5)})
	_ = step(&service, 0)
	before, ok := layer(&service, 1)
	testing.expect(t, ok, "the first source draws")

	update(&service, []Cover{cover(1, 1, 0.5)})
	testing.expect(t, step(&service, 0), "the new source decodes")
	after, ok_after := layer(&service, 1)
	testing.expect(t, ok_after, "the new source draws")
	testing.expect(t, after.key == before.key + 1 || after.key + 1 == before.key, "the pooled texture pair is reused across the source change")
	testing.expect(t, first.opened == 2 && first.closed == 1, "the old reader is closed and the new one opened")
}

@(test)
test_reassigning_a_slot_to_another_track_redraws :: proc(t: ^testing.T) {
	first := make_fake()
	second := make_fake()
	service := make_service(&first, &second)
	defer shutdown(&service)

	update(&service, []Cover{cover(1, 0, 0.5)})
	_ = step(&service, 0)
	before, _ := layer(&service, 1)

	update(&service, []Cover{cover(2, 0, 0.5)})
	testing.expect(t, step(&service, 0), "the new track decodes even at the same frame index")
	_, stale := layer(&service, 1)
	testing.expect(t, !stale, "the previous track no longer draws")
	after, ok := layer(&service, 2)
	testing.expect(t, ok && after.key != before.key, "the new track draws its own frame")
}

@(test)
test_shutdown_releases_the_reader :: proc(t: ^testing.T) {
	first := make_fake()
	second := make_fake()
	service := make_service(&first, &second)

	update(&service, []Cover{cover(1, 0, 0.5)})
	_ = step(&service, 0)
	shutdown(&service)
	testing.expect(t, first.closed == 1, "the layer reader is closed once")
	_, ok := layer(&service, 1)
	testing.expect(t, !ok, "no frame survives shutdown")
}
