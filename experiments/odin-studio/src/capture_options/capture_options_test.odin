package capture_options

import "core:testing"

@(test)
test_fps_presets_map_to_the_dropdown :: proc(t: ^testing.T) {
	testing.expect(t, fps_for(0) == 30, "the first preset is 30 fps")
	testing.expect(t, fps_for(1) == 60, "the second preset is 60 fps")
	testing.expect(t, fps_for(2) == 120, "the third preset is 120 fps")
}

@(test)
test_quality_presets_map_to_the_dropdown :: proc(t: ^testing.T) {
	testing.expect(t, max_height_for(0) == 1080, "the first preset is 1080p")
	testing.expect(t, max_height_for(1) == 1440, "the second preset is 1440p")
	testing.expect(t, max_height_for(2) == 2160, "the third preset is 4K")
}

@(test)
test_out_of_range_presets_fall_back_to_the_first :: proc(t: ^testing.T) {
	testing.expect(t, fps_for(-1) == 30, "a negative fps index falls back")
	testing.expect(t, fps_for(3) == 30, "an oversized fps index falls back")
	testing.expect(t, max_height_for(-1) == 1080, "a negative quality index falls back")
	testing.expect(t, max_height_for(3) == 1080, "an oversized quality index falls back")
}

@(test)
test_from_ui_keeps_the_audio_toggles :: proc(t: ^testing.T) {
	options := from_ui(1, 2, true, false)
	testing.expect(t, options.fps == 60, "the fps preset is applied")
	testing.expect(t, options.max_height == 2160, "the quality preset is applied")
	testing.expect(t, options.mic, "the microphone toggle is kept")
	testing.expect(t, !options.system_audio, "the system audio toggle is kept")
}
