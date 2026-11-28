package main

import "core:fmt"

import "recorder"

list_audio_devices :: proc() {
	playback := audio_devices_list(.Playback)
	defer audio_devices_free(playback)
	fmt.println("playback:")
	for device in playback {
		fmt.println(device.is_default ? " *" : "  ", device.name)
	}

	capture := audio_devices_list(.Capture)
	defer audio_devices_free(capture)
	fmt.println("capture:")
	for device in capture {
		fmt.println(device.is_default ? " *" : "  ", device.name)
	}
}

list_sources :: proc() {
	displays := recorder.list_displays()
	defer recorder.free_displays(displays)
	fmt.println("displays:")
	for display in displays {
		fmt.println(" ", display.index, display.name)
	}

	windows := recorder.list_windows()
	defer recorder.free_windows(windows)
	fmt.println("windows:")
	for window in windows {
		fmt.println(
			" ",
			rawptr(window.hwnd),
			window.rect.w,
			"x",
			window.rect.h,
			window.title,
		)
	}
}
