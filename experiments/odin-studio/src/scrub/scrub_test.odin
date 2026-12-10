package scrub

import "core:math"
import "core:sync"
import "core:testing"

import "../frame_budget"
import "../media"
import "../preview_policy"

Fake :: struct {
	opened:      int,
	closed:      int,
	seeks:       int,
	reads:       int,
	width:       int,
	height:      int,
	width2:      int,
	height2:     int,
	change_at:   int,
	flip_hardware_at: int,
	end:         int,
	rate:        f64,
	hardware:    bool,
	fail_open:   bool,
	fail_read:   bool,
	fail_first_read: bool,
	use_read_at: bool,
	use_texture: bool,
	texture_reads: int,
	textures_freed: int,
	label:       int,
	open_err:    media.Error,
	service:           ^Service,
	supersede_on_read: bool,
	supersede_at:      f64,
	cancel_at_read:    int,
	invalidate_at_read: int,
	gop_end_value:     int,
	gop_end_known:     bool,
	gop_end_at:        i64,
	retain_calls:      int,
	retain_frames:     int,
	retain_budget:     int,
	retain_stop_after: int,
	retain_supersede_after: int,
	gop_prev_start:    int,
	gop_prev_end:      int,
	gop_prev_known:    bool,
	gop_prev_at:       i64,
	backward_calls:    int,
	backward_frames:   int,
	backward_budget:   int,
	backward_starts:   [4]i64,
	backward_ends:     [4]i64,
	backward_stop_after: int,
	backward_supersede_after: int,
	prefetch_free_value: int,
	prefetch_free_calls: int,
	prefetch_free_nil:   bool,
}

Fake_Texture :: struct {
	fake:  ^Fake,
	label: int,
}

fake_texture_create :: proc(width, height: int) -> rawptr {
	if width <= 0 || height <= 0 {
		return nil
	}
	return rawptr(new(Fake_Texture))
}

fake_texture_destroy :: proc(texture: rawptr, _: u64) {
	tex := cast(^Fake_Texture)texture
	if tex == nil {
		return
	}
	if tex.fake != nil {
		tex.fake.textures_freed += 1
	}
	free(tex)
}

fake_open :: proc(data: rawptr, path: string, out_w: u32) -> (bool, media.Error) {
	fake := cast(^Fake)data
	fake.opened += 1
	_ = path
	_ = out_w
	if fake.fail_open {
		if !fake.open_err.present {
			fake.open_err = media.make_error("fake open failed")
		}
		return false, fake.open_err
	}
	fake.label = 0
	return true, {}
}

fake_dims :: proc(fake: ^Fake) -> (width, height: int) {
	if fake.change_at > 0 && fake.reads + fake.texture_reads >= fake.change_at {
		return fake.width2, fake.height2
	}
	return fake.width, fake.height
}

fake_hardware :: proc(fake: ^Fake) -> bool {
	if fake.flip_hardware_at > 0 && fake.reads >= fake.flip_hardware_at {
		return false
	}
	return fake.hardware
}

fake_info :: proc(data: rawptr) -> media.Info {
	fake := cast(^Fake)data
	width, height := fake_dims(fake)
	return {
		out_w = width,
		out_h = height,
		fps = fake.rate,
		hardware = fake_hardware(fake),
	}
}

fake_seek :: proc(data: rawptr, seconds: f64) -> bool {
	fake := cast(^Fake)data
	fake.seeks += 1
	fake.label = int(math.round(max(seconds, 0) * fake.rate))
	return true
}

fake_read :: proc(data: rawptr, dst: []u32) -> (pts, dur: i64, ok: bool) {
	fake := cast(^Fake)data
	fake.reads += 1
	if fake.cancel_at_read > 0 && fake.reads >= fake.cancel_at_read {
		fake.cancel_at_read = 0
		if fake.service != nil {
			request(fake.service, 0, "fake.mp4", fake.supersede_at, 30, 16)
		}
	}
	if fake.invalidate_at_read > 0 && fake.reads >= fake.invalidate_at_read {
		fake.invalidate_at_read = 0
		if fake.service != nil {
			invalidate_all(fake.service)
		}
	}
	if fake.fail_first_read {
		fake.fail_first_read = false
		return 0, 0, false
	}
	width, height := fake_dims(fake)
	if fake.fail_read || (fake.end > 0 && fake.label >= fake.end) || len(dst) < width * height {
		return 0, 0, false
	}
	label := fake.label
	if fake.supersede_on_read {
		label = fake_supersede_read(fake, label)
	}
	for index in 0 ..< width * height {
		dst[index] = 0xFF00_0000 | u32(label)
	}
	pts = i64(math.round(f64(label) / fake.rate * 1e7))
	dur = i64(1e7 / fake.rate)
	fake.label = label + 1
	return pts, dur, true
}

fake_supersede_read :: proc(fake: ^Fake, label: int) -> int {
	fake.supersede_on_read = false
	if fake.service != nil {
		request(fake.service, 0, "fake.mp4", fake.supersede_at, 30, 16)
	}
	return max(label - 1, 0)
}

fake_eof :: proc(data: rawptr) -> bool {
	fake := cast(^Fake)data
	return fake.end > 0 && fake.label >= fake.end
}

fake_read_at :: proc(data: rawptr, seconds: f64, dst: []u32) -> (pts, dur: i64, ok: bool) {
	fake := cast(^Fake)data
	fake.label = int(max(seconds, 0) * fake.rate)
	return fake_read(data, dst)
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
	fake.texture_reads += 1
	if fake.fail_read || (fake.end > 0 && fake.label >= fake.end) {
		return 0, 0, false
	}
	label := int(max(seconds, 0) * fake.rate)
	if fake.supersede_on_read {
		label = fake_supersede_read(fake, label)
	}
	tex := cast(^Fake_Texture)texture
	if tex == nil {
		return 0, 0, false
	}
	tex.fake = fake
	tex.label = label
	fake.label = label + 1
	pts = i64(math.round(f64(label) / fake.rate * 1e7))
	dur = i64(1e7 / fake.rate)
	return pts, dur, true
}

fake_close :: proc(data: rawptr) {
	(cast(^Fake)data).closed += 1
}

fake_gop_end :: proc(data: rawptr, at: i64) -> (end: i64, ok: bool) {
	fake := cast(^Fake)data
	fake.gop_end_at = at
	if !fake.gop_end_known {
		return 0, false
	}
	return i64(math.round(f64(fake.gop_end_value) / fake.rate * 1e7)), true
}

// The forward retain port fake: it counts retained frames and can issue a
// newer request or simulate a rejected push mid-run.
fake_retain_forward :: proc(
	data: rawptr,
	_: i64,
	budget: int,
	cancel: proc(userdata: rawptr) -> bool,
	cancel_userdata: rawptr,
) {
	fake := cast(^Fake)data
	fake.retain_calls += 1
	fake.retain_budget = budget
	retained := 0
	for _ in 0 ..< budget {
		if cancel != nil && cancel(cancel_userdata) {
			break
		}
		fake.retain_frames += 1
		retained += 1
		if fake.retain_stop_after > 0 && retained >= fake.retain_stop_after {
			break
		}
		if fake.retain_supersede_after > 0 && retained >= fake.retain_supersede_after {
			fake.retain_supersede_after = 0
			if fake.service != nil {
				request(fake.service, 0, "fake.mp4", fake.supersede_at, 30, 16)
			}
		}
	}
}

fake_prefetch_free :: proc(data: rawptr) -> int {
	fake := cast(^Fake)data
	fake.prefetch_free_calls += 1
	return fake.prefetch_free_value
}

fake_gop_prev :: proc(data: rawptr, at: i64) -> (start, end: i64, ok: bool) {
	fake := cast(^Fake)data
	fake.gop_prev_at = at
	if !fake.gop_prev_known {
		return 0, 0, false
	}
	start = i64(math.round(f64(fake.gop_prev_start) / fake.rate * 1e7))
	end = i64(math.round(f64(fake.gop_prev_end) / fake.rate * 1e7))
	return start, end, true
}

// The backward retain port fake: it records the span and counts retained
// frames, and can issue a newer request or simulate a rejected push mid-run.
fake_retain_backward :: proc(
	data: rawptr,
	span_start, span_end: i64,
	budget: int,
	cancel: proc(userdata: rawptr) -> bool,
	cancel_userdata: rawptr,
) {
	fake := cast(^Fake)data
	call := fake.backward_calls
	fake.backward_calls += 1
	if call < len(fake.backward_starts) {
		fake.backward_starts[call] = span_start
		fake.backward_ends[call] = span_end
	}
	fake.backward_budget = budget
	retained := 0
	for _ in 0 ..< budget {
		if cancel != nil && cancel(cancel_userdata) {
			break
		}
		fake.backward_frames += 1
		retained += 1
		if fake.backward_stop_after > 0 && retained >= fake.backward_stop_after {
			break
		}
		if fake.backward_supersede_after > 0 && retained >= fake.backward_supersede_after {
			fake.backward_supersede_after = 0
			if fake.service != nil {
				request(fake.service, 0, "fake.mp4", fake.supersede_at, 30, 16)
			}
		}
	}
}

fake_source :: proc(fake: ^Fake) -> media.Source {
	source := media.Source {
		data = rawptr(fake),
		open = fake_open,
		info = fake_info,
		seek = fake_seek,
		read = fake_read,
		eof = fake_eof,
		close = fake_close,
		gop_end = fake_gop_end,
		retain_forward = fake_retain_forward,
		gop_prev = fake_gop_prev,
		retain_backward = fake_retain_backward,
	}
	if fake.use_read_at {
		source.read_at = fake_read_at
	}
	if fake.use_texture {
		source.read_at_texture = fake_read_at_texture
	}
	if !fake.prefetch_free_nil {
		source.prefetch_free = fake_prefetch_free
	}
	return source
}

make_fake :: proc(hardware: bool) -> Fake {
	return {
		width = 32,
		height = 18,
		rate = 30,
		hardware = hardware,
	}
}

@(test)
test_request_step_delivers_a_frame :: proc(t: ^testing.T) {
	fake := make_fake(true)
	service: Service
	init(&service, fake_source(&fake))
	defer shutdown(&service)

	request(&service, 0, "fake.mp4", 0, 30, 16)
	testing.expect(t, step(&service), "the request is processed")
	frame, source, at, ok := take(&service)
	if !testing.expect(t, ok, "a frame is ready") {
		return
	}
	testing.expectf(t, source == 0, "source %d", source)
	testing.expectf(t, at == 0, "request time %.3f", at)
	testing.expectf(t, frame.width == 32 && frame.height == 18, "frame %dx%d", frame.width, frame.height)
	testing.expectf(t, len(frame.pixels) == 32 * 18, "pixels %d", len(frame.pixels))
	release(&service)

	stats := stats(&service)
	testing.expectf(t, stats.requests == 1, "requests %d", stats.requests)
	testing.expectf(t, stats.restarts == 1, "restarts %d", stats.restarts)
	testing.expectf(t, stats.reads == 1, "reads %d", stats.reads)
	testing.expect(t, stats.has_session, "the session is open")
	testing.expect(t, stats.hardware, "the hardware source is reported")
}

@(test)
test_prefetched_frames_come_from_the_cache :: proc(t: ^testing.T) {
	fake := make_fake(false)
	service: Service
	init(&service, fake_source(&fake))
	defer shutdown(&service)

	request(&service, 0, "fake.mp4", 0, 30, 16, .Forward)
	testing.expect(t, step(&service), "the first request is processed")
	_, _, _, ok := take(&service)
	testing.expect(t, ok, "the first frame is ready")
	release(&service)
	reads := stats(&service).reads
	testing.expectf(t, reads > 1, "prefetch read %d frames", reads)

	request(&service, 0, "fake.mp4", 5.0 / 30.0, 30, 16)
	testing.expect(t, step(&service), "the cached request is processed")
	frame, _, _, cached_ok := take(&service)
	testing.expect(t, cached_ok, "the cached frame is ready")
	testing.expectf(t, frame.pixels[0] == 0xFF00_0005, "cached pixel %#x", frame.pixels[0])
	release(&service)
	testing.expectf(t, stats(&service).reads == reads, "the cache served without a read")
}

@(test)
test_hardware_session_seeks_without_reopening :: proc(t: ^testing.T) {
	fake := make_fake(true)
	service: Service
	init(&service, fake_source(&fake))
	defer shutdown(&service)

	request(&service, 0, "fake.mp4", 10.0 / 30.0, 30, 16)
	testing.expect(t, step(&service), "the first request is processed")
	_, _, _, ok := take(&service)
	testing.expect(t, ok, "the first frame is ready")
	release(&service)

	request(&service, 0, "fake.mp4", 2.0 / 30.0, 30, 16)
	testing.expect(t, step(&service), "the backward request is processed")
	frame, _, _, backward_ok := take(&service)
	testing.expect(t, backward_ok, "the backward frame is ready")
	release(&service)
	testing.expectf(t, frame.pixels[0] == 0xFF00_0002, "backward pixel %#x", frame.pixels[0])
	testing.expectf(t, fake.opened == 1, "opened %d times", fake.opened)
	testing.expectf(t, stats(&service).seeks == 2, "seeks %d", stats(&service).seeks)
}

@(test)
test_software_session_reopens_outside_the_window :: proc(t: ^testing.T) {
	fake := make_fake(false)
	service: Service
	init(&service, fake_source(&fake))
	defer shutdown(&service)

	request(&service, 0, "fake.mp4", 10.0 / 30.0, 30, 16)
	testing.expect(t, step(&service), "the first request is processed")
	_, _, _, ok := take(&service)
	testing.expect(t, ok, "the first frame is ready")
	release(&service)

	request(&service, 0, "fake.mp4", 100.0 / 30.0, 30, 16)
	testing.expect(t, step(&service), "the far request is processed")
	frame, _, _, far_ok := take(&service)
	testing.expect(t, far_ok, "the far frame is ready")
	release(&service)
	testing.expectf(t, frame.pixels[0] == 0xFF00_0064, "far pixel %#x", frame.pixels[0])
	testing.expectf(t, fake.opened == 2, "opened %d times", fake.opened)
	testing.expectf(t, fake.closed == 1, "closed %d times", fake.closed)
}

@(test)
test_open_failure_reports_the_error :: proc(t: ^testing.T) {
	fake := make_fake(true)
	fake.fail_open = true
	service: Service
	init(&service, fake_source(&fake))
	defer shutdown(&service)

	request(&service, 0, "fake.mp4", 0, 30, 16)
	testing.expect(t, step(&service), "the failing request is processed")
	if _, _, _, ok := take(&service); ok {
		testing.expect(t, false, "no frame is ready")
	}
	stats := stats(&service)
	testing.expect(t, stats.last_error.present, "the open error is reported")
	testing.expect(t, !stats.has_session, "no session is left open")
}

@(test)
test_read_failure_closes_the_session :: proc(t: ^testing.T) {
	fake := make_fake(true)
	fake.fail_read = true
	service: Service
	init(&service, fake_source(&fake))
	defer shutdown(&service)

	request(&service, 0, "fake.mp4", 0, 30, 16)
	testing.expect(t, step(&service), "the failing request is processed")
	if _, _, _, ok := take(&service); ok {
		testing.expect(t, false, "no frame is ready")
	}
	testing.expect(t, !stats(&service).has_session, "the failed session is closed")
	testing.expectf(t, fake.closed == 1, "closed %d times", fake.closed)

	fake.fail_read = false
	request(&service, 0, "fake.mp4", 0, 30, 16)
	testing.expect(t, step(&service), "the same key is retried")
	_, _, _, ok := take(&service)
	testing.expect(t, ok, "the retried frame is ready")
	release(&service)
	testing.expectf(t, fake.opened == 2, "opened %d times", fake.opened)
	testing.expectf(t, stats(&service).requests == 2, "requests %d", stats(&service).requests)
}

@(test)
test_hardware_read_at_skips_intermediate_frames :: proc(t: ^testing.T) {
	fake := make_fake(true)
	fake.use_read_at = true
	service: Service
	init(&service, fake_source(&fake))
	defer shutdown(&service)

	frames := [3]int{10, 30, 5}
	for frame in frames {
		request(&service, 0, "fake.mp4", f64(frame)/30.0, 30, 16)
		testing.expectf(t, step(&service), "frame %d is processed", frame)
		frame_value, _, _, ok := take(&service)
		testing.expectf(t, ok, "frame %d is ready", frame)
		testing.expectf(t, frame_value.pixels[0] == 0xFF00_0000 | u32(frame), "frame %d pixel %#x", frame, frame_value.pixels[0])
		release(&service)
	}
	testing.expectf(t, fake.reads == 3, "reads %d", fake.reads)
	testing.expectf(t, fake.opened == 1, "opened %d times", fake.opened)
}

@(test)
test_backend_change_restarts_as_software :: proc(t: ^testing.T) {
	fake := make_fake(true)
	fake.use_read_at = true
	fake.flip_hardware_at = 1
	service: Service
	init(&service, fake_source(&fake))
	defer shutdown(&service)

	request(&service, 0, "fake.mp4", 10.0 / 30.0, 30, 16)
	testing.expect(t, step(&service), "the backend-changing request is processed")
	frame, _, _, ok := take(&service)
	testing.expect(t, ok, "the software frame is ready")
	testing.expectf(t, frame.pixels[0] == 0xFF00_000A, "frame pixel %#x", frame.pixels[0])
	release(&service)
	testing.expectf(t, fake.opened == 2, "opened %d times", fake.opened)
	testing.expect(t, !stats(&service).hardware, "the session restarted as software")
}

@(test)
test_end_of_stream_delivers_the_last_frame :: proc(t: ^testing.T) {
	fake := make_fake(true)
	fake.end = 10
	service: Service
	init(&service, fake_source(&fake))
	defer shutdown(&service)

	request(&service, 0, "fake.mp4", 10.0 / 30.0, 30, 16)
	testing.expect(t, step(&service), "the past-the-end request is processed")
	frame, _, _, ok := take(&service)
	testing.expect(t, ok, "the last frame is delivered")
	testing.expectf(t, frame.pixels[0] == 0xFF00_0009, "last pixel %#x", frame.pixels[0])
	release(&service)
}

@(test)
test_take_source_filters_by_source :: proc(t: ^testing.T) {
	fake := make_fake(true)
	service: Service
	init(&service, fake_source(&fake))
	defer shutdown(&service)

	request(&service, 1, "fake.mp4", 0, 30, 16)
	testing.expect(t, step(&service), "the request is processed")
	if _, _, ok := take_source(&service, 0); ok {
		testing.expect(t, false, "the wrong source is rejected")
	}
	_, _, ok := take_source(&service, 1)
	testing.expect(t, ok, "the matching source is delivered")
	release(&service)
}

@(test)
test_invalidate_forces_a_reopen :: proc(t: ^testing.T) {
	fake := make_fake(true)
	service: Service
	init(&service, fake_source(&fake))
	defer shutdown(&service)

	request(&service, 0, "fake.mp4", 0, 30, 16)
	testing.expect(t, step(&service), "the first request is processed")
	_, _, _, ok := take(&service)
	testing.expect(t, ok, "the first frame is ready")
	release(&service)

	invalidate_all(&service)
	testing.expect(t, !step(&service), "the invalidated session is closed before the next request")
	testing.expect(t, !stats(&service).has_session, "the invalidated session is no longer live")
	testing.expect(t, live_sessions(&service) == 0, "the invalidated session is not counted")
	request(&service, 0, "fake.mp4", 0, 30, 16)
	testing.expect(t, step(&service), "the request after the invalidate is processed")
	_, _, _, reopened := take(&service)
	testing.expect(t, reopened, "the reopened frame is ready")
	release(&service)
	testing.expectf(t, fake.opened == 2, "opened %d times", fake.opened)
}

@(test)
test_geometry_change_reopens_the_session :: proc(t: ^testing.T) {
	fake := make_fake(true)
	fake.width2 = 16
	fake.height2 = 10
	fake.change_at = 1
	service: Service
	init(&service, fake_source(&fake))
	defer shutdown(&service)

	request(&service, 0, "fake.mp4", 0, 30, 16)
	testing.expect(t, step(&service), "the geometry-changing request is processed")
	frame, _, _, ok := take(&service)
	testing.expect(t, ok, "the resized frame is ready")
	testing.expectf(t, frame.width == 16 && frame.height == 10, "frame %dx%d", frame.width, frame.height)
	testing.expectf(t, len(frame.pixels) == 16 * 10, "pixels %d", len(frame.pixels))
	release(&service)
	testing.expectf(t, fake.opened == 2, "opened %d times", fake.opened)
}

@(test)
test_geometry_change_after_a_failed_read_restarts :: proc(t: ^testing.T) {
	fake := make_fake(true)
	fake.width2 = 16
	fake.height2 = 10
	fake.change_at = 1
	fake.fail_first_read = true
	service: Service
	init(&service, fake_source(&fake))
	defer shutdown(&service)

	request(&service, 0, "fake.mp4", 0, 30, 16)
	testing.expect(t, step(&service), "the geometry-changing request is processed")
	frame, _, _, ok := take(&service)
	testing.expect(t, ok, "the resized frame is ready")
	testing.expectf(t, frame.width == 16 && frame.height == 10, "frame %dx%d", frame.width, frame.height)
	release(&service)
	testing.expectf(t, fake.opened == 2, "opened %d times", fake.opened)
}

@(test)
test_pending_request_is_deduplicated :: proc(t: ^testing.T) {
	fake := make_fake(true)
	service: Service
	init(&service, fake_source(&fake))
	defer shutdown(&service)

	request(&service, 0, "fake.mp4", 0, 30, 16)
	request(&service, 0, "fake.mp4", 0, 30, 16)
	testing.expect(t, step(&service), "the pending request is processed")
	_, _, _, ok := take(&service)
	testing.expect(t, ok, "the first frame is ready")
	release(&service)
	testing.expectf(t, stats(&service).requests == 1, "requests %d", stats(&service).requests)

	request(&service, 0, "fake.mp4", 0, 30, 16)
	testing.expect(t, step(&service), "a taken frame can be requested again")
	testing.expectf(t, stats(&service).requests == 2, "requests %d", stats(&service).requests)
}

@(test)
test_oversized_frame_evicts_to_the_byte_budget :: proc(t: ^testing.T) {
	fake: Fake
	service: Service
	budget := frame_budget.shared_init({limit = CACHE_BYTES})
	init(&service, fake_source(&fake), {}, &budget)
	defer clear_cache(&service)

	small_w :: 32
	small_h :: 18
	for index in 0 ..< 3 {
		pixels := make([]u32, small_w * small_h)
		if !testing.expect(t, pixels != nil, "the small frame allocates") {
			return
		}
		cache_add(&service, Request{source = 0, frame = index, fps = 30, at = f64(index)/30.0}, index, Frame {pixels = pixels, width = small_w, height = small_h})
	}

	big_w :: 1280
	big_h :: 720
	big_bytes := big_w * big_h * size_of(u32)
	count := CACHE_BYTES / big_bytes + 1
	for index in 0 ..< count {
		pixels := make([]u32, big_w * big_h)
		if !testing.expect(t, pixels != nil, "the big frame allocates") {
			return
		}
		for &pixel in pixels {
			pixel = 0xFF00_0000 | u32(index)
		}
		cache_add(&service, Request{source = 1, frame = index, fps = 30, at = f64(index)/30.0}, index, Frame {pixels = pixels, width = big_w, height = big_h})
	}

	total := 0
	for entry in service.cache {
		total += frame_bytes(entry.frame)
	}
	testing.expectf(t, total == service.cache_bytes, "cache bytes %d, summed %d", service.cache_bytes, total)
	testing.expectf(
		t,
		service.cache_bytes <= CACHE_BYTES,
		"cache holds %d bytes of %d",
		service.cache_bytes,
		CACHE_BYTES,
	)
	testing.expectf(t, len(service.cache) < CACHE_LIMIT, "the byte budget bounds %d entries", len(service.cache))
	testing.expect_value(t, service.budget_denied, 0)
	testing.expect(t, cache_find(&service, 0, 0, 0) == nil, "the oldest small frame was evicted")

	entry := cache_find(&service, 1, count - 1, 0)
	if !testing.expect(t, entry != nil, "the newest frame stays cached") {
		return
	}
	testing.expectf(
		t,
		entry.frame.pixels[0] == (0xFF00_0000 | u32(count - 1)),
		"cached pixel %#x",
		entry.frame.pixels[0],
	)
	testing.expectf(t, len(entry.frame.pixels) == big_w * big_h, "cached pixels %d", len(entry.frame.pixels))
}

@(test)
test_texture_frame_is_cached_without_a_cpu_read :: proc(t: ^testing.T) {
	fake := make_fake(true)
	fake.use_texture = true
	service: Service
	init(
		&service,
		fake_source(&fake),
		Hooks {
			texture_create = fake_texture_create,
			texture_destroy = fake_texture_destroy,
		},
	)
	defer shutdown(&service)

	request(&service, 0, "fake.mp4", 5.0 / 30.0, 30, 16)
	testing.expect(t, step(&service), "the texture request is processed")
	frame, _, at, ok := take(&service)
	if !testing.expect(t, ok, "the texture frame is ready") {
		return
	}
	testing.expectf(t, at == 5.0 / 30.0, "request time %.3f", at)
	testing.expect(t, frame.texture != nil, "the frame carries a texture")
	testing.expectf(t, frame.key > 0, "texture key %d", frame.key)
	testing.expect(t, len(frame.pixels) == 0, "no CPU pixels for a texture frame")
	release(&service)
	testing.expectf(t, fake.texture_reads == 1, "texture reads %d", fake.texture_reads)
	testing.expectf(t, fake.reads == 0, "CPU reads %d", fake.reads)

	clear_cache(&service)
	testing.expectf(t, fake.textures_freed == 1, "freed %d textures", fake.textures_freed)
}

@(test)
test_take_source_replace_moves_the_texture_pin :: proc(t: ^testing.T) {
	fake := make_fake(true)
	fake.use_texture = true
	service: Service
	init(
		&service,
		fake_source(&fake),
		Hooks {
			texture_create = fake_texture_create,
			texture_destroy = fake_texture_destroy,
		},
	)
	defer shutdown(&service)

	request(&service, 0, "fake.mp4", 2.0 / 30.0, 30, 16)
	testing.expect(t, step(&service), "the first texture request is processed")
	first, _, first_ok := take_source_replace(&service, 0)
	if !testing.expect(t, first_ok, "the first texture frame is ready") {
		return
	}

	request(&service, 0, "fake.mp4", 8.0 / 30.0, 30, 16)
	testing.expect(t, step(&service), "the second texture request is processed")
	if _, _, _, pinned_ok := take(&service); pinned_ok {
		testing.expect(t, false, "a plain take does not steal the pin")
	}
	second, _, second_ok := take_source_replace(&service, 0)
	if !testing.expect(t, second_ok, "the replacement moves the pin") {
		release(&service)
		return
	}
	testing.expectf(t, second.key != first.key, "keys %d and %d", first.key, second.key)
	testing.expect(t, second.texture != nil, "the replacement carries a texture")
	release(&service)
}

Supersede_Mode :: enum {
	Sequential,
	Read_At,
	Texture,
}

run_superseded_read_case :: proc(t: ^testing.T, mode: Supersede_Mode) {
	fake := make_fake(mode != .Sequential)
	fake.use_read_at = mode == .Read_At
	fake.use_texture = mode == .Texture
	fake.supersede_on_read = true
	fake.supersede_at = 30.0 / 30.0
	service: Service
	fake.service = &service
	hooks := Hooks{}
	if mode == .Texture {
		hooks = Hooks {
			texture_create  = fake_texture_create,
			texture_destroy = fake_texture_destroy,
		}
	}
	init(&service, fake_source(&fake), hooks)
	defer shutdown(&service)

	request(&service, 0, "fake.mp4", 10.0 / 30.0, 30, 16)
	testing.expectf(t, step(&service), "%v: the superseded request is processed", mode)
	frame, _, at, ok := take(&service)
	if !testing.expectf(t, ok, "%v: the decoded frame is ready", mode) {
		return
	}
	if mode == .Texture {
		tex := cast(^Fake_Texture)frame.texture
		testing.expectf(t, tex != nil && tex.label == 9, "%v: texture label", mode)
	} else {
		testing.expectf(t, frame.pixels[0] == 0xFF00_0009, "%v: pixel %#x", mode, frame.pixels[0])
	}
	testing.expectf(
		t,
		preview_policy.frame_index(at, 30) == 9,
		"%v: time %.4f describes frame 9",
		mode,
		at,
	)
	release(&service)

	testing.expectf(t, step(&service), "%v: the newest request is processed", mode)
	newest, _, newest_at, newest_ok := take(&service)
	if !testing.expectf(t, newest_ok, "%v: the newest frame is ready", mode) {
		return
	}
	if mode == .Texture {
		tex := cast(^Fake_Texture)newest.texture
		testing.expectf(t, tex != nil && tex.label == 30, "%v: newest texture label", mode)
	} else {
		testing.expectf(t, newest.pixels[0] == 0xFF00_001E, "%v: newest pixel %#x", mode, newest.pixels[0])
	}
	testing.expectf(
		t,
		preview_policy.frame_index(newest_at, 30) == 30,
		"%v: newest time %.4f describes frame 30",
		mode,
		newest_at,
	)
}

@(test)
test_superseded_read_delivers_its_decoded_frame :: proc(t: ^testing.T) {
	for mode in Supersede_Mode {
		run_superseded_read_case(t, mode)
	}
}

@(test)
test_closest_ready_serves_the_nearest_cached_frame :: proc(t: ^testing.T) {
	fake := make_fake(true)
	service: Service
	init(&service, fake_source(&fake))
	defer shutdown(&service)

	request(&service, 0, "fake.mp4", 7.0 / 30.0, 30, 16)
	for frame in ([2]int{4, 8}) {
		pixels := make([]u32, 32 * 18)
		pixels[0] = u32(frame)
		cache_add(&service, Request{source = 0, frame = frame, fps = 30, at = f64(frame)/30.0, out_w = 16}, frame, Frame {pixels = pixels, width = 32, height = 18})
	}
	entry := cache_find(&service, 0, 4, 16)
	testing.expect(t, entry != nil, "the seeded frame is cached")
	mark_ready(&service, entry)

	taken, source, at, ok := take(&service)
	if !testing.expect(t, ok, "the nearest frame is served") {
		return
	}
	testing.expectf(t, taken.pixels[0] == 8, "the frame is the seeded one: %d", taken.pixels[0])
	testing.expectf(t, source == 0, "source %d", source)
	testing.expectf(
		t,
		preview_policy.frame_index(at, 30) == 8,
		"the served time %.4f describes frame 8",
		at,
	)
	testing.expectf(t, stats(&service).misses == 0, "a one-frame overshoot is within tolerance")
	release(&service)
}

@(test)
test_miss_counts_beyond_the_tolerance :: proc(t: ^testing.T) {
	fake := make_fake(true)
	service: Service
	init(&service, fake_source(&fake))
	defer shutdown(&service)

	request(&service, 0, "fake.mp4", 7.0 / 30.0, 30, 16)
	for frame in ([2]int{1, 12}) {
		pixels := make([]u32, 32 * 18)
		pixels[0] = u32(frame)
		cache_add(&service, Request{source = 0, frame = frame, fps = 30, at = f64(frame)/30.0, out_w = 16}, frame, Frame {pixels = pixels, width = 32, height = 18})
	}
	entry := cache_find(&service, 0, 12, 16)
	testing.expect(t, entry != nil, "the far frame is cached")
	mark_ready(&service, entry)

	_, _, _, ok := take(&service)
	testing.expect(t, ok, "the far frame is served")
	testing.expectf(t, stats(&service).misses == 1, "a miss beyond the tolerance is counted")
	release(&service)
}

@(test)
test_exact_ready_frame_is_not_a_miss :: proc(t: ^testing.T) {
	fake := make_fake(true)
	service: Service
	init(&service, fake_source(&fake))
	defer shutdown(&service)

	request(&service, 0, "fake.mp4", 0, 30, 16)
	testing.expect(t, step(&service), "the request is processed")
	_, _, at, ok := take(&service)
	testing.expect(t, ok, "the exact frame is served")
	testing.expectf(t, at == 0, "request time %.3f", at)
	testing.expectf(t, stats(&service).misses == 0, "an exact serve is not a miss")
	release(&service)
}

@(test)
test_cache_keys_by_output_width :: proc(t: ^testing.T) {
	fake := make_fake(true)
	service: Service
	init(&service, fake_source(&fake))
	defer shutdown(&service)

	request(&service, 0, "fake.mp4", 1.0, 30, 720)
	testing.expect(t, step(&service), "the 720 request is processed")
	frame_index := preview_policy.frame_index(1.0, 30)
	testing.expect(t, cache_find(&service, 0, frame_index, 720) != nil, "the 720 frame is cached")
	testing.expect(t, cache_find(&service, 0, frame_index, 1440) == nil, "the cache does not alias another width")
	opened := fake.opened

	request(&service, 0, "fake.mp4", 1.0, 30, 1440)
	testing.expect(t, step(&service), "the 1440 request is processed")
	testing.expectf(t, stats(&service).requests == 2, "requests %d", stats(&service).requests)
	testing.expectf(t, fake.opened == opened + 1, "opened %d after %d", fake.opened, opened)
	testing.expectf(t, service.session.request_w == 1440, "session width %d", service.session.request_w)
	testing.expect(t, cache_find(&service, 0, frame_index, 1440) != nil, "the 1440 frame is cached")
	testing.expect(t, cache_find(&service, 0, frame_index, 720) != nil, "the 720 frame survives")

	_, _, _, ok := take(&service)
	testing.expect(t, ok, "the wider frame is ready")
	release(&service)
}

run_sequential_prefetch_case :: proc(
	t: ^testing.T,
	direction: preview_policy.Scrub_Direction,
	expected_reads: int,
) {
	fake := make_fake(false)
	service: Service
	init(&service, fake_source(&fake))
	defer shutdown(&service)

	request(&service, 0, "fake.mp4", 0, 30, 16, direction)
	testing.expect(t, step(&service), "the request is processed")
	testing.expectf(
		t,
		stats(&service).reads == expected_reads,
		"%v: reads %d, want %d",
		direction,
		stats(&service).reads,
		expected_reads,
	)
}

@(test)
test_forward_prefetch_stops_at_the_limit :: proc(t: ^testing.T) {
	run_sequential_prefetch_case(t, .Forward, PREFETCH_FRAMES + 1)
}

@(test)
test_backward_and_none_do_not_prefetch :: proc(t: ^testing.T) {
	run_sequential_prefetch_case(t, .Backward, 1)
	run_sequential_prefetch_case(t, .None, 1)
}

run_texture_prefetch_case :: proc(
	t: ^testing.T,
	direction: preview_policy.Scrub_Direction,
	expected_reads: int,
) {
	fake := make_fake(true)
	fake.use_texture = true
	service: Service
	init(
		&service,
		fake_source(&fake),
		Hooks{texture_create = fake_texture_create, texture_destroy = fake_texture_destroy},
	)
	defer shutdown(&service)

	request(&service, 0, "fake.mp4", 0, 30, 16, direction)
	testing.expect(t, step(&service), "the texture request is processed")
	testing.expectf(
		t,
		fake.texture_reads == expected_reads,
		"%v: texture reads %d, want %d",
		direction,
		fake.texture_reads,
		expected_reads,
	)
}

@(test)
test_texture_prefetch_only_runs_forward :: proc(t: ^testing.T) {
	run_texture_prefetch_case(t, .Forward, PREFETCH_FRAMES + 1)
	run_texture_prefetch_case(t, .Backward, 1)
	run_texture_prefetch_case(t, .None, 1)
}

@(test)
test_newer_request_cancels_prefetch :: proc(t: ^testing.T) {
	fake := make_fake(false)
	fake.cancel_at_read = 3
	fake.supersede_at = 30.0 / 30.0
	service: Service
	fake.service = &service
	init(&service, fake_source(&fake))
	defer shutdown(&service)

	request(&service, 0, "fake.mp4", 0, 30, 16, .Forward)
	testing.expect(t, step(&service), "the request is processed")
	testing.expectf(t, stats(&service).reads == 3, "prefetch stopped at %d reads", stats(&service).reads)
	testing.expect(t, stats(&service).reads < PREFETCH_FRAMES + 1, "prefetch did not run to the limit")
	testing.expect(t, service.has_request, "the newer request is pending")
}

@(test)
test_release_queue_drains_exactly_once :: proc(t: ^testing.T) {
	fake := make_fake(true)
	service: Service
	init(
		&service,
		fake_source(&fake),
		Hooks{texture_create = fake_texture_create, texture_destroy = fake_texture_destroy},
	)
	defer shutdown(&service)

	sync.lock(&service.mutex)
	for index in 0 ..< 3 {
		texture := fake_texture_create(32, 18)
		tex := cast(^Fake_Texture)texture
		tex.fake = &fake
		release_frame_locked(
			&service,
			Frame{texture = texture, key = u64(index + 1), width = 32, height = 18},
		)
	}
	testing.expectf(t, len(service.release_queue) == 3, "queued %d", len(service.release_queue))
	sync.unlock(&service.mutex)

	drain_release(&service)
	testing.expectf(t, fake.textures_freed == 3, "freed %d", fake.textures_freed)
	testing.expectf(t, len(service.release_queue) == 0, "the queue holds %d", len(service.release_queue))
	testing.expectf(t, service.queued_bytes == 0, "queued bytes %d", service.queued_bytes)
	drain_release(&service)
	testing.expectf(t, fake.textures_freed == 3, "a second drain frees nothing: %d", fake.textures_freed)
}

@(test)
test_invalidate_during_delivery_discards_the_read :: proc(t: ^testing.T) {
	fake := make_fake(false)
	fake.invalidate_at_read = 2
	service: Service
	fake.service = &service
	init(&service, fake_source(&fake))
	defer shutdown(&service)

	request(&service, 0, "fake.mp4", 0, 30, 16, .Forward)
	testing.expect(t, step(&service), "the request is processed")
	testing.expectf(t, len(service.cache) == 0, "the in-flight frame is discarded: %d entries", len(service.cache))
	testing.expect(t, !step(&service), "the pending close is processed")
	testing.expect(t, !stats(&service).has_session, "the invalidated session is closed")
	testing.expectf(t, fake.closed == 1, "closed %d times", fake.closed)
}

@(test)
test_delivered_texture_keeps_its_session_at_eof :: proc(t: ^testing.T) {
	fake := make_fake(true)
	fake.use_texture = true
	fake.end = 1
	service: Service
	init(
		&service,
		fake_source(&fake),
		Hooks{texture_create = fake_texture_create, texture_destroy = fake_texture_destroy},
	)
	defer shutdown(&service)

	request(&service, 0, "fake.mp4", 0, 30, 16, .Forward)
	testing.expect(t, step(&service), "the request is processed")
	testing.expectf(t, fake.closed == 0, "a delivered session is not closed: %d", fake.closed)
	testing.expect(t, stats(&service).has_session, "the session stays open")
	_, _, _, ok := take(&service)
	testing.expect(t, ok, "the delivered frame is ready")
	release(&service)
}

@(test)
test_delivered_texture_keeps_its_session_on_a_size_change :: proc(t: ^testing.T) {
	fake := make_fake(true)
	fake.use_texture = true
	fake.width2 = 16
	fake.height2 = 10
	fake.change_at = 2
	service: Service
	init(
		&service,
		fake_source(&fake),
		Hooks{texture_create = fake_texture_create, texture_destroy = fake_texture_destroy},
	)
	defer shutdown(&service)

	request(&service, 0, "fake.mp4", 0, 30, 16, .Forward)
	testing.expect(t, step(&service), "the request is processed")
	testing.expectf(t, fake.closed == 0, "a delivered session is not closed: %d", fake.closed)
	testing.expect(t, stats(&service).has_session, "the session stays open")
	_, _, _, ok := take(&service)
	testing.expect(t, ok, "the delivered frame is ready")
	release(&service)
}

// A GPU session with a known GOP end, so the idle forward retain has a span.
make_idle_fake :: proc(gop_end: int) -> Fake {
	fake := make_fake(true)
	fake.use_texture = true
	fake.gop_end_known = true
	fake.gop_end_value = gop_end
	return fake
}

idle_init :: proc(service: ^Service, fake: ^Fake) {
	fake.service = service
	init(
		service,
		fake_source(fake),
		Hooks{texture_create = fake_texture_create, texture_destroy = fake_texture_destroy},
	)
	// The product default is lookback off; these tests exercise the span and
	// limit policy, so give the service a nonzero budget.
	service.lookback_frames = PREFETCH_FRAMES
}

@(test)
test_idle_forward_retains_within_the_gop :: proc(t: ^testing.T) {
	fake := make_idle_fake(10)
	service: Service
	idle_init(&service, &fake)
	defer shutdown(&service)

	at := 4.0 / 30.0
	request(&service, 0, "fake.mp4", at, 30, 16, .Forward)
	testing.expect(t, step(&service), "the request is processed")
	testing.expect_value(t, fake.gop_end_at, i64(at * 1e7 + 0.5))
	testing.expect_value(t, fake.retain_budget, 6)
	testing.expect_value(t, fake.retain_frames, 6)
	release(&service)
}

@(test)
test_idle_forward_runs_none_on_a_backward_drag :: proc(t: ^testing.T) {
	fake := make_idle_fake(6)
	service: Service
	idle_init(&service, &fake)
	defer shutdown(&service)

	request(&service, 0, "fake.mp4", 6.0 / 30.0, 30, 16, .Backward)
	testing.expect(t, step(&service), "the request is processed")
	testing.expect_value(t, fake.retain_calls, 0)
	release(&service)
}

@(test)
test_idle_forward_retains_on_an_unknown_gop_end :: proc(t: ^testing.T) {
	fake := make_idle_fake(6)
	fake.gop_end_known = false
	service: Service
	idle_init(&service, &fake)
	defer shutdown(&service)

	request(&service, 0, "fake.mp4", 0, 30, 16, .Forward)
	testing.expect(t, step(&service), "the request is processed")
	testing.expect_value(t, fake.retain_calls, 1)
	testing.expect_value(t, fake.retain_budget, PREFETCH_FRAMES)
	release(&service)
}

@(test)
test_idle_forward_stops_at_the_gop_end :: proc(t: ^testing.T) {
	fake := make_idle_fake(3)
	service: Service
	idle_init(&service, &fake)
	defer shutdown(&service)

	request(&service, 0, "fake.mp4", 0, 30, 16, .Forward)
	testing.expect(t, step(&service), "the request is processed")
	testing.expect_value(t, fake.retain_budget, 3)
	testing.expect_value(t, fake.retain_frames, 3)
	release(&service)
}

@(test)
test_idle_forward_stops_after_one_frame_when_superseded :: proc(t: ^testing.T) {
	fake := make_idle_fake(10)
	fake.retain_supersede_after = 1
	fake.supersede_at = 50.0 / 30.0
	service: Service
	idle_init(&service, &fake)
	defer shutdown(&service)

	request(&service, 0, "fake.mp4", 0, 30, 16, .Forward)
	testing.expect(t, step(&service), "the request is processed")
	testing.expect_value(t, fake.retain_frames, 1)
	testing.expect(t, service.has_request, "the newer request is pending")
	release(&service)
}

@(test)
test_idle_forward_stops_on_a_rejected_retain :: proc(t: ^testing.T) {
	fake := make_idle_fake(10)
	fake.retain_stop_after = 2
	service: Service
	idle_init(&service, &fake)
	defer shutdown(&service)

	request(&service, 0, "fake.mp4", 0, 30, 16, .Forward)
	testing.expect(t, step(&service), "the request is processed")
	testing.expect_value(t, fake.retain_calls, 1)
	testing.expect_value(t, fake.retain_frames, 2)
	release(&service)
}

@(test)
test_idle_forward_runs_none_without_a_direction :: proc(t: ^testing.T) {
	fake := make_idle_fake(6)
	service: Service
	idle_init(&service, &fake)
	defer shutdown(&service)

	request(&service, 0, "fake.mp4", 0, 30, 16, .None)
	testing.expect(t, step(&service), "the request is processed")
	testing.expect_value(t, fake.retain_calls, 0)
	release(&service)
}

// A GPU session with a known previous GOP span, so the idle backward retain has
// a span to look back into.
make_idle_backward_fake :: proc(prev_start, prev_end: int) -> Fake {
	fake := make_idle_fake(prev_end)
	fake.gop_prev_known = true
	fake.gop_prev_start = prev_start
	fake.gop_prev_end = prev_end
	// Plenty of prefetch room, so the capacity gate does not bind unless a test
	// sets it lower.
	fake.prefetch_free_value = 64
	return fake
}

// Pretends one quiet opportunity already passed: the default threshold blocks
// the first one, so a test that wants a lookback on its only call primes the
// quiet streak instead of mutating the global threshold.
prime_idle :: proc(service: ^Service) {
	service.quiet_streak = 1
}

@(test)
test_idle_backward_retains_within_the_previous_gop :: proc(t: ^testing.T) {
	fake := make_idle_backward_fake(0, 10)
	service: Service
	idle_init(&service, &fake)
	defer shutdown(&service)
	prime_idle(&service)

	at := 14.0 / 30.0
	request(&service, 0, "fake.mp4", at, 30, 16, .Backward)
	testing.expect(t, step(&service), "the request is processed")
	testing.expect_value(t, fake.gop_prev_at, i64(at * 1e7 + 0.5))
	testing.expect_value(t, fake.retain_calls, 0)
	testing.expect_value(t, fake.backward_budget, PREFETCH_FRAMES)
	testing.expect_value(t, fake.backward_frames, PREFETCH_FRAMES)
	testing.expect_value(t, fake.backward_starts[0], i64(0))
	testing.expect_value(t, fake.backward_ends[0], i64(math.round(f64(10) / fake.rate * 1e7)))
	release(&service)
}

@(test)
test_idle_backward_runs_none_on_a_forward_drag :: proc(t: ^testing.T) {
	fake := make_idle_backward_fake(0, 10)
	service: Service
	idle_init(&service, &fake)
	defer shutdown(&service)

	request(&service, 0, "fake.mp4", 14.0 / 30.0, 30, 16, .Forward)
	testing.expect(t, step(&service), "the request is processed")
	testing.expect_value(t, fake.backward_calls, 0)
	testing.expect_value(t, fake.gop_prev_at, i64(0))
	release(&service)
}

@(test)
test_idle_backward_stops_at_the_previous_gop_start :: proc(t: ^testing.T) {
	fake := make_idle_backward_fake(4, 10)
	service: Service
	idle_init(&service, &fake)
	defer shutdown(&service)
	prime_idle(&service)

	request(&service, 0, "fake.mp4", 14.0 / 30.0, 30, 16, .Backward)
	testing.expect(t, step(&service), "the request is processed")
	testing.expect_value(t, fake.backward_budget, 6)
	testing.expect_value(t, fake.backward_frames, 6)
	release(&service)
}

@(test)
test_idle_backward_stops_after_one_frame_when_superseded :: proc(t: ^testing.T) {
	fake := make_idle_backward_fake(0, 10)
	fake.backward_supersede_after = 1
	fake.supersede_at = 50.0 / 30.0
	service: Service
	idle_init(&service, &fake)
	defer shutdown(&service)
	prime_idle(&service)

	request(&service, 0, "fake.mp4", 14.0 / 30.0, 30, 16, .Backward)
	testing.expect(t, step(&service), "the request is processed")
	testing.expect_value(t, fake.backward_frames, 1)
	testing.expect(t, service.has_request, "the newer request is pending")
	release(&service)
}

@(test)
test_idle_backward_runs_none_without_a_direction :: proc(t: ^testing.T) {
	fake := make_idle_backward_fake(0, 10)
	service: Service
	idle_init(&service, &fake)
	defer shutdown(&service)

	request(&service, 0, "fake.mp4", 14.0 / 30.0, 30, 16, .None)
	testing.expect(t, step(&service), "the request is processed")
	testing.expect_value(t, fake.backward_calls, 0)
	release(&service)
}

@(test)
test_idle_backward_second_call_continues_the_same_span :: proc(t: ^testing.T) {
	fake := make_idle_backward_fake(0, 10)
	service: Service
	idle_init(&service, &fake)
	defer shutdown(&service)
	prime_idle(&service)

	req := Request {
		path      = "fake.mp4",
		source    = 0,
		at        = 14.0 / 30.0,
		fps       = 30,
		out_w     = 16,
		frame     = 14,
		direction = .Backward,
	}
	idle_retain_backward(&service, req, 30)
	idle_retain_backward(&service, req, 30)
	testing.expect_value(t, fake.backward_calls, 2)
	testing.expect_value(t, fake.backward_starts[1], fake.backward_starts[0])
	testing.expect_value(t, fake.backward_ends[1], fake.backward_ends[0])
}

backward_idle_request :: proc() -> Request {
	return {
		path      = "fake.mp4",
		source    = 0,
		at        = 14.0 / 30.0,
		fps       = 30,
		out_w     = 16,
		frame     = 14,
		direction = .Backward,
	}
}

@(test)
test_idle_backward_waits_one_quiet_opportunity :: proc(t: ^testing.T) {
	fake := make_idle_backward_fake(0, 10)
	service: Service
	idle_init(&service, &fake)
	defer shutdown(&service)

	request(&service, 0, "fake.mp4", 14.0 / 30.0, 30, 16, .Backward)
	testing.expect(t, step(&service), "the request is processed")
	testing.expect_value(t, fake.backward_calls, 0)
	release(&service)
}

@(test)
test_idle_backward_is_denied_without_prefetch_capacity :: proc(t: ^testing.T) {
	fake := make_idle_backward_fake(0, 10)
	fake.prefetch_free_value = 0
	service: Service
	idle_init(&service, &fake)
	defer shutdown(&service)
	prime_idle(&service)

	request(&service, 0, "fake.mp4", 14.0 / 30.0, 30, 16, .Backward)
	testing.expect(t, step(&service), "the request is processed")
	testing.expect_value(t, fake.prefetch_free_calls, 1)
	testing.expect_value(t, fake.backward_calls, 0)
	release(&service)
}

@(test)
test_idle_backward_is_denied_without_a_capacity_port :: proc(t: ^testing.T) {
	fake := make_idle_backward_fake(0, 10)
	fake.prefetch_free_nil = true
	service: Service
	idle_init(&service, &fake)
	defer shutdown(&service)
	prime_idle(&service)

	request(&service, 0, "fake.mp4", 14.0 / 30.0, 30, 16, .Backward)
	testing.expect(t, step(&service), "the request is processed")
	testing.expect_value(t, fake.backward_calls, 0)
	release(&service)
}

@(test)
test_idle_backward_caps_the_budget_by_free_capacity :: proc(t: ^testing.T) {
	fake := make_idle_backward_fake(0, 10)
	fake.prefetch_free_value = 3
	service: Service
	idle_init(&service, &fake)
	defer shutdown(&service)
	prime_idle(&service)

	request(&service, 0, "fake.mp4", 14.0 / 30.0, 30, 16, .Backward)
	testing.expect(t, step(&service), "the request is processed")
	testing.expect_value(t, fake.backward_budget, 3)
	testing.expect_value(t, fake.backward_frames, 3)
	release(&service)
}

@(test)
test_quiet_streak_resets_on_a_newer_request :: proc(t: ^testing.T) {
	fake := make_idle_backward_fake(0, 10)
	service: Service
	idle_init(&service, &fake)
	defer shutdown(&service)
	service.quiet_streak = 5
	service.has_request = true

	idle_retain_backward(&service, backward_idle_request(), 30)
	testing.expect_value(t, service.quiet_streak, 0)
	testing.expect_value(t, fake.backward_calls, 0)
}

@(test)
test_idle_backward_opens_after_a_quiet_opportunity :: proc(t: ^testing.T) {
	fake := make_idle_backward_fake(0, 10)
	service: Service
	idle_init(&service, &fake)
	defer shutdown(&service)
	req := backward_idle_request()

	idle_retain_backward(&service, req, 30)
	testing.expect_value(t, fake.backward_calls, 0)
	testing.expect_value(t, service.quiet_streak, 1)
	idle_retain_backward(&service, req, 30)
	testing.expect_value(t, fake.backward_calls, 1)
	testing.expect_value(t, service.quiet_streak, 2)
}

@(test)
test_idle_backward_is_off_by_default :: proc(t: ^testing.T) {
	fake := make_idle_backward_fake(0, 10)
	service: Service
	idle_init(&service, &fake)
	defer shutdown(&service)
	service.lookback_frames = 0
	prime_idle(&service)

	idle_retain_backward(&service, backward_idle_request(), 30)
	testing.expect_value(t, fake.backward_calls, 0)
}
