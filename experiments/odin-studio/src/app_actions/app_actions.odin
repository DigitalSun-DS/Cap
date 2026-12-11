package app_actions

import "core:fmt"
import "core:strings"

SUITE_PATH :: "src/app_actions"

Mode :: enum u8 {
	Display,
	Window,
	Area,
}

NO_DISPLAY :: "No display available"
NO_WINDOW :: "Select a window first"
NO_AREA :: "Select an area first"
NO_AUDIO_DEVICES :: "No audio devices found — keeping the current selection"

Recording_Stats :: struct {
	captured_frames: int,
	encoded_frames:  int,
	queue_drops:     u64,
}

clamp_choice :: proc(choice, count: int) -> int {
	if count <= 0 {
		return 0
	}
	return clamp(choice, 0, count - 1)
}

refreshed_choice :: proc(previous_id: i64, ids: []i64) -> int {
	if previous_id < 0 {
		return 0
	}
	for id, index in ids {
		if id == previous_id {
			return index
		}
	}
	return 0
}

source_index :: proc(
	mode: Mode,
	choice, display_count, window_count: int,
	area_valid: bool,
) -> (
	index: int,
	ok: bool,
) {
	switch mode {
	case .Display:
		if display_count <= 0 {
			return 0, false
		}
		return clamp_choice(choice, display_count), true
	case .Window:
		if window_count <= 0 {
			return 0, false
		}
		return clamp_choice(choice, window_count), true
	case .Area:
		return 0, area_valid
	}
	return 0, false
}

recording_stats_text :: proc(
	buf: []u8,
	active: bool,
	seconds: int,
	stats: Recording_Stats,
) -> string {
	if len(buf) == 0 {
		return ""
	}
	if !active {
		return fmt.bprintf(buf[:len(buf) - 1], "Idle")
	}
	elapsed := max(seconds, 0)
	return fmt.bprintf(
		buf[:len(buf) - 1],
		"Recording %02d:%02d · captured %d · encoded %d · drops %d",
		elapsed / 60,
		elapsed % 60,
		max(stats.captured_frames, 0),
		max(stats.encoded_frames, 0),
		stats.queue_drops,
	)
}

capture_note_text :: proc(buf: []u8, failure, note: string) -> string {
	if len(buf) == 0 {
		return ""
	}
	target := buf[:len(buf) - 1]
	if failure != "" && note != "" {
		return fmt.bprintf(target, "Recording failed: %s — %s", failure, note)
	}
	if failure != "" {
		return fmt.bprintf(target, "Recording failed: %s", failure)
	}
	if note != "" {
		return fmt.bprintf(target, "%s", note)
	}
	return ""
}

device_refresh_choice :: proc(selected: string, names: []string) -> (index: int, keep_current: bool) {
	if len(names) == 0 {
		return 0, true
	}
	if selected != "" {
		for name, name_index in names {
			if strings.equal_fold(name, selected) {
				return name_index + 1, false
			}
		}
	}
	return 0, false
}

missing_source_status :: proc(mode: Mode) -> string {
	switch mode {
	case .Display:
		return NO_DISPLAY
	case .Window:
		return NO_WINDOW
	case .Area:
		return NO_AREA
	}
	return NO_DISPLAY
}
