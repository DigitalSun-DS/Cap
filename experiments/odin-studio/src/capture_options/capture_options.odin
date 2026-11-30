package capture_options

SUITE_PATH :: "src/capture_options"

FPS_VALUES :: [3]int{30, 60, 120}
MAX_HEIGHTS :: [3]int{1080, 1440, 2160}
FPS_LABELS :: [3]cstring{"30 fps", "60 fps", "120 fps"}
QUALITY_LABELS :: [3]cstring{"1080p", "1440p", "4K"}

Options :: struct {
	fps:          int,
	max_height:   int,
	mic:          bool,
	system_audio: bool,
}

fps_for :: proc(preset: int) -> int {
	values := FPS_VALUES
	if preset >= 0 && preset < len(values) {
		return values[preset]
	}
	return values[0]
}

max_height_for :: proc(preset: int) -> int {
	values := MAX_HEIGHTS
	if preset >= 0 && preset < len(values) {
		return values[preset]
	}
	return values[0]
}

from_ui :: proc(fps_preset, quality_preset: int, mic, system_audio: bool) -> Options {
	return {
		fps = fps_for(fps_preset),
		max_height = max_height_for(quality_preset),
		mic = mic,
		system_audio = system_audio,
	}
}
