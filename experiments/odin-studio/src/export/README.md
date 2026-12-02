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
  audio information is filled in with `ffprobe`. `has_audio = false` is also
  treated as unknown and checked, because false is the zero value. An audio
  track's source is dropped from the mix when the probe finds no audio.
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
[v0][a0][v1][a1]...concat=n=N:v=1:a=1[vout][aout]
```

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

`odin test src/export` covers the render plan, the filter graph, `atempo`
chaining, output duration and rate parsing without FFmpeg, a window, or the
capture stack.

## Limitations and risks

- Every clip opens its own input, even when clips share a source. Very long
  timelines can exceed the Windows command-line length limit.
- A source without audio gets a silent AAC segment, so the output always has an
  audio track.
- Audio shorter than the video trim can still shorten that concat segment; the
  timeline normally clamps clips to the reported source duration.
- `trim` runs before `setpts`, so sources with a non-zero starting PTS may trim
  from the wrong offset. Recordings made by this studio start at zero.
- A clip end may overrun the reported source duration by up to 50 ms to absorb
  container and frame rounding; larger overruns are rejected.
- Output is H.264 MP4 with AAC audio (silent for sources without audio). Upper
  media tracks and zoom regions are not rendered yet; there are no transitions,
  effects, overlays, or per-clip frame rates.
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
