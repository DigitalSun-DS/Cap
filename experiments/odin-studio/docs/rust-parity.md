# Rust Studio vs Odin Studio — parity notes

This compares the current Odin spike (`explore/odin-bui`) with the Rust
desktop Studio on `upstream/main` at the time of writing. It is a working map of
what is deliberately the same, what is still missing, and which differences are
acceptable for a local-only spike.

## Short version

The Odin app mirrors the important capture shape of the Rust app:

- display, window and area targets;
- two window semantics: follow the window (WGC item) or record its screen
  region (DXGI crop);
- a full-screen area-selection overlay;
- Windows Graphics Capture for window capture, including cursor and no border;
- hardware H.264 (NVENC/QSV/AMF/MF) with an x264 fallback;
- a one-second keyframe interval and constant-rate output;
- a thumbnail-backed scrub preview that keeps the UI responsive while the
  warm MF/FFmpeg decoder resolves a keyframe seek.

The editor now has the Rust timeline's core shape: sources and source-range
clips, output↔source mapping, trim, split, ripple delete, undo/redo, local
project save/open, a display-only Cap project writer and an FFmpeg export. It
also has a worker-owned exact-frame decoder, an audio-mastered custom preview
player at 60 fps with zero dropped frames, and a mixer for embedded audio plus
Cap microphone/system tracks. The remaining gaps are transitions, multiple
tracks, Cap transitions and per-track data, a compositor-based export and
camera.

## Capture

| Concern | Rust | Odin today | Status / decision |
|---|---|---|---|
| Targets | `ScreenCaptureTarget::{Display, Window, Area, CameraOnly, AudioOnly}` | Display, Window, Area plus a System audio toggle | Display/window/area targets done; system audio is an independent toggle, camera absent |
| Window semantics | `WindowCaptureStyle::{ScreenRegion, FocusedWindow}` | `Source.follow_window`; UI toggle **Follow window** | Same two semantics |
| Display capture | WGC display item via `scap-direct3d` | DXGI Desktop Duplication | Intentional: no capture border, proven path |
| Window capture | WGC `CreateForWindow` (follow) or display crop (region) | WGC `CreateForWindow` (follow) or DXGI crop (region) | Matches |
| Area capture | Display item + GPU `D3D11_BOX` crop | DXGI crop on the CPU readback path | Same pixels; GPU crop is future work |
| Area selection | Per-display transparent overlays, ratios, snapping, per-display controls | One virtual-screen layered overlay, dim outside, border, handles, size label | Usable replacement; presets/snap/multi-display are missing |
| Window list | Filtered windows with thumbnails and app icons | Filtered `EnumWindows` list in a dropdown, Refresh button | No thumbnails yet |
| Display list | Cards with live thumbnails | Dropdown from DXGI outputs | No thumbnails yet |
| Bounds | `DwmGetWindowAttribute(DWMWA_EXTENDED_FRAME_BOUNDS)`, clamps to display | Same DWM bounds, clamps to display | Matches |
| DPI | Per-monitor v2; physical pixels for Windows capture | Per-monitor v2; physical pixels | Matches |
| Window resize | Recreate pool + scale to initial output size | Bilinear CPU fit to the initial output, centred bars | Matches user-visible result |
| Cursor | Separate cursor timeline/metadata for Studio; optional burned cursor | WGC cursor for window; GDI-composited cursor for display/area | Usable burned cursor; no cursor metadata/effects |
| Frame delivery | On-change + frame pacer repeats last frame | CFR loop repeats last frame | Same user-visible result |
| Backpressure | Bounded 300-frame channel, 50 ms stall budget, drop | Bounded 4-ready + 2-held frame queue, encoder worker, oldest-frame eviction, CFR repeats | 30 s stall test keeps 900/900 frames at 30.000 s; no capture-thread stall |
| Encoder | Media Foundation H.264 MFT, GPU NV12; FFmpeg fallback | FFmpeg `h264_nvenc` → `h264_qsv` → `h264_amf` → `h264_mf` → `libx264` | Comparable hardware path; no zero-copy texture upload |
| Keyframes | Fragmented 2 s segments / encoder GOP | `-g fps` (1 s) | Better for editor seeks |
| Audio | Mic + system audio, AAC, A/V clock, gaps/padding | Mic mono + WASAPI loopback stereo, equal-gain mix at stop, first-callback start alignment, stereo AAC; 10 min buffers; selectable devices | Core capture done; no per-app capture or streaming writer |
| Capture loss | Health events, restart policy, keep media | Window close/minimize sets a note, keeps recorded media | Basic behavior |
| Permissions | macOS TCC + Windows privacy settings messaging | WGC/desktop errors surfaced as text | Gap |

## Editor and timeline

| Concern | Rust | Odin today | Status / decision |
|---|---|---|---|
| Project model | `project-config.json` + `recording-meta.json`; source-range clips, timescale, transitions, holds, 12 track types | `.capodin.json`; sources + ordered clips, source range, speed; Cap project import and display-only write | Core clip model matches; Cap projects open ignoring transitions, camera, cursor, separate audio and other tracks; Save writes `.capodin.json`; **Save Cap…** writes a new directory with remapped segments and placed media |
| Time model | Output time ↔ source time via `TimelineFrameMapping` | `timeline_at` output→source; playback maps video clock back | Matches for gapless clips; no transitions/holds |
| Preview | Dedicated GPU compositor; per-track decoders; latest-wins render queue; paused preview at 0.65 scale | Custom BUI player node (`player.odin`): MF/DXVA sequential decode into a four-frame queue, GPU raster draw, worker-thread decode, audio-mastered smooth clock, BGRA8 slot textures on the shared device; `src/composite` adds a bounded two-reader pool and draws the visible upper media tracks bottom-to-top; unsupported sources are an error | Works for multi-clip, paused seek and two-layer composite; no zoom or transitions yet |
| Playback | Wall-clock playback thread, 60 Hz, 4 decode-ahead tasks, 4-frame render cache, latest-wins | Custom BUI node; 60 fps target, four decode-ahead frames, audio-mastered smooth clock with large-jump snap, staged next reader at cuts; each slot draws a GPU texture (no CPU readback) | 59.9 fps and zero dropped frames over 60 s; 59.8 fps across a source-changing cut with a 33 ms max interval; p99 interval 21.1 ms before the GPU texture path; A/V lag ~3 ms ahead; decode p50/p95 1.0/1.9 ms at 720p vs Rust 3.0 ms at 1080p |
| Audio preview | Persistent cpal output, video-master clock, 40 ms resync, progressive mix | miniaudio output fed by a multi-track FFmpeg PCM ring (embedded + Cap mic + Cap system); audio is the master clock; ~10 ms error; contiguous and source-changing cuts prepared ahead | Separate tracks audible; source-changing cuts swap prebuffered sessions (cut audio 5.8–9.9 ms, video 10.0 ms) |
| Scrubbing | Watch channel + 33 ms presentation gate; pooled readers at strategic keyframes; frame cache; latest-wins | Warm MF/DXVA source reader at the drawn preview size (≤1280×720), one-sample look-ahead, cached BGRA8 textures, latest-wins, exact-frame overlay; no readback or software fallback | Bench drag p50/p95 5.00/6.68 ms on 1080p60 at the 1280×720 cap; region seeks 37–75 ms (median 67, first-seek setup included), matching Rust's 49 ms median (see `performance.md`) |
| Timeline rendering | GPUI elements + canvas paths, culling, waveform cache, 100 Hz playhead invalidation | BUI custom raster node, ruler, clip bars, trim handles, playhead, drag, zoom | Minimal but responsive |
| Editing | Trim, split, ripple delete, transitions, undo/redo (whole-project snapshots), snapping | Trim, split, ripple delete, undo/redo (whole-document snapshots) | Core edits done; no transitions/snapping; last-clip delete guard matches |
| Speed | Per-clip timescale 0.25–8 with audio modes | Presets 0.25–8 in the timeline controls; preview drops frames above the display cadence and export re-times with `setpts`/`atempo` | UI works; no per-clip audio mode |
| Timeline thumbnails | None (clip boxes + waveforms) | Exact-frame scrub overlay plus a low-resolution JPEG filmstrip from `src/thumbs`, shown at drag start (see [Scrub architecture](#scrub-architecture-in-odin)) | Filmstrip and exact-frame preview; parity or better |
| Export | Offline renderer reuses the same compositor/decoders; audio thread; turbo chunks | FFmpeg `trim`/`setpts`/`concat` graph on a worker, consuming `scene.segments`; hardware H.264 + AAC with silence fill for sources without audio; `-progress` reporting, cancel via process kill, `partial` staging renamed on success | Works for cuts; not a compositor; a cancel leaves no file |
| Persistence | Atomic project save, migrations, debounced writes | Atomic `.capodin.json` save/open with 2 s debounced autosave; explicit Save; atomic Cap project write | No migrations; Cap writer is display-only and never updates the opened project |
| Crash recovery | Fragmented recording and recovery paths | Final MP4 only | Gap |

## Scrub architecture in Odin

`BKVideo` still supplies source metadata and duration, but preview playback is
driven by the custom player node. The player reads the active source
sequentially through the same MF/DXVA device, queues four frames, and selects
against an audio-mastered QPC clock. A seek repositions the reader and drains
to the requested frame; the UI never decodes on the render thread.

The Odin editor therefore:

1. extracts a low-resolution JPEG filmstrip once per clip in a background
   FFmpeg process (the `thumbs` package; 1–4 thumbs/s, capped at 600 frames) for trim
   previews;
2. shows the nearest filmstrip thumb as the drag starts, under a separate
   exact-frame overlay;
3. asks `src/scrub` for the exact frame at the scrub position. The default
   backend is one warm Media Foundation source reader per source with a D3D11
   device manager (DXVA), RGB32 output at the drawn preview size (up to
   1280x720), a one-sample look-ahead and cached per-frame BGRA8 textures. Only
   the requested frame is decoded, into a texture the overlay samples directly;
   there is no ARGB readback. If MF or DXVA is unavailable, or a sample is not
   DXGI-backed, the file is reported as unsupported. `CAP_SCRUB_DECODER=ffmpeg`
   is diagnostic-only. Requests are latest-wins; an MF decode superseded while in
   flight is still delivered;
4. draws each exact frame as soon as it lands with a streaming-texture custom
   node (no shared atlas entry and no whole-window relayout per frame), showing
   the newest frame even when the pointer has moved past it. The filmstrip is
   never alternated with exact frames on the same node (that swap was the 480 px
   flicker), and the displayed imbuf is pinned in the cache; on release it holds
   that frame until one exact `player_show` seek presents;
5. uses a 100 ms throttled `player_show` only for trim previews when no
   filmstrip is ready.

This still lacks Rust's keyframe-indexed reader pool and presentation gate, but
the warm MF reader matches Rust's seek median: requests hit the 64 MB frame cache,
stay within 20 frames of the decoder for forward reads, or seek to the keyframe
before the target. The remaining seek cost is GOP preroll plus the first DXVA
setup after opening a file. Recordings use a one-second GOP so that preroll is
bounded; the FFmpeg fallback is used when MF/DXVA cannot run or the file is not
hardware-decodable, and the disable is per file.

## Performance decisions already applied

- WGC for window capture so occluded windows record correctly; DXGI for
  display/area to avoid WGC's capture border.
- DXGI crop for area/window-region so only the needed pixels are read back.
- Hardware H.264 auto-selection, reported in the UI.
- One-second keyframe interval.
- Even output dimensions and a fixed output size.
- GDI cursor compositing with a small cached DIB.
- Thumbnail scrub preview plus exact seek on release.
- Condition-variable request/ready wakeups for the exact-frame worker.
- A warm Media Foundation/DXVA reader with a one-sample look-ahead and a 64 MB
  BGRA8 texture cache. Exact frames are decoded into textures; the overlay
  samples them through BUI with no CPU readback. An unsupported source is an
  error; there is no software scrub fallback.
- CFR duplicate catch-up to keep wall-clock duration on short encoder stalls.

## Deliberate non-parity for now

The canonical limits lists are [`../README.md`](../README.md) for user-facing
limits and [`../plan.md`](../plan.md) for engineering limits; the per-concern
rows above say what is deliberately the same and what is still missing. The
camera toggle was removed rather than left fake, and the Odin project file
remains a simpler source + clip schema.

## Suggested next slices

See [`../plan.md`](../plan.md) for the current ordered next steps.

## References

Rust: `crates/recording/src/sources/screen_capture/windows.rs`,
`crates/scap-direct3d/src/lib.rs`, `crates/recording/src/capture_pipeline.rs`,
`crates/editor/src/editor_instance.rs`, `crates/editor/src/playback.rs`,
`crates/rendering/src/decoder/`, `apps/desktop-gpui/src/editor_timeline.rs`,
`apps/desktop-gpui/src/target_overlay.rs`.

Odin: `src/recorder/capture.odin`, `src/recorder/wgc.odin`,
`src/recorder/source.odin`, `src/recorder/session.odin`,
`src/recorder/encoder.odin`, `src/area_select.odin`, `src/model/timeline.odin`,
`src/cap_project/cap_project.odin`, `src/editor*.odin`, `src/export/export.odin`,
`src/export_job.odin`, `src/thumbs/thumbs.odin`.
