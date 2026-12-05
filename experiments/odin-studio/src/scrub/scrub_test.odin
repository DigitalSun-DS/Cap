package scrub

import "core:math"
import "core:testing"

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
	if fake.change_at > 0 && fake.reads >= fake.change_at {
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

fake_source :: proc(fake: ^Fake) -> media.Source {
	source := media.Source {
		data = rawptr(fake),
		open = fake_open,
		info = fake_info,
		seek = fake_seek,
		read = fake_read,
		eof = fake_eof,
		close = fake_close,
	}
	if fake.use_read_at {
		source.read_at = fake_read_at
	}
	if fake.use_texture {
		source.read_at_texture = fake_read_at_texture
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

	request(&service, 0, "fake.mp4", 0, 30, 16)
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
	service: Service
	defer clear_cache(&service)

	small_w :: 32
	small_h :: 18
	for index in 0 ..< 3 {
		pixels := make([]u32, small_w * small_h)
		if !testing.expect(t, pixels != nil, "the small frame allocates") {
			return
		}
		cache_add(&service, 0, index, 0, Frame {pixels = pixels, width = small_w, height = small_h})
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
		cache_add(&service, 1, index, 0, Frame {pixels = pixels, width = big_w, height = big_h})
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
