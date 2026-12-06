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

// The still rejects only when the timeline has no export frames; a time with
// no layer at all is a background fill, exactly like the export host.
still_renderable :: proc(export_frames: int) -> bool {
	return export_frames > 0
}

// A still must be the frame a full export would write at the requested time,
// so floor to the frame containing it (the preview decoder and export use the
// same output grid) and clamp inside the export.
snap_frame_time :: proc(time, duration: f64, fps_n, fps_d: u32) -> f64 {
	if duration <= 0 || !ffmpeg.is_finite(duration) || fps_n == 0 || fps_d == 0 {
		return 0
	}
	count := frame_count(duration, fps_n, fps_d)
	if count <= 0 {
		return 0
	}
	moment := time
	if !ffmpeg.is_finite(moment) || moment <= 0 {
		moment = 0
	}
	if moment > duration {
		moment = duration
	}
	index := 0.0
	if moment > 0 {
		index = moment * f64(fps_n) / f64(fps_d) + 1e-9
	}
	index = clamp(index, 0, f64(count - 1))
	return frame_time(int(index), fps_n, fps_d)
}

// The export host and the still renderer size output from the program source,
// rounded to the even dimensions the encoder accepts.
output_size :: proc(source_width, source_height: int) -> (width, height: int) {
	if source_width <= 0 || source_height <= 0 {
		return 0, 0
	}
	width = (source_width + 1) & ~int(1)
	height = int(f64(width) * f64(source_height) / f64(source_width) + 0.5) & ~int(1)
	return width, max(height, 2)
}

// The export panel picks a height target; the encoder needs an even width that
// keeps the program source aspect.
output_size_for_height :: proc(
	source_width, source_height, target_height: int,
) -> (
	width, height: int,
) {
	if source_width <= 0 || source_height <= 0 {
		return 0, 0
	}
	if target_height <= 0 {
		return output_size(source_width, source_height)
	}
	height = max((target_height + 1) & ~int(1), 2)
	width = max(int(f64(height) * f64(source_width) / f64(source_height) + 0.5) & ~int(1), 2)
	return width, height
}
