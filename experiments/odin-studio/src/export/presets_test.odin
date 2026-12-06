package export

import "core:testing"

@(test)
test_resolution_presets_map_names_and_heights :: proc(t: ^testing.T) {
	testing.expect_value(t, len(RESOLUTION_LABELS), 4)
	testing.expect_value(t, RESOLUTION_LABELS[0], "Source")
	testing.expect_value(t, RESOLUTION_LABELS[1], "720p")
	testing.expect_value(t, RESOLUTION_LABELS[2], "1080p")
	testing.expect_value(t, RESOLUTION_LABELS[3], "4K")

	testing.expect_value(t, resolution_from_name("Source"), Resolution.Source)
	testing.expect_value(t, resolution_from_name("source"), Resolution.Source)
	testing.expect_value(t, resolution_from_name("720P"), Resolution.HD720)
	testing.expect_value(t, resolution_from_name("1080p"), Resolution.HD1080)
	testing.expect_value(t, resolution_from_name("4K"), Resolution.UHD4K)
	testing.expect_value(t, resolution_from_name("4k"), Resolution.UHD4K)
	testing.expect_value(t, resolution_from_name("2160p"), Resolution.Source)
	testing.expect_value(t, resolution_from_name(""), Resolution.Source)

	testing.expect_value(t, resolution_name(Resolution.Source), "source")
	testing.expect_value(t, resolution_name(Resolution.HD720), "720p")
	testing.expect_value(t, resolution_name(Resolution.HD1080), "1080p")
	testing.expect_value(t, resolution_name(Resolution.UHD4K), "4k")

	testing.expect_value(t, resolution_height(Resolution.Source), 0)
	testing.expect_value(t, resolution_height(Resolution.HD720), 720)
	testing.expect_value(t, resolution_height(Resolution.HD1080), 1080)
	testing.expect_value(t, resolution_height(Resolution.UHD4K), 2160)
}

@(test)
test_fps_presets_map_names_and_rates :: proc(t: ^testing.T) {
	testing.expect_value(t, len(FPS_LABELS), 4)
	testing.expect_value(t, FPS_LABELS[0], "Source")
	testing.expect_value(t, FPS_LABELS[1], "15")
	testing.expect_value(t, FPS_LABELS[2], "30")
	testing.expect_value(t, FPS_LABELS[3], "60")

	testing.expect_value(t, fps_from_name("Source"), Fps.Source)
	testing.expect_value(t, fps_from_name("15"), Fps.Fps15)
	testing.expect_value(t, fps_from_name("30"), Fps.Fps30)
	testing.expect_value(t, fps_from_name("60"), Fps.Fps60)
	testing.expect_value(t, fps_from_name("24"), Fps.Source)
	testing.expect_value(t, fps_from_name(""), Fps.Source)

	testing.expect_value(t, fps_name(Fps.Source), "source")
	testing.expect_value(t, fps_name(Fps.Fps15), "15")
	testing.expect_value(t, fps_name(Fps.Fps30), "30")
	testing.expect_value(t, fps_name(Fps.Fps60), "60")

	n, d := fps_rate(Fps.Source)
	testing.expect_value(t, n, u32(0))
	testing.expect_value(t, d, u32(0))
	n, d = fps_rate(Fps.Fps15)
	testing.expect_value(t, n, u32(15))
	testing.expect_value(t, d, u32(1))
	n, d = fps_rate(Fps.Fps30)
	testing.expect_value(t, n, u32(30))
	testing.expect_value(t, d, u32(1))
	n, d = fps_rate(Fps.Fps60)
	testing.expect_value(t, n, u32(60))
	testing.expect_value(t, d, u32(1))
}

@(test)
test_quality_presets_map_names_and_bitrates :: proc(t: ^testing.T) {
	testing.expect_value(t, len(QUALITY_LABELS), 4)
	testing.expect_value(t, QUALITY_LABELS[0], "Potato")
	testing.expect_value(t, QUALITY_LABELS[1], "Web")
	testing.expect_value(t, QUALITY_LABELS[2], "Social")
	testing.expect_value(t, QUALITY_LABELS[3], "Maximum")

	testing.expect_value(t, quality_from_name("Potato"), Quality.Potato)
	testing.expect_value(t, quality_from_name("web"), Quality.Web)
	testing.expect_value(t, quality_from_name("SOCIAL"), Quality.Social)
	testing.expect_value(t, quality_from_name("Maximum"), Quality.Maximum)
	testing.expect_value(t, quality_from_name("lossless"), Quality.Social)
	testing.expect_value(t, quality_from_name(""), Quality.Social)

	testing.expect_value(t, quality_name(Quality.Potato), "potato")
	testing.expect_value(t, quality_name(Quality.Web), "web")
	testing.expect_value(t, quality_name(Quality.Social), "social")
	testing.expect_value(t, quality_name(Quality.Maximum), "maximum")

	testing.expect_value(t, quality_bits_per_pixel(Quality.Potato), 0.04)
	testing.expect_value(t, quality_bits_per_pixel(Quality.Web), 0.08)
	testing.expect_value(t, quality_bits_per_pixel(Quality.Social), 0.12)
	testing.expect_value(t, quality_bits_per_pixel(Quality.Maximum), 0.24)
}

@(test)
test_child_options_from_settings :: proc(t: ^testing.T) {
	source := child_options_from_settings("source", "source", "social", 0)
	testing.expect_value(t, source.height, u32(0))
	testing.expect_value(t, source.fps_n, u32(0))
	testing.expect_value(t, source.fps_d, u32(0))
	testing.expect_value(t, source.bits_per_pixel, 0.12)

	maximum := child_options_from_settings("1080p", "60", "maximum", 0)
	testing.expect_value(t, maximum.height, u32(1080))
	testing.expect_value(t, maximum.fps_n, u32(60))
	testing.expect_value(t, maximum.fps_d, u32(1))
	testing.expect_value(t, maximum.bits_per_pixel, 0.24)

	explicit := child_options_from_settings("1080p", "60", "maximum", 0.5)
	testing.expect_value(t, explicit.bits_per_pixel, 0.5)

	unknown := child_options_from_settings("nonsense", "nonsense", "nonsense", 0)
	testing.expect_value(t, unknown.height, u32(0))
	testing.expect_value(t, unknown.fps_n, u32(0))
	testing.expect_value(t, unknown.fps_d, u32(0))
	testing.expect_value(t, unknown.bits_per_pixel, 0.12)
}
