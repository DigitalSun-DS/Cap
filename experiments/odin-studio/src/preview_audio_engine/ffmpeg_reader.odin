package preview_audio_engine

import "core:fmt"
import "core:time"

import "../audio_graph"
import "../child"
import "../ffmpeg"

Ffmpeg_State :: struct {
	pipe: child.Child,
}

ffmpeg_factory :: proc() -> Reader_Factory {
	return {make = ffmpeg_make}
}

ffmpeg_make :: proc(_: rawptr) -> Reader {
	state := new(Ffmpeg_State)
	return {
		data = rawptr(state),
		spawn = ffmpeg_spawn,
		poll = ffmpeg_poll,
		read = ffmpeg_read,
		kill = ffmpeg_kill,
		wait = ffmpeg_wait,
		close = ffmpeg_close,
	}
}

ffmpeg_spawn :: proc(data: rawptr, tracks: []Track, speed, output_span: f64) -> bool {
	state := cast(^Ffmpeg_State)data
	if state == nil {
		return false
	}
	valid: [3]int
	valid_count := 0
	for track, index in tracks {
		if track.path != "" && track.span > 0 && track.gain > 0 {
			valid[valid_count] = index
			valid_count += 1
		}
	}
	if valid_count == 0 {
		return false
	}

	owned: [dynamic]string
	defer {
		for text in owned {
			delete(text)
		}
		delete(owned)
	}
	args: [dynamic]string
	defer delete(args)

	append(&args, ffmpeg.ffmpeg_path(), "-hide_banner", "-loglevel", "error")
	for index in valid[:valid_count] {
		track := tracks[index]
		start := fmt.aprintf("%.6f", max(track.start, 0))
		span := fmt.aprintf("%.6f", track.span)
		append(&owned, start, span)
		append(&args, "-ss", start, "-t", span, "-i", track.path)
	}

	tempo := audio_graph.filter(speed)
	defer if tempo != "" {
		delete(tempo)
	}
	graph := audio_graph.graph(tracks, valid[:valid_count], tempo, output_span)
	defer delete(graph)

	channels := fmt.aprintf("%d", CHANNELS)
	rate := fmt.aprintf("%d", RATE)
	append(&owned, channels, rate)
	append(
		&args,
		"-filter_complex", graph,
		"-map", "[mix]",
		"-vn",
		"-ac", channels,
		"-ar", rate,
		"-f", "s16le",
		"-acodec", "pcm_s16le",
		"-",
	)

	pipe, started, err := child.spawn(args[:])
	if !started {
		fmt.eprintln("preview audio: ffmpeg start failed:", err)
		delete(err)
		return false
	}
	state.pipe = pipe
	return true
}

ffmpeg_poll :: proc(data: rawptr) -> (has_data, exited: bool) {
	state := cast(^Ffmpeg_State)data
	return child.poll(&state.pipe)
}

ffmpeg_read :: proc(data: rawptr, dst: []u8) -> (n: int, ok: bool) {
	state := cast(^Ffmpeg_State)data
	return child.read(&state.pipe, dst)
}

ffmpeg_kill :: proc(data: rawptr) {
	state := cast(^Ffmpeg_State)data
	child.kill(&state.pipe)
}

ffmpeg_wait :: proc(data: rawptr, timeout: time.Duration) -> (exited: bool, code: int) {
	state := cast(^Ffmpeg_State)data
	process, err := child.wait(&state.pipe, timeout)
	if err != nil {
		return false, 0
	}
	return process.exited, process.exit_code
}

ffmpeg_close :: proc(data: rawptr) {
	state := cast(^Ffmpeg_State)data
	if state == nil {
		return
	}
	child.close(&state.pipe)
	free(state)
}
