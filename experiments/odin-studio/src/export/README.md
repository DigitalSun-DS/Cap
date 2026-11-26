# Export

Headless FFmpeg renderer for the studio timeline. It resolves source metadata,
builds a `filter_complex` from the clips in order, and encodes a new MP4. All
working state is local and the package never calls BUI, so renders can run on a
worker thread.

## API

```odin
import "export"

ok, err := export.render(sources, clips, "C:\\Videos\\export.mp4")
```

`render` is a thin wrapper around `render_controlled` with no control object:

```odin
control: export.Render_Control
ok, err := export.render_controlled(sources, clips, output, &control)

progress := export.control_progress(&control)
export.control_cancel(&control)
cancelled := export.control_cancelled(&control)
```

- `Render_Control` holds a mutex, the last progress fraction, the cancel flag and
  the running process handle. Access it only through the functions above; each
  call holds the mutex briefly.
- `control_progress` returns 0..1. Progress comes from FFmpeg's
  `-progress pipe:1` output (`out_time_us`, with `out_time_ms` as a fallback)
  divided by the sum of the clips' output durations.
- `control_cancel` only sets the flag. The worker notices it while draining the
  pipes, kills FFmpeg once, and `render_controlled` returns
  `false, "export cancelled"`. The partial output file is not deleted.
- `render_controlled` keeps the same validation and error strings as `render`.
- `Source.path` is required. Missing width, height, fps, duration, or audio
  information is filled in with `ffprobe`. `has_audio = false` is also treated as
  unknown and checked, because false is the zero value.
- Only sources referenced by clips are probed and validated.
- `Clip.source` indexes into `sources`. `source_in` and `source_out` are seconds
  in the source, and `speed` must be finite and greater than zero.
- The output size is the first clip's source size rounded down to even
  dimensions.
- On failure, `err` is an allocated string; the caller owns it.

## Filter graph

Each clip `k` gets its own `-i <path>` input and uses input stream `[k:v]` (and
`[k:a]` when audio is available):

```text
[k:v]trim=start=<source_in>:end=<source_out>,setpts=(PTS-STARTPTS)/<speed>,
     scale=W:H:force_original_aspect_ratio=decrease,
     pad=W:H:(ow-iw)/2:(oh-ih)/2,setsar=1,format=yuv420p[vk]

[k:a]atrim=start=<source_in>:end=<source_out>,asetpts=PTS-STARTPTS,
     atempo=<factors>[ak]
```

`setpts=PTS-STARTPTS` is used unchanged for speed 1. Audio `atempo` factors are
chained within FFmpeg's 0.5..2.0 range, and are only added when every source has
audio. The segments are then joined with:

```text
[v0][a0][v1][a1]...concat=n=N:v=1:a=1[vout][aout]
```

or, for a video-only export:

```text
[v0][v1]...concat=n=N:v=1:a=0[vout]
```

The concat outputs are mapped explicitly. Encoding uses
`recorder.encoder_export_args(recorder.encoder_pick())`, AAC at 192k when there
is audio, `-movflags +faststart`, and CFR at the first source's fps when known.

## Limitations and risks

- Every clip opens its own input, even when clips share a source. Very long
  timelines can exceed the Windows command-line length limit.
- A single source without audio makes the whole export video-only.
- Audio sample rate and channel layout are not normalized. FFmpeg usually
  auto-converts matching layouts; mixed layouts or audio shorter than the video
  trim can desync.
- `trim` runs before `setpts`, so sources with a non-zero starting PTS may trim
  from the wrong offset. Recordings made by this studio start at zero.
- A clip end may overrun the reported source duration by up to 50 ms to absorb
  container and frame rounding; larger overruns are rejected.
- Output is H.264 MP4 with optional AAC audio. There are no transitions,
  effects, overlays, or per-clip frame rates.
- `-fps_mode cfr` requires a recent FFmpeg. The bundled recorder FFmpeg supports
  it; an old system fallback may not.
- The worker drains stdout (progress) and stderr (capped to the last 500 bytes for
  errors) without blocking, sleeping 5 ms when both pipes are empty. It also polls
  the process with a zero timeout so a missing pipe EOF cannot hang the export.
- `control_cancel` kills FFmpeg, so a cancelled export is treated as a failure:
  no temporary files are created, but the partial output file is left in place.
