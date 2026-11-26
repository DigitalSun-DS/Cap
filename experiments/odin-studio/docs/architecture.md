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
- **Audio** is microphone-only today: miniaudio → WAV → AAC mux.
- **Pacing** is CFR; the loop repeats the last frame and catches up short
  stalls with duplicates.

## Editor architecture

`src/editor.odin` currently owns one loaded recording:

```
Editor
  BKVideo                     Media Foundation source reader (BUI)
  preview frame               video node + native image node for scrub
  timeline custom node        ruler, clip bar, playhead, drag, wheel zoom
  Thumb_Set                   background FFmpeg JPEG filmstrip
```

`BKVideo` is a Media Foundation source reader. A seek repositions to a keyframe
and decodes forward synchronously on the UI thread; the displayed frame is
accurate, but a 60 Hz drag cannot use it directly. The editor therefore keeps a
JPEG filmstrip at 1–4 thumbs/second and, during a drag:

1. pauses playback and remembers whether it was playing;
2. hides the video node and shows an image node fitted to the preview;
3. sets the nearest thumbnail as the image source (BUI decodes and caches it on
   worker threads);
4. updates the playhead/labels immediately;
5. on release, performs one exact `BKVideo` seek, shows the video again and
   resumes if it was playing.

If thumbnails are not ready, the fallback is a throttled `BKVideo` seek every
150 ms. A one-second GOP keeps the final exact seek short.

The timeline is a BUI custom node drawn with `BUI_raster_*`. Pointer capture is
handled by BUI's custom-node grab, so dragging outside the track keeps working.
The view is `view_start` + `view_seconds` (a visible-seconds transform, not a
pixel scale).

## Verified building blocks

| Need | Odin today | Plan |
|---|---|---|
| UI | BUI C kit, hand-bound | grow the binding only as widgets are needed |
| Display capture | DXGI Desktop Duplication, crop, cursor | multi-display selection is done; GPU crop is future |
| Window capture | Windows Graphics Capture (free-threaded pool, polling) | resize scaling |
| Area selection | Layered full-virtual-screen overlay | ratios/snapping if wanted |
| Encoder / mux | bundled FFmpeg, hardware H.264, AAC mux | bounded queue, crash-safe fragments |
| Mic | miniaudio | system audio, device picker, streaming writer |
| Editor preview | BUI Media Foundation video + JPEG scrub filmstrip | worker decoder with frame cache |
| Timeline | one clip, ruler, playhead, zoom, scrub | project model, trims, split, multi-clip |
| Project files | none | `project-config.json` compatibility |
| Export | none | offline renderer |
| Camera | none | Media Foundation source reader (phase 3) |

## Phases

1. **Shell (done)** — BUI window, theme switch, headless smoke and screenshot.
2. **Capture (done)** — display, window and area sources; WGC window capture;
   area overlay; cursor compositing; hardware H.264 selection; quality cap;
   mic; AAC mux. Quality uses a maximum height and FFmpeg scaling.
3. **Camera** — Media Foundation source reader; composite the camera bubble.
4. **Projects and editor** — timeline model, BUI custom canvas, preview through
   a worker decoder, open/save local projects. First slice done: one clip,
   preview, drag/zoom, thumbnail scrub. Trimming, multi-clip projects and save
   are next.
5. **Export and shell polish** — offline renderer, presets, settings,
   permissions, tray, hotkeys.

## Project format

Cap's existing `project-config.json` is the reference. Reusing it keeps old
Studio recordings openable during the transition; a cleaner format can replace
it once the editor model is stable. The Rust clip model is the shape to copy:
a clip is a source range (`start`, `end`, `timescale`) referencing a recording
segment, and output layout is derived rather than stored per clip.

## Performance notes

- The recorder already avoids the two biggest avoidable costs: full-frame
  readback for small areas (crop) and software encoding (hardware H.264).
- Scrubbing deliberately does not call `BKVideo_seek` at pointer rate. The
  filmstrip hides keyframe decode latency; exact seeks are committed once.
- Recordings use 1 s GOPs; longer GOPs make paused seeks and post-scrub frames
  slower.
- The next large step is a worker-owned decoder service with a frame cache and
  latest-wins requests, instead of the BUI source reader plus filmstrip. This
  also unlocks audio preview and frame-accurate dragging.

## Risks

- BUI is pre-1.0 and its C API may change between releases. The binding is a
  thin subset and the submodule is pinned; upgrades need a `BK_version()` check
  and a scan of BUI's `CHANGELOG.md` "C API changes".
- The static kit links Blender-derived C++ objects. The build uses the MSVC
  static CRT (`/MT`) and Odin adds `libcpmt.lib`; keep those in sync.
- WGC and Media Foundation are hand-written bindings. WGC is verified for
  window capture; window resizing and multi-monitor edge cases still need work.
- BUI's video has no audio path. Preview audio needs a custom player/decoder
  service, not a wiring change.
- GPL/AGPL applies to the whole linked app.
