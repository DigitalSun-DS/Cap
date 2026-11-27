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
- **Pacing** is CFR; the loop repeats the last frame and catches up short
  stalls with duplicates.

## Editor architecture

`src/timeline.odin` owns the editable model; `src/editor.odin` owns preview,
playback and the custom timeline node; `src/export/` renders the same ranges.
See [`editor.md`](editor.md) for the full model and formulas.

```
Timeline
  sources[]                 path, duration, size, fps, audio flag
  clips[]                   source, source_in, source_out, speed, name
editor
  BKVideo per source        attached to the preview when its clip is active
  timeline custom node      ruler, clip bars, trim handles, playhead
  Thumb_Set per source      background JPEG filmstrip
  undo/redo                 clip-list snapshots
```

The timeline is gapless: a clip's output start is the sum of the previous clip
durations. A clip's duration is `(source_out - source_in) / speed`, matching the
Rust `TimelineSegment`. Seeking maps output time to source time; playback maps
the active video clock back to output time and advances at clip boundaries.

`BKVideo` is a Media Foundation source reader. A seek repositions to a keyframe
and decodes forward synchronously on the UI thread; the displayed frame is
accurate, but a 60 Hz drag cannot use it directly. The editor therefore keeps a
JPEG filmstrip at 1–4 thumbs/second and a worker-owned exact-frame decoder.
During a drag the editor:

1. pauses playback and remembers whether it was playing;
2. hides the video node and shows an image node fitted to the preview;
3. sets the nearest thumbnail as the image source (BUI decodes and caches it on
   worker threads);
4. asks the decoder for the exact source frame; the newest request wins. The
   default backend is a warm Media Foundation source reader with DXVA hardware
   decode and a D3D11 staging readback; a bounded cache makes nearby revisits
   immediate. If MF or DXVA is unavailable, a persistent FFmpeg `image2pipe`
   session decodes forward instead;
5. swaps in the exact frame when it lands;
6. updates the playhead/labels immediately;
7. on release, performs one exact `BKVideo` seek, shows the video again and
   resumes if it was playing.

If thumbnails are not ready, the fallback is a throttled `BKVideo` seek every
150 ms. A one-second GOP keeps the final exact seek short.

Video playback is still muted by BUI. Preview audio is a separate path:
`preview_audio.odin` keeps a miniaudio playback device and streams FFmpeg
`s16le` PCM for the active clip into a small ring buffer. It starts at the
mapped source time, applies the clip speed with an `atempo` chain, stops on
pause and restarts at clip boundaries. The audio clock is not yet the master
clock; A/V resync and prebuffering are follow-up work.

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
| Encoder / mux | bundled FFmpeg, hardware H.264, AAC mux | bounded queue, crash-safe fragments |
| Mic / system audio | miniaudio capture; WASAPI loopback with keepalive; mixed at stop | device pickers, streaming writer |
| Editor preview | BUI Media Foundation video + JPEG scrub filmstrip + warm MF/DXVA exact-frame worker (FFmpeg fallback) | frame cache warmup |
| Preview audio | miniaudio playback device fed by an FFmpeg PCM ring buffer, per clip | prebuffer/resync polish |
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

- The recorder already avoids the two biggest avoidable costs: full-frame
  readback for small areas (crop) and software encoding (hardware H.264).
- Scrubbing deliberately does not call `BKVideo_seek` at pointer rate. The
  filmstrip hides keyframe decode latency, the exact-frame worker replaces it as
  soon as a decoded frame is available, and one exact seek is committed on
  release.
- Recordings use 1 s GOPs; longer GOPs make paused seeks and post-scrub frames
  slower.
- The worker keeps one warm Media Foundation source reader per source. A D3D11
  device plus `IMFDXGIDeviceManager` enables DXVA; the reader outputs RGB32 at
  640xH and the worker reads each DXGI surface through a cached staging texture.
  A one-sample look-ahead keeps the next frame decoded, and only the requested
  frame is converted to PPM/`BKImBuf`; up to 48 frames are cached by source and
  frame. Requests within 20 frames of the reader position decode forward,
  otherwise `SetCurrentPosition` seeks to the keyframe before the target. On the
  1080p60 fixture, release builds measure a 4.7 ms drag median and 5.3–7.6 ms
  p95, with 26–119 ms region seeks (first-far-seek setup included; see
  `performance.md`). If MF or DXVA is unavailable, the worker falls back to one
  persistent FFmpeg MJPEG stream per source (`-ss`, 8-frame prefetch, 24-frame
  catch-up, 48-frame cache), which measures about 10 ms/13 ms drag and
  105–157 ms seeks. A request and a ready condition variable wake the worker and
  waiter directly, so a cached frame is ready in well under a millisecond.
  Preview audio uses a separate miniaudio device and an FFmpeg PCM stream; the
  two clocks are reconciled every 500 ms rather than sample-locked.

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
- GPL/AGPL applies to the whole linked app.
