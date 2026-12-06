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
	testing.expect(t, app_settings.last_open_dir == "", "a missing file keeps the last open dir empty")
	testing.expect(t, !app_settings.capture_collapsed, "a missing file keeps the capture panel expanded")
	testing.expect(t, !app_settings.export_collapsed, "a missing file keeps the export panel expanded")
	testing.expect(t, !app_settings.timeline_collapsed, "a missing file keeps the timeline panel expanded")
	testing.expect(t, !app_settings.attributes_collapsed, "a missing file keeps the attributes panel expanded")
	testing.expect(t, app_settings.timeline_height == 0, "a missing file keeps the timeline height unset")

	testing.expect(t, settings_set_output("Speakers"), "the output device saves")
	testing.expect(t, settings_set_mic("Microphone"), "the mic device saves")
	testing.expect(t, settings_set_system("Loopback"), "the system device saves")
	testing.expect(t, settings_set_preview_gpu("discrete"), "the preview GPU saves")
	testing.expect(t, settings_set_preview_quality("half"), "the preview quality saves")
	testing.expect(t, settings_set_export_resolution("1080p"), "the export resolution saves")
	testing.expect(t, settings_set_export_fps("60"), "the export fps saves")
	testing.expect(t, settings_set_export_quality("maximum"), "the export quality saves")
	testing.expect(t, settings_set_last_open_dir("C:/clips"), "the last open dir saves")
	testing.expect(t, settings_set_panel_collapsed(.Capture, true), "the capture collapsed flag saves")
	testing.expect(t, settings_set_timeline_height(240), "the timeline height saves")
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
	testing.expect(t, app_settings.last_open_dir == "C:/clips", "the last open dir reloads")
	testing.expect(t, app_settings.capture_collapsed, "the capture collapsed flag reloads")
	testing.expect(t, app_settings.timeline_height == 240, "the timeline height reloads")

	_ = os.write_entire_file(path, transmute([]u8)string("{not json"))
	settings_destroy()
	settings_load()
	testing.expect(t, app_settings.system_device == "", "a broken file loads nothing")
	testing.expect(t, app_settings.preview_gpu == DEFAULT_PREVIEW_GPU, "a broken file keeps the preview GPU auto")
	testing.expect(t, app_settings.preview_quality == DEFAULT_PREVIEW_QUALITY, "a broken file keeps the preview quality default")
	testing.expect(t, app_settings.export_resolution == DEFAULT_EXPORT_RESOLUTION, "a broken file keeps the export resolution at source")
	testing.expect(t, app_settings.export_fps == DEFAULT_EXPORT_FPS, "a broken file keeps the export fps at source")
	testing.expect(t, app_settings.export_quality == DEFAULT_EXPORT_QUALITY, "a broken file keeps the export quality at social")
	testing.expect(t, app_settings.last_open_dir == "", "a broken file loads no last open dir")
	testing.expect(t, !app_settings.capture_collapsed, "a broken file keeps the capture panel expanded")
	testing.expect(t, app_settings.timeline_height == 0, "a broken file keeps the timeline height unset")

	_ = os.write_entire_file(path, transmute([]u8)string(`{"outputDevice":"Speakers","lastOpenDir":"D:/media"}`))
	settings_destroy()
	settings_load()
	testing.expect(t, app_settings.output_device == "Speakers", "a provided field loads")
	testing.expect(t, app_settings.last_open_dir == "D:/media", "a provided last open dir loads")
	testing.expect(t, app_settings.preview_gpu == DEFAULT_PREVIEW_GPU, "an omitted preview GPU defaults to auto")
	testing.expect(t, app_settings.preview_quality == DEFAULT_PREVIEW_QUALITY, "an omitted preview quality defaults to full")
	testing.expect(t, app_settings.export_resolution == DEFAULT_EXPORT_RESOLUTION, "an omitted export resolution defaults to source")
	testing.expect(t, app_settings.export_fps == DEFAULT_EXPORT_FPS, "an omitted export fps defaults to source")
	testing.expect(t, app_settings.export_quality == DEFAULT_EXPORT_QUALITY, "an omitted export quality defaults to social")
	testing.expect(t, !app_settings.capture_collapsed, "an omitted capture collapsed flag defaults to false")
	testing.expect(t, !app_settings.export_collapsed, "an omitted export collapsed flag defaults to false")
	testing.expect(t, !app_settings.timeline_collapsed, "an omitted timeline collapsed flag defaults to false")
	testing.expect(t, !app_settings.attributes_collapsed, "an omitted attributes collapsed flag defaults to false")
	testing.expect(t, app_settings.timeline_height == 0, "an omitted timeline height loads as zero")

	_ = os.write_entire_file(path, transmute([]u8)string(`{"timelineHeight":0,"lastOpenDir":"","captureCollapsed":false}`))
	settings_destroy()
	settings_load()
	testing.expect(t, app_settings.timeline_height == 0, "a zero timeline height stays zero")
	testing.expect(t, app_settings.last_open_dir == "", "an empty last open dir stays empty")
	testing.expect(t, !app_settings.capture_collapsed, "a false capture collapsed flag stays expanded")

	_ = os.write_entire_file(path, transmute([]u8)string(`{"captureCollapsed":true}`))
	settings_destroy()
	settings_load()
	testing.expect(t, app_settings.capture_collapsed, "an old capture-only file keeps capture collapsed")
	testing.expect(t, !app_settings.export_collapsed, "an old file defaults export expanded")
	testing.expect(t, !app_settings.timeline_collapsed, "an old file defaults timeline expanded")
	testing.expect(t, !app_settings.attributes_collapsed, "an old file defaults attributes expanded")

	testing.expect(t, settings_set_panel_collapsed(.Capture, true), "capture collapse saves")
	testing.expect(t, settings_set_panel_collapsed(.Export, true), "export collapse saves")
	testing.expect(t, settings_set_panel_collapsed(.Timeline, true), "timeline collapse saves")
	testing.expect(t, settings_set_panel_collapsed(.Attributes, true), "attributes collapse saves")
	settings_destroy()
	settings_load()
	testing.expect(t, panel_collapsed(.Capture), "capture collapse survives a reload")
	testing.expect(t, panel_collapsed(.Export), "export collapse survives a reload")
	testing.expect(t, panel_collapsed(.Timeline), "timeline collapse survives a reload")
	testing.expect(t, panel_collapsed(.Attributes), "attributes collapse survives a reload")

	got := settings_path()
	defer delete(got)
	testing.expect(t, got == path, "the configured path wins")

	testing.expect(t, settings_set_export_resolution("4k"), "the export resolution saves again")
	testing.expect(t, settings_set_export_fps("30"), "the export fps saves again")
	testing.expect(t, settings_set_export_quality("maximum"), "the export quality saves again")
	testing.expect(t, settings_set_last_open_dir("E:/final"), "the last open dir saves again")
	testing.expect(t, settings_set_panel_collapsed(.Capture, true), "the capture collapsed flag saves again")
	testing.expect(t, settings_set_timeline_height(320), "the timeline height saves again")
	data, read_ok := os.read_entire_file(path, context.allocator)
	defer delete(data)
	testing.expect(t, read_ok, "the settings file reads back")
	text := string(data)
	testing.expect(t, strings.contains(text, `"exportResolution": "4k"`), "the resolution uses its json name")
	testing.expect(t, strings.contains(text, `"exportFps": "30"`), "the fps uses its json name")
	testing.expect(t, strings.contains(text, `"exportQuality": "maximum"`), "the quality uses its json name")
	testing.expect(t, strings.contains(text, `"lastOpenDir": "E:/final"`), "the last open dir uses its json name")
	testing.expect(t, strings.contains(text, `"captureCollapsed": true`), "the capture collapsed flag uses its json name")
	testing.expect(t, strings.contains(text, `"timelineHeight": 320`), "the timeline height uses its json name")

	settings_destroy()
	testing.expect(t, app_settings.export_resolution == "", "reset clears the export resolution")
	testing.expect(t, app_settings.export_fps == "", "reset clears the export fps")
	testing.expect(t, app_settings.export_quality == "", "reset clears the export quality")
	testing.expect(t, app_settings.last_open_dir == "", "reset clears the last open dir")
	testing.expect(t, !app_settings.capture_collapsed, "reset clears the capture collapsed flag")
	testing.expect(t, app_settings.timeline_height == 0, "reset clears the timeline height")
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
