# Export

Headless FFmpeg renderer for the studio timeline. It resolves source metadata,
builds a `filter_complex` from the clips in order, and encodes a new MP4. All
working state is local and the package never calls BUI, so renders can run on a
worker thread. The output, progress, cancel and filter-graph contract is in
[`docs/editor.md#export`](../../docs/editor.md#export); this file keeps the call
signatures and the package-local limits.

## API

```odin
import "export"
import "model"

ok, err := export.render(&timeline, "C:\\Videos\\export.mp4")
```

`render` is a thin wrapper around `render_controlled` with no control object:

```odin
control: export.Render_Control
ok, err := export.render_controlled(&timeline, output, &control)

progress := export.control_progress(&control)
export.control_cancel(&control)
cancelled := export.control_cancelled(&control)
```

- The parameter is a `^model.Timeline`; the render plan takes the segments from
  its first media track and the mix from its unmuted audio tracks.
- `Timeline_Clip.source` indexes into `sources`; `source_in` and `source_out`
  are seconds in the source, and `speed` must be finite and greater than zero.
- `Timeline_Source.path` is required. Missing width, height, fps, duration, or
  embedded-audio state is filled in with `ffprobe`. An unprobed source
  (`.Unknown`) is probed, and a known present/absent state is never
  overwritten. An audio track's source is dropped from the mix unless the probe
  found audio.
- Only sources referenced by a segment or an audio track are probed and
  validated.
- The output size is the first segment's source size rounded down to even
  dimensions.
- On failure, `err` is an allocated string; the caller owns it.

## Filter graph

Each clip `k` gets its own `-i <path>` input and uses input stream `[k:v]`.
Sources with audio use `[k:a]`; sources without it get an `anullsrc` segment of
the clip's output duration:

```text
[k:v]trim=start=<source_in>:end=<source_out>,setpts=(PTS-STARTPTS)/<speed>,
     scale=W:H:force_original_aspect_ratio=decrease,
     pad=W:H:(ow-iw)/2:(oh-ih)/2,setsar=1,format=yuv420p[vk]

[k:a]atrim=start=<source_in>:end=<source_out>,asetpts=PTS-STARTPTS,
     aresample=48000,aformat=sample_fmts=fltp:channel_layouts=stereo,
     atempo=<factors>[ak]

anullsrc=channel_layout=stereo:sample_rate=48000,atrim=duration=<clip_duration>,
     asetpts=PTS-STARTPTS,aformat=sample_fmts=fltp:channel_layouts=stereo[ak]
```

`setpts=PTS-STARTPTS` is used unchanged for speed 1. Audio `atempo` factors are
chained within FFmpeg's 0.5..2.0 range. Every segment is normalized to 48 kHz
fltp stereo so `concat` sees a matching layout:

```text
[v0][a0][v1][a1]...concat=n=N:v=1:a=1[vprog][aout]
```

The program concat is `[vout]` unchanged when there are no upper layers. Every
visible media track above the program track projects its own clip list and is
overlaid in track order (bottom to top), offset to its output time and enabled
only over its segment span:

```text
[k:v]trim=start=<in>:end=<out>,setpts=PTS-STARTPTS+<output_start>/TB,
     scale=W:H:force_original_aspect_ratio=decrease,
     pad=W:H:(ow-iw)/2:(oh-ih)/2,setsar=1,format=yuv420p[l<k>]
[<base>][l<k>]overlay=eof_action=pass:enable='between(t,<start>,<end>)'[vout]
```

The overlay chain starts at `[vprog]` and the last overlay produces `[vout]`.
Layer inputs come after the program inputs, so each audio-track input index
moves by the number of layer segments. A hidden track contributes no layer, and
a layer wholly covered by opaque layers above it is dropped: preview starts its
draw at the topmost opaque layer, so the covered layer can never be seen. Every
media layer is opaque today (`scene.frame_at` sets opacity to 1), so coverage is
exact. The program track stays as the base even when an upper layer covers it:
its embedded audio feeds the concat and it fills the gaps where an upper track
ends early.

Zoom is a video-only stage on the composed picture, the same crop preview
applies to every layer. FFmpeg accepts a `crop` width/height change mid-stream
but silently truncates the output, so the stage splits `[vcomp]` into
constant-viewport chunks and concatenates them. Each chunk is one frame (at
most 1024 chunks); a crop is evaluated at the frame midpoint from
`scene.zoom_cache_resolve`, quantized to even pixels inside the frame.
Passthrough chunks outside a region emit no crop, so with no zoom the graph
above is byte-identical. `concat` cannot take single-frame inputs, so every
chunk of a zoomed run is padded with a cloned frame; the run chunks are joined,
the clones are selected out, and whole passthrough runs are concatenated with
the joined runs afterwards. The trailing passthrough chunk has no `end_frame`
so frame rounding never clips the tail:

```text
[vcomp]split=N[zs0][zs1]...;
[zs0]trim=start_frame=<f>:end_frame=<f>,setpts=PTS-STARTPTS[z0];
[zs1]trim=start_frame=<f>:end_frame=<f>,setpts=PTS-STARTPTS,
     crop=<w>:<h>:<x>:<y>,scale=W:H,setsar=1,tpad=stop_mode=clone:stop=1[z1];
...
[z1][z2]...concat=n=<run>:v=1:a=0[zc0];
[zc0]select='not(mod(n,2))',setpts=N/(fps*TB)[zg0];
...
[z0][zg0]...concat=n=<groups>:v=1:a=0[vout]
```

Past 1024 chunks the step widens and the stage falls back to the plain
trim/crop/scale concat, so a very long zoom trades smoothness for a bounded
graph. `build_zoom_chunks` returns nothing when no region changes the picture,
which keeps the effect-free graph unchanged. Audio is untouched by the zoom
stage.

Export runs to the longest visible media track, not only to the program's end.
When an upper track outlasts the program, the base is padded with black
(`fps=<program fps>,tpad=stop_mode=add:color=black`; the fps pin is required
because trim/setpts leaves the frame rate unset and tpad then adds no frames)
and, with no audible audio track, the program audio is padded with silence
(`apad`) to the same end; the audio mix already pads to the total duration. The graph is written beside the staging file and
passed with `-filter_complex_script`, so its length is not limited by the
Windows command line (the one-input-per-segment `-i` list still is).

The concat outputs are mapped explicitly. With audible audio tracks, each audio
clip of those tracks gets its own input after the segments, and the program
audio is mixed with them at the track gain:

```text
[k:a]atrim=start=<source_in>:end=<source_out>,asetpts=PTS-STARTPTS,
     aresample=48000,aformat=sample_fmts=fltp:channel_layouts=stereo,
     atempo=<factors>,volume=<track gain>,adelay=<output_start ms>:all=1[mk]

[aout][m0][m1]...amix=inputs=<clips+1>:duration=first:dropout_transition=0:normalize=0,
     apad=whole_dur=<total>,atrim=0:<total>[aoutmix]
```

The start offset is real silence samples (`adelay`), not a shifted PTS: `amix`
consumes each input from its first sample and ignores an input's timestamps. A
timeline with no audible audio track keeps the effect-free graph above and
maps `[aout]` directly, so the straight-cut export is byte-identical. Muted
tracks, a zero gain and sources the probe reports without audio are left out.

Encoding uses
`ffmpeg.encoder_export_args(ffmpeg.encoder_pick())` by default, or a
bits-per-pixel target from `CAP_EXPORT_BPP` via
`ffmpeg.encoder_export_bitrate_args`; audio is AAC at 192k,
`-movflags +faststart`, and CFR at the first source's fps when known.

`odin test src/export` covers the render plan, the layer projection and opaque
skip, the filter graph, `atempo` chaining, output duration and rate parsing
without FFmpeg, a window, or the capture stack.

## Limitations and risks

- Every clip opens its own input, even when clips share a source. Very long
  timelines can exceed the Windows command-line length limit; the filter graph
  itself is a script file. Layer segments are capped at
  `MAX_PLAN_LAYER_SEGMENTS` (128) with an explicit failure.
- A source without audio gets a silent AAC segment, so the output always has an
  audio track.
- Audio shorter than the video trim can still shorten that concat segment; the
  timeline normally clamps clips to the reported source duration.
- `trim` runs before `setpts`, so sources with a non-zero starting PTS may trim
  from the wrong offset. Recordings made by this studio start at zero.
- A clip end may overrun the reported source duration by up to 50 ms to absorb
  container and frame rounding; larger overruns are rejected.
- Output is H.264 MP4 with AAC audio (silent for sources without audio). Upper
  media layers are overlaid in track order; zoom regions crop the composed
  picture, and there are no transitions, effects, or per-clip frame rates.
- Each upper layer segment is its own input, so the input count grows with the
  number of visible tracks and clips. Everything is still decoded, including the
  program track a fully opaque top layer covers; the program is the base and
  carries the audio.
- Audio-track sources must be video sources: `probe_media` reports a file with no
  video stream as an error, so an audio-only source on an audio track fails the
  export instead of being mixed.
- The mix has no limiter. Coherent content summed above 1.0 clips, exactly as the
  preview mix does; export and preview stay in parity rather than diverging.
- `-fps_mode cfr` requires a recent FFmpeg. The bundled recorder FFmpeg supports
  it; an old system fallback may not.
- The worker drains stdout (progress) and stderr (capped to the last 500 bytes for
  errors) without blocking, sleeping 5 ms when both pipes are empty. It also polls
  the process with a zero timeout so a missing pipe EOF cannot hang the export.
- `control_cancel` kills FFmpeg, so a cancelled export is treated as a failure:
  `<output>.partial.mp4` is removed and the destination is left untouched.
