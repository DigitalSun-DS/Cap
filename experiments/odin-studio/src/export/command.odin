package export

import "core:fmt"
import "core:strings"

import "../model"
import "../scene"

DEFAULT_OUTPUT_STEM :: "timeline"

Command :: enum u8 {
	Cancel,
	Empty,
	Choose_Path,
}

command :: proc(running: bool, clip_count: int) -> Command {
	if running {
		return .Cancel
	}
	if clip_count <= 0 {
		return .Empty
	}
	return .Choose_Path
}

default_name :: proc(project_name: string) -> string {
	stem := project_name
	if stem == "" {
		stem = DEFAULT_OUTPUT_STEM
	}
	return fmt.aprintf("export-%s.mp4", stem)
}

output_path :: proc(chosen: string) -> string {
	if strings.has_suffix(chosen, ".mp4") {
		return strings.clone(chosen)
	}
	return fmt.aprintf("%s.mp4", chosen)
}

format_seconds :: proc(seconds: f64) -> string {
	moment := seconds
	if !(moment > 0) {
		moment = 0
	}
	return fmt.aprintf("%.3f", moment)
}

// The child receives the raw requested time so it can snap with the decoder's
// own fps; nine decimals keep it on the same side of a frame boundary.
format_argv_seconds :: proc(seconds: f64) -> string {
	moment := seconds
	if !(moment > 0) {
		moment = 0
	}
	return fmt.aprintf("%.9f", moment)
}

// The default file name uses the snapped frame time, so it matches the still
// the child writes. The child re-snaps the raw argv time identically.
frame_name_for :: proc(timeline: ^model.Timeline, project_name: string, requested: f64) -> string {
	return frame_name(project_name, snap_project_time(timeline, requested))
}

snap_project_time :: proc(timeline: ^model.Timeline, requested: f64) -> f64 {
	if timeline == nil {
		return requested
	}
	track_index, has_program := scene.program_track(timeline)
	if !has_program {
		return requested
	}
	track := model.timeline_track(timeline, track_index)
	if track == nil || len(track.clips) == 0 {
		return requested
	}
	source_index := track.clips[0].source
	if source_index < 0 || source_index >= len(timeline.sources) {
		return requested
	}
	fps := timeline.sources[source_index].fps
	if fps <= 0 {
		return requested
	}
	return snap_frame_time(
		requested,
		timeline_visible_duration(timeline),
		u32(fps),
		1,
	)
}

frame_name :: proc(project_name: string, seconds: f64) -> string {
	stem := project_name
	if stem == "" {
		stem = DEFAULT_OUTPUT_STEM
	}
	time_text := format_seconds(seconds)
	defer delete(time_text)
	return fmt.aprintf("%s-frame-%s.png", stem, time_text)
}

frame_output_path :: proc(chosen: string) -> string {
	if len(chosen) >= 4 && strings.equal_fold(chosen[len(chosen) - 4:], ".png") {
		return strings.clone(chosen)
	}
	return fmt.aprintf("%s.png", chosen)
}
