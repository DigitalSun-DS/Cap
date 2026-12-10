package proxy_gpu

import "../ffmpeg"

ffmpeg_tool_owned :: proc() -> string {
	return ffmpeg.ffmpeg_path_owned()
}

ffprobe_tool_owned :: proc() -> string {
	return ffmpeg.ffprobe_path_owned()
}

