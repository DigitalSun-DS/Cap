package media

import "core:testing"

Fake :: struct {
	opened:          int,
	seeks:           int,
	reads:           int,
	closed:          int,
	open_ok:         bool,
	fail_read:       bool,
	eof:             bool,
	open_err:        Error,
	info:            Info,
	last_seek:       f64,
	open_at:         int,
	open_at_seconds: f64,
	has_open_at:     bool,
}

fake_open_at :: proc(data: rawptr, path: string, out_w: u32, seconds: f64) -> (bool, Error) {
	fake := cast(^Fake)data
	fake.open_at += 1
	fake.open_at_seconds = seconds
	return fake_open(data, path, out_w)
}

fake_open :: proc(data: rawptr, path: string, out_w: u32) -> (bool, Error) {
	fake := cast(^Fake)data
	fake.opened += 1
	_ = path
	_ = out_w
	if fake.open_ok {
		return true, {}
	}
	if !fake.open_err.present {
		fake.open_err = make_error("fake open failed")
	}
	return false, fake.open_err
}

fake_info :: proc(data: rawptr) -> Info {
	return (cast(^Fake)data).info
}

fake_seek :: proc(data: rawptr, seconds: f64) -> bool {
	fake := cast(^Fake)data
	fake.seeks += 1
	fake.last_seek = seconds
	return true
}

fake_read :: proc(data: rawptr, dst: []u32) -> (pts, dur: i64, ok: bool) {
	fake := cast(^Fake)data
	fake.reads += 1
	if fake.fail_read || len(dst) == 0 {
		return 0, 0, false
	}
	dst[0] = u32(fake.reads)
	return i64(fake.reads), 1, true
}

fake_close :: proc(data: rawptr) {
	(cast(^Fake)data).closed += 1
}

fake_eof :: proc(data: rawptr) -> bool {
	return (cast(^Fake)data).eof
}

fake_source :: proc(fake: ^Fake) -> Source {
	source := Source {
		data = rawptr(fake),
		open = fake_open,
		info = fake_info,
		seek = fake_seek,
		read = fake_read,
		eof = fake_eof,
		close = fake_close,
	}
	if fake.has_open_at {
		source.open_at = fake_open_at
	}
	return source
}

make_fake :: proc(open_ok: bool, width := 320, height := 180) -> Fake {
	return {
		open_ok = open_ok,
		info = {out_w = width, out_h = height, fps = 30},
	}
}

@(test)
test_primary_opens_and_delegates :: proc(t: ^testing.T) {
	primary := make_fake(true)
	secondary := make_fake(true)
	fallback := new_fallback([]Source{fake_source(&primary), fake_source(&secondary)})
	handle := source(&fallback)
	defer close_source(&handle)

	opened, err := handle.open(handle.data, "a.mp4", 640)
	testing.expect(t, opened, "the primary opens")
	testing.expect(t, !err.present, "a successful open has no error")
	testing.expect(t, primary.opened == 1, "the primary was tried")
	testing.expect(t, secondary.opened == 0, "the secondary is untouched")
	testing.expect(t, primary.closed == 0, "a successful open is not closed")

	info := handle.info(handle.data)
	testing.expect(t, info.out_w == 320 && info.out_h == 180, "info comes from the active source")
	testing.expect(t, handle.seek(handle.data, 4.5), "seek delegates")
	testing.expect(t, primary.last_seek == 4.5, "the active source received the seek")
	dst: [4]u32
	pts, _, ok := handle.read(handle.data, dst[:])
	testing.expect(t, ok && pts == 1, "read delegates")
	testing.expect(t, primary.reads == 1, "the active source read once")
}

@(test)
test_primary_failure_falls_through_and_closes :: proc(t: ^testing.T) {
	primary := make_fake(false)
	secondary := make_fake(true, 405, 720)
	fallback := new_fallback([]Source{fake_source(&primary), fake_source(&secondary)})
	handle := source(&fallback)

	opened, err := handle.open(handle.data, "rotated.mp4", 640)
	testing.expect(t, opened, "the secondary opens")
	testing.expect(t, !err.present, "the composite open succeeds")
	testing.expect(t, primary.opened == 1 && secondary.opened == 1, "both were tried in order")
	testing.expect(t, primary.closed == 1, "a failed primary is released before fallthrough")

	info := handle.info(handle.data)
	testing.expect(t, info.out_w == 405 && info.out_h == 720, "info comes from the fallback")
	close_source(&handle)
	testing.expect(t, secondary.closed == 1, "close reaches the active fallback")
	testing.expect(t, primary.closed == 1, "close does not re-close the failed primary")
}

@(test)
test_both_fail_returns_the_last_error :: proc(t: ^testing.T) {
	primary := make_fake(false)
	secondary := make_fake(false)
	fallback := new_fallback([]Source{fake_source(&primary), fake_source(&secondary)})
	handle := source(&fallback)

	opened, err := handle.open(handle.data, "bad.mp4", 640)
	testing.expect(t, !opened, "the open fails")
	testing.expect(t, err.present, "the failure carries a message")
	testing.expect(t, error_text(&err) != "", "the message is printable")
	testing.expect(t, primary.closed == 1 && secondary.closed == 1, "both attempts are released")
	dst: [4]u32
	_, _, read_ok := handle.read(handle.data, dst[:])
	testing.expect(t, !read_ok, "a failed composite reads nothing")
	close_source(&handle)
}

@(test)
test_open_at_prefers_the_positioned_open :: proc(t: ^testing.T) {
	primary := make_fake(true)
	primary.has_open_at = true
	secondary := make_fake(true)
	fallback := new_fallback([]Source{fake_source(&primary), fake_source(&secondary)})
	handle := source(&fallback)
	defer close_source(&handle)

	opened, _ := handle.open_at(handle.data, "a.mp4", 640, 1.25)
	testing.expect(t, opened, "the positioned open succeeds")
	testing.expect(t, primary.open_at == 1 && primary.opened == 1, "the primary's positioned open is used")
	testing.expect(t, primary.open_at_seconds == 1.25, "the positioned open receives the start time")
	testing.expect(t, primary.seeks == 0, "the positioned open does not seek again")
	testing.expect(t, secondary.opened == 0, "the secondary is untouched")
}

@(test)
test_open_at_falls_back_to_open_and_seek :: proc(t: ^testing.T) {
	primary := make_fake(true)
	fallback := new_fallback([]Source{fake_source(&primary)})
	handle := source(&fallback)
	defer close_source(&handle)

	opened, _ := handle.open_at(handle.data, "a.mp4", 640, 2.5)
	testing.expect(t, opened, "the fallback open succeeds")
	testing.expect(t, primary.opened == 1, "the plain open is used")
	testing.expect(t, primary.seeks == 1 && primary.last_seek == 2.5, "the start time is applied with a seek")
}

@(test)
test_failed_primary_is_sticky_for_the_path_only :: proc(t: ^testing.T) {
	primary := make_fake(false)
	secondary := make_fake(true)
	fallback := new_fallback([]Source{fake_source(&primary), fake_source(&secondary)})
	handle := source(&fallback)

	_, _ = handle.open(handle.data, "rotated.mp4", 640)
	testing.expect(t, primary.opened == 1, "the primary was tried once")
	close_source(&handle)

	_, _ = handle.open(handle.data, "rotated.mp4", 640)
	testing.expect(t, primary.opened == 1, "the disabled path is not retried")
	testing.expect(t, secondary.opened == 2, "the fallback opens each time")
	close_source(&handle)

	_, _ = handle.open(handle.data, "other.mp4", 640)
	testing.expect(t, primary.opened == 2, "a different path retries the primary")
	close_source(&handle)

	_, _ = handle.open(handle.data, "rotated.mp4", 640)
	testing.expect(t, primary.opened == 2, "the first disabled path is remembered")
	close_source(&handle)
}

@(test)
test_failed_read_falls_through_to_the_next_source :: proc(t: ^testing.T) {
	primary := make_fake(true)
	primary.fail_read = true
	secondary := make_fake(true)
	fallback := new_fallback([]Source{fake_source(&primary), fake_source(&secondary)})
	handle := source(&fallback)
	defer close_source(&handle)

	opened, _ := handle.open(handle.data, "444.mp4", 640)
	testing.expect(t, opened && primary.opened == 1, "the primary opens")
	testing.expect(t, handle.seek(handle.data, 2.5), "the seek reaches the primary")
	dst: [4]u32
	_, _, read_ok := handle.read(handle.data, dst[:])
	testing.expect(t, read_ok, "a failed read falls through")
	testing.expect(t, primary.closed == 1, "the failed primary is closed before the switch")
	testing.expect(t, secondary.opened == 1, "the secondary opens on the read failure")
	testing.expect(t, secondary.last_seek == 2.5, "the switch keeps the seek position")
	testing.expect(t, secondary.reads == 1, "the secondary supplies the frame")

	close_source(&handle)
	_, _ = handle.open(handle.data, "444.mp4", 640)
	testing.expect(t, primary.opened == 1, "a path that failed on read stays disabled")
}

@(test)
test_both_reads_fail :: proc(t: ^testing.T) {
	primary := make_fake(true)
	primary.fail_read = true
	secondary := make_fake(true)
	secondary.fail_read = true
	fallback := new_fallback([]Source{fake_source(&primary), fake_source(&secondary)})
	handle := source(&fallback)
	defer close_source(&handle)

	_, _ = handle.open(handle.data, "bad.mp4", 640)
	dst: [4]u32
	_, _, read_ok := handle.read(handle.data, dst[:])
	testing.expect(t, !read_ok, "no source can read")
	testing.expect(t, primary.closed == 1, "the failed primary is released")
	testing.expect(t, secondary.closed == 0, "the active source stays open for a later seek")
}

@(test)
test_end_of_stream_does_not_fall_through :: proc(t: ^testing.T) {
	primary := make_fake(true)
	primary.fail_read = true
	primary.eof = true
	secondary := make_fake(true)
	fallback := new_fallback([]Source{fake_source(&primary), fake_source(&secondary)})
	handle := source(&fallback)
	defer close_source(&handle)

	opened, _ := handle.open(handle.data, "short.mp4", 640)
	testing.expect(t, opened, "the primary opens")
	dst: [4]u32
	_, _, read_ok := handle.read(handle.data, dst[:])
	testing.expect(t, !read_ok, "end of stream reports no frame")
	testing.expect(t, handle.eof(handle.data), "the composite reports end of stream")
	testing.expect(t, secondary.opened == 0, "end of stream does not open the fallback")
	testing.expect(t, primary.closed == 0, "the ended source stays open for a replay")
	testing.expect(t, !disabled_for(&fallback, path_hash("short.mp4")), "end of stream does not disable the primary")
}

@(test)
test_error_text_formats_and_copies :: proc(t: ^testing.T) {
	err := make_error("fake open failed")
	testing.expect(t, err.present, "an error is marked present")
	testing.expect(t, error_text(&err) == "fake open failed", "the message survives the value return")
	formatted := make_error("code %d", 42)
	testing.expect(t, error_text(&formatted) == "code 42", "arguments are formatted")
}

@(test)
test_missing_callbacks_are_safe :: proc(t: ^testing.T) {
	empty: [1]Source
	fallback := new_fallback(empty[:])
	handle := source(&fallback)
	opened, err := handle.open(handle.data, "a.mp4", 640)
	testing.expect(t, !opened && err.present, "an empty source fails with a message")
	testing.expect(t, handle.info(handle.data) == Info{}, "an empty source has no info")
	testing.expect(t, !handle.seek(handle.data, 1), "an empty source cannot seek")
	dst: [1]u32
	_, _, read_ok := handle.read(handle.data, dst[:])
	testing.expect(t, !read_ok, "an empty source cannot read")
	close_source(&handle)
}
