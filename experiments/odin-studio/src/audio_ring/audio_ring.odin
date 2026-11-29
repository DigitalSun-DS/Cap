package audio_ring

import "core:mem"
import "core:sync"

SUITE_PATH :: "src/audio_ring"

CHANNELS :: 2

Ring :: struct {
	samples: []i16,
	frames:  u64,
	read:    u64,
	write:   u64,
	starved: u64,
}

init :: proc(ring: ^Ring, frames: int) -> bool {
	if frames <= 0 {
		return false
	}
	samples := frames * CHANNELS
	if ring.samples == nil || len(ring.samples) != samples {
		delete(ring.samples)
		ring.samples = make([]i16, samples)
	}
	ring.frames = u64(frames)
	reset(ring)
	return ring.samples != nil
}

clear :: proc(ring: ^Ring) {
	delete(ring.samples)
	ring^ = {}
}

reset :: proc(ring: ^Ring) {
	sync.atomic_store(&ring.read, 0)
	sync.atomic_store(&ring.write, 0)
	sync.atomic_store(&ring.starved, 0)
}

available :: proc(ring: ^Ring) -> u64 {
	read := sync.atomic_load(&ring.read)
	write := sync.atomic_load(&ring.write)
	return write - min(read, write)
}

free :: proc(ring: ^Ring) -> u64 {
	if ring.frames == 0 {
		return 0
	}
	return ring.frames - min(available(ring), ring.frames)
}

write :: proc(ring: ^Ring, source: []i16) -> int {
	if ring.frames == 0 {
		return 0
	}
	source_frames := u64(len(source) / CHANNELS)
	if source_frames == 0 {
		return 0
	}
	read := sync.atomic_load(&ring.read)
	position := sync.atomic_load(&ring.write)
	room := ring.frames - min(position - read, ring.frames)
	count := min(source_frames, room)
	for frame in 0 ..< count {
		target := int((position + frame) % ring.frames) * CHANNELS
		index := int(frame) * CHANNELS
		ring.samples[target + 0] = source[index + 0]
		ring.samples[target + 1] = source[index + 1]
	}
	sync.atomic_store(&ring.write, position + count)
	return int(count)
}

read_into :: proc(ring: ^Ring, out: []i16) -> (frames: int, missing: int) {
	out_frames := u64(len(out) / CHANNELS)
	if out_frames == 0 {
		return 0, 0
	}
	read := sync.atomic_load(&ring.read)
	write := sync.atomic_load(&ring.write)
	ready := write - min(read, write)
	take := min(out_frames, ready)
	for frame in 0 ..< take {
		source := int((read + frame) % ring.frames) * CHANNELS
		target := int(frame) * CHANNELS
		out[target + 0] = ring.samples[source + 0]
		out[target + 1] = ring.samples[source + 1]
	}
	missing = int(out_frames - take)
	if missing > 0 {
		raw := cast([^]i16)&out[int(take) * CHANNELS]
		mem.set(rawptr(raw), 0, missing * CHANNELS * 2)
		_ = sync.atomic_add(&ring.starved, u64(missing))
	}
	if take > 0 {
		sync.atomic_store(&ring.read, read + take)
	}
	return int(take), missing
}

discard :: proc(ring: ^Ring, frames: u64) -> u64 {
	read := sync.atomic_load(&ring.read)
	take := min(frames, available(ring))
	if take > 0 {
		sync.atomic_store(&ring.read, read + take)
	}
	return take
}

read_position :: proc(ring: ^Ring) -> u64 {
	return sync.atomic_load(&ring.read)
}

starved_frames :: proc(ring: ^Ring) -> u64 {
	return sync.atomic_load(&ring.starved)
}
