package main

import "core:fmt"
import "core:strings"
import "core:time"

import "base:runtime"

import ma "vendor:miniaudio"

import "audio_graph"
import "audio_sink"
import "preview_audio_engine"
import "settings"

Preview_Audio_Track :: audio_graph.Track

Preview_Sink :: struct {
	device:   ma.device,
	callback: audio_sink.Callback,
	user:     rawptr,
}

preview_audio_engine_state: preview_audio_engine.Engine
preview_audio_ready: bool
preview_sink: Preview_Sink
preview_device_name: string

preview_audio_ensure :: proc() -> ^preview_audio_engine.Engine {
	if !preview_audio_ready {
		preview_audio_engine.init(
			&preview_audio_engine_state,
			preview_audio_engine.ffmpeg_factory(),
			preview_sink_device(&preview_sink),
		)
		preview_audio_ready = true
	}
	return &preview_audio_engine_state
}

preview_sink_device :: proc(sink: ^Preview_Sink) -> audio_sink.Device {
	return {
		data = rawptr(sink),
		open = preview_sink_open,
		start = preview_sink_start,
		stop = preview_sink_stop,
		close = preview_sink_close,
		position = preview_sink_position,
	}
}

preview_audio_sink :: proc() -> ^audio_sink.Port {
	return preview_audio_engine.sink(preview_audio_ensure())
}

preview_sink_open :: proc(
	data: rawptr,
	rate, channels: u32,
	callback: audio_sink.Callback,
	user: rawptr,
) -> (ok: bool, latency_frames: u64) {
	sink := cast(^Preview_Sink)data
	if sink == nil {
		return false, 0
	}
	sink.callback = callback
	sink.user = user
	config := ma.device_config_init(ma.device_type.playback)
	config.playback.format = .s16
	config.playback.channels = channels
	config.sampleRate = rate
	config.dataCallback = preview_audio_callback
	config.pUserData = data
	device_id: ma.device_id
	if id, found := audio_device_id(.Playback, settings.app_settings.output_device); found {
		device_id = id
		config.playback.pDeviceID = &device_id
	} else if settings.app_settings.output_device != "" {
		fmt.eprintln("preview audio: output device not found, using default:", settings.app_settings.output_device)
	}
	result := ma.device_init(audio_context(), &config, &sink.device)
	if result != .SUCCESS {
		fmt.eprintln("preview audio: device init failed:", result)
		return false, 0
	}
	if preview_device_name != "" {
		delete(preview_device_name)
	}
	preview_device_name = strings.clone(settings.app_settings.output_device)
	return true,
		u64(sink.device.playback.internalPeriodSizeInFrames) *
		u64(max(sink.device.playback.internalPeriods, 1))
}

preview_sink_start :: proc(data: rawptr) -> bool {
	sink := cast(^Preview_Sink)data
	if sink == nil {
		return false
	}
	return ma.device_start(&sink.device) == .SUCCESS
}

preview_sink_stop :: proc(data: rawptr) {
	sink := cast(^Preview_Sink)data
	if sink == nil {
		return
	}
	ma.device_stop(&sink.device)
}

preview_sink_close :: proc(data: rawptr) {
	sink := cast(^Preview_Sink)data
	if sink == nil {
		return
	}
	ma.device_uninit(&sink.device)
}

preview_sink_position :: proc(data: rawptr) -> u64 {
	_ = data
	return preview_audio_engine.read_position(preview_audio_ensure())
}

preview_audio_callback :: proc "c" (device: ^ma.device, output, _: rawptr, frame_count: u32) {
	context = runtime.default_context()
	sink := cast(^Preview_Sink)device.pUserData
	if sink == nil || sink.callback == nil || output == nil || frame_count == 0 {
		return
	}
	sink.callback(sink.user, cast([^]i16)output, device.playback.channels, frame_count)
}

preview_audio_refresh_device :: proc() {
	port := preview_audio_sink()
	if port.failed {
		audio_sink.reset(port)
		if preview_device_name != "" {
			delete(preview_device_name)
			preview_device_name = ""
		}
		return
	}
	if port.opened && preview_device_name != settings.app_settings.output_device {
		audio_sink.reset(port)
		delete(preview_device_name)
		preview_device_name = ""
	}
}

preview_audio_play :: proc(
	tracks: []Preview_Audio_Track,
	speed, output_start, output_span: f64,
	wait_for_buffer := false,
	start_device := true,
) -> bool {
	preview_audio_refresh_device()
	return preview_audio_engine.play(
		preview_audio_ensure(),
		tracks,
		speed,
		output_start,
		output_span,
		wait_for_buffer,
		start_device,
	)
}

preview_audio_prepare :: proc(
	tracks: []Preview_Audio_Track,
	speed, output_start, output_span: f64,
) -> bool {
	preview_audio_refresh_device()
	return preview_audio_engine.prepare(
		preview_audio_ensure(),
		tracks,
		speed,
		output_start,
		output_span,
	)
}

preview_audio_cancel_pending :: proc() {
	preview_audio_engine.cancel_pending(preview_audio_ensure())
}

preview_audio_pending_ready :: proc() -> bool {
	return preview_audio_engine.pending_ready(preview_audio_ensure())
}

preview_audio_activate_pending :: proc(output_position: f64) -> bool {
	return preview_audio_engine.activate_pending(preview_audio_ensure(), output_position)
}

preview_audio_stop :: proc() {
	preview_audio_engine.stop(preview_audio_ensure())
}

preview_audio_start :: proc() -> bool {
	return preview_audio_engine.start(preview_audio_ensure())
}

preview_audio_start_at :: proc(output_position: f64) -> bool {
	return preview_audio_engine.start_at(preview_audio_ensure(), output_position)
}

preview_audio_buffered_seconds :: proc() -> f64 {
	return preview_audio_engine.buffered_seconds(preview_audio_ensure())
}

preview_audio_position :: proc() -> f64 {
	return preview_audio_engine.position(preview_audio_ensure())
}

preview_audio_starved_seconds :: proc() -> f64 {
	return preview_audio_engine.starved_seconds(preview_audio_ensure())
}

preview_audio_eof :: proc() -> bool {
	return preview_audio_engine.eof(preview_audio_ensure())
}

preview_audio_active :: proc() -> bool {
	return preview_audio_engine.active(preview_audio_ensure())
}

preview_audio_shutdown :: proc() {
	if preview_audio_ready {
		preview_audio_engine.shutdown(&preview_audio_engine_state)
		preview_audio_ready = false
	}
	preview_sink = {}
	if preview_device_name != "" {
		delete(preview_device_name)
		preview_device_name = ""
	}
}

preview_audio_test :: proc(path: string) -> (ok: bool, max_error_ms: f64, buffered_s: f64) {
	if path == "" {
		return false, 0, 0
	}
	engine := preview_audio_ensure()
	tests := [1]Preview_Audio_Track {
		{path = path, start = 0, span = 1.0, delay = 0, gain = 1},
	}
	if !preview_audio_play(tests[:], 1, 0, 1.0, true) {
		return false, 0, 0
	}
	defer preview_audio_stop()

	started := time.now()
	max_error := 0.0
	deadline := time.now()
	for time.since(deadline) < 4 * time.Second {
		if preview_audio_engine.current_failed(engine) {
			return false, max_error * 1000, 0
		}
		position := preview_audio_position()
		elapsed := time.duration_seconds(time.since(started))
		max_error = max(max_error, abs(position - elapsed))
		if position > 0.6 {
			return true, max_error * 1000, preview_audio_buffered_seconds()
		}
		time.sleep(10 * time.Millisecond)
	}
	return false, max_error * 1000, 0
}
