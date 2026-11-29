package media_ffmpeg

import "core:testing"

@(test)
test_parse_ppm_header_reads_size_and_offset :: proc(t: ^testing.T) {
	data := []u8{'P', '6', '\n', '3', '2', '0', ' ', '1', '8', '0', '\n', '2', '5', '5', '\n', 1, 2, 3}
	header, state := parse_ppm_header(data[:13])
	testing.expect(t, state == .Need_More, "a header without its terminator needs more data")
	header, state = parse_ppm_header(data)
	testing.expect(t, state == .Ok, "a complete header parses")
	testing.expect(t, header.width == 320 && header.height == 180, "the size parses")
	testing.expect(t, header.offset == 15, "the body starts after the maxval whitespace")
}

@(test)
test_parse_ppm_header_accepts_comments_and_split_reads :: proc(t: ^testing.T) {
	data := []u8{'P', '6', '\n', '#', 'c', 'o', 'm', 'm', 'e', 'n', 't', '\n', '6', '4', '\t', '4', '8', '\n', '2', '5', '5', '\r'}
	for length in 0 ..< len(data) {
		header, state := parse_ppm_header(data[:length])
		testing.expectf(t, state == .Need_More, "prefix %d is incomplete", length)
	}
	header, state := parse_ppm_header(data)
	testing.expect(t, state == .Ok, "comments and tabs are accepted")
	testing.expect(t, header.width == 64 && header.height == 48, "the size parses")
}

@(test)
test_parse_ppm_header_rejects_bad_input :: proc(t: ^testing.T) {
	magic := []u8{'P', '5', '\n', '1', ' ', '1', '\n', '2', '5', '5', '\n'}
	_, state := parse_ppm_header(magic)
	testing.expect(t, state == .Bad, "a non-P6 magic is rejected")

	maxval := []u8{'P', '6', '\n', '1', ' ', '1', '\n', '6', '5', '5', '3', '5', '\n'}
	_, state = parse_ppm_header(maxval)
	testing.expect(t, state == .Bad, "a non-255 maxval is rejected")

	empty := []u8{'P', '6', '\n'}
	_, state = parse_ppm_header(empty)
	testing.expect(t, state == .Need_More, "a short header needs more data")
}

@(test)
test_pack_argb_sets_alpha_and_channel_order :: proc(t: ^testing.T) {
	rgb := []u8{0x10, 0x20, 0x30, 0xFF, 0x00, 0x00}
	dst: [2]u32
	pack_argb(dst[:], rgb)
	testing.expect(t, dst[0] == 0xFF102030, "RGB packs into ARGB")
	testing.expect(t, dst[1] == 0xFFFF0000, "red keeps its channel")
}

@(test)
test_frame_timing_uses_the_probed_rate :: proc(t: ^testing.T) {
	testing.expect(t, frame_pts(0, 30) == 0, "the first frame starts at zero")
	testing.expect(t, frame_pts(30, 30) == 10_000_000, "a second is 10 million ticks")
	testing.expect(t, frame_duration(30) == 333_333, "the duration is one frame")
	testing.expect(t, frame_pts(1, 0) == 0, "an invalid rate has no timing")
}
