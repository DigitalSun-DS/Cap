package settings

import "core:fmt"
import "core:os"
import "core:os/os2"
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

	testing.expect(t, settings_set_output("Speakers"), "the output device saves")
	testing.expect(t, settings_set_mic("Microphone"), "the mic device saves")
	testing.expect(t, settings_set_system("Loopback"), "the system device saves")
	testing.expect(t, settings_set_preview_gpu("discrete"), "the preview GPU saves")
	testing.expect(t, settings_set_preview_quality("half"), "the preview quality saves")
	testing.expect(t, os.is_file(path), "the settings file exists")

	settings_destroy()
	settings_load()
	testing.expect(t, app_settings.output_device == "Speakers", "the output device reloads")
	testing.expect(t, app_settings.mic_device == "Microphone", "the mic device reloads")
	testing.expect(t, app_settings.system_device == "Loopback", "the system device reloads")
	testing.expect(t, app_settings.preview_gpu == "discrete", "the preview GPU reloads")
	testing.expect(t, app_settings.preview_quality == "half", "the preview quality reloads")

	_ = os.write_entire_file(path, transmute([]u8)string("{not json"))
	settings_destroy()
	settings_load()
	testing.expect(t, app_settings.system_device == "", "a broken file loads nothing")
	testing.expect(t, app_settings.preview_gpu == DEFAULT_PREVIEW_GPU, "a broken file keeps the preview GPU auto")
	testing.expect(t, app_settings.preview_quality == DEFAULT_PREVIEW_QUALITY, "a broken file keeps the preview quality default")

	_ = os.write_entire_file(path, transmute([]u8)string(`{"outputDevice":"Speakers"}`))
	settings_destroy()
	settings_load()
	testing.expect(t, app_settings.output_device == "Speakers", "a provided field loads")
	testing.expect(t, app_settings.preview_gpu == DEFAULT_PREVIEW_GPU, "an omitted preview GPU defaults to auto")
	testing.expect(t, app_settings.preview_quality == DEFAULT_PREVIEW_QUALITY, "an omitted preview quality defaults to full")

	got := settings_path()
	defer delete(got)
	testing.expect(t, got == path, "the configured path wins")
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
