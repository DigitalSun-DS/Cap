package composite

import "core:fmt"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"

import "../media"
import "../model"
import "../scene"

Gate :: struct {
	mutex:   sync.Mutex,
	cond:    sync.Cond,
	block:   bool,
	entered: bool,
	release: bool,
}

gate_wait :: proc(gate: ^Gate) {
	sync.lock(&gate.mutex)
	defer sync.unlock(&gate.mutex)
	if !gate.block {
		return
	}
	gate.block = false
	gate.entered = true
	sync.cond_broadcast(&gate.cond)
	for !gate.release {
		sync.cond_wait(&gate.cond, &gate.mutex)
	}
}

gate_wait_entered :: proc(gate: ^Gate) {
	sync.lock(&gate.mutex)
	defer sync.unlock(&gate.mutex)
	for !gate.entered {
		sync.cond_wait(&gate.cond, &gate.mutex)
	}
}

gate_release :: proc(gate: ^Gate) {
	sync.lock(&gate.mutex)
	gate.release = true
	sync.cond_broadcast(&gate.cond)
	sync.unlock(&gate.mutex)
}

Fake :: struct {
	opened:              int,
	closed:              int,
	reads:               int,
	read_calls:          int,
	read_at:             f64,
	read_textures:       [8]rawptr,
	read_texture_count:  int,
	open_ok:             bool,
	read_ok:             bool,
	out_w:               int,
	out_h:               int,
	last_w:              int,
	gate:                ^Gate,
}

fake_open :: proc(data: rawptr, _: string, out_w: u32) -> (bool, media.Error) {
	fake := cast(^Fake)data
	fake.opened += 1
	fake.last_w = int(out_w)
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
	fake.read_calls += 1
	if fake.read_texture_count < len(fake.read_textures) {
		fake.read_textures[fake.read_texture_count] = texture
		fake.read_texture_count += 1
	}
	if fake.gate != nil {
		gate_wait(fake.gate)
	}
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

Texture_Fakes :: struct {
	mutex:     sync.Mutex,
	next:      uintptr,
	live:      [16]rawptr,
	live_count: int,
	created:   int,
	destroyed: int,
	unknown:   int,
}

fake_texture_create :: proc(user: rawptr, _: int, _: int) -> rawptr {
	fakes := cast(^Texture_Fakes)user
	sync.lock(&fakes.mutex)
	defer sync.unlock(&fakes.mutex)
	fakes.next += 1
	fakes.created += 1
	texture := rawptr(0x10_000 + fakes.next * 0x10)
	fakes.live[fakes.live_count] = texture
	fakes.live_count += 1
	return texture
}

fake_texture_destroy :: proc(user: rawptr, texture: rawptr, _: u64) {
	fakes := cast(^Texture_Fakes)user
	sync.lock(&fakes.mutex)
	defer sync.unlock(&fakes.mutex)
	for index in 0 ..< fakes.live_count {
		if fakes.live[index] != texture {
			continue
		}
		fakes.live[index] = fakes.live[fakes.live_count - 1]
		fakes.live_count -= 1
		fakes.destroyed += 1
		return
	}
	fakes.unknown += 1
}

texture_live :: proc(fakes: ^Texture_Fakes) -> int {
	sync.lock(&fakes.mutex)
	defer sync.unlock(&fakes.mutex)
	return fakes.live_count
}

make_service :: proc(first, second: ^Fake, textures: ^Texture_Fakes) -> Service {
	service: Service
	init(
		&service,
		{fake_source(first), fake_source(second)},
		{
			user = rawptr(textures),
			texture_create = fake_texture_create,
			texture_destroy = fake_texture_destroy,
		},
	)
	return service
}

make_timeline :: proc(sources: int) -> model.Timeline {
	timeline: model.Timeline
	for index in 0 ..< sources {
		path := fmt.aprintf("source-%d.mp4", index)
		defer delete(path)
		_ = model.timeline_add_source(&timeline, path, 10, 1920, 1080, 30, .Absent)
		timeline.sources[index].proxy_path = fmt.aprintf("source-%d.mp4.proxy.mp4", index)
		timeline.sources[index].proxy_w = 1280
		timeline.sources[index].proxy_h = 720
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
	return cover_for({track = track}, source, at)
}

cover_for :: proc(key: Layer_Key, source: int, at: f64) -> Cover {
	return {
		key = key,
		source = source,
		source_time = at,
		fps = 30,
		path = fmt.aprintf("source-%d.mp4.proxy.mp4", source, allocator = context.temp_allocator),
	}
}

layer_id :: proc(track, clip: int) -> Layer_Key {
	return {track = track, clip = clip}
}

// Reads a layer and releases its pin immediately; the returned texture and key
// stay valid as values for comparison.
probe :: proc(service: ^Service, key: Layer_Key) -> (Layer, bool) {
	read, ok := layer(service, key)
	if ok {
		unpin(service, read.pin)
	}
	return read, ok
}

wait_for_covers :: proc(service: ^Service, covers: []Cover) -> bool {
	deadline := time.tick_now()
	for time.duration_milliseconds(time.tick_since(deadline)) < 3000 {
		live := 0
		for cover in covers {
			if _, ok := probe(service, cover.key); ok {
				live += 1
			}
		}
		if live == len(covers) {
			return true
		}
		thread.yield()
	}
	return false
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
	testing.expect(t, covers[0].key.track == top, "the top layer is decoded first")
	testing.expect(t, covers[1].key.track == middle, "the next layer down follows")
	testing.expect(t, covers[0].source_time == 1, "the layer carries its source time")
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
	testing.expect(t, covers[0].key.track == 3, "the highest layer survives")
	testing.expect(t, covers[1].key.track == 2, "the layer below it survives")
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
	testing.expect(t, covers[0].key.track == 2, "the layer above the program is covered")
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
test_cover_of_uses_the_proxy_path_and_dimensions :: proc(t: ^testing.T) {
	timeline := make_timeline(1)
	defer model.timeline_clear(&timeline)

	source := timeline.sources[0]
	retrieved, ok := cover_of(&timeline, {track = 1, source = 0, source_time = 1.5})
	testing.expect(t, ok, "a source with a ready proxy is covered")
	testing.expect_value(t, retrieved.path, source.proxy_path)
	testing.expect(t, retrieved.path != source.path, "the cover never decodes the original")
	testing.expect_value(t, retrieved.src_w, source.proxy_w)
	testing.expect_value(t, retrieved.src_h, source.proxy_h)
	testing.expect(
		t,
		retrieved.src_w != source.width && retrieved.src_h != source.height,
		"the cover sizes from the proxy, not the original",
	)
	testing.expect_value(t, retrieved.source, 0)
	testing.expect_value(t, retrieved.source_time, 1.5)
}

@(test)
test_cover_of_rejects_a_source_without_a_ready_proxy :: proc(t: ^testing.T) {
	timeline := make_timeline(2)
	defer model.timeline_clear(&timeline)
	delete(timeline.sources[1].proxy_path)
	timeline.sources[1].proxy_path = ""
	testing.expect(t, timeline.sources[1].path != "", "the original path is present but unused")

	_, ok := cover_of(&timeline, {track = 1, source = 1, source_time = 1})
	testing.expect(t, !ok, "a source with no ready proxy gets no cover")

	frame: scene.Frame
	frame.count = 2
	frame.layers[0] = {track = 0, source = 0, opacity = 1}
	frame.layers[1] = {track = 1, source = 1, opacity = 0.5}
	covers: [FOLLOWERS]Cover
	missing := -1
	count := plan(&timeline, frame, 0, &covers, nearest_first = true, missing = &missing)
	testing.expect_value(t, count, 0)
	testing.expect_value(t, missing, 1)
}

@(test)
test_a_covered_layer_decodes_once_per_frame :: proc(t: ^testing.T) {
	first := make_fake()
	second := make_fake()
	textures: Texture_Fakes
	service := make_service(&first, &second, &textures)
	defer shutdown(&service)

	update(&service, []Cover{cover(1, 0, 1.0)})
	testing.expect(t, step(&service, 0), "the layer decodes")
	testing.expect(t, first.opened == 1 && first.reads == 1, "one open and one read")

	decoded, ok := probe(&service, layer_id(1, 0))
	testing.expect(t, ok, "the decoded frame is presented")
	testing.expect(t, decoded.width == 320 && decoded.height == 180, "the frame reports its size")
	testing.expect(t, decoded.key > KEY_BASE, "compositor keys sit above the player's range")
	testing.expect(
		t,
		decoded.texture == first.read_textures[0],
		"the presented texture is the one just read",
	)
	first_key := decoded.key

	update(&service, []Cover{cover(1, 0, 1.001)})
	testing.expect(t, !step(&service, 0), "a target inside the same frame is not decoded again")
	again, _ := probe(&service, layer_id(1, 0))
	testing.expect(t, again.key == first_key, "the frame stays presented")

	update(&service, []Cover{cover(1, 0, 1.04)})
	testing.expect(t, step(&service, 0), "the next frame decodes")
	next, _ := probe(&service, layer_id(1, 0))
	testing.expect(t, next.key != first_key, "the next frame swaps to the other texture")
	testing.expect(
		t,
		next.texture == first.read_textures[1] && next.texture != decoded.texture,
		"a frame is never read into the texture that is presented",
	)
	testing.expect(t, first.reads == 2, "the reader advanced")
	testing.expect(t, texture_live(&textures) == 2, "the pair is reused")
}

@(test)
test_a_layer_key_names_the_layer_not_only_its_track :: proc(t: ^testing.T) {
	base := scene.Layer{track = 2, clip = 3, z = 1}
	same := scene.Layer{track = 2, clip = 3, z = 1}
	moved := scene.Layer{track = 2, clip = 3, z = 2}
	other_clip := scene.Layer{track = 2, clip = 4, z = 1}

	testing.expect(t, layer_key(base) == layer_key(same), "the same layer has the same key")
	testing.expect(t, layer_key(base) == layer_key(moved), "a stack move keeps the layer's identity")
	testing.expect(t, layer_key(base) != layer_key(other_clip), "a clip change is a different key")
}

@(test)
test_a_same_track_clip_change_retargets_the_slot :: proc(t: ^testing.T) {
	first := make_fake()
	second := make_fake()
	textures: Texture_Fakes
	service := make_service(&first, &second, &textures)
	defer shutdown(&service)

	clip_a := Layer_Key{track = 1, clip = 0}
	clip_b := Layer_Key{track = 1, clip = 1}
	update(&service, []Cover{cover_for(clip_a, 0, 0.5)})
	testing.expect(t, step(&service, 0), "the first clip decodes")
	before, ok_before := probe(&service, clip_a)
	testing.expect(t, ok_before, "the first clip draws")

	update(&service, []Cover{cover_for(clip_b, 0, 0.5)})
	kept, kept_ok := probe(&service, clip_b)
	testing.expect(t, kept_ok, "the layer stays drawable across a same-source cut")
	testing.expect(t, kept.texture == before.texture, "the front texture is kept")
	_, stale := probe(&service, clip_a)
	testing.expect(t, !stale, "the previous clip no longer draws")
	testing.expect(t, step(&service, 0), "the next clip decodes even at the same frame index")
	after, ok_after := probe(&service, clip_b)
	testing.expect(t, ok_after, "the new clip draws")
	testing.expect(t, after.texture != before.texture, "the new clip presents its own frame")
	testing.expect(t, first.opened == 1, "the reader is not reopened")
	testing.expect(t, first.reads == 2, "the reader delivered both clips")
}

@(test)
test_a_layer_key_reuses_its_slot_across_output_times :: proc(t: ^testing.T) {
	first := make_fake()
	second := make_fake()
	textures: Texture_Fakes
	service := make_service(&first, &second, &textures)
	defer shutdown(&service)

	key := Layer_Key{track = 1, clip = 0}
	update(&service, []Cover{cover_for(key, 0, 0.5)})
	testing.expect(t, step(&service, 0), "the layer decodes")
	before, _ := probe(&service, key)
	pair := service.slots[0].textures

	update(&service, []Cover{cover_for(key, 0, 0.54)})
	testing.expect(t, step(&service, 0), "the next frame decodes")
	after, ok := probe(&service, key)
	testing.expect(t, ok, "the layer still draws")
	testing.expect(t, after.key != before.key, "the next frame swaps textures")
	testing.expect(t, service.slots[0].textures == pair, "the texture pair is reused")
	testing.expect(t, first.opened == 1, "the reader is not reopened")
	testing.expect(t, first.reads == 2, "the reader advanced")
}

@(test)
test_two_slots_keep_distinct_keys :: proc(t: ^testing.T) {
	first := make_fake()
	second := make_fake()
	textures: Texture_Fakes
	service := make_service(&first, &second, &textures)
	defer shutdown(&service)

	update(&service, []Cover{cover(1, 0, 0.5), cover(2, 0, 0.5)})
	testing.expect(t, step(&service, 0) && step(&service, 1), "both layers decode")
	lower, has_lower := probe(&service, layer_id(1, 0))
	upper, has_upper := probe(&service, layer_id(2, 0))
	testing.expect(t, has_lower && has_upper, "both frames are presented")
	testing.expect(t, lower.key != upper.key, "each slot owns its own key")
	testing.expect(t, lower.key > KEY_BASE && upper.key > KEY_BASE, "both sit above the player's range")
	testing.expect(t, lower.texture != upper.texture, "each slot owns its own textures")
	testing.expect(t, texture_live(&textures) == 4, "each slot created a pair")
}

@(test)
test_a_changed_target_only_discards_its_own_read :: proc(t: ^testing.T) {
	first := make_fake()
	second := make_fake()
	textures: Texture_Fakes
	gate := Gate{block = true}
	first.gate = &gate
	service := make_service(&first, &second, &textures)
	testing.expect(t, start(&service), "the worker starts")
	defer shutdown(&service)

	covers := [2]Cover{cover(2, 0, 0.5), cover(1, 0, 0.5)}
	update(&service, covers[:])
	gate_wait_entered(&gate)

	// Slot 0 is mid-read; only slot 1's target changes.
	update(&service, []Cover{cover(2, 0, 0.5), cover(1, 0, 0.54)})
	gate_release(&gate)

	testing.expect(t, wait_for_covers(&service, covers[:]), "both layers present a frame")
	testing.expect(
		t,
		stats(&service).reads == 2,
		"an untouched slot keeps the read that was in flight",
	)
}

@(test)
test_clearing_the_cover_stops_decoding :: proc(t: ^testing.T) {
	first := make_fake()
	second := make_fake()
	textures: Texture_Fakes
	service := make_service(&first, &second, &textures)
	defer shutdown(&service)

	update(&service, []Cover{cover(2, 0, 0.5)})
	_ = step(&service, 0)
	playing_stats := stats(&service)
	testing.expect(t, playing_stats.live == 1, "one layer is live")

	update(&service, nil)
	testing.expect(t, !step(&service, 0), "an uncovered slot is idle")
	_, ok := probe(&service, layer_id(2, 0))
	testing.expect(t, !ok, "an uncovered layer is not drawn")
	testing.expect(t, first.opened == 1, "one uncovered publish keeps the decoder")
}

@(test)
test_an_idle_slot_releases_its_reader_and_frames :: proc(t: ^testing.T) {
	first := make_fake()
	second := make_fake()
	textures: Texture_Fakes
	service := make_service(&first, &second, &textures)
	defer shutdown(&service)

	update(&service, []Cover{cover(1, 0, 0.5)})
	_ = step(&service, 0)
	for _ in 0 ..< IDLE_TICKS {
		update(&service, nil)
	}
	testing.expect(t, first.closed == 0, "the worker owns the release")
	pump(&service)
	collect_retired(&service)
	testing.expect(t, first.closed == 1, "an idle slot closes its reader")
	testing.expect(t, stats(&service).readers == 0, "no reader stays open")
	testing.expect(t, texture_live(&textures) == 0, "the idle textures are destroyed")
	testing.expect(t, textures.unknown == 0, "no texture is destroyed twice")
	_, ok := probe(&service, layer_id(1, 0))
	testing.expect(t, !ok, "the released slot draws nothing")
}

@(test)
test_release_all_drops_every_slot :: proc(t: ^testing.T) {
	first := make_fake()
	second := make_fake()
	textures: Texture_Fakes
	service := make_service(&first, &second, &textures)
	defer shutdown(&service)

	update(&service, []Cover{cover(1, 0, 0.5), cover(2, 0, 0.5)})
	_ = step(&service, 0)
	_ = step(&service, 1)
	release_all(&service)
	pump(&service)
	collect_retired(&service)

	testing.expect(t, first.closed == 1 && second.closed == 1, "both readers close")
	testing.expect(t, stats(&service).readers == 0, "the pool holds no reader")
	testing.expect(t, texture_live(&textures) == 0, "the pool holds no texture")
	_, lower := probe(&service, layer_id(1, 0))
	_, upper := probe(&service, layer_id(2, 0))
	testing.expect(t, !lower && !upper, "no layer survives the drop")
}

@(test)
test_a_failed_read_retries_with_backoff_then_latches :: proc(t: ^testing.T) {
	first := make_fake()
	first.read_ok = false
	second := make_fake()
	textures: Texture_Fakes
	service := make_service(&first, &second, &textures)
	defer shutdown(&service)

	update(&service, []Cover{cover(1, 0, 0.5)})
	testing.expect(t, !step(&service, 0), "a failed read delivers nothing")
	key, has_failure := failed(&service)
	testing.expect(t, has_failure && key.track == 1, "the failed track is reported")
	testing.expect(t, service.slots[0].attempts == 1, "the first attempt is counted")
	testing.expect(t, !step(&service, 0), "the retry waits for its backoff")

	update(&service, []Cover{cover(1, 0, 0.5)})
	testing.expect(t, !step(&service, 0), "the second attempt fails")
	testing.expect(t, service.slots[0].attempts == 2 && service.slots[0].retry_in == 2, "the delay grows")

	update(&service, []Cover{cover(1, 0, 0.5)})
	update(&service, []Cover{cover(1, 0, 0.5)})
	testing.expect(t, !step(&service, 0), "the third attempt fails")
	testing.expect(t, service.slots[0].failed, "the target latches after the retry budget")
	testing.expect(t, !step(&service, 0), "a latched target is not retried")
	testing.expect(t, first.read_calls == RETRY_LIMIT, "the retry budget is bounded")

	first.read_ok = true
	update(&service, []Cover{cover(1, 0, 0.54)})
	testing.expect(t, step(&service, 0), "a new target clears the latch and decodes")
	_, ok := probe(&service, layer_id(1, 0))
	testing.expect(t, ok, "the recovered layer draws")
	_, still_failed := failed(&service)
	testing.expect(t, !still_failed, "a decoded frame clears the error")
}

@(test)
test_an_uncovered_failure_clears :: proc(t: ^testing.T) {
	first := make_fake()
	first.read_ok = false
	second := make_fake()
	textures: Texture_Fakes
	service := make_service(&first, &second, &textures)
	defer shutdown(&service)

	update(&service, []Cover{cover(1, 0, 0.5)})
	_ = step(&service, 0)
	_, covered := failed(&service)
	testing.expect(t, covered, "the failure is reported while covered")
	update(&service, nil)
	_, uncovered := failed(&service)
	testing.expect(t, !uncovered, "an uncovered layer is no longer reported")
}

@(test)
test_a_follower_moves_to_the_slot_of_its_track :: proc(t: ^testing.T) {
	first := make_fake()
	second := make_fake()
	textures: Texture_Fakes
	service := make_service(&first, &second, &textures)
	defer shutdown(&service)

	update(&service, []Cover{cover(1, 0, 0.5), cover(2, 0, 0.5)})
	testing.expect(t, step(&service, 0) && step(&service, 1), "both layers decode")
	testing.expect(t, stats(&service).live == 2, "two layers are live")

	update(&service, []Cover{cover(2, 0, 0.5)})
	testing.expect(t, !step(&service, 0) && !step(&service, 1), "only the covered track stays due")
	_, stale := probe(&service, layer_id(1, 0))
	testing.expect(t, !stale, "the dropped track is not drawn")
	if survivor, ok := probe(&service, layer_id(2, 0)); ok {
		testing.expect(t, survivor.identity.track == 2, "the surviving track keeps its decoder")
	} else {
		testing.expect(t, false, "the surviving track still draws")
	}
}

@(test)
test_a_cover_resize_reopens_the_reader_at_the_new_width :: proc(t: ^testing.T) {
	first := make_fake()
	second := make_fake()
	textures: Texture_Fakes
	service := make_service(&first, &second, &textures)
	defer shutdown(&service)

	resized := cover(1, 0, 0.5)
	resized.src_w = 320
	resized.src_h = 180
	resized.out_w = 320
	update(&service, []Cover{resized})
	testing.expect(t, step(&service, 0), "the layer decodes")
	testing.expect_value(t, first.last_w, 320)

	first.out_w = 160
	resized.out_w = 160
	update(&service, []Cover{resized})
	testing.expect(t, step(&service, 0), "the resized layer decodes")
	testing.expect_value(t, first.last_w, 160)
	testing.expect_value(t, first.opened, 2)
}

@(test)
test_each_slot_sizes_from_its_own_cover :: proc(t: ^testing.T) {
	first := make_fake()
	second := make_fake()
	first.out_w, first.out_h = 320, 180
	second.out_w, second.out_h = 640, 360
	textures: Texture_Fakes
	service := make_service(&first, &second, &textures)
	defer shutdown(&service)

	small := cover_for(layer_id(1, 0), 0, 0.5)
	small.out_w = 320
	large := cover_for(layer_id(2, 0), 1, 0.5)
	large.out_w = 640
	update(&service, []Cover{small, large})
	testing.expect(t, step(&service, 0) && step(&service, 1), "both layers decode")
	testing.expect_value(t, service.slots[0].request_w, 320)
	testing.expect_value(t, service.slots[1].request_w, 640)
	testing.expect_value(t, service.slots[0].width, 320)
	testing.expect_value(t, service.slots[1].width, 640)

	lower, lower_ok := probe(&service, small.key)
	upper, upper_ok := probe(&service, large.key)
	testing.expect(t, lower_ok && upper_ok, "both layers present")
	testing.expect(t, lower.key != upper.key, "each slot keeps its own key")
	testing.expect(t, lower.texture != upper.texture, "each slot keeps its own texture")

	// Only the second cover's target width changes.
	second.out_w = 960
	large.out_w = 960
	update(&service, []Cover{small, large})
	_ = step(&service, 0)
	testing.expect(t, step(&service, 1), "the resized layer decodes")
	testing.expect_value(t, first.opened, 1)
	testing.expect_value(t, second.opened, 2)
	testing.expect_value(t, service.slots[0].request_w, 320)
	testing.expect_value(t, service.slots[0].width, 320)
	testing.expect_value(t, service.slots[1].request_w, 960)
	testing.expect_value(t, service.slots[1].width, 960)
}

@(test)
test_a_source_change_reuses_the_pooled_textures :: proc(t: ^testing.T) {
	first := make_fake()
	second := make_fake()
	textures: Texture_Fakes
	service := make_service(&first, &second, &textures)
	defer shutdown(&service)

	update(&service, []Cover{cover(1, 0, 0.5)})
	_ = step(&service, 0)
	before, ok := probe(&service, layer_id(1, 0))
	testing.expect(t, ok, "the first source draws")

	update(&service, []Cover{cover(1, 1, 0.5)})
	testing.expect(t, step(&service, 0), "the new source decodes")
	after, ok_after := probe(&service, layer_id(1, 0))
	testing.expect(t, ok_after, "the new source draws")
	testing.expect(t, after.key == before.key + 1 || after.key + 1 == before.key, "the pooled texture pair is reused across the source change")
	testing.expect(t, first.opened == 2 && first.closed == 1, "the old reader is closed and the new one opened")
	testing.expect(t, texture_live(&textures) == 2, "the pair stays alive across the change")
}

@(test)
test_reassigning_a_slot_to_another_track_redraws :: proc(t: ^testing.T) {
	first := make_fake()
	second := make_fake()
	textures: Texture_Fakes
	service := make_service(&first, &second, &textures)
	defer shutdown(&service)

	update(&service, []Cover{cover(1, 0, 0.5)})
	_ = step(&service, 0)
	before, _ := probe(&service, layer_id(1, 0))

	update(&service, []Cover{cover(2, 0, 0.5)})
	testing.expect(t, step(&service, 0), "the new track decodes even at the same frame index")
	_, stale := probe(&service, layer_id(1, 0))
	testing.expect(t, !stale, "the previous track no longer draws")
	after, ok := probe(&service, layer_id(2, 0))
	testing.expect(t, ok && after.key != before.key, "the new track draws its own frame")
}

@(test)
test_a_pin_defers_destruction_until_unpin :: proc(t: ^testing.T) {
	first := make_fake()
	second := make_fake()
	textures: Texture_Fakes
	service := make_service(&first, &second, &textures)
	defer shutdown(&service)

	update(&service, []Cover{cover(1, 0, 0.5)})
	testing.expect(t, step(&service, 0), "the layer decodes")
	decoded, ok := layer(&service, layer_id(1, 0))
	testing.expect(t, ok, "the layer is pinned")
	testing.expect(t, decoded.pin.serial != 0, "the pin has a serial")

	release_all(&service)
	pump(&service)
	collect_retired(&service)
	testing.expect(t, texture_live(&textures) == 1, "only the unpinned texture is destroyed")

	testing.expect(t, unpin(&service, decoded.pin), "the pin releases")
	collect_retired(&service)
	testing.expect(t, texture_live(&textures) == 0, "the held texture is destroyed after unpin")
	testing.expect(t, textures.unknown == 0, "nothing is destroyed twice")
}

@(test)
test_a_pinned_texture_is_not_a_write_target :: proc(t: ^testing.T) {
	first := make_fake()
	second := make_fake()
	textures: Texture_Fakes
	service := make_service(&first, &second, &textures)
	defer shutdown(&service)

	update(&service, []Cover{cover(1, 0, 0.5)})
	testing.expect(t, step(&service, 0), "the first frame decodes")
	front, ok := layer(&service, layer_id(1, 0))
	testing.expect(t, ok, "the front texture is pinned")

	update(&service, []Cover{cover(1, 0, 0.54)})
	testing.expect(t, step(&service, 0), "the next frame writes the other texture")
	reads := first.reads

	update(&service, []Cover{cover(1, 0, 0.58)})
	testing.expect(t, !step(&service, 0), "the pinned texture is not overwritten")
	testing.expect(t, first.reads == reads, "no read targeted the pinned texture")

	_ = unpin(&service, front.pin)
	testing.expect(t, step(&service, 0), "the decode resumes after unpin")
}

@(test)
test_a_double_unpin_is_ignored :: proc(t: ^testing.T) {
	first := make_fake()
	second := make_fake()
	textures: Texture_Fakes
	service := make_service(&first, &second, &textures)
	defer shutdown(&service)

	update(&service, []Cover{cover(1, 0, 0.5)})
	testing.expect(t, step(&service, 0), "the layer decodes")
	first_pin, first_ok := layer(&service, layer_id(1, 0))
	second_pin, second_ok := layer(&service, layer_id(1, 0))
	testing.expect(t, first_ok && second_ok, "the same texture can be claimed twice")
	testing.expect(t, first_pin.pin.serial != second_pin.pin.serial, "each claim has its serial")

	testing.expect(t, unpin(&service, first_pin.pin), "the first pin releases")
	testing.expect(t, !unpin(&service, first_pin.pin), "the second release is rejected")
	release_all(&service)
	pump(&service)
	collect_retired(&service)
	testing.expect(t, texture_live(&textures) == 1, "the other claim still owns the texture")

	_ = unpin(&service, second_pin.pin)
	collect_retired(&service)
	testing.expect(t, texture_live(&textures) == 0, "the last unpin frees it")
}

@(test)
test_shutdown_with_a_live_pin_does_not_hang :: proc(t: ^testing.T) {
	first := make_fake()
	second := make_fake()
	textures: Texture_Fakes
	service := make_service(&first, &second, &textures)

	update(&service, []Cover{cover(1, 0, 0.5)})
	testing.expect(t, step(&service, 0), "the layer decodes")
	_, ok := layer(&service, layer_id(1, 0))
	testing.expect(t, ok, "the texture stays pinned")

	shutdown(&service)
	testing.expect(t, texture_live(&textures) == 1, "the pinned texture is leaked, not freed")
	testing.expect(t, textures.unknown == 0, "nothing is destroyed twice")
}

@(test)
test_pin_exhaustion_refuses_to_hand_out_a_texture :: proc(t: ^testing.T) {
	first := make_fake()
	second := make_fake()
	textures: Texture_Fakes
	service := make_service(&first, &second, &textures)
	defer shutdown(&service)

	update(&service, []Cover{cover(1, 0, 0.5)})
	testing.expect(t, step(&service, 0), "the layer decodes")
	claimed_a, ok_a := layer(&service, layer_id(1, 0))
	claimed_b, ok_b := layer(&service, layer_id(1, 0))
	testing.expect(t, ok_a && ok_b, "the table admits a full frame's pins")
	testing.expect(t, !pin_exhausted(&service), "a full table is not yet an error")

	refused, ok_c := layer(&service, layer_id(1, 0))
	testing.expect(t, !ok_c, "an exhausted table refuses the layer")
	testing.expect(t, refused.texture == nil, "no unpinned texture is handed out")
	testing.expect(t, pin_exhausted(&service), "the exhaustion is latched for the UI")

	_ = unpin(&service, claimed_a.pin)
	_ = unpin(&service, claimed_b.pin)
	recovered, ok_d := layer(&service, layer_id(1, 0))
	testing.expect(t, ok_d && recovered.texture != nil, "released pins admit the layer again")
	_ = unpin(&service, recovered.pin)
}

@(test)
test_a_pinned_write_target_is_not_pending :: proc(t: ^testing.T) {
	first := make_fake()
	second := make_fake()
	textures: Texture_Fakes
	service := make_service(&first, &second, &textures)
	defer shutdown(&service)

	update(&service, []Cover{cover(1, 0, 0.5)})
	testing.expect(t, step(&service, 0), "the first frame decodes")
	front, ok := layer(&service, layer_id(1, 0))
	testing.expect(t, ok, "the front texture is pinned")

	update(&service, []Cover{cover(1, 0, 0.54)})
	testing.expect(t, step(&service, 0), "the next frame swaps")
	update(&service, []Cover{cover(1, 0, 0.58)})

	sync.lock(&service.mutex)
	pending := any_pending_locked(&service)
	sync.unlock(&service.mutex)
	testing.expect(t, !pending, "the worker has nothing it may do while the target is pinned")

	_ = unpin(&service, front.pin)
	sync.lock(&service.mutex)
	pending = any_pending_locked(&service)
	sync.unlock(&service.mutex)
	testing.expect(t, pending, "the work is pending again after unpin")
}

@(test)
test_a_stale_pin_does_not_alias_after_shutdown_and_reuse :: proc(t: ^testing.T) {
	first := make_fake()
	second := make_fake()
	textures: Texture_Fakes
	service := make_service(&first, &second, &textures)

	update(&service, []Cover{cover(1, 0, 0.5)})
	testing.expect(t, step(&service, 0), "the first layer decodes")
	old, old_ok := layer(&service, layer_id(1, 0))
	testing.expect(t, old_ok, "the first pin is live")
	shutdown(&service)

	init(&service, {fake_source(&first), fake_source(&second)}, service.hooks)
	defer shutdown(&service)
	update(&service, []Cover{cover(1, 0, 0.5)})
	testing.expect(t, step(&service, 0), "the reused service decodes")
	fresh, fresh_ok := layer(&service, layer_id(1, 0))
	testing.expect(t, fresh_ok, "a new pin is issued")
	testing.expect(t, fresh.pin.serial > old.pin.serial, "serials stay monotonic across shutdown")
	testing.expect(t, !unpin(&service, old.pin), "the stale token names no live pin")
	testing.expect(t, unpin(&service, fresh.pin), "the new token still releases")
}

@(test)
test_retire_full_at_shutdown_leaks_instead_of_waiting :: proc(t: ^testing.T) {
	first := make_fake()
	second := make_fake()
	textures: Texture_Fakes
	service := make_service(&first, &second, &textures)

	update(&service, []Cover{cover(1, 0, 0.5)})
	_ = step(&service, 0)
	sync.atomic_store(&service.stop, true)
	service.retired_count = RETIRE_CAPACITY
	retire_frames(&service, &service.slots[0])
	testing.expect_value(t, service.retired_count, RETIRE_CAPACITY)
	testing.expect(t, service.slots[0].textures[0] == nil, "the slot is dropped anyway")

	sync.atomic_store(&service.stop, false)
	service.retired_count = 0
	shutdown(&service)
}

@(test)
test_held_overflow_leaks_instead_of_overwriting :: proc(t: ^testing.T) {
	first := make_fake()
	second := make_fake()
	textures: Texture_Fakes
	service := make_service(&first, &second, &textures)

	update(&service, []Cover{cover(1, 0, 0.5)})
	_ = step(&service, 0)
	pin, ok := layer(&service, layer_id(1, 0))
	testing.expect(t, ok, "the texture is pinned")
	service.held_count = HELD_CAPACITY

	release_all(&service)
	pump(&service)
	testing.expect_value(t, service.held_count, HELD_CAPACITY)

	_ = unpin(&service, pin.pin)
	service.held_count = 0
	shutdown(&service)
}

wait_for_pin :: proc(service: ^Service, key: Layer_Key) -> (Layer, bool) {
	deadline := time.tick_now()
	for time.duration_milliseconds(time.tick_since(deadline)) < 3000 {
		if read, ok := layer(service, key); ok {
			return read, true
		}
		thread.yield()
	}
	return {}, false
}

wait_for_reads :: proc(service: ^Service, want: int) -> bool {
	deadline := time.tick_now()
	for time.duration_milliseconds(time.tick_since(deadline)) < 3000 {
		if stats(service).reads >= want {
			return true
		}
		thread.yield()
	}
	return false
}

@(test)
test_unpin_wakes_the_worker :: proc(t: ^testing.T) {
	first := make_fake()
	second := make_fake()
	textures: Texture_Fakes
	service := make_service(&first, &second, &textures)
	testing.expect(t, start(&service), "the worker starts")
	defer shutdown(&service)

	update(&service, []Cover{cover(1, 0, 0.5)})
	front, ok := wait_for_pin(&service, layer_id(1, 0))
	testing.expect(t, ok, "the first frame presents")
	update(&service, []Cover{cover(1, 0, 0.54)})
	testing.expect(t, wait_for_reads(&service, 2), "the next frame decodes")
	update(&service, []Cover{cover(1, 0, 0.58)})

	// No update follows: only unpin's broadcast can wake the blocked worker.
	_ = unpin(&service, front.pin)
	testing.expect(t, wait_for_reads(&service, 3), "the worker resumes after unpin")
}

@(test)
test_shutdown_releases_the_reader :: proc(t: ^testing.T) {
	first := make_fake()
	second := make_fake()
	textures: Texture_Fakes
	service := make_service(&first, &second, &textures)

	update(&service, []Cover{cover(1, 0, 0.5)})
	_ = step(&service, 0)
	shutdown(&service)
	testing.expect(t, first.closed == 1, "the layer reader is closed once")
	testing.expect(t, texture_live(&textures) == 0, "the layer textures are destroyed once")
	testing.expect(t, textures.unknown == 0, "no texture is destroyed twice")
	_, ok := probe(&service, layer_id(1, 0))
	testing.expect(t, !ok, "no frame survives shutdown")
}

make_stack :: proc(program_track: int, opacities: []f32) -> scene.Frame {
	frame: scene.Frame
	frame.count = len(opacities)
	for opacity, index in opacities {
		frame.layers[index] = {
			track   = index == 1 && program_track >= 0 ? program_track : index,
			opacity = opacity,
		}
	}
	return frame
}

@(test)
test_priority_keeps_the_topmost_then_goes_nearest :: proc(t: ^testing.T) {
	frame := make_stack(-1, []f32{0.5, 0.5, 0.5, 0.5})
	order: [scene.MAX_LAYERS]int
	ranked, visible := scrub_order(frame, 0, order[:])
	testing.expect_value(t, ranked, 3)
	testing.expect_value(t, visible, 3)
	testing.expect_value(t, order[0], 3)
	testing.expect_value(t, order[1], 1)
	testing.expect_value(t, order[2], 2)
}

@(test)
test_priority_stops_at_the_topmost_opaque_layer :: proc(t: ^testing.T) {
	frame := make_stack(-1, []f32{0.5, 0.5, 1, 0.5})
	order: [scene.MAX_LAYERS]int
	ranked, visible := scrub_order(frame, 0, order[:])
	testing.expect_value(t, ranked, 2)
	testing.expect_value(t, visible, 2)
	testing.expect_value(t, order[0], 3)
	testing.expect_value(t, order[1], 2)
}

@(test)
test_priority_skips_a_program_layer_in_the_middle :: proc(t: ^testing.T) {
	frame := make_stack(7, []f32{0.5, 0.5, 0.5, 0.5})
	order: [scene.MAX_LAYERS]int
	ranked, visible := scrub_order(frame, 7, order[:])
	testing.expect_value(t, ranked, 2)
	testing.expect_value(t, visible, 2)
	testing.expect_value(t, order[0], 3)
	testing.expect_value(t, order[1], 2)
}

@(test)
test_plan_nearest_first_keeps_the_topmost_then_the_nearest :: proc(t: ^testing.T) {
	timeline := make_timeline(3)
	defer model.timeline_clear(&timeline)
	frame: scene.Frame
	frame.count = 3
	frame.layers[0] = {track = 0, source = 0, opacity = 1}
	frame.layers[1] = {track = 1, source = 1, opacity = 0.5}
	frame.layers[2] = {track = 2, source = 2, opacity = 0.5}

	covers: [FOLLOWERS]Cover
	missing := -1
	count := plan(&timeline, frame, 0, &covers, nearest_first = true, missing = &missing)
	testing.expect_value(t, count, 2)
	testing.expect_value(t, covers[0].key.track, 2)
	testing.expect_value(t, covers[0].priority, 0)
	testing.expect_value(t, covers[1].key.track, 1)
	testing.expect_value(t, covers[1].priority, 1)
	testing.expect_value(t, missing, 0)
}

@(test)
test_plan_reports_a_drawable_layer_that_got_no_slot :: proc(t: ^testing.T) {
	timeline := make_timeline(5)
	defer model.timeline_clear(&timeline)
	frame: scene.Frame
	frame.count = 5
	frame.layers[0] = {track = 0, source = 0, opacity = 1}
	for index in 1 ..< 5 {
		frame.layers[index] = {track = index, source = index, opacity = 0.5}
	}

	covers: [FOLLOWERS]Cover
	missing := -1
	count := plan(&timeline, frame, 0, &covers, nearest_first = true, missing = &missing)
	testing.expect_value(t, count, FOLLOWERS)
	testing.expect_value(t, covers[0].key.track, 4)
	testing.expect_value(t, covers[1].key.track, 1)
	testing.expect_value(t, missing, 4 - FOLLOWERS)
}

@(test)
test_plan_nearest_first_stops_at_the_opaque_layer :: proc(t: ^testing.T) {
	timeline := make_timeline(5)
	defer model.timeline_clear(&timeline)
	frame: scene.Frame
	frame.count = 5
	frame.layers[0] = {track = 0, source = 0, opacity = 1}
	frame.layers[1] = {track = 1, source = 1, opacity = 0.5}
	frame.layers[2] = {track = 2, source = 2, opacity = 0.5}
	frame.layers[3] = {track = 3, source = 3, opacity = 1}
	frame.layers[4] = {track = 4, source = 4, opacity = 0.5}

	covers: [FOLLOWERS]Cover
	missing := -1
	count := plan(&timeline, frame, 0, &covers, nearest_first = true, missing = &missing)
	testing.expect_value(t, count, 2)
	testing.expect_value(t, covers[0].key.track, 4)
	testing.expect_value(t, covers[1].key.track, 3)
	testing.expect_value(t, missing, 0)
}

@(test)
test_plan_nearest_first_without_a_program :: proc(t: ^testing.T) {
	timeline := make_timeline(4)
	defer model.timeline_clear(&timeline)
	frame: scene.Frame
	frame.count = 4
	for index in 0 ..< 4 {
		frame.layers[index] = {track = index, source = index, opacity = 0.5}
	}

	covers: [FOLLOWERS]Cover
	missing := -1
	count := plan(&timeline, frame, -1, &covers, nearest_first = true, missing = &missing)
	testing.expect_value(t, count, FOLLOWERS)
	testing.expect_value(t, covers[0].key.track, 3)
	testing.expect_value(t, covers[1].key.track, 0)
	testing.expect_value(t, missing, 4 - FOLLOWERS)
}

@(test)
test_playback_order_is_unchanged :: proc(t: ^testing.T) {
	timeline := make_timeline(4)
	defer model.timeline_clear(&timeline)
	frame: scene.Frame
	frame.count = 4
	frame.layers[0] = {track = 0, source = 0, opacity = 1}
	for index in 1 ..< 4 {
		frame.layers[index] = {track = index, source = index, opacity = 0.5}
	}

	covers: [FOLLOWERS]Cover
	count := plan(&timeline, frame, 0, &covers)
	testing.expect_value(t, count, FOLLOWERS)
	testing.expect_value(t, covers[0].key.track, 3)
	testing.expect_value(t, covers[1].key.track, 2)
}

@(test)
test_a_retarget_cancels_the_in_flight_read :: proc(t: ^testing.T) {
	first := make_fake()
	second := make_fake()
	textures: Texture_Fakes
	gate := Gate{block = true}
	first.gate = &gate
	service := make_service(&first, &second, &textures)
	testing.expect(t, start(&service), "the worker starts")
	defer shutdown(&service)

	old := cover(1, 0, 0.5)
	update(&service, []Cover{old})
	gate_wait_entered(&gate)

	next := cover(2, 0, 0.5)
	update(&service, []Cover{next})
	gate_release(&gate)

	testing.expect(t, wait_for_covers(&service, []Cover{next}), "the new target presents")
	_, stale := probe(&service, old.key)
	testing.expect(t, !stale, "the superseded layer does not present")
	result := stats(&service)
	testing.expect(t, result.cancels >= 1, "the in-flight read is counted as cancelled")
	testing.expect_value(t, result.serves[0], 1)
}

@(test)
test_serves_and_budget_are_reported_per_slot :: proc(t: ^testing.T) {
	first := make_fake()
	second := make_fake()
	textures: Texture_Fakes
	service := make_service(&first, &second, &textures)

	wanted := cover_for(layer_id(4, 2), 0, 0.5)
	wanted.priority = 0
	update(&service, []Cover{wanted})
	testing.expect(t, step(&service, 0), "the layer decodes")
	result := stats(&service)
	testing.expect_value(t, result.serves[0], 1)
	testing.expect_value(t, result.priority[0], 0)
	testing.expect_value(t, result.slot_budget_bytes[0], 320 * 180 * size_of(u32) * 2)
	testing.expect_value(t, result.cancels, 0)
	testing.expect_value(t, result.budget_composite_bytes, result.slot_budget_bytes[0])

	shutdown(&service)
	after := stats(&service)
	testing.expect_value(t, after.budget_composite_bytes, 0)
	testing.expect_value(t, after.slot_budget_bytes[0], 0)
}
