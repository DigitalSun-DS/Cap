package settings

import "core:fmt"
import "core:os"
import "core:os/os2"
import "core:testing"
import "core:time"

@(test)
test_settings_persist_and_survive_bad_files :: proc(t: ^testing.T) {
	base := os.get_env("CAP_TEST_DIR")
	if base == "" {
		base = os.get_env("TEMP")
	}
	if base == "" {
		base = "."
	}
	path := fmt.aprintf("%s/settings-test-%d.json", base, time.time_to_unix_nano(time.now()))
	defer delete(path)
	restore := os.get_env("CAP_SETTINGS_PATH")
	defer delete(restore)
	_ = os2.remove(path)
	defer os2.remove(path)

	_ = os.set_env("CAP_SETTINGS_PATH", path)
	defer os.set_env("CAP_SETTINGS_PATH", restore)
	defer {
		settings_replace(&app_settings.output_device, "")
		settings_replace(&app_settings.mic_device, "")
		settings_replace(&app_settings.system_device, "")
	}

	app_settings = {}
	settings_load()
	testing.expect(t, app_settings.output_device == "", "a missing file loads nothing")
	testing.expect(t, app_settings.mic_device == "", "a missing file keeps the mic empty")

	testing.expect(t, settings_set_output("Speakers"), "the output device saves")
	testing.expect(t, settings_set_mic("Microphone"), "the mic device saves")
	testing.expect(t, settings_set_system("Loopback"), "the system device saves")
	testing.expect(t, os.is_file(path), "the settings file exists")

	app_settings = {}
	settings_load()
	testing.expect(t, app_settings.output_device == "Speakers", "the output device reloads")
	testing.expect(t, app_settings.mic_device == "Microphone", "the mic device reloads")
	testing.expect(t, app_settings.system_device == "Loopback", "the system device reloads")

	_ = os.write_entire_file(path, transmute([]u8)string("{not json"))
	app_settings = {}
	settings_load()
	testing.expect(t, app_settings.system_device == "", "a broken file loads nothing")

	got := settings_path()
	defer delete(got)
	testing.expect(t, got == path, "CAP_SETTINGS_PATH wins")
}
