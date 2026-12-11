# Architecture and scope

The spike replaces the Rust + GPUI desktop shell with an Odin + BUI shell. The
long-term goal is a full Odin implementation of the local Studio: capture,
editing and local export. No server, account or cloud path exists in this app.

This file keeps the design rationale and structure; status and next steps are
linked from the status section below.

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
  Every recording also saves a timestamped cursor track beside the video for
  the zoom milestone (see [`capture.md`](capture.md#cursor-track)).
- **Encoder** is FFmpeg over a raw BGRA pipe. Capture requires a hardware H.264
  encoder (NVENC, Quick Sync or AMF) and fails with a clear error if none is
  available; x264 is diagnostic only. Recording writes a fragmented MP4 partial
  (playable after a stall abort or process kill); a graceful stop remuxes it to
  the faststart final. GOP is fps/2.
- **Audio** is microphone plus optional system audio: miniaudio capture streamed
  per source to WAV partials (header re-patched periodically, no duration cap),
  read back, aligned/mixed at stop, then AAC mux. A source whose writer or
  readback failed is excluded; the survivor still muxes. System audio uses
  WASAPI loopback with a silent playback keepalive. Selected capture/playback
  devices are persisted in `%APPDATA%\CapOdin\settings.json`.
- **Pacing** is CFR. Capture copies due frames into a bounded queue; a separate
  encoder worker repeats the newest frame for late ticks, and a full queue
  evicts its oldest frame, so an encoder stall never stalls capture. The queue,
  tick claiming, eviction and repeat decisions live in `src/recorder/loop` over
  a frame-source and frame-sink port; `session.odin` keeps the DXGI/WGC,
  miniaudio and FFmpeg adapters and the two workers. The tier-1 `record-engine`
  row drives the same loop with a synthetic source and a counting sink.
- **Session sequence** is `src/recorder/session_engine` over a port table:
  capture spawn and the readiness handshake with a timeout, encoder and loop
  setup, audio start and note precedence, ordered partial release on every
  failure leg, path naming, and the stop sequence (loop finish, worker joins,
  encoder finish, audio alignment, WAV, mux/rename, the cursor sidecar and
  partial cleanup).
  `session.odin` supplies the adapters; a fake table scripts the ordering, so
  the recorder's start/stop failure paths run at tier 0. The real-time
  `record` row remains the hardware acceptance check.

## Editor architecture

`src/model/timeline.odin` owns the editable model; `src/editor_document` owns
the document state (timeline, selection, playhead, zoom selection, dirty flag)
and the whole-document history stack, and orchestrates split/delete/speed/undo/
redo, zoom and track/clip edits over a two-port table (pause, invalidate); the
package is the one place an edit takes a snapshot, mutates, drops a rejected
snapshot and commits; `src/editor_core` owns the
commit/history and selection/playhead clamps, the load-path track and active
source, the waiting-duration rule, the split/delete/speed/history guards, and
the track add/remove/reorder and clip-move guards with their active-track
clamps; `src/editor_state` owns the
pure view, multi-lane layout and surface hit test, snapping, trim/scrub/move
sessions, cut-transition decisions and the playing tick
plan (pause reason, prepare candidate, audio start, playhead step and cut
selection); `src/scene` owns the
output-time frame plan and the export segment projection; `src/composite` owns
the bounded layer decoder pool and the composite order for the media tracks the
program player does not decode; `src/app_actions` owns
the capture source picker (mode, selection clamps, refresh identity and
missing-source status); `src/editor.odin` holds the editor state types, globals,
`editor_reset` and the unload lifecycle; `src/editor_timeline.odin` the custom
timeline node, its events and the split/delete/speed/undo adapters;
`src/editor_tracks.odin` the multi-lane header draw, track add/remove/reorder and
clip drag/drop adapters; `src/editor_zoom.odin` the zoom lane draw and the
region add/remove/drag adapters; `src/editor_attributes.odin` the attributes
dock refresh cache and its zoom/grade click and change adapters;
`src/editor_transport.odin` play/pause/seek and the scrub-to-play flow, the audio
handoff and the playing tick. The tick invalidates the timeline node only when
the rounded playhead pixel changes (`editor_state.playhead_pixel`/
`playhead_repaint` own that comparison, and `editor.playhead_moves` counts actual
repaints), so a slow playhead does not redraw at display rate.
`src/editor_media.odin` media load and attach, filmstrip thumbs, the
preview/scrub overlay and pending scrub requests;
`src/editor_project.odin` project open/save/autosave (`.capodin.json` and Cap)
plus the probe and load; `src/export_gpu` consumes the `scene` plan for the
same output times and renders the upper media tracks through the render core.
See [`editor.md`](editor.md) for the full model and formulas.

```
Timeline
  sources[]                 path, duration, size, fps, audio flag
  clips[]                   source, source_in, source_out, speed, name
editor
  editor_state              view math, hit tests, trim/scrub session, run/cut action, input->action
  scene.frame_at            output time -> layer list (bottom-to-top, opacity)
  scene.audio_at            program track + output run -> embedded/mic/system tracks
  scene.segments            timeline -> clip ranges consumed by export
  playback_engine           program player slots, queue, open/seek/read pump, staging, clock
  composite                 bounded layer decoder pool above the program track
  preview_audio_engine      audio slots, FFmpeg reader pump, prepare/activate, position
  player                    BUI node, composite draw and the MF reader adapter
  BKVideo per source        metadata only (duration/size)
  timeline custom node      ruler, clip bars, trim handles, playhead
  Thumb_Set per source      background JPEG filmstrip
  undo/redo                 whole-document snapshots
```

`editor_player_layer`, `editor_show_time` and `editor_scrub_to` consume
`scene.frame_at` instead of re-deriving output→source mapping. `timeline_event`
is only a BUI translator: it builds an `editor_state.Input_Event`, calls
`timeline_action`, and executes the returned `Action`. Press, motion, release,
wheel and every key binding therefore run at tier 0 without a window. The GPU
export host consumes the same `scene.draw_spec` plan, renders it
through `render.build`/`render_gpu`, and the `export-gpu`/`export-parity`/
`export-zoom` rows decode the encoded file and compare it with that plan; the
render-frame still consumes the same plan at one snapped export time.
A frame has one layer per visible media track with its `scene` opacity;
transitions, camera and overlays extend
the same layer list and the segment/effect model, and export compositing must
consume that plan instead of duplicating the geometry. `scene.audio_at` is the
audio sibling: the caller passes the program track explicitly, and it maps an
output run to that track's embedded audio plus the microphone and system
audio tracks with their start, span, delay and gain. Preview audio and future
export track mixing consume that one projection; `editor*.odin` no longer builds
tracks.

The timeline is gapless: a clip's output start is the sum of the previous clip
durations. A clip's duration is `(source_out - source_in) / speed`, matching the
Rust `TimelineSegment`. Seeking maps output time to source time; playback follows
the audio clock and advances at clip boundaries.

Preview video is a custom BUI node (`player.odin`) over `src/playback_engine`.
The engine owns the slot queue, the open/seek/read pump, staging and the smooth
clock; it reads through a small `media.Source` port so a test can drive it with a
fake reader and an explicit clock. A source may implement `read_texture`; the
engine then gives each slot its own BGRA8 texture on the decoder's D3D11 device
and marks the slot GPU-presentable only when the read succeeded. `player.odin`
supplies the adapters, the BUI frame draw and the thread hooks. The player's
source is the MF adapter only; when MF rejects the file or a read fails, the
source is reported as unsupported. There is no FFmpeg preview fallback:
`src/media_ffmpeg` and `media.Fallback` remain for offline diagnostics and
tests. `src/composite` is the sibling service for the upper media tracks: it owns
a bounded pool of two extra MF readers, each with a double-buffered BGRA8
texture, and decodes the frame at the output time the program player presents
(`scene.layer_output_time` inverts a clip). `render.build` turns one
`scene.Draw_Spec` into the pass list once per frame, so preview and export share
one tested rule: it draws
bottom-to-top from the topmost fully opaque drawable layer, so a stack of
opacity-1 layers is one full-frame blit. A layer under an opaque one is never
decoded either: the pool covers the layers above the program layer, and a taller
stack keeps its top layers. Every texture
stays on the one shared device and the Blt path is serialized. `player.odin`
adopts the program and pooled textures as `render_gpu` sources, runs the plan,
and presents the composed target as one BUI quad; there is no per-layer BUI
draw path.

The engine and the compositor agree on one program selector:
`scene.program_track`, the first visible media track with clips (the lowest
visible media track index). Selection is an editing concern and never changes
it. When that track has no clip at the playhead, there is no program layer and
the pool covers the stack from the top, so a stale player texture is never
labelled as another track. Each slot carries its own request generation, so a
layer whose target did not change keeps its in-flight read. The worker never
destroys a texture: a slot whose source or output size changes moves the old
pair to a retire queue and the UI thread destroys it at the start of the next
publish, before the new plan is drawn. `layer()` hands the UI a pin on the
texture it returns and `unpin` releases it; a pinned texture is never destroyed
by a collect nor used as the worker's write target, and a pinned retire is held
until a collect after its unpin. Pins are UI-thread-only, the worker only reads
the table under the mutex, and shutdown reports an unreleased pin instead of
blocking. An uncovered slot releases its reader and
pair after a few publishes, `player_clear` drops the whole pool, and a read
failure is retried a bounded number of times before it latches for that frame. `main.odin` gates startup on `mf.init_device()` (D3D11 device, video
processor and `SHADER_RESOURCE` support) and on `window_wait_gpu` (BUI's GPU
raster, bounded); a missing device is a fatal diagnostic, not a CPU preview.
`CAP_MF_ADAPTER` is a contract: an unavailable index fails startup instead of
falling back to the default adapter. The engine queues four decoded frames,
advances the clock at clip speed and corrects it toward the audio device
position. A seek repositions the reader and drains to the requested frame off
the render thread; a paused step presents the prefetched frame covering its
target and keeps the frames after it instead of seeking, and the worker keeps
refilling that prefetch while paused. A rewind seeks a short window behind its
target and walks it back, so one seek serves several backward frames.

Zoom is one draw transform, not a second renderer. `src/scene/zoom_cache` owns
the region-to-timeline cache: `zoom_cache_resolve` finds the region that owns an
output time, keeps one `zoom_timeline_build` per draw layer and region, and
returns `{scale, centre, viewport}`; a key hit allocates nothing, and the cache
returns identity when no region or layer owns the time. Preview, scrub and the
GPU export host use it. `player.odin` resolves at the published output time
before its draw: `scene.draw_spec` carries the frame, the resolved view and the
normalized crop (inactive below the active-zoom threshold).
`render.composite_anchor` owns the one sizing rule: the intermediate composite
target is the first drawn layer at or above the program layer (the program
itself, or the opaque layer that skips it), using that layer's decoded
resolution. `render.build`
honors `composite_width`/`composite_height` for that target and always adds a
final Crop/scale pass when the composite differs from the output or a crop is
active, so the last pass writes the exact output size. Preview sets the output
to `preview_policy.preview_target_size` and export sets it to the encoded output
size; either way the pass samples the full decoded composite into 1:1 output
pixels (`BUI_IMAGE_NEAREST` in BUI) with no upscale-then-downscale blur. The
scrub overlay
(`editor_media.scrub_frame_draw`) publishes the same draw spec at
`editor.scrub_time` and draws the composed graph through `player_draw_composed`,
substituting the scrub-decoded texture for the program source; upper layers
resolve through the composite pool and the final pass writes the exact preview
pane size. If the GPU path cannot run, it falls back to one `BUI_raster_image`
of the scrub texture with an explicit status. Its `scene.crop_source_rect` use
keeps `scrub_zoom_draws`/`scrub_zoom_src_min` counting only a real zoom crop,
not the identity scale pass. Preview and scrub decoders are sized once from static
timeline bounds (`scene.timeline_max_zoom` + `preview_policy.zoom_ceiling_width`)
so entering, gliding and exiting a zoom never reopens a decoder mid-playback or
mid-scrub. The GPU export host resolves the same view at each export output
time and passes it to `render.build`. The
cache key is the draw layer (track/clip/source), the clip's output start,
source range and speed, plus the region value; a rebuild re-anchors the clusters
after any edit that moves them. `editor_reset` destroys both caches (`player_clear`
destroys the player's) so a new document never reuses another document's clusters.
An edit requests one frame, which re-crops the texture already on screen. A
region with no cursor samples centres the frame.
The editor also keeps a JPEG filmstrip at 1–4 thumbs/second for trim previews and
a `src/scrub` service over the same source port for scrubbing. During a drag the
editor:

1. pauses playback and remembers whether it was playing;
2. shows the nearest filmstrip thumb and asks the scrub service for the exact
   source frame at the drawn preview size (up to 1280x720); the newest request
   wins. The default backend is a warm Media Foundation source reader with DXVA
   hardware decode; a bounded cache of BGRA8 textures makes nearby revisits
   immediate. The overlay draws the pinned texture. If MF or DXVA is unavailable,
   the source is reported as unsupported; there is no FFmpeg scrub fallback;
3. draws each decoded frame as soon as it lands, even if the pointer has already
   moved past it: the newest frame is always shown, so a fast drag updates at the
   decode rate instead of freezing until the pointer stops. The exact frame is a
   custom node sampling a texture, not the shared image atlas, so
   it causes no whole-window relayout and no atlas reset per frame. The filmstrip
   stays underneath as the drag-start placeholder; exact frames are never
   alternated with thumbnails on the same node. The cache owns the texture and
   the overlay holds its pin until the next frame replaces it;
4. updates the playhead/labels immediately;
5. on release holds the last exact frame until one exact `player_show` seek
   presents the final position (250 ms bound), then shows the player again and
   resumes if it was playing.

Trimming keeps the filmstrip fallback: a generated strip shows 1–4 thumbs per
second, and if no strip is ready the trim preview uses a throttled `player_show`
seek every 100 ms. The all-intra proxy keeps the final exact seek to one decode.

Preview audio is the master clock: `src/preview_audio_engine` opens a miniaudio
playback device through the `src/audio_sink` port and streams FFmpeg `s16le` PCM
for the active clip into a small ring buffer. It starts at the mapped source
time, applies the clip speed with an `atempo` chain, and stops on pause. Two
session slots share the one device. Contiguous same-source cuts keep consuming
one slot. About 2.5 s before a source-changing run ends, the editor fills the
inactive slot and stages the next MF reader; at the boundary the callback is
flipped to the new ring without stopping the device and the player worker swaps
readers plus the predecoded first frame. The player corrects its smooth clock
toward the device position and snaps only on large jumps (above 150 ms; normal
audio callback quantization is filtered). The engine owns the session slots,
worker, prepare/activate, stop and position over an audio `Reader` proc table;
`preview_audio.odin` keeps only the miniaudio adapter and the app wrappers, so
the pump runs tier 0 with fakes and tier 1 with the real FFmpeg reader and a
simulated sink.

`--av-sync-test` covers play, pause/resume and that cut. It asserts that the
audio-clock and video-follow errors stay within the 50 ms limits;
`CAP_CUT_TIMING=1` prints the timestamped swap. Frozen numbers are in
[`performance.md`](performance.md).

Edits are trims, split and ripple delete; undo/redo stores up to 64 clip-list
snapshots. A trim drag records one snapshot at pointer-down and drops it if the
drag did not change anything.

## Status and remaining work

The feature inventory, build commands and user-facing limits live in
[`../README.md`](../README.md). Ordered next steps are in
[`../plan.md`](../plan.md); per-concern gaps and deliberate non-parity are in
[`rust-parity.md`](rust-parity.md). This file does not keep a second status or
phase list.

## Project format

The Odin app writes a versioned `.capodin.json` containing sources and
source-range clips. Sources may also carry the per-source microphone/system
audio fields and an optional source-time cursor track (samples and clicks in
normalized frame coordinates). The timeline carries output-time zoom regions:
start, end, amount and an instant/glide flag. Version 3 adds the regions;
version 4 adds an optional per-clip shader effect (a named id, a version and
normalized parameters; `src/effect` owns the library and capability matrix).
Version 5 adds optional per-clip transition (crossfade) and camera effect
references beside the grade effect. v1-v4 files load unchanged with the new
slots inactive. Paths are absolute, a
relative path is resolved
against the project file, and saves are atomic. It deliberately copies the Rust
clip semantics (`recordingSegment`, `timescale`, `start`, `end`, derived output
offsets).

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
- Recordings use 0.5 s GOPs; longer GOPs make paused seeks and post-scrub frames
  slower.
- The worker keeps one warm Media Foundation source reader per source. A D3D11
  device plus `IMFDXGIDeviceManager` enables DXVA; the reader outputs RGB32 at
  the drawn preview width and the worker decodes each requested
  target frame into a cached BGRA8 texture on the same device.
  A one-sample look-ahead keeps the next frame decoded; `src/scrub` caches the
  textures by source, frame and requested width within a 64 MB budget, and the overlay draws the
  pinned texture through `BUI_PIXMAP_TEXTURE`. There is no ARGB readback and no
  FFmpeg scrub fallback: a missing device or a non-DXGI sample is reported as
  unsupported. Requests within 20 frames of the reader position decode forward,
  otherwise `SetCurrentPosition` seeks to the keyframe before the target. The
  editor decodes at the drawn preview box multiplied by `scene.timeline_max_zoom`
  (capped at source width × quality), so unzoomed timelines decode narrower than
  the 1280x720 cap while zoomed timelines stay crisp without mid-drag reopens. A request and a ready condition variable wake the
  worker and waiter directly, so a cached frame is ready immediately. Drag and
  region-seek numbers are in [`performance.md`](performance.md).
  Preview audio uses a separate miniaudio device, opened through `audio_sink`
  (open/start/stop/position and latency), and an FFmpeg PCM stream; the two
  clocks are reconciled periodically rather than sample-locked.

## Configuration

`src/options` parses the `CAP_*` environment once at startup into one `Options`
struct. `main` then configures each service once (`ffmpeg.configure`,
`settings.configure`, `player_configure`, `mf.configure_adapter`,
`diag_configure`) instead of
reading environment variables at call sites. A value therefore has one parse
site, one default and one test surface (`odin test src/options`); changing a
`CAP_*` variable takes effect on the next start. `src/cli` holds the shared
command-line parsing used by the app and `tools/headless`; `src/testargs` holds
the defaults and the `--gate` list so the harness and the CLI share one type.
Gate assertions run inside the test binary: `check.ps1` passes always
`--gate metric=max` (or `metric>=min`) values, adds `perf_gates` with `-Perf`,
and reports the measured value; the registry's `source` kind supplies the media
argument instead of a per-case
argument template.

## Test architecture

The loop, the registry contract, gates, isolation and build modes live in
[`testing.md`](testing.md). This section keeps only the structural decision:
which code can run where.

| Tier | Runs in | Needs |
|---|---|---|
| 0 | one `tools/test-all` process over every pure package | Odin |
| 1 | software rows: `cap-studio-headless.exe`, plus the windowless `.App` rows | Odin, FFmpeg |
| 2 | window, DXVA, audio and capture rows | BUI build, GPU; a window for some rows |

`scope` selects the binary (`package`, `headless`, `app`) and `tier` the needs
class, so a software `app` row runs in the app binary without a GPU.

Tier 0 is every package with `@(test)` procs beside the code. The registry is
the inventory (`--list-tests --json`); the generated `tools/test-all` aggregate
imports those packages and fails when a registered suite is missing from it.
`src/thumbs` and `src/headless` are BUI-free but have no `@(test)`; the
aggregate's source scan fails a direct spawn and an inheritable `core:os.open`.
Background work has one
lifecycle: `src/job` owns the start/finish/take-once state, the cancel latch,
owned output/error strings, the elapsed clock and the autosave policy;
`export_job.odin` keeps the render thread, the render control, the output kind
(MP4 export or PNG still) and BUI, and `editor_autosave_tick` asks
`job.autosave_due`.
The render thread spawns the GPU host as a child process (the preview
process owns the display adapter's D3D11 device, so the export cannot open the
discrete adapter in-process); `src/export` owns that session and relays the
child's progress lines and the cancel byte over the same `Render_Control`.
Decision ownership is the routing table under
[Where decisions live](#where-decisions-live); this section keeps only the
structural rules.
`export` reaches FFmpeg only through `ffmpeg` and `child`, so it never links
BUI, DXGI, Media Foundation or miniaudio, and it consumes
`model.Timeline`/`scene.Segment` directly instead of mirroring them.
`media` owns the source port and the offline/diagnostic fallback selection;
`media_ffmpeg` is the FFmpeg source adapter for export, thumbnails and
diagnostics, and stays free of BUI and win32. The player's source is MF only;
`player.odin` keeps the BUI node, the MF adapters and the thread hooks,
`src/composite` keeps the pooled layer decoders over the same `media.Source`
port (tier 0 with a fake reader), `decode.odin` keeps the scrub node and MF adapter, `preview_audio.odin` keeps the
miniaudio adapter over `audio_sink`, and `src/child` is the only
process-creation site (spawn, read, kill, reap, capture). The recorder's start/stop
sequence is `src/recorder/session_engine` over a port table; its fake suite covers
the readiness handshake timeout, every partial-release path, the stop ordering and
the mux/rename cleanup, so `session.odin` is adapters only. The same rule holds
for every service: the worker keeps its device and thread handles, the policy
package owns the decisions over a port.
Packages are imported with qualified names; the former `src/*_shim.odin` alias
files were removed. `tools/headless` is a second `main` package over
`harness`/`headless` that links no BUI, no MSVC and no `src/lib`, so tier 1
runs on a clean checkout with only Odin and FFmpeg. `headless` still binds
`core:sys/windows` and `kernel32.lib` through `src/proc_metrics`, so tier 1 is
Windows-only. The generated
`tools/test-all` aggregate imports every pure package, collects each package's
`SUITE_PATH`, and `check.ps1` runs it with `-all-packages`, so tier 0 pays one
build and one process instead of one per package. The imports are
compile-time sentinels: a missing import or a
missing registry row fails the suite instead of silently skipping tests. Odin has
no incremental compilation, so at this size a package boundary does not save
build time; its value is that the package can host `@(test)`, cannot reach BUI
or win32, and that the headless lane links no `src/lib`. `tools/encode-spike`
is a separate GPU spike over `mf`: it proves the decode → BGRA → NV12 →
hardware-encoder → MP4 path and prints one JSON result line; it is not part of
the product build.

The visual seam is the `render` row: it rasterizes the app offscreen without a
window, sets a fixed source/device list and a synthetic timeline, and compares
five scenes with committed goldens. `render_check` owns the pixel diff, the
golden tolerance and the pass rule; `src/render.odin` owns the raster capture,
PNG I/O and the report text; `render_test.odin` owns
the scenes. A layout change therefore fails in about a second with an actual and
diff PNG, instead of waiting for a human to open the app.

The GPU render core is split at the purity boundary. `render` owns the pure
per-frame plan: ordered layer draws, the topmost-opaque start, the intermediate
composite anchor, the zoom crop
pass, adapter preference ranking, pool admission and the BT.709 matrix/range
math. A draw carries the layer's `effect.Ref`; `src/effect` owns the versioned
effect ids, normalized parameters and the capability matrix, and `render`
rejects an unsupported effect as a plan error instead of drawing it ungraded.
`render_gpu` owns the D3D11 executor over `mf`'s device: the HLSL library and
per-device compile cache (one pixel shader per capability, selected per draw),
blend/raster/sampler state objects, the BGRA8 target
pool, pass execution and a staging readback for offscreen checks. Passes are
recorded on a deferred context and executed as one command list with state
restore, so the shared immediate context that BUI and the MF workers use keeps
its state. The `render-core` row drives both without a window and
compares 320×180 goldens; a missing adapter fails the row instead of skipping.

The result contract, the `--gate` assertions and the registry fields are
specified in [`testing.md`](testing.md) and enforced by
`src/harness/harness_test.odin` and `thresholds_test.odin`. The design point
that belongs here: the scheduler is `src/suite`, a package over
`harness`/`testargs`, and it holds no per-case knowledge, so adding a case edits
no scheduling code. `check.ps1` keeps only the build, fixture and tier 0 work
that needs PowerShell.

Fixture content is a design decision: the sync pair is generated as Main
profile without B-frames to match the capture encoder, `bars-1080p60.mp4` is
low-frequency so dense test patterns do not overstate the chroma-scaling
difference, `cut-project.capodin.json` is the 1080p source-cut regression and
`cut-tiny-project.capodin.json` is the fast 3 s cut. Generation and hash
verification are described in [`testing.md`](testing.md).

## Where decisions live

This table is the routing source of truth for the experiment: a policy change
goes to the package that owns it, and an app file (`editor*.odin`, `player.odin`,
`decode.odin`, `preview_audio.odin`, `main.odin`, `session.odin`,
`export_job.odin`) keeps adapters and wiring only.

| Package | Owns |
|---|---|
| `app_actions` | capture source picker, selection clamps and missing-source status |
| `audio_graph` | preview audio filter and mix graph strings |
| `audio_ring` | preview sample ring, zero-fill and starvation |
| `audio_sink` | playback device port: open, start, stop, latency and position |
| `bench_report` | benchmark metric contract, aggregation, comparison and baseline merge |
| `bui` | hand-written Odin binding over the BUI kit C API (subset) |
| `capture_geometry` | capture rect, crop, display overlap, RGBA fit and the area-selection overlay geometry (handle hit, label placement, drag/min-size, screen translate) |
| `capture_options` | fps and quality presets to capture options |
| `child` | the only process-creation site: spawn (stdout, stderr, stdin, or stdin plus stdout), read, kill, reap and capture |
| `cli` | shared command-line parsing and defaults |
| `composite` | bounded layer decoder pool and composite order above the program track |
| `cursor` | cursor samples/clicks, capture sampler dedupe and the cursor sidecar format |
| `editor_document` | document selection/playhead/zoom state, the attribute target precedence, whole-document history, and the split/delete/speed/undo/redo/zoom/track/clip/effect edit orchestration over pause/invalidate ports |
| `editor_core` | editor commit/history and selection/playhead clamps, load-path track and active source, split/delete/speed/history guards with their fixed messages, track add/remove/reorder and clip-move guards with the active-track clamp, and the zoom add-span/amount policy |
| `editor_state` | view math, multi-lane layout and surface hit test, zoom lane hit test and edge/body drag session, snapping, clip/track drag sessions, trim/scrub sessions, transport, tick plan (resolved clip span and playhead), the duration-adoption decision, input mapping and the cut boundary/next-clip decision |
| `export` | export plan (program and upper-layer segments, the audio-track mix, the opaque-layer skip), the mixed-PCM audio pipe, deterministic frame grid, output naming, the export status text, the GPU-child session (project snapshot, spawn, progress lines, cancel and staging cleanup) and the pure LRU reader-pool table |
| `export_gpu` | GPU export host and still renderer: encoder-adapter pinning, layer decode over a bounded `mf` reader pool, render-core execution, NV12 handoff, AAC audio mux, SinkWriter staging, progress and cancel; the child-process entry that runs a saved project, and the `--render-frame` PNG still at the snapped export time |
| `ffmpeg` | tool paths and encoder arguments |
| `frame_budget` | the shared reservation ledger: priority caps, Program commits over budget, lower classes admitted only inside the remainder, no cross-owner eviction; `Prefetch` sits below `Scrub` so speculative frames are denied first; the mutex-guarded `Shared` is the process-wide instance |
| `harness` | the test registry, result JSON and metric gates |
| `headless` | tier-1 runners shared by the app and the headless binary |
| `history` | undo/redo snapshots of the whole document via `model.timeline_copy` |
| `job` | background job lifecycle and autosave policy |
| `jsonfile` | atomic JSON write and temp cleanup |
| `media` | source port, error ownership and the offline/diagnostic fallback selection |
| `media_ffmpeg` | the FFmpeg PPM source adapter |
| `mf` | Media Foundation/DXVA reader, RGB32/NV12 adapters, GPU slot textures and the Blt path, the priority-ordered immediate-context owner and D3D11 readiness, DXGI adapter/encoder capability probe, the GPU BGRA→NV12 encoder target, DXGI encoder samples and the encoder-queue backpressure that keeps the NV12 ring safe; NV12 decoder output and VideoProcessor convert-on-serve for the scrub reader (`CAP_SCRUB_NV12`, default on), and the all-intra writer variant (`writer_open_all_intra`) for proxy generation |
| `mf/context_owner` | immediate-context turns: class priority, bounded aging and FIFO tickets, with the holder never preempted |
| `mf/format` | MF frame index, PAR output size and row packing |
| `model` | track timeline model, track/clip mutations, project JSON v5 (v1-v4 migrate) with timeline zoom regions and per-clip grade/transition/camera effects, the embedded-audio tri-state, structural validation, and playback selection |
| `options` | `CAP_*` environment parsing and defaults |
| `playback_engine` | player pump, staged cut, clock, audio-start decisions and per-slot GPU frame textures |
| `player_state` | player queue selection, draining and stage matching |
| `ppm` | PPM header framing and ARGB packing |
| `preview_audio_engine` | preview audio pump, slot activation and position |
| `preview_transition` | preview crossfade capture identity (clip/track/source/from source), window end and mixed/missing counters |
| `preview_policy` | preview/scrub sizing (quality caps, zoom ceiling, exact pane target), proxy generation size (`proxy_width`/`proxy_height`), reopen deadband, rate and frame index |
| `proc_metrics` | process CPU time and peak RSS for benchmark rows |
| `project_io` | recording names, project paths, source metadata fill, and the proxy sidecar path/stamp/decision including encoder identity (plan 4.7/4.8) |
| `proxy_gpu` | all-intra proxy generation: encoder selection (`CAP_PROXY_ENCODER`, default x264; `mf` selects the hardware SinkWriter path), sequential original decode at proxy size + NV12 handoff (MF) or the offline ffmpeg libx264 child (x264), staging finalize/rename, progress and cancel; no render core (plan 4.7/4.8) |
| `proxy_gpu/policy` | proxy bitrate, encoder selection, x264 argv and `-progress`/duration parsing, PSNR floors and ffprobe/ffmpeg probe parsing (pure part of `proxy_gpu`) |
| `recorder` | capture adapters (DXGI/WGC, miniaudio, FFmpeg) and the session |
| `recorder/audio_align` | mic/system offset alignment and mixing |
| `recorder/loop` | capture and encoder pacing, eviction and frame repeat |
| `recorder/pacing` | CFR frame counts and encoder tick scheduling |
| `recorder/queue` | bounded capture queue eviction and release |
| `recorder/session_engine` | capture start/stop sequence, cleanup and paths over a port table |
| `recorder/session_state` | capture start/stop planning, output size and note precedence |
| `recorder/wav` | WAV header and sample count |
| `render` | pure per-frame render plan from a `scene.Draw_Spec`: layer draws, the topmost-opaque start, the intermediate composite anchor, adapter preference and pool admission, and BT.709 matrix/range math |
| `render_gpu` | D3D11 executor over the shared `mf` device: HLSL compile/state cache, BGRA8 target pool, adopted host/decoder texture sources, deferred-context pass execution and offscreen RGBA readback |
| `render_check` | RGBA image comparison, golden tolerance and pass rule, and diff images |
| `runplan` | build-mode selection, `-Only` validation, fixture needs and staleness |
| `scene` | per-track output-time frame layers (bottom-to-top), the program-track selector (first visible media track with clips), the per-output draw spec (frame, resolved zoom view, gated crop, target sizes), program-track audio mapping, export segments, Cap-style auto zoom regions, the cursor-follow zoom resolver and the normalized/source-pixel crop rect |
| `scrub` | scrub request, cache admission through the frame budget, forward prefetch (cache blit), and session reuse |
| `scrub_bench` | benchmark regions, percentiles and the request-to-frame loop |
| `scrub_source` | the MF scrub cell and its `media.Source` adapters; NV12/ARGB32 output subtype from `CAP_SCRUB_NV12` |
| `settings` | settings persistence and `CAP_SETTINGS_PATH` |
| `suite` | `--run-suite`: row selection, child spawn, timeout, report and `--check-bench` planning |
| `testargs` | test argument defaults and the gate list |
| `thumbs` | background JPEG filmstrip |

The BUI host-device and external-texture delta is not a package: it is the
tracked patch set in `patches/bui`, applied by `build.ps1` to a throwaway
worktree. `vendor/bui` stays a clean submodule, and the lib key includes the
patch hash. A second patch adds `BK_imbuf_set_stream`: a small UI image (the
Lucide icons) asks for a texture of its own instead of BUI's shared image atlas,
which large preview/scrub images can reset. This keeps toolbar, track-header and
zoom-lane icons stable across theme rebuilds and atlas churn; the custom draws
set `BuiPixmap.stream` directly.

`src/build_config.odin` defines `SUITE_ENABLED :: #config(SUITE, false)` and the
suite code is gated on it: a plain `build.ps1 -NoRun` build has no
`--list-tests`, `--run-suite` or `--test` surface and no windowless UI-test
dispatch, and rejects those arguments with exit 2. `build.ps1 -NoRun -Suite`
sets `-define:SUITE=true` and records `suite` in `.build/cap-studio.defines`;
a plain build records `app`, so `check.ps1 -SkipBuild` can refuse a binary that
cannot run the rows it is about to schedule. `check.ps1` always builds the app
with `-Suite`; `build.ps1 -Headless` is unchanged.

The run policy is split the same way: `src/runplan` owns build-mode selection
and its reason, `-Only` name validation, registry-derived fixture needs, the
default fixture per tier and the staleness verdict. `src/suite` owns the
benchmark plan over the same registry rows (`bench_runner`, scale, args, source
and variant env), exposed by `tools/headless --check-bench`. `tools/headless`
exposes the run policy as `--check-plan` and `--check-stale`, and
`scripts/check.ps1` only gathers the facts (paths, hashes, recorded mode and
defines), generates fixtures, builds the planned binary and runs `--run-suite`.
`scripts/bench.ps1` does the same for benchmarks: it runs the planned passes and
hands their `results.json` to `--bench-report`. The named-mutex
locks stay in PowerShell on purpose: a mutex's lifetime must match the
PowerShell process, and a helper process would add a second failure mode.

## Risks

- BUI is pre-1.0 and its C API may change between releases. The binding is a
  thin subset and the submodule is pinned; upgrades need a `BK_version()` check
  and a scan of BUI's `CHANGELOG.md` "C API changes".
- The static kit links Blender-derived C++ objects. The build uses the MSVC
  static CRT (`/MT`) and Odin adds `libcpmt.lib`; keep those in sync.
- WGC and Media Foundation are hand-written bindings. WGC is verified for
  window capture and resize scaling; multi-monitor edge cases still need work.
- Child processes inherit inheritable handles (`os2.process_start`). All
  process creation now goes through `src/child.start_desc`, and a tier-0 source
  scan fails a direct spawn outside `src/child`. File
  writers must use `os2.write_entire_file`; `core:os.open` handles are
  inheritable and can be held by a concurrent FFmpeg child until it exits. The
  scan also allows `core:os.open` only in the directory reader and test files.
  `os2.pipe` also marks both ends inheritable and its `File` does not expose the
  handle, so `src/child` ends a stream from the child's exit state instead of
  waiting for EOF; that is why the poll path exists. The Odin `os2` process API
  leaks the `CreateProcessW` thread handle (it exposes only the process handle),
  so each spawn costs one handle until the process exits; `child.run_capture`
  at least closes the process handle, which `os2.process_exec` did not, and the
  `lifecycle` row gates application-owned resources rather than total handles.
  That row also polls `BK_image_poll` after every unload (`lifecycle_reap`, from
  `src/lifecycle_test.odin`) because a headless run has no BUI window loop to
  hand finished decodes back to the cache; it reports `image_entries` and
  `image_bytes` (both 0 in this row). Total handle growth stays ungated.
  `lifecycle_handles_settled` waits for the decode worker to be idle
  (`decode_live_sessions() == 0`) and the handle count to hold for 250 ms (3 s
  deadline). The row samples that count after every measured cycle (8 cycles)
  and reports `handle_cycle_N`, the consecutive `handle_step_N`, `handle_steady`
  (the larger of the last two steps) and `handle_min_step`.
  The local Odin core is patched with the upstream `CreateProcessW` thread
  close (`core/os/os2/process_windows.odin` closes `process_info.hThread`);
  drop the patch when the toolchain is upgraded. Before it, every 4-cycle run
  had a positive minimum step (steps 2/3/1, 1/4/1, 1/3/3). After it the minimum
  step is 0 in every run (8-cycle steps 167/4/2/0/2/0/0, 1/2/0/2/1/0/0 and
  2/0/0/0/2/0/0), so the `lifecycle` row gates `handle_min_step=0` alongside
  `live_leaks=0`. A systematic per-open leak raises every step, while one-time
  lazy initialization raises only one; a total-delta gate would be flaky
  because the baseline is bimodal. Four cycles were not enough: the first run
  after a build produced steps 2/2/2 and failed the gate, which is why the row
  samples 8.
- BUI's video has no audio path. Preview audio uses a separate miniaudio device
  and FFmpeg PCM stream; it is not sample-locked to the video clock.
- The `src/editor*.odin` app files (editor state, timeline, transport, media and
  project wiring), `src/playback_engine`, `src/decode.odin` and
  `src/preview_audio.odin` still contain UI or hardware effects, but the policy
  decisions are in the packages routed in
  [Where decisions live](#where-decisions-live); `main` applies them and keeps
  the BUI wiring. The document state and every document edit live in
  `src/editor_document`, so the app keeps nodes/media/sessions and supplies the
  pause/invalidate adapters. The player's reader, clock, threads and both adapters are
  behind `media`/`playback_engine` and exercised at tier 0/1 with fakes and a
  real FFmpeg source. The prepared cut
  is a `Handoff` port, so the audio-then-reader ordering and its partial-failure
  restart are tier-0 tested; the editor files only supply the real callbacks. The
  scrub cache and session decisions are in `src/scrub` (tier-0 fake suite plus
  `scrub-engine` at tier 1), the playback device is behind `src/audio_sink`, and
  the preview audio pump is in `src/preview_audio_engine` (tier-0 fakes plus
  `preview-audio-engine` at tier 1). The capture session's start/stop decisions
  are planned in `src/recorder/session_state` and executed in
  `src/recorder/session_engine`, and its frame/encoder pacing, eviction
  and repeat loop is `src/recorder/loop` (tier 0 plus `record-engine` at tier 1);
  the DXGI/WGC, miniaudio and FFmpeg adapters still need a tier-2 machine. Plan
  item 9 tracks the remaining adapters.
- Preview/export parity now shares `scene.frame_at` and `scene.segments`: preview
  composites the upper media tracks with `src/composite` (bounded pool,
  `player-multi` row) and export projects the same visible upper tracks through
  the render core, dropping a layer a higher opaque layer fully covers. Zoom is
  one crop pass over the composed picture in both: preview resolves the source
  rect for its render, and the GPU export host resolves the same rect at each
  output time and builds a render-core crop. `export-zoom` runs the multi-track
  project on the GPU host and compares the encoded frame with a preview-policy
  render, while `export-gpu`/`export-parity` cover the single-source host. The
  render-frame action and `--render-frame` reuse that host without the encoder:
  they floor the requested time to the same frame grid, render one still at the
  project output size and write a PNG. There
  is no FFmpeg video graph or CPU video fallback. Transitions and camera still
  need the export effect plan. The `render` goldens cover the window layout and timeline,
  not playback: a windowed row still needs an unlocked desktop, and the goldens
  are per machine and raster adapter.
- GPL/AGPL applies to the whole linked app.
