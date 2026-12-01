package editor_core

import "../model"

SUITE_PATH :: "src/editor_core"

NO_SELECTION :: -1
SPEED_EPSILON :: 0.0001
PLAY_RESTART_EPSILON :: 0.01

Clamp :: struct {
	selected:    int,
	active_clip: int,
	playhead:    f64,
}

Commit :: struct {
	track_empty: bool,
	clamp:       Clamp,
}

Recording_Load :: struct {
	track:            int,
	selected:         int,
	active_clip:      int,
	active_source:    int,
	playhead:         f64,
	clip_duration:    f64,
	waiting_duration: bool,
}

Project_Load :: struct {
	track:            int,
	selected:         int,
	active_clip:      int,
	active_source:    int,
	playhead:         f64,
	waiting_duration: bool,
}

Split_Status :: enum u8 {
	Empty,
	Outside,
	Ok,
}

Delete_Status :: enum u8 {
	No_Selection,
	Last_Clip,
	Deleted,
}

Speed_Status :: enum u8 {
	No_Selection,
	Unchanged,
	Apply,
}

History_Kind :: enum u8 {
	Undo,
	Redo,
}

TRIMMED_MESSAGE :: "Trimmed clip"

history_clamp :: proc(
	track: ^model.Timeline_Track,
	selected, active_clip: int,
	playhead, duration: f64,
) -> Clamp {
	count := track == nil ? 0 : len(track.clips)
	if count == 0 {
		return {selected = NO_SELECTION, active_clip = NO_SELECTION, playhead = clamp(playhead, 0, duration)}
	}
	return {
		selected = clamp(selected, NO_SELECTION, count - 1),
		active_clip = clamp(active_clip, 0, count - 1),
		playhead = clamp(playhead, 0, duration),
	}
}

commit_edit :: proc(
	track: ^model.Timeline_Track,
	selected, active_clip: int,
	playhead, duration: f64,
) -> Commit {
	count := track == nil ? 0 : len(track.clips)
	if count == 0 {
		return {
			track_empty = true,
			clamp = {NO_SELECTION, NO_SELECTION, clamp(playhead, 0, duration)},
		}
	}
	return {
		track_empty = false,
		clamp = {
			selected = clamp(selected, 0, count - 1),
			active_clip = clamp(active_clip, 0, count - 1),
			playhead = clamp(playhead, 0, duration),
		},
	}
}

clamp_playhead :: proc(playhead, duration: f64) -> f64 {
	return clamp(playhead, 0, duration)
}

split_guard :: proc(track: ^model.Timeline_Track, playhead: f64) -> Split_Status {
	if track == nil || len(track.clips) == 0 {
		return .Empty
	}
	_, _, ok := model.track_split_point(track, playhead)
	return ok ? .Ok : .Outside
}

delete_guard :: proc(clip_count, project_count, selected: int) -> Delete_Status {
	if selected < 0 || selected >= clip_count {
		return .No_Selection
	}
	if project_count <= 1 {
		return .Last_Clip
	}
	return .Deleted
}

delete_clamp :: proc(clip_count: int, selected: int, playhead, duration: f64) -> Clamp {
	if clip_count <= 0 {
		return {selected = NO_SELECTION, active_clip = NO_SELECTION, playhead = clamp(playhead, 0, duration)}
	}
	next := clamp(selected, 0, clip_count - 1)
	return {selected = next, active_clip = next, playhead = min(playhead, duration)}
}

speed_change :: proc(
	track: ^model.Timeline_Track,
	selected: int,
	next_speed: f64,
) -> Speed_Status {
	if track == nil || selected < 0 || selected >= len(track.clips) {
		return .No_Selection
	}
	if abs(model.clip_speed(track.clips[selected]) - next_speed) < SPEED_EPSILON {
		return .Unchanged
	}
	return .Apply
}

history_empty :: proc(depth: int) -> bool {
	return depth <= 0
}

recording_load :: proc(
	timeline: ^model.Timeline,
	source_index: int,
	source_duration: f64,
) -> Recording_Load {
	clip_duration := source_duration
	if clip_duration <= 0 {
		clip_duration = 1
	}
	track := 0
	if timeline != nil {
		track = model.timeline_ensure_media_track(timeline)
	}
	return {
		track = track,
		selected = 0,
		active_clip = 0,
		active_source = source_index,
		playhead = 0,
		clip_duration = clip_duration,
		waiting_duration = waits_for_duration(source_duration),
	}
}

project_load :: proc(timeline: ^model.Timeline) -> Project_Load {
	load := Project_Load {
		selected = 0,
		active_clip = 0,
		active_source = NO_SELECTION,
	}
	if timeline == nil {
		return load
	}
	first_media := -1
	selected := -1
	for &track, index in timeline.tracks {
		if track.kind != .Media {
			continue
		}
		if first_media < 0 {
			first_media = index
		}
		if selected < 0 && len(track.clips) > 0 {
			selected = index
		}
	}
	if selected >= 0 {
		load.track = selected
	} else if first_media >= 0 {
		load.track = first_media
	}
	track := model.timeline_track(timeline, load.track)
	if track != nil && len(track.clips) > 0 {
		load.active_source = track.clips[0].source
	}
	if load.active_source >= 0 && load.active_source < len(timeline.sources) {
		load.waiting_duration = waits_for_duration(
			timeline.sources[load.active_source].duration,
		)
	}
	return load
}

waits_for_duration :: proc(duration: f64) -> bool {
	return duration <= 0
}

play_start :: proc(output, duration: f64, clip_count: int) -> (start: f64, ok: bool) {
	if clip_count <= 0 || duration <= 0 {
		return 0, false
	}
	start = output
	if start >= duration - PLAY_RESTART_EPSILON {
		start = 0
	}
	return clamp(start, 0, duration), true
}

split_message :: proc(status: Split_Status) -> string {
	switch status {
	case .Empty, .Outside:
		return "Split needs the playhead inside a clip"
	case .Ok:
	}
	return ""
}

delete_message :: proc(status: Delete_Status) -> string {
	switch status {
	case .No_Selection:
		return "Select a clip to delete"
	case .Last_Clip:
		return "Keep at least one clip in the project"
	case .Deleted:
		return "Clip deleted"
	}
	return ""
}

speed_message :: proc(status: Speed_Status) -> string {
	switch status {
	case .No_Selection:
		return "Select a clip to change its speed"
	case .Unchanged, .Apply:
	}
	return ""
}

history_message :: proc(kind: History_Kind) -> string {
	switch kind {
	case .Undo:
		return "Nothing to undo"
	case .Redo:
		return "Nothing to redo"
	}
	return ""
}
