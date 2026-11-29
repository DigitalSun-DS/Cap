package media_ffmpeg

import "core:testing"

FRAME_HEADER := [11]u8{'P', '6', '\n', '2', ' ', '1', '\n', '2', '5', '5', '\n'}

@(test)
test_read_frame_consumes_frames_from_one_buffer :: proc(t: ^testing.T) {
	session: Session
	defer delete(session.buffer)
	append(&session.buffer, ..FRAME_HEADER[:])
	append(&session.buffer, 1, 2, 3, 4, 5, 6)
	append(&session.buffer, ..FRAME_HEADER[:])
	append(&session.buffer, 7, 8, 9, 10, 11, 12)

	dst: [2]u32
	width, height, ok := read_frame(&session, dst[:])
	testing.expect(t, ok, "the first frame reads")
	testing.expect(t, width == 2 && height == 1, "the first frame size is parsed")
	testing.expect(t, dst[0] == 0xFF010203 && dst[1] == 0xFF040506, "the first frame is packed")

	width, height, ok = read_frame(&session, dst[:])
	testing.expect(t, ok, "the second frame reads from the same buffer")
	testing.expect(t, width == 2 && height == 1, "the second frame size is parsed")
	testing.expect(t, dst[0] == 0xFF070809 && dst[1] == 0xFF0A0B0C, "the second frame is packed")
	testing.expect(t, len(session.buffer) == 0, "both frames are consumed")
}

@(test)
test_read_frame_reports_a_truncated_body :: proc(t: ^testing.T) {
	session: Session
	defer delete(session.buffer)
	append(&session.buffer, ..FRAME_HEADER[:])
	append(&session.buffer, 1, 2, 3)
	dst: [2]u32
	_, _, ok := read_frame(&session, dst[:])
	testing.expect(t, !ok, "a truncated frame is not delivered")
}

@(test)
test_frame_timing_uses_the_probed_rate :: proc(t: ^testing.T) {
	testing.expect(t, frame_pts(0, 30) == 0, "the first frame starts at zero")
	testing.expect(t, frame_pts(30, 30) == 10_000_000, "a second is 10 million ticks")
	testing.expect(t, frame_duration(30) == 333_333, "the duration is one frame")
	testing.expect(t, frame_pts(1, 0) == 0, "an invalid rate has no timing")
}
