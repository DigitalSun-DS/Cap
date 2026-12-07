# Odin Studio Plan

Status: local-only Odin + BUI experiment in `experiments/odin-studio`. The Rust
app and the rest of the repository are untouched. [`README.md`](README.md) owns
what works today, the build/command catalogue and user-facing limits;
[`docs/testing.md`](docs/testing.md) owns the test loop; this file is the
milestone and handoff record. Design rationale is in `docs/`.

## Direction

Cap is a reference for getting started, not a compatibility target. We are
building a different editor and will diverge freely:

- **Conventional tracks.** A timeline has media (video) tracks and audio
  tracks. Clips live on tracks and are composited by track order. We do not
  copy Cap's one-track-per-feature layout (display, camera, cursor, zoom,
  keyboard, text as separate tracks).
- **Zoom is an effect, not a track.** A zoom is a region in output time that
  follows the recorded cursor. The user edits the region and the amount; the
  anchor is derived from cursor data, never picked by hand.
- **No Cap parity work.** No Cap writer track parity, no Cap project config
  fidelity, no byte-matched presets, no `rust-parity.md` backlog. Cap project
  import is gone; an old recording opens as an ordinary media file.
- **Order of work:** multi-track editing and a Cap-like zoom first, then polish
  UI, capture and export. Big features wait for that polish pass.
- **Performance is a product feature.** Scrubbing and preview rendering stay
  best in class. A new capability ships with a measured loop, not after one.
  Latency is hidden by streaming and prefetch, never by blocking the frame; see
  [Media pipeline direction](#media-pipeline-direction).
- **Hardware or error.** Preview, scrub, the UI raster and capture are hardware
  paths. A machine that cannot run them gets a clear error; there is no silent
  CPU/software fallback. Transient device loss may recover within a bounded
  retry budget; unsupported media is an error, not a reason to switch decoders.
  Export, thumbnails and diagnostics may use software. The full rule is in
  [`AGENTS.md`](AGENTS.md#failure-policy-hardware-or-error).

## Media pipeline direction

Goal: an editor with the performance and design of a game engine. The frame
loop runs at display rate and never blocks on a decoder; media is streamed and
cached like GPU assets, not fetched synchronously. Decoding is a hard constraint
(serial GOP dependency, expensive random access), not the greatest obstacle: the
obstacle is a request-driven pipeline that stalls on seeks.

- **Decode is an asynchronous producer.** A per-source decode agent fills a
  frame cache ahead of demand; the UI presents the closest ready frame and
  drops or duplicates instead of stalling.
- **Budgeted residency.** One global VRAM budget, not a per-reader cap, holds
  decoded frames around the playhead, shared by the program layer and the
  composite followers with program priority.
- **Keyframe index.** Each source records sync-sample timestamps and GOP spans
  at open or lazily, so prefetch and eviction know what a seek costs and no
  seek is rewound blindly into an earlier GOP.
- **Scheduler.** Playhead direction and velocity drive prefetch and
  cancellation; a playhead jump cancels speculative work. All readers share one
  D3D11 immediate context, so the scheduler owns priority and prevents
  prefetch from starving the foreground.
- **GPU-resident frames.** Frames stay on the GPU; effects are render passes on
  resident frames, never a reason to reopen a decoder.
- **Determinism.** What frame is needed when stays in pure, testable packages;
  only streaming, ownership and scheduling live in workers.

This generalizes today's single scrub session (one reader, a 48-entry/64 MiB
texture cache) and the bounded two-follower composite pool. It does not change
the hardware-or-error policy: there is still no software preview fallback.

## Rendering stack decision

**Keep BUI on D3D11 for the first release. Draw decoded frames as host textures
on BUI's own device. Do not make WebGPU a v1 requirement.**

The evaluation (2026-11-30) compared BUI, a BUI + WebGPU backend, Dear ImGui +
WebGPU, and a custom WebGPU UI. The measurements are the `.build/ui-eval/`
probes and upstream docs; the decisive facts:

- **The player no longer reads frames back.** MF's `MFVideoFormat_RGB32` output
  is a single-slice `B8G8R8X8_UNORM` texture with `RENDER_TARGET |
  SHADER_RESOURCE` (measured on the Intel UHD 630 and RTX 2060), not the NV12
  DPB array the first evaluation assumed. A `VideoProcessorBlt` (or a
  same-device copy) turns it into a single-slice BGRA8 slot texture; BUI samples
  that texture in place.
- **True zero-copy is still unavailable.** An `open_nv12` reader produces a
  single-slice NV12 texture without `SHADER_RESOURCE`, so no plane view can be
  created; MF also recycles its RGB32 textures, so the sample cannot be queued
  without a copy. One GPU copy is the floor.
- **One GPU copy is cheap.** `VideoProcessorBlt` X8→BGRA8 measured 0.29 / 0.69
  ms (p50 / p95) at 1280×720 and 0.43 / 1.01 ms at 1920×1080 on the Intel UHD
  630; the earlier shared-handle probe measured 0.10–1.69 ms depending on the
  adapter and resolution.
- **BUI is already the fastest UI path.** It is D3D11, damage-driven and
  passes parity. Its new D3D12 backend is +0.4–1 ms CPU/frame versus D3D11
  (upstream v0.6.0 changelog). A WebGPU backend adds another layer and loses
  dirty-rect/async present.
- **A BUI WebGPU backend is a real project, not a patch.** Upstream v0.6.0 has
  a `BuiGpuOps` vtable and a D3D12 template, so an in-tree backend is ~900–1,300
  lines C + a ~500-line WGSL shader: 2.5–3.5 weeks MVP, 5–7 weeks for Slug and
  effects parity, plus a v0.6.0 upgrade first. It does not remove the video
  copy.
- **ImGui + WebGPU is viable but not a free upgrade.** `imgui_impl_wgpu`
  targets wgpu-native 29 while Odin vendors 27; the pure-Odin binding with a
  wgpu backend has no Win32 platform backend. It costs 3–5 weeks for parity,
  has no multi-viewport/accessibility, and the project loses the CPU-raster
  golden harness and damage-driven idle. It is a fallback, not the default.
- **Custom WebGPU UI is 12–25 weeks.** Only justified if the UI becomes the
  differentiator or the product must be cross-platform.

Consequences:

1. **Done:** `patches/bui` adds `BUI_gpu_set_device` (draw on the host's D3D11
   device and immediate context) and `BUI_PIXMAP_TEXTURE` (sample a host
   `ID3D11Texture2D` in place). `build.ps1` applies the patch to a throwaway
   worktree of the pinned commit, so `vendor/bui` stays clean and the lib cache
   is keyed by commit plus patch hash.
2. **Done:** BUI is pinned at v0.6.0; the FFI layouts for `BKCustomEvent` and
   `BKWindowCallbacks` were re-verified against the MSVC build, and the render
   goldens were re-recorded for the version-label change.
3. **Next UI-stack decision:** revisit WebGPU only when a real requirement
   appears (cross-platform, a shared renderer with a Rust side, or GPU compute
   in export). The route is then BUI v0.6.0 + an in-tree WebGPU backend,
   upstreamed, with Dawn for decoder import; ImGui + wgpu is the alternative if
   the UI rewrite is acceptable.
4. **Licence:** BUI is GPL-3.0-or-later with GPL-2.0-or-later Blender-derived
   files, and static linking makes the app GPL. This repo is AGPL-3.0, so it is
   compatible today; a closed-source product would force ImGui (MIT) or a custom
   UI. Decide that before more BUI investment.

## Where we are

- Branch `explore/odin-bui` is pushed to `origin`
  (`DigitalSun-DS/Cap`); canonical `CapSoftware/Cap` is `upstream`.
- BUI is pinned at v0.6.0 (2026-11-26). The host-device/external-texture delta
  lives in `patches/bui`; `build.ps1` applies it to a throwaway worktree and
  keys the lib cache by commit plus patch hash, so the submodule stays clean.
- Scratch/benchmark fixtures and build output live under the ignored `.build/`
  directory.
- Feature status is in [`README.md`](README.md) (Status); this file does not
  repeat the inventory.
- The editor edits one active media track with a per-track clip list: trim,
  split, ripple delete, undo/redo (snapshotting every track), speed presets,
  scrub cache and audio-mastered playback. The timeline draws every media and
  audio lane with track headers; clips move between media lanes, track headers
  reorder by drag, and add/remove track buttons live in the project row.
  Projects store ordered media and audio tracks plus timeline zoom regions
  (schema v4; v1-v3 migrate on load); the track-aware clamps, load state and
  edit guards live in `src/editor_core`, and the `multi-track` tier-1 row loads,
  saves and round-trips a two-media/two-audio project. Preview composites the
  visible upper media tracks through the bounded `src/composite` decoder pool;
  `player-multi` is its windowed acceptance row.
- Cleanup pass: Cap project import/export is removed (an old recording opens
  as a media file); the right-hand attributes dock owns zoom and clip-effect
  parameters instead of the zoom toolbar buttons; a zoom glide releases inside
  its region and is identity at the endpoint.
- **Next: item 4.5 Slice F2 (F1 landed the effect library and one shader
  effect; transitions and camera remain).**
  Slices D1–D4 are done: the GPU export
  host (`src/export_gpu`) pins the discrete adapter, requires a hardware H.264
  encoder, steps frames deterministically, renders layers through the render
  core, converts to NV12, muxes the FFmpeg audio mix as AAC and encodes with the
  SinkWriter library
  (`src/mf/writer.odin`) into a staged MP4 with cancel and progress; the
  windowless `export-gpu` row gates frames, duration, content luma, rmse, audio
  level and
  cancel cleanup, and `export-parity` compares the encoded picture with the
  preview-path render at the same output time. Slice C is done: preview renders
  the composed picture through `render.build`/`render_gpu` and presents one
  BUI quad, the per-layer draw/zoom path and `composite.draw_plan` are gone,
  and the persisted Preview GPU setting resolves the adapter at startup. Slice
  B is done: the pure
  `render` plan and the `render_gpu` D3D11 executor render layers and a zoom
  crop offscreen, and `render-core` compares three 320×180 goldens with no
  window. Slice A is done: MF/DXVA decode →
  GPU BGRA → GPU NV12 → MF SinkWriter hardware H.264 + AAC measured 1800 frames
  of 1080p60 in 2.60 s (692 fps, 2.27 s CPU, 380 MB VRAM) and 4K60 in 0.61 s
  (490 fps, 862 MB VRAM), with a frame-count round trip. The NVIDIA H.264 MFT
  returns `E_UNEXPECTED` on this Optimus floor; the Microsoft AVC DX12 HMFT is
  the usable hardware encoder, and the floor registers no software H.264 MFT.
  Numbers and the direct-MFT note are in
  [`docs/performance.md`](docs/performance.md#gpu-encode-spike-2026-12-03).
  Item 4 zoom export is done; the FFmpeg
  video graph is now transitional and item 4.5 replaces it with one GPU renderer
  for preview and export. Item 1.6 is done: Slice C moved the document
  state and every document edit into `src/editor_document`, so the tier-0
  sequence and the BUI-linked rows share one orchestration. Slice B added the
  tick plan's resolved clip span and the pure area-selection geometry; Slice D
  added the whole-document snapshot, the embedded-audio tri-state and structural
  validation. Item
  3 is done: capture, auto regions, the
  anchor resolver, the zoom lane editor surface and the preview draw. Every
  recording saves timestamped cursor samples and clicks beside the video,
  projects carry them per source, `scene` can generate Cap's click regions and
  resolves the cursor cluster into `{scale, centre, viewport}`. The timeline
  draws a zoom lane with create/drag/amount/instant controls, and preview draws
  every layer through the resolved source crop. Export now renders the program
  media track through a pure render plan, overlays the visible upper media
  layers in track order, mixes every unmuted audio track and applies the
  cursor-follow zoom to the composed picture; the padded base, the covered
  middle layer and the zoom now have real-media rows. Item 1.75 is done too: the pool has
  per-slot generations, UI-thread texture retirement, one program selector,
  idle release and a bounded retry; `composite-pool` gates real decoders, the
  opaque draw plan and the fixture's zoom anchor, `lifecycle-multi` gates
  reader release, and `player-multi` gates `composite_reads_per_frame`.
  `player-zoom` is the windowed draw-path gate; run it on an active desktop.
  The UI polish pass landed on 2026-12-02: the timeline has a ruler band with
  alignment guides and a playhead handle, one lane model (the zoom lane is the
  same height as a track row), track headers with type/visibility/lock/volume
  icons, one grouped icon toolbar and file actions in the app bar, a full-height
  capture sidebar, and a Lucide icon set (`assets/icons`, embedded and
  theme-tinted through `src/ui_icons.odin`). A second visual pass on 2026-12-04
  darkened the timeline canvas, gave clips and zoom regions opaque dark fills
  with 1px borders, a brighter (not thicker) focus border, moved the playhead to
  the warm accent with a round handle, and clamped clips to the lane viewport so
  a scrolled view cannot draw over the track headers. Clip and zoom-region
  selection is exclusive through `editor_document.select_clip`/`select_zoom`, so
  only one timeline item carries the focus border. Starting a scrub keeps the
  player drawing until the exact overlay frame is ready, so clicking the ruler
  no longer flashes the gray preview background or a coarse filmstrip frame,
  and a scrub release re-resolves the zoom region under the playhead.

### Performance

Frozen scrub, player and export measurements live in
[`docs/performance.md`](docs/performance.md). The MF path is the only preview and
scrub path; FFmpeg is used for export, thumbnails and diagnostics, never as a
preview fallback. `scripts/bench.ps1` is the regression loop.
The 60 s preview run measures decode p50/p95/p99 1.0/1.9/2.8 ms at 1280×720
with 59.97 fps and zero drops; the old 6.9 ms p95 staging readback is gone.
The GPU copy (`VideoProcessorBlt` X8→BGRA8) measures 0.29/0.69 ms p50/p95 at
720p and 0.43/1.01 ms at 1080p on the Intel UHD 630. The scrub bench measures
5.00/6.68 ms p50/p95 with a 36.7 ms first seek. The Slice A GPU encode path
measured 692 fps at 1080p60 and 490 fps at 4K60 with zero video readback; the
path and caveats are in
[`docs/performance.md`](docs/performance.md#gpu-encode-spike-2026-12-03).

### Verified

`--smoke`, `--decode-test`, `--decode-compare`, `--scrub-benchmark`,
`--project-test`, `--thumbs-test`,
`--audio-test`, `--av-sync-test`, `--player-test`, `--player-seek-test`,
`--rate-test`, `--record-test`, `--ui-test`, `--lifecycle-test`, the tier-1
rows, `render`, the `player-multi` two-media-track composite, `shot-zoom` (the
scrub overlay zoom crop) and `--export-gpu-test` pass as recorded in
[`README.md`](README.md) and [`docs/performance.md`](docs/performance.md).

### Known limits

- One active media track: the project stores ordered media and audio tracks,
  the timeline draws every lane, clips move between media tracks, and preview
  composites the visible upper media tracks with a bounded two-reader pool;
  preview, trim/split/delete and playback still edit the active media track
  only. Export renders the first visible media track as the program, overlays
  the visible upper media layers in track order and mixes every unmuted audio
  track at its gain; a layer fully covered by a higher opaque layer is dropped,
  and the export runs to the longest visible media track with black/silence
  underneath an upper layer that outlasts the program.
- No transition or camera rendering in export. Cursor samples and clicks are
  recorded beside a recording and stored per project source. Zoom regions
  persist in the project, `scene` resolves the cursor-followed
  `{scale, centre, viewport}`, the zoom lane creates and edits regions, and
  preview draws the resolved crop as one GPU source-rect blit. Export applies
  the same crop to the composed picture as one constant-viewport chunk per
  frame (padded for concat, widening past 1024 chunks); transitions have no
  model at all.
- Preview and scrub no longer read frames back: MF's RGB32 sample is a
  single-slice BGRA8 texture with `SHADER_RESOURCE`; the player samples slot
  textures and the scrub overlay samples the pinned cached texture through
  `BUI_PIXMAP_TEXTURE`. The one remaining preview readback is the single staged
  handoff frame at a source-changing cut (item 0 follow-up);
  `--decode-test`/`--decode-compare` also read back as diagnostics.
- Export quality presets are our own; they are not matched to any reference
  encoder.
- High-profile H.264 with B-frames fails the MF read at frame 0 on the Intel UHD
  630 and is reported as an unsupported source. Repro: encode with
  `-profile:v high -bf 2` and run `--decode-test`.
- HEVC without the Windows HEVC extension, and RDP/VM DXVA, are unsupported or
  environment errors; there is no software preview fallback.
- The Odin `os2` process API leaks one `CreateProcessW` thread handle per child;
  the `lifecycle` row gates application-owned resources, not total handles.
- Preview quality is a persisted setting (Quarter/Half/Full of the source,
  capped to the drawn pane): playback and composite readers size to the quality
  scale, never upscale a smaller source, and re-target when the drawn pane
  resizes (the composite pool uses a coarser step than the program layer). A
  zoom multiplies the decode width by its magnification (half-step quantized,
  capped by the source), so the zoomed preview keeps pane-level detail, and a
  re-target keeps the presented frame so the pane never goes black while the
  decoder reopens. The aspect-fit preview rect snaps to whole pixels, and the
  window is sized in logical units so BUI applies the display scale once. The
  decode row sweeps a test pattern at four pane widths, writes the frames as
  PNGs and gates MF's gradient energy against the FFmpeg resample; render-core
  requires a same-size draw to be a bit-exact copy of a checkerboard. Arrow
  keys step exactly one frame at the preview rate; Shift keeps the one-second
  step.
- Scrubbing still holds one active media session and the preview pools two
  follower readers. That per-reader model is a stepping stone, not the target:
  the streaming media graph above moves it to one budgeted, prioritized frame
  cache.

## Roadmap

### 0. Decoder texture import (done)

Goal: remove the preview readback without changing the UI stack.

- Done: `patches/bui` gives BUI the host's D3D11 device (`BUI_gpu_set_device`)
  and a host texture pixmap (`BUI_PIXMAP_TEXTURE`). The player samples the
  slot texture in place, so the UI and decoder share one device and one
  immediate context.
- Done: `src/mf` exposes `create_output_texture`, `read_next_into` and
  `read_frame_into`. MF's RGB32 sample is already a single-slice BGRA8 texture
  with `SHADER_RESOURCE`; `VideoProcessorBlt` converts X8→BGRA8 into the slot
  texture (Blt p95 0.69 ms at 720p, 1.01 ms at 1080p). An `open_nv12` reader
  was also probed: its NV12 texture has no `SHADER_RESOURCE`, so a copy is the
  floor either way.
- Done: `src/playback_engine` owns one texture per slot and marks a slot as
  GPU-presentable only after a successful `read_texture`. The player requires
  that port: a slot texture or read failure is a source error, not an ARGB
  fallback. The FFmpeg preview source is no longer used by the player.
- Done: `src/scrub` caches per-frame BGRA8 textures (same 64 MB budget) and
  `decode.odin`/`editor_media.odin` draw the pinned texture through
  `BUI_PIXMAP_TEXTURE`. `scrub_source` has no CPU read/write ports; the overlay
  never converts to ARGB. The FFmpeg scrub path is diagnostic-only.
- Measured: player 60 s single clip, 1764 frames, 59.97 fps, 0 drops, decode
  p50/p95/p99 1.0/1.9/2.8 ms at 1280×720, interval p99 25.5 ms, lag p95
  -4.6 ms. Scrub bench (BUI-free, 156 requests): p50/p95/p99 5.00/6.68/7.86 ms,
  first seek 36.7 ms; the app row (306 requests) measured 5.17/7.86/10.59 ms.
  Both beat or match the old readback path; the bench p95 improved from 7.51 to
  6.68 ms.
- Remaining: the staged source-changing cut still predecodes its one handoff
  frame as ARGB; it should stage a texture too. RGB32 stays: the
  NV12 Blt measured slower than the X8 Blt on the Intel iGPU (p95 1.41 vs 0.69 ms
  at 720p, 1.79 vs 1.01 ms at 1080p), so MF's internal conversion is not a loss.
  The only copy left is the decoder-texture→slot Blt; removing it means holding
  an `IMFSample` per slot and sampling the decoder texture directly, which is
  <1 ms today and not the bottleneck. The scrub path allocates one texture and
  recreates the video-processor output view per delivered frame; a small texture
  pool with stable views is the next polish (the bench is already ahead of the
  old path).

Done when the player draws a decoded frame with no CPU readback and the
benchmark shows the improvement on both adapters. The V1 measurement is the
Intel UHD 630; the RTX 2060 was verified for the copy probe, not yet for the
full player row.

### 1. Multi-track timeline model (done)

- Done: `model.Timeline` is an ordered `tracks` list of media (video) or audio
  tracks, each with its own gapless clip list, name, mute/hidden/lock state and
  gain. Per-track math is `track_at`, `track_clip_start`/`end` and
  `track_duration`; `timeline_duration` is the longest media track, and a track
  that ends early contributes no layer or audio after its end.
- Done: `scene.frame_at` returns visible media layers bottom-to-top with their
  track index (`top_layer`, `layer_for_track`), `track_segments`/`segments`
  project a track for export, and `audio_at` mixes the primary media track's
  embedded audio plus one entry per unmuted audio track with its gain. The
  preview-audio FFmpeg adapter no longer caps the mix at three inputs.
- Done: project schema v2 (`tracks` with kind/name/mute/hidden/lock/gain and
  clips) with a deterministic v1 migration into one media track; loading a v1
  file never rewrites it. Schema v3 adds timeline zoom regions; v1 and v2 files
  load unchanged. Undo/redo snapshots every track and its zoom regions.
- Done: the editor edits and previews one active track (the first media track on
  open); `editor_state` is track-scoped and `scene` resolves the preview layer
  for that track. Export renders the primary media track.
- Done: the bounded multi-decoder compositor. `src/composite` owns a pool of two
  extra MF readers over the same `media.Source` port and the pure plan for the
  layers above the program layer (`scene` order, opacity, source time); a layer
  under an opaque one is never decoded and a taller stack keeps its top layers.
  Each slot double-buffers two BGRA8 textures on the shared device, with BUI keys
  above the player's range, and decodes the frame at the output time the program
  player presents (`scene.layer_output_time`). `player.odin` draws the program
  slot and the pooled layers bottom-to-top with their opacity; the tier-2
  `player-multi` row plays the two-media-track project and gates on `layers`,
  `layer_draws` and `layer_draws_max`. Measured: 29.5/30 fps, 0 drops, one
  composite draw per presented frame (320x180 fixture). The multi-track export
  render plan is item 4; a 1080p two-layer benchmark fixture is still open.

Done when a project with two media tracks and two audio tracks loads, saves,
round-trips and resolves the same output time in preview and export.

### 1.75 Compositor audit follow-up (done)

The item-1 compositor landed (`961be45af`) and the reviewer audit then found
defects the windowed row cannot see: `player-multi` measures cadence, not
decoding, so it can pass with a frozen layer. Slice B is the end-to-end gate;
do not roll straight into item 3 before it lands.

#### Slice A — done (tier 0)

- Done: **per-slot generation.** `Slot.gen` is bumped only when that slot's
  track/source/path/frame changes, and `update` broadcasts only when a request,
  retry or release changed. An untouched layer keeps the read that is in flight.
- Done: **retire frames to the UI thread.** The worker never destroys a
  texture. `open_slot`/release move the pair to a bounded retire queue and
  `composite.collect_retired` destroys them on the UI thread at the start of
  `player_publish_composite`; `shutdown` drains the queue after the worker is
  joined. `Hooks` carries a `user` pointer so the damage/raster hooks and their
  tests do not need a package global.
- Done: **one program selector.** `editor_player_layer` no longer requires the
  transport to be playing; the player feed and `player_publish_composite` both
  label the active lane's layer, and `program_valid` clears when there is none.
  No program layer means the plan covers from the top, so the engine's stale
  texture is never drawn as another track.
- Done: **idle release.** A slot whose cover is gone for `IDLE_TICKS` publishes
  releases its reader and pair; `player_clear` calls `composite.release_all`.
- Done: **bounded retry.** A failed read is retried on the next publishes with a
  growing delay and latches only the frame that keeps failing; a new target
  clears the latch and an uncovered track clears `has_error`. The last good
  texture stays drawable through a transient failure.
- Done: **tests.** `src/composite` covers per-slot keys and textures, a
  blocked-worker read that survives another slot's retarget (`stats.reads ==
  2`), idle release, `release_all`, the retry budget/backoff/latch, the
  uncovered error clear, and distinct texture ids with a double-destroy check.
  `pump` is the testable worker pass, so the tests need no sleep.
- Done: `Stats.reads` is exposed as `player_composite_reads` and recorded by
  `player-test` as the `composite_reads` metric for Slice B.
- Validation: `odin test src/composite` 16/16; `odin test tools/test-all
  -all-packages` 676/676; `scripts/check.ps1 -Tier 0` PASS (both vet lanes);
  `check.ps1 -Only "player-multi,player-seek,shot,lifecycle"` PASS
  (`player-multi` 29.5 fps, 0 drops, `composite_reads=29`, 27 draws);
  `-Only "player,player-cut,av-sync,av-sync-cut,rate"` PASS; the
  `player,player-cut,shot,player-seek` default bench compares green.

#### Slice B — done (end-to-end gate)

- Done: **windowless `composite-pool` row.** `.Hardware`, `.App`, no window
  (like `decode`); the pure `composite` suite already owns the plain name. It
  loads the two-media-track project, drives two real MF readers through one
  output time and one frame later on the main thread, and gates
  `layers>=2;valid>=2;reads_after>=4;key_swaps>=2;distinct>=2;readers=0`. It
  runs on the main thread so the read/key/release sequence is deterministic;
  the concurrent mid-read discard has its own worker unit test, which is the
  one that catches the global-generation defect.
- Done: **`player-multi` gates on decoding, not redraws.** `composite_reads` is
  reset with the other player stats and reported as
  `composite_reads_per_frame` (reads ÷ presented frames); the row gates
  `composite_reads_per_frame>=0.5` beside `layers`, so one frozen decode cannot
  pass on redraws alone.
- Done: **`lifecycle-multi`.** The windowless `lifecycle` never plays, so it
  cannot open a pooled reader. `lifecycle-multi` is a windowed `.Hardware` row
  on the multi-track project: two open/play/unload cycles, gated on
  `cycles>=2;peak_composite_readers>=1;composite_readers=0;live_leaks=0`.
- Validation: `composite-pool` PASS (`layers=2`, `valid=2`, `reads_before=2`,
  `reads_after=4`, `key_swaps=2`, `distinct=2`, `readers=0`);
  `lifecycle-multi` PASS (`cycles=2`, `peak_composite_readers=1`,
  `composite_readers=0`, `live_leaks=0`); `commands`, `lifecycle`, `ui` and
  `player-seek` PASS. `player`, `player-cut` and `player-multi` skipped as
  "window not drawing": the desktop was locked for that run. The same rows
  passed earlier on an unlocked desktop (Slice A), and `lifecycle-multi` passed
  at 15:20. Re-run `-Only "player,player-cut,player-multi"` on an active
  desktop to record the new gate.

#### Slice C — done (polish)

- Done: **opaque-layer skip.** `composite.draw_plan` (then
  `player_draw_plan`) resolves the draw list bottom
  to top and starts at the topmost fully opaque drawable layer, so a stack of
  opacity-1 layers is one full-frame blit; `layer_draws` counts the composed
  draws, not the plan. A translucent top layer still draws the pair.
- Done: **one probe per layer.** The old draw pass probed `composite.layer`
  twice (once to decide a picture exists, once to draw). `composite.draw_plan`
  probes each non-program layer once and returns the resolved list.
- Done: **tested without a window.** `composite-pool` runs the same plan over
  its two real layer frames: `opaque_draws=1` and `translucent_draws=2`.
- Done: `scripts/affected.ps1` maps `scene` to `player-multi` too, because
  `scene.layer_output_time` is preview-critical.
- Done: dead state removed: `Service.readers` after `init`, the unused
  `requests`/`opens`/`errors` stats and counters, and the duplicated
  `Slot.cover_frame` computation in `due_locked`/`step`.
- Done in Slice A: `docs/performance.md` records the fixed run (29.5/30 fps, 29
  composite reads, 27 draws); the old 29.6/30 entry was measured with the
  global-generation defect.
- Validation: `composite-pool` PASS with `opaque_draws=1`,
  `translucent_draws=2`, `readers=0`; `check.ps1 -Tier 0` PASS; `quick.ps1`
  PASS (tier 0-1 and every windowless app row); `shot`, `render`, `commands`
  PASS. The final windowed run reported the desktop locked, so
  `lifecycle-multi`, `player-seek`, `player`, `player-cut` and `player-multi`
  need one unlocked-desktop pass; `lifecycle-multi` and the player rows passed
  earlier in Slice A/B. The single-track draw path is unchanged (the program is
  still the one opaque draw), so the player bench is not expected to move; it
  was not re-run under the lock.

#### Validation

```powershell
odin test src/composite
odin check src -vet
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/affected.ps1
# then exactly what it prints; after Slice B expect:
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/check.ps1 -Only "composite-pool,player-multi,lifecycle-multi"
# when the decoder or draw path changes, one benchmark at a time:
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/bench.ps1 -Case "player,player-cut" -Repeat 3 -Scale default
```

Process note: apply the audit in the same change set as the feature. This one
was committed before the reviewer reported, which let three high findings in.

### 1.5 Iteration foundations (done)

The item-1 change set was correct but wide: 41 files, and package main needed a
BUI/MSVC compile before any of its track logic could be checked. Clear this
before adding the multi-lane editing surface so item 2 is not another
package-main-wide edit.

- **Done: pure `editor_core` package.** The track-aware decisions moved out of
  `editor*.odin` into `src/editor_core`: the commit/history clamp, selection
  clamping, the load-path track and `active_source` choice, the waiting-duration
  rule and the split/delete/speed/history guards with their fixed messages.
  `package main` keeps the BUI, FFmpeg, player and status wiring. `odin test
  src/editor_core` covers every branch at tier 0 and `commands`/`lifecycle`
  drive the adapters.
- **Done: one track mutation API.** `src/model/timeline.odin` exposes only the
  track-scoped `track_add_clip`/`track_split`/`track_delete`/`track_trim_*`
  mutations plus `track_split_point`; the timeline wrappers are gone and every
  call site resolves `^Timeline_Track` once.
- **Done: explicit program track for audio.** `scene.audio_at(timeline,
  program_track, output, run_end)` takes the active/program track explicitly;
  preview audio passes `editor.track`, and a scene test pins two media tracks
  with different embedded audio plus an off-media program track.
- **Done: benchmark hygiene.** `play/pause/cut_*_ms`, `cut_gap_ms` and
  `max_clock_error_ms` have absolute floors so audio callback jitter cannot
  report a regression. `scrub-ffmpeg/bench` is retired and the `export`,
  `export-cut`, `player-cut`, `av-sync-cut`, `player-engine` and `scrub-engine`
  identities were re-saved from one measured run of the current fixtures; the
  affected bench set is green with comparison on.
- **Done: one multi-track end-to-end row.** `scripts/fixtures.ps1` generates
  `multi-track-project.capodin.json` (two media, two audio), the `multi-track`
  tier-1 row loads, saves, reloads and checks per-track `scene` layer/segment
  parity, and it is registered with a new `multi_track_project` source kind.
- **Done: agent iteration.** The API change was inventoried with an explore
  agent before the brief, and `docs/architecture.md` is the checked-in
  routing/interface note. Concurrent agents used `CAP_TEST_DIR`/`CAP_BUILD_DIR`
  and builds were serialized.

Done: the foundations above are checked in and the first item-2 slice can be
written, tested and checked without a package-main-wide edit.

### 1.6 Testability boundary (in progress, before item 4)

Goal: every decision that is not an adapter runs in a package with `@(test)`,
and the document plus its edit composition can be driven end to end without
BUI. The 2026-12-01 review found the document is pure metadata (verified by the
aggregate purity scan) but `package main` is ~8,100 lines with zero `@(test)`
procs: the *order* of edit/transport/draw operations is covered only by the
BUI-linked `.App` rows. That is the slow loop, and the compositor audit already
showed a windowed row passing over a frozen layer.

#### Slice A — pure policy out of `package main` (done)

- Done: `composite.draw_plan` owns the opaque-layer draw list (it was
  `player.odin:player_draw_plan`, already called from `composite_check`).
  `composite_check` now calls the pure proc instead of a proc that lived in
  `player.odin`, and `composite` is tier-0 tested for the opaque start, the
  translucent pair, the no-program top, the undecoded layer and the empty frame.
- Done: `render_check.evaluate` owns the golden tolerance and pass rule
  (`TOLERANCE=8`, `PCT_LIMIT=0.35`, `DELTA_LIMIT=128`); `render.odin` keeps the
  raster, PNG I/O and report text, and the diff image uses the same tolerance.
  The `render` row carries no gate numbers, so the rule has one owner. Tests pin
  the pixel-fraction limit, the delta limit and the reject path.

#### Slice B — done (tick application and area geometry)

- Done: `editor_state.Tick_Plan` carries `clip_start` and `clip_end`;
  `tick_plan` resolves them once and the app's audio-start clamp uses them
  instead of re-deriving `track_clip_start`/`clip_duration` in
  `editor_transport.odin`.
- Done: `editor_state.duration_decision` owns the adopt/error/wait rule for a
  source duration; `timeline_frame` keeps the BUI query,
  `project_io.adopt_source_duration`, commit/fit/thumbs and status wiring.
- Done: the area-selection overlay rect policy (corner-handle hit, label
  placement/clamp, drag normalize/clip, 8x8 cancel, screen translation, dirty
  union) lives in `src/capture_geometry`; `area_select.odin` keeps the window,
  DIB paint, GDI label and message loop. Tier-0 tests cover each branch.
- Validation: `odin test src/editor_state` 108/108, `odin test
  src/capture_geometry` 34/34, `odin test tools/test-all -all-packages` 768/768,
  `check.ps1 -Tier 0` PASS (both vet lanes), `check.ps1 -Only "commands,render"`
  PASS (metrics unchanged). The windowed `player*` and `shot` rows were not run
  because the desktop was locked.
- Process: `affected.ps1` ran before the first edit; orientation and the two
  Slice B halves ran in parallel subagents in throwaway worktrees, and the
  export follow-up plus the review fixes were integrated and verified in the
  root (`quick.ps1` PASS, export bench PASS).

#### Slice C — done (the editor composition)

- Done: **`src/editor_document`.** `Document` owns the timeline, track/selection/
  active-clip/active-source/playhead/zoom selection, dirty and both history
  stacks. One `Ports` table carries `pause` and `invalidate`; a `Result` carries
  `changed`, `empty` and a borrowed message, so status text does not need a live
  UI. Guards, snapshot at edit start, drop on reject, redo clear only on commit,
  timeline/zoom clamping and the empty-timeline verdict all run in the package
  for split/delete/speed/undo/redo, the four zoom edits, track add/remove/move,
  mute/hidden/lock/gain and clip move. Every commit clears redo, so the
  duration-adoption commit cannot leave a stale redo entry. `adopt_timeline`
  takes a `^model.Timeline`, moves it in, zeroes the caller's value (safe to
  `defer clear`), clears history and returns the `project_load` result.
- Done: **`Editor` embeds it.** `using document: editor_document.Document` keeps
  the existing field references, and `editor.odin` supplies the pause/invalidate
  adapters. `editor_init`/`editor_reset` delegate to `init`/`clear`; the edit
  files (`editor_timeline`, `editor_tracks`, `editor_zoom`) are now adapters that
  apply `Result.message` and the time/label-formatted success text. The app
  keeps nodes, media, textures, sessions, project paths and autosave timing;
  `editor_record_edit` stamps `last_edit` on a changed edit so autosave does not
  depend on the removed `editor_commit_edit` side effect.
- Done: **tier-0 sequence.** `src/editor_document/editor_document_test.odin` runs
  build -> add zoom -> split -> undo (zoom survives) -> redo -> seek clamp ->
  `editor_state.tick_plan` -> `export.plan_build` with fake ports, plus rejected
  split/redo preservation, a committing edit clearing redo, locked tracks,
  delete/undo, clip move, `adopt_timeline` ownership and double `clear`.
- Done: **headless `edit` row** builds the document and drives split/delete/
  undo/redo through the package instead of hand-wiring `history.Stack`
  (`clips=2`, `duration_s=2.4`, `undo_depth=2`, `redo_depth=1`). The
  `commands` row still drives the same production adapters, including zoom and
  multi-track edits.
- Deliberate scope: the status/thumbs/autosave/probe ports from the original
  sketch are not needed by document edits. Status is a borrowed result string;
  thumbs and probing belong to the media/load adapters; autosave timing stays in
  `src/job` with `last_edit` stamped by the app.
- Validation: `odin test src/editor_document` 9/9; `odin test src/history` 12/12;
  `odin test tools/test-all -all-packages` 805/805; `check.ps1 -Tier 0` PASS
  (both vet lanes); `odin check src -vet` and `-define:SUITE=true` PASS;
  `check.ps1 -Only "render,commands,ui,export-ui,lifecycle,shot,player-zoom"`
  PASS (`render` deltas all 0, so the layout goldens are unchanged; `player-zoom`
  skipped because the desktop was occluded, and the draw path is unchanged);
  `check.ps1 -Tier 1 -Headless` PASS (15 rows). `commands` metrics are unchanged:
  `clips=1, split_clips=2, delete_clips=1, undo_clips=2, undo_depth=1,
  zoom_regions=1, zoom_amount=3, zoom_instant=1, track_count=3, clip_move=1,
  save_direct=1`; `edit` reports `clips=2, undo_depth=2, redo_depth=1`. The `shot`
  default bench compares green (`cpu_s=3.406`, drag median 47.4 ms, p95 78.7 ms,
  60/60 accepted); two earlier runs hit machine-load flutter on
  `drag_latency_median_ms` only, and the scrub path is untouched.

#### Slice D — document safety

- Done: `history` snapshots the whole document. `Snapshot` owns one
  `model.Timeline` copied by `timeline_copy` and applied by move, so sources,
  cursor samples/clicks, mic/system metadata, track flags and zoom regions all
  survive undo/redo; the per-field `Snapshot_Track` list is gone, so a new
  document field can no longer escape a snapshot. `timeline_copy` is alias-safe
  (copying a timeline into itself keeps it). History is cleared on open through
  `editor_unload`/`editor_reset`, so an undo never crosses documents.
- Done: **embedded-audio state.** `Timeline_Source.has_audio: bool` is now
  `model.Audio_State { Unknown, Present, Absent }`: `.Unknown` is unprobed and
  `.Absent` is a successful probe that found no audio, so export re-probes only
  `.Unknown` instead of every `hasAudio:false` source. Probe adapters convert the
  FFmpeg bool through `audio_state_from_probe`;
  `project_io.fill_source_info` upgrades only `.Unknown`, and
  `fill_missing_source_info` now probes a complete source whose audio state is
  unknown. Project JSON stays v3 and additive: `hasAudio` is still written for
  old readers plus `audioState` (`present`/`absent`, omitted when unknown); a file
  without `audioState` reads `hasAudio:true` as present and `false` as unprobed.
  `timeline_copy` carries the state, so undo/redo keeps it. The dead
  `scene.Segment.has_audio` is gone. `export.source_needs_probe` owns the
  re-probe gate and is tier-0 tested. Tests: `model` 52/52, `project_io` 19/19,
  `export` 30/30, `scene` 39/39, aggregate 778/778;
  `check.ps1 -Tier 0` and `-Tier 1 -Headless` PASS (15 rows); windowless
  `commands,render,ui,export-ui,lifecycle,shot` PASS; the `export,export-cut`
  bench is unchanged (`rmse_src=0.006`, `audio_db=-24.10`, wall −6.6%/−16.9%).
- Done: **structural validation.** `model.timeline_validate` returns
  `[dynamic]Timeline_Error{code, track, item}` for source path/metadata,
  duplicate paths, track limits, a media track, total clips, clip source/raw
  range/speed (`timescale >= 0.01`), gain on every track, and zoom
  count/span/amount. `project_validate_file` runs on the parsed JSON before the
  builders normalize it, `project_save` validates before writing, and
  `project_load` validates both the raw file and the built document, so a corrupt
  file or document is rejected instead of clamped. `editor_autosave_tick`
  surfaces a still-failing retry once, and a successful save clears the latch.
  Tests: `model` 71/71, `project_io` 19/19, aggregate 797/797; `check.ps1 -Tier 0`
  PASS; the 15 tier-1 rows PASS; `commands,edit,multi-track` PASS.

Then: `scene.draw_spec` consumed by preview and export, so an effect is a pure
function of metadata and time and parity is a tier-0 boundary test.

Validation (Slice A): `odin test src/composite` 19/19, `odin test
src/render_check` 10/10; `check.ps1 -Tier 0` PASS (747 tests, 3.8 s, both vet
lanes); `check.ps1 -Only "composite-pool,render,shot"` PASS (`render` deltas all
0, so the move is behaviour-identical, and the row now reports its metrics with
no gate numbers; `composite-pool` `opaque_draws=1`, `translucent_draws=2`,
`layers=2`, `readers=0`). The change-set review found the golden limits
duplicated in the `render` row gates and a pixel test that only exercised the
delta rule; both are fixed here, so the limits have one owner. The windowed rows
(`player`, `player-cut`, `player-multi`, `player-zoom`, `player-seek`,
`lifecycle-multi`) reported the desktop locked, so the player bench was not run;
rerun both on an active desktop.

### 2. Video-track editing (done)

- Done: `src/model` owns the track and clip mutations: remove a track (keeping
  one media track), reorder tracks, take/insert a clip, reorder within a track
  and move a clip between tracks, all with name ownership preserved and covered
  by model tests.
- Done: `src/editor_core` owns the add/remove/reorder and clip-move guards with
  fixed messages, the active-track clamp (undo/redo cannot leave a stale or
  audio-only edit track), the locked-track edit rule and the audio gain preset
  cycle; load chooses the first media track that has clips and the project
  loader rejects a project with no media track.
- Done: `src/editor_state` owns the multi-lane layout (`Layout`, row hit test),
  the header-part hit test and drawn zones, the ruler/header/track surface hit
  test, snapping to zero/clip edges/playhead at drop time, the clip drag session
  with slot/destination math and the header track-reorder session. The input
  policy maps press/motion/release to begin/move/end for clips and headers.
- Done: the app draws every media and audio lane with a header (name,
  hide/mute, lock, audio gain), highlights the active media lane and the
  selected header, shows a drop
  indicator, and edits the active media lane (pressing a clip activates its
  lane). Add video/audio and remove
  track buttons live in the project row; remove acts on the selected header, so
  audio lanes can be removed too. The header lock blocks trim, split,
  delete, speed, clip moves, lane removal and lane reordering; mute, hide and
  gain stay available. Hiding the active lane selects the next visible
  media lane. The playhead and scrub span the program duration; preview falls
  back to the top visible lane when the active lane has no clip at that time.
- Done: `src/editor_state` unit tests cover layout/hit/snap/drop/move/track
  drag, `src/editor_core` covers the guards and clamps, and the `commands` row
  drives split/delete on a new lane, a real press/motion/release clip drag
  between lanes, a header mute click and a header reorder drag, plus the locked,
  selected-audio-removal and track-removal paths. The `tracks` render scene and
  golden cover three lanes.
- Remaining polish: gain is a preset cycle instead of a slider; the preview
  program layer is the active media lane and the composite pool draws the layers
  above it (item 1), so a lane below a covering one needs hiding or reordering to
  be seen.
- Done when the edits are covered by `src/editor_state` unit tests and the
  `commands` row, with no regression in scrub latency. Measured: the
  `shot`/`player` default bench passed with comparison on after the layout
  change (shot drag accepted 59–60 of 60, median 47.6 ms, p95 93.9 ms; player
  59.2 fps, 0 drops).

### 3. Cursor-follow zoom

#### Capture cursor samples — done

- Done: `src/cursor` owns the track (`Sample{time,x,y}` with normalized 0..1
  frame coordinates and `Click{time,button}` with left/right/middle), the
  capture sampler policy, the enum/JSON conversion and the sidecar path. A
  stationary cursor keeps one sample per 0.1 s, a move keeps a sample once it is
  0.0005 of the frame, and presses inside one 10 ms window collapse. The first
  sample never reports a click, so a button already held at start is not a
  phantom. The track is capped at 200,000 samples and drops its oldest quarter
  when full, so a very long recording degrades to a shorter history rather than
  growing without bound.
- Done: `src/recorder/cursor_track.odin` samples once per delivered capture
  frame from `GetCursorInfo` and maps the screen point through the frame's real
  rectangle (DXGI crop plus output origin, or the WGC window bounds). A cursor
  outside the captured rectangle by more than 2% is skipped, so an area or
  window recording does not collect off-screen movement. Button presses come
  from `GetAsyncKeyState`'s press-since-last-call bit.
- Done: `session_engine` gained a `write_cursor` port; the stop sequence writes
  `<stem>.cursor.json` beside the final MP4 after the mux/rename succeeds. A
  failed sidecar write sets the recording note and keeps the recording.
- Done: `model.Timeline_Source` owns the track; `timeline_clear`/
  `timeline_copy` free and deep-copy it, `project_save`/`project_load` carry
  optional `cursorSamples`/`cursorClicks` arrays, and opening a recording or a
  project attaches a missing track from its sidecar through
  `project_io.attach_recording_cursor`/`attach_missing_cursors`. Times are
  source seconds, so trim, split and retime need no rewrite: a clip's source
  window selects the samples that belong to it.
- Validation: `odin test src/cursor` 14/14, `src/model` 39/39, `src/project_io`
  17/17 and `src/recorder/session_engine` 19/19; `odin test tools/test-all
  -all-packages` 695/695; `check.ps1 -Tier 0` PASS (both vet lanes);
  `check.ps1 -Tier 1 -Headless` PASS (12 rows, including `multi-track`,
  `project` and `record-engine`); `commands`, `lifecycle`,
  `export-ui`, `edit` and `mux` PASS; the `shot,record-engine` default bench
  compares green (shot drag median 47.0 ms, p95 86.5 ms, 59–60 of 60 accepted;
  record-engine unchanged). `record` was not run because the desktop was
  locked; it now reports `cursor_samples`, `cursor_clicks` and `cursor_sidecar`,
  so the next hardware run validates the sampling path.

#### Auto regions and anchor resolver — done

- Done: **Cap's auto-region rules.** `src/scene/zoom.odin` opens a click range
  from 300 ms before to 2.5 s after, ignores clicks in the final second, stops
  800 ms before the end, merges ranges whose gap is ≤2.5 s (the later end wins),
  grows each merged range to at least 100 ms, places it only in free space and
  floors times to whole milliseconds. `auto_zoom_regions` works in one time
  base; `auto_zoom_regions_for_track` maps each source-time click through a
  media track's clip speed into output time and applies the final-second and
  end-clamp rules to that track's duration.
- Done: **Timeline region storage.** `model.Zoom_Region` is an output-time
  `{start, end, amount, instant}`; schema v3 writes optional `zoomRegions`, v1
  and v2 load unchanged, and `timeline_clear`/`timeline_copy`/`timeline_clamp`
  own the region list; `history` snapshots carry it too. Load clamps amounts to
  1–5 and spans to at least 100 ms and the timeline duration, sorts by start and
  caps the list at 256 regions; clamp and auto generation enforce the same cap,
  and save/load reject a project above it instead of truncating.
- Done: **The anchor follows the cursor.** `zoom_timeline_build` maps recorded
  samples through the program layer into output time, greedily clusters them in
  boxes sized to 50% × 70% of the zoomed viewport, and `zoom_at` returns
  `{scale, centre, viewport}`. Cluster re-aims and the region entry/exit use a
  deterministic critically damped step response (2 Hz); `instant` snaps instead.
  The viewport derives from the travel-space centre and is always clamped inside
  the frame; a region without usable samples centres on the frame.
- Remaining: **No manual anchor picking.** The anchor is derived from recorded
  samples. Create a region with **+ Zoom**, drag either edge or the body, cycle
  the amount (1.5–5×) and toggle glide/instant. The Cap-style click rule and
  `auto_zoom_regions_for_track` remain a library capability; auto-generation is
  not wired to a button yet. Preview consumes the same `scene` result; export
  does not yet.
- Done: **Export zoom** in item 4 Slice C. The render plan builds the graph
  from `scene`; the straight-cut FFmpeg fast path stays when there is no
  effect.

#### Editor surface and preview draw — done

- Done: **Zoom lane.** `editor_state` owns the lane geometry, region hit test
  and the edge/body drag session; `editor_core` owns the add span around the
  playhead and the amount cycle; `model` owns the region mutations (sorted add,
  remove, span, amount, instant). The lane draws at the top of the timeline with
  a `Zoom` label, each region's amount and an `instant` marker, and the selected
  region's handles. **+ Zoom** adds a 2 s region around the playhead, **Zoom
  amount** cycles, **Glide/Instant** toggles and **Remove zoom** deletes.
- Done: **Preview consumes the resolver.** `player.odin` caches one
  `scene.Zoom_Timeline` per program layer and region, resolves `zoom_at` at the
  published output time and passes `scene.zoom_source_rect` to the same
  `BUI_raster_image` call as before. Zoom is one filtered source-rect blit per
  layer, no CPU resample and no new BUI patch; the program and composite layers
  share the crop so the composed picture zooms as one. The cache key includes
  the clip's output start, source range and speed, and a document reset/clear
  drops it, so an edit to an earlier clip or a new project cannot reuse stale
  clusters.
- Done: **Region selection survives the document.** Undo/redo clamps the
  selected region, `editor_reset` clears the lane state, and a cancelled drag
  restores the original span and drops its undo snapshot.
- Done: **Gates.** The multi-track fixture carries inline cursor samples/clicks
  and a 2 s glide region. `composite-pool` resolves it through the real loader
  (`zoom_scale=2`, `zoom_travel=0.349`); `multi-track` asserts the cursor data
  and region survive load and save/reload (`cursor_samples=11`,
  `cursor_clicks=1`, `zoom_scale=1.89`); `commands` drives add, amount, instant,
  an edge drag, undo and remove; `player-zoom` gates the windowed draw
  (`zoom_scale_max`, `zoom_travel`, `zoom_draws`, `zoom_src_min`).

Done when a zoom region follows the recorded cursor identically in preview and
export, and the player holds its frame budget with zoom active. Preview holds
the budget (one source-rect blit); export is the item-4 dependency.

Validation: `odin test src/model` 45/45, `odin test src/scene` 39/39,
`odin test src/editor_state` 104/104, `odin test src/editor_core` 27/27,
`odin test tools/test-all -all-packages` 720/720, `check.ps1 -Tier 0` PASS (both
vet lanes), `scripts/quick.ps1` PASS (tier 0-1 and every windowless app row),
`check.ps1 -Only "commands,render,ui,export-ui,lifecycle,shot"` PASS,
`check.ps1 -Only composite-pool` PASS (`zoom_scale=2`,
`zoom_travel=0.349`), and `check.ps1 -Only multi-track` PASS
(`cursor_samples=11`, `cursor_clicks=1`, `zoom_scale=1.89`). `render` goldens
were re-recorded for the zoom lane. The `shot` default bench compares green
(median 46.9 ms, p95 78.5 ms, 60 of 60 drags accepted, p95 −17%).
`player-zoom` and the windowed player rows reported the desktop locked; rerun
them on an active desktop.

### 4. Export polish

- Build the render plan from `scene` (tracks, layer order, zoom) and keep the
  straight-cut FFmpeg fast path when there is no effect.
- Mix audio from the track plan (per-track gain/mute, gaps as silence).
- Quality presets we own; progress and cancel stay.
- A BUI-free export bench target and gates for wall time, CPU/RSS and quality.

#### Slice A — done (render plan and audio mix)

- Done: **`src/export/plan.odin`.** `plan_build` takes the segments from
  `scene.track_segments` over the program (first) media track instead of
  re-deriving them from a flat clip list, and collects one `Audio_Clip` per clip
  of every unmuted audio track with gain > 0, in output time. `plan_audio_heard`
  drops a source whose probe reports no audio, because `has_audio = false` is
  also the zero value; that decision has to happen after the probe.
- Done: **`render`/`render_controlled` take a `^model.Timeline`.** The package no
  longer builds a throwaway one-track timeline, and `export_job`/`headless` pass
  the timeline they already hold. Only sources referenced by a segment or an
  audio track are probed and validated; the video-size check applies to segment
  sources, so an audio-only source can feed a track.
- Done: **audio tracks are mixed.** Each audio clip is its own input after the
  segments, normalized to 48 kHz fltp stereo, retimed with the same `atempo`
  chain, scaled by the track gain and offset to its output start with
  `adelay=<ms>:all=1` (not a shifted PTS: `amix` reads each input from its first
  sample and ignores timestamps, so a shifted `asetpts` mixed the clip at zero);
  `amix=duration=first:normalize=0` holds the mix to the program audio and
  `apad`/`atrim` pin it to the timeline duration. A timeline with no audible
  audio track maps `[aout]` and never emits `amix`, so the straight-cut graph is
  unchanged.
- Done: **`export-multi` row.** It exports the two-media/two-audio fixture and
  gates `audio_db>=-20`. Measured: program audio alone -24.101 dB, the 0.5/0.75
  gain mix -17.072 dB (a +7.03 dB lift, matching 20·log10(1+0.5+0.75)); `export`
  and `export-cut` are unchanged at -24.10 dB with the same `rmse_src=0.006`.
- Done: tier-0 tests cover the plan's program track, an audio track's output
  placement and gain, the mute/zero-gain/no-audio filtering, the full
  straight-cut graph string, and both graph paths (straight cut vs mix).
- Validation: `odin test src/export` 13/13; `odin test tools/test-all
  -all-packages` 725/725; `odin check src -vet` clean; `check.ps1 -Only
  "export,export-cut,export-multi,export-ui"` PASS. Placement was verified
  against the bundled FFmpeg with `silencedetect`: a clip at output 1.0 s leaves
  0–1 s silent with `adelay` and played at zero with a shifted `asetpts`.
- Review follow-ups, not in this slice: `audio_graph` owns the preview mix
  chain and export re-implements `aformat`/`atempo`/`volume`/delay — unify into
  one `clip_chain` before the chain grows another option; reuse an already-open
  input when a track shares a source (`export-multi` opens Music's source twice);
  the fixture's audio tracks are single clips at zero, so the row cannot catch
  misplaced clips (`audio_db` only proves the sum) — give it a leading silent
  clip and a second clip at a non-zero start; the mix has no limiter, matching
  preview.
#### Slice B — done (upper media layers)

- Done: **the layer plan.** `export.Layer_Segments` pairs a track index with its
  `scene.track_segments` projection, and `Render_Plan.layers` holds every visible
  media track above the program track bottom-to-top. A hidden track contributes
  no layer. `layer_covered` over `spans_cover` drops a layer whose whole span is
  covered by opaque layers above it, matching preview's topmost-opaque draw rule
  (every media layer is opaque today). The program track stays the base: its
  embedded audio feeds the concat and it fills gaps where an upper track ends
  early.
- Done: **the overlay graph.** Layer segments get their own inputs after the
  program inputs; each is trimmed, retimed to
  `PTS-STARTPTS+<output_start>/TB` (speed included), scaled and padded like the
  program, and overlaid with
  `eof_action=pass:enable='between(t,<start>,<end>)'`. The chain starts at
  `[vprog]` and the last overlay emits `[vout]`; the audio input indices shift by
  the layer segment count. With no layers the frozen straight-cut graph string is
  unchanged. Layer segment sources take part in validation, probing and the
  `used` set.
- Done: **`export-multi` gates the overlay.** `export_truth` samples
  `scene.top_layer` instead of the program track, so the row's existing
  `rmse_src=0.05` gate now proves the rendered picture is Video 2; the old
  program-only render would fail it. Measured: `rmse_src=0.003`, `ab_diff=0.013`,
  `out_luma=0.412`, `duration_s=2`, `audio_db=-17.072`, wall 0.68 s. Video 2
  covers Video 1 for the whole fixture, so the row proves the full-length top
  overlay, not partial spans or the covered-layer skip; the tier-0 graph tests
  cover those.
- Done: **review follow-ups.** Export now runs to the longest visible media
  track, not the program's end: the base is padded with black (`tpad`) and the
  program audio with silence (`apad`) when an upper track outlasts it, so a
  long upper layer is not clipped and `export_truth` samples the same duration.
  The program is the first visible media track (preview's program layer), a
  visible upper track that cannot project every clip fails the plan instead of
  vanishing, and layer segments are capped at `MAX_PLAN_LAYER_SEGMENTS` (128).
  The filter graph is written beside the staging file and passed with
  `-filter_complex_script`, so its length is no longer bounded by the Windows
  command line (the `-i` list still is). The program and layer video chains and
  the two validation loops share one helper each.
- Done: tier-0 tests cover layer order and projection, a fully covered layer
  dropped, a partially covered layer kept, hidden tracks, the span-union cover,
  the overlay graph's start offsets and speed, the audio input index after the
  layer inputs, and the unchanged straight-cut string.
- Done: **benchmark hygiene.** `cpu_s` gained a 0.05 s absolute floor. Windows
  reports process CPU in 15.625 ms quanta, so the single-track export moved
  between 1 and 3 quanta with identical output; the floor absorbs quantum noise
  and `src/bench_report` pins the spec, a 2-quantum rise as ok and a 4-quantum
  rise as regressed. Export `wall_s` and `export_seconds` remain the real gates.
- Validation: `odin test src/export` 27/27; `odin test tools/test-all
  -all-packages` 740/740; `check.ps1 -Tier 0` PASS (both vet lanes);
  `check.ps1 -Only "export,export-cut,export-multi,export-ui"` PASS
  (`export`/`export-cut` unchanged at `rmse_src=0.006`, `ab_diff` 0.255/0.579,
  `audio_db` -24.1); `check.ps1 -Tier 1 -Headless` PASS (13 rows);
  `bench.ps1 -Case "export,export-cut" -Repeat 3` PASS (wall 0.759/0.757 s,
  +1.9%/-10.5%).
- Done: **real-media rows for the padded base and the covered layer.**
  `export-pad` runs a 2 s program against a 3 s upper layer and gates
  `duration_s>=2.9`, `pads_audio>=1`, `audio_s>=2.9`, `layers>=1` and the
  `scene.top_layer` content check; it exposed a real defect (the `tpad` path added zero frames
  because `trim,setpts` leaves the frame rate unset), fixed by pinning
  `fps=<program fps>` before `tpad` in the pad path only. `export-cover` exports
  three media tracks whose middle layer is fully covered and gates `layers=1`,
  `dropped_layers=1`, `media_tracks>=3` and `program_track=0` (plan counts, not
  draws), so the skip is proven on real decoders. The headless export path now
  reports `layers`, `dropped_layers`, `pads_audio`, `media_tracks`,
  `program_track` and `audio_s`; the min-direction gates keep a missing pad or a
  changed program track from passing on a maximum-only bound. Fixtures: `tiny-pad` (3 s), `tiny-c` and the
  `pad-project`/`cover-project` v3 projects. Measured: `export-pad`
  `duration_s=3`, `layers=1`, `pads_audio=1`, `rmse_src=0.003`,
  `audio_db=-25.862`, wall 0.78 s; `export-cover` `layers=1`,
  `media_tracks=3`, `rmse_src=0.003`, `audio_db=-24.101`, wall 0.71 s; the
  existing `export`/`export-cut`/`export-multi` rows are unchanged.
- Validation (Slice B): `odin test src/export` 28/28, `src/harness` 33/33, `src/runplan`
  7/7, `src/suite` 22/22; `check.ps1 -Tier 1 -Headless` 15/15 PASS;
  `check.ps1 -Only "export,export-cut,export-multi,export-pad,export-cover,export-ui"`
  PASS; `bench.ps1 -Case "export,export-cut" -Repeat 3` PASS (`wall_s` −5.5% /
  −5.7%, new `layers`/`pads_audio`/`media_tracks` metrics recorded with no
  baseline yet).

#### Slice C — done (zoom on the composed picture)

- Done: **one crop on the composed picture.** `src/export/zoom.odin` scans the
  program layer per output frame with `scene.zoom_cache_resolve`, groups the
  active frames, and emits constant-viewport chunks. Composing first matches
  preview, which shares one crop across the program and upper layers; the
  program base is still decoded under an opaque top layer (a later input
  optimization).
- Done: **chunking, not a resized crop.** FFmpeg `crop` `w`/`h` cannot change
  mid-stream (it silently truncates), and the per-frame `scale=eval=frame` path
  crashed the 7.1 probe with an invalid size. Chunks are one frame each (the
  1/15 s, two-frame minimum is superseded by the per-frame follow-up below),
  at most 1024, with the crop evaluated at the frame midpoint and quantized to
  even pixels inside the frame. A one-frame plain run next to a zoom is folded
  into the zoom edge, and the trailing chunk omits `end_frame` so frame
  rounding never clips the tail.
- Done: **the graph stage.** `write_filter_graph` composes program and layers
  into `[vcomp]` and `write_zoom_stage` splits/trims/crops/scales/concats back
  to `[vout]`; audio is untouched. With no effect `build_zoom_chunks` returns
  nothing, so the straight-cut, overlay and pad graphs are byte-identical
  (pinned by the existing exact-string tests).
- Done: **`export-zoom`.** The new headless row reuses the multi-track project
  (a 2x glide over 0.2–1.8 s) and reports `zoom_chunks`/`zoom_src_min`.
  `export_truth` now samples the planned chunk crop and compares 8x8 block
  means, because FFmpeg rescales the crop; a wrong framing still moves edges
  across whole blocks. `ppm.argb_rmse_blocks` is tier-0 tested.
- Measured: `export-zoom` 27 crop chunks plus one passthrough lead-in,
  `zoom_src_min=0.25`, `rmse_src=0.006`, `out_luma=0.54` (0.412 unzoomed),
  `ab_diff=0.445`, wall 0.78 s. `export-multi` carries the same zoom and moved
  from `rmse_src=0.003` to 0.006; `export`/`export-cut`/`export-pad`/`export-cover`
  are unchanged.
- Per-frame follow-up (2026-12-03): the four-frame step read as a low frame
  rate during a 2x spring, so chunks are now one frame each. `concat` cannot
  take single-frame inputs, so every zoomed-run chunk is padded with a cloned
  frame, the run is joined and the clones are selected out, and whole
  passthrough runs join afterwards. The step widens only past 1024 chunks.
  Measured on the reported project (509 cursor samples, 2x region
  4.42-11.44 s, 1920x1080 at 60 fps): the crop width moves up to 390 px per
  four-frame step, 206 px per two-frame step and 104 px per frame.
  `export-zoom`/`export-multi` now report 54 crop chunks, `zoom_src_min=0.25`,
  `rmse_src=0.016` (the truth sample lands between two different per-frame
  crops, still inside the 0.05 gate), `ab_diff=0.442`, wall 0.96-1.07 s across
  two runs (was 0.78 s); the no-zoom rows are unchanged.
- Review fix: activity comes from the emitted crop (`crop[2] > 0`), not a raw
  scale threshold, so only the region is chunked; the scan walks the region
  spans instead of every output frame; one-frame runs that
  carry a crop take a frame from the next run rather than being dropped; the
  layer-selection helper `scene.zoom_view_for` and preview's
  `scene.zoom_is_active` threshold are shared with the scrub overlay. Export
  treats a frame as active when its crop is smaller than the frame, which is
  pixel-quantized rather than exactly `zoom_is_active`.
- Validation: `odin test src/export` 42/42, `src/ppm` 12/12, `src/scene` 42/42,
  aggregate 826/826; `check.ps1 -Tier 0` PASS; `check.ps1 -Only
  "export,export-cut,export-multi,export-pad,export-cover,export-zoom"` PASS;
  `bench.ps1 -Case "export,export-cut" -Repeat 3 -Scale default` PASS across
  repeated runs (the no-zoom graph is byte-identical and its content metrics are
  unchanged; `wall_s` varied with machine load, −5% to +17%);
  `scripts/quick.ps1` PASS (render deltas all 0, `commands` and `export-ui`
  unchanged); the windowed `player*` rows PASS with `player-zoom`
  `zoom_scale_max=2`, `zoom_src_min=0.25`.

Done when a project with two video tracks, an audio track and a zoom exports
with the same framing, layer order and audio as preview, inside the wall gate.

### 4.5 GPU render core and one video pipeline (in progress)

Decision (2026-12-03): **GPU is a requirement.** Preview, scrub, the UI raster,
export and capture run on hardware; there is no CPU/software fallback. A missing
device, decoder or encoder is an actionable error. Export is performance-first:
no software video renderer, no automatic software decode and no x264 in the
product path. Audio decode/mix/encode and container muxing are the only CPU
work; video pixels never leave the GPU. This supersedes the earlier "export may
use software encoders" allowance in `AGENTS.md` for the product export path
(thumbnails, probes and diagnostics may still use software); update that wording
when Slice A starts.

#### Floor (measured 2026-12-03)

This development laptop is the minimum spec. Do not add fallbacks for anything
with less capability.

| Component | Floor |
| --- | --- |
| CPU | Intel Core i7-9750H, 6 C / 12 T, 2.6 GHz |
| RAM | 32 GB |
| iGPU | Intel UHD Graphics 630, driver 31.0.101.2115 |
| dGPU | NVIDIA GeForce RTX 2060 6 GB (Turing), driver 591.74 |
| OS | Windows 11, build 26300 |
| Decode extensions | VP9 and AV1 extensions installed; **no HEVC extension** |

Capability contract:

- **Guaranteed source:** H.264 8-bit 4:2:0, hardware decoded.
- **Guaranteed output:** MP4/MOV H.264 8-bit 4:2:0 + AAC at 1080p60, with a
  fragmented-MP4/staging path for crash safety.
- **Optional on the floor:** HEVC 8/10-bit encode through NVENC/QSV for smaller
  files. HEVC **import** needs the Windows HEVC extension, which this floor
  lacks, so HEVC import is not part of the contract.
- **Unsupported at the floor:** AV1 decode/encode (Turing has neither; the
  installed AV1 extension is a software decoder and is disallowed), VP9 encode,
  ProRes, DNxHR, FFV1, alpha, true lossless, 4:4:4 and HDR.
- A newer dGPU (Ada/RDNA3/Arc+) is above the floor and may add AV1; a machine
  with only the UHD 630 is below the floor and gets an error, not a slower path.

Goal: **one GPU renderer used by preview and export**, so an effect is
implemented once and both contexts execute the same plan and shader. This is the
OBS/Resolve/Nuke model: preview and output differ in resolution, sample count
and destination, never in effect identity. The lesson from the 2026-12 research
is that a permanent pair of effect implementations always drifts, and the tools
that avoid it run one graph/engine in two contexts.

Evidence (2026-12-03): OBS renders one output texture and both the preview and
the encoder consume it; Resolve/Fusion processes one GPU node graph and uses
proxies/optimized media/cache only to speed up preview; Nuke's viewer proxy and
downrez are display-only over the same graph; Unreal renders the same sequence
through the viewport and Movie Render Queue with more samples offline (and a
different path tracer only as an explicit engine choice); Blender's EEVEE is
GPU-only with no CPU engine, and its GPU compositor started viewport-only before
becoming a selectable final-render device, with unsupported nodes labelled
during the transition; After Effects documents small GPU/CPU precision
differences and keeps draft 3D as a separate lower-quality path. The common
rule: one effect graph/engine, preview differs in resolution/sampling/proxy, and
a split executor is temporary and labelled.

#### Pipeline and adapters

```text
Preview: decode -> render core (RGBA) -> BUI presents one textured quad
Export : decode -> render core (RGBA) -> GPU RGB->NV12/P010
         -> hardware encoder -> MF SinkWriter MP4/fMP4 + AAC
         (audio decode/mix/encode and mux run on the CPU)
```

- **Export pins one adapter end to end.** Decode, composition, color conversion
  and encode all run on the discrete GPU (the RTX 2060 here). There is no
  cross-adapter texture sharing and no copy back to the iGPU. The export helper
  selects the adapter with the required hardware encoder/decoder and fails if
  there is none.
- **Preview defaults to the adapter that owns the display swapchain** (the UHD
  630 on this Optimus laptop), so presentation stays zero-copy. It renders the
  same plan with the same HLSL compiled for that adapter.
- **Preview/editor GPU is user-selectable (future).** Add a setting with `Auto`
  (display adapter), integrated and discrete choices. Heavy effect-layered
  projects may be faster on the dGPU; when the display is on the iGPU that
  choice costs a cross-adapter presentation copy, and on a laptop with a MUX
  switch both can run on the dGPU with no copy. Changing the adapter recreates
  the D3D11 device, BUI host device, texture/PSO caches, decoders and pool, so
  do it at project open or restart, never mid-playback. This choice affects
  preview only; export still uses the best encoder adapter.
- **Effects composite in RGBA in both contexts.** The RGB→NV12/P010 conversion
  is an export-only output stage with one color module (BT.709 matrix/range,
  chroma siting) and its own tests. This is what keeps preview and export
  effects identical while the encoder wants YUV.
- The render core is the only place that draws a frame; hosts choose adapter,
  resolution and destination. No effect math in `player.odin`,
  `src/composite` or `src/export`.

#### Encoder, mux and audio

- **MF SinkWriter is the default** for the floor: MP4/fMP4 + AAC, a DXGI device
  manager and D3D11 surface buffers, feeding a verified vendor hardware encoder
  MFT (NVENC here). The spike must assert the MFT is the hardware encoder, not
  the Microsoft software H.264 MFT.
- **FFmpeg libav with D3D11 frames** is the fallback only if MKV/WebM/Opus
  becomes a requirement. The FFmpeg CLI cannot take our textures zero-copy and
  is not the export video path.
- **x264 is removed from the product.** Keep it, if at all, as a developer
  benchmark/reference outside the product.
- **Audio is the only CPU exception:** decode, resample, speed (`atempo`), gain,
  delay, mix, AAC encode and container mux. The existing FFmpeg audio chain can
  produce mixed PCM; MF encodes AAC and muxes it. Audio is small, so the CPU
  cost is irrelevant.

#### Formats at the floor

| Output | Status |
| --- | --- |
| MP4/MOV H.264 8-bit + AAC | Guaranteed |
| Fragmented MP4 H.264 + AAC | Guaranteed (crash-safe staging) |
| MP4 HEVC 8/10-bit encode | Optional preset; NVENC/QSV support it |
| MKV H.264/HEVC | Video hardware; mux via FFmpeg if needed |
| AV1 | Not on the floor (Turing); optional on newer dGPUs |
| VP9 / WebM | No hardware VP9 encode |
| ProRes / DNxHR / FFV1 / alpha / lossless | No |
| HDR (HEVC/AV1 10-bit) | Not a floor guarantee; separate slice |

#### Architecture

- `scene` stays pure and returns the semantic plan for an output time: layer
  order, output→source mapping, zoom/camera/transition parameters.
- `src/effect` owns effect ids/versions and normalized parameter schemas.
- `src/render` is the D3D11 render core: device/adapter selection, HLSL shader
  library (SM5.0, no vendor intrinsics), render graph, pass vocabulary (draw,
  crop/scale, opacity, blend), texture pool sized for the 6 GB floor, PSO cache,
  color management, and a single-frame `render_frame`.
- Preview host renders the composed texture at viewport size and presents it as
  one BUI quad. Export host renders at project size offscreen, steps time
  deterministically, feeds a hardware encoder, and muxes audio.

Transitional removed in E1: the FFmpeg video filter graph and
`src/export/zoom.odin` chunker are gone. `scene.zoom_at`/`zoom_source_rect`, the
audio mix (`audio_graph`), and export orchestration (staging, cancel, progress,
rename) survive.

Next session starts at **Slice F2 (transitions and camera)**. Slices D1–D4
landed the GPU export host, export audio, the separate export process with app
wiring, and the preview/export parity row; Slice E migrated zoom to the render
core, deleted the FFmpeg video export path, and added the Render frame action
plus the `--render-frame` mode; F1 added the versioned effect library and the
first shader effect (grade) through the shared render plan.

Slices:

- **A — encode spike (done).** Export helper on the RTX 2060: MF/DXVA
  decode → D3D11 render → GPU NV12 → MF SinkWriter + NVENC → MP4/fMP4 + AAC.
  Compare FFmpeg libav D3D11 frames. Measure 1080p60 and 4K with effects, zero
  CPU video readback, the selected hardware MFT, wall/CPU/GPU time and VRAM.
  Include an H.264 encode/decode round trip and a negative test for HEVC import
  without the extension. Record the measured path in `docs/performance.md`.
  Result: `tools/encode-spike` (hardware-only, `mf` + NV12 target + DXGI
  samples) measured 1080p60 1800 frames in 2.60 s (692 fps, 2.27 s CPU, 380 MB
  VRAM), 4K60 300 frames in 0.61 s (490 fps, 862 MB VRAM), 11-28 Mbps H.264
  High + AAC, and a matching round-trip decode. The NVIDIA H.264 MFT fails
  `ActivateObject` with `E_UNEXPECTED` on this Optimus laptop; the Microsoft
  AVC DX12 HMFT is the working hardware encoder and accepts D3D11 NV12
  textures. The floor registers no software H.264 MFT, so SinkWriter has no
  CPU choice. An NVENC-encoded HEVC file fails `mf.open` with `0xC00D5212`, so
  HEVC import is a hard error, not a fallback. Driving the MFT directly still
  needs `ICodecAPI` rate control; SinkWriter is the measured path.
  Validation: `odin check src/mf`/`src`/`tools/encode-spike` clean, tier 0 PASS
  (826 tests), `check.ps1 -Only "decode,decode-compare,scrub"` PASS, scrub bench
  PASS (`drag_p95_ms` 6.92 vs 7.51 baseline). Process: orientation ran in two
  parallel `odin-explore` subagents, the spike was implemented in the root, and
  `affected.ps1` ran before the first edit.
- **B — render core (done).** The purity boundary splits the core in two:
  `src/render` is the pure plan (`render-plan`, tier 0) and `src/render_gpu` is
  the D3D11 executor. `render.build` turns a `scene.Frame` plus a
  `scene.Zoom_View` into an ordered pass graph: background fill only when needed,
  the topmost drawable opaque layer starts the stack, translucent layers blend,
  and a zoom resolves to one crop pass over the composed RGBA target. It also
  owns the adapter preference ranking, the pool budget and the BT.709
  matrix/range reference with chroma siting. `render_gpu` opens the shared `mf`
  device (or `mf.thread_init` with a configured adapter when none is live),
  rejects software adapters and feature levels below 11.0, compiles VS/PS 5.0
  with `d3dcompiler` per device, caches blend/raster/sampler state, pools BGRA8
  targets under the `render` budget, executes the passes on the shared immediate
  context under one mutex, and reads back RGBA through a staging texture. The
  windowless `render-core` row fails (not skips) without an adapter, renders
  three 320×180 scenes (opaque+translucent layers, a zoom crop that excludes a
  source stripe outside the viewport, and a translucent layer over the fill)
  and compares `core-layers`, `core-zoom` and `core-fill` goldens: measured
  `passes=6`, `draws=4`, `fills=1`, `crops=1`, `pool_reuses=2`,
  `shader_compiles=2`, `state_swaps=5`, golden `pct=0`/`max_delta=0` on the
  Intel UHD 630 at 11_0; `mf_users` returns to its pre-open count after close.
  Validation: `odin test src/render` 29/29, `check.ps1 -Tier 0` PASS (855
  tests), `-Only "decode,decode-compare,scrub,ui,commands,composite-pool,
  lifecycle-multi,render-core"` PASS in Release, and the scrub bench green
  (`drag_p95_ms` 6.72 vs 7.51 baseline).
  Process: the pure core was written in the root, the executor and row in one
  `odin-implementer`, and `affected.ps1` ran before the first edit.
- **C — preview host and preview GPU setting (done).** `render_gpu` gains
  `adopt_texture`/`forget_texture`: a decoder texture becomes a non-owned
  `Source`, and the SRV cache entry is dropped before its owner destroys it
  (`player.odin`'s MF/composite destroy hooks). `player.odin` builds one
  `render.Source` per scene layer (program from `presented_texture`, upper
  layers from the pool), runs `render.build` with the resolved zoom view at the
  program texture size, renders once, and presents the composed target as one
  `BUI_PIXMAP_TEXTURE` quad; the previous key is forgotten and its target
  released only after the new frame rendered into another slot. The per-layer
  BUI draw/zoom helpers, the ARGB program fallback and `composite.Draw`/
  `draw_plan` are removed, so the program-only draw path can no longer mask a
  missing composite layer: a composition failure draws black. Metrics keep
  their names plus `composite_draws`, `composed_frames` and
  `composed_fallbacks`; `player-multi` gates `composite_draws>=10` and
  `composed_fallbacks=0`, `player-zoom` gates `composed_fallbacks=0`. The
  Preview GPU setting persists (`settings.preview_gpu`,
  `render.preference_from_name`) and resolves before `mf.init_device`: Auto
  leaves the display adapter default, integrated/discrete configure the chosen
  DXGI index and fail startup with a diagnostic when unavailable,
  `CAP_MF_ADAPTER` still wins. The setting applies at process start (the
  device is created once), and the UI says so.
  Validation: `odin test src/composite` 16/16, `src/settings` 1/1,
  `src/render` 32/32; `check.ps1 -Tier 0` PASS (853 tests, both vet lanes);
  `quick.ps1` PASS after re-recording the `render` goldens for the new
  dropdown; `render-core` PASS (passes=6, draws=4, crops=1, pool_reuses=2);
  `player` 59.18 fps/0 drops, `player-cut` 29.39 fps/0 drops, `player-multi`
  `layers=2`, `layer_draws=27`, `composite_draws=27`, `composed_fallbacks=0`,
  `composite_reads_per_frame=0.667`, `player-zoom` `zoom_draws=27`,
  `zoom_src_min=0.25`, `zoom_scale_max=2`, `zoom_travel=0.349`, `player-seek`
  `delta_ms=0`, `lifecycle-multi` PASS; `smoke`, `decode`, `decode-compare`,
  `scrub` and `thumbs` PASS; the `player,player-cut,player-seek,shot` bench
  compares green (`player` +0.0% fps, 0 drops; `shot` p95 −15.8%).
  Follow-ups from the review, not in this slice: move the source-selection/
  sizing policy out of `package main` into a tested pure helper and share the
  adapter resolution between `main.odin` and `render_gpu.open` (M1/M4); a
  composed source is assumed opaque today, which holds for decoded video but
  not for a future alpha overlay (M2); the one-time allocated error string from
  `render_gpu.open` is not freed on the failure latch (L3).
- **D — export host (in progress).** Separate process, dGPU pinned,
  deterministic frame stepping, offscreen target, hardware encode, audio mux,
  staging/cancel/progress; one small full-export row and a preview/export parity
  row.
  - **D1 — video host and row (done).** `src/mf/writer.odin` owns the SinkWriter
    (H.264 NV12 + AAC PCM input, hardware transforms, D3D manager);
    `src/export/step.odin` owns the deterministic frame grid
    (`frame_count`/`frame_time`/`frame_duration_100ns`); `src/export_gpu` is the
    GPU export host: program track from `export.first_visible_media_track`,
    visible duration, `.Discrete` pin, a hardware H.264 encoder required on that
    adapter, one `mf` reader per source, one adopted decoder texture per layer,
    `render.build`/`render_gpu.render_frame`, `mf.nv12_target_convert`,
    `mf.writer_write_video` with the exact rational PTS, `<output>.partial.mp4`
    staging + rename, per-frame cancel/progress, and readers/textures closed
    before the device. Zoom regions resolve through the preview plan
    (`scene.zoom_view_for`) and the render-core `.Crop` pass. The windowless
    `export-gpu` row exports the tiny fixture and gates
    `frames>=55;duration_s>=1.9;rmse=0.06;zoom_rmse=0.08;zoom_src_min=0.3;
    out_luma>=0.02;cancel_clean>=1`: measured `frames=60`, `duration_s=2`,
    `rmse=0.049`, `zoom_rmse=0.039`, `zoom_src_min=0.25`, `out_luma=0.485`,
    `file_bytes=806717`, `mf_users=0`, `staged_clean=1`, and a pre-cancelled
    control leaves neither the destination nor a staging file. An ignored zoom
    measured `zoom_rmse=0.511`, so the row fails instead of accepting the
    uncropped picture.
    `NV12_RING` is 32 and `writer_wait_video` keeps the encoder below
    `NV12_QUEUE_LIMIT` (24) in-flight samples by polling the SinkWriter's
    `MFSinkWriterStatistics` counters; without that wait the unbounded encoder
    queue overwrote ring textures (a 15.5 s 1080p60 project exported frames
    from up to ~5 s ahead and then froze the tail on the last frame). Global
    SinkWriter throttling is not the fix: it serialized the audio stream
    (292 s of audio writes in a 4 s export). Validation: `odin test src/export`
    48/48, `check.ps1 -Tier 0` PASS (859 tests, both vet lanes), the 15 affected
    rows PASS, and the `scrub` and `export,export-cut` benches compare green.
    Review fixes: full-resolution verification, owned error strings, visible
    duration, exact PTS/fps, the cancel-clean case and the dependency mapping.
  - **D2 — audio mux (done).** `src/export/audio_pcm.odin` renders the
    audio-only half of the export graph (`write_audio_graph`, the same
    program/track mix as the CPU path) and pipes 48 kHz stereo s16le PCM from
    FFmpeg; `src/export/audio_feed.odin` splits arbitrary pipe chunks into whole
    sample frames (a carry keeps split frames, the last frame is padded) and
    stamps PTS from the cumulative sample count, so it cannot drift. The GPU
    host feeds the SinkWriter's AAC stream, drains at the end, and kills the
    child on cancel or failure; a silent timeline writes no audio stream. The
    `export-gpu` row gates `audio_db>=-40`, `audio_s>=1.9` and
    `live_cancel_clean>=1`, and reports `audio_frames`: measured
    `audio_db=-24.12`, `audio_frames=96000`, `audio_s=2.005`,
    `live_cancel_clean=1` (the CPU `export` row measures -24.101 dB on the same
    fixture). The live-cancel control cancels after the first frame, so the
    kill/close path runs with a live audio child. Validation: `odin test
    src/export` 55/55, `check.ps1 -Tier 0` PASS (866 tests, both vet lanes), the
    8 affected rows PASS, and the `export,export-cut` bench compares green
    (content metrics unchanged, wall -3.2%/-9.1%).
  - **D3 separate process and app wiring (done).** The export worker saves its
    timeline snapshot to `<output>.partial.capodin.json` and spawns
    `os.args[0] --export-gpu-child <project> <output>` through
    `child.spawn_stdin_stdout`; the child pins `.Discrete`, prints
    `progress <0..1>` lines, watches stdin for the cancel byte and exits
    0/1/2 (ok/failed/cancelled). The parent parses the lines into the existing
    `Render_Control` (which gained an `on_progress` sink), writes one byte on
    cancel, kills after 10 s, reaps, and removes the temp project plus any
    staging/audio-filter leftovers. The child is a separate process because the
    preview process already owns a D3D11 device on the display adapter.
    `export-ui` is now a `.Hardware` row and gates the path: measured
    `export_bytes=888347`, `export_seconds=1.30`, `progress_peak=1`,
    `cancel_finished=1`, `cancelled=1`. Validation: `odin test src/child` 7/7,
    `src/export` 64/64, `src/cli` 14/14; `check.ps1 -Tier 0` PASS (877 tests,
    both vet lanes); the 15 affected rows PASS (`export-gpu` unchanged,
    `export-ui` through the child); `quick.ps1` PASS; the `export,export-cut`
    bench compares green (content unchanged; wall +1.6%/−13.5%). Review fixes:
    an owned error at the child boundary, kill and staging cleanup when the
    reap fails, exit 0 wins over a late cancel (and the host re-checks cancel
    before the rename), `CAP_EXPORT_BPP` threaded into the GPU host, and
    tier-0 tests for the wait loop's progress/error/exit mapping. Follow-ups
    not in this slice: a no-output stall watchdog, throttled progress with a
    separate stderr pipe, and moving the child protocol constants out of
    `src/export` so `src/cli` stops importing the export engine.
  - **D4 parity row (done).** `export-parity` exports the tiny fixture and
    decodes the output at 1.0 s and 1.5 s, then compares each frame against a
    preview-policy render at the same output time: `render_gpu.open(.Auto)` on
    the display adapter, `scene.frame_at`/`scene.zoom_view_for` (identity when
    the zoom is inactive), every frame layer decoded at its layer source time,
    the same `render.build`/`render_gpu.render_frame` the player runs, and an
    RGBA readback. It compares the encoded picture (NV12 conversion, hardware
    encoder, decoder) with the picture preview would show instead of with the
    source pixels. Measured `frames=60`, `parity_rmse=0.049`,
    `zoom_parity_rmse=0.040`, `mf_users=0`; gates are 0.07/0.07. Validation:
    `check.ps1 -Tier 0` PASS (877 tests, both vet lanes, aggregate check),
    `-Only "export-gpu,export-parity,ui,commands,composite-pool,
    lifecycle-multi"` PASS, and the `export,export-cut` bench compares green
    (wall −1.2%/−8.4%, content unchanged).
- **E — migrate zoom.** `scene` zoom becomes a render-core crop/scale effect;
  delete the FFmpeg chunker and video filter graph; keep the `export-zoom`
  content truth. Add a **Render frame at output quality** action that runs the
  export host on the current frame.
  - **E1 — GPU zoom row and CPU video export retirement (done).**
    `export-zoom` is now a `.Hardware`/`.App` row on
    `multi-track-project.capodin.json`; its runner loads the project, runs
    `export_gpu.run`, and compares the encoded picture with the preview-policy
    render at 1.0 s and 1.5 s through `export_parity_preview`. Gates:
    `duration_s>=1.9`, `rmse<=0.08`, `zoom_rmse<=0.08`, `zoom_src_min<=0.35`,
    `layers>=2`, `audio_db>=-20`. Measured: `frames=60`, `duration_s=2.005`,
    `rmse=0.047`, `zoom_rmse=0.046`, `zoom_src_min=0.25`, `layers=2`,
    `audio_db=-17.077`, `audio_s=2.005`, `mf_users=0`,
    `file_bytes=307674`. `src/export/zoom.odin`, `write_video_chain`,
    `write_filter_graph`, `render`/`render_controlled` and their graph-only
    tests are deleted; the CPU rows `export`, `export-perf`, `export-cut`,
    `export-multi`, `export-pad` and `export-cover` are retired with their
    headless runner/probe code. Deliberate coverage note: the pad/cover
    real-media rows are gone, but their decisions stay covered by the tier-0
    plan tests. `export-zoom` covers the multi-track scene plan, the 0.5/0.75
    gain audio mix and the active zoom crop on the GPU host; its `layers` gate
    is the scene-plan layer count, and multi-layer composition truth comes from
    `composite-pool`, `render-core` and the export-plan tests. Validation:
    `odin test src/export` 41/41, `odin test src/runplan` 7/7,
    `odin test tools/test-all -all-packages` 850/850, tier 0 PASS (both vet
    lanes and the aggregate), tier 1 PASS (10 rows), the four export rows PASS
    (`export-zoom` rmse 0.047/zoom 0.046, `export-gpu` rmse 0.049/zoom 0.039,
    `export-parity` 0.049/0.040, `export-ui` export 888347 bytes in 1.295 s),
    `quick.ps1` PASS and `affected.ps1 -SelfTest` PASS.
  - **E2 — Render frame at output quality (done).** One `--render-frame
    <project> <png> <seconds>` mode serves direct headless use and the UI
    action. `export_gpu.render_frame` snaps *down* to the frame containing the
    requested time (`export.snap_frame_time` floors and clamps; the preview
    decoder and full export use the same grid), opens the same discrete device
    as the export host (feature level 11.0, no software fallback), and calls the
    shared `prepare_plan`/`prepare_output`/`render_output_frame` helpers so plan
    selection, output size, fps reduction, `scene.frame_at`/`zoom_view_for`, the
    layer decode at `layer.source_time` and the zoom view cannot drift from
    `run.odin`. A time with no layer at all is a background fill, matching the
    export host (which ignores `frame_at`'s ok). It reads the RGBA target back
    and writes a PNG through `vendor:stb/image` (the pure `render` package
    cannot take a vendor import), then renames `<output>.partial.png`.
    `src/export/child_export.odin` generalizes the child spawn/wait/cancel
    protocol with an `output_kind` and a `--child-pipe` flag; a parent-spawned
    child cancels on the cancel byte *or* EOF, while a direct invocation starts
    no watcher. The parent removes the partial PNG on cancel/failure. The UI
    adds a toolbar button (Ctrl+Shift+E) that reuses the `job`/`export_job`
    worker with a job kind, names the file from the snapped time as
    `<project>-frame-<seconds>.png` beside a saved `.capodin` project
    (recordings dir otherwise), and shows `Rendering frame…`/`Rendered …`.
    Measured: `export-ui` `frame_w=320`, `frame_h=180`, `frame_bytes=42614`,
    `frame_luma=0.485`, `frame_size_ok=1`, `frame_png=1`, `frame_failed=1`;
    direct probes at 1.0 s and 1.02 s (floored to 1.0) write the same 320×180,
    42614 B, luma 0.4847 PNG, and a `--child-pipe` run with an EOF stdin exits
    2 with no output. Validation: `odin test src/export` 50/50, `src/cli` 15/15,
    `src/editor_state` 112/112, `tools/test-all -all-packages` 861/861, tier 0
    PASS (both vet lanes and the aggregate), `-Only "export-ui,commands"` PASS,
    `-Only "export-gpu,export-parity,export-zoom"` PASS, `quick.ps1` PASS (with
    the render goldens refreshed for the new toolbar button). Follow-ups: the
    PNG writer stays in `export_gpu` until a small `src/png` package exists (the
    tier-0 purity boundary forbids a vendor import in `render`); a multi-track
    export-ui fixture is still needed for a frame-at-zoom/upper-layer row; the
    packed-clip model has no gap representation, so the zero-layer fill is
    covered by `src/render` and a real gap probe needs a gap-capable fixture;
    the cancel watcher is process-only and is never reused in-process.
- **F — shader effects.** Versioned effect library, capability matrix,
  transitions and camera on the same primitives. An effect unsupported by the
  core is a plan error, never a silent CPU path.
  - **F1 — effect library and one shader effect (done).** `src/effect` is the
    versioned library: `Id`/`Ref`/`Params`, a `Capability` matrix, name
    round-trip, version-gated `resolve`, and per-effect normalization (the
    grade clamps exposure/contrast/saturation). A clip carries one
    `effect.Ref`; project v4 writes `effects` JSON (omitted when empty), v1-v3
    load as `.None`, and an unknown name, unsupported version, multiple entries
    or too many params is a load problem. `scene.frame_at` copies it onto
    `Layer.effect`, `render.build` onto the draw pass, and `render.validate`
    rejects an unsupported effect as a plan error. `render_gpu` compiles one
    pixel shader per capability from a shader table, selects it per draw and
    packs the grade into the constant buffer (`shader_compiles=3` on the floor).
    Preview and export run the same pass: the multi-track fixture grades its
    overlay clip, measured `player-multi effect_draws=27` and `export-zoom
    effects=60`. `render-core` adds the grade scene, gating `effects>=1` and
    `render_core_grade_pct=0.35` against `core-grade.png` (measured pct 0 /
    max_delta 0). Validation: `odin test src/effect` 6/6, `src/render` 36/36,
    `src/model` 73/73, `src/scene` 43/43 and the aggregate 875; tier 0 PASS
    (both vet lanes, aggregate check); `render-core`, `export-zoom`,
    `export-gpu`, `export-parity`, `player-multi`, `player-zoom`,
    `composite-pool`, `multi-track` and `export-ui` PASS; `quick.ps1` PASS; the
    `player,player-cut,player-seek,shot` bench compares green (player +0.5% fps
    with 0 drops, player-cut +0.4% fps, shot p95 -16.1%).
  - **F2 — transitions and camera (next).** A transition is two inputs mixed by
    output time; a camera is a transform on the composed target. Both add
    passes to the same plan and reuse the effect library's ids/versions, with
    UI and project editing for the effect parameters.

Testing for fast iterations:

- Tier 0: pure `scene`/`effect` plan, parameter packing, graph shape, audio.
- New GPU offscreen tier (no window): tiny frames, golden images, fail if no
  adapter, serialized like the benchmarks. `--render-frame` renders one frame
  from a project without a full export.
- Run the effect/parity rows on both floor adapters (UHD 630 and RTX 2060) with
  per-adapter/driver goldens and tolerance; the preview-GPU setting row verifies
  the device rebuild and, where applicable, the presentation copy.
- Codec matrix: H.264 required; HEVC encode optional; HEVC import without the
  extension and AV1 at the floor are negative tests that must error, not fall
  back. No software decode, no x264.
- Record adapter/driver with the goldens; no skips on GPU rows
  (`--deny-skips`). A machine below the floor fails the row with a clear error
  rather than skipping.
- Acceptance: a few short full exports on the floor machine for wall time,
  audio and container; not the inner loop.

Open decisions for the next session:

- Default preview-adapter policy: `Auto` vs prefer the dGPU when effects are
  present; whether to expose the setting immediately or after Slice F.
- Whether changing the preview GPU can be live or only on project open/restart
  (current plan: open/restart).
- MF SinkWriter is confirmed for the floor: it muxes MP4 + AAC and drives the
  hardware H.264 MFT. The NVIDIA MFT cannot activate on this Optimus laptop, so
  the Microsoft AVC DX12 HMFT is the usable encoder; no software MFT is
  registered. FFmpeg libav D3D11 stays a fallback only for a container MF
  cannot write.
- Whether HEVC import is worth requiring the Windows extension, or stays out of
  the contract until the extension is universal.
- 4K guarantee after the spike; 1080p60 is the floor gate until measured.

Done when a shader effect is implemented once and appears identically in preview
and export at the same resolution/sample count, the preview GPU can be chosen
and rebuilt safely, the inner loop renders one frame in well under a second, and
no CPU/software video path remains in preview or export.

### 4.6 Architecture review follow-ups

From the 2026-12-05 architecture review; media runtime, editor/persistence and
the verification ladder were reviewed in parallel subagents.

- Done: autosave defers while an edit session is open. `editor_editing` reports
  an open trim/move/track/zoom/attribute session and `job.autosave_due` takes
  that fact, so a timer tick can no longer save an uncommitted trim and clear
  `dirty` before the drag is cancelled.
- Done: `editor_load_recording` probes before `editor_unload`, so a slow or
  failing probe no longer discards the open document.
- Done: the `-SkipBuild` fingerprint covers `assets/*.svg`, which
  `src/icon_assets.odin` embeds with `#load`.
- Done: export decodes from `render.opaque_index`, the topmost fully opaque
  layer, so layers an opaque layer covers are never decoded.
- Validation: `odin test src/job` 25/25, `src/render` 44/44; tier 0 PASS (919
  tests, both vet lanes); the 7-row affected set PASS (`lifecycle`
  handles 310→445, handle_delta 135, live_leaks=0; `export-gpu` frames=60,
  rmse=0.049; `export-parity` parity_rmse=0.049; `export-zoom` rmse=0.043);
  `render,ui` PASS; the `shot` bench compares green (cpu_s +17.2%,
  drag_latency_median +28.7%, all within tolerance; drag_accepted 60).
- Next: one frame contract for preview, exact scrub and export. Exact scrub
  still draws one decoded texture instead of the composed frame (so a grade and
  upper layers disappear), playback anchors zoom on the selected edit track
  while export uses the first visible media track, and export builds the zoom
  intermediate at output size, which the parity row mirrors. Decide the
  program/anchor rule once, give the composite pool a layer key instead of a
  track key, and add a mixed-resolution player-vs-export check. Recommended
  before F2.
- Next: bound export readers by concurrent frame demand (they open per source
  and stay open for the run) and pin composite slot textures while the UI
  samples them.
- Handle gate: the lifecycle row reports `handles_start`/`handles_end` but gates
  only `live_leaks`. The installed `dev-2025-12-nightly` leaks the
  `CreateProcessW` thread handle; `dev-2026-12` closes it. Upgrade, then gate
  handle growth after warmup.

### 4.7 Streaming media graph (planned)

The direction in [Media pipeline direction](#media-pipeline-direction), sliced so
each step is measurable on its own:

1. **Keyframe index.** Probe sync-sample timestamps and GOP spans per source
   into a pure, tested table; the reader consults it for seek and eviction
   instead of guessing. Low risk, no behavior change beyond less wasted decode.
2. **Async prefetch for the scrub session.** A decode agent fills the retained
   window toward the drag direction while the UI serves the closest ready
   frame; every request becomes non-blocking. Gate on UI frame time (no block),
   misses below a threshold, and memory under the budget.
3. **Global frame budget and scheduler.** Replace per-reader caps with one
   budget and program-first priority across the program reader and the
   composite followers; the shared immediate context gets an explicit owner.
4. **Multi-layer scrub.** Composite scrub across visible tracks with per-layer
   priority and cancellation, reusing the same budget.

Each slice keeps the decision logic out of `editor*.odin`, measures
forward/backward p95, miss count, mean stall and peak memory, and never
introduces a decoder reopen, a software fallback or a UI-thread wait.

### 5. Capture polish

- Done: capture is hardware-only. `encoder_pick_capture` accepts NVENC, Quick
  Sync or AMF; `h264_mf` and x264 are rejected for capture. `encoder_start`
  returns a clear error when none is available, and the `encode`/`record` rows
  skip without a hardware encoder.
- Crash-safe fragmented output and cleanup, plus a streaming audio writer.
- Finish the audio-source seam: mic/system start, stop and offset behind ports.
- UI pass on the source picker, devices, recording state and errors.
- Capture performance gates on the `record` row.

Done when a long recording survives an induced stall and a process kill with a
playable file, and the record row has a committed gate.

### 6. UI polish

- Done (2026-12-02): ruler band with vertical alignment guides and a playhead
  handle; one lane model in `editor_state.fit_layout` (zoom lane height == track
  row, ruler band, 16–38 px rows); track headers with type, eye/lock/volume icons
  and gain; a single grouped icon toolbar; file and track actions in the app bar;
  a full-height capture sidebar; Lucide icons under `assets/icons` embedded with
  `#load` and tinted per theme in `src/ui_icons.odin`; each icon imbuf keeps its
  own GPU texture (`BK_imbuf_set_stream`, patch 0002) so a preview/scrub atlas
  reset cannot corrupt the UI; shared constants in
  `src/ui_style.odin`; render goldens regenerated. Validation: tier 0 (812
  tests), `render` 0 % delta on all five scenes, `shot` cpu 3.328 s (−20.5 %) and
  p95 78.6 ms (−17.0 %), `player` cpu 1.016 s (−38.7 %), 59.43 fps, 0 drops.
- Done (2026-12-04): the transport clock shows the playhead frame number
  beside the time (`time_frame_short`/`editor_frame_rate`, rate from the layer
  at the playhead), and a scrub decode superseded mid-drag is still delivered
  with the frame it actually decoded (`mark_cached_ready` on supersede in all
  three delivery paths; `ready_at` describes the shown frame; the bench accepts
  a one-frame decoder overshoot). Goldens regenerated. Validation:
  `odin test src/scrub` 25 tests; `check.ps1 -Only
  "scrub,render,commands,ui,shot"` PASS; `scrub` bench PASS (drag p95 −1.8 %,
  seek median −17.4 %, first seek −65.7 %); `shot` bench PASS (p95 −17.2 %,
  cpu +7.1 %). Handoff: `affected.ps1` ran before the first edit; orientation
  and the scrub unit-test pass ran in subagents, the affected rows and
  benches in the root.
- Done (2026-12-05): a timeline click and release now show the same frame. The
  player seek keeps the frame containing the target (a frame is skipped only
  when it ends at or before the target), a paused selection presents the frame
  containing the clock (not the nearest boundary) once and drops the prefetch
  behind it instead of advancing one frame per update, `player_show` seeks
  unless the presented frame contains the target, and the scrub settle requires
  the presented frame to contain the release time. The `shot` row probes the
  second half of a frame and gates the released frame against the overlay's
  frame (`release_frame_delta` reports the offset in frames). The paused
  selection is the reproduced defect:
  `test_seek_keeps_the_frame_containing_the_target` presents the neighbour
  without the containment preference and the containing frame with it;
  `test_paused_selection_does_not_advance_through_prefetch` fails without the
  keep-presented branch and passes with it. Validation:
  tier 0 (885 tests); `quick.ps1` PASS (shot on the 320x180 fixture,
  `release_frame_delta=-0.75`); the user's 15.5 s 1080p60 capture project
  (`capture-20261204-041842-237.capodin.json`, frames 650-660) PASS with
  `release_frame_delta=-0.75`; `check.ps1 -Only shot` PASS on the 1080p60
  fixture; `shot` bench PASS (p95 −17.1 %, cpu −3.7 %, drag_accepted 60; one
  earlier repeat set flagged drag_accepted=57, which the rerun showed as
  noise); the `player` and `player-cut` benches were skipped on the locked
  desktop. `shot-zoom` fails in this environment at HEAD as well
  (`scrub_zoom_draws=0`), so it is not caused by this change. Handoff:
  orientation and all edits ran in the root; `affected.ps1` ran after the first
  unit-test edit, not before it. The earlier `release_frame_delta=0` gate
  compared truncated frame indices, which aliases at frame boundaries; it now
  compares the frame intervals.
- Done (2026-12-06): holding an arrow key no longer drops most preview frames.
  `playback_engine.show` presents the queued frame covering the step target and
  keeps the frames after it, and a paused selection keeps its prefetch instead
  of draining it (`model.playback_select` selects nothing while the presented
  frame covers the clock), so each repeat decodes one frame instead of seeking
  to a keyframe. `test_held_frame_step_presents_the_prefetched_frames` fails
  with 9 extra seeks before the change and passes with zero after. Validation:
  tier 0 (920 tests, both vet lanes); `player-engine` PASS (frames=40,
  presents=40, drops=0, seeks=0); `shot` PASS (release_frame_delta=-0.75,
  drag p95 106.0 ms, cpu 4.08 s). The realtime `player` bench was not run: it
  measures playback, and this change only touches the paused path. Handoff:
  `affected.ps1` ran before the first edit; orientation, edits and validation
  ran in the root.
- Done (2026-12-06): the held-arrow fix above left the decode worker parked.
  After a step presented a prefetched frame, the worker slept on `!playing &&
  !seek_pending`, the four-frame prefetch drained, and the next repeat seeked to
  a keyframe, cleared the queue and invalidated the in-flight decode; under a
  held key the repeats starved the decoder. The worker now parks only for a
  pending request, a full prefetch, a finished source or no open reader
  (`pump_waiting_locked`), so a paused player keeps refilling. `player-seek`
  now holds the step action every 33 ms over the real decoder
  (`probe_held_steps`): with the old wait condition 30 forward repeats gave 8
  late frames and 12 seeks on the 1080p60 fixture (a six-repeat stall with
  drops=2) and 8 seeks on the 320x180 fixture; with the fix late=0 seeks=0 on
  both (three runs on tiny). `test_paused_worker_refills_the_prefetch` fails on
  the old wait condition. `request_seek_locked` now counts its seek in
  `stat_seeks` (the follow path no longer double counts), which is what lets
  the row gate the seek storm. A backward hold was still seek-bound at that
  point; the next entry fixes it. Validation:
  tier 0 (921 tests, both vet lanes); `player-engine`, `player`, `player-cut`,
  `player-multi`, `player-zoom` and `player-seek` PASS; bench PASS for
  `player`, `player-cut` and `player-seek` (player drop_pct=0,
  fps_ratio=98.9). Handoff: orientation ran in two odin-explore sessions;
  `affected.ps1` ran before the first edit; edits and validation ran in the
  root.
- Done (2026-12-06): a held Left cursor now shows every frame it steps through.
  A backward step is a seek (the decoder cannot run in reverse), so repeats
  raced the seek, bumped the generation and discarded every decoded result; the
  probe measured 18 stale steps and 18 seeks over 20 repeats on the 1080p60
  fixture. A backward step now seeks a two-frame window behind the target, the
  queue keeps the frames on both sides of the presented one
  (`player_state.take_at`, used by `present_queued_locked` and by paused
  selection), and a repeat waits while its seek is pending
  (`editor_state.step_blocked`). The `player-seek` probe gates the backward
  hold: stale=0 and settled, with 5-7 seeks over 20 repeats; removing the wait
  brings back 18 stale steps and 18 seeks, and removing the window makes
  `test_backward_step_walks_the_rewind_window` need a seek per frame.
  Validation: tier 0 (924 tests, both vet lanes); all ten affected rows PASS;
  bench PASS for `player`, `player-cut`, `player-seek` and `shot` (player
  drop_pct=0, shot p95 -18.5 %, cpu -4.1 %). Handoff: this round reused the
  two odin-explore reports from the forward round; `affected.ps1` ran after the
  first edits, before validation; edits and validation ran in the root.
- Done (2026-12-06): a held Left now behaves like a backward drag. The step
  path waited out each player seek (5-11 of 20 repeats blocked at 1080p60), so
  the cursor stuttered and the preview froze between short bursts. A backward
  repeat now drives the scrub session (`editor_step_hold`): the playhead moves
  immediately, the scrub worker coalesces the latest target and keeps its warm
  reader and texture cache, so the overlay keeps drawing frames as they
  finish. `Scrub_Session` ends the hold after `STEP_HOLD_IDLE` once the target
  frame is exact, and the existing release settle hands that exact frame back
  to the player; a forward step or play takes the session over. `player-seek`
  now counts playhead moves and distinct shown frames: backward moves=20/20
  with 20 updates on 320x180 and 19 on 1080p60, settled (the reported stale
  count is preview lag behind the cursor, as in a drag). Validation: tier 0
  (925 tests, both vet lanes); `shot`, `render`, `commands`, `ui`,
  `player-engine`, `player`, `player-cut`, `player-multi`, `player-zoom`,
  `player-seek`, `av-sync`, `av-sync-cut` and `rate` PASS; bench PASS for
  `shot`, `player`, `player-cut` and `player-seek` (player drop_pct=0, shot p95
  -20.1 %, backward moves=20 with 19 updates and 0 player seeks).
  Handoff: orientation ran in two odin-explore sessions; `affected.ps1` ran
  before the first edit; edits and validation ran in the root. The windowed
  rows were rerun with a local, reverted override of `Test-DesktopLocked`,
  which reports a resident `LockApp` as locked while the input desktop is
  `Default`.
- Done (2026-12-06): the preview GPU picker moved from the capture sidebar into
  the preview title row beside Preview quality, and an Export panel sits below
  Capture with Resolution (Source/720p/1080p/4K), Frame rate
  (Source/15/30/60) and Quality (Potato/Web/Social/Maximum) selectors. The GPU
  list is "Auto" plus the enumerated hardware adapter names; a selection is
  persisted by name while legacy `auto`/`integrated`/`discrete` values still
  resolve, and an explicit request that no longer matches an adapter fails
  startup with the available names instead of silently using another GPU. The
  adapter list is owned for the process lifetime and released before MF
  shutdown. Export options persist in settings, resolve on the UI thread when a
  job starts (`export.child_options_from_settings`) and reach the child as
  `--export-height/--export-fps/--export-fps-d/--export-bpp`; an explicit bpp
  wins over the quality preset, and the child derives the output width from the
  program aspect (`export.output_size_for_height`). Validation: tier 0 (945
  tests, both vet lanes); package tests render 53, export 60, cli 16, settings
  1; the ten affected app rows PASS (`export-gpu` frames=60, rmse=0.049,
  audio_db=-24.12; `export-parity` parity_rmse=0.049, zoom_parity_rmse=0.04;
  `export-zoom` rmse=0.043; `export-ui` export_bytes=130447; `lifecycle`
  cycles=4, live_leaks=0; `render` deltas 0 after the deliberate golden
  update). The review found no Critical/High issues; its four Medium findings
  (explicit-adapter contract, decision logic out of `export_job`, ui-row
  coverage, fps rational) were fixed. Follow-ups: duplicate adapter names
  resolve to the first; no end-to-end row for a non-source export height; the
  quality bpp values are estimates until measured on real content; the panel
  does not apply to the Render frame still. Handoff: orientation ran in an
  odin-explore session, edits in three odin-implementer slices plus two
  review-fix rounds, verification in odin-verify and review in odin-reviewer;
  `affected.ps1` ran after the change set was complete, before final
  validation.
- Done (2026-12-06): the native title bar and window border follow the app theme
  (`DwmSetWindowAttribute` immersive dark mode plus border color in
  `src/diagnostics.odin`, re-applied by `toggle_theme`), and the export control
  moved from the header into the Export panel as a wide bottom button. While an
  export runs the button is hidden and a `progress` node shows the matching
  fill and percent text; the button is not clickable then (`on_click` guard;
  the Ctrl+E command still cancels). Validation: tier 0 (945 tests); affected
  rows PASS (`smoke`, `shot`, `commands`, `lifecycle`, `ui`, `export-ui`) and
  `render` after regenerating the six goldens for the layout change;
  `export-ui` `progress_shown=1`, `still_running=1`, `cancel_finished=1`;
  `shot` bench PASS (p95 85.6 ms, −9.6 %; cpu 4.719 s, +12.7 %). Handoff:
  orientation ran in two odin-explore sessions; `affected.ps1` ran before the
  first edit.
- Remaining: horizontal scroll/zoom affordances for long timelines, a committed
  light-theme golden (the icon re-tint was verified with a throwaway offscreen
  render), and focus/hit-test polish.

### 7. Performance and regression loop (standing)

Done: the tiered loop, the `SUITE_ENABLED` suite host, the generated aggregate,
`src/runplan` and the `scripts/affected.ps1` mapping.

Remaining:

- A committed capture-like benchmark fixture and a multi-track preview benchmark
  (the `player-multi` correctness row exists; its fixture is 320x180).
- Presented-frame latency, `-Quick` and A/B interleave, and the separate app/suite
  split.
- Player acceptance robustness: the 60 s `drops=0` bar failed twice on run-to-run
  noise before a clean pass. Allow a small drop budget (for example one dropped
  frame) or run the acceptance twice and take the better result.
- Done: the stale `benchmarks/baseline-default.json` entries are retired or
  re-saved. `scrub-ffmpeg/bench` was removed; `export`, `export-cut`,
  `player-cut`, `av-sync-cut`, `player-engine` and `scrub-engine` were re-saved
  from one measured run against the current fixtures after `gpu_draws` and the
  audio timing floors were classified. The affected set compares green.

### 8. Packaging and docs

- Package `cap-studio.exe` with the FFmpeg DLLs, licences and a short README.
- Keep `docs/architecture.md`, `editor.md`, `capture.md` and `performance.md`
  current; reframe `docs/rust-parity.md` as reference notes.
- Document the local-only scope.

## Risks / open questions

- **Licence decision.** BUI is GPL-3.0; if the product must be closed source,
  switch to ImGui (MIT) or a custom UI before building more BUI-specific code.
- **BUI patch upkeep.** The delta is one tracked patch in `patches/bui` applied
  by `build.ps1` to a throwaway worktree; it touches `gpu/include/GPU_raster.h`,
  `gpu/intern/gpu_device.*`, `gpu/intern/gpu_d3d11.*`, `gpu/intern/gpu_d3d12.c`
  and `gpu/intern/gpu_raster.c`. Keep it there and send it upstream; a future
  BUI bump must re-apply or replace it. The lib cache key includes the patch
  hash, so a stale patched build cannot be reused by accident.
- **Dawn import if WebGPU returns.** Shared NT handles require a keyed mutex on
  D3D11; Dawn's D3D12 path goes through D3D11on12. Validate with a spike before
  committing; wgpu-native needs an import patch.
- **Device-lost recovery.** The failure policy allows a bounded recovery for a
  transient device loss; today the player reports a fatal preview error instead.
  Recreating BUI's device, the MF device manager, the slot textures and the
  reader at the current position is the next resilience item. A transient
  failure must never latch into a software mode.
- **Schema migration.** v1 projects are a flat clip list; the v2 loader must
  migrate deterministically and never destroy the original file.
- **Multi-track playback.** Two visible video tracks need a bounded decoder
  pool and a compositor without regressing the single-track scrub path.
- **Cursor data.** Capture burns the cursor in; zoom needs timestamped cursor
  events carried through edits. That capture slice is a prerequisite.
- **Export architecture (superseded 2026-12-03).** Item 4.5 moves video
  compositing and effects to one GPU render core; the FFmpeg video filter graph
  is transitional and keeps its fast path until Slice E. The risks are the
  zero-copy texture→hardware-encoder handoff and GPU CI availability; spike
  Slice A before committing. There is no CPU/software fallback.

## Commands

```powershell
cd experiments/odin-studio

# cheapest checks for the changed files; run this first
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/affected.ps1

# every pure suite in one build, without the launcher
odin test tools/test-all -all-packages
```

## References

- `README.md` — features, build, headless checks, user-facing limits.
- `docs/testing.md` — tiers, registry, gates, isolation, build modes, fixtures.
- `docs/architecture.md` — capture/editor/export architecture and design
  rationale.
- `docs/editor.md` — timeline, project, export, tests.
- `docs/capture.md` — display/window/area/cursor/encoder design.
- `docs/performance.md` — scrub, player and export probes, caveats.
- `docs/mf-interop.md` — MF COM/DXVA reference and staging readback.
- `docs/mf-baseline.md` — FFmpeg restart decomposition.
- `docs/ffmpeg-warm-baseline.md` — alternative in-process libav probe.
- `docs/rust-parity.md` — reference comparison; not a backlog.
