package editor_state

import "core:math"

import "../model"

HEADER_WIDTH :: f32(144)
RULER_HEIGHT :: f32(24)
TRACK_ROW_MIN :: f32(16)
TRACK_ROW_MAX :: f32(38)
SNAP_PIXELS :: f32(8)
MOVE_SLOP :: f32(3)
HEADER_BUTTON_HEIGHT :: f32(14)
ZOOM_GAP :: f32(4)
LAYOUT_PADDING :: f32(8)

header_button :: f32(18)
header_gain :: f32(36)
header_gap :: f32(3)
header_padding :: f32(5)

Layout :: struct {
	row_top:      f32,
	row_height:   f32,
	header_width: f32,
	zoom_top:     f32,
	zoom_height:  f32,
}

fit_layout :: proc(height: f32, count: int) -> Layout {
	available := max(height - RULER_HEIGHT - ZOOM_GAP - LAYOUT_PADDING, 1)
	row := clamp(available / f32(max(count, 0) + 1), TRACK_ROW_MIN, TRACK_ROW_MAX)
	return {
		row_top = RULER_HEIGHT + row + ZOOM_GAP,
		row_height = row,
		header_width = HEADER_WIDTH,
		zoom_top = RULER_HEIGHT,
		zoom_height = row,
	}
}

track_row_at :: proc(layout: Layout, y: f32, count: int) -> int {
	if count <= 0 || y < layout.row_top {
		return -1
	}
	height := max(layout.row_height, 1)
	row := int((y - layout.row_top) / height)
	if row < 0 || row >= count {
		return -1
	}
	return row
}

Track_Part :: enum u8 {
	None,
	Label,
	Mute,
	Hidden,
	Locked,
	Gain,
}

Header_Zone :: struct {
	x:     f32,
	width: f32,
}

header_zone :: proc(part: Track_Part, kind: model.Track_Kind, layout: Layout) -> Header_Zone {
	right := layout.header_width - header_padding
	locked := Header_Zone{x = right - header_button, width = header_button}
	switch part {
	case .None:
		return {}
	case .Locked:
		return locked
	case .Hidden, .Mute:
		if part == .Hidden && kind != .Media {
			return {}
		}
		if part == .Mute && kind != .Audio {
			return {}
		}
		return {x = locked.x - header_gap - header_button, width = header_button}
	case .Gain:
		if kind != .Audio {
			return {}
		}
		toggle_x := locked.x - header_gap - header_button
		return {x = toggle_x - header_gap - header_gain, width = header_gain}
	case .Label:
		label_right := locked.x - header_gap - header_button
		if kind == .Audio {
			label_right -= header_gap + header_gain
		}
		return {x = 0, width = label_right}
	}
	return {}
}

header_part :: proc(local_x: f32, kind: model.Track_Kind, layout: Layout) -> Track_Part {
	if local_x < 0 || local_x > layout.header_width {
		return .None
	}
	parts := [5]Track_Part{.Label, .Hidden, .Mute, .Gain, .Locked}
	for part in parts {
		zone := header_zone(part, kind, layout)
		if zone.width > 0 && local_x >= zone.x && local_x < zone.x + zone.width {
			return part
		}
	}
	return .None
}

header_button_band :: proc(local_y, row_height: f32) -> bool {
	top := (max(row_height, 1) - HEADER_BUTTON_HEIGHT) * 0.5
	return local_y >= top && local_y <= top + HEADER_BUTTON_HEIGHT
}

Surface :: enum u8 {
	None,
	Ruler,
	Zoom,
	Header,
	Track,
}

Surface_Hit :: struct {
	surface: Surface,
	track:   int,
	clip:    int,
	edge:    int,
	part:    Track_Part,
	region:  int,
}

surface_hit :: proc(
	timeline: ^model.Timeline,
	layout: Layout,
	view: View,
	x, y, width: f32,
) -> Surface_Hit {
	miss := Surface_Hit{surface = .None, track = -1, clip = -1, region = -1}
	if timeline == nil || len(timeline.tracks) == 0 || width <= 0 || x < 0 || x > width {
		return miss
	}
	if y < layout.zoom_top {
		return {surface = .Ruler, track = -1, clip = -1, region = -1}
	}
	if y < layout.row_top {
		region_hit := zoom_hit(timeline, view, x - layout.header_width, width - layout.header_width)
		return {
			surface = .Zoom,
			track = -1,
			clip = -1,
			edge = region_hit.edge,
			region = region_hit.index,
		}
	}
	row := track_row_at(layout, y, len(timeline.tracks))
	if row < 0 {
		return miss
	}
	track := model.timeline_track(timeline, row)
	if x < layout.header_width {
		part := header_part(x, track.kind, layout)
		row_top := layout.row_top + f32(row) * layout.row_height
		if part != .Label && !header_button_band(y - row_top, layout.row_height) {
			part = .Label
		}
		return {
			surface = .Header,
			track = row,
			clip = -1,
			part = part,
			region = -1,
		}
	}
	clip_hit := hit(track, view, x - layout.header_width, width - layout.header_width)
	return {
		surface = .Track,
		track = row,
		clip = clip_hit.index,
		edge = clip_hit.edge,
		region = -1,
	}
}

Snap :: struct {
	time: f64,
	hit:  bool,
}

snap_consider :: proc(
	candidate, target, threshold: f64,
	best: ^f64,
	best_delta: ^f64,
	hit: ^bool,
) {
	delta := abs(target - candidate)
	if delta > threshold || delta >= best_delta^ {
		return
	}
	best^ = target
	best_delta^ = delta
	hit^ = true
}

snap_time :: proc(
	timeline: ^model.Timeline,
	view: View,
	width: f32,
	candidate, playhead: f64,
	ignore_track, ignore_clip: int,
) -> Snap {
	threshold := view.seconds * f64(SNAP_PIXELS) / f64(max(width - TIMELINE_INSET * 2, 1))
	best := candidate
	best_delta := math.INF_F64
	hit := false
	snap_consider(candidate, 0, threshold, &best, &best_delta, &hit)
	snap_consider(candidate, playhead, threshold, &best, &best_delta, &hit)
	if timeline != nil {
		for &track, track_index in timeline.tracks {
			start := 0.0
			for clip, clip_index in track.clips {
				duration := model.clip_duration(clip)
				if track_index != ignore_track || clip_index != ignore_clip {
					snap_consider(candidate, start, threshold, &best, &best_delta, &hit)
					snap_consider(candidate, start + duration, threshold, &best, &best_delta, &hit)
				}
				start += duration
			}
		}
	}
	return {time = best, hit = hit}
}

clamp_timeline_height :: proc(saved, default_height, min_height, max_height: int) -> int {
	height := saved
	if height <= 0 {
		height = default_height
	}
	return clamp(height, min_height, max(max_height, min_height))
}

drop_slot :: proc(track: ^model.Timeline_Track, time: f64) -> int {
	if track == nil {
		return 0
	}
	slot := 0
	start := 0.0
	for clip in track.clips {
		duration := model.clip_duration(clip)
		if start + duration * 0.5 < time {
			slot += 1
		}
		start += duration
	}
	return slot
}

Move_Session :: struct {
	active:       bool,
	track:        int,
	clip:         int,
	origin_x:     f32,
	origin_time:  f64,
	time:         f64,
	target_track: int,
	slot:         int,
	moved:        bool,
}

move_begin :: proc(track, clip: int, x, time: f64) -> Move_Session {
	return {
		active = true,
		track = track,
		clip = clip,
		origin_x = f32(x),
		origin_time = time,
		time = time,
		target_track = track,
		slot = clip,
	}
}

move_update :: proc(
	session: ^Move_Session,
	timeline: ^model.Timeline,
	layout: Layout,
	view: View,
	x, y, width: f32,
	playhead: f64,
) -> bool {
	if session == nil || !session.active || timeline == nil {
		return false
	}
	source := model.timeline_track(timeline, session.track)
	if source == nil {
		return false
	}
	previous_track := session.target_track
	previous_slot := session.slot
	previous_time := session.time
	row := track_row_at(layout, y, len(timeline.tracks))
	if row >= 0 {
		row_track := model.timeline_track(timeline, row)
		if row_track != nil && row_track.kind == source.kind && !row_track.locked {
			session.target_track = row
		}
	}
	region := width - layout.header_width
	drop_time := time_at(view, x - layout.header_width, region)
	snapped := snap_time(timeline, view, region, drop_time, playhead, session.track, session.clip)
	session.time = snapped.time
	target := model.timeline_track(timeline, session.target_track)
	session.slot = drop_slot(target, snapped.time)
	changed := session.target_track != previous_track ||
		session.slot != previous_slot ||
		snapped.time != previous_time
	moved_x := abs(f64(x) - f64(session.origin_x)) > f64(MOVE_SLOP)
	if !session.moved && (moved_x || session.target_track != session.track) {
		session.moved = true
		changed = true
	}
	return changed
}

move_destination :: proc(session: Move_Session) -> (to_track, to_clip: int) {
	to_track = session.target_track
	to_clip = session.slot
	if to_track == session.track && to_clip > session.clip {
		to_clip -= 1
	}
	return
}

Move_Outcome :: enum u8 {
	None,
	Click,
	Commit,
}

drag_outcome :: proc(active, moved: bool) -> Move_Outcome {
	if !active {
		return .None
	}
	if moved {
		return .Commit
	}
	return .Click
}

move_end :: proc(session: ^Move_Session) -> Move_Outcome {
	if session == nil {
		return .None
	}
	outcome := drag_outcome(session.active, session.moved)
	session^ = {}
	return outcome
}

Track_Drag_Session :: struct {
	active:  bool,
	from:    int,
	target:  int,
	press_y: f32,
	moved:   bool,
}

track_drag_begin :: proc(index: int, y: f32) -> Track_Drag_Session {
	return {active = true, from = index, target = index, press_y = y}
}

track_drag_update :: proc(
	session: ^Track_Drag_Session,
	layout: Layout,
	y: f32,
	count: int,
) -> bool {
	if session == nil || !session.active || count <= 0 {
		return false
	}
	height := max(layout.row_height, 1)
	row := clamp(int((y - layout.row_top) / height), 0, count - 1)
	changed := false
	if row != session.target {
		session.target = row
		changed = true
	}
	if !session.moved && (session.target != session.from || abs(y - session.press_y) > MOVE_SLOP) {
		session.moved = true
		changed = true
	}
	return changed
}

track_drag_end :: proc(session: ^Track_Drag_Session) -> Move_Outcome {
	if session == nil {
		return .None
	}
	outcome := drag_outcome(session.active, session.moved)
	session^ = {}
	return outcome
}
