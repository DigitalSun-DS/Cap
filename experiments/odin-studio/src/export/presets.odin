package export

import "core:strings"

// Export panel presets. The names are the persisted setting values; the labels
// are what the UI shows. "Source" means the program source decides, so its
// height and rate are zero and its quality still uses the default preset.

Resolution :: enum {
	Source,
	HD720,
	HD1080,
	UHD4K,
}

Fps :: enum {
	Source,
	Fps15,
	Fps30,
	Fps60,
}

Quality :: enum {
	Potato,
	Web,
	Social,
	Maximum,
}

RESOLUTION_LABELS :: []string{"Source", "720p", "1080p", "4K"}
FPS_LABELS :: []string{"Source", "15", "30", "60"}
QUALITY_LABELS :: []string{"Potato", "Web", "Social", "Maximum"}

resolution_from_name :: proc(name: string) -> Resolution {
	if strings.equal_fold(name, "720p") {
		return .HD720
	}
	if strings.equal_fold(name, "1080p") {
		return .HD1080
	}
	if strings.equal_fold(name, "4k") {
		return .UHD4K
	}
	return .Source
}

resolution_name :: proc(resolution: Resolution) -> string {
	switch resolution {
	case .HD720:
		return "720p"
	case .HD1080:
		return "1080p"
	case .UHD4K:
		return "4k"
	case .Source:
	}
	return "source"
}

resolution_height :: proc(resolution: Resolution) -> int {
	switch resolution {
	case .HD720:
		return 720
	case .HD1080:
		return 1080
	case .UHD4K:
		return 2160
	case .Source:
	}
	return 0
}

fps_from_name :: proc(name: string) -> Fps {
	if strings.equal_fold(name, "15") {
		return .Fps15
	}
	if strings.equal_fold(name, "30") {
		return .Fps30
	}
	if strings.equal_fold(name, "60") {
		return .Fps60
	}
	return .Source
}

fps_name :: proc(fps: Fps) -> string {
	switch fps {
	case .Fps15:
		return "15"
	case .Fps30:
		return "30"
	case .Fps60:
		return "60"
	case .Source:
	}
	return "source"
}

fps_rate :: proc(fps: Fps) -> (n, d: u32) {
	switch fps {
	case .Fps15:
		return 15, 1
	case .Fps30:
		return 30, 1
	case .Fps60:
		return 60, 1
	case .Source:
	}
	return 0, 0
}

quality_from_name :: proc(name: string) -> Quality {
	if strings.equal_fold(name, "potato") {
		return .Potato
	}
	if strings.equal_fold(name, "web") {
		return .Web
	}
	if strings.equal_fold(name, "maximum") {
		return .Maximum
	}
	return .Social
}

quality_name :: proc(quality: Quality) -> string {
	switch quality {
	case .Potato:
		return "potato"
	case .Web:
		return "web"
	case .Maximum:
		return "maximum"
	case .Social:
	}
	return "social"
}

quality_bits_per_pixel :: proc(quality: Quality) -> f64 {
	switch quality {
	case .Potato:
		return 0.04
	case .Web:
		return 0.08
	case .Maximum:
		return 0.24
	case .Social:
	}
	return 0.12
}

// Resolve the persisted Export panel selectors into the child's argv options.
// An explicit bits-per-pixel (a diagnostic override) wins over the quality
// preset; unknown names fall back to the defaults.
child_options_from_settings :: proc(
	resolution, fps, quality: string,
	explicit_bits_per_pixel: f64,
) -> Child_Options {
	fps_n, fps_d := fps_rate(fps_from_name(fps))
	options := Child_Options {
		height = u32(resolution_height(resolution_from_name(resolution))),
		fps_n  = fps_n,
		fps_d  = fps_d,
	}
	options.bits_per_pixel = explicit_bits_per_pixel
	if options.bits_per_pixel <= 0 {
		options.bits_per_pixel = quality_bits_per_pixel(quality_from_name(quality))
	}
	return options
}
