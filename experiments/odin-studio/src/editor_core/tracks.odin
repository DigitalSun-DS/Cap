package editor_core

import "../model"

GAIN_PRESETS := [5]f32{0.25, 0.5, 1, 1.5, 2}

LOCKED_MESSAGE :: "Unlock the track before editing clips"

Track_Add_Status :: enum u8 {
	Ok,
	Limit,
}

Track_Remove_Status :: enum u8 {
	No_Track,
	Locked,
	Last_Media,
	Ok,
}

Track_Move_Status :: enum u8 {
	No_Track,
	Locked,
	Unchanged,
	Ok,
}

Clip_Move_Status :: enum u8 {
	No_Source,
	No_Destination,
	Not_Video,
	Locked,
	Unchanged,
	Ok,
}

Track_Select :: struct {
	track:       int,
	selected:    int,
	active_clip: int,
	playhead:    f64,
}

track_add_guard :: proc(timeline: ^model.Timeline, kind: model.Track_Kind) -> Track_Add_Status {
	if timeline == nil {
		return .Limit
	}
	count := 0
	for &track in timeline.tracks {
		if track.kind == kind {
			count += 1
		}
	}
	limit := kind == .Media ? model.MAX_MEDIA_TRACKS : model.MAX_AUDIO_TRACKS
	return count >= limit ? .Limit : .Ok
}

track_remove_guard :: proc(timeline: ^model.Timeline, index: int) -> Track_Remove_Status {
	track := model.timeline_track(timeline, index)
	if track == nil {
		return .No_Track
	}
	if track.locked {
		return .Locked
	}
	if !model.timeline_can_remove_track(timeline, index) {
		return .Last_Media
	}
	return .Ok
}

track_move_guard :: proc(timeline: ^model.Timeline, from, to: int) -> Track_Move_Status {
	source := model.timeline_track(timeline, from)
	destination := model.timeline_track(timeline, to)
	if source == nil || destination == nil {
		return .No_Track
	}
	if from == to {
		return .Unchanged
	}
	if source.locked || destination.locked {
		return .Locked
	}
	return .Ok
}

clip_move_guard :: proc(
	timeline: ^model.Timeline,
	from_track, from_clip, to_track, to_clip: int,
) -> Clip_Move_Status {
	source := model.timeline_track(timeline, from_track)
	destination := model.timeline_track(timeline, to_track)
	if source == nil || from_clip < 0 || from_clip >= len(source.clips) {
		return .No_Source
	}
	if destination == nil {
		return .No_Destination
	}
	if from_track == to_track {
		if to_clip < 0 || to_clip >= len(source.clips) {
			return .No_Destination
		}
		if to_clip == from_clip {
			return .Unchanged
		}
	} else {
		if to_clip < 0 || to_clip > len(destination.clips) {
			return .No_Destination
		}
	}
	if source.kind != .Media || destination.kind != .Media {
		return .Not_Video
	}
	if source.locked || destination.locked {
		return .Locked
	}
	return .Ok
}

track_edit_blocked :: proc(track: ^model.Timeline_Track) -> bool {
	return track != nil && track.locked
}

clamp_media_track :: proc(timeline: ^model.Timeline, index: int) -> int {
	track := model.timeline_track(timeline, index)
	if track != nil && track.kind == .Media {
		return index
	}
	return model.timeline_media_track(timeline)
}

// A visible media track other than `except`, ignoring clips: used when the
// removed or hidden selection needs a replacement edit lane. This is not the
// program selector; `scene.program_track` owns that.
other_visible_media_track :: proc(timeline: ^model.Timeline, except: int) -> int {
	if timeline == nil {
		return -1
	}
	for &track, index in timeline.tracks {
		if index != except && track.kind == .Media && !track.hidden {
			return index
		}
	}
	return -1
}

track_select :: proc(timeline: ^model.Timeline, index: int, playhead: f64) -> (select: Track_Select, ok: bool) {
	track := model.timeline_track(timeline, index)
	if track == nil || track.kind != .Media {
		return {-1, -1, -1, 0}, false
	}
	select.track = index
	select.playhead = clamp(playhead, 0, model.timeline_duration(timeline))
	if len(track.clips) == 0 {
		select.selected = NO_SELECTION
		select.active_clip = NO_SELECTION
		return select, true
	}
	clip, _ := model.track_at(track, select.playhead)
	select.selected = clip
	select.active_clip = clip >= 0 ? clip : 0
	return select, true
}

track_after_remove :: proc(timeline: ^model.Timeline, removed, active: int) -> int {
	if timeline == nil || len(timeline.tracks) == 0 {
		return -1
	}
	candidate := track_index_after_remove(timeline, removed, active)
	for index in candidate ..< len(timeline.tracks) {
		if timeline.tracks[index].kind == .Media {
			return index
		}
	}
	for index := candidate - 1; index >= 0; index -= 1 {
		if timeline.tracks[index].kind == .Media {
			return index
		}
	}
	return -1
}

track_index_after_remove :: proc(timeline: ^model.Timeline, removed, active: int) -> int {
	if timeline == nil || len(timeline.tracks) == 0 {
		return -1
	}
	if active == removed {
		return clamp(removed, 0, len(timeline.tracks) - 1)
	}
	if active > removed {
		return active - 1
	}
	return clamp(active, 0, len(timeline.tracks) - 1)
}

clamp_track_index :: proc(timeline: ^model.Timeline, index: int) -> int {
	if timeline == nil || len(timeline.tracks) == 0 {
		return -1
	}
	return clamp(index, 0, len(timeline.tracks) - 1)
}

track_after_move :: proc(from, to, active: int) -> int {
	if active == from {
		return to
	}
	if from < active && active <= to {
		return active - 1
	}
	if to <= active && active < from {
		return active + 1
	}
	return active
}

next_gain :: proc(current: f32) -> f32 {
	best := 0
	best_delta := f32(1e9)
	for preset, index in GAIN_PRESETS {
		delta := abs(preset - current)
		if delta < best_delta {
			best = index
			best_delta = delta
		}
	}
	return GAIN_PRESETS[(best + 1) % len(GAIN_PRESETS)]
}

track_add_message :: proc(status: Track_Add_Status) -> string {
	switch status {
	case .Limit:
		return "Track limit reached"
	case .Ok:
	}
	return ""
}

track_remove_message :: proc(status: Track_Remove_Status) -> string {
	switch status {
	case .No_Track:
		return "No track to remove"
	case .Locked:
		return "Unlock the track before removing it"
	case .Last_Media:
		return "Keep at least one video track"
	case .Ok:
	}
	return ""
}

track_move_message :: proc(status: Track_Move_Status) -> string {
	switch status {
	case .No_Track:
		return "No track to move"
	case .Locked:
		return "Unlock the track before moving it"
	case .Unchanged, .Ok:
	}
	return ""
}

clip_move_message :: proc(status: Clip_Move_Status) -> string {
	switch status {
	case .No_Source:
		return "Select a clip to move"
	case .No_Destination:
		return "No track to drop the clip on"
	case .Not_Video:
		return "Only video clips can be moved"
	case .Locked:
		return "Unlock the track before moving clips"
	case .Unchanged, .Ok:
	}
	return ""
}
