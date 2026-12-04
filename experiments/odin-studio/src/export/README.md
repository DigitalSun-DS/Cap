# Export

Export plan, deterministic frame grid and CPU audio half for the GPU export
host. Video decode, composition, zoom, NV12 conversion and hardware encode live
in `src/export_gpu`; `src/export` never runs an FFmpeg video graph. All working
state is local and the package never calls BUI, so the plan and audio helpers
run on a worker thread. The output, progress and cancel contract is in
[`docs/editor.md#export`](../../docs/editor.md#export); this file keeps the
package-local API and limits.

## API

```odin
import "export"
import "model"

plan, ok := export.plan_build(&timeline)
defer export.plan_destroy(&plan)

resolved, resolve_ok, err := export.plan_resolve_sources(&plan, timeline.sources[:])
```

`plan_build` takes the program segments from the first visible media track and
projects every visible media track above it, dropping a layer a higher opaque
layer fully covers. `plan_resolve_sources` validates the clip ranges and probes
the metadata the plan needs (duration, size, embedded audio). The caller owns
the returned source copy.

`Render_Control` carries progress and cancel state shared with the export host:

```odin
control: export.Render_Control
export.control_set_progress(&control, 0.5)
progress := export.control_progress(&control)
export.control_cancel(&control)
cancelled := export.control_cancelled(&control)
```

- `Timeline_Clip.source` indexes into `sources`; `source_in` and `source_out`
  are seconds in the source, and `speed` must be finite and greater than zero.
- `Timeline_Source.path` is required. Missing width, height, fps, duration, or
  embedded-audio state is filled in with `ffprobe`. An unprobed source
  (`.Unknown`) is probed, and a known present/absent state is never
  overwritten. An audio track's source is dropped from the mix unless the probe
  found audio.
- Only sources referenced by a segment or an audio track are probed and
  validated.
- On failure, `err` is an allocated string; the caller owns it.

## Audio graph

`write_audio_graph` renders only the audio half for the GPU host. Each program
segment uses `[k:a]` or an `anullsrc` fill of the clip's output duration:

```text
[k:a]atrim=start=<source_in>:end=<source_out>,asetpts=PTS-STARTPTS,
     aresample=48000,aformat=sample_fmts=fltp:channel_layouts=stereo,
     atempo=<factors>[ak]

anullsrc=channel_layout=stereo:sample_rate=48000,atrim=duration=<clip_duration>,
     asetpts=PTS-STARTPTS,aformat=sample_fmts=fltp:channel_layouts=stereo[ak]

[a0][a1]...concat=n=N:v=0:a=1[aout]
```

`setpts`/`asetpts` and `atempo` are unchanged for speed 1. Every segment is
normalized to 48 kHz fltp stereo so `concat` sees a matching layout. Audible
audio tracks are added after the segments as their own inputs and mixed over the
program audio at the track gain:

```text
[k:a]atrim=start=<source_in>:end=<source_out>,asetpts=PTS-STARTPTS,
     aresample=48000,aformat=sample_fmts=fltp:channel_layouts=stereo,
     atempo=<factors>,volume=<track gain>,adelay=<output_start ms>:all=1[mk]

[aout][m0][m1]...amix=inputs=<clips+1>:duration=first:dropout_transition=0:normalize=0,
     apad=whole_dur=<total>,atrim=0:<total>[aoutmix]
```

The start offset is real silence samples (`adelay`), not a shifted PTS: `amix`
consumes each input from its first sample and ignores an input's timestamps. A
timeline with no audible audio track maps `[aout]` directly. Muted tracks, a zero
gain and sources the probe reports without audio are left out.

`audio_pcm.odin` spawns FFmpeg for this graph and pipes 48 kHz stereo s16le PCM;
`audio_feed.odin` splits arbitrary chunks at sample-frame boundaries and stamps
PTS from the cumulative sample count.

## Frame grid

`frame_count`, `frame_time` and `frame_duration_100ns` in `step.odin` own the
deterministic output grid. The GPU host asks them for each frame time, so a
timeline frame is never inferred from wall-clock progress.

`snap_frame_time` floors a requested time to the frame containing it and clamps
inside the frame count; `output_size` rounds the program source to the even
output size. The still renderer (`--render-frame`/Render frame) uses both so its
PNG is the frame a full export would write and the file name uses the snapped
time; the raw requested time is sent to the child with nine decimals. The child
spawn protocol carries `--child-pipe` for parent-spawned renders, where closing
the pipe is a cancel; a direct invocation omits it and runs to completion.

## Tests

`odin test src/export` covers the plan (program segments, audio-track placement
and the probe-decided mix), the audio-only graph for normal, speed and
missing-audio clips, `atempo` chaining, output duration, the audio feed splitter
and the frame grid without FFmpeg, a window or the capture stack. Video content
is covered by `export-gpu`, `export-parity` and `export-zoom` in the app suite.

## Limitations and risks

- Layer segments are capped at `MAX_PLAN_LAYER_SEGMENTS` (128) with an explicit
  failure.
- A source without audio gets a silent AAC segment, so the output always has an
  audio track.
- Audio shorter than the video trim can still shorten that concat segment; the
  timeline normally clamps clips to the reported source duration.
- A clip end may overrun the reported source duration by up to 50 ms to absorb
  container and frame rounding; larger overruns are rejected.
- Audio-track sources must be video sources: `probe_media` reports a file with no
  video stream as an error, so an audio-only source on an audio track fails the
  export instead of being mixed.
- The mix has no limiter. Coherent content summed above 1.0 clips, exactly as the
  preview mix does; export and preview stay in parity rather than diverging.
