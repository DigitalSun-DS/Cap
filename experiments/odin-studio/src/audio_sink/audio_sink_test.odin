package audio_sink

import "core:testing"

Fake :: struct {
	opens:    int,
	starts:   int,
	stops:    int,
	closes:   int,
	open_ok:  bool,
	start_ok: bool,
	latency:  u64,
	position: u64,
}

fake_open :: proc(
	data: rawptr,
	rate, channels: u32,
	callback: Callback,
	user: rawptr,
) -> (
	bool,
	u64,
) {
	fake := cast(^Fake)data
	fake.opens += 1
	_ = rate
	_ = channels
	_ = callback
	_ = user
	return fake.open_ok, fake.latency
}

fake_start :: proc(data: rawptr) -> bool {
	fake := cast(^Fake)data
	fake.starts += 1
	return fake.start_ok
}

fake_stop :: proc(data: rawptr) {
	(cast(^Fake)data).stops += 1
}

fake_close :: proc(data: rawptr) {
	(cast(^Fake)data).closes += 1
}

fake_position :: proc(data: rawptr) -> u64 {
	return (cast(^Fake)data).position
}

fake_port :: proc(fake: ^Fake) -> Port {
	return {
		device = {
			data = rawptr(fake),
			open = fake_open,
			start = fake_start,
			stop = fake_stop,
			close = fake_close,
			position = fake_position,
		},
	}
}

@(test)
test_open_idempotent :: proc(t: ^testing.T) {
	fake := Fake{open_ok = true, latency = 480}
	port := fake_port(&fake)
	testing.expect(t, open(&port, 48000, 2, nil, nil), "a successful open returns true")
	testing.expect(t, port.opened, "a successful open marks the port opened")
	testing.expect(t, port.rate == 48000, "the open rate is recorded")
	testing.expect(t, port.latency_frames == 480, "the reported latency is kept")
	testing.expect(t, open(&port, 44100, 2, nil, nil), "a repeated open is a no-op success")
	testing.expect(t, fake.opens == 1, "a repeated open does not call the device")
	testing.expect(t, port.rate == 48000, "a repeated open keeps the original rate")
}

@(test)
test_latency_default_and_clamp :: proc(t: ^testing.T) {
	testing.expect(t, clamp_latency(0, 500) == 0, "a zero rate reports no latency")
	testing.expect(t, clamp_latency(48000, 0) == 480, "a missing report defaults to 10 ms")
	testing.expect(t, clamp_latency(48000, 100) == 100, "a small report is kept")
	testing.expect(t, clamp_latency(48000, 4800) == 4800, "the 100 ms ceiling is inclusive")
	testing.expect(t, clamp_latency(48000, 4801) == 4800, "a large report is clamped to 100 ms")

	fake := Fake{open_ok = true, latency = 0}
	port := fake_port(&fake)
	testing.expect(t, open(&port, 48000, 2, nil, nil), "an open with no report succeeds")
	testing.expect(t, port.latency_frames == 480, "an open with no report stores the default")

	fake = {open_ok = true, latency = 96000}
	port = fake_port(&fake)
	testing.expect(t, open(&port, 48000, 2, nil, nil), "an open with a large report succeeds")
	testing.expect(t, port.latency_frames == 4800, "an open clamps a large report")
}

@(test)
test_start_before_open :: proc(t: ^testing.T) {
	fake := Fake{open_ok = true, start_ok = true}
	port := fake_port(&fake)
	testing.expect(t, !start(&port), "start on a closed port fails")
	testing.expect(t, !port.running, "a failed start leaves the port stopped")
	testing.expect(t, fake.starts == 0, "a closed port never calls the device start")
}

@(test)
test_start_stop_idempotent :: proc(t: ^testing.T) {
	fake := Fake{open_ok = true, start_ok = true}
	port := fake_port(&fake)
	testing.expect(t, open(&port, 48000, 2, nil, nil), "open succeeds")
	testing.expect(t, start(&port), "the first start succeeds")
	testing.expect(t, port.running, "the first start marks the port running")
	testing.expect(t, start(&port), "a repeated start succeeds")
	testing.expect(t, fake.starts == 1, "a repeated start does not call the device")
	testing.expect(t, stop(&port), "stopping a running port reports it was running")
	testing.expect(t, !port.running, "stop clears running")
	testing.expect(t, fake.stops == 1, "stop calls the device once")
	testing.expect(t, !stop(&port), "a repeated stop reports it was not running")
	testing.expect(t, fake.stops == 1, "a repeated stop does not call the device")
}

@(test)
test_stop_without_running :: proc(t: ^testing.T) {
	fake := Fake{open_ok = true}
	port := fake_port(&fake)
	testing.expect(t, open(&port, 48000, 2, nil, nil), "open succeeds")
	testing.expect(t, !stop(&port), "stop on a stopped port returns false")
	testing.expect(t, fake.stops == 0, "stop on a stopped port does not call the device")
}

@(test)
test_reopen_after_close :: proc(t: ^testing.T) {
	fake := Fake{open_ok = true, start_ok = true}
	port := fake_port(&fake)
	testing.expect(t, open(&port, 48000, 2, nil, nil), "the first open succeeds")
	close(&port)
	testing.expect(t, !port.opened, "close clears opened")
	testing.expect(t, !port.running, "close clears running")
	testing.expect(t, open(&port, 44100, 2, nil, nil), "the reopened port opens")
	testing.expect(t, fake.opens == 2, "the reopened port calls the device again")
	testing.expect(t, port.rate == 44100, "the reopened port records the new rate")
	testing.expect(t, start(&port), "the reopened port starts")
}

@(test)
test_close_stops_running :: proc(t: ^testing.T) {
	fake := Fake{open_ok = true, start_ok = true}
	port := fake_port(&fake)
	testing.expect(t, open(&port, 48000, 2, nil, nil), "open succeeds")
	testing.expect(t, start(&port), "start succeeds")
	close(&port)
	testing.expect(t, fake.stops == 1, "close stops the running device")
	testing.expect(t, fake.closes == 1, "close closes the opened device")
	testing.expect(t, !port.opened, "close clears opened")
	testing.expect(t, !port.running, "close clears running")
	testing.expect(t, port.rate == 0, "close clears the rate")
	testing.expect(t, port.latency_frames == 0, "close clears the latency")
}

@(test)
test_close_without_open :: proc(t: ^testing.T) {
	fake := Fake{}
	port := fake_port(&fake)
	close(&port)
	testing.expect(t, fake.stops == 0, "closing a closed port does not stop")
	testing.expect(t, fake.closes == 0, "closing a closed port does not call the device")
}

@(test)
test_failed_open_blocks_until_reset :: proc(t: ^testing.T) {
	fake := Fake{open_ok = false}
	port := fake_port(&fake)
	testing.expect(t, !open(&port, 48000, 2, nil, nil), "a failed open reports false")
	testing.expect(t, port.failed, "a failed open marks the port failed")
	testing.expect(t, !port.opened, "a failed open leaves the port closed")
	testing.expect(t, !open(&port, 48000, 2, nil, nil), "a retry while failed reports false")
	testing.expect(t, fake.opens == 1, "a retry while failed does not call the device")
	reset(&port)
	testing.expect(t, !port.failed, "reset clears failed")
	fake.open_ok = true
	testing.expect(t, open(&port, 48000, 2, nil, nil), "an open after reset succeeds")
	testing.expect(t, fake.opens == 2, "an open after reset calls the device again")
}

@(test)
test_failed_start :: proc(t: ^testing.T) {
	fake := Fake{open_ok = true, start_ok = false}
	port := fake_port(&fake)
	testing.expect(t, open(&port, 48000, 2, nil, nil), "open succeeds")
	testing.expect(t, !start(&port), "a failed device start reports false")
	testing.expect(t, !port.running, "a failed device start leaves the port stopped")
	fake.start_ok = true
	testing.expect(t, start(&port), "a later start succeeds")
}

@(test)
test_position_forwards_while_opened :: proc(t: ^testing.T) {
	fake := Fake{open_ok = true, position = 1234}
	port := fake_port(&fake)
	testing.expect(t, position(&port) == 0, "a closed port reports position zero")
	testing.expect(t, open(&port, 48000, 2, nil, nil), "open succeeds")
	testing.expect(t, position(&port) == 1234, "an opened port forwards the device position")
	fake.position = 9000
	testing.expect(t, position(&port) == 9000, "the device position is not cached")
	close(&port)
	testing.expect(t, position(&port) == 0, "a closed port returns to position zero")
}
