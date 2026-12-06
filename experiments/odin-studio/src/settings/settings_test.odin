package settings

import "core:fmt"
import "core:os"
import "core:os/os2"
import "core:strings"
import "core:testing"
import "core:time"

@(test)
test_settings_persist_and_survive_bad_files :: proc(t: ^testing.T) {
	path := settings_test_path("persist")
	defer delete(path)
	_ = os2.remove(path)
	defer os2.remove(path)
	restore := settings_file
	defer configure(restore)
	configure(path)
	defer settings_destroy()

	settings_destroy()
	settings_load()
	testing.expect(t, app_settings.output_device == "", "a missing file loads nothing")
	testing.expect(t, app_settings.mic_device == "", "a missing file keeps the mic empty")
	testing.expect(t, app_settings.preview_gpu == DEFAULT_PREVIEW_GPU, "a missing file keeps the preview GPU auto")
	testing.expect(t, app_settings.preview_quality == DEFAULT_PREVIEW_QUALITY, "a missing file keeps the preview quality default")
	testing.expect(t, app_settings.export_resolution == DEFAULT_EXPORT_RESOLUTION, "a missing file keeps the export resolution at source")
	testing.expect(t, app_settings.export_fps == DEFAULT_EXPORT_FPS, "a missing file keeps the export fps at source")
	testing.expect(t, app_settings.export_quality == DEFAULT_EXPORT_QUALITY, "a missing file keeps the export quality at social")

	testing.expect(t, settings_set_output("Speakers"), "the output device saves")
	testing.expect(t, settings_set_mic("Microphone"), "the mic device saves")
	testing.expect(t, settings_set_system("Loopback"), "the system device saves")
	testing.expect(t, settings_set_preview_gpu("discrete"), "the preview GPU saves")
	testing.expect(t, settings_set_preview_quality("half"), "the preview quality saves")
	testing.expect(t, settings_set_export_resolution("1080p"), "the export resolution saves")
	testing.expect(t, settings_set_export_fps("60"), "the export fps saves")
	testing.expect(t, settings_set_export_quality("maximum"), "the export quality saves")
	testing.expect(t, os.is_file(path), "the settings file exists")

	settings_destroy()
	settings_load()
	testing.expect(t, app_settings.output_device == "Speakers", "the output device reloads")
	testing.expect(t, app_settings.mic_device == "Microphone", "the mic device reloads")
	testing.expect(t, app_settings.system_device == "Loopback", "the system device reloads")
	testing.expect(t, app_settings.preview_gpu == "discrete", "the preview GPU reloads")
	testing.expect(t, app_settings.preview_quality == "half", "the preview quality reloads")
	testing.expect(t, app_settings.export_resolution == "1080p", "the export resolution reloads")
	testing.expect(t, app_settings.export_fps == "60", "the export fps reloads")
	testing.expect(t, app_settings.export_quality == "maximum", "the export quality reloads")

	_ = os.write_entire_file(path, transmute([]u8)string("{not json"))
	settings_destroy()
	settings_load()
	testing.expect(t, app_settings.system_device == "", "a broken file loads nothing")
	testing.expect(t, app_settings.preview_gpu == DEFAULT_PREVIEW_GPU, "a broken file keeps the preview GPU auto")
	testing.expect(t, app_settings.preview_quality == DEFAULT_PREVIEW_QUALITY, "a broken file keeps the preview quality default")
	testing.expect(t, app_settings.export_resolution == DEFAULT_EXPORT_RESOLUTION, "a broken file keeps the export resolution at source")
	testing.expect(t, app_settings.export_fps == DEFAULT_EXPORT_FPS, "a broken file keeps the export fps at source")
	testing.expect(t, app_settings.export_quality == DEFAULT_EXPORT_QUALITY, "a broken file keeps the export quality at social")

	_ = os.write_entire_file(path, transmute([]u8)string(`{"outputDevice":"Speakers"}`))
	settings_destroy()
	settings_load()
	testing.expect(t, app_settings.output_device == "Speakers", "a provided field loads")
	testing.expect(t, app_settings.preview_gpu == DEFAULT_PREVIEW_GPU, "an omitted preview GPU defaults to auto")
	testing.expect(t, app_settings.preview_quality == DEFAULT_PREVIEW_QUALITY, "an omitted preview quality defaults to full")
	testing.expect(t, app_settings.export_resolution == DEFAULT_EXPORT_RESOLUTION, "an omitted export resolution defaults to source")
	testing.expect(t, app_settings.export_fps == DEFAULT_EXPORT_FPS, "an omitted export fps defaults to source")
	testing.expect(t, app_settings.export_quality == DEFAULT_EXPORT_QUALITY, "an omitted export quality defaults to social")

	got := settings_path()
	defer delete(got)
	testing.expect(t, got == path, "the configured path wins")

	testing.expect(t, settings_set_export_resolution("4k"), "the export resolution saves again")
	testing.expect(t, settings_set_export_fps("30"), "the export fps saves again")
	testing.expect(t, settings_set_export_quality("maximum"), "the export quality saves again")
	data, read_ok := os.read_entire_file(path, context.allocator)
	defer delete(data)
	testing.expect(t, read_ok, "the settings file reads back")
	text := string(data)
	testing.expect(t, strings.contains(text, `"exportResolution": "4k"`), "the resolution uses its json name")
	testing.expect(t, strings.contains(text, `"exportFps": "30"`), "the fps uses its json name")
	testing.expect(t, strings.contains(text, `"exportQuality": "maximum"`), "the quality uses its json name")

	settings_destroy()
	testing.expect(t, app_settings.export_resolution == "", "reset clears the export resolution")
	testing.expect(t, app_settings.export_fps == "", "reset clears the export fps")
	testing.expect(t, app_settings.export_quality == "", "reset clears the export quality")
}

settings_test_path :: proc(name: string) -> string {
	env_base := os.get_env("CAP_TEST_DIR")
	if env_base == "" {
		env_base = os.get_env("TEMP")
	}
	defer delete(env_base)
	base := env_base
	if base == "" {
		base = "."
	}
	return fmt.aprintf("%s/settings-test-%s-%d.json", base, name, time.time_to_unix_nano(time.now()))
}
