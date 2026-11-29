package audio_ring

import "core:testing"

frames_of :: proc(ring: ^Ring) -> [dynamic]i16 {
	result := make([dynamic]i16, 0, 32)
	for frame in 0 ..< int(available(ring)) {
		index := int((read_position(ring) + u64(frame)) % ring.frames) * CHANNELS
		append(&result, ring.samples[index + 0], ring.samples[index + 1])
	}
	return result
}

@(test)
test_write_and_read_preserve_interleaved_channels :: proc(t: ^testing.T) {
	ring: Ring
	testing.expect(t, init(&ring, 8), "the ring allocates")
	defer clear(&ring)

	source := []i16{1, 2, 3, 4, 5, 6}
	testing.expect(t, write(&ring, source) == 3, "three frames are written")
	testing.expect(t, available(&ring) == 3, "three frames wait")
	testing.expect(t, free(&ring) == 5, "the free count follows")

	out: [6]i16
	read, missing := read_into(&ring, out[:])
	testing.expect(t, read == 3 && missing == 0, "three frames are read")
	testing.expect(t, out[0] == 1 && out[1] == 2 && out[2] == 3, "the first frames survive")
	testing.expect(t, out[3] == 4 && out[4] == 5 && out[5] == 6, "the channel order survives")
	testing.expect(t, available(&ring) == 0, "the ring is drained")
}

@(test)
test_write_wraps_around_the_ring :: proc(t: ^testing.T) {
	ring: Ring
	_ = init(&ring, 4)
	defer clear(&ring)

	_ = write(&ring, []i16{1, 1, 2, 2, 3, 3})
	out: [4]i16
	_, _ = read_into(&ring, out[:])
	testing.expect(t, out[0] == 1 && out[1] == 1 && out[2] == 2 && out[3] == 2, "the first two frames drain")

	written := write(&ring, []i16{4, 4, 5, 5, 6, 6, 7, 7})
	testing.expectf(t, written == 3, "the write stops at the free space (wrote %d)", written)
	testing.expect(t, available(&ring) == 4, "three new frames join the buffered one")
	remaining := frames_of(&ring)
	defer delete(remaining)
	testing.expect(t, len(remaining) == 8, "four frames wait")
	testing.expect(t, remaining[0] == 3 && remaining[2] == 4, "the wrapped frames keep their order")
	testing.expect(t, remaining[4] == 5 && remaining[6] == 6, "the newest frame is last")
}

@(test)
test_read_into_zero_fills_and_counts_starvation :: proc(t: ^testing.T) {
	ring: Ring
	_ = init(&ring, 8)
	defer clear(&ring)
	_ = write(&ring, []i16{7, 7})

	out: [8]i16
	read, missing := read_into(&ring, out[:])
	testing.expect(t, read == 1, "one frame is available")
	testing.expect(t, missing == 3, "three frames were missing")
	testing.expect(t, out[0] == 7 && out[1] == 7, "the available frame is copied")
	testing.expect(t, out[2] == 0 && out[6] == 0 && out[7] == 0, "the missing frames are silent")
	testing.expect(t, starved_frames(&ring) == 3, "the starvation counter follows")

	read, missing = read_into(&ring, out[:])
	testing.expect(t, read == 0 && missing == 4, "an empty ring is fully starved")
	testing.expect(t, starved_frames(&ring) == 7, "the counter accumulates")
}

@(test)
test_discard_is_clamped_to_available :: proc(t: ^testing.T) {
	ring: Ring
	_ = init(&ring, 8)
	defer clear(&ring)
	_ = write(&ring, []i16{1, 1, 2, 2, 3, 3})

	testing.expect(t, discard(&ring, 2) == 2, "two frames are discarded")
	testing.expect(t, read_position(&ring) == 2, "the read advances")
	testing.expect(t, discard(&ring, 100) == 1, "a large discard stops at the buffered frames")
	testing.expect(t, available(&ring) == 0, "the ring is empty")
}

@(test)
test_reset_keeps_the_capacity :: proc(t: ^testing.T) {
	ring: Ring
	_ = init(&ring, 8)
	defer clear(&ring)
	_ = write(&ring, []i16{1, 1})
	out: [2]i16
	_, _ = read_into(&ring, out[:])

	reset(&ring)
	testing.expect(t, available(&ring) == 0, "reset clears the samples")
	testing.expect(t, starved_frames(&ring) == 0, "reset clears starvation")
	testing.expect(t, ring.frames == 8, "reset keeps the capacity")
	testing.expect(t, len(ring.samples) == 16, "reset keeps the allocation")
}
