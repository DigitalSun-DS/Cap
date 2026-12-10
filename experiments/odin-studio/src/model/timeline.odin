package model

import "core:encoding/json"
import "core:fmt"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"

import "../cursor"
import "../effect"
import "../jsonfile"

SUITE_PATH :: "src/model"

MIN_CLIP_SECONDS :: 0.1
MIN_ZOOM_SECONDS :: 0.1
MIN_ZOOM_AMOUNT :: 1
MAX_ZOOM_AMOUNT :: 5
DEFAULT_ZOOM_AMOUNT :: 2
MAX_ZOOM_REGIONS :: 256
PROJECT_VERSION :: 5
MAX_MEDIA_TRACKS :: 8
MAX_AUDIO_TRACKS :: 12

Track_Kind :: enum u8 {
	Media,
	Audio,
}

Audio_State :: enum u8 {
	Unknown,
	Present,
	Absent,
}

audio_state_name :: proc(state: Audio_State) -> string {
	switch state {
	case .Present:
		return "present"
	case .Absent:
		return "absent"
	case .Unknown:
	}
	return ""
}

audio_state_from_probe :: proc(has_audio: bool) -> Audio_State {
	return has_audio ? .Present : .Absent
}

audio_state_from_project :: proc(has_audio: bool, state_name: string) -> Audio_State {
	switch state_name {
	case "present":
		return .Present
	case "absent":
		return .Absent
	}
	return has_audio ? .Present : .Unknown
}

Timeline_Audio_Track :: struct {
	path:     string,
	duration: f64,
	start:    f64,
	gain:     f32,
}

Timeline_Source :: struct {
	path:        string,
	name:        string,
	duration:    f64,
	width:       int,
	height:      int,
	fps:         int,
	audio_state: Audio_State,
	mic:         Timeline_Audio_Track,
	system:      Timeline_Audio_Track,
	cursor:      cursor.Track,
	proxy_path:  string,
	proxy_w:     int,
	proxy_h:     int,
}

Timeline_Clip :: struct {
	source:     int,
	source_in:  f64,
	source_out: f64,
	speed:      f64,
	name:       string,
	transition: effect.Ref,
	camera:     effect.Ref,
	effect:     effect.Ref,
}

Timeline_Track :: struct {
	name:   string,
	kind:   Track_Kind,
	clips:  [dynamic]Timeline_Clip,
	muted:  bool,
	hidden: bool,
	locked: bool,
	gain:   f32,
}

Zoom_Region :: struct {
	start:   f64  `json:"start"`,
	end:     f64  `json:"end"`,
	amount:  f64  `json:"amount"`,
	instant: bool `json:"instant,omitempty"`,
}

Timeline :: struct {
	sources:      [dynamic]Timeline_Source,
	tracks:       [dynamic]Timeline_Track,
	zoom_regions: [dynamic]Zoom_Region,
}

Error_Code :: enum u8 {
	Source_Path,
	Source_Info,
	Source_Duplicate,
	No_Media_Track,
	No_Clips,
	Media_Track_Limit,
	Audio_Track_Limit,
	Clip_Source,
	Clip_Range,
	Clip_Speed,
	Clip_Effect,
	Track_Gain,
	Zoom_Limit,
	Zoom_Range,
	Zoom_Amount,
}

Timeline_Error :: struct {
	code:  Error_Code,
	track: int,
	item:  int,
}

clip_source_span :: proc(clip: Timeline_Clip) -> f64 {
	return max(clip.source_out - clip.source_in, 0)
}

normalize_speed :: proc(speed: f64) -> f64 {
	if math.is_nan(speed) || math.is_inf(speed) || speed < 0.01 {
		return 1
	}
	return speed
}

clip_speed :: proc(clip: Timeline_Clip) -> f64 {
	return normalize_speed(clip.speed)
}

clip_duration :: proc(clip: Timeline_Clip) -> f64 {
	return clip_source_span(clip) / clip_speed(clip)
}

track_duration :: proc(track: ^Timeline_Track) -> f64 {
	if track == nil {
		return 0
	}
	total := 0.0
	for clip in track.clips {
		total += clip_duration(clip)
	}
	return total
}

timeline_duration :: proc(timeline: ^Timeline) -> f64 {
	if timeline == nil {
		return 0
	}
	total := 0.0
	for &track in timeline.tracks {
		if track.kind != .Media {
			continue
		}
		total = max(total, track_duration(&track))
	}
	return total
}

track_clip_start :: proc(track: ^Timeline_Track, index: int) -> f64 {
	if track == nil {
		return 0
	}
	start := 0.0
	for i in 0 ..< min(index, len(track.clips)) {
		start += clip_duration(track.clips[i])
	}
	return start
}

track_clip_end :: proc(track: ^Timeline_Track, index: int) -> f64 {
	if track == nil || index < 0 || index >= len(track.clips) {
		return 0
	}
	return track_clip_start(track, index) + clip_duration(track.clips[index])
}

track_at :: proc(track: ^Timeline_Track, output: f64) -> (index: int, source_time: f64) {
	if track == nil || len(track.clips) == 0 {
		return -1, 0
	}
	remaining := max(output, 0)
	for clip, i in track.clips {
		duration := clip_duration(clip)
		if remaining < duration {
			source_time = clip.source_in + remaining * clip_speed(clip)
			return i, clamp(source_time, clip.source_in, clip.source_out)
		}
		remaining -= duration
	}
	return -1, 0
}

track_at_clamped :: proc(track: ^Timeline_Track, output: f64) -> (index: int, source_time: f64) {
	index, source_time = track_at(track, output)
	if index >= 0 || track == nil || len(track.clips) == 0 {
		return index, source_time
	}
	last := len(track.clips) - 1
	return last, track.clips[last].source_out
}

timeline_add_source :: proc(
	timeline: ^Timeline,
	path: string,
	duration, width, height: f64,
	fps: int = 0,
	audio: Audio_State = .Unknown,
) -> int {
	for source, i in timeline.sources {
		if strings.equal_fold(source.path, path) {
			return i
		}
	}
	append(
		&timeline.sources,
		Timeline_Source {
			path = strings.clone(path),
			name = strings.clone(filepath.base(path)),
			duration = max(duration, 0),
			width = int(width),
			height = int(height),
			fps = fps,
			audio_state = audio,
		},
	)
	return len(timeline.sources) - 1
}

track_kind_name :: proc(kind: Track_Kind) -> string {
	switch kind {
	case .Media:
		return "Video"
	case .Audio:
		return "Audio"
	}
	return "Track"
}

timeline_add_track :: proc(timeline: ^Timeline, kind: Track_Kind, name: string = "") -> int {
	label := name
	owned := false
	if label == "" {
		count := 0
		for &track in timeline.tracks {
			if track.kind == kind {
				count += 1
			}
		}
		label = fmt.aprintf("%s %d", track_kind_name(kind), count + 1)
		owned = true
	}
	append(
		&timeline.tracks,
		Timeline_Track {
			name = owned ? label : strings.clone(label),
			kind = kind,
			gain = 1,
		},
	)
	return len(timeline.tracks) - 1
}

timeline_ensure_media_track :: proc(timeline: ^Timeline) -> int {
	for &track, index in timeline.tracks {
		if track.kind == .Media {
			return index
		}
	}
	return timeline_add_track(timeline, .Media)
}

timeline_track :: proc(timeline: ^Timeline, index: int) -> ^Timeline_Track {
	if timeline == nil || index < 0 || index >= len(timeline.tracks) {
		return nil
	}
	return &timeline.tracks[index]
}

timeline_media_track :: proc(timeline: ^Timeline) -> int {
	if timeline == nil {
		return -1
	}
	for &track, index in timeline.tracks {
		if track.kind == .Media {
			return index
		}
	}
	return -1
}

timeline_media_clips :: proc(timeline: ^Timeline) -> []Timeline_Clip {
	track := timeline_track(timeline, timeline_media_track(timeline))
	if track == nil {
		return nil
	}
	return track.clips[:]
}

timeline_clip_count :: proc(timeline: ^Timeline) -> int {
	if timeline == nil {
		return 0
	}
	total := 0
	for &track in timeline.tracks {
		total += len(track.clips)
	}
	return total
}

track_add_clip :: proc(
	track: ^Timeline_Track,
	source: int,
	source_in, source_out, speed: f64,
	name: string = "",
) -> int {
	append(
		&track.clips,
		Timeline_Clip {
			source = source,
			source_in = max(source_in, 0),
			source_out = max(source_out, 0),
			speed = normalize_speed(speed),
			name = strings.clone(name),
		},
	)
	return len(track.clips) - 1
}

track_clamp :: proc(track: ^Timeline_Track, sources: []Timeline_Source) {
	if track == nil {
		return
	}
	for &clip in track.clips {
		if clip.source < 0 || clip.source >= len(sources) {
			clip.source = 0
		}
		source_duration := 0.0
		if len(sources) > 0 {
			source_duration = sources[clip.source].duration
		}
		clip.speed = normalize_speed(clip.speed)
		minimum := MIN_CLIP_SECONDS * clip.speed
		if source_duration > 0 {
			clip.source_in = clamp(clip.source_in, 0, source_duration)
			clip.source_out = clamp(clip.source_out, clip.source_in, source_duration)
			if clip_source_span(clip) < minimum {
				if source_duration - clip.source_in >= minimum {
					clip.source_out = clip.source_in + minimum
				} else {
					clip.source_in = max(source_duration - minimum, 0)
					clip.source_out = source_duration
				}
			}
		}
	}
	if track.kind == .Audio {
		track.gain = clamp(track.gain, 0, 4)
	}
}

timeline_clamp :: proc(timeline: ^Timeline) {
	if timeline == nil {
		return
	}
	for &track in timeline.tracks {
		track_clamp(&track, timeline.sources[:])
	}
	duration := timeline_duration(timeline)
	if duration <= 0 {
		resize(&timeline.zoom_regions, 0)
		return
	}
	kept := 0
	for region in timeline.zoom_regions {
		clamped, ok := zoom_region_clamp(region, duration)
		if !ok {
			continue
		}
		timeline.zoom_regions[kept] = clamped
		kept += 1
	}
	resize(&timeline.zoom_regions, kept)
	slice.sort_by(timeline.zoom_regions[:], zoom_region_compare)
	if len(timeline.zoom_regions) > MAX_ZOOM_REGIONS {
		resize(&timeline.zoom_regions, MAX_ZOOM_REGIONS)
	}
	kept = 0
	for region in timeline.zoom_regions {
		normalized := region
		if kept > 0 {
			normalized.start = max(normalized.start, timeline.zoom_regions[kept - 1].end)
		}
		if normalized.end - normalized.start < MIN_ZOOM_SECONDS - 1e-9 {
			continue
		}
		timeline.zoom_regions[kept] = normalized
		kept += 1
	}
	resize(&timeline.zoom_regions, kept)
}

timeline_bad_number :: proc(value: f64) -> bool {
	return math.is_nan(value) || math.is_inf(value)
}

timeline_problem :: proc(code: Error_Code, track: int = -1, item: int = -1) -> Timeline_Error {
	return Timeline_Error{code = code, track = track, item = item}
}

timeline_source_invalid :: proc(duration: f64, width, height, fps: int) -> bool {
	return timeline_bad_number(duration) || duration < 0 || width < 0 || height < 0 || fps < 0
}

timeline_clip_source_invalid :: proc(source, source_count: int) -> bool {
	return source < 0 || source >= source_count
}

timeline_clip_speed_invalid :: proc(speed: f64) -> bool {
	return timeline_bad_number(speed) || speed < 0.01
}

Clip_Effect_Slot :: enum u8 {
	Grade,
	Transition,
	Camera,
}

clip_slot_accepts :: proc(slot: Clip_Effect_Slot, id: effect.Id) -> bool {
	switch slot {
	case .Grade:
		return id == .Grade
	case .Transition:
		return id == .Crossfade
	case .Camera:
		return id == .Camera
	}
	return false
}

clip_slot_invalid :: proc(slot: Clip_Effect_Slot, ref: effect.Ref) -> bool {
	if ref.id == .None {
		return false
	}
	return !clip_slot_accepts(slot, ref.id) || !effect.supported(ref.id, ref.version)
}

timeline_clip_range_invalid :: proc(source_in, source_out, source_duration: f64) -> bool {
	if timeline_bad_number(source_in) ||
	   timeline_bad_number(source_out) ||
	   source_in < 0 ||
	   source_out <= source_in {
		return true
	}
	return source_duration > 0 && source_out > source_duration + 1e-6
}

timeline_gain_invalid :: proc(gain: f32) -> bool {
	return timeline_bad_number(f64(gain)) || gain < 0 || gain > 4
}

timeline_validate :: proc(timeline: ^Timeline) -> [dynamic]Timeline_Error {
	problems: [dynamic]Timeline_Error
	if timeline == nil {
		append(&problems, timeline_problem(.No_Media_Track))
		return problems
	}
	for source, source_index in timeline.sources {
		if source.path == "" {
			append(&problems, timeline_problem(.Source_Path, item = source_index))
		}
		if timeline_source_invalid(source.duration, source.width, source.height, source.fps) {
			append(&problems, timeline_problem(.Source_Info, item = source_index))
		}
	}

	media_count := 0
	audio_count := 0
	for &track in timeline.tracks {
		switch track.kind {
		case .Media:
			media_count += 1
		case .Audio:
			audio_count += 1
		}
	}
	if media_count > MAX_MEDIA_TRACKS {
		append(&problems, timeline_problem(.Media_Track_Limit))
	}
	if audio_count > MAX_AUDIO_TRACKS {
		append(&problems, timeline_problem(.Audio_Track_Limit))
	}
	if media_count == 0 {
		append(&problems, timeline_problem(.No_Media_Track))
	}
	if timeline_clip_count(timeline) == 0 {
		append(&problems, timeline_problem(.No_Clips))
	}

	for &track, track_index in timeline.tracks {
		if timeline_gain_invalid(track.gain) {
			append(&problems, timeline_problem(.Track_Gain, track = track_index))
		}
		for clip, clip_index in track.clips {
			source_valid := !timeline_clip_source_invalid(clip.source, len(timeline.sources))
			if !source_valid {
				append(&problems, timeline_problem(.Clip_Source, track_index, clip_index))
			}
			if timeline_clip_speed_invalid(clip.speed) {
				append(&problems, timeline_problem(.Clip_Speed, track_index, clip_index))
			}
			if clip_slot_invalid(.Grade, clip.effect) ||
			   clip_slot_invalid(.Transition, clip.transition) ||
			   clip_slot_invalid(.Camera, clip.camera) {
				append(&problems, timeline_problem(.Clip_Effect, track_index, clip_index))
			}
			source_duration := 0.0
			if source_valid {
				source_duration = timeline.sources[clip.source].duration
			}
			if timeline_clip_range_invalid(clip.source_in, clip.source_out, source_duration) {
				append(&problems, timeline_problem(.Clip_Range, track_index, clip_index))
			}
		}
	}

	if len(timeline.zoom_regions) > MAX_ZOOM_REGIONS {
		append(&problems, timeline_problem(.Zoom_Limit))
	}
	duration := timeline_duration(timeline)
	for region, region_index in timeline.zoom_regions {
		range_bad :=
			timeline_bad_number(region.start) ||
			timeline_bad_number(region.end) ||
			region.start < 0 ||
			region.end <= region.start ||
			region.end - region.start < MIN_ZOOM_SECONDS - 1e-9 ||
			(duration > 0 && region.end > duration + 1e-6)
		amount_bad :=
			timeline_bad_number(region.amount) ||
			region.amount < MIN_ZOOM_AMOUNT ||
			region.amount > MAX_ZOOM_AMOUNT
		if range_bad {
			append(&problems, timeline_problem(.Zoom_Range, item = region_index))
		} else if amount_bad {
			append(&problems, timeline_problem(.Zoom_Amount, item = region_index))
		}
	}
	return problems
}

file_clip_problems :: proc(
	problems: ^[dynamic]Timeline_Error,
	file: ^Project_File,
	source_count, track_index, clip_index: int,
	clip: Project_Clip,
) {
	source_valid := !timeline_clip_source_invalid(clip.recordingSegment, source_count)
	if !source_valid {
		append(problems, timeline_problem(.Clip_Source, track_index, clip_index))
	}
	if timeline_clip_speed_invalid(clip.timescale) {
		append(problems, timeline_problem(.Clip_Speed, track_index, clip_index))
	}
	source_duration := 0.0
	if source_valid {
		source_duration = file.sources[clip.recordingSegment].duration
	}
	if timeline_clip_range_invalid(clip.start, clip.end, source_duration) {
		append(problems, timeline_problem(.Clip_Range, track_index, clip_index))
	}
}

project_validate_file :: proc(file: ^Project_File) -> [dynamic]Timeline_Error {
	problems: [dynamic]Timeline_Error
	if file == nil {
		append(&problems, timeline_problem(.No_Media_Track))
		return problems
	}
	for source, source_index in file.sources {
		if source.path == "" {
			append(&problems, timeline_problem(.Source_Path, item = source_index))
		}
		if timeline_source_invalid(source.duration, source.width, source.height, source.fps) {
			append(&problems, timeline_problem(.Source_Info, item = source_index))
		}
	}
	for first, first_index in file.sources {
		if first.path == "" {
			continue
		}
		for second, second_index in file.sources {
			if second_index <= first_index || second.path == "" {
				continue
			}
			if strings.equal_fold(first.path, second.path) {
				append(&problems, timeline_problem(.Source_Duplicate, first_index, second_index))
			}
		}
	}

	media_count := 0
	audio_count := 0
	for track in file.tracks {
		kind, kind_ok := project_parse_kind(track.kind)
		if !kind_ok {
			continue
		}
		switch kind {
		case .Media:
			media_count += 1
		case .Audio:
			audio_count += 1
		}
	}
	if len(file.tracks) == 0 && len(file.clips) > 0 {
		media_count += 1
	}
	if media_count > MAX_MEDIA_TRACKS {
		append(&problems, timeline_problem(.Media_Track_Limit))
	}
	if audio_count > MAX_AUDIO_TRACKS {
		append(&problems, timeline_problem(.Audio_Track_Limit))
	}
	if media_count == 0 {
		append(&problems, timeline_problem(.No_Media_Track))
	}

	clip_total := 0
	for track in file.tracks {
		clip_total += len(track.clips)
	}
	if len(file.tracks) == 0 {
		clip_total += len(file.clips)
	}
	if clip_total == 0 {
		append(&problems, timeline_problem(.No_Clips))
	}

	for track, track_index in file.tracks {
		if timeline_gain_invalid(track.gain) {
			append(&problems, timeline_problem(.Track_Gain, track = track_index))
		}
	}
	source_count := len(file.sources)
	for track, track_index in file.tracks {
		for clip, clip_index in track.clips {
			file_clip_problems(&problems, file, source_count, track_index, clip_index, clip)
		}
	}
	if len(file.tracks) == 0 {
		for clip, clip_index in file.clips {
			file_clip_problems(&problems, file, source_count, 0, clip_index, clip)
		}
	}
	return problems
}

timeline_error_text :: proc(err: Timeline_Error) -> string {
	switch err.code {
	case .Source_Path:
		return fmt.tprintf("source %d has no path", err.item)
	case .Source_Info:
		return fmt.tprintf("source %d has invalid metadata", err.item)
	case .Source_Duplicate:
		return fmt.tprintf("sources %d and %d use the same path", err.track, err.item)
	case .No_Media_Track:
		return fmt.tprintf("the timeline has no video track")
	case .No_Clips:
		return fmt.tprintf("the timeline has no clips")
	case .Media_Track_Limit:
		return fmt.tprintf("the timeline has too many video tracks (max %d)", MAX_MEDIA_TRACKS)
	case .Audio_Track_Limit:
		return fmt.tprintf("the timeline has too many audio tracks (max %d)", MAX_AUDIO_TRACKS)
	case .Clip_Source:
		return fmt.tprintf("track %d clip %d references an invalid source", err.track, err.item)
	case .Clip_Range:
		return fmt.tprintf("track %d clip %d has an invalid source range", err.track, err.item)
	case .Clip_Speed:
		return fmt.tprintf("track %d clip %d has an invalid speed", err.track, err.item)
	case .Clip_Effect:
		return fmt.tprintf("track %d clip %d has an unsupported effect", err.track, err.item)
	case .Track_Gain:
		return fmt.tprintf("track %d has an invalid gain", err.track)
	case .Zoom_Limit:
		return fmt.tprintf("the timeline has too many zoom regions (max %d)", MAX_ZOOM_REGIONS)
	case .Zoom_Range:
		return fmt.tprintf("zoom region %d has an invalid span", err.item)
	case .Zoom_Amount:
		return fmt.tprintf("zoom region %d has an invalid amount", err.item)
	}
	return fmt.tprintf("the timeline is invalid")
}

zoom_region_compare :: proc(a, b: Zoom_Region) -> bool {
	if a.start != b.start {
		return a.start < b.start
	}
	if a.end != b.end {
		return a.end < b.end
	}
	if a.amount != b.amount {
		return a.amount < b.amount
	}
	return a.instant && !b.instant
}

zoom_amount :: proc(amount: f64) -> f64 {
	value := amount
	if math.is_nan(value) || math.is_inf(value) || value <= 0 {
		value = DEFAULT_ZOOM_AMOUNT
	}
	return clamp(value, MIN_ZOOM_AMOUNT, MAX_ZOOM_AMOUNT)
}

zoom_region_clamp :: proc(region: Zoom_Region, duration: f64) -> (Zoom_Region, bool) {
	if math.is_nan(region.start) || math.is_inf(region.start) ||
	   math.is_nan(region.end) || math.is_inf(region.end) {
		return {}, false
	}
	start := max(region.start, 0)
	end := max(region.end, start + MIN_ZOOM_SECONDS)
	amount := zoom_amount(region.amount)
	if duration > 0 {
		start = min(start, max(duration - MIN_ZOOM_SECONDS, 0))
		end = min(end, duration)
		if end - start < MIN_ZOOM_SECONDS - 1e-9 {
			return {}, false
		}
	}
	return Zoom_Region{start = start, end = end, amount = amount, instant = region.instant}, true
}

timeline_zoom_fit :: proc(
	timeline: ^Timeline,
	desired: Zoom_Region,
	ignore_index: int,
) -> (Zoom_Region, bool) {
	if timeline == nil {
		return {}, false
	}
	duration := timeline_duration(timeline)
	if duration <= 0 {
		return {}, false
	}
	clamped, valid := zoom_region_clamp(desired, duration)
	if !valid {
		return {}, false
	}
	prev_end := 0.0
	next_start := duration
	inside_start := -1.0
	inside_end := -1.0
	for region, index in timeline.zoom_regions {
		if index == ignore_index ||
		   timeline_bad_number(region.start) ||
		   timeline_bad_number(region.end) {
			continue
		}
		switch {
		case region.end <= clamped.start:
			prev_end = max(prev_end, region.end)
		case region.start <= clamped.start:
			inside_start = max(inside_start, region.start)
			inside_end = max(inside_end, region.end)
		case:
			next_start = min(next_start, region.start)
		}
	}
	gap_start := prev_end
	gap_end := next_start
	if inside_start >= 0 {
		if clamped.start - inside_start <= inside_end - clamped.start {
			gap_end = inside_start
			if gap_end - gap_start < MIN_ZOOM_SECONDS - 1e-9 {
				gap_start = inside_end
				gap_end = next_start
			}
		} else {
			gap_start = inside_end
			if gap_end - gap_start < MIN_ZOOM_SECONDS - 1e-9 {
				gap_start = prev_end
				gap_end = inside_start
			}
		}
	}
	if gap_end - gap_start < MIN_ZOOM_SECONDS - 1e-9 {
		return {}, false
	}
	start := clamp(clamped.start, gap_start, gap_end)
	end := clamp(clamped.end, start, gap_end)
	if end - start < MIN_ZOOM_SECONDS - 1e-9 {
		start = clamp(start, gap_start, gap_end - MIN_ZOOM_SECONDS)
		end = start + MIN_ZOOM_SECONDS
	}
	return Zoom_Region{start = start, end = end, amount = clamped.amount, instant = clamped.instant}, true
}

timeline_zoom_add :: proc(timeline: ^Timeline, region: Zoom_Region) -> (index: int, ok: bool) {
	if timeline == nil || len(timeline.zoom_regions) >= MAX_ZOOM_REGIONS {
		return -1, false
	}
	fitted, valid := timeline_zoom_fit(timeline, region, -1)
	if !valid {
		return -1, false
	}
	index = len(timeline.zoom_regions)
	for candidate, candidate_index in timeline.zoom_regions {
		if candidate.start > fitted.start {
			index = candidate_index
			break
		}
	}
	append(&timeline.zoom_regions, Zoom_Region{})
	for position := len(timeline.zoom_regions) - 1; position > index; position -= 1 {
		timeline.zoom_regions[position] = timeline.zoom_regions[position - 1]
	}
	timeline.zoom_regions[index] = fitted
	return index, true
}

timeline_zoom_remove :: proc(timeline: ^Timeline, index: int) -> bool {
	if timeline == nil || index < 0 || index >= len(timeline.zoom_regions) {
		return false
	}
	ordered_remove(&timeline.zoom_regions, index)
	return true
}

timeline_zoom_set_span :: proc(timeline: ^Timeline, index: int, start, end: f64) -> (moved: int, ok: bool) {
	if timeline == nil || index < 0 || index >= len(timeline.zoom_regions) {
		return -1, false
	}
	region := timeline.zoom_regions[index]
	fitted, valid := timeline_zoom_fit(
		timeline,
		Zoom_Region{start = start, end = end, amount = region.amount, instant = region.instant},
		index,
	)
	if !valid {
		return -1, false
	}
	moved = 0
	for candidate, candidate_index in timeline.zoom_regions {
		if candidate_index == index {
			continue
		}
		if zoom_region_compare(candidate, fitted) ||
		   (!zoom_region_compare(fitted, candidate) && candidate_index < index) {
			moved += 1
		}
	}
	timeline.zoom_regions[index] = fitted
	slice.stable_sort_by(timeline.zoom_regions[:], zoom_region_compare)
	return moved, true
}

timeline_zoom_set_amount :: proc(timeline: ^Timeline, index: int, amount: f64) -> bool {
	if timeline == nil || index < 0 || index >= len(timeline.zoom_regions) {
		return false
	}
	clamped := zoom_amount(amount)
	if clamped == timeline.zoom_regions[index].amount {
		return false
	}
	timeline.zoom_regions[index].amount = clamped
	return true
}

timeline_zoom_set_instant :: proc(timeline: ^Timeline, index: int, instant: bool) -> bool {
	if timeline == nil || index < 0 || index >= len(timeline.zoom_regions) {
		return false
	}
	if timeline.zoom_regions[index].instant == instant {
		return false
	}
	timeline.zoom_regions[index].instant = instant
	return true
}

timeline_can_remove_track :: proc(timeline: ^Timeline, index: int) -> bool {
	if timeline == nil || index < 0 || index >= len(timeline.tracks) {
		return false
	}
	if timeline.tracks[index].kind != .Media {
		return true
	}
	media_count := 0
	for &track in timeline.tracks {
		if track.kind == .Media {
			media_count += 1
		}
	}
	return media_count > 1
}

timeline_remove_track :: proc(timeline: ^Timeline, index: int) -> bool {
	if !timeline_can_remove_track(timeline, index) {
		return false
	}
	track := &timeline.tracks[index]
	for clip in track.clips {
		delete(clip.name)
	}
	delete(track.clips)
	delete(track.name)
	for i in index ..< len(timeline.tracks) - 1 {
		timeline.tracks[i] = timeline.tracks[i + 1]
	}
	pop(&timeline.tracks)
	return true
}

timeline_move_track :: proc(timeline: ^Timeline, from, to: int) -> bool {
	if timeline == nil || from < 0 || to < 0 {
		return false
	}
	if from >= len(timeline.tracks) || to >= len(timeline.tracks) || from == to {
		return false
	}
	track := timeline.tracks[from]
	if from < to {
		for i in from ..< to {
			timeline.tracks[i] = timeline.tracks[i + 1]
		}
	} else {
		for i := from; i > to; i -= 1 {
			timeline.tracks[i] = timeline.tracks[i - 1]
		}
	}
	timeline.tracks[to] = track
	return true
}

track_split_point :: proc(track: ^Timeline_Track, output: f64) -> (index: int, source_time: f64, ok: bool) {
	index, source_time = track_at(track, output)
	if index < 0 {
		return -1, 0, false
	}
	clip := track.clips[index]
	minimum := MIN_CLIP_SECONDS * clip_speed(clip)
	if source_time <= clip.source_in + minimum || source_time >= clip.source_out - minimum {
		return -1, 0, false
	}
	return index, source_time, true
}

track_split :: proc(track: ^Timeline_Track, output: f64) -> (new_index: int, ok: bool) {
	index, source_time, point_ok := track_split_point(track, output)
	if !point_ok {
		return -1, false
	}
	clip := track.clips[index]

	right := clip
	right.source_in = source_time
	right.name = strings.clone(clip.name)
	track.clips[index].source_out = source_time

	append(&track.clips, Timeline_Clip{})
	for i := len(track.clips) - 1; i > index + 1; i -= 1 {
		track.clips[i] = track.clips[i - 1]
	}
	track.clips[index + 1] = right
	return index + 1, true
}

track_take_clip :: proc(track: ^Timeline_Track, index: int) -> (clip: Timeline_Clip, ok: bool) {
	if track == nil || index < 0 || index >= len(track.clips) {
		return {}, false
	}
	clip = track.clips[index]
	for i in index ..< len(track.clips) - 1 {
		track.clips[i] = track.clips[i + 1]
	}
	pop(&track.clips)
	return clip, true
}

track_insert_clip :: proc(track: ^Timeline_Track, index: int, clip: Timeline_Clip) -> int {
	if track == nil {
		return -1
	}
	insert := clamp(index, 0, len(track.clips))
	append(&track.clips, Timeline_Clip{})
	for i := len(track.clips) - 1; i > insert; i -= 1 {
		track.clips[i] = track.clips[i - 1]
	}
	track.clips[insert] = clip
	return insert
}

track_move_clip :: proc(track: ^Timeline_Track, from, to: int) -> bool {
	if track == nil || from < 0 || to < 0 {
		return false
	}
	if from >= len(track.clips) || to >= len(track.clips) || from == to {
		return false
	}
	clip := track.clips[from]
	if from < to {
		for i in from ..< to {
			track.clips[i] = track.clips[i + 1]
		}
	} else {
		for i := from; i > to; i -= 1 {
			track.clips[i] = track.clips[i - 1]
		}
	}
	track.clips[to] = clip
	return true
}

timeline_move_clip :: proc(
	timeline: ^Timeline,
	from_track, from_clip, to_track, to_clip: int,
) -> bool {
	source := timeline_track(timeline, from_track)
	destination := timeline_track(timeline, to_track)
	if source == nil || destination == nil || from_clip < 0 || from_clip >= len(source.clips) {
		return false
	}
	if from_track == to_track {
		return track_move_clip(source, from_clip, to_clip)
	}
	clip, ok := track_take_clip(source, from_clip)
	if !ok {
		return false
	}
	if track_insert_clip(destination, to_clip, clip) < 0 {
		_ = track_insert_clip(source, from_clip, clip)
		return false
	}
	return true
}

track_delete :: proc(track: ^Timeline_Track, index: int) -> bool {
	if track == nil || index < 0 || index >= len(track.clips) {
		return false
	}
	delete(track.clips[index].name)
	for i in index ..< len(track.clips) - 1 {
		track.clips[i] = track.clips[i + 1]
	}
	pop(&track.clips)
	return true
}

clip_slot_ref :: proc(clip: ^Timeline_Clip, slot: Clip_Effect_Slot) -> ^effect.Ref {
	switch slot {
	case .Grade:
		return &clip.effect
	case .Transition:
		return &clip.transition
	case .Camera:
		return &clip.camera
	}
	return nil
}

clip_slot_get :: proc(clip: Timeline_Clip, slot: Clip_Effect_Slot) -> effect.Ref {
	switch slot {
	case .Grade:
		return clip.effect
	case .Transition:
		return clip.transition
	case .Camera:
		return clip.camera
	}
	return effect.none()
}

clip_slot_active :: proc(clip: Timeline_Clip, slot: Clip_Effect_Slot) -> bool {
	return clip_slot_get(clip, slot).id != .None
}

clip_slot_add :: proc(clip: ^Timeline_Clip, slot: Clip_Effect_Slot, id: effect.Id) -> bool {
	if clip == nil || !clip_slot_accepts(slot, id) {
		return false
	}
	ref := clip_slot_ref(clip, slot)
	if ref == nil || ref.id != .None {
		return false
	}
	resolved, ok := effect.resolve(effect.default_ref(id))
	if !ok || resolved.id == .None {
		return false
	}
	ref^ = resolved
	return true
}

clip_slot_remove :: proc(clip: ^Timeline_Clip, slot: Clip_Effect_Slot) -> bool {
	if clip == nil {
		return false
	}
	ref := clip_slot_ref(clip, slot)
	if ref == nil || ref.id == .None {
		return false
	}
	ref^ = effect.none()
	return true
}

clip_slot_set :: proc(clip: ^Timeline_Clip, slot: Clip_Effect_Slot, value: effect.Ref) -> bool {
	if clip == nil || (value.id != .None && !clip_slot_accepts(slot, value.id)) {
		return false
	}
	ref := clip_slot_ref(clip, slot)
	if ref == nil {
		return false
	}
	resolved, ok := effect.resolve(value)
	if !ok || resolved == ref^ {
		return false
	}
	ref^ = resolved
	return true
}

clip_effect_active :: proc(clip: Timeline_Clip) -> bool {
	return clip_slot_active(clip, .Grade)
}

clip_effect_add :: proc(clip: ^Timeline_Clip, id: effect.Id) -> bool {
	return clip_slot_add(clip, .Grade, id)
}

clip_effect_remove :: proc(clip: ^Timeline_Clip) -> bool {
	return clip_slot_remove(clip, .Grade)
}

clip_effect_set :: proc(clip: ^Timeline_Clip, ref: effect.Ref) -> bool {
	return clip_slot_set(clip, .Grade, ref)
}

clip_transition_active :: proc(clip: Timeline_Clip) -> bool {
	return clip_slot_active(clip, .Transition)
}

clip_transition_add :: proc(clip: ^Timeline_Clip, id: effect.Id) -> bool {
	return clip_slot_add(clip, .Transition, id)
}

clip_transition_remove :: proc(clip: ^Timeline_Clip) -> bool {
	return clip_slot_remove(clip, .Transition)
}

clip_transition_set :: proc(clip: ^Timeline_Clip, ref: effect.Ref) -> bool {
	return clip_slot_set(clip, .Transition, ref)
}

clip_camera_active :: proc(clip: Timeline_Clip) -> bool {
	return clip_slot_active(clip, .Camera)
}

clip_camera_add :: proc(clip: ^Timeline_Clip, id: effect.Id) -> bool {
	return clip_slot_add(clip, .Camera, id)
}

clip_camera_remove :: proc(clip: ^Timeline_Clip) -> bool {
	return clip_slot_remove(clip, .Camera)
}

clip_camera_set :: proc(clip: ^Timeline_Clip, ref: effect.Ref) -> bool {
	return clip_slot_set(clip, .Camera, ref)
}

track_trim_start :: proc(
	track: ^Timeline_Track,
	sources: []Timeline_Source,
	index: int,
	source_in: f64,
) -> bool {
	if track == nil || index < 0 || index >= len(track.clips) {
		return false
	}
	clip := &track.clips[index]
	maximum := clip.source_out - MIN_CLIP_SECONDS * clip_speed(clip^)
	next := clamp(source_in, 0, max(maximum, 0))
	if abs(next - clip.source_in) < 1e-9 {
		return false
	}
	clip.source_in = next
	return true
}

track_trim_end :: proc(
	track: ^Timeline_Track,
	sources: []Timeline_Source,
	index: int,
	source_out: f64,
) -> bool {
	if track == nil || index < 0 || index >= len(track.clips) {
		return false
	}
	clip := &track.clips[index]
	minimum := clip.source_in + MIN_CLIP_SECONDS * clip_speed(clip^)
	ceiling := 0.0
	if clip.source >= 0 && clip.source < len(sources) {
		ceiling = sources[clip.source].duration
	}
	if ceiling <= 0 {
		ceiling = source_out
	}
	next := clamp(source_out, minimum, max(ceiling, minimum))
	if abs(next - clip.source_out) < 1e-9 {
		return false
	}
	clip.source_out = next
	return true
}

timeline_clear :: proc(timeline: ^Timeline) {
	if timeline == nil {
		return
	}
	for &source in timeline.sources {
		delete(source.path)
		delete(source.name)
		delete(source.proxy_path)
		delete(source.mic.path)
		delete(source.system.path)
		cursor.track_destroy(&source.cursor)
	}
	for &track in timeline.tracks {
		for clip in track.clips {
			delete(clip.name)
		}
		delete(track.clips)
		delete(track.name)
	}
	delete(timeline.sources)
	delete(timeline.tracks)
	delete(timeline.zoom_regions)
	timeline^ = {}
}

track_copy :: proc(destination: ^Timeline_Track, source: ^Timeline_Track) {
	destination.name = strings.clone(source.name)
	destination.kind = source.kind
	destination.muted = source.muted
	destination.hidden = source.hidden
	destination.locked = source.locked
	destination.gain = source.gain
	for clip in source.clips {
		append(
			&destination.clips,
			Timeline_Clip {
				source = clip.source,
				source_in = clip.source_in,
				source_out = clip.source_out,
				speed = clip.speed,
				name = strings.clone(clip.name),
				effect = clip.effect,
				transition = clip.transition,
				camera = clip.camera,
			},
		)
	}
}

timeline_copy :: proc(destination: ^Timeline, source: ^Timeline) {
	if destination == source {
		return
	}
	timeline_clear(destination)
	for item in source.sources {
		append(
			&destination.sources,
			Timeline_Source {
				path = strings.clone(item.path),
				name = strings.clone(item.name),
				duration = item.duration,
				width = item.width,
				height = item.height,
				fps = item.fps,
				audio_state = item.audio_state,
				mic = {
					path = strings.clone(item.mic.path),
					duration = item.mic.duration,
					start = item.mic.start,
					gain = item.mic.gain,
				},
				system = {
					path = strings.clone(item.system.path),
					duration = item.system.duration,
					start = item.system.start,
					gain = item.system.gain,
				},
				proxy_path = strings.clone(item.proxy_path),
				proxy_w = item.proxy_w,
				proxy_h = item.proxy_h,
			},
		)
		cursor.track_copy(&destination.sources[len(destination.sources) - 1].cursor, item.cursor)
	}
	for &track in source.tracks {
		append(&destination.tracks, Timeline_Track{})
		track_copy(&destination.tracks[len(destination.tracks) - 1], &track)
	}
	if len(source.zoom_regions) > 0 {
		append(&destination.zoom_regions, ..source.zoom_regions[:])
	}
}

Project_Source :: struct {
	path:           string `json:"path"`,
	duration:       f64    `json:"duration"`,
	width:          int    `json:"width"`,
	height:         int    `json:"height"`,
	fps:            int    `json:"fps,omitempty"`,
	hasAudio:       bool   `json:"hasAudio"`,
	audioState:     string `json:"audioState,omitempty"`,
	micPath:        string `json:"micPath,omitempty"`,
	micStart:       f64    `json:"micStart,omitempty"`,
	micDuration:    f64    `json:"micDuration,omitempty"`,
	micGain:        f32    `json:"micGain,omitempty"`,
	systemPath:     string `json:"systemPath,omitempty"`,
	systemStart:    f64    `json:"systemStart,omitempty"`,
	systemDuration: f64    `json:"systemDuration,omitempty"`,
	systemGain:     f32    `json:"systemGain,omitempty"`,
	cursorSamples:  [][3]f64 `json:"cursorSamples,omitempty"`,
	cursorClicks:   [][2]f64 `json:"cursorClicks,omitempty"`,
}

Project_Effect :: struct {
	id:      string `json:"id"`,
	version: u32    `json:"version"`,
	params:  []f32  `json:"params"`,
}

Project_Effect_Field :: union {
	Project_Effect,
}

Effect_Problem :: enum u8 {
	None,
	Multiple,
	Unknown_Name,
	Unsupported_Version,
	Too_Many_Params,
}

project_effects_ref :: proc(entries: []Project_Effect) -> (ref: effect.Ref, problem: Effect_Problem) {
	if len(entries) == 0 {
		return effect.none(), .None
	}
	if len(entries) > 1 {
		return effect.none(), .Multiple
	}
	entry := entries[0]
	id, known := effect.id_from_name(entry.id)
	if !known || id == .None {
		return effect.none(), .Unknown_Name
	}
	if !effect.supported(id, entry.version) {
		return effect.none(), .Unsupported_Version
	}
	if len(entry.params) > effect.MAX_PARAMS {
		return effect.none(), .Too_Many_Params
	}
	ref = {id = id, version = entry.version, params = effect.default_params(id)}
	for value, index in entry.params {
		ref.params[index] = value
	}
	resolved, ok := effect.resolve(ref)
	if !ok {
		return effect.none(), .Unsupported_Version
	}
	return resolved, .None
}

project_effect_field_ref :: proc(field: Project_Effect_Field) -> (ref: effect.Ref, problem: Effect_Problem) {
	entry, ok := field.(Project_Effect)
	if !ok {
		return effect.none(), .None
	}
	return project_effects_ref([]Project_Effect{entry})
}

project_effect_field_text :: proc(problem: Effect_Problem, field: Project_Effect_Field) -> string {
	entry, ok := field.(Project_Effect)
	if !ok {
		return project_effect_problem_text(problem, nil)
	}
	return project_effect_problem_text(problem, []Project_Effect{entry})
}

project_effect_problem_text :: proc(problem: Effect_Problem, entries: []Project_Effect) -> string {
	switch problem {
	case .Multiple:
		return "a clip has more than one effect"
	case .Unknown_Name:
		return fmt.tprintf("unknown effect %q", entries[0].id)
	case .Unsupported_Version:
		return fmt.tprintf("unsupported effect %q version %d", entries[0].id, entries[0].version)
	case .Too_Many_Params:
		return fmt.tprintf("effect %q has more than %d parameters", entries[0].id, effect.MAX_PARAMS)
	case .None:
	}
	return ""
}

Project_Clip :: struct {
	recordingSegment: int                  `json:"recordingSegment"`,
	timescale:        f64                  `json:"timescale"`,
	start:            f64                  `json:"start"`,
	end:              f64                  `json:"end"`,
	name:             string               `json:"name,omitempty"`,
	effects:          []Project_Effect     `json:"effects,omitempty"`,
	transition:       Project_Effect_Field `json:"transition,omitempty"`,
	camera:           Project_Effect_Field `json:"camera,omitempty"`,
}

Project_Clip_Effects :: struct {
	grade:      effect.Ref,
	transition: effect.Ref,
	camera:     effect.Ref,
}

project_clip_effects :: proc(clip: Project_Clip) -> (
	refs: Project_Clip_Effects,
	problem: Effect_Problem,
	text: string,
) {
	if refs.grade, problem = project_effects_ref(clip.effects); problem != .None {
		return refs, problem, project_effect_problem_text(problem, clip.effects)
	}
	if refs.transition, problem = project_effect_field_ref(clip.transition); problem != .None {
		return refs, problem, project_effect_field_text(problem, clip.transition)
	}
	if refs.camera, problem = project_effect_field_ref(clip.camera); problem != .None {
		return refs, problem, project_effect_field_text(problem, clip.camera)
	}
	return refs, .None, ""
}

Project_Track :: struct {
	kind:   string         `json:"kind"`,
	name:   string         `json:"name"`,
	clips:  []Project_Clip `json:"clips"`,
	muted:  bool           `json:"muted,omitempty"`,
	hidden: bool           `json:"hidden,omitempty"`,
	locked: bool           `json:"locked,omitempty"`,
	gain:   f32            `json:"gain"`,
}

Project_File :: struct {
	version:     int             `json:"version"`,
	name:        string          `json:"name"`,
	sources:     []Project_Source `json:"sources"`,
	tracks:      []Project_Track `json:"tracks,omitempty"`,
	clips:       []Project_Clip  `json:"clips,omitempty"`,
	zoomRegions: []Zoom_Region   `json:"zoomRegions,omitempty"`,
}

project_path_is_absolute :: proc(path: string) -> bool {
	return filepath.is_abs(path)
}

project_resolve_source :: proc(project_path, source_path: string) -> string {
	if source_path == "" || project_path_is_absolute(source_path) {
		return strings.clone(source_path)
	}
	dir := filepath.dir(project_path)
	defer delete(dir)
	joined, join_err := filepath.join([]string{dir, source_path})
	if join_err != nil {
		return strings.clone(source_path)
	}
	defer delete(joined)
	return strings.clone(joined)
}

project_load_audio :: proc(
	project_path, audio_path: string,
	start, duration: f64,
	gain: f32,
) -> Timeline_Audio_Track {
	if audio_path == "" {
		return {}
	}
	return {
		path = project_resolve_source(project_path, audio_path),
		duration = duration,
		start = start,
		gain = gain,
	}
}

project_absolute_source :: proc(path: string, owned: ^[dynamic]string) -> string {
	if path == "" || filepath.is_abs(path) {
		return path
	}
	absolute, ok := filepath.abs(path)
	if !ok {
		return path
	}
	append(owned, absolute)
	return absolute
}

project_track_kind :: proc(kind: Track_Kind) -> string {
	switch kind {
	case .Media:
		return "media"
	case .Audio:
		return "audio"
	}
	return "media"
}

project_parse_kind :: proc(text: string) -> (kind: Track_Kind, ok: bool) {
	switch text {
	case "", "media", "video":
		return .Media, true
	case "audio":
		return .Audio, true
	}
	return .Media, false
}

project_add_clip :: proc(
	track: ^Timeline_Track,
	source: int,
	clip: Project_Clip,
) -> (
	problem: Effect_Problem,
	text: string,
) {
	refs, p, t := project_clip_effects(clip)
	if p != .None {
		return p, t
	}
	index := track_add_clip(track, source, clip.start, clip.end, clip.timescale, clip.name)
	track.clips[index].effect = refs.grade
	track.clips[index].transition = refs.transition
	track.clips[index].camera = refs.camera
	return .None, ""
}

project_file_effect_problem :: proc(file: ^Project_File) -> (problem: Effect_Problem, text: string) {
	for track in file.tracks {
		for clip in track.clips {
			if _, p, t := project_clip_effects(clip); p != .None {
				return p, t
			}
		}
	}
	for clip in file.clips {
		if _, p, t := project_clip_effects(clip); p != .None {
			return p, t
		}
	}
	return .None, ""
}

project_effect_field :: proc(ref: ^effect.Ref) -> Project_Effect_Field {
	if ref == nil || ref.id == .None {
		return nil
	}
	return Project_Effect {
		id      = effect.name(ref.id),
		version = ref.version,
		params  = ref.params[:],
	}
}

project_save :: proc(path: string, timeline: ^Timeline, name: string) -> (ok: bool, err: string) {
	problems := timeline_validate(timeline)
	if len(problems) > 0 {
		text := timeline_error_text(problems[0])
		delete(problems)
		return false, text
	}
	delete(problems)
	file := Project_File {
		version     = PROJECT_VERSION,
		name        = name,
		sources     = make([]Project_Source, len(timeline.sources)),
		tracks      = make([]Project_Track, len(timeline.tracks)),
		zoomRegions = timeline.zoom_regions[:],
	}
	clip_total := 0
	effect_total := 0
	for &track in timeline.tracks {
		clip_total += len(track.clips)
		for clip in track.clips {
			if clip.effect.id != .None {
				effect_total += 1
			}
		}
	}
	clip_storage := make([]Project_Clip, clip_total)
	effect_storage := make([]Project_Effect, effect_total)
	defer {
		for &source in file.sources {
			delete(source.cursorSamples)
			delete(source.cursorClicks)
		}
		delete(file.sources)
		delete(file.tracks)
		delete(clip_storage)
		delete(effect_storage)
	}

	owned_paths: [dynamic]string
	defer {
		for owned in owned_paths {
			delete(owned)
		}
		delete(owned_paths)
	}

	for source, i in timeline.sources {
		file.sources[i] = Project_Source {
			path           = project_absolute_source(source.path, &owned_paths),
			duration       = source.duration,
			width          = source.width,
			height         = source.height,
			fps            = source.fps,
			hasAudio       = source.audio_state == .Present,
			audioState     = audio_state_name(source.audio_state),
			micPath        = project_absolute_source(source.mic.path, &owned_paths),
			micStart       = source.mic.start,
			micDuration    = source.mic.duration,
			micGain        = source.mic.gain,
			systemPath     = project_absolute_source(source.system.path, &owned_paths),
			systemStart    = source.system.start,
			systemDuration = source.system.duration,
			systemGain     = source.system.gain,
			cursorSamples  = cursor.encode_samples(source.cursor),
			cursorClicks   = cursor.encode_clicks(source.cursor),
		}
	}

	offset := 0
	effect_offset := 0
	for &track, i in timeline.tracks {
		clips := clip_storage[offset:offset + len(track.clips)]
		for &clip, j in track.clips {
			effects: []Project_Effect
			if clip.effect.id != .None {
				effect_storage[effect_offset] = Project_Effect {
					id      = effect.name(clip.effect.id),
					version = clip.effect.version,
					params  = clip.effect.params[:],
				}
				effects = effect_storage[effect_offset:effect_offset + 1]
				effect_offset += 1
			}
			clips[j] = Project_Clip {
				recordingSegment = clip.source,
				timescale        = clip_speed(clip),
				start            = clip.source_in,
				end              = clip.source_out,
				name             = clip.name,
				effects          = effects,
				transition       = project_effect_field(&clip.transition),
				camera           = project_effect_field(&clip.camera),
			}
		}
		offset += len(track.clips)
		file.tracks[i] = Project_Track {
			kind   = project_track_kind(track.kind),
			name   = track.name,
			clips  = clips,
			muted  = track.muted,
			hidden = track.hidden,
			locked = track.locked,
			gain   = track.gain,
		}
	}

	return jsonfile.write_atomic(path, file, {pretty = true})
}

project_load :: proc(path: string) -> (timeline: Timeline, name: string, ok: bool, err: string) {
	data, read_ok := os.read_entire_file(path, context.allocator)
	if !read_ok {
		return {}, "", false, fmt.tprintf("could not read %s", path)
	}
	defer delete(data)

	file: Project_File
	if unmarshal_err := json.unmarshal(data, &file, json.DEFAULT_SPECIFICATION, context.temp_allocator); unmarshal_err != nil {
		return {}, "", false, fmt.tprintf("project JSON: %v", unmarshal_err)
	}
	if file.version > PROJECT_VERSION {
		return {}, "", false, fmt.tprintf("project version %d is newer than this build", file.version)
	}
	if len(file.sources) == 0 {
		return {}, "", false, "the project has no media sources"
	}
	if problem, text := project_file_effect_problem(&file); problem != .None {
		return {}, "", false, text
	}
	file_problems := project_validate_file(&file)
	if len(file_problems) > 0 {
		text := timeline_error_text(file_problems[0])
		delete(file_problems)
		return {}, "", false, text
	}
	delete(file_problems)

	source_map := make([]int, len(file.sources))
	defer delete(source_map)
	for source, source_position in file.sources {
		resolved := project_resolve_source(path, source.path)
		if !os.exists(resolved) {
			timeline_clear(&timeline)
			delete(resolved)
			return {}, "", false, fmt.tprintf("missing media: %s", source.path)
		}
		source_index := timeline_add_source(
			&timeline,
			resolved,
			source.duration,
			f64(source.width),
			f64(source.height),
			source.fps,
			audio_state_from_project(source.hasAudio, source.audioState),
		)
		source_map[source_position] = source_index
		timeline.sources[source_index].mic = project_load_audio(
			path,
			source.micPath,
			source.micStart,
			source.micDuration,
			source.micGain,
		)
		timeline.sources[source_index].system = project_load_audio(
			path,
			source.systemPath,
			source.systemStart,
			source.systemDuration,
			source.systemGain,
		)
		cursor.decode(
			&timeline.sources[source_index].cursor,
			source.cursorSamples,
			source.cursorClicks,
		)
		cursor.track_clamp(&timeline.sources[source_index].cursor, source.duration)
		delete(resolved)
	}

	if len(file.tracks) > 0 {
		for track in file.tracks {
			kind, kind_ok := project_parse_kind(track.kind)
			if !kind_ok {
				timeline_clear(&timeline)
				return {}, "", false, fmt.tprintf("unknown track kind %q", track.kind)
			}
			index := timeline_add_track(&timeline, kind, track.name)
			loaded := &timeline.tracks[index]
			loaded.muted = track.muted
			loaded.hidden = track.hidden
			loaded.locked = track.locked
			if track.gain > 0 || timeline_bad_number(f64(track.gain)) {
				loaded.gain = track.gain
			}
			for clip in track.clips {
				if problem, text := project_add_clip(loaded, source_map[clip.recordingSegment], clip); problem != .None {
					timeline_clear(&timeline)
					return {}, "", false, text
				}
			}
		}
	} else if len(file.clips) > 0 {
		track := timeline_track(&timeline, timeline_add_track(&timeline, .Media, "Video 1"))
		for clip in file.clips {
			if problem, text := project_add_clip(track, source_map[clip.recordingSegment], clip); problem != .None {
				timeline_clear(&timeline)
				return {}, "", false, text
			}
		}
	}

	if len(file.zoomRegions) > 0 {
		append(&timeline.zoom_regions, ..file.zoomRegions)
	}
	problems := timeline_validate(&timeline)
	if len(problems) > 0 {
		text := timeline_error_text(problems[0])
		delete(problems)
		timeline_clear(&timeline)
		return {}, "", false, text
	}
	delete(problems)
	timeline_clamp(&timeline)

	name = strings.clone(file.name)
	if name == "" {
		base := filepath.base(path)
		stem := strings.trim_suffix(base, ".capodin.json")
		if stem == base {
			stem = strings.trim_suffix(base, ".json")
		}
		name = strings.clone(stem)
	}
	return timeline, name, true, ""
}
