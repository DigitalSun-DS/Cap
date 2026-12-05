package headless

import "core:os"
import "core:time"

import "../audio_sink"
import "../editor_document"
import "../ffmpeg"
import "../harness"
import "../media"
import "../media_ffmpeg"
import "../model"
import "../playback_engine"
import "../preview_audio_engine"
import "../preview_policy"
import "../scrub"
import "../thumbs"

run_project :: proc(path: string, keep := false) {
	harness.test_begin("project", .Software)
	if path == "" {
		harness.test_abort("pass --open <video>")
		return
	}
	duration, width, height, fps, has_audio, probe_err := ffmpeg.probe_media(path)
	if probe_err != "" {
		harness.test_abort("probe: %s", probe_err)
		delete(probe_err)
		return
	}
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	source := model.timeline_add_source(&timeline, path, duration, f64(width), f64(height), fps, model.audio_state_from_probe(has_audio))
	track := model.timeline_add_track(&timeline, .Media)
	mid := clamp(duration * 0.5, 0, max(duration - model.MIN_CLIP_SECONDS, 0))
	_ = model.track_add_clip(model.timeline_track(&timeline, track), source, 0, mid, 1)
	if duration > mid + model.MIN_CLIP_SECONDS {
		_ = model.track_add_clip(model.timeline_track(&timeline, track), source, mid, duration, 1)
	}

	project_path := harness.test_path("project-test.capodin.json")
	defer delete(project_path)
	if !keep {
		defer os.remove(project_path)
	}
	ok, err := model.project_save(project_path, &timeline, "project-test")
	if !harness.test_require(ok, "save: %s", err) {
		harness.test_end()
		return
	}
	loaded, name, loaded_ok, load_err := model.project_load(project_path)
	defer model.timeline_clear(&loaded)
	defer delete(name)
	if !harness.test_require(loaded_ok, "load: %s", load_err) {
		harness.test_end()
		return
	}
	harness.test_metric("sources", f64(len(loaded.sources)))
	harness.test_metric("clips", f64(len(model.timeline_media_clips(&loaded))))
	harness.test_metric("duration_s", model.timeline_duration(&loaded))
	_ = harness.test_require(len(loaded.sources) == len(timeline.sources), "the source count changed")
	_ = harness.test_require(
		len(model.timeline_media_clips(&loaded)) == len(model.timeline_media_clips(&timeline)),
		"the clip count changed",
	)
	_ = harness.test_require(abs(model.timeline_duration(&loaded) - model.timeline_duration(&timeline)) < 1e-6, "the duration changed")
	harness.test_end()
}

run_decode_ffmpeg :: proc(path: string) {
	harness.test_begin("decode-ffmpeg", .Software)
	if path == "" {
		harness.test_abort("pass --open <video>")
		return
	}
	session: media_ffmpeg.Session
	defer media_ffmpeg.session_close(&session)
	opened, open_err := media_ffmpeg.session_open(&session, path, 320)
	if !harness.test_require(opened, "open: %s", media.error_text(&open_err)) {
		harness.test_end()
		return
	}
	info := media_ffmpeg.session_info(&session)
	harness.test_metric("width", f64(info.out_w))
	harness.test_metric("height", f64(info.out_h))
	harness.test_metric("fps", info.fps)
	if !harness.test_require(info.out_w > 0 && info.out_h > 0, "the source has a frame size") {
		harness.test_end()
		return
	}
	if !harness.test_require(media_ffmpeg.session_seek(&session, 0.1), "seek to 0.1 s") {
		harness.test_end()
		return
	}

	frame := make([]u32, info.out_w * info.out_h)
	defer delete(frame)
	frames := 0
	last_pts: i64 = -1
	for frames < 5 {
		pts, _, ok := media_ffmpeg.session_read(&session, frame)
		if !ok {
			break
		}
		if last_pts >= 0 && !harness.test_require(pts > last_pts, "frame timestamps advance") {
			break
		}
		last_pts = pts
		frames += 1
	}
	harness.test_metric("frames", f64(frames))
	harness.test_metric("last_pts", f64(last_pts))
	_ = harness.test_require(frames == 5, "five frames decoded after the seek")

	eof := false
	for _ in 0 ..< 4096 {
		if _, _, ok := media_ffmpeg.session_read(&session, frame); !ok {
			eof = true
			break
		}
		frames += 1
	}
	harness.test_metric("total_frames", f64(frames))
	_ = harness.test_require(eof, "the source reports end of stream")
	harness.test_end()
}

never_open :: proc(data: rawptr, path: string, out_w: u32) -> (bool, media.Error) {
	return false, media.make_error("backend unavailable")
}

never_info :: proc(data: rawptr) -> media.Info {
	return {}
}

never_seek :: proc(data: rawptr, seconds: f64) -> bool {
	return false
}

never_read :: proc(data: rawptr, dst: []u32) -> (pts, dur: i64, ok: bool) {
	return 0, 0, false
}

never_close :: proc(data: rawptr) {}

late_open :: proc(data: rawptr, path: string, out_w: u32) -> (bool, media.Error) {
	return true, {}
}

late_info :: proc(data: rawptr) -> media.Info {
	return {out_w = 320, out_h = 180, fps = 30}
}

late_seek :: proc(data: rawptr, seconds: f64) -> bool {
	return true
}

late_read :: proc(data: rawptr, dst: []u32) -> (pts, dur: i64, ok: bool) {
	return 0, 0, false
}

late_close :: proc(data: rawptr) {}

run_player_engine :: proc(path: string) {
	harness.test_begin("player-engine", .Software)
	if path == "" {
		harness.test_abort("pass --open <video>")
		return
	}
	session: media_ffmpeg.Session
	defer media_ffmpeg.session_close(&session)
	unavailable := media.Source {
		open  = never_open,
		info  = never_info,
		seek  = never_seek,
		read  = never_read,
		close = never_close,
	}
	fallback := media.new_fallback([]media.Source{unavailable, media_ffmpeg.source(&session)})
	engine: playback_engine.Engine
	playback_engine.init(
		&engine,
		model.DEFAULT_PLAYBACK_CONFIG,
		320,
		preview_policy.PREVIEW_MAX_HEIGHT,
		false,
		media.source(&fallback),
		{},
		{},
	)
	defer playback_engine.shutdown(&engine)

	playback_engine.play(&engine, path, 0, 1, 320, 180)
	frames := 0
	for _ in 0 ..< 4 {
		_ = playback_engine.pump(&engine, false)
	}
	now := 0.0
	target := 0.0
	for _ in 0 ..< 40 {
		if playback_engine.update(&engine, now, path, target, 1, false) {
			frames += 1
		}
		now += 1.0 / 30.0
		target += 1.0 / 30.0
		_ = playback_engine.pump(&engine, false)
	}
	stats := playback_engine.stats(&engine)
	harness.test_metric("frames", f64(frames))
	harness.test_metric("presents", f64(stats.frames))
	harness.test_metric("drops", f64(stats.drops))
	harness.test_metric("seeks", f64(stats.seeks))
	_ = harness.test_require(!playback_engine.failed(&engine), "the fallback source did not fail")
	_ = harness.test_require(frames >= 10, "the engine presented fallback frames")

	late_session: media_ffmpeg.Session
	defer media_ffmpeg.session_close(&late_session)
	late := media.Source {
		open  = late_open,
		info  = late_info,
		seek  = late_seek,
		read  = late_read,
		close = never_close,
	}
	late_fallback := media.new_fallback(
		[]media.Source{late, media_ffmpeg.source(&late_session)},
	)
	late_engine: playback_engine.Engine
	playback_engine.init(
		&late_engine,
		model.DEFAULT_PLAYBACK_CONFIG,
		320,
		preview_policy.PREVIEW_MAX_HEIGHT,
		false,
		media.source(&late_fallback),
		{},
		{},
	)
	defer playback_engine.shutdown(&late_engine)

	playback_engine.play(&late_engine, path, 0, 1, 320, 180)
	read_frames := 0
	for _ in 0 ..< 4 {
		_ = playback_engine.pump(&late_engine, false)
	}
	now = 0
	target = 0
	for _ in 0 ..< 40 {
		if playback_engine.update(&late_engine, now, path, target, 1, false) {
			read_frames += 1
		}
		now += 1.0 / 30.0
		target += 1.0 / 30.0
		_ = playback_engine.pump(&late_engine, false)
	}
	harness.test_metric("read_frames", f64(read_frames))
	_ = harness.test_require(!playback_engine.failed(&late_engine), "the read fallback did not fail")
	_ = harness.test_require(read_frames >= 10, "the engine presented read-fallback frames")
	harness.test_end()
}

run_scrub_engine :: proc(path: string) {
	harness.test_begin("scrub-engine", .Software)
	if path == "" {
		harness.test_abort("pass --open <video>")
		return
	}

	session: media_ffmpeg.Session
	defer media_ffmpeg.session_close(&session)
	unavailable := media.Source {
		open  = never_open,
		info  = never_info,
		seek  = never_seek,
		read  = never_read,
		close = never_close,
	}
	fallback := media.new_fallback([]media.Source{unavailable, media_ffmpeg.source(&session)})
	service: scrub.Service
	scrub.init(&service, media.source(&fallback))
	defer scrub.shutdown(&service)

	times := [4]f64{0.1, 0.5, 0.9, 0.1}
	frames := 0
	width := 0
	height := 0
	requests := 0
	cached := 0
	for at, index in times {
		before := scrub.stats(&service).reads
		scrub.request(&service, 0, path, at, 30, 320)
		requests += 1
		if !harness.test_require(scrub.step(&service), "request at %.2f s was not processed", at) {
			continue
		}
		frame, source, _, ok := scrub.take(&service)
		if !harness.test_require(ok, "frame at %.2f s", at) {
			continue
		}
		after := scrub.stats(&service).reads
		scrub.release(&service)
		if !harness.test_require(source == 0, "frame source %d", source) {
			continue
		}
		frames += 1
		width = frame.width
		height = frame.height
		if index == len(times) - 1 && after == before {
			cached = 1
		}
	}

	late_session: media_ffmpeg.Session
	defer media_ffmpeg.session_close(&late_session)
	late := media.Source {
		open  = late_open,
		info  = late_info,
		seek  = late_seek,
		read  = late_read,
		close = never_close,
	}
	late_fallback := media.new_fallback(
		[]media.Source{late, media_ffmpeg.source(&late_session)},
	)
	late_service: scrub.Service
	scrub.init(&late_service, media.source(&late_fallback))
	defer scrub.shutdown(&late_service)

	fallback_reads := 0
	scrub.request(&late_service, 0, path, 0.2, 30, 320)
	if harness.test_require(scrub.step(&late_service), "the read-fallback request was not processed") {
		if _, _, _, ok := scrub.take(&late_service); harness.test_require(ok, "the read-fallback frame was not ready") {
			scrub.release(&late_service)
			fallback_reads = 1
		}
	}

	stats := scrub.stats(&service)
	harness.test_metric("frames", f64(frames))
	harness.test_metric("width", f64(width))
	harness.test_metric("height", f64(height))
	harness.test_metric("requests", f64(requests))
	harness.test_metric("reads", f64(stats.reads))
	harness.test_metric("cached", f64(cached))
	harness.test_metric("fallback_reads", f64(fallback_reads))
	_ = harness.test_require(frames == len(times), "every request produced a frame")
	_ = harness.test_require(stats.requests == len(times), "every request was queued once")
	_ = harness.test_require(!stats.hardware, "the FFmpeg source is used")
	harness.test_end()
}

run_edit :: proc(path: string) {
	harness.test_begin("edit", .Software)
	if path == "" {
		harness.test_abort("pass --open <video>")
		return
	}
	duration, width, height, fps, has_audio, probe_err := ffmpeg.probe_media(path)
	if probe_err != "" {
		harness.test_abort("probe: %s", probe_err)
		delete(probe_err)
		return
	}
	if duration < model.MIN_CLIP_SECONDS * 8 {
		harness.test_abort("the clip is too short for an edit sequence")
		return
	}

	timeline: model.Timeline
	source := model.timeline_add_source(&timeline, path, duration, f64(width), f64(height), fps, model.audio_state_from_probe(has_audio))
	track := model.timeline_add_track(&timeline, .Media)
	full := min(duration, 3.0)
	_ = model.track_add_clip(model.timeline_track(&timeline, track), source, 0, full, 1)

	document: editor_document.Document
	editor_document.init(&document)
	defer editor_document.clear(&document)
	_ = editor_document.adopt_timeline(&document, &timeline)

	editor_document.push_undo(&document)
	if !harness.test_require(model.track_trim_end(editor_document.track(&document), document.timeline.sources[:], 0, full * 0.8), "trim the clip") {
		harness.test_end()
		return
	}
	_ = editor_document.commit_edit(&document)
	trimmed := editor_document.duration(&document)
	if !harness.test_require(abs(trimmed - full * 0.8) < 1e-6, "the trim shortens the timeline") {
		harness.test_end()
		return
	}

	split_at := trimmed * 0.5
	_ = editor_document.seek(&document, split_at)
	split := editor_document.split(&document, {})
	if !harness.test_require(split.changed && document.selected == 1, "split at the playhead") {
		harness.test_end()
		return
	}
	if !harness.test_require(editor_document.clip_count(&document) == 2, "the split adds a clip") {
		harness.test_end()
		return
	}
	_ = harness.test_require(
		abs(editor_document.duration(&document) - trimmed) < 1e-6,
		"the split preserves the duration",
	)

	deleted := editor_document.delete_selected(&document, {})
	if !harness.test_require(deleted.changed, "delete the selected clip") {
		harness.test_end()
		return
	}
	_ = harness.test_require(editor_document.clip_count(&document) == 1, "the delete removes the clip")

	if !harness.test_require(editor_document.undo(&document, {}).changed, "undo the delete") {
		harness.test_end()
		return
	}
	_ = harness.test_require(editor_document.clip_count(&document) == 2, "undo restores the deleted clip")

	if !harness.test_require(editor_document.undo(&document, {}).changed, "undo the split") {
		harness.test_end()
		return
	}
	_ = harness.test_require(editor_document.clip_count(&document) == 1, "undo merges the split")
	_ = harness.test_require(
		abs(editor_document.duration(&document) - trimmed) < 1e-6,
		"undo restores the trimmed duration",
	)

	if !harness.test_require(editor_document.redo(&document, {}).changed, "redo the split") {
		harness.test_end()
		return
	}
	if !harness.test_require(editor_document.clip_count(&document) == 2, "redo splits again") {
		harness.test_end()
		return
	}

	project_path := harness.test_path("edit-test.capodin.json")
	defer delete(project_path)
	defer os.remove(project_path)
	ok, save_err := model.project_save(project_path, &document.timeline, "edit-test")
	if !harness.test_require(ok, "save: %s", save_err) {
		harness.test_end()
		return
	}
	loaded, name, loaded_ok, load_err := model.project_load(project_path)
	defer model.timeline_clear(&loaded)
	defer delete(name)
	if !harness.test_require(loaded_ok, "load: %s", load_err) {
		harness.test_end()
		return
	}
	loaded_clips := model.timeline_media_clips(&loaded)
	_ = harness.test_require(len(loaded_clips) == 2, "the saved project keeps both clips")
	_ = harness.test_require(
		len(loaded_clips) == 2 &&
		abs(loaded_clips[0].source_in) < 1e-9 &&
		abs(loaded_clips[0].source_out - split_at) < 1e-6 &&
		abs(loaded_clips[1].source_in - split_at) < 1e-6,
		"the saved ranges survive the round trip",
	)

	harness.test_metric("clips", f64(editor_document.clip_count(&document)))
	harness.test_metric("duration_s", editor_document.duration(&document))
	harness.test_metric("undo_depth", f64(len(document.undo.items)))
	harness.test_metric("redo_depth", f64(len(document.redo.items)))
	harness.test_end()
}

run_thumbs :: proc(path: string) {
	harness.test_begin("thumbs", .Software)
	if path == "" {
		harness.test_abort("needs --open <video>")
		return
	}
	set: thumbs.Thumb_Set
	thumbs.thumbs_start(&set, path, 2.0)
	if !thumbs.thumbs_wait(&set, 20 * time.Second) {
		thumbs.thumbs_stop(&set)
		harness.test_abort("timed out waiting for the filmstrip")
		return
	}
	ready := thumbs.thumbs_ready(&set)
	harness.test_metric("count", f64(set.count))
	harness.test_metric("fps", set.fps)
	_ = harness.test_require(ready, "the filmstrip did not produce a thumbnail")
	thumbs.thumbs_stop(&set)
	harness.test_end()
}

Preview_Engine_Sink :: struct {
	running:   bool,
	fail_open: bool,
	latency:   u64,
	consumed:  u64,
	callback:  audio_sink.Callback,
	user:      rawptr,
}

preview_engine_sink_open :: proc(
	data: rawptr,
	rate, channels: u32,
	callback: audio_sink.Callback,
	user: rawptr,
) -> (ok: bool, latency_frames: u64) {
	sink := cast(^Preview_Engine_Sink)data
	if sink == nil || sink.fail_open {
		return false, 0
	}
	sink.callback = callback
	sink.user = user
	return true, sink.latency
}

preview_engine_sink_start :: proc(data: rawptr) -> bool {
	sink := cast(^Preview_Engine_Sink)data
	if sink == nil {
		return false
	}
	sink.running = true
	return true
}

preview_engine_sink_stop :: proc(data: rawptr) {
	sink := cast(^Preview_Engine_Sink)data
	if sink != nil {
		sink.running = false
	}
}

preview_engine_sink_close :: proc(data: rawptr) {
	preview_engine_sink_stop(data)
}

preview_engine_sink_position :: proc(data: rawptr) -> u64 {
	sink := cast(^Preview_Engine_Sink)data
	if sink == nil {
		return 0
	}
	engine := cast(^preview_audio_engine.Engine)sink.user
	if engine == nil {
		return 0
	}
	return preview_audio_engine.read_position(engine)
}

preview_engine_sink_device :: proc(sink: ^Preview_Engine_Sink) -> audio_sink.Device {
	return {
		data = rawptr(sink),
		open = preview_engine_sink_open,
		start = preview_engine_sink_start,
		stop = preview_engine_sink_stop,
		close = preview_engine_sink_close,
		position = preview_engine_sink_position,
	}
}

preview_engine_sink_drain :: proc(sink: ^Preview_Engine_Sink, frames: u32) -> u32 {
	if !sink.running || sink.callback == nil {
		return 0
	}
	buffer: [960 * preview_audio_engine.CHANNELS]i16
	count := min(int(frames), len(buffer) / preview_audio_engine.CHANNELS)
	sink.callback(sink.user, &buffer[0], preview_audio_engine.CHANNELS, u32(count))
	return u32(count)
}

preview_engine_sink_advance :: proc(sink: ^Preview_Engine_Sink, target: u64) {
	for sink.consumed < target {
		remaining := target - sink.consumed
		drained := preview_engine_sink_drain(sink, u32(min(remaining, 960)))
		if drained == 0 {
			return
		}
		sink.consumed += u64(drained)
	}
}

run_preview_audio_engine :: proc(path: string) {
	harness.test_begin("preview-audio-engine", .Software)
	if path == "" {
		harness.test_abort("pass --open <video>")
		return
	}

	sink: Preview_Engine_Sink
	engine: preview_audio_engine.Engine
	preview_audio_engine.init(
		&engine,
		preview_audio_engine.ffmpeg_factory(),
		preview_engine_sink_device(&sink),
		96000,
	)
	defer preview_audio_engine.shutdown(&engine)

	tracks := [1]preview_audio_engine.Track{{path = path, start = 0, span = 1.0, gain = 1}}
	if !preview_audio_engine.play(&engine, tracks[:], 1, 0, 1.0, true, true) {
		harness.test_abort("the preview audio session did not start")
		return
	}

	started := time.now()
	deadline := time.now()
	max_error := 0.0
	position := 0.0
	prepared := 0
	activated := 0
	for time.since(deadline) < 5 * time.Second {
		if preview_audio_engine.current_failed(&engine) {
			harness.test_abort("the preview audio worker failed")
			return
		}
		target := u64(time.duration_seconds(time.since(started)) * preview_audio_engine.RATE)
		preview_engine_sink_advance(&sink, target)
		position = preview_audio_engine.position(&engine)
		elapsed := time.duration_seconds(time.since(started))
		if position > 0.005 {
			max_error = max(max_error, abs(position - elapsed))
		}
		if prepared == 0 && position >= 0.45 {
			if preview_audio_engine.prepare(&engine, tracks[:], 1, 0.6, 0.4) {
				prepared = 1
			}
		}
		if prepared == 1 && activated == 0 && position >= 0.58 {
			if preview_audio_engine.activate_pending(&engine, 0.6) {
				activated = 1
			}
		}
		if position > 0.75 {
			break
		}
		time.sleep(10 * time.Millisecond)
	}

	harness.test_metric("position_s", position)
	harness.test_metric("max_clock_error_ms", max_error * 1000)
	harness.test_metric("buffered_s", preview_audio_engine.buffered_seconds(&engine))
	harness.test_metric("prepared", f64(prepared))
	harness.test_metric("activated", f64(activated))
	_ = harness.test_require(position > 0.7, "the audio position did not pass 0.7 s")
	_ = harness.test_require(activated == 1, "the prepared session did not activate")
	harness.test_end()
}
