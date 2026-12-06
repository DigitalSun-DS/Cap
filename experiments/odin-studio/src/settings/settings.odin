package settings

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:os/os2"
import "core:path/filepath"
import "core:strings"

import "../jsonfile"

SUITE_PATH :: "src/settings"

DEFAULT_PREVIEW_GPU :: "auto"
DEFAULT_PREVIEW_QUALITY :: "full"
DEFAULT_EXPORT_RESOLUTION :: "source"
DEFAULT_EXPORT_FPS :: "source"
DEFAULT_EXPORT_QUALITY :: "social"

App_Settings :: struct {
	output_device:     string `json:"outputDevice"`,
	mic_device:        string `json:"micDevice"`,
	system_device:     string `json:"systemDevice"`,
	preview_gpu:       string `json:"previewGpu"`,
	preview_quality:   string `json:"previewQuality"`,
	export_resolution: string `json:"exportResolution"`,
	export_fps:        string `json:"exportFps"`,
	export_quality:    string `json:"exportQuality"`,
}

app_settings: App_Settings
settings_file: string

configure :: proc(path: string) {
	settings_file = path
}

settings_path :: proc() -> string {
	if settings_file != "" {
		return strings.clone(settings_file)
	}
	appdata := os.get_env("APPDATA")
	if appdata != "" {
		defer delete(appdata)
		if path := filepath.join([]string{appdata, "CapOdin", "settings.json"}) or_else ""; path != "" {
			return path
		}
	}
	exe_dir := filepath.dir(os.args[0], context.temp_allocator)
	if exe_dir == "" {
		exe_dir = "."
	}
	if path := filepath.join([]string{exe_dir, "cap-studio-settings.json"}) or_else ""; path != "" {
		return path
	}
	return strings.clone("cap-studio-settings.json")
}

settings_replace :: proc(target: ^string, value: string) {
	cloned := strings.clone(value)
	if target^ != "" {
		delete(target^)
	}
	target^ = cloned
}

settings_destroy :: proc() {
	if app_settings.output_device != "" {
		delete(app_settings.output_device)
	}
	if app_settings.mic_device != "" {
		delete(app_settings.mic_device)
	}
	if app_settings.system_device != "" {
		delete(app_settings.system_device)
	}
	if app_settings.preview_gpu != "" {
		delete(app_settings.preview_gpu)
	}
	if app_settings.preview_quality != "" {
		delete(app_settings.preview_quality)
	}
	if app_settings.export_resolution != "" {
		delete(app_settings.export_resolution)
	}
	if app_settings.export_fps != "" {
		delete(app_settings.export_fps)
	}
	if app_settings.export_quality != "" {
		delete(app_settings.export_quality)
	}
	app_settings = {}
}

settings_load :: proc() {
	if app_settings.preview_gpu == "" {
		settings_replace(&app_settings.preview_gpu, DEFAULT_PREVIEW_GPU)
	}
	if app_settings.preview_quality == "" {
		settings_replace(&app_settings.preview_quality, DEFAULT_PREVIEW_QUALITY)
	}
	if app_settings.export_resolution == "" {
		settings_replace(&app_settings.export_resolution, DEFAULT_EXPORT_RESOLUTION)
	}
	if app_settings.export_fps == "" {
		settings_replace(&app_settings.export_fps, DEFAULT_EXPORT_FPS)
	}
	if app_settings.export_quality == "" {
		settings_replace(&app_settings.export_quality, DEFAULT_EXPORT_QUALITY)
	}
	path := settings_path()
	defer delete(path)

	data, read_ok := os.read_entire_file(path, context.allocator)
	defer delete(data)
	if !read_ok {
		return
	}

	loaded: App_Settings
	if unmarshal_err := json.unmarshal(data, &loaded, json.DEFAULT_SPECIFICATION, context.temp_allocator); unmarshal_err != nil {
		return
	}
	settings_replace(&app_settings.output_device, loaded.output_device)
	settings_replace(&app_settings.mic_device, loaded.mic_device)
	settings_replace(&app_settings.system_device, loaded.system_device)
	if loaded.preview_gpu == "" {
		settings_replace(&app_settings.preview_gpu, DEFAULT_PREVIEW_GPU)
	} else {
		settings_replace(&app_settings.preview_gpu, loaded.preview_gpu)
	}
	if loaded.preview_quality == "" {
		settings_replace(&app_settings.preview_quality, DEFAULT_PREVIEW_QUALITY)
	} else {
		settings_replace(&app_settings.preview_quality, loaded.preview_quality)
	}
	if loaded.export_resolution == "" {
		settings_replace(&app_settings.export_resolution, DEFAULT_EXPORT_RESOLUTION)
	} else {
		settings_replace(&app_settings.export_resolution, loaded.export_resolution)
	}
	if loaded.export_fps == "" {
		settings_replace(&app_settings.export_fps, DEFAULT_EXPORT_FPS)
	} else {
		settings_replace(&app_settings.export_fps, loaded.export_fps)
	}
	if loaded.export_quality == "" {
		settings_replace(&app_settings.export_quality, DEFAULT_EXPORT_QUALITY)
	} else {
		settings_replace(&app_settings.export_quality, loaded.export_quality)
	}
}

settings_save :: proc() -> bool {
	path := settings_path()
	defer delete(path)

	dir := filepath.dir(path)
	defer delete(dir)
	if dir != "" {
		if mkdir_err := os2.make_directory_all(dir); mkdir_err != nil {
			fmt.eprintln("settings: could not create", dir, mkdir_err)
			return false
		}
	}

	ok, err := jsonfile.write_atomic(
		path,
		app_settings,
		{pretty = true, use_spaces = true, spaces = 2},
	)
	if !ok {
		fmt.eprintln("settings: could not save", path, err)
	}
	return ok
}

settings_set_output :: proc(name: string) -> bool {
	settings_replace(&app_settings.output_device, name)
	return settings_save()
}

settings_set_mic :: proc(name: string) -> bool {
	settings_replace(&app_settings.mic_device, name)
	return settings_save()
}

settings_set_system :: proc(name: string) -> bool {
	settings_replace(&app_settings.system_device, name)
	return settings_save()
}

settings_set_preview_gpu :: proc(value: string) -> bool {
	settings_replace(&app_settings.preview_gpu, value)
	return settings_save()
}

settings_set_preview_quality :: proc(value: string) -> bool {
	settings_replace(&app_settings.preview_quality, value)
	return settings_save()
}

settings_set_export_resolution :: proc(value: string) -> bool {
	settings_replace(&app_settings.export_resolution, value)
	return settings_save()
}

settings_set_export_fps :: proc(value: string) -> bool {
	settings_replace(&app_settings.export_fps, value)
	return settings_save()
}

settings_set_export_quality :: proc(value: string) -> bool {
	settings_replace(&app_settings.export_quality, value)
	return settings_save()
}
