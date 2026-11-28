package history

import "core:strings"

import "../model"

MAX_SNAPSHOTS :: 64

Snapshot :: struct {
	clips: []model.Timeline_Clip,
}

take :: proc(timeline: ^model.Timeline) -> Snapshot {
	snapshot := Snapshot {
		clips = make([]model.Timeline_Clip, len(timeline.clips)),
	}
	for clip, index in timeline.clips {
		snapshot.clips[index] = clip
		snapshot.clips[index].name = strings.clone(clip.name)
	}
	return snapshot
}

free :: proc(snapshot: ^Snapshot) {
	for clip in snapshot.clips {
		delete(clip.name)
	}
	delete(snapshot.clips)
	snapshot^ = {}
}

apply :: proc(snapshot: ^Snapshot, timeline: ^model.Timeline) {
	for clip in timeline.clips {
		delete(clip.name)
	}
	delete(timeline.clips)
	timeline.clips = nil
	for clip in snapshot.clips {
		append(&timeline.clips, clip)
	}
	delete(snapshot.clips)
	snapshot^ = {}
}

push :: proc(stack: ^[dynamic]Snapshot, snapshot: Snapshot, limit := MAX_SNAPSHOTS) {
	if limit > 0 && len(stack) >= limit {
		free(&stack[0])
		for index in 0 ..< len(stack) - 1 {
			stack[index] = stack[index + 1]
		}
		pop(stack)
	}
	append(stack, snapshot)
}

clear_all :: proc(stack: ^[dynamic]Snapshot) {
	for &snapshot in stack {
		free(&snapshot)
	}
	delete(stack^)
	stack^ = nil
}
