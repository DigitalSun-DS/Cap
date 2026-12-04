package export

import "../ffmpeg"

// The GPU export host steps output time on a fixed rational frame grid, so a
// frame's index is the only input to its timestamp and the encoder PTS.
MAX_EXPORT_FRAMES :: 2_000_000

frame_count :: proc(duration: f64, fps_n, fps_d: u32) -> int {
	if duration <= 0 || !ffmpeg.is_finite(duration) || fps_n == 0 || fps_d == 0 {
		return 0
	}
	frames := i64(duration * f64(fps_n) / f64(fps_d) + 0.5)
	if frames > MAX_EXPORT_FRAMES {
		return MAX_EXPORT_FRAMES
	}
	return int(frames)
}

frame_time :: proc(index: int, fps_n, fps_d: u32) -> f64 {
	if index <= 0 || fps_n == 0 || fps_d == 0 {
		return 0
	}
	return f64(index) * f64(fps_d) / f64(fps_n)
}

frame_duration_100ns :: proc(fps_n, fps_d: u32) -> i64 {
	if fps_n == 0 || fps_d == 0 {
		return 0
	}
	return i64(10_000_000 * f64(fps_d) / f64(fps_n) + 0.5)
}
