package export

import "core:fmt"
import "core:math"
import "core:os"
import "core:strings"
import "core:sync"

import "../audio_graph"
import "../ffmpeg"
import "../model"
import "../project_io"
import "../scene"

SUITE_PATH :: "src/export"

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
	on_progress:  proc(ctx: rawptr, progress: f64),
	progress_ctx: rawptr,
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

// Validates the plan's source references and probes the metadata the plan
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
