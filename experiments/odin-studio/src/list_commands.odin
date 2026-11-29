package main

import "recorder"

list_audio_devices :: proc() -> (playback: int, capture: int) {
	playback_devices := audio_devices_list(.Playback)
	defer audio_devices_free(playback_devices)
	capture_devices := audio_devices_list(.Capture)
	defer audio_devices_free(capture_devices)
	return len(playback_devices), len(capture_devices)
}

list_sources :: proc() -> (displays_count: int, windows_count: int) {
	displays := recorder.list_displays()
	defer recorder.free_displays(displays)
	windows := recorder.list_windows()
	defer recorder.free_windows(windows)
	return len(displays), len(windows)
}
