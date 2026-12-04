package export

import "core:fmt"
import "core:math"
import "core:os"
import "core:os/os2"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:time"

import "../audio_graph"
import "../child"
import "../ffmpeg"
import "../model"
import "../project_io"
import "../scene"

SUITE_PATH :: "src/export"

@(private="package")
error_tail_limit :: 500

@(private="package")
duration_tolerance :: 0.05

@(private="package")
source_needs_probe :: proc(source: model.Timeline_Source) -> bool {
	return source.width <= 0 ||
		source.height <= 0 ||
		source.fps <= 0 ||
		!ffmpeg.is_finite(source.duration) ||
		source.duration <= 0 ||
		source.audio_state == .Unknown
}

Render_Control :: struct {
	mutex:        sync.Mutex,
	progress:     f64,
	cancel:       bool,
	process:      os2.Process,
	has_process:  bool,
	on_progress:  proc(ctx: rawptr, progress: f64),
	progress_ctx: rawptr,
}

Export_Options :: struct {
	bits_per_pixel: f64,
}

control_progress :: proc(control: ^Render_Control) -> f64 {
	if control == nil {
		return 0
	}
	sync.lock(&control.mutex)
	defer sync.unlock(&control.mutex)
	return clamp(control.progress, 0, 1)
}

control_set_progress :: proc(control: ^Render_Control, progress: f64) {
	if control == nil {
		return
	}
	clamped := clamp(progress, 0, 1)
	sync.lock(&control.mutex)
	control.progress = clamped
	sink := control.on_progress
	ctx := control.progress_ctx
	sync.unlock(&control.mutex)
	if sink != nil {
		sink(ctx, clamped)
	}
}

control_cancel :: proc(control: ^Render_Control) {
	if control == nil {
		return
	}
	sync.lock(&control.mutex)
	control.cancel = true
	sync.unlock(&control.mutex)
}

control_cancelled :: proc(control: ^Render_Control) -> bool {
	if control == nil {
		return false
	}
	sync.lock(&control.mutex)
	defer sync.unlock(&control.mutex)
	return control.cancel
}

render :: proc(
	timeline: ^model.Timeline,
	output: string,
	options := Export_Options{},
) -> (
	ok: bool,
	err: string,
) {
	return render_controlled(timeline, output, nil, options)
}

render_controlled :: proc(
	timeline: ^model.Timeline,
	output: string,
	control: ^Render_Control,
	options := Export_Options{},
) -> (
	ok: bool,
	err: string,
) {
	if timeline == nil || len(timeline.sources) == 0 {
		return false, fmt.aprintf("no sources to export")
	}
	plan, plan_ok := plan_build(timeline)
	defer plan_destroy(&plan)
	if !plan_ok {
		return false, fmt.aprintf("no clips to export")
	}
	sources := timeline.sources[:]
	if output == "" {
		return false, fmt.aprintf("output path is empty")
	}

	staging := fmt.aprintf("%s.partial.mp4", output)
	defer delete(staging)
	_ = os.remove(staging)
	completed := false
	defer {
		if !completed {
			_ = os.remove(staging)
		}
	}

	resolved, resolve_ok, resolve_err := plan_resolve_sources(&plan, sources)
	if !resolve_ok {
		return false, resolve_err
	}
	defer delete(resolved)

	first := resolved[plan.segments[0].source]
	out_width := first.width & ~int(1)
	out_height := first.height & ~int(1)
	if out_width < 2 || out_height < 2 {
		return false, fmt.aprintf("the first clip's source is too small to export")
	}

	segments := plan.segments
	zoom_chunks, _ := build_zoom_chunks(
		timeline,
		plan.program_track,
		plan.total_duration,
		out_width,
		out_height,
		first.fps,
	)
	defer delete(zoom_chunks)
	filter_builder := strings.builder_make()
	defer strings.builder_destroy(&filter_builder)
	write_filter_graph(
		&filter_builder,
		&plan,
		resolved[:],
		zoom_chunks[:],
		out_width,
		out_height,
		first.fps,
	)
	filter := strings.to_string(filter_builder)

	total_duration := plan.total_duration

	args: [dynamic]string
	defer delete(args)
	append(
		&args,
		ffmpeg.ffmpeg_path(),
		"-hide_banner",
		"-loglevel",
		"warning",
		"-progress",
		"pipe:1",
		"-nostats",
	)
	for segment in segments {
		append(&args, "-i", resolved[segment.source].path)
	}
	for layer in plan.layers {
		for segment in layer.segments {
			append(&args, "-i", resolved[segment.source].path)
		}
	}
	for audio in plan.audio {
		append(&args, "-i", resolved[audio.source].path)
	}
	filter_path := fmt.aprintf("%s.filter.txt", staging)
	defer delete(filter_path)
	if write_err := os2.write_entire_file(filter_path, transmute([]u8)filter); write_err != nil {
		return false, fmt.aprintf("could not write the export filter graph: %v", write_err)
	}
	defer os.remove(filter_path)
	append(&args, "-filter_complex_script", filter_path)
	append(&args, "-map", "[vout]")
	if plan_mixes_audio(&plan) || plan_pads_audio(&plan) {
		append(&args, "-map", "[aoutmix]")
	} else {
		append(&args, "-map", "[aout]")
	}
	kind := ffmpeg.encoder_pick()
	bitrate_args: ffmpeg.Encoder_Export_Args
	defer ffmpeg.encoder_export_args_destroy(&bitrate_args)
	if options.bits_per_pixel > 0 && first.fps > 0 {
		bitrate := int(f64(out_width * out_height * first.fps) * options.bits_per_pixel)
		if bitrate > 0 {
			bitrate_args = ffmpeg.encoder_export_bitrate_args(kind, bitrate)
		}
	}
	if len(bitrate_args.values) > 0 {
		append(&args, ..bitrate_args.values[:])
	} else {
		append(&args, ..ffmpeg.encoder_export_args(kind))
	}
	append(&args, "-c:a", "aac", "-b:a", "192k")

	fps_buf: [16]u8
	fps_arg := ""
	if first.fps > 0 {
		fps_arg = fmt.bprintf(fps_buf[:], "%d", first.fps)
		append(&args, "-fps_mode", "cfr", "-r", fps_arg)
	}
	append(&args, "-movflags", "+faststart", "-y", staging)

	if control_cancelled(control) {
		return false, fmt.aprintf("export cancelled")
	}

	spawned, started, spawn_err := child.spawn_stderr(args[:])
	if !started {
		defer delete(spawn_err)
		return false, fmt.aprintf("ffmpeg could not start: %v", spawn_err)
	}
	defer child.close(&spawned)
	stdout_r := spawned.stdout
	stderr_r := spawned.stderr
	process := spawned.process

	if control != nil {
		sync.lock(&control.mutex)
		control.process = process
		control.has_process = true
		control.progress = 0
		sync.unlock(&control.mutex)
	}

	buf: [4096]u8
	tail_buf: [error_tail_limit]u8
	tail_len := 0
	line_buf: [128]u8
	line_len := 0

	stdout_done, stderr_done, cancelled, have_state := false, false, false, false
	state: os2.Process_State
	wait_err: os2.Error

	for !stdout_done || !stderr_done {
		drained := false

		if !stdout_done {
			has_data, peek_err := os2.pipe_has_data(stdout_r)
			if peek_err != nil {
				stdout_done = true
			} else if has_data {
				n, read_err := os2.read(stdout_r, buf[:])
				if n > 0 {
					drained = true
					line_len = consume_progress(buf[:n], line_buf[:], line_len, control, total_duration)
				}
				if read_err != nil {
					stdout_done = true
				}
			}
		}

		if !stderr_done {
			has_data, peek_err := os2.pipe_has_data(stderr_r)
			if peek_err != nil {
				stderr_done = true
			} else if has_data {
				n, read_err := os2.read(stderr_r, buf[:])
				if n > 0 {
					drained = true
					tail_len = append_stderr_tail(tail_buf[:], tail_len, buf[:n])
				}
				if read_err != nil {
					stderr_done = true
				}
			}
		}

		if control != nil && !cancelled && control_cancelled(control) {
			cancelled = true
			sync.lock(&control.mutex)
			if control.has_process {
				_ = os2.process_kill(control.process)
			}
			sync.unlock(&control.mutex)
		}

		if drained {
			continue
		}
		if stdout_done && stderr_done {
			break
		}

		time.sleep(5 * time.Millisecond)
		if !have_state {
			checked, check_err := os2.process_wait(process, timeout=0)
			if check_err == nil {
				state = checked
				have_state = true
			}
		}
		// PeekNamedPipe can keep reporting an empty pipe without an EOF once the
		// child is gone, so a zero-timeout wait decides when to stop reading.
		if have_state && state.exited {
			stdout_done = true
			stderr_done = true
		}
	}

	if !have_state {
		if !cancelled && control_cancelled(control) {
			cancelled = true
			sync.lock(&control.mutex)
			if control.has_process {
				_ = os2.process_kill(control.process)
			}
			sync.unlock(&control.mutex)
		}
		state, wait_err = os2.process_wait(process)
	}
	if control != nil {
		sync.lock(&control.mutex)
		control.has_process = false
		control.process = {}
		sync.unlock(&control.mutex)
	}
	if cancelled || control_cancelled(control) {
		return false, fmt.aprintf("export cancelled")
	}
	if wait_err != nil {
		return false, fmt.aprintf("ffmpeg could not be waited on: %v", wait_err)
	}
	if !state.exited {
		return false, fmt.aprintf("ffmpeg did not exit")
	}
	if state.exit_code != 0 {
		return false, ffmpeg.process_failure("ffmpeg", state.exit_code, tail_buf[:tail_len])
	}

	if !os.exists(staging) {
		return false, fmt.aprintf("ffmpeg finished but did not create %s", staging)
	}
	if os.file_size_from_path(staging) <= 0 {
		return false, fmt.aprintf("ffmpeg created an empty file at %s", staging)
	}
	if rename_err := os.rename(staging, output); rename_err != nil {
		return false, fmt.aprintf("could not move the export into place: %v", rename_err)
	}
	completed = true
	return true, ""
}

// Validates the plan's source references and probes the metadata the graph
// needs (duration, size, embedded audio). The caller owns the returned copy.
plan_resolve_sources :: proc(
	plan: ^Render_Plan,
	sources: []model.Timeline_Source,
) -> (
	resolved: []model.Timeline_Source,
	ok: bool,
	err: string,
) {
	if seg_err := validate_segment_list(plan.segments, sources, "clip"); seg_err != "" {
		return nil, false, seg_err
	}
	for layer in plan.layers {
		if seg_err := validate_segment_list(layer.segments, sources, "layer clip"); seg_err != "" {
			return nil, false, seg_err
		}
	}
	for audio, index in plan.audio {
		if audio.source < 0 || audio.source >= len(sources) {
			return nil, false, fmt.aprintf(
				"audio clip %d references source %d, but there are %d sources",
				index,
				audio.source,
				len(sources),
			)
		}
		span := audio.source_out - audio.source_in
		if !ffmpeg.is_finite(audio.source_in) ||
		   !ffmpeg.is_finite(audio.source_out) ||
		   audio.source_in < 0 ||
		   span <= 0 {
			return nil, false, fmt.aprintf("audio clip %d has an invalid trim range", index)
		}
	}

	used := make([]bool, len(sources))
	defer delete(used)
	for segment in plan.segments {
		used[segment.source] = true
	}
	for layer in plan.layers {
		for segment in layer.segments {
			used[segment.source] = true
		}
	}
	for audio in plan.audio {
		used[audio.source] = true
	}

	owned := make([]model.Timeline_Source, len(sources))
	copy(owned, sources)
	failed := true
	defer if failed {
		delete(owned)
	}

	for &source, index in owned {
		if !used[index] {
			continue
		}
		if source.path == "" {
			return nil, false, fmt.aprintf("source %d has no path", index)
		}
		if !os.exists(source.path) {
			return nil, false, fmt.aprintf("source %d does not exist: %s", index, source.path)
		}

		if source_needs_probe(source) {
			duration, width, height, fps, has_audio, probe_err := ffmpeg.probe_media(source.path)
			if probe_err != "" {
				return nil, false, probe_err
			}
			_ = project_io.fill_source_info(
				&source,
				{
					duration = duration,
					width = width,
					height = height,
					fps = fps,
					audio_state = model.audio_state_from_probe(has_audio),
				},
			)
			if !ffmpeg.is_finite(source.duration) {
				source.duration = duration
			}
		}
		if source.width <= 0 || source.height <= 0 {
			return nil, false, fmt.aprintf("source %d has no usable video size", index)
		}
	}
	if len(plan.audio) >= MAX_PLAN_AUDIO_CLIPS {
		return nil, false, fmt.aprintf("the timeline has too many audio clips to export")
	}
	plan.audio = plan_audio_heard(plan.audio, owned[:])

	if seg_err := segment_list_duration_error(plan.segments, owned[:], "clip"); seg_err != "" {
		return nil, false, seg_err
	}
	for layer in plan.layers {
		if seg_err := segment_list_duration_error(layer.segments, owned[:], "layer clip"); seg_err != "" {
			return nil, false, seg_err
		}
	}
	for audio, index in plan.audio {
		source := owned[audio.source]
		if source.duration > 0 && audio.source_out > source.duration + duration_tolerance {
			return nil, false, fmt.aprintf(
				"audio clip %d ends at %.3f s, beyond source %d's %.3f s",
				index,
				audio.source_out,
				audio.source,
				source.duration,
			)
		}
	}
	failed = false
	return owned, true, ""
}

@(private="package")
plan_layer_segment_count :: proc(plan: ^Render_Plan) -> int {
	total := 0
	for layer in plan.layers {
		total += len(layer.segments)
	}
	return total
}

@(private="package")
validate_segment_list :: proc(
	segments: []scene.Segment,
	sources: []model.Timeline_Source,
	kind: string,
) -> string {
	for segment, index in segments {
		if err := validate_video_segment(segment, sources, kind, index); err != "" {
			return err
		}
	}
	return ""
}

@(private="package")
segment_list_duration_error :: proc(
	segments: []scene.Segment,
	sources: []model.Timeline_Source,
	kind: string,
) -> string {
	for segment, index in segments {
		if err := segment_duration_error(segment, sources, kind, index); err != "" {
			return err
		}
	}
	return ""
}

@(private="package")
validate_video_segment :: proc(
	segment: scene.Segment,
	sources: []model.Timeline_Source,
	kind: string,
	index: int,
) -> string {
	if segment.source < 0 || segment.source >= len(sources) {
		return fmt.aprintf(
			"%s %d references source %d, but there are %d sources",
			kind,
			index,
			segment.source,
			len(sources),
		)
	}
	if !ffmpeg.is_finite(segment.source_in) || !ffmpeg.is_finite(segment.source_out) {
		return fmt.aprintf("%s %d has a non-finite trim range", kind, index)
	}
	if segment.source_in < 0 {
		return fmt.aprintf("%s %d starts before zero", kind, index)
	}
	span := segment.source_out - segment.source_in
	if !ffmpeg.is_finite(span) || span <= 0 {
		return fmt.aprintf("%s %d has a non-positive source span", kind, index)
	}
	return ""
}

@(private="package")
segment_duration_error :: proc(
	segment: scene.Segment,
	sources: []model.Timeline_Source,
	kind: string,
	index: int,
) -> string {
	source := sources[segment.source]
	if source.duration > 0 && segment.source_out > source.duration + duration_tolerance {
		return fmt.aprintf(
			"%s %d ends at %.3f s, beyond source %d's %.3f s",
			kind,
			index,
			segment.source_out,
			segment.source,
			source.duration,
		)
	}
	if source.duration > 0 && segment.source_in >= source.duration {
		return fmt.aprintf(
			"%s %d starts at %.3f s, at or beyond source %d's %.3f s",
			kind,
			index,
			segment.source_in,
			segment.source,
			source.duration,
		)
	}
	return ""
}

@(private="package")
write_video_chain :: proc(
	builder: ^strings.Builder,
	input_index: int,
	segment: scene.Segment,
	width, height: int,
	output_start: f64,
	offset: bool,
) {
	speed := segment.speed
	if !ffmpeg.is_finite(speed) || speed <= 0 {
		speed = 1
	}
	fmt.sbprintf(
		builder,
		"[%d:v]trim=start=%.6f:end=%.6f,setpts=",
		input_index,
		segment.source_in,
		segment.source_out,
	)
	if speed == 1 {
		strings.write_string(builder, "PTS-STARTPTS")
	} else {
		fmt.sbprintf(builder, "(PTS-STARTPTS)/%.9f", speed)
	}
	if offset {
		fmt.sbprintf(builder, "+%.6f/TB", output_start)
	}
	fmt.sbprintf(
		builder,
		",scale=%d:%d:force_original_aspect_ratio=decrease,pad=%d:%d:(ow-iw)/2:(oh-ih)/2,setsar=1,format=yuv420p",
		width,
		height,
		width,
		height,
	)
}

@(private="package")
write_filter_graph :: proc(
	builder: ^strings.Builder,
	plan: ^Render_Plan,
	sources: []model.Timeline_Source,
	zoom: []Zoom_Chunk,
	width, height, fps: int,
) {
	segments := plan.segments
	for segment, index in segments {
		if index > 0 {
			strings.write_byte(builder, ';')
		}
		write_video_chain(builder, index, segment, width, height, 0, false)
		fmt.sbprintf(builder, "[v%d]", index)

		strings.write_byte(builder, ';')
		write_program_audio(builder, index, segment, sources[segment.source])
	}

	strings.write_byte(builder, ';')
	for index in 0 ..< len(segments) {
		fmt.sbprintf(builder, "[v%d]", index)
		fmt.sbprintf(builder, "[a%d]", index)
	}
	overlay_count := plan_layer_segment_count(plan)
	program_end := segments[len(segments) - 1].output_end
	pad_duration := max(plan.total_duration - program_end, 0)
	composed_label := "vout"
	if len(zoom) > 0 {
		composed_label = "vcomp"
	}
	if overlay_count == 0 {
		fmt.sbprintf(builder, "concat=n=%d:v=1:a=1[%s][aout]", len(segments), composed_label)
	} else {
		fmt.sbprintf(builder, "concat=n=%d:v=1:a=1[vprog][aout]", len(segments))
	}

	base_label := "vprog"
	if overlay_count > 0 && pad_duration > SPAN_EPSILON {
		// An upper layer may outlast the program track; preview shows black
		// underneath it, never a frozen program frame. trim/setpts leaves the
		// frame rate unset, so tpad's duration resolves to zero frames unless
		// fps pins it first.
		if fps > 0 {
			fmt.sbprintf(
				builder,
				";[vprog]fps=%d,tpad=stop_mode=add:stop_duration=%.6f:color=black[vbase]",
				fps,
				pad_duration,
			)
		} else {
			fmt.sbprintf(
				builder,
				";[vprog]tpad=stop_mode=add:stop_duration=%.6f:color=black[vbase]",
				pad_duration,
			)
		}
		base_label = "vbase"
	}

	overlay_index := 0
	for layer in plan.layers {
		for segment in layer.segments {
			strings.write_byte(builder, ';')
			write_video_chain(
				builder,
				len(segments) + overlay_index,
				segment,
				width,
				height,
				segment.output_start,
				true,
			)
			fmt.sbprintf(builder, "[l%d]", overlay_index)
			if overlay_index == 0 {
				fmt.sbprintf(builder, ";[%s]", base_label)
			} else {
				fmt.sbprintf(builder, ";[vlay%d]", overlay_index - 1)
			}
			fmt.sbprintf(
				builder,
				"[l%d]overlay=eof_action=pass:enable='between(t,%.6f,%.6f)'",
				overlay_index,
				segment.output_start,
				segment.output_end,
			)
			if overlay_index == overlay_count - 1 {
				fmt.sbprintf(builder, "[%s]", composed_label)
			} else {
				fmt.sbprintf(builder, "[vlay%d]", overlay_index)
			}
			overlay_index += 1
		}
	}
	if len(zoom) > 0 {
		total_frames := 0
		if fps > 0 {
			total_frames = int(math.round(plan.total_duration * f64(fps)))
		}
		write_zoom_stage(builder, zoom, width, height, fps, total_frames)
	}

	write_audio_mix(builder, plan, len(segments) + overlay_count)
}

// The audio half of the export graph without video chains, for hosts that
// render video elsewhere (the GPU export host). Inputs are the segment sources
// in order, then the audio-track clip sources.
@(private="package")
write_audio_graph :: proc(
	builder: ^strings.Builder,
	plan: ^Render_Plan,
	sources: []model.Timeline_Source,
) {
	segments := plan.segments
	for segment, index in segments {
		if index > 0 {
			strings.write_byte(builder, ';')
		}
		write_program_audio(builder, index, segment, sources[segment.source])
	}
	strings.write_byte(builder, ';')
	for index in 0 ..< len(segments) {
		fmt.sbprintf(builder, "[a%d]", index)
	}
	fmt.sbprintf(builder, "concat=n=%d:v=0:a=1[aout]", len(segments))
	write_audio_mix(builder, plan, len(segments))
}

// The label a host maps when it wants the mixed audio: the track mix exists
// only when there is something to mix or pad.
@(private="package")
audio_output_label :: proc(plan: ^Render_Plan) -> string {
	if plan_mixes_audio(plan) || plan_pads_audio(plan) {
		return "aoutmix"
	}
	return "aout"
}

@(private="package")
write_program_audio :: proc(
	builder: ^strings.Builder,
	index: int,
	segment: scene.Segment,
	source: model.Timeline_Source,
) {
	speed := segment.speed
	if !ffmpeg.is_finite(speed) || speed <= 0 {
		speed = 1
	}
	if source.audio_state == .Present {
		fmt.sbprintf(
			builder,
			"[%d:a]atrim=start=%.6f:end=%.6f,asetpts=PTS-STARTPTS,aresample=48000,aformat=sample_fmts=fltp:channel_layouts=stereo",
			index,
			segment.source_in,
			segment.source_out,
		)
		write_atempo(builder, speed)
		fmt.sbprintf(builder, "[a%d]", index)
	} else {
		duration := (segment.source_out - segment.source_in) / max(speed, 0.0001)
		fmt.sbprintf(
			builder,
			"anullsrc=channel_layout=stereo:sample_rate=48000,atrim=duration=%.6f,asetpts=PTS-STARTPTS,aformat=sample_fmts=fltp:channel_layouts=stereo[a%d]",
			duration,
			index,
		)
	}
}

@(private="package")
write_audio_mix :: proc(builder: ^strings.Builder, plan: ^Render_Plan, audio_input_base: int) {
	if !plan_mixes_audio(plan) {
		if plan_pads_audio(plan) {
			fmt.sbprintf(
				builder,
				";[aout]apad=whole_dur=%.6f,atrim=0:%.6f[aoutmix]",
				plan.total_duration,
				plan.total_duration,
			)
		}
		return
	}
	for audio, index in plan.audio {
		fmt.sbprintf(
			builder,
			";[%d:a]atrim=start=%.6f:end=%.6f,asetpts=PTS-STARTPTS,aresample=48000,aformat=sample_fmts=fltp:channel_layouts=stereo",
			audio_input_base + index,
			audio.source_in,
			audio.source_out,
		)
		write_atempo(builder, audio.speed)
		if abs(f64(audio.gain) - 1) > 0.0001 {
			fmt.sbprintf(builder, ",volume=%.6f", audio.gain)
		}
		// amix reads every input from its first sample, so the start offset has
		// to be real samples of silence; a shifted PTS changes nothing.
		if audio.output_start > 0.0005 {
			delay_ms := max(int(math.round(audio.output_start * 1000)), 1)
			fmt.sbprintf(builder, ",adelay=%d:all=1", delay_ms)
		}
		fmt.sbprintf(builder, "[m%d]", index)
	}

	strings.write_byte(builder, ';')
	strings.write_string(builder, "[aout]")
	for index in 0 ..< len(plan.audio) {
		fmt.sbprintf(builder, "[m%d]", index)
	}
	fmt.sbprintf(
		builder,
		"amix=inputs=%d:duration=first:dropout_transition=0:normalize=0,apad=whole_dur=%.6f,atrim=0:%.6f[aoutmix]",
		len(plan.audio) + 1,
		plan.total_duration,
		plan.total_duration,
	)
}

@(private="package")
write_atempo :: proc(builder: ^strings.Builder, speed: f64) {
	factors: [64]f64
	count := audio_graph.atempo_factors(speed, factors[:])
	for factor, index in factors[:count] {
		switch {
		case index == count - 1:
			fmt.sbprintf(builder, ",atempo=%.6f", factor)
		case factor == 2:
			strings.write_string(builder, ",atempo=2")
		case factor == 0.5:
			strings.write_string(builder, ",atempo=0.5")
		case:
			fmt.sbprintf(builder, ",atempo=%.6f", factor)
		}
	}
}

@(private="package")
consume_progress :: proc(
	data: []byte,
	line: []u8,
	line_len: int,
	control: ^Render_Control,
	total: f64,
) -> int {
	remaining := line_len
	for b in data {
		if b == '\n' {
			handle_progress_line(string(line[:remaining]), control, total)
			remaining = 0
		} else if remaining < len(line) {
			line[remaining] = b
			remaining += 1
		}
	}
	return remaining
}

@(private="package")
handle_progress_line :: proc(text: string, control: ^Render_Control, total: f64) {
	if control == nil || total <= 0 {
		return
	}
	value: string
	if strings.has_prefix(text, "out_time_us=") {
		value = text[len("out_time_us="):]
	} else if strings.has_prefix(text, "out_time_ms=") {
		// FFmpeg's out_time_ms is microseconds despite the name.
		value = text[len("out_time_ms="):]
	} else {
		return
	}
	micros, parsed := strconv.parse_i64(strings.trim_space(value))
	if !parsed {
		return
	}
	seconds := max(f64(micros), 0) / 1_000_000
	control_set_progress(control, seconds / total)
}

@(private="package")
append_stderr_tail :: proc(tail: []u8, tail_len: int, data: []byte) -> int {
	if len(data) >= len(tail) {
		copy(tail, data[len(data) - len(tail):])
		return len(tail)
	}
	keep := min(tail_len, len(tail) - len(data))
	copy(tail[:keep], tail[tail_len - keep:tail_len])
	copy(tail[keep:keep + len(data)], data)
	return keep + len(data)
}
