package history

import "core:strings"

import "../model"

SUITE_PATH :: "src/history"

MAX_SNAPSHOTS :: 64

Snapshot_Track :: struct {
	name:   string,
	kind:   model.Track_Kind,
	clips:  []model.Timeline_Clip,
	muted:  bool,
	hidden: bool,
	locked: bool,
	gain:   f32,
}

Snapshot :: struct {
	tracks:       []Snapshot_Track,
	zoom_regions: []model.Zoom_Region,
}

Stack :: struct {
	items: [dynamic]Snapshot,
	limit: int,
}

take :: proc(timeline: ^model.Timeline) -> Snapshot {
	snapshot := Snapshot {
		tracks = make([]Snapshot_Track, len(timeline.tracks)),
		zoom_regions = make([]model.Zoom_Region, len(timeline.zoom_regions)),
	}
	copy(snapshot.zoom_regions, timeline.zoom_regions[:])
	for &track, track_index in timeline.tracks {
		captured := &snapshot.tracks[track_index]
		captured.name = strings.clone(track.name)
		captured.kind = track.kind
		captured.muted = track.muted
		captured.hidden = track.hidden
		captured.locked = track.locked
		captured.gain = track.gain
		captured.clips = make([]model.Timeline_Clip, len(track.clips))
		for clip, clip_index in track.clips {
			captured.clips[clip_index] = clip
			captured.clips[clip_index].name = strings.clone(clip.name)
		}
	}
	return snapshot
}

free :: proc(snapshot: ^Snapshot) {
	for &track in snapshot.tracks {
		for clip in track.clips {
			delete(clip.name)
		}
		delete(track.clips)
		delete(track.name)
	}
	delete(snapshot.tracks)
	delete(snapshot.zoom_regions)
	snapshot^ = {}
}

apply :: proc(snapshot: ^Snapshot, timeline: ^model.Timeline) {
	for &track in timeline.tracks {
		for clip in track.clips {
			delete(clip.name)
		}
		delete(track.clips)
		delete(track.name)
	}
	delete(timeline.tracks)
	timeline.tracks = nil
	for &captured in snapshot.tracks {
		track := model.Timeline_Track {
			name   = captured.name,
			kind   = captured.kind,
			muted  = captured.muted,
			hidden = captured.hidden,
			locked = captured.locked,
			gain   = captured.gain,
		}
		for clip in captured.clips {
			append(&track.clips, clip)
		}
		delete(captured.clips)
		append(&timeline.tracks, track)
	}
	delete(timeline.zoom_regions)
	timeline.zoom_regions = nil
	append(&timeline.zoom_regions, ..snapshot.zoom_regions)
	delete(snapshot.tracks)
	delete(snapshot.zoom_regions)
	snapshot^ = {}
}

stack_init :: proc(limit := MAX_SNAPSHOTS) -> Stack {
	return {limit = limit}
}

stack_clear :: proc(stack: ^Stack) {
	for &snapshot in stack.items {
		free(&snapshot)
	}
	delete(stack.items)
	stack.items = nil
}

stack_drop :: proc(stack: ^Stack) {
	if len(stack.items) == 0 {
		return
	}
	last := len(stack.items) - 1
	free(&stack.items[last])
	pop(&stack.items)
}

stack_push :: proc(stack: ^Stack, snapshot: Snapshot) {
	limit := stack.limit
	if limit <= 0 {
		limit = MAX_SNAPSHOTS
	}
	for len(stack.items) >= limit {
		free(&stack.items[0])
		ordered_remove(&stack.items, 0)
	}
	append(&stack.items, snapshot)
}

push_undo :: proc(undo: ^Stack, timeline: ^model.Timeline) {
	stack_push(undo, take(timeline))
}

clear_redo :: proc(redo: ^Stack) {
	stack_clear(redo)
}

commit :: proc(undo, redo: ^Stack, timeline: ^model.Timeline) {
	push_undo(undo, timeline)
	clear_redo(redo)
}

record :: proc(undo, redo: ^Stack, timeline: ^model.Timeline) {
	commit(undo, redo, timeline)
}

undo :: proc(undo, redo: ^Stack, timeline: ^model.Timeline) -> bool {
	if len(undo.items) == 0 {
		return false
	}
	stack_push(redo, take(timeline))
	last := len(undo.items) - 1
	apply(&undo.items[last], timeline)
	pop(&undo.items)
	return true
}

redo :: proc(undo, redo: ^Stack, timeline: ^model.Timeline) -> bool {
	if len(redo.items) == 0 {
		return false
	}
	stack_push(undo, take(timeline))
	last := len(redo.items) - 1
	apply(&redo.items[last], timeline)
	pop(&redo.items)
	return true
}
