package cursor

import "core:encoding/json"
import "core:fmt"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"

import "../jsonfile"

SUITE_PATH :: "src/cursor"

FILE_VERSION :: 1
MAX_SAMPLES :: 200_000
MAX_CLICKS :: 4_096
SAMPLE_GAP :: 0.1
MOVE_EPSILON :: 0.0005
CLICK_GAP :: 0.01
EDGE_MARGIN :: 0.02

Button :: enum u8 {
	Left,
	Right,
	Middle,
}

Buttons :: bit_set[Button]

Sample :: struct {
	time: f64,
	x:    f32,
	y:    f32,
}

Click :: struct {
	time:   f64,
	button: Button,
}

Track :: struct {
	samples: [dynamic]Sample,
	clicks:  [dynamic]Click,
}

Recorder :: struct {
	track:        Track,
	has_sample:   bool,
	has_click:    bool,
	last_time:    f64,
	last_x:       f32,
	last_y:       f32,
	last_click:   f64,
	gap:          f64,
	move:         f64,
	click_gap:    f64,
	sample_limit: int,
	click_limit:  int,
}

Observation :: struct {
	sampled: bool,
	clicked: bool,
}

File :: struct {
	version:       int      `json:"version"`,
	cursorSamples: [][3]f64 `json:"cursorSamples,omitempty"`,
	cursorClicks:  [][2]f64 `json:"cursorClicks,omitempty"`,
}

finite :: proc(value: f64) -> bool {
	return !math.is_nan(value) && !math.is_inf(value)
}

quantize :: proc(seconds: f64) -> f64 {
	return math.round(seconds * 1000) / 1000
}

track_destroy :: proc(track: ^Track) {
	if track == nil {
		return
	}
	delete(track.samples)
	delete(track.clicks)
	track^ = {}
}

track_copy :: proc(destination: ^Track, source: Track) {
	track_destroy(destination)
	if len(source.samples) > 0 {
		append(&destination.samples, ..source.samples[:])
	}
	if len(source.clicks) > 0 {
		append(&destination.clicks, ..source.clicks[:])
	}
}

track_empty :: proc(track: Track) -> bool {
	return len(track.samples) == 0 && len(track.clicks) == 0
}

track_clamp :: proc(track: ^Track, duration: f64) {
	if track == nil || !finite(duration) || duration <= 0 {
		return
	}
	kept := 0
	for sample in track.samples {
		if sample.time < 0 || sample.time > duration {
			continue
		}
		track.samples[kept] = sample
		kept += 1
	}
	resize(&track.samples, kept)

	kept = 0
	for click in track.clicks {
		if click.time < 0 || click.time > duration {
			continue
		}
		track.clicks[kept] = click
		kept += 1
	}
	resize(&track.clicks, kept)
}

recorder_reset :: proc(recorder: ^Recorder) {
	if recorder == nil {
		return
	}
	track_destroy(&recorder.track)
	recorder^ = {}
}

sample_limit :: proc(recorder: ^Recorder) -> int {
	return recorder.sample_limit > 0 ? recorder.sample_limit : MAX_SAMPLES
}

click_limit :: proc(recorder: ^Recorder) -> int {
	return recorder.click_limit > 0 ? recorder.click_limit : MAX_CLICKS
}

sample_gap :: proc(recorder: ^Recorder) -> f64 {
	return recorder.gap > 0 ? recorder.gap : SAMPLE_GAP
}

move_epsilon :: proc(recorder: ^Recorder) -> f64 {
	return recorder.move > 0 ? recorder.move : MOVE_EPSILON
}

click_gap :: proc(recorder: ^Recorder) -> f64 {
	return recorder.click_gap > 0 ? recorder.click_gap : CLICK_GAP
}

should_sample :: proc(recorder: ^Recorder, time, x, y: f64) -> bool {
	if !recorder.has_sample {
		return true
	}
	moved := max(math.abs(x - f64(recorder.last_x)), math.abs(y - f64(recorder.last_y)))
	if moved >= move_epsilon(recorder) {
		return true
	}
	return time - recorder.last_time >= sample_gap(recorder)
}

prune_oldest :: proc(recorder: ^Recorder) {
	drop := max(len(recorder.track.samples) / 4, 1)
	remaining := len(recorder.track.samples) - drop
	copy(recorder.track.samples[:remaining], recorder.track.samples[drop:])
	resize(&recorder.track.samples, remaining)
}

record :: proc(recorder: ^Recorder, time_s: f64, x, y: f64, presses: Buttons) -> Observation {
	result: Observation
	if recorder == nil || !finite(time_s) || time_s < 0 {
		return result
	}
	time := quantize(time_s)
	nx := clamp(x, 0, 1)
	ny := clamp(y, 0, 1)
	first := !recorder.has_sample

	if should_sample(recorder, time, nx, ny) {
		if !first && len(recorder.track.samples) >= sample_limit(recorder) {
			prune_oldest(recorder)
		}
		append(
			&recorder.track.samples,
			Sample {
				time = time,
				x = f32(nx),
				y = f32(ny),
			},
		)
		recorder.has_sample = true
		recorder.last_time = time
		recorder.last_x = f32(nx)
		recorder.last_y = f32(ny)
		result.sampled = true
	}

	if first || card(presses) == 0 || len(recorder.track.clicks) >= click_limit(recorder) {
		return result
	}
	if recorder.has_click && time - recorder.last_click < click_gap(recorder) {
		return result
	}
	recorder.has_click = true
	recorder.last_click = time
	for button in presses {
		append(&recorder.track.clicks, Click{time = time, button = button})
		result.clicked = true
	}
	return result
}

sample_compare :: proc(a, b: Sample) -> bool {
	return a.time < b.time
}

click_compare :: proc(a, b: Click) -> bool {
	return a.time < b.time
}

decode :: proc(track: ^Track, samples: [][3]f64, clicks: [][2]f64) {
	if track == nil {
		return
	}
	track_destroy(track)
	for item in samples {
		if !finite(item[0]) || !finite(item[1]) || !finite(item[2]) || item[0] < 0 {
			continue
		}
		append(
			&track.samples,
			Sample {
				time = quantize(item[0]),
				x = f32(clamp(item[1], 0, 1)),
				y = f32(clamp(item[2], 0, 1)),
			},
		)
	}
	for item in clicks {
		if !finite(item[0]) || item[0] < 0 {
			continue
		}
		if item[1] < 0 || item[1] > f64(len(Button) - 1) {
			continue
		}
		append(&track.clicks, Click{time = quantize(item[0]), button = Button(int(item[1]))})
	}
	slice.sort_by(track.samples[:], sample_compare)
	slice.sort_by(track.clicks[:], click_compare)
}

encode_samples :: proc(track: Track) -> [][3]f64 {
	if len(track.samples) == 0 {
		return nil
	}
	encoded := make([][3]f64, len(track.samples))
	for sample, index in track.samples {
		encoded[index] = {sample.time, f64(sample.x), f64(sample.y)}
	}
	return encoded
}

encode_clicks :: proc(track: Track) -> [][2]f64 {
	if len(track.clicks) == 0 {
		return nil
	}
	encoded := make([][2]f64, len(track.clicks))
	for click, index in track.clicks {
		encoded[index] = {click.time, f64(click.button)}
	}
	return encoded
}

file_from_track :: proc(track: Track) -> File {
	return {
		version = FILE_VERSION,
		cursorSamples = encode_samples(track),
		cursorClicks = encode_clicks(track),
	}
}

file_destroy :: proc(file: ^File) {
	if file == nil {
		return
	}
	delete(file.cursorSamples)
	delete(file.cursorClicks)
	file^ = {}
}

track_from_file :: proc(track: ^Track, file: File) {
	if track == nil {
		return
	}
	decode(track, file.cursorSamples, file.cursorClicks)
}

sidecar_path :: proc(video_path: string) -> string {
	if video_path == "" {
		return ""
	}
	directory := filepath.dir(video_path)
	defer delete(directory)
	base := filepath.base(video_path)
	stem := strings.trim_suffix(base, filepath.ext(base))
	name := strings.concatenate({stem, ".cursor.json"})
	defer delete(name)
	joined, join_err := filepath.join({directory, name})
	if join_err != nil {
		return strings.concatenate({video_path, ".cursor.json"})
	}
	return joined
}

write_file :: proc(path: string, track: Track) -> (ok: bool, err: string) {
	if path == "" {
		return false, "no cursor path"
	}
	file := file_from_track(track)
	defer file_destroy(&file)
	return jsonfile.write_atomic(path, file, {pretty = false})
}

read_file :: proc(path: string) -> (track: Track, ok: bool, err: string) {
	if path == "" {
		return {}, false, ""
	}
	data, read_ok := os.read_entire_file(path, context.allocator)
	if !read_ok {
		return {}, false, ""
	}
	defer delete(data)

	file: File
	if unmarshal_err := json.unmarshal(data, &file, json.DEFAULT_SPECIFICATION, context.temp_allocator); unmarshal_err != nil {
		return {}, false, fmt.tprintf("cursor JSON: %v", unmarshal_err)
	}
	if file.version > FILE_VERSION {
		return {}, false, fmt.tprintf("cursor version %d is newer than this build", file.version)
	}
	track_from_file(&track, file)
	return track, !track_empty(track), ""
}
