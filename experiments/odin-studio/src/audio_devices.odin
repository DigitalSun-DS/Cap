package main

import "core:fmt"
import "core:strings"

import ma "vendor:miniaudio"

import "recorder"

Audio_Device_Kind :: enum {
	Playback,
	Capture,
}

Audio_Device :: struct {
	name:       string,
	is_default: bool,
}

audio_ctx:        ma.context_type
audio_ctx_ready:  bool
audio_ctx_failed: bool

audio_context :: proc() -> ^ma.context_type {
	if audio_ctx_ready {
		return &audio_ctx
	}
	if audio_ctx_failed {
		return nil
	}
	if result := ma.context_init(nil, 0, nil, &audio_ctx); result != .SUCCESS {
		audio_ctx_failed = true
		fmt.eprintln("audio: context init failed:", result)
		return nil
	}
	audio_ctx_ready = true
	return &audio_ctx
}

audio_shutdown :: proc() {
	if !audio_ctx_ready {
		return
	}
	ma.context_uninit(&audio_ctx)
	audio_ctx_ready = false
	audio_ctx_failed = false
}

audio_device_infos :: proc(kind: Audio_Device_Kind) -> ([^]ma.device_info, int) {
	ctx := audio_context()
	if ctx == nil {
		return nil, 0
	}

	playback_infos: [^]ma.device_info
	playback_count: u32
	capture_infos: [^]ma.device_info
	capture_count: u32
	result := ma.context_get_devices(
		ctx,
		&playback_infos,
		&playback_count,
		&capture_infos,
		&capture_count,
	)
	if result != .SUCCESS {
		return nil, 0
	}

	if kind == .Playback {
		return playback_infos, int(playback_count)
	}
	return capture_infos, int(capture_count)
}

audio_devices_list :: proc(kind: Audio_Device_Kind) -> []Audio_Device {
	infos, count := audio_device_infos(kind)
	if infos == nil || count == 0 {
		return nil
	}

	devices := make([]Audio_Device, count)
	for index in 0 ..< count {
		info := &infos[index]
		devices[index] = Audio_Device {
			name       = strings.clone(string(cstring(&info.name[0]))),
			is_default = bool(info.isDefault),
		}
	}
	return devices
}

audio_devices_free :: proc(devices: []Audio_Device) {
	for device in devices {
		if device.name != "" {
			delete(device.name)
		}
	}
	if devices != nil {
		delete(devices)
	}
}

audio_device_id :: proc(kind: Audio_Device_Kind, name: string) -> (id: ma.device_id, found: bool) {
	if name == "" {
		return {}, false
	}

	infos, count := audio_device_infos(kind)
	if infos == nil {
		return {}, false
	}
	for index in 0 ..< count {
		device_name := string(cstring(&infos[index].name[0]))
		if strings.equal_fold(device_name, name) {
			return infos[index].id, true
		}
	}
	return {}, false
}

audio_devices_install :: proc() {
	recorder.set_audio_hooks(audio_context, audio_device_lookup)
}

audio_device_lookup :: proc(playback: bool, name: string) -> (id: ma.device_id, found: bool) {
	kind := Audio_Device_Kind.Capture
	if playback {
		kind = .Playback
	}
	return audio_device_id(kind, name)
}
