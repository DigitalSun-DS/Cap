# Architecture and scope

The spike replaces the Rust + GPUI desktop shell with an Odin + BUI shell. The
long-term goal is a full Odin implementation of the local Studio: capture,
editing and local export. No server, account or cloud path exists in this app.

## Capture architecture

See [`capture.md`](capture.md) for the source model and Win32 details.

The short version:

- **Display / area** use DXGI Desktop Duplication and copy only the crop. Area
  coordinates come from the full-screen layered selector in
  `src/area_select.odin`.
- **Window** defaults to Windows Graphics Capture (`src/recorder/wgc.odin`),
  which captures the window surface even when it is occluded. The **Follow
  window** toggle can be turned off to record the window's screen region
  through DXGI instead.
- **Cursor** is part of WGC window capture; for DXGI it is composited with GDI.
- **Encoder** is FFmpeg over a raw BGRA pipe, preferring hardware H.264
  (NVENC, QSV, AMF, MF) with x264 fallback. Keyframes are every second.
- **Audio** is microphone plus optional system audio: miniaudio capture → WAV →
  AAC mux. System audio uses WASAPI loopback with a silent playback keepalive.
  Selected capture/playback devices are persisted in
  `%APPDATA%\CapOdin\settings.json`.
- **Pacing** is CFR. Capture copies due frames into a bounded queue; a separate
  encoder worker repeats the newest frame for late ticks, and a full queue
  evicts its oldest frame, so an encoder stall never stalls capture.

## Editor architecture

`src/model/timeline.odin` owns the editable model; `src/editor.odin` owns preview,
playback and the custom timeline node; `src/export/` renders the same ranges.
See [`editor.md`](editor.md) for the full model and formulas.

```
Timeline
  sources[]                 path, duration, size, fps, audio flag
  clips[]                   source, source_in, source_out, speed, name
editor
  player                    one active source: MF/DXVA reader, 4-frame queue
  BKVideo per source        metadata only (duration/size)
  timeline custom node      ruler, clip bars, trim handles, playhead
  Thumb_Set per source      background JPEG filmstrip
  undo/redo                 clip-list snapshots
```

The timeline is gapless: a clip's output start is the sum of the previous clip
durations. A clip's duration is `(source_out - source_in) / speed`, matching the
Rust `TimelineSegment`. Seeking maps output time to source time; playback follows
the audio clock and advances at clip boundaries.

Preview video is a custom BUI node (`player.odin`) with its own MF/DXVA reader
on a worker thread. It queues four decoded frames, advances a QPC clock at clip
speed, and corrects that clock toward the audio device position. A seek
repositions the reader and drains to the requested frame off the render thread.
The editor also keeps a JPEG filmstrip at 1–4 thumbs/second for trim previews and
a worker-owned exact-frame decoder for scrubbing. During a drag the editor:

1. pauses playback and remembers whether it was playing;
2. shows the nearest filmstrip thumb and asks the decoder for the exact source
   frame at the drawn preview size (up to 1280x720); the newest request wins. The
   default backend is a warm Media Foundation source reader with DXVA hardware
   decode and a D3D11 staging readback; a bounded cache makes nearby revisits
   immediate. If MF or DXVA is unavailable, a persistent FFmpeg `image2pipe`
   session decodes forward instead;
3. draws each decoded frame as soon as it lands, even if the pointer has already
   moved past it: the newest frame is always shown, so a fast drag updates at the
   decode rate instead of freezing until the pointer stops. The exact frame is a
   custom node drawn through a streaming texture, not the shared image atlas, so
   it causes no whole-window relayout and no atlas reset per frame. The filmstrip
   stays underneath as the drag-start placeholder; exact frames are never
   alternated with thumbnails on the same node. The displayed imbuf is pinned in
   the cache so eviction cannot free it;
4. updates the playhead/labels immediately;
5. on release holds the last exact frame until one exact `player_show` seek
   presents the final position (250 ms bound), then shows the player again and
   resumes if it was playing.

Trimming keeps the filmstrip fallback: a generated strip shows 1–4 thumbs per
second, and if no strip is ready the trim preview uses a throttled `player_show`
seek every 100 ms. A one-second GOP keeps the final exact seek short.

Preview audio is the master clock: `preview_audio.odin` keeps a miniaudio
playback device and streams FFmpeg `s16le` PCM for the active clip into a small
ring buffer. It starts at the mapped source time, applies the clip speed with an
`atempo` chain, and stops on pause. Two session slots share the one device.
Contiguous same-source cuts keep consuming one slot. About 2.5 s before a
source-changing run ends, the editor fills the inactive slot and stages the next
MF reader; at the boundary the callback is flipped to the new ring without
stopping the device and the player worker swaps readers plus the predecoded
first frame. The player corrects its smooth clock toward the device position
and snaps only on large jumps (above 150 ms; normal audio callback quantization
is filtered).

`--av-sync-test` covers play, pause/resume and that cut. It asserts that the
audio-clock and video-follow errors stay within the 50 ms limits;
`CAP_CUT_TIMING=1` prints the timestamped swap. Frozen numbers are in
[`performance.md`](performance.md).

Edits are trims, split and ripple delete; undo/redo stores up to 64 clip-list
snapshots. A trim drag records one snapshot at pointer-down and drops it if the
drag did not change anything.

## Verified building blocks

| Need | Odin today | Plan |
|---|---|---|
| UI | BUI C kit, hand-bound | grow the binding only as widgets are needed |
| Display capture | DXGI Desktop Duplication, crop, cursor | multi-display selection is done; GPU crop is future |
| Window capture | Windows Graphics Capture (free-threaded pool, polling) | bounded frame queue |
| Window resize | CPU bilinear fit to the initial output, centred letterbox | GPU video processor |
| Area selection | Layered full-virtual-screen overlay | ratios/snapping if wanted |
| Encoder / mux | bundled FFmpeg, hardware H.264, AAC mux, bounded capture queue | crash-safe fragments |
| Mic / system audio | miniaudio capture; WASAPI loopback with keepalive; device pickers; first-callback offset alignment; mixed at stop | streaming writer, sample-accurate offsets |
| Editor preview | BUI Media Foundation video + JPEG scrub filmstrip + warm MF/DXVA exact-frame worker (hardware-only; per-file FFmpeg fallback); audio clock is the playback master, video rate-follows | BUI preview presentation latency; frame cache warmup |
| Preview audio | multi-track FFmpeg PCM ring buffer (embedded + Cap mic + Cap system), miniaudio device, audio master clock, persisted output/mic/system devices, two prepared session slots | clip offsets and export track mixing |
| Timeline | source-range clips, trims, split, delete, undo, zoom, speed presets | snapping, transitions |
| Project files | `.capodin.json` atomic save/open with 2 s debounced autosave | Cap project import and display-only writer |
| Export | FFmpeg `trim`/`concat` graph, worker thread, progress/cancel, hardware H.264 | shared compositor path |
| Camera | none | Media Foundation source reader (phase 3) |

## Phases

1. **Shell (done)** — BUI window, theme switch, headless smoke and screenshot.
2. **Capture (done)** — display, window and area sources; WGC window capture;
   area overlay; cursor compositing; hardware H.264 selection; quality cap; mic
   and WASAPI loopback system audio; AAC mux; resize scaling. Quality uses a
   maximum height and FFmpeg scaling.
3. **Camera** — Media Foundation source reader; composite the camera bubble.
4. **Projects and editor** — timeline model, BUI custom canvas, preview through
   a worker decoder, open/save local projects. Done: multi-clip source-range
   model, output↔source mapping, trim/split/delete, undo/redo, speed presets,
   project JSON, cross-clip playback, exact-frame scrub decode, filmstrip
   fallback, preview audio, read-only Cap project import. Next: snapping and
   Cap project writing.
5. **Export and shell polish** — offline renderer, presets, settings,
   permissions, tray, hotkeys. First export slice done: FFmpeg trim/concat with
   hardware H.264 and AAC with silence fill. Next: a renderer that shares the preview's
   per-frame mapping and composites overlays.

## Project format

The Odin app writes a versioned `.capodin.json` containing sources and
source-range clips. Paths are absolute, a relative path is resolved against the
project file, and saves are atomic. It deliberately copies the Rust clip
semantics (`recordingSegment`, `timescale`, `start`, `end`, derived output
offsets). Cap project directories can be opened read-only through
`cap_project.odin`; the existing directory format keeps old Studio recordings
openable during the transition, and a Cap writer is the next persistence step.

## Performance notes

Frozen measurements live in [`performance.md`](performance.md); this section
describes behaviour, caps and the design trade-offs behind them.

- The recorder already avoids the two biggest avoidable costs: full-frame
  readback for small areas (crop) and software encoding (hardware H.264).
- Scrubbing deliberately does not seek the preview at pointer rate. The paused
  player frame hides keyframe decode latency, the exact-frame worker replaces it
  with the next decoded frame, and one exact seek is committed on release. The
  overlay holds the last exact frame until that seek presents, so a stale player
  frame is never flashed.
- Preview playback decodes on a worker, queues four frames and presents through
  BUI's GPU raster from the audio-mastered clock. Measured cadence and A/V sync
  are in [`performance.md`](performance.md).
- Recordings use 1 s GOPs; longer GOPs make paused seeks and post-scrub frames
  slower.
- The worker keeps one warm Media Foundation source reader per source. A D3D11
  device plus `IMFDXGIDeviceManager` enables DXVA; the reader outputs RGB32 at
  the drawn preview width (up to 1280x720) and the worker reads each DXGI surface
  through a cached staging texture.
  A one-sample look-ahead keeps the next frame decoded, and only the requested
  frame is converted to PPM/`BKImBuf`; up to 48 frames are cached by source and
  frame. Requests within 20 frames of the reader position decode forward,
  otherwise `SetCurrentPosition` seeks to the keyframe before the target. The
  editor decodes at the drawn preview box, so the common window decodes narrower
  than the 1280x720 cap. If MF or DXVA is unavailable, the worker falls back to
  one persistent FFmpeg MJPEG stream per source (`-ss`, 8-frame prefetch,
  24-frame catch-up, 48-frame cache). A request and a ready condition variable
  wake the worker and waiter directly, so a cached frame is ready immediately.
  Drag, region-seek and fallback numbers are in
  [`performance.md`](performance.md).
  Preview audio uses a separate miniaudio device and an FFmpeg PCM stream; the
  two clocks are reconciled periodically rather than sample-locked.

## Test architecture

The test surface is layered so an agent can validate the cheapest thing that
can fail, instead of linking the whole app for every change.

| Tier | Entry point | Scope | Cost |
|---|---|---|---|
| 0 | `check.ps1 -Tier 0` (`odin test` per package) | timeline, project JSON, playback selection, encoder args, export graph, Cap import/write, settings, undo/redo, capture queue, WAV | ~4 s total, no binary |
| 1 | `check.ps1 -Tier 1 -Headless` | packages + export, project, Cap write, thumbnails, Cap import against real media | ~1 s build + ~5 s, no BUI/MSVC |
| 2 | `check.ps1` | window, DXVA decode, playback, audio | serial, GPU-bound |

`src/model`, `src/history`, `src/ffmpeg`, `src/export`, `src/cap_project`,
`src/settings`, `src/harness`, `src/thumbs`, `src/headless`,
`src/recorder/queue` and `src/recorder/wav` are real packages with `@(test)`
suites where the code is pure. `export` imports `ffmpeg` and `model` only, so it
never links BUI, DXGI, Media Foundation or miniaudio, and it takes
`model.Timeline_Source`/`Timeline_Clip` directly instead of mirroring them. The
app imports packages through the `src/*_shim.odin` aliases, so the editor and
export call sites keep unqualified names while each package compiles and tests
alone. `tools/headless` is a second `main` package over `harness`/`headless`
that links no BUI, no win32 and no `src/lib`, so tier 1 runs on a clean checkout
with only Odin and FFmpeg. Odin has no incremental compilation, so these
boundaries are also build boundaries: package tests and the headless build never
pay the full app link; the shipped app still links everything reachable from
`src/main.odin`.

Every converted headless test prints one JSON line:

```
{"test":"scrub","tier":2,"ok":true,"seconds":...,"metrics":{"drag_p95_ms":...},"detail":""}
```

and exits nonzero on failure. `scripts/check.ps1` schedules tests, applies
timeouts and gates on named metrics; assertions belong in the test. The registry
in `src/harness/harness.odin` drives `--list-tests`, `--test` and the harness
check list, including the argument template for each case, so the inventory is
not duplicated in prose or in the PowerShell script.

Fixtures come from `scripts/fixtures.ps1` and are described by
`scripts/fixtures.manifest.json`. The sync pair is generated as Main profile
without B-frames to match the capture encoder; a High-profile B-frame file
currently falls back to the FFmpeg preview decoder and is a separate repro.
`bars-1080p60.mp4` is low-frequency content for the MF-vs-FFmpeg comparison,
because dense test patterns overstate chroma-scaling differences.
`CAP_TEST_DIR` and `CAP_SETTINGS_PATH` isolate artifacts and device settings so
two runs (or two agents) can share a machine.

## Risks

- BUI is pre-1.0 and its C API may change between releases. The binding is a
  thin subset and the submodule is pinned; upgrades need a `BK_version()` check
  and a scan of BUI's `CHANGELOG.md` "C API changes".
- The static kit links Blender-derived C++ objects. The build uses the MSVC
  static CRT (`/MT`) and Odin adds `libcpmt.lib`; keep those in sync.
- WGC and Media Foundation are hand-written bindings. WGC is verified for
  window capture and resize scaling; multi-monitor edge cases still need work.
- BUI's video has no audio path. Preview audio uses a separate miniaudio device
  and FFmpeg PCM stream; it is not sample-locked to the video clock.
- `src/editor.odin` still mixes the editable session state (selection, drag,
  prepared run, undo stacks over BUI node handles) with the BUI node/draw layer;
  its pure pieces now live in `model` and `history`, and the remaining split is
  view vs state.
- Preview/export parity still needs the real-media export check; the graph math
  now consumes `model.Timeline` directly, so the old mirrored types cannot drift.
- GPL/AGPL applies to the whole linked app.
