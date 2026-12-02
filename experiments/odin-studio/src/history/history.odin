package history

import "../model"

SUITE_PATH :: "src/history"

MAX_SNAPSHOTS :: 64

Snapshot :: struct {
	timeline: model.Timeline,
}

Stack :: struct {
	items: [dynamic]Snapshot,
	limit: int,
}

take :: proc(timeline: ^model.Timeline) -> Snapshot {
	snapshot: Snapshot
	model.timeline_copy(&snapshot.timeline, timeline)
	return snapshot
}

free :: proc(snapshot: ^Snapshot) {
	model.timeline_clear(&snapshot.timeline)
}

apply :: proc(snapshot: ^Snapshot, timeline: ^model.Timeline) {
	model.timeline_clear(timeline)
	timeline^ = snapshot.timeline
	snapshot.timeline = {}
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
