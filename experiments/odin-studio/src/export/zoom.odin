package export

import "core:fmt"
import "core:math"
import "core:strings"

import "../model"
import "../scene"

// `crop` cannot change its width or height mid-stream (FFmpeg accepts the
// command and silently truncates the output), so a zoom effect is split into
// short constant-viewport spans and concatenated. One chunk per frame is the
// smooth default; `concat` cannot take single-frame inputs, so each active-run
// chunk is padded with a cloned frame and the clones are selected out once the
// run is joined. The cap widens the step when a zoom outgrows the graph budget.
ZOOM_CHUNK_FRAMES :: 1
ZOOM_CAP_STEP_MIN :: 2
MAX_ZOOM_CHUNKS :: 1024

// One span of the composed video. A zero crop width is a passthrough span; a
// negative `end_frame` runs to the end of the stream so frame rounding never
// clips the tail. `active` marks a chunk that belongs to a zoomed run even when
// its resolved crop is the identity rect (the run edge can extend past the
// region by one frame).
Zoom_Chunk :: struct {
	start_frame: int,
	end_frame:   int,
	crop:        [4]int,
	active:      bool,
}

zoom_chunk_is_effect :: proc(chunk: Zoom_Chunk) -> bool {
	return chunk.crop[2] > 0
}

// The zoom rect preview uses for an output time, resolved from the program
// layer exactly like the player does. The cache is caller-owned and reused
// across the scan, so only a new layer or region allocates.
zoom_view_at :: proc(
	timeline: ^model.Timeline,
	program_track: int,
	output: f64,
	cache: ^scene.Zoom_Cache,
) -> scene.Zoom_View {
	frame, ok := scene.frame_at(timeline, output)
	if !ok {
		return scene.zoom_identity()
	}
	program, has_program := scene.layer_for_track(frame, program_track)
	return scene.zoom_view_for(timeline, frame, program, has_program, output, cache)
}

// Preview's source rect, quantized to the even pixels `crop` accepts and kept
// inside the frame. A full-frame rect reports no effect; the test uses the
// unquantized span so an odd frame size still reads as identity.
zoom_crop_rect :: proc(view: scene.Zoom_View, width, height: int) -> [4]int {
	if width < 2 || height < 2 {
		return {}
	}
	source := scene.zoom_source_rect(view, width, height)
	if f64(source[2]) >= f64(width) && f64(source[3]) >= f64(height) {
		return {}
	}
	w := min(int(math.floor(f64(source[2]))), width) & ~int(1)
	h := min(int(math.floor(f64(source[3]))), height) & ~int(1)
	w = max(w, 2)
	h = max(h, 2)
	x := clamp(int(math.floor(f64(source[0]))), 0, width - w) & ~int(1)
	y := clamp(int(math.floor(f64(source[1]))), 0, height - h) & ~int(1)
	return {x, y, w, h}
}

@(private = "file")
Run :: struct {
	start:  int,
	end:    int,
	active: bool,
}

@(private = "file")
Frame_Span :: struct {
	start: int,
	end:   int,
}

@(private = "file")
span_less :: proc(a, b: Frame_Span) -> bool {
	return a.start < b.start
}

@(private = "file")
sort_spans :: proc(spans: []Frame_Span) {
	for index in 1 ..< len(spans) {
		item := spans[index]
		cursor := index
		for cursor > 0 && span_less(item, spans[cursor - 1]) {
			spans[cursor] = spans[cursor - 1]
			cursor -= 1
		}
		spans[cursor] = item
	}
}

// Candidate frames come from the regions (plus the glide tail), so a short
// zoom on a long timeline scans only that span instead of every output frame.
@(private = "file")
zoom_frame_spans :: proc(
	timeline: ^model.Timeline,
	total_frames, fps: int,
) -> (spans: [dynamic]Frame_Span) {
	for region in timeline.zoom_regions {
		if math.is_nan(region.start) ||
		   math.is_inf(region.start) ||
		   math.is_nan(region.end) ||
		   math.is_inf(region.end) ||
		   region.end <= region.start {
			continue
		}
		end := region.end
		if !region.instant {
			end += scene.ZOOM_TAIL_SECONDS
		}
		start_frame := clamp(int(math.floor(region.start * f64(fps))), 0, total_frames)
		end_frame := clamp(int(math.ceil(end * f64(fps))), 0, total_frames)
		if end_frame <= start_frame {
			continue
		}
		append(&spans, Frame_Span{start = start_frame, end = end_frame})
	}
	if len(spans) <= 1 {
		return spans
	}
	sort_spans(spans[:])
	merged: [dynamic]Frame_Span
	append(&merged, spans[0])
	for span in spans[1:] {
		last := &merged[len(merged) - 1]
		if span.start <= last.end {
			last.end = max(last.end, span.end)
		} else {
			append(&merged, span)
		}
	}
	delete(spans)
	return merged
}

@(private = "file")
zoom_effect_at :: proc(
	timeline: ^model.Timeline,
	program_track: int,
	cache: ^scene.Zoom_Cache,
	frame, fps, width, height: int,
) -> bool {
	at := (f64(frame) + 0.5) / f64(fps)
	view := zoom_view_at(timeline, program_track, at, cache)
	return zoom_crop_rect(view, width, height)[2] > 0
}

// Merges a one-frame run into a neighbour: `concat` extrapolates a segment's
// duration from its last frame, so a single-frame input can shorten the video
// and desync the audio. A one-frame active run keeps the zoom by taking a
// frame from the next run.
@(private = "file")
merge_short_runs :: proc(runs: [dynamic]Run) -> [dynamic]Run {
	merged: [dynamic]Run
	index := 0
	for index < len(runs) {
		run := runs[index]
		if run.end - run.start >= 2 {
			if len(merged) > 0 && merged[len(merged) - 1].active == run.active {
				merged[len(merged) - 1].end = run.end
			} else {
				append(&merged, run)
			}
			index += 1
			continue
		}
		if run.active {
			if index + 1 < len(runs) {
				next := runs[index + 1]
				append(&merged, Run{start = run.start, end = run.start + 2, active = true})
				if next.end - (next.start + 1) > 0 {
					runs[index + 1] = Run{start = next.start + 1, end = next.end, active = next.active}
					index += 1
				} else {
					index += 2
				}
				continue
			}
			if len(merged) > 0 {
				last := &merged[len(merged) - 1]
				if last.end - last.start > 1 {
					last.end -= 1
					append(&merged, Run{start = last.end, end = run.end, active = true})
				} else {
					last.active = true
					last.end = run.end
				}
				index += 1
				continue
			}
			append(&merged, run)
			index += 1
			continue
		}
		if len(merged) > 0 {
			merged[len(merged) - 1].end = run.end
			index += 1
			continue
		}
		if index + 1 < len(runs) {
			runs[index + 1].start = run.start
			index += 1
			continue
		}
		append(&merged, run)
		index += 1
	}

	final: [dynamic]Run
	for run in merged {
		if len(final) > 0 && final[len(final) - 1].active == run.active {
			final[len(final) - 1].end = run.end
		} else {
			append(&final, run)
		}
	}
	delete(merged)
	return final
}

@(private = "file")
active_chunk_count :: proc(length, chunk: int) -> int {
	if length <= 0 {
		return 0
	}
	count := (length + chunk - 1) / chunk
	if length > 1 && length % chunk == 1 {
		count = length / chunk
	}
	return count
}

@(private = "file")
total_chunk_count :: proc(runs: []Run, chunk: int) -> int {
	total := 0
	for run in runs {
		if run.active {
			total += active_chunk_count(run.end - run.start, chunk)
		} else {
			total += 1
		}
	}
	return total
}

// Splits the composed stream into passthrough and constant-crop spans. `ok` is
// false when the timeline has no zoom that changes the picture, which keeps the
// effect-free filter graph byte-identical.
build_zoom_chunks :: proc(
	timeline: ^model.Timeline,
	program_track: int,
	total_duration: f64,
	width, height, fps: int,
) -> (chunks: [dynamic]Zoom_Chunk, ok: bool) {
	if timeline == nil ||
	   len(timeline.zoom_regions) == 0 ||
	   fps <= 0 ||
	   width < 2 ||
	   height < 2 ||
	   !(total_duration > 0) {
		return nil, false
	}
	total_frames := int(math.round(total_duration * f64(fps)))
	if total_frames <= 0 {
		return nil, false
	}

	cache: scene.Zoom_Cache
	defer scene.zoom_cache_destroy(&cache)

	candidates := zoom_frame_spans(timeline, total_frames, fps)
	defer delete(candidates)

	runs: [dynamic]Run
	defer delete(runs)
	cursor := 0
	for span in candidates {
		if span.start > cursor {
			append(&runs, Run{start = cursor, end = span.start})
		}
		run_start := span.start
		state := false
		for frame in span.start ..< span.end {
			active := zoom_effect_at(timeline, program_track, &cache, frame, fps, width, height)
			if frame == span.start {
				state = active
			} else if active != state {
				append(&runs, Run{start = run_start, end = frame, active = state})
				run_start = frame
				state = active
			}
		}
		append(&runs, Run{start = run_start, end = span.end, active = state})
		cursor = span.end
	}
	if cursor < total_frames {
		append(&runs, Run{start = cursor, end = total_frames})
	}

	merged := merge_short_runs(runs)
	defer delete(merged)
	active_frames := 0
	for run in merged {
		if run.active {
			active_frames += run.end - run.start
		}
	}
	if active_frames == 0 {
		return nil, false
	}

	chunk_frames := ZOOM_CHUNK_FRAMES
	if total_chunk_count(merged[:], chunk_frames) > MAX_ZOOM_CHUNKS {
		// Smallest step whose exact split (crop plus passthrough spans) fits.
		low := ZOOM_CAP_STEP_MIN
		high := max(active_frames, low)
		chunk_frames = high
		for low <= high {
			mid := low + (high - low) / 2
			if total_chunk_count(merged[:], mid) <= MAX_ZOOM_CHUNKS {
				chunk_frames = mid
				high = mid - 1
			} else {
				low = mid + 1
			}
		}
	}

	for run in merged {
		if !run.active {
			append(&chunks, Zoom_Chunk{start_frame = run.start, end_frame = run.end})
			continue
		}
		frame := run.start
		for frame < run.end {
			end := min(frame + chunk_frames, run.end)
			if chunk_frames > 1 && run.end - end == 1 {
				end = run.end
			}
			mid := (frame + end - 1) / 2
			at := (f64(mid) + 0.5) / f64(fps)
			view := zoom_view_at(timeline, program_track, at, &cache)
			crop := zoom_crop_rect(view, width, height)
			append(
				&chunks,
				Zoom_Chunk{start_frame = frame, end_frame = end, crop = crop, active = true},
			)
			frame = end
		}
	}
	if len(chunks) > 0 && chunks[len(chunks) - 1].end_frame == total_frames {
		chunks[len(chunks) - 1].end_frame = -1
	}
	return chunks, true
}

// Consumes `[vcomp]`, the composed program-and-layer picture, and emits
// `[vout]`. Audio is untouched: zoom is a video-only effect.
write_zoom_stage :: proc(
	builder: ^strings.Builder,
	chunks: []Zoom_Chunk,
	width, height, fps, total_frames: int,
) {
	if len(chunks) == 0 {
		return
	}
	per_frame := fps > 0 && total_frames > 0 && zoom_chunks_are_single_frame(chunks, total_frames)
	if len(chunks) == 1 {
		chunk := chunks[0]
		fmt.sbprintf(builder, ";[vcomp]trim=start_frame=%d", chunk.start_frame)
		if chunk.end_frame >= 0 {
			fmt.sbprintf(builder, ":end_frame=%d", chunk.end_frame)
		}
		strings.write_string(builder, ",setpts=PTS-STARTPTS")
		if chunk.crop[2] > 0 {
			fmt.sbprintf(
				builder,
				",crop=%d:%d:%d:%d,scale=%d:%d,setsar=1",
				chunk.crop[2],
				chunk.crop[3],
				chunk.crop[0],
				chunk.crop[1],
				width,
				height,
			)
		}
		if per_frame && chunk.active {
			fmt.sbprintf(
				builder,
				",tpad=stop_mode=clone:stop=1[zpad];[zpad]select='not(mod(n,2))',setpts=N/(%d*TB)[vout]",
				fps,
			)
		} else {
			strings.write_string(builder, "[vout]")
		}
		return
	}
	if per_frame {
		write_zoom_stage_per_frame(builder, chunks, width, height, fps)
		return
	}
	fmt.sbprintf(builder, ";[vcomp]split=%d", len(chunks))
	for index in 0 ..< len(chunks) {
		fmt.sbprintf(builder, "[zs%d]", index)
	}
	strings.write_byte(builder, ';')
	for chunk, index in chunks {
		fmt.sbprintf(builder, "[zs%d]trim=start_frame=%d", index, chunk.start_frame)
		if chunk.end_frame >= 0 {
			fmt.sbprintf(builder, ":end_frame=%d", chunk.end_frame)
		}
		strings.write_string(builder, ",setpts=PTS-STARTPTS")
		if chunk.crop[2] > 0 {
			fmt.sbprintf(
				builder,
				",crop=%d:%d:%d:%d,scale=%d:%d,setsar=1",
				chunk.crop[2],
				chunk.crop[3],
				chunk.crop[0],
				chunk.crop[1],
				width,
				height,
			)
		}
		fmt.sbprintf(builder, "[z%d]", index)
		if index < len(chunks) - 1 {
			strings.write_byte(builder, ';')
		}
	}
	strings.write_byte(builder, ';')
	for index in 0 ..< len(chunks) {
		fmt.sbprintf(builder, "[z%d]", index)
	}
	fmt.sbprintf(builder, "concat=n=%d:v=1:a=0[vout]", len(chunks))
}

@(private = "file")
chunk_length :: proc(chunk: Zoom_Chunk, total_frames: int) -> int {
	if chunk.end_frame < 0 {
		return max(total_frames - chunk.start_frame, 0)
	}
	return chunk.end_frame - chunk.start_frame
}

@(private = "file")
zoom_chunks_are_single_frame :: proc(chunks: []Zoom_Chunk, total_frames: int) -> bool {
	for chunk in chunks {
		if chunk.active && chunk_length(chunk, total_frames) != 1 {
			return false
		}
	}
	return true
}

@(private = "file")
Zoom_Span :: struct {
	first: int,
	end:   int,
	index: int,
}

// Active-run chunks are one frame each, and `concat` cannot take single-frame
// inputs: each run chunk is padded with a cloned frame, the run chunks are
// concatenated, and the clones are selected out. Passthrough runs stay at their
// own frame count, so the final concat only joins spans and whole runs.
@(private = "file")
write_zoom_stage_per_frame :: proc(
	builder: ^strings.Builder,
	chunks: []Zoom_Chunk,
	width, height, fps: int,
) {
	fmt.sbprintf(builder, ";[vcomp]split=%d", len(chunks))
	for index in 0 ..< len(chunks) {
		fmt.sbprintf(builder, "[zs%d]", index)
	}
	strings.write_byte(builder, ';')
	for chunk, index in chunks {
		end := chunk.end_frame
		if end < 0 && chunk.active {
			end = chunk.start_frame + 1
		}
		fmt.sbprintf(builder, "[zs%d]trim=start_frame=%d", index, chunk.start_frame)
		if end >= 0 {
			fmt.sbprintf(builder, ":end_frame=%d", end)
		}
		strings.write_string(builder, ",setpts=PTS-STARTPTS")
		if zoom_chunk_is_effect(chunk) {
			fmt.sbprintf(
				builder,
				",crop=%d:%d:%d:%d,scale=%d:%d,setsar=1",
				chunk.crop[2],
				chunk.crop[3],
				chunk.crop[0],
				chunk.crop[1],
				width,
				height,
			)
		}
		if chunk.active {
			strings.write_string(builder, ",tpad=stop_mode=clone:stop=1")
		}
		fmt.sbprintf(builder, "[z%d]", index)
		if index < len(chunks) - 1 {
			strings.write_byte(builder, ';')
		}
	}

	spans: [dynamic]Zoom_Span
	defer delete(spans)
	index := 0
	for index < len(chunks) {
		if !chunks[index].active {
			index += 1
			continue
		}
		first := index
		for index < len(chunks) && chunks[index].active {
			index += 1
		}
		append(&spans, Zoom_Span{first = first, end = index, index = len(spans)})
	}

	for span in spans {
		strings.write_byte(builder, ';')
		for chunk_index in span.first ..< span.end {
			fmt.sbprintf(builder, "[z%d]", chunk_index)
		}
		fmt.sbprintf(
			builder,
			"concat=n=%d:v=1:a=0[zc%d];[zc%d]select='not(mod(n,2))',setpts=N/(%d*TB)[zg%d]",
			span.end - span.first,
			span.index,
			span.index,
			fps,
			span.index,
		)
	}

	strings.write_byte(builder, ';')
	span_cursor := 0
	groups := 0
	index = 0
	for index < len(chunks) {
		if span_cursor < len(spans) && spans[span_cursor].first == index {
			fmt.sbprintf(builder, "[zg%d]", spans[span_cursor].index)
			index = spans[span_cursor].end
			span_cursor += 1
		} else {
			fmt.sbprintf(builder, "[z%d]", index)
			index += 1
		}
		groups += 1
	}
	fmt.sbprintf(builder, "concat=n=%d:v=1:a=0[vout]", groups)
}
