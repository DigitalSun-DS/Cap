package app_actions

SUITE_PATH :: "src/app_actions"

Mode :: enum u8 {
	Display,
	Window,
	Area,
}

NO_DISPLAY :: "No display available"
NO_WINDOW :: "Select a window first"
NO_AREA :: "Select an area first"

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
