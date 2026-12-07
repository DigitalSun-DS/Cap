package editor_document

import "core:fmt"

import "../editor_core"
import "../effect"
import "../history"
import "../model"

SUITE_PATH :: "src/editor_document"

NO_SELECTION :: -1

Attribute_Target :: enum u8 {
	None,
	Zoom,
	Clip_Effect,
	Clip_Transition,
	Clip_Camera,
}

Attribute_Key :: struct {
	target: Attribute_Target,
	item:   int,
	param:  int,
}

Attribute_Edit :: struct {
	open: bool,
	key:  Attribute_Key,
}

Document :: struct {
	timeline:       model.Timeline,
	track:          int,
	selected_track: int,
	selected:       int,
	active_clip:    int,
	active_source:  int,
	playhead:       f64,
	zoom_selected:  int,
	dirty:          bool,
	attribute_edit: Attribute_Edit,
	undo:           history.Stack,
	redo:           history.Stack,
	status:         [48]u8,
}

Ports :: struct {
	data:       rawptr,
	pause:      proc(data: rawptr),
	invalidate: proc(data: rawptr),
}

Result :: struct {
	changed: bool,
	empty:   bool,
	message: string,
}

init :: proc(doc: ^Document) {
	doc.timeline = {}
	doc.track = 0
	doc.selected_track = 0
	doc.selected = NO_SELECTION
	doc.active_clip = NO_SELECTION
	doc.active_source = NO_SELECTION
	doc.playhead = 0
	doc.zoom_selected = NO_SELECTION
	doc.dirty = false
	doc.attribute_edit = {}
	doc.undo = history.stack_init()
	doc.redo = history.stack_init()
}

clear :: proc(doc: ^Document) {
	model.timeline_clear(&doc.timeline)
	history.stack_clear(&doc.undo)
	history.stack_clear(&doc.redo)
	init(doc)
}

adopt_timeline :: proc(doc: ^Document, timeline: ^model.Timeline) -> editor_core.Project_Load {
	if timeline == nil || timeline == &doc.timeline {
		return editor_core.project_load(&doc.timeline)
	}
	model.timeline_clear(&doc.timeline)
	history.stack_clear(&doc.undo)
	history.stack_clear(&doc.redo)
	doc.timeline = timeline^
	timeline^ = {}
	load := editor_core.project_load(&doc.timeline)
	doc.track = load.track
	doc.selected_track = load.track
	doc.selected = load.selected
	doc.active_clip = load.active_clip
	doc.active_source = load.active_source
	doc.playhead = load.playhead
	doc.zoom_selected = NO_SELECTION
	doc.attribute_edit = {}
	doc.undo = history.stack_init()
	doc.redo = history.stack_init()
	return load
}

track :: proc(doc: ^Document) -> ^model.Timeline_Track {
	return model.timeline_track(&doc.timeline, doc.track)
}

duration :: proc(doc: ^Document) -> f64 {
	return model.timeline_duration(&doc.timeline)
}

clip_count :: proc(doc: ^Document) -> int {
	return model.timeline_clip_count(&doc.timeline)
}

attribute_target :: proc(doc: ^Document) -> Attribute_Target {
	if index := doc.zoom_selected; index >= 0 && index < len(doc.timeline.zoom_regions) {
		return .Zoom
	}
	if clip, ok := selected_clip(doc); ok {
		switch {
		case model.clip_effect_active(clip^):
			return .Clip_Effect
		case model.clip_transition_active(clip^):
			return .Clip_Transition
		case model.clip_camera_active(clip^):
			return .Clip_Camera
		}
	}
	return .None
}

select_clip :: proc(doc: ^Document, clip: int) {
	doc.selected = clip
	doc.zoom_selected = NO_SELECTION
}

select_zoom :: proc(doc: ^Document, index: int) {
	doc.zoom_selected = index
	doc.selected = NO_SELECTION
}

seek :: proc(doc: ^Document, output: f64) -> f64 {
	doc.playhead = editor_core.clamp_playhead(output, duration(doc))
	return doc.playhead
}

clamp :: proc(doc: ^Document) {
	doc.track = editor_core.clamp_media_track(&doc.timeline, doc.track)
	doc.selected_track = editor_core.clamp_track_index(&doc.timeline, doc.selected_track)
	clamped := editor_core.history_clamp(
		track(doc),
		doc.selected,
		doc.active_clip,
		doc.playhead,
		duration(doc),
	)
	doc.selected = clamped.selected
	doc.active_clip = clamped.active_clip
	doc.playhead = clamped.playhead
	clamp_zoom(doc)
}

push_undo :: proc(doc: ^Document) {
	doc.attribute_edit = {}
	history.push_undo(&doc.undo, &doc.timeline)
}

drop_undo :: proc(doc: ^Document) {
	doc.attribute_edit = {}
	history.stack_drop(&doc.undo)
}

attribute_begin :: proc(doc: ^Document, target: Attribute_Target, item, param: int) {
	key := Attribute_Key{target = target, item = item, param = param}
	if doc.attribute_edit.open && doc.attribute_edit.key == key {
		return
	}
	push_undo(doc)
	doc.attribute_edit = {open = true, key = key}
}

attribute_abort :: proc(doc: ^Document) {
	drop_undo(doc)
}

commit_edit :: proc(doc: ^Document) -> Result {
	return commit_changed(doc, Ports{})
}

split :: proc(doc: ^Document, ports: Ports) -> Result {
	edit_track := track(doc)
	if edit_track != nil && editor_core.track_edit_blocked(edit_track) {
		return {message = editor_core.LOCKED_MESSAGE}
	}
	if editor_core.split_guard(edit_track, doc.playhead) == .Empty {
		return {}
	}
	pause(ports)
	edit_track = track(doc)
	guard := editor_core.split_guard(edit_track, doc.playhead)
	if guard == .Empty {
		return {}
	}
	push_undo(doc)
	if guard == .Outside {
		drop_undo(doc)
		return {message = editor_core.split_message(guard)}
	}
	new_index, ok := model.track_split(edit_track, doc.playhead)
	if !ok {
		drop_undo(doc)
		return {message = editor_core.split_message(.Outside)}
	}
	select_clip(doc, new_index)
	doc.active_clip = new_index
	return commit_changed(doc, ports)
}

delete_selected :: proc(doc: ^Document, ports: Ports) -> Result {
	edit_track := track(doc)
	if edit_track != nil && editor_core.track_edit_blocked(edit_track) {
		return {message = editor_core.LOCKED_MESSAGE}
	}
	track_clips := edit_track == nil ? 0 : len(edit_track.clips)
	guard := editor_core.delete_guard(track_clips, clip_count(doc), doc.selected)
	if guard != .Deleted {
		return {message = editor_core.delete_message(guard)}
	}
	pause(ports)
	push_undo(doc)
	if !model.track_delete(edit_track, doc.selected) {
		drop_undo(doc)
		return {}
	}
	clamped := editor_core.delete_clamp(
		len(edit_track.clips),
		doc.selected,
		doc.playhead,
		duration(doc),
	)
	doc.active_clip = clamped.active_clip
	select_clip(doc, clamped.selected)
	doc.playhead = clamped.playhead
	res := commit_changed(doc, ports)
	res.message = editor_core.delete_message(.Deleted)
	return res
}

set_speed :: proc(doc: ^Document, speed: f64, ports: Ports) -> Result {
	edit_track := track(doc)
	if edit_track != nil && editor_core.track_edit_blocked(edit_track) {
		return {message = editor_core.LOCKED_MESSAGE}
	}
	status := editor_core.speed_change(edit_track, doc.selected, speed)
	if status != .Apply {
		return {message = editor_core.speed_message(status)}
	}
	pause(ports)
	push_undo(doc)
	edit_track.clips[doc.selected].speed = speed
	return commit_changed(doc, ports)
}

undo :: proc(doc: ^Document, ports: Ports) -> Result {
	if editor_core.history_empty(len(doc.undo.items)) {
		return {message = editor_core.history_message(.Undo)}
	}
	pause(ports)
	if !history.undo(&doc.undo, &doc.redo, &doc.timeline) {
		return {message = editor_core.history_message(.Undo)}
	}
	clamp(doc)
	doc.dirty = true
	invalidate(ports)
	return {changed = true, message = "Undo"}
}

redo :: proc(doc: ^Document, ports: Ports) -> Result {
	if editor_core.history_empty(len(doc.redo.items)) {
		return {message = editor_core.history_message(.Redo)}
	}
	pause(ports)
	if !history.redo(&doc.undo, &doc.redo, &doc.timeline) {
		return {message = editor_core.history_message(.Redo)}
	}
	clamp(doc)
	doc.dirty = true
	invalidate(ports)
	return {changed = true, message = "Redo"}
}

add_zoom :: proc(doc: ^Document, ports: Ports) -> Result {
	start, end, ok := editor_core.zoom_add_span(doc.playhead, duration(doc))
	if !ok {
		return {message = "The timeline is too short for a zoom region"}
	}
	pause(ports)
	push_undo(doc)
	index, added := model.timeline_zoom_add(
		&doc.timeline,
		{start = start, end = end, amount = model.DEFAULT_ZOOM_AMOUNT},
	)
	if !added {
		drop_undo(doc)
		return {message = "No room for another zoom region"}
	}
	select_zoom(doc, index)
	res := commit_changed(doc, ports)
	res.message = "Zoom region added"
	return res
}

remove_zoom :: proc(doc: ^Document, ports: Ports) -> Result {
	index := doc.zoom_selected
	if index < 0 || index >= len(doc.timeline.zoom_regions) {
		return {message = "Select a zoom region first"}
	}
	pause(ports)
	push_undo(doc)
	if !model.timeline_zoom_remove(&doc.timeline, index) {
		drop_undo(doc)
		return {}
	}
	select_zoom(doc, min(index, len(doc.timeline.zoom_regions) - 1))
	res := commit_changed(doc, ports)
	res.message = "Zoom region removed"
	return res
}

set_zoom_amount :: proc(doc: ^Document, amount: f64, ports: Ports) -> Result {
	region, ok := selected_region(doc)
	if !ok {
		return {message = "Select a zoom region first"}
	}
	if model.zoom_amount(amount) == region.amount {
		return {}
	}
	attribute_begin(doc, .Zoom, doc.zoom_selected, 0)
	if !model.timeline_zoom_set_amount(&doc.timeline, doc.zoom_selected, amount) {
		attribute_abort(doc)
		return {}
	}
	applied := doc.timeline.zoom_regions[doc.zoom_selected].amount
	res := commit_changed(doc, ports)
	res.message = format_message(doc, "Zoom amount %.1f×", applied)
	return res
}

set_zoom_instant :: proc(doc: ^Document, instant: bool, ports: Ports) -> Result {
	region, ok := selected_region(doc)
	if !ok {
		return {message = "Select a zoom region first"}
	}
	if region.instant == instant {
		return {}
	}
	attribute_begin(doc, .Zoom, doc.zoom_selected, 1)
	if !model.timeline_zoom_set_instant(&doc.timeline, doc.zoom_selected, instant) {
		attribute_abort(doc)
		return {}
	}
	res := commit_changed(doc, ports)
	res.message = instant ? "Zoom is instant" : "Zoom glides"
	return res
}

set_zoom_start :: proc(doc: ^Document, start: f64, ports: Ports) -> Result {
	region, ok := selected_region(doc)
	if !ok {
		return {message = "Select a zoom region first"}
	}
	if start == region.start {
		return {}
	}
	attribute_begin(doc, .Zoom, doc.zoom_selected, 2)
	moved, changed := model.timeline_zoom_set_span(&doc.timeline, doc.zoom_selected, start, region.end)
	if !changed {
		attribute_abort(doc)
		return {}
	}
	select_zoom(doc, moved)
	res := commit_changed(doc, ports)
	res.message = "Zoom span updated"
	return res
}

set_zoom_end :: proc(doc: ^Document, end: f64, ports: Ports) -> Result {
	region, ok := selected_region(doc)
	if !ok {
		return {message = "Select a zoom region first"}
	}
	if end == region.end {
		return {}
	}
	attribute_begin(doc, .Zoom, doc.zoom_selected, 3)
	moved, changed := model.timeline_zoom_set_span(&doc.timeline, doc.zoom_selected, region.start, end)
	if !changed {
		attribute_abort(doc)
		return {}
	}
	select_zoom(doc, moved)
	res := commit_changed(doc, ports)
	res.message = "Zoom span updated"
	return res
}

add_clip_effect :: proc(doc: ^Document, ports: Ports) -> Result {
	return add_clip_slot(doc, .Grade, ports)
}

remove_clip_effect :: proc(doc: ^Document, ports: Ports) -> Result {
	return remove_clip_slot(doc, .Grade, ports)
}

set_clip_effect_param :: proc(doc: ^Document, param: int, value: f32, ports: Ports) -> Result {
	return set_clip_slot_param(doc, .Grade, param, value, ports)
}

add_clip_transition :: proc(doc: ^Document, ports: Ports) -> Result {
	return add_clip_slot(doc, .Transition, ports)
}

remove_clip_transition :: proc(doc: ^Document, ports: Ports) -> Result {
	return remove_clip_slot(doc, .Transition, ports)
}

set_clip_transition_param :: proc(doc: ^Document, param: int, value: f32, ports: Ports) -> Result {
	return set_clip_slot_param(doc, .Transition, param, value, ports)
}

add_clip_camera :: proc(doc: ^Document, ports: Ports) -> Result {
	return add_clip_slot(doc, .Camera, ports)
}

remove_clip_camera :: proc(doc: ^Document, ports: Ports) -> Result {
	return remove_clip_slot(doc, .Camera, ports)
}

set_clip_camera_param :: proc(doc: ^Document, param: int, value: f32, ports: Ports) -> Result {
	return set_clip_slot_param(doc, .Camera, param, value, ports)
}

add_track :: proc(doc: ^Document, kind: model.Track_Kind, ports: Ports) -> Result {
	status := editor_core.track_add_guard(&doc.timeline, kind)
	if status != .Ok {
		return {message = editor_core.track_add_message(status)}
	}
	pause(ports)
	push_undo(doc)
	_ = model.timeline_add_track(&doc.timeline, kind)
	doc.selected_track = len(doc.timeline.tracks) - 1
	res := commit_track_change(doc, ports)
	res.message = format_message(doc, "%s track added", model.track_kind_name(kind))
	return res
}

remove_track :: proc(doc: ^Document, index: int, ports: Ports) -> Result {
	status := editor_core.track_remove_guard(&doc.timeline, index)
	if status != .Ok {
		return {message = editor_core.track_remove_message(status)}
	}
	pause(ports)
	push_undo(doc)
	if !model.timeline_remove_track(&doc.timeline, index) {
		drop_undo(doc)
		return {}
	}
	doc.selected_track = editor_core.track_index_after_remove(
		&doc.timeline,
		index,
		doc.selected_track,
	)
	doc.track = editor_core.track_after_remove(&doc.timeline, index, doc.track)
	doc.selected = NO_SELECTION
	doc.active_clip = NO_SELECTION
	res := commit_track_change(doc, ports)
	res.message = "Track removed"
	return res
}

move_track :: proc(doc: ^Document, from, to: int, ports: Ports) -> Result {
	status := editor_core.track_move_guard(&doc.timeline, from, to)
	if status != .Ok {
		return {message = editor_core.track_move_message(status)}
	}
	pause(ports)
	push_undo(doc)
	if !model.timeline_move_track(&doc.timeline, from, to) {
		drop_undo(doc)
		return {}
	}
	doc.track = editor_core.track_after_move(from, to, doc.track)
	doc.selected_track = editor_core.track_after_move(from, to, doc.selected_track)
	res := commit_track_change(doc, ports)
	res.message = "Track moved"
	return res
}

move_clip :: proc(
	doc: ^Document,
	from_track, from_clip, to_track, to_clip: int,
	ports: Ports,
) -> Result {
	status := editor_core.clip_move_guard(
		&doc.timeline,
		from_track,
		from_clip,
		to_track,
		to_clip,
	)
	if status != .Ok {
		if status == .Unchanged {
			return {}
		}
		return {message = editor_core.clip_move_message(status)}
	}
	pause(ports)
	push_undo(doc)
	if !model.timeline_move_clip(&doc.timeline, from_track, from_clip, to_track, to_clip) {
		drop_undo(doc)
		return {}
	}
	doc.track = to_track
	doc.selected_track = to_track
	select_clip(doc, to_clip)
	doc.active_clip = to_clip
	if clips := doc.timeline.tracks[to_track].clips; to_clip >= 0 && to_clip < len(clips) {
		doc.active_source = clips[to_clip].source
	}
	res := commit_track_change(doc, ports)
	res.message = "Clip moved"
	return res
}

set_track_muted :: proc(doc: ^Document, index: int, ports: Ports) -> Result {
	edit_track := model.timeline_track(&doc.timeline, index)
	if edit_track == nil || edit_track.kind != .Audio {
		return {}
	}
	pause(ports)
	push_undo(doc)
	edit_track.muted = !edit_track.muted
	res := commit_track_change(doc, ports)
	res.message = edit_track.muted ? "Track muted" : "Track unmuted"
	return res
}

set_track_hidden :: proc(doc: ^Document, index: int, ports: Ports) -> Result {
	edit_track := model.timeline_track(&doc.timeline, index)
	if edit_track == nil || edit_track.kind != .Media {
		return {}
	}
	pause(ports)
	push_undo(doc)
	edit_track.hidden = !edit_track.hidden
	res := commit_track_change(doc, ports)
	res.message = edit_track.hidden ? "Track hidden" : "Track shown"
	return res
}

set_track_locked :: proc(doc: ^Document, index: int, ports: Ports) -> Result {
	edit_track := model.timeline_track(&doc.timeline, index)
	if edit_track == nil {
		return {}
	}
	push_undo(doc)
	edit_track.locked = !edit_track.locked
	res := commit_track_change(doc, ports)
	res.message = edit_track.locked ? "Track locked" : "Track unlocked"
	return res
}

cycle_track_gain :: proc(doc: ^Document, index: int, ports: Ports) -> Result {
	edit_track := model.timeline_track(&doc.timeline, index)
	if edit_track == nil || edit_track.kind != .Audio {
		return {}
	}
	pause(ports)
	push_undo(doc)
	edit_track.gain = editor_core.next_gain(edit_track.gain)
	res := commit_track_change(doc, ports)
	res.message = format_message(doc, "Track gain %.2fx", edit_track.gain)
	return res
}

@(private = "file")
clamp_int :: proc(value, low, high: int) -> int {
	if value < low {
		return low
	}
	if value > high {
		return high
	}
	return value
}

@(private = "file")
clamp_zoom :: proc(doc: ^Document) {
	count := len(doc.timeline.zoom_regions)
	if count == 0 {
		doc.zoom_selected = NO_SELECTION
		return
	}
	doc.zoom_selected = clamp_int(doc.zoom_selected, NO_SELECTION, count - 1)
}

@(private = "file")
selected_region :: proc(doc: ^Document) -> (model.Zoom_Region, bool) {
	index := doc.zoom_selected
	if index < 0 || index >= len(doc.timeline.zoom_regions) {
		return {}, false
	}
	return doc.timeline.zoom_regions[index], true
}

@(private = "file")
selected_clip :: proc(doc: ^Document) -> (^model.Timeline_Clip, bool) {
	edit_track := track(doc)
	if edit_track == nil || doc.selected < 0 || doc.selected >= len(edit_track.clips) {
		return nil, false
	}
	return &edit_track.clips[doc.selected], true
}

@(private = "file")
slot_target :: proc(slot: model.Clip_Effect_Slot) -> Attribute_Target {
	switch slot {
	case .Grade:
		return .Clip_Effect
	case .Transition:
		return .Clip_Transition
	case .Camera:
		return .Clip_Camera
	}
	return .None
}

@(private = "file")
slot_name :: proc(slot: model.Clip_Effect_Slot) -> string {
	switch slot {
	case .Grade:
		return "Grade"
	case .Transition:
		return "Transition"
	case .Camera:
		return "Camera"
	}
	return ""
}

@(private = "file")
slot_effect_id :: proc(slot: model.Clip_Effect_Slot) -> effect.Id {
	switch slot {
	case .Grade:
		return .Grade
	case .Transition:
		return .Crossfade
	case .Camera:
		return .Camera
	}
	return .None
}

@(private = "file")
effect_param_count :: proc(id: effect.Id) -> int {
	switch id {
	case .Grade:
		return 3
	case .Crossfade:
		return 1
	case .Camera:
		return 4
	case .None:
	}
	return 0
}

@(private = "file")
add_clip_slot :: proc(doc: ^Document, slot: model.Clip_Effect_Slot, ports: Ports) -> Result {
	edit_track := track(doc)
	if edit_track != nil && editor_core.track_edit_blocked(edit_track) {
		return {message = editor_core.LOCKED_MESSAGE}
	}
	clip, ok := selected_clip(doc)
	if !ok {
		return {message = "Select a clip first"}
	}
	if slot != .Grade {
		if edit_track != nil && edit_track.kind == .Audio {
			return {message = format_message(doc, "%s applies to video clips", slot_name(slot))}
		}
	}
	if model.clip_slot_active(clip^, slot) {
		return {message = "The clip already has an effect"}
	}
	pause(ports)
	push_undo(doc)
	if !model.clip_slot_add(clip, slot, slot_effect_id(slot)) {
		drop_undo(doc)
		return {}
	}
	res := commit_changed(doc, ports)
	res.message = format_message(doc, "%s added", slot_name(slot))
	return res
}

@(private = "file")
remove_clip_slot :: proc(doc: ^Document, slot: model.Clip_Effect_Slot, ports: Ports) -> Result {
	edit_track := track(doc)
	if edit_track != nil && editor_core.track_edit_blocked(edit_track) {
		return {message = editor_core.LOCKED_MESSAGE}
	}
	clip, ok := selected_clip(doc)
	if !ok || !model.clip_slot_active(clip^, slot) {
		return {message = "The clip has no effect"}
	}
	pause(ports)
	push_undo(doc)
	if !model.clip_slot_remove(clip, slot) {
		drop_undo(doc)
		return {}
	}
	res := commit_changed(doc, ports)
	res.message = format_message(doc, "%s removed", slot_name(slot))
	return res
}

@(private = "file")
set_clip_slot_param :: proc(
	doc: ^Document,
	slot: model.Clip_Effect_Slot,
	param: int,
	value: f32,
	ports: Ports,
) -> Result {
	edit_track := track(doc)
	if edit_track != nil && editor_core.track_edit_blocked(edit_track) {
		return {message = editor_core.LOCKED_MESSAGE}
	}
	clip, ok := selected_clip(doc)
	if !ok || !model.clip_slot_active(clip^, slot) {
		return {}
	}
	current := model.clip_slot_get(clip^, slot)
	if param < 0 || param >= effect_param_count(current.id) {
		return {}
	}
	ref := current
	ref.params[param] = value
	resolved, resolves := effect.resolve(ref)
	if !resolves || resolved.params == current.params {
		return {}
	}
	attribute_begin(doc, slot_target(slot), doc.selected, param)
	if !model.clip_slot_set(clip, slot, resolved) {
		attribute_abort(doc)
		return {}
	}
	res := commit_changed(doc, ports)
	res.message = slot == .Grade ? "Effect updated" : format_message(doc, "%s updated", slot_name(slot))
	return res
}

@(private = "file")
pause :: proc(ports: Ports) {
	if ports.pause != nil {
		ports.pause(ports.data)
	}
}

@(private = "file")
invalidate :: proc(ports: Ports) {
	if ports.invalidate != nil {
		ports.invalidate(ports.data)
	}
}

@(private = "file")
format_message :: proc(doc: ^Document, format: string, args: ..any) -> string {
	return fmt.bprintf(doc.status[:], format, ..args)
}

@(private = "file")
commit_changed :: proc(doc: ^Document, ports: Ports) -> Result {
	history.clear_redo(&doc.redo)
	model.timeline_clamp(&doc.timeline)
	had_clip := doc.selected != NO_SELECTION
	commit := editor_core.commit_edit(
		track(doc),
		doc.selected,
		doc.active_clip,
		doc.playhead,
		duration(doc),
	)
	doc.selected = had_clip ? commit.clamp.selected : NO_SELECTION
	doc.active_clip = commit.clamp.active_clip
	doc.playhead = commit.clamp.playhead
	clamp_zoom(doc)
	res := Result{changed = true}
	if clip_count(doc) == 0 {
		res.empty = true
	} else {
		doc.dirty = true
	}
	invalidate(ports)
	return res
}

@(private = "file")
commit_track_change :: proc(doc: ^Document, ports: Ports) -> Result {
	doc.dirty = true
	return commit_changed(doc, ports)
}
