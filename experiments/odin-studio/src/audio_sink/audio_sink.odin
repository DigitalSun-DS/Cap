package audio_sink

SUITE_PATH :: "src/audio_sink"

Callback :: proc "c" (user: rawptr, output: [^]i16, channels: u32, frames: u32)

Device :: struct {
	data:     rawptr,
	open:     proc(data: rawptr, rate, channels: u32, callback: Callback, user: rawptr) -> (ok: bool, latency_frames: u64),
	start:    proc(data: rawptr) -> bool,
	stop:     proc(data: rawptr),
	close:    proc(data: rawptr),
	position: proc(data: rawptr) -> u64,
}

Port :: struct {
	device:         Device,
	rate:           u64,
	latency_frames: u64,
	opened:         bool,
	running:        bool,
	failed:         bool,
}

open :: proc(port: ^Port, rate, channels: u32, callback: Callback, user: rawptr) -> bool {
	if port.opened {
		return true
	}
	if port.failed {
		return false
	}
	if port.device.open == nil {
		port.failed = true
		return false
	}
	ok, reported := port.device.open(port.device.data, rate, channels, callback, user)
	if !ok {
		port.failed = true
		return false
	}
	port.opened = true
	port.rate = u64(rate)
	port.latency_frames = clamp_latency(port.rate, reported)
	return true
}

start :: proc(port: ^Port) -> bool {
	if !port.opened || port.device.start == nil {
		return false
	}
	if port.running {
		return true
	}
	if !port.device.start(port.device.data) {
		return false
	}
	port.running = true
	return true
}

stop :: proc(port: ^Port) -> bool {
	if !port.running {
		return false
	}
	if port.device.stop != nil {
		port.device.stop(port.device.data)
	}
	port.running = false
	return true
}

close :: proc(port: ^Port) {
	stop(port)
	if port.opened && port.device.close != nil {
		port.device.close(port.device.data)
	}
	port.opened = false
	port.running = false
	port.rate = 0
	port.latency_frames = 0
}

reset :: proc(port: ^Port) {
	port.failed = false
	close(port)
}

position :: proc(port: ^Port) -> u64 {
	if !port.opened || port.device.position == nil {
		return 0
	}
	return port.device.position(port.device.data)
}

clamp_latency :: proc(rate, reported: u64) -> u64 {
	if rate == 0 {
		return 0
	}
	delay := reported
	if delay == 0 {
		delay = rate / 100
	}
	return min(delay, rate / 10)
}
