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
- **Next: item 4.6 (one frame contract for preview, exact scrub and export).**
- Done so far: items 0-3, 1.5, 1.75 and 1.6, the export render plan (item 4),
  and the UI polish passes. Preview and export now share one GPU render core:
  preview presents one composed BUI quad and export runs a separate
  dGPU-pinned process that renders the same plan, converts to NV12, encodes
  H.264/AAC and stages an MP4 with cancel/progress. Cursor samples, zoom
  regions, multi-track audio and clip effects are in the project and render in
  both contexts. Frozen numbers live in
  [`docs/performance.md`](docs/performance.md). `player-zoom` is the windowed
  draw-path gate; run it on an active desktop.

### Performance

Frozen scrub, player and export measurements live in
[`docs/performance.md`](docs/performance.md); `scripts/bench.ps1` is the
regression loop. The MF path is the only preview and scrub path; FFmpeg serves
export audio, thumbnails and diagnostics, never a preview fallback. The 60 s
preview run holds 59.97 fps at 1280×720 with zero drops; the decoder→slot GPU
copy is sub-millisecond; the GPU encode spike reached 692 fps at 1080p60 and
490 fps at 4K60 with zero video readback.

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
  and export runs to the longest visible media track with black/silence
  underneath an upper layer that outlasts the program.
- No transition or camera rendering. Cursor samples and clicks are recorded
  beside a recording and stored per project source. Zoom regions persist,
  `scene` resolves the cursor-followed `{scale, centre, viewport}`, the zoom lane
  creates and edits regions, and preview draws the resolved crop as one GPU
  source-rect blit; export applies the same crop through the GPU render core.
  Transitions have no model at all.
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

The player samples MF's single-slice BGRA8 slot texture in place through the
BUI host-device/texture patch; no preview CPU readback remains. The only copy
left is decoder→slot `VideoProcessorBlt`, and RGB32 stays (the NV12 Blt
measured slower on the UHD 630). Follow-ups: the source-changing cut still
stages one ARGB handoff frame, and the scrub path recreates its video-processor
output view per frame instead of pooling stable views. Numbers:
[`docs/performance.md`](docs/performance.md).

### 1. Multi-track timeline model (done)

`model.Timeline` is an ordered media/audio track list with per-track clip lists,
flags and gain; `scene.frame_at` returns visible layers bottom-to-top and
`audio_at` mixes the program plus unmuted audio tracks. Project schema v4 stores
tracks, zoom regions and effects (v1-v3 migrate on load), and undo snapshots
every track. Preview composites through the bounded `src/composite` pool;
`player-multi` gates it. A 1080p two-layer benchmark fixture is still open.

### 1.75 Compositor audit follow-up (done)

The item-1 compositor's audit defects are fixed: per-slot generations, UI-thread
texture retirement, one program selector, idle release, bounded retry, and a
draw plan that skips covered layers and probes each layer once.
`composite-pool` (windowless, real decoders) and `lifecycle-multi` gate what
`player-multi` cannot see, and `player-multi` now gates decoding
(`composite_reads_per_frame`), not redraws. Lesson kept: apply an audit in the
same change set as its feature. Remaining: one unlocked-desktop pass of the
windowed player rows.

### 1.5 Iteration foundations (done)

Pure `editor_core`, one track-mutation API in `src/model/timeline.odin`, an
explicit program track for `scene.audio_at`, benchmark hygiene with absolute
floors, one multi-track end-to-end row and concurrent-agent iteration
(`CAP_TEST_DIR`/`CAP_BUILD_DIR`). Item 2 no longer needs a package-main-wide
edit.

### 1.6 Testability boundary (done)

Goal: every decision that is not an adapter runs in a package with `@(test)`,
and the document plus its edit composition can be driven end to end without
BUI. `package main` is still large with no `@(test)` procs, so the order of
edit/transport/draw operations is covered only by the BUI-linked `.App` rows.

- Slice A: `composite.draw_plan` owns the opaque-layer draw list, and
  `render_check.evaluate` owns the golden tolerance and pass rule.
- Slice B: `editor_state.Tick_Plan` carries the resolved clip span;
  `duration_decision` owns the adopt/error/wait rule; `src/capture_geometry`
  owns the area-selection geometry.
- Slice C: `src/editor_document` owns the timeline, selection, playhead/zoom,
  dirty state and both history stacks over a `Ports` table. `Editor` embeds it
  and the edit files are adapters. A tier-0 sequence drives edits, undo/redo and
  export planning, and the headless `edit` row drives the same package.
- Slice D: `history` snapshots the whole document through alias-safe
  `timeline_copy`; embedded audio is `Audio_State {Unknown, Present, Absent}`;
  `model.timeline_validate` rejects a corrupt file or document on load and save
  instead of clamping.

`scene.draw_spec` is the one derivation of a draw at an output time: the frame
layers, the resolved zoom view, the crop gated once by the active-zoom threshold
and the target sizes. Preview, export, the parity harness, the scrub overlay and
the export-zoom check consume it, and `render.build` takes the spec instead of
re-deriving it, so an effect is a pure function of metadata and time. Parity is a
tier-0 boundary test in `src/scene/draw_test.odin` and `src/render/render_test.odin`.
The windowed `player*` rows re-ran green on an active desktop.

### 2. Video-track editing (done)

Track/clip mutations live in `src/model`, guards and clamps in `editor_core`,
and multi-lane layout/hit-test/snap/drag sessions in `editor_state`; the app
draws every lane and edits the active media lane, with unit tests plus the
`commands` row driving real clip and header drags. Remaining polish: gain is a
preset cycle instead of a slider, and a lane below a covering one must be hidden
or reordered to be seen.

### 3. Cursor-follow zoom

Cursor samples and clicks are captured beside the recording and stored per
source (`src/cursor`, sidecar `*.cursor.json`), migrated into projects and
deep-copied through edits. `src/scene/zoom.odin` generates Cap-style auto
regions, and `zoom_timeline_build`/`zoom_at` resolve the cursor cluster into
`{scale, centre, viewport}` with a damped glide or instant snap. The zoom lane
creates, drags, cycles the amount and toggles instant regions; preview draws one
source-rect blit of the composed picture, and export applies the same crop
through the render core (item 4.5). Remaining: no manual anchor picking, and
auto-generation is a library capability not yet wired to a button. Gates:
`composite-pool` resolves the fixture zoom, `multi-track` round-trips cursor data
and regions, `commands` drives the edits, `player-zoom` gates the windowed draw.

### 4. Export polish

The render plan is built from `scene` (program track, upper layers, zoom) and
audio is mixed from the track plan (per-track gain/mute, gaps as silence);
quality presets are ours and progress/cancel stay. Slices A-C landed the
straight-cut FFmpeg graph on the render plan with the audio mix, upper media
layers with a covered-layer skip and padded base, and zoom on the composed
picture. The FFmpeg video graph and its CPU rows are retired in 4.5/E1; the
audio mix survives. FFmpeg cannot resize a crop mid-stream (it truncates), which
is why zoom moved to the GPU core.

Open audio follow-ups: unify `audio_graph` and export's re-implemented
`aformat`/`atempo`/`volume`/delay into one `clip_chain`; reuse an already-open
input when tracks share a source; give the fixture a leading silent clip and a
second clip at a non-zero start so `audio_db` can catch misplaced clips; the mix
has no limiter, matching preview.

### 4.5 GPU render core and one video pipeline (done)

Decision (2026-12-03): **GPU is a requirement.** Preview, scrub, the UI raster,
export and capture run on hardware; there is no CPU/software fallback. A missing
device, decoder or encoder is an actionable error. Export is performance-first:
no software video renderer, no automatic software decode and no x264 in the
product path. Audio decode/mix/encode and container muxing are the only CPU
work; video pixels never leave the GPU. This supersedes the earlier "export may
use software encoders" allowance in `AGENTS.md` for the product export path
(thumbnails, probes and diagnostics may still use software).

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
and destination, never in effect identity. Evidence (2026-12-03): OBS,
Resolve/Fusion, Nuke, Unreal, Blender EEVEE and After Effects all run one effect
graph/engine in two contexts; preview differs in resolution/sampling/proxy, and
a split executor is temporary and labelled. A permanent pair of effect
implementations always drifts.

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

All slices (A-F) are done; item 4.6 is next.

Slices:

- **A — encode spike (done).** `tools/encode-spike` (hardware-only, DXGI
  samples) measured 1080p60 1800 frames in 2.60 s (692 fps) and 4K60 in 0.61 s
  (490 fps) with zero CPU video readback, plus an H.264 round trip. The NVIDIA
  H.264 MFT fails `ActivateObject` with `E_UNEXPECTED` on this Optimus laptop;
  the Microsoft AVC DX12 HMFT is the usable hardware encoder, and the floor
  registers no software H.264 MFT. NVENC-encoded HEVC fails `mf.open`
  (`0xC00D5212`), so HEVC import is a hard error. SinkWriter is the measured
  path; driving the MFT directly still needs `ICodecAPI` rate control. Numbers:
  [`docs/performance.md`](docs/performance.md#gpu-encode-spike-2026-12-03).
- **B — render core (done).** `src/render` is the pure plan (pass graph, opaque
  start, zoom as one crop pass, adapter ranking, pool budget, BT.709 reference)
  and `src/render_gpu` is the D3D11 executor (shared `mf` device, hardware-only,
  VS/PS 5.0, pooled BGRA8 targets, passes on the shared immediate context under
  one mutex). The windowless `render-core` row fails without an adapter and
  compares three goldens.
- **C — preview host and GPU setting (done).** `player.odin` builds one
  `render.Source` per scene layer, renders the composed target once and presents
  it as one BUI quad; the per-layer draw/zoom helpers, the ARGB fallback and
  `composite.Draw`/`draw_plan` are gone, so a composition failure draws black
  instead of masking a missing layer. Metrics keep their names plus
  `composite_draws`/`composed_frames`/`composed_fallbacks`. The persisted
  Preview GPU setting resolves before `mf.init_device` at process start;
  `CAP_MF_ADAPTER` still wins. Open follow-ups: move source-selection/sizing
  policy out of `package main` into a tested helper and share adapter resolution
  (M1/M4); composed sources are assumed opaque, which breaks for a future alpha
  overlay (M2); the error string from `render_gpu.open` is not freed on the
  failure latch (L3).
- **D — export host (done).** A separate process pins the dGPU, steps frames
  deterministically, renders offscreen through the render core, converts to
  NV12, feeds a hardware H.264 MFT and AAC through `src/mf/writer.odin`, and
  stages `<output>.partial.mp4` with cancel/progress and rename.
  - D1: `src/export/step.odin` owns the frame grid; `src/export_gpu` owns the
    host and the windowless `export-gpu` row. `NV12_RING` is 32 and
    `writer_wait_video` keeps the encoder below `NV12_QUEUE_LIMIT` (24) by
    polling SinkWriter stats: without it the unbounded encoder queue overwrote
    ring textures (frames exported ~5 s ahead, then a frozen tail). Global
    SinkWriter throttling is not the fix (it serialized audio).
  - D2: FFmpeg renders the audio mix as 48 kHz s16le PCM; `audio_feed` splits
    pipe chunks into whole sample frames and stamps PTS from the cumulative
    sample count; the child is killed on cancel/failure and a silent timeline
    writes no audio stream.
  - D3: the worker saves a timeline snapshot and spawns `--export-gpu-child`,
    parsing `progress` lines into `Render_Control`; cancel writes a byte, kills
    after 10 s and removes temp/staging files. The child is separate because
    preview already owns a D3D11 device on the display adapter. `export-ui` is
    a `.Hardware` row over this path.
  - D4: `export-parity` decodes the encoded output and compares it with a
    preview-policy render at the same output time (same plan, shaders and layer
    times), gating parity and zoom parity RMSE.
  - Follow-ups: a no-output stall watchdog; throttled progress on a separate
    stderr pipe; move the child protocol constants out of `src/export` so
    `src/cli` stops importing the export engine.
- **E — migrate zoom (done).** E1 made `export-zoom` a `.Hardware`/`.App` row on
  the multi-track project and retired the FFmpeg video graph,
  `src/export/zoom.odin`, the CPU render path and its rows; the pad/cover
  decisions stay covered by tier-0 plan tests. E2 added `--render-frame
  <project> <png> <seconds>` and the UI "Render frame" action (Ctrl+Shift+E):
  it snaps down to the frame grid, shares
  `prepare_plan`/`prepare_output`/`render_output_frame` with the export host,
  writes a PNG through `vendor:stb/image` and renames `<output>.partial.png`;
  the child protocol gained an `output_kind`. Follow-ups: a `src/png` package
  so the PNG writer can leave `export_gpu`; a multi-track export-ui fixture for
  frame-at-zoom/upper-layer; the packed-clip model has no gaps, so the
  zero-layer fill needs a gap-capable fixture; the cancel watcher is
  process-only.
- **F1 (done): effect library and grade.** `src/effect` is the versioned library
  (`Id`/`Ref`/`Params`, capability matrix, name round-trip, version-gated
  resolve, per-effect normalization). A clip carries one `effect.Ref`; project
  v4 writes `effects` (unknown name/version, multiple entries or too many params
  are load problems). `scene.frame_at` copies it onto the layer, `render.build`
  onto the pass, `render.validate` rejects unsupported effects, and `render_gpu`
  compiles one pixel shader per capability and packs params into the constant
  buffer. Preview and export run the same pass; `render-core` gates the grade
  golden.
- **F2 (done): transitions and camera.** A transition is two inputs mixed by
  output time; a camera is a transform on the composed target. Both reuse the
  effect library's ids/versions, with UI and project editing for the
  parameters. `Crossfade` is owned by the incoming clip (duration param); the
  outgoing frame is projected at the previous clip's clamped out point. `Camera`
  is a per-clip zoom start/end plus centre, folded into the existing crop
  transform so there is one resample. Project version 5 writes optional
  `transition`/`camera` objects per clip (v4 files load inactive). `render` adds
  a two-input `Mix` pass with explicit `from_source` pairing, four targets and a
  computed pass budget. `render_gpu` executes it with a second SRV and a mix
  shader; `Layer_Sources{primary, from}` is the host contract, and adopted
  decoder textures are marked opaque because MF RGB32 leaves alpha 0. Export
  and parity decode both sides; the `export-parity-transition`,
  `render-core` crossfade and `player-transition` rows cover the chain.
  - **F2f2 (preview transition source).** At a prepared cut the player copies
    the presented outgoing frame once into a retained GPU texture
    (`render_gpu.Capture`); `src/preview_transition` owns the capture identity
    (clip/track/source/from source), the crossfade window and the
    mixed/missing counters. Known limit: a transition entered by seek or
    mid-window playback has no capture, so it draws the incoming side only and
    counts `transition_missing` instead of mixing a stale frame. The
    `player-transition` row covers the real mix but needs an active desktop.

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

From the 2026-12-05 architecture review. Done: autosave defers while an edit
session is open (`job.autosave_due` takes `editor_editing`); `editor_load_recording`
probes before `editor_unload`; the `-SkipBuild` fingerprint covers embedded
`assets/*.svg`; export decodes from `render.opaque_index`, so covered layers are
never decoded.

- Done: the program/anchor track rule is one `scene.program_track` (the first
  visible media track with clips) for preview, exact scrub, audio mapping and
  export; selection no longer changes the rendered frame or zoom anchor.
  `active_clip` is the program clip only, a program-identity change pauses the
  transport and re-derives it, the tick resolves the program track once, and
  `active_source` stays the selected source.
- Done: exact scrub draws the composed frame through the same draw spec and
  render plan as preview, with the scrub-decoded texture as the program source:
  `player_publish_composite` publishes covers at `editor.scrub_time` and
  `shot-composite` gates `scrub_layers>=2` (drawn layers),
  `scrub_composed_frames>=1`, `scrub_composite_draws>=1`,
  `scrub_effect_draws>=1`, `scrub_program_draws>=1`,
  `scrub_program_effect_draws>=1`, `scrub_program_override>=1` and
  `scrub_fallbacks=0`.
- Done: export composites at the first drawn layer's decoded resolution and
  writes the exact output size in one final pass (`render.composite_anchor`),
  and the parity host consumes the same rule instead of mirroring the old
  output-size intermediate. `export-parity-mixed` runs a 320x180 program with a
  1080p upper layer and pins the native canvas (`out_w=320;out_w>=320;out_h=180;
  out_h>=180`, parity_rmse 0.054); `player-mixed` plays the same project
  (layers=2, resize_reopens=0), and the pure
  `test_each_slot_sizes_from_its_own_cover` proves each composite slot sizes
  from its own cover.
- Done: export readers are bounded by concurrent frame demand. `src/export`
  owns the pure LRU table (`READER_POOL_MAX = 2 * model.MAX_MEDIA_TRACKS`) and
  `src/export_gpu` maps its slots onto Media Foundation readers, trimming
  outside a two-frame warm window and evicting the least recently used idle
  reader before opening. The export rows gate `reader_evictions=0` and report
  `peak_readers`/`reader_opens`/`reader_evictions`/`reader_cap`; the tiny fixture
  measured peak 1 (peak 2 with a transition), and a longer multi-source project
  peaks at its per-frame layer demand, not its source count.
- Done: composite slot textures are pinned while the UI samples them.
  `layer()` returns a pin, `unpin` releases it, the worker never writes a
  pinned texture, pinned retires wait in a held list, exhaustion is reported,
  and shutdown with a stale pin leaks loudly instead of deadlocking.
- Done: handle gate. `src/bui` binds `BK_image_poll`/`BK_image_stats` and the
  `lifecycle` row polls the cache after every unload (`lifecycle_reap`,
  `image_entries`/`image_bytes` both 0). `lifecycle_handles_settled` waits for
  the decode worker to be idle and the handle count to hold for 250 ms (3 s
  deadline); the row samples 8 cycles and reports `handle_cycle_N`,
  `handle_step_N`, `handle_steady` and `handle_min_step`, gating
  `handle_min_step=0` (plus `live_leaks=0`). The local Odin core carries the
  upstream `hThread` close patch; drop it when the toolchain is upgraded. Before
  the patch the minimum 4-cycle step was always positive (2/3/1, 1/4/1, 1/3/3);
  after it, three 8-cycle runs had steps 167/4/2/0/2/0/0, 1/2/0/2/1/0/0 and
  2/0/0/0/2/0/0, all minimum 0. A per-open leak raises every step, while the
  one-time lazy initialization raises only one, so the minimum-step gate is
  tight without a loose total-delta gate. Four cycles were flaky on the first
  run after a build (steps 2/2/2), hence 8.

### 4.7 Streaming media graph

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

Done: 1. Keyframe index. `src/mf/keyframe` owns the bounded sync-sample table
(GOP spans, same-GOP forward reads, retention keep); the MF reader records clean
points and the first sample after a seek, skips a forward seek inside a known
GOP and keeps a retained span when the target's GOP keyframe is inside it. The
retention rule is a strict superset of the old frame tolerance, so the index can
only add keeps. 18 pure tests; tier 0 1077 tests pass; the decode and scrub rows
pass. The scrub row is a forward drag (`seeks=0`, `retained=0`), so the
retention change is proven by the property test rather than observed at runtime.

- 4.7.2 scrub prefetch: `src/scrub` prefetches only forward past the request (CPU
  and texture paths), keeps a session that already delivered a frame at EOF or a
  size change, drains its release queue under the mutex in batches, and reports
  the live cache peak, misses beyond a one-frame tolerance and the UI block
  time. Measured on the perf row: `scrub_misses=0`, `cache_peak_bytes=70041600`,
  `ui_block_max_ms=0.021`; the default-scale bench is p95 6.761 ms (-10.0%),
  p99 7.482 ms (-16.5%) and first seek 32.98 ms (-69.6%) against the baseline.

- 4.7.3 frame budget and context owner: `src/frame_budget` is one shared
  reservation ledger with priority caps. Owners reserve for memory they hold
  and release when it is destroyed; Program commits over budget, lower classes
  are denied without mutation, and the ledger never evicts for another owner.
  `Shared` is mutex-guarded and created once at process start. The app passes it
  to `playback_engine` (per player-slot texture, Program), `composite` (per
  follower texture, Composite; denial is reported as exhaustion), `scrub` (per
  cached frame, Scrub; queued textures stay counted until `drain_release`), and
  the export host (per reader, Export). `scrub` evicts its own LRU on denial.
  `src/mf/context_owner` orders immediate-context turns (Program first, bounded
  aging, FIFO tickets, holder never preempted); threads declare Program,
  Composite, Scrub or Export at entry, and an undeclared thread runs at the
  lowest class. `mf` exposes per-class waits, grants and worst wait, reset per
  row with monotonic ticks. Admission retries once after draining a queued
  eviction instead of dropping the decoded frame. Measured: scrub row
  `budget_bytes=66355200` of `budget_limit=301989888`, `budget_denied=0`;
  decode row `budget_scrub_bytes=22118400`, `budget_total_bytes=22118400`;
  composite-pool `ctx_program_wait_max_ms=0`. Default-scale bench scrub p50
  4.593 ms (-3.6%), p95 6.385 ms (-15.0%), p99 7.504 ms (-16.3%), first seek
  36.687 ms (-66.2%); tier 0 1116 tests pass.

- 4.7.4 multi-layer scrub: `scene.visible_start` is the one opaque rule shared by
  `render` and `composite`; `composite.scrub_order` ranks the topmost drawable
  layer first (it always gets a slot) then nearest-to-program, reports layers
  that got no slot, and the pump steps slots in rank order (playback keeps its
  topmost-first order). `cancels` counts only a completed read discarded by a
  retarget, and the program/scrub layer is outside the follower pool. Followers
  reserve from the same `frame_budget` as the scrub cache. `shot-composite`
  resets composite stats at scrub begin and gates `scrub_missing_layers=0` with
  `cancels <= steps`; measured serves 27, cancels 17, budget 460800, fallbacks 0.
  The scrub bench is p95 6.740 ms (-10.3%), p99 7.478 ms (-16.6%), first seek
  31.251 ms (-71.2%); tier 0 1126 tests pass. Open: the fixture is 320x180, so
  1080p multi-layer scrub VRAM behavior is unproven; the missing-layer gate is
  the guard.

- 4.7.5 same-GOP idle-forward retain prefetch: `media.Source` gained optional
  `gop_end` and `retain_forward` ports (nil = unsupported); `mf.retain_forward`
  decodes forward without seeking or blitting and retains through a new
  `Retain_Class.Prefetch` that forces `window.Kind.Prefetch` (so `evict_for` can
  only reclaim prefetch slots and a rejection never touches
  `retention_failures`, which now counts only `.Fill`). It stops at the known
  GOP boundary and checks cancellation before every read.
  `scrub.idle_retain_forward` wires the existing `idle_forward_frames` policy
  into both deliver loops for forward requests only. Tier 0 1149 tests; the 10
  affected rows pass; scrub bench p95 1.580 ms (-79.0%), p50 0.009 ms, first seek
  30.508 ms (-71.9%), misses 0, retention_failures 0. Drag p99 12.611 ms (+40.7%)
  and max 15.789 ms (+55.9%) are against a baseline from other hardware, so they
  are not a regression claim; the tail could be the one extra decode before
  cancellation. Open: the keyframe index has no GOP end on a first pass (no probe
  at open), so the path is a no-op until the index is warmed;
  `read_forward_sample` is a third copy of the MF read loop; a prefetch EOS is not
  servable until a seek; the pending frame at the prefetch start is not retained;
  a flush-time rejection is bounded but unobserved.

- 4.7.6 first-pass seed for idle forward prefetch: `keyframe.crossed_end` is
  the post-read boundary rule; `read_forward_sample` stops at the request's GOP
  end (captured once per run, not the reader position's span, so a reader parked
  on the boundary keyframe cannot walk into the next GOP) and drops the sample
  that completes an unknown span after recording its keyframe;
  `idle_forward_frames` grants `min(prefetch_limit, budget_frames)` while the
  end is unknown, so the run both retains and learns the span. Pure tests:
  keyframe 19, mf 12, scrub 48; the 7 affected rows pass. Paced `scrub-perf`
  first pass (the only forward row with idle time; the default bench is unpaced,
  so every prefetch is superseded): `retained=60`, `retention_failures=0`,
  `seeks=0`, p95 1.210 ms with `CAP_SCRUB_WINDOW_FRAMES=160` and 1.172 ms at
  auto. No retain serve hit, because the drag never reverses: the retained
  frames only pay off on a reversal. Open: a source whose samples never set a
  clean point never learns the end; a GOP longer than the budget needs several
  idle runs; `crossed_end` is blind when the entry position precedes the first
  recorded keyframe.

- 4.7.7 retention-miss attribution: `keyframe.classify_miss` splits every
  backward retention miss into first-GOP-entry (no frame of the requested GOP
  was ever retained this session), GOP-evicted (retained earlier, frame gone -
  the window may have been cleared by a seek) or unknown-GOP, over a bounded
  FIFO visited-GOP history sized like the keyframe table; a stale index start is
  reported unknown rather than a false first entry. Counters flow mf -> media ->
  scrub -> scrub_bench (`retain_miss_first_gop`, `_gop_evicted`, `_unknown_gop`,
  `_gop_held`, top-level and per class; the three buckets sum to
  `retain_misses`). The forward rows report 0 misses, so the probe is the
  backward `scrub-capture` row: retained 974, serves 137, misses 13 = 9 first +
  4 evicted + 0 unknown, held 0, p95 92.229 ms, p99 183.593 ms. Nine of thirteen
  misses are compulsory GOP-boundary misses, so capacity alone cannot remove
  the tail: backward lookback prefetch is the next lever, with the 4 evicted
  misses left to the capacity decision. Open: the suite report caps parsed
  metrics at 32, so the new counters are absent from the summary text but
  present in the raw row JSON; a GOP whose pushes were all rejected reads as a
  first entry.

- 4.7.8 backward lookback plumbing: `keyframe.previous_gop_span` returns the GOP
  below a target; the pure `scrub.idle_backward_frames` decides the lookback
  budget from the request head, the previous span and a trigger of one GOP.
  `mf.retain_backward` keeps a per-reader `Prefetch_Cursor` (a repeated call
  continues the same span without re-seeking, a new span seeks, a finished span
  is a no-op), decodes [start, end) retaining `.Prefetch` frames from
  `retain_from` on, releases its samples every call and seeks additively through
  `seek_prefetch`, which never calls `retain_keeps_seek` or clears the active
  GOP. `media.Source` gained optional `gop_prev`/`retain_backward` ports with MF
  adapters, and `scrub.idle_retain_backward` runs beside every forward idle call.
  `Reader.scrub_last_ts` decouples the scrub head from the physical position for
  the retention lookup (the seek decision stays position-honest), and
  `prefetch_displaced` forces the next real serve decode to reposition: without
  it a leftover prefetch position that rounded to the request's frame skipped
  the seek and the request hung for 20 s (frame 839). One `scrub-capture` run
  after the fix: 13 retention misses (9 first-GOP + 4 evicted + 0 unknown), 137
  serves, retained 975, `retention_failures=0`, p95 93.472 ms, p99 179.151 ms -
  within noise of 4.7.7, because the unpaced row supersedes every prefetch and
  this hardware flags every decoded sample as a clean point, so the keyframe
  index holds one stamp per frame and `previous_gop_span` cannot anchor a real
  GOP. Regression test: `test_prefetch_displacement_forces_the_next_serve_to_seek`.

- 4.7.9 trustworthy GOP index and paced backward row: `mf` obtains the media
  source's `IMFSeekInfo` and probes exact keyframe boundaries on demand from
  `gop_end`/`gop_prev` (the query at the target names its GOP, the query below
  that keyframe names the previous one), caching one GOP's answer. When the
  service is available the decoder's `CleanPoint` hint is ignored, because some
  drivers mark every output sample clean and collapse each GOP to one frame;
  the first sample after a seek is still recorded. Failure to obtain the
  service is non-fatal and keeps the old hint path. `scrub-capture-paced` is a
  standalone paced backward row with its own baseline key (`tools/bench` no
  longer renames every backward case to `scrub-back`), and
  `CAP_SCRUB_LOOKBACK_FRAMES` exposes the lookback budget for A/B runs (0
  disables). A/B on sync-capture-1080p60 at 1280x720, 60 steps, 2 repeats,
  lookback 0 vs 8: misses 19.5 -> 15, total stall 2364 -> 2178 ms, but
  per-request p95 161.4 -> 175.1 ms, mean 46.8 -> 65.4 ms, `back_small` p50
  0.40 -> 93.3 ms, serves 29.5 -> 14.5 and reader seeks 27 -> 61.5. The worker
  coalesces about twice as many requests when it prefetches, so the
  per-request tail is not like-for-like; the small-step p50 loss is the real
  signal, because lookback on the shared reader displaces the serve head. No
  p95 gate was added to the row.

- 4.7.10 device-loss containment and retention batching: the retention batch
  waited on its `EVENT` query with `&done, size_of(done)` and treated `S_FALSE`
  as success, so targets were recycled and the query was `End`ed again while the
  GPU copy was still in flight - invalid D3D11 usage on the hot scrub path. The
  wait is now `GetData(nil, 0, DONOTFLUSH)` after an explicit `Flush`, only
  `S_OK` is complete, and a failed or timed-out wait drops the query and
  releases (never recycles) its targets. Decoder samples are released once the
  command list owns them, so the decoder cannot deadlock against the wait. The
  scrub reader asks the decoder transform for 10 output samples
  (`MF_SA_MINIMUM_OUTPUT_SAMPLE_COUNT(_PROGRESSIVE)`, stored 10) and a batch now
  spans reads; an allocator-empty read settles the batch and retries. `mf`
  latches removal from `GetDeviceRemovedReason`; `context_lock` returns false on
  loss and resets the context-owner policy by generation, so the UI cannot park
  behind a lost device. Output views validate size/format/`RENDER_TARGET`,
  `gpu_copy` validates its target, the input-view cache keys the full
  subresource, and a pure timeout does not poison a healthy reader.

  Outcome: copy batching is disabled by default (`options.COPY_BATCH_DEFAULT =
  1`) because it still loses the device and measures slower than the
  synchronous path. Reproduced by driving the live window with real mouse input
  (rapid 5 s <-> 20 s sweeps on the ruler, 704-wide scrub, `rust-social.mp4`):
  at the old default K=6 the device was lost in 2/2 runs (`0x887a0006` once,
  `0x887a0020` once, each followed by `retention batch wait failed 0x887a0005`
  and `CreateVideoProcessorOutputView 0x80070057`), while K=1 survived 5/5 and
  K=2/K=4 one run each. `scrub-capture` Repeat 3: K=6 p95 186 ms, max 362 ms;
  K=1 p95 92 ms, max 179 ms. `CAP_SCRUB_COPY_BATCH` still selects a batch for
  experiments; re-enabling it needs a completion primitive that cannot race
  the decoder (a fence, samples held until retirement, or a small K).
  Tests: mf 34, context_owner 10, tier 0 1171; `quick.ps1` PASS.

Follow-up: real-media scrub latency. 4.7 delivered the streaming plumbing but no
measured user-visible win. The measurement is now in place: the scrub bench
classifies each request (`fwd_small`/`back_small`/`jump`/`warmup`) and reports
per-class latency plus reader seeks, decoded frames, retention serves/misses and
seek/read/copy/lock/blit time, all forwarded from the MF reader.

Measured on `.build\rust-social.mp4` (1080p60, 2 s GOP, 742 px wide, 30x4):
forward is p50 5.1 / p95 10.0 ms. Backward is p50 0.18 / p95 13.5 / p99 183 ms
with 7 misses and 1.13 s of stall; a backward run's 9 retention misses cost
772 ms of retention copy, 271 ms of decode, 11 ms of seek, 0.8 ms of context lock
and 5 ms of blit. The copy is one `CopySubresourceRegion` per decoded frame plus
one per serve and is size-independent (668 ms at 320x180 versus 772 ms at
742x416), so it tracks the decoder pipeline, not bandwidth or handoff. A refill
decodes about 90 of the 120-frame GOP and total decode work over a drag is
already near the minimum.

Attribution (slice A, GPU timestamp queries behind `CAP_RETAIN_GPU_TIMING`;
per-class `gpu_ms`, `copy_wait_ms`, `serve_copy_ms`, `push_copy_ms`): a backward
drag on the same file at 1280x720 output makes about 1100 retention copies (983
decoded frames plus 135 serves). CPU time inside the copies is 75-112 ms when
the queries bracket them but 791-1654 ms without them, their GPU-timestamp
duration is 400-452 ms, the context lock is 0.8 ms, and serve copies are about
3 ms against 72-109 ms for push copies. At 320x180 output the GPU duration is
unchanged (about 505 ms), so it is not bandwidth. The copy's CPU cost is
blocking behind the decoder/GPU queue, not mutex or per-call overhead; the
decoder read itself is 329-404 ms. Deferred-context batching would have to hold
decoder surfaces and defer texture recycling, so it is not a cheap fix.

Remaining:

1. Idle-time GOP prefetch. The worker is idle between retention hits, so it can
   fill the adjacent GOP below the target while the drag consumes the current
   one. Needed: an incremental one-frame retain read in `mf` (decode forward,
   retain, no blit), a keyframe-below query from the keyframe index through the
   source port, and a pure prefetch policy in `scrub` (start when the next miss
   is within a trigger distance; stop on a new request, a forward reversal, a
   source change or the span end; check cancellation between frames so a real
   request waits at most one frame decode). Retention capacity is the
   constraint: two 2 s GOPs are 240 frames = 295 MiB at 742x416, which fits a
   384 MiB window but not the 256 MiB default, and 888 MiB at 1280x720, which
   does not fit. Eviction is distance-to-request, so a prefetch anchored at its
   frontier protects the drag direction; decide between raising the default
   window and capping the prefetch span to the free window.
Done: 2. Paced bench mode. `--bench-pace-ms` (the `scrub-perf` row passes 8 ms,
120 Hz; the CLI default is 0 = unpaced) schedules requests by deadline and
coalesces to the newest slot when the worker is behind; `pace_decide` is pure
and tested. `scrub-perf` now runs paced (`bench_pace_ms=8`,
`bench_coalesced=76`, `drag_p95_ms=3.749`).

Done: 3. Capture-like fixture and row. `sync-capture-1080p60.mp4` (1920x1080,
60 fps, 30 s, Main, no B-frames, 2 s GOP, 58,147,772 bytes) with a non-variant
`scrub-capture` row. The row now runs a backward drag (`--bench-direction
backward`) so it exercises retention (137 serves, 11 misses,
`retention_failures=0`). Its baseline was saved on the current non-reference
hardware and reverted; save it on the reference machine.

Done: 4. Retention capacity. `frame_bytes = W*H*4`; `frame_cap = byte_cap /
frame_bytes` unless `CAP_SCRUB_WINDOW_FRAMES` is set (0 = auto). The store is
partitioned into a pinned active-GOP range, an 8-frame reversal reserve and
best-effort prefetch (a new `Prefetch` budget class below `Scrub`); a prefetch
push is rejected rather than evicting a pinned or reserve frame. Decision: cap
the prefetch to the free window, do not raise the 256 MiB default (512 MiB gave
457 vs 545 ms copy with the same 13 misses; 64 MiB gave 23 misses and 988 ms).
At 742x416 that is 217 frames (120 pinned, 8 reserve, 89 prefetch); at 720p, 72
frames; at 1080p, 32.

Done: copy batching, bounded by the decoder allocator. `CAP_SCRUB_COPY_BATCH`
(default 6, clamp 1-8) records retention copies on a reader-owned deferred
context and submits one `ExecuteCommandList` per immediate-context turn, with
the GPU wait outside the context lock. The decoder has no spare output sample
while any is held (`MF_E_SAMPLEALLOCATOR_EMPTY`), and `IMFSourceReader` exposes
no pool-size setting, so the batch is flushed before every read and the
effective batch is one copy. The ~45% GPU-copy drop measured with K=6 (83.85 ->
45.7 ms median, copy CPU ~5.2 -> ~1.8 ms, misses 13, back p95 ~91.6 ms) was that
batching, now disabled by the allocator constraint; a final run at effective
batch one was push-copy GPU 100.4 ms, misses 11, p95 93.85 ms. Sizing the pool
through a `GetServiceForStream` transform probe is the remaining route to
amortize copies.

Hardware note: the system's GPU changed, so the committed baselines may describe
different hardware and no cross-machine number above is a regression. The
current machine is a GTX 1050 Ti (4 GB). Re-baseline deliberately on the
reference machine; `scrub-perf` also records new args and is incomparable until
then.

Remaining:

1. Backward lookback prefetch (the p95 lever now: misses, not copies, dominate
   it). 4.7.9 resolved both blockers: a paced backward row observes the
   prefetch, and the GOP index now comes from `IMFSeekInfo` container truth
   instead of the decoder's per-frame `CleanPoint`. The A/B is mixed (4.7.9):
   fewer misses and less total stall, but worse per-request p95/mean and a
   `back_small` p50 that loses its retention hits, because the prefetch
   displaces the serve head on the shared reader. Do not tune `retain_from`
   before fixing that displacement. The evicted misses need a separate
   capacity choice: at 720p BGRA one GOP is 422 MiB against a 256 MiB window.
   Consultant ranking: native NV12
   decoder output + NV12 retention + a 3D-shader convert on serve (per-push
   BGRA->NV12 is rejected: it adds a pass to the 983-frame push bottleneck),
   then bounded lookback; preview-capped scale is dominated because copy time is
   not bandwidth-bound and it softens the pane. 4.7.11 removed the partition
   displacement and the redundant re-seek, and the paced A/B still did not move.
   4.7.12 added the capacity/idle gate and defaulted lookback off; the A/B is
   still negative where capacity exists (704p: misses 9 -> 7.5 but reader seeks
   9 -> 29 and drag p95 159 -> 173 ms), so the next step is a second reader (or
   native NV12 output), not `retain_from`.
2. Acceptance: a measured before/after on the real file, p95 request-to-frame
   under one display interval for small steps and a large cut allowed for
   backward jumps, with `resize_reopens=0` and no software fallback.

- 4.7.11 head-anchored lookback retention and a resumable prefetch: a backward
  prefetch push is partitioned on the logical scrub head
  (`lookback_partition_request`) instead of the prefetched sample, so a prefetch
  into the previous GOP cannot evict the head GOP's active or reserve frames
  (before, the partition followed the sample and unpinned everything above the
  8-frame reserve). `Prefetch_Cursor` survives a cancellation (`interrupted`) and
  `prefetch_resume` continues without `SetCurrentPosition` while the span is
  unchanged and the reader is inside it; allocator-empty is a soft stop that
  keeps the span, EOS and hard errors reset it, and every store clear resets the
  cursor. Measured on `scrub-capture-paced` (1280x720 out, 8 ms pace, this
  machine, 2 runs per arm): lookback 0 vs 8 leaves misses equal (8-9, all
  first-GOP) and gives retain serves 11 vs 2.5, back_small reader seeks 9 vs
  18.5, seek 38 vs 112 ms, back_small p50 0.5 vs 117 ms, drag mean 43.6 vs
  63.0 ms. Both fixes are correct but neither moves the A/B: at 720p a 120-frame
  GOP pins the whole 72-frame window, so the prefetch budget is zero and
  lookback can only displace the serve. Tests mf 44, scrub 57; the 7-row lane
  passes. Open: gate lookback on prefetch capacity and a long idle window, or
  move it to a second reader; the review's low findings (copy-batch entries not
  abandoned on a size-change clear, the 10k-loop error not latching `r.error`,
  the dead EOS `done`, the untested GPU-clear branch).

- 4.7.12 lookback capacity/idle gate, default off, and 4.7.11 review fixes:
  `media.Source.prefetch_free` is an optional port (nil = unsupported -> 0);
  `mf.prefetch_free` reports free prefetch frames from the head partition
  (`window.prefetch_free` = max(0, room.prefetch - held)) and 0 when the active
  GOP span is unknown. `scrub.lookback_budget` caps the configured lookback by
  that free count, and `scrub.lookback_ready` requires a quiet streak of
  `CAP_SCRUB_LOOKBACK_IDLE` (default 1) consecutive backward idle opportunities
  with no newer request pending. The default lookback is now 0 (was 8): the knob
  stays for experiments, but the app does not prefetch backward. A/B on
  `scrub-capture-paced`, 60 steps, 2 repeats, `-NoBaseline`, this machine
  (misses / serves / seeks / drag mean-p95 / back_small p50-p95 / stall ms):
  720p lookback 0: 9 / 11.5 / 9 / 42.8-161.7 / 0.48-168.0 / 1291.5; 720p
  lookback 8: 6.5 / 2.5 / 12 / 63.2-174.7 / 81.5-179.6 / 1409.9; 704p lookback
  0: 9 / 25.5 / 9 / 28.5-159.4 / 0.23-159.4 / 1233.2; 704p lookback 8: 7.5 / 15 /
  29 / 36.2-172.9 / 0.33-173.2 / 1275.2. The gate is correct, but lookback is
  still a net loss even with prefetch capacity: it trades a few misses for serve
  displacement, extra reader seeks and a worse p95. Review fixes folded in: a
  size-change clear abandons the copy batch first, the bounded 10k loops latch
  `r.error` only on exhaustion, the dead EOS `done` write is gone,
  `retain_serve_failed` is extracted and tested, and `retain_enqueue` re-checks
  `copy_batch_ensure` after `acquire_texture` so a discarded batch is never
  dereferenced nil (the failure path is real-COM only, so it has no tier-0
  regression test). Tests: mf 51, scrub 66, options 7, window 29; tier 0 1183;
  the 12-row lane passes except `smoke` (desktop locked, environment).

- 4.7.13 NV12 scrub retention, default on: the scrub reader requests NV12
  decoder output (`CAP_SCRUB_NV12`, default on; `0` selects ARGB32) and the
  retention window stores NV12 textures (`mf/window.frame_bytes` is
  format-aware; `surface_bytes` counts the full aligned allocation). Serve
  converts NV12→BGRA with VideoProcessor into the caller's budget-reserved
  texture; the miss path uses the same VP machinery with the color space
  pinned from the captured MF matrix/range (BT709 ≥720p / BT601 SD defaults).
  The player reader is untouched. Measured on `scrub-capture-paced`
  (sync-capture-1080p60 at 1280x720 out, 60 steps, Repeat 3 medians):
  BGRA misses 11 (9 first-GOP + 2 evicted), back serves 11, stall 1303 ms,
  drag p95 172.2 ms, ring peak 3,686,400; NV12 misses 9 (9/0/0), back serves
  27, stall 1217.8 ms (-6.6%), drag p95 159.0 ms (-7.7%), push copy
  51.4 → 42.5 ms, serve copy 0.4 → 4.1 ms (the VP convert), ring peak
  1,382,400 (-62.5%), `retention_failures=0`. At 720p one 120-frame GOP is
  now 158 MiB and fits the 256 MiB window beside the 8-frame reserve; at
  1080p it is 356 MiB and still does not. Decode gradient: NV12 0.752 vs
  BGRA 0.764 after fixing the MF color constants and the VP output range
  bits (pre-fix 0.668); the residual 0.012 is consistent with chroma
  subsampling. Tests: window 30, mf 58, options 8; tier 0 1185 (the `mf`
  suite is not in the test-all aggregate — pre-existing gap); affected rows
  pass except `smoke` (desktop locked). Open: no row content-checks the
  pixels of a retention-served frame (the miss-path gradient is the proxy;
  serve uses the same VP setup); the K>1 deferred-batch NV12 path is
  implemented but not GPU-exercised (default K=1); the 1088-aligned
  full-resolution rect path is unexercised on this machine (scaled surfaces
  are exact); lookback stays default off — NV12 removed the evictions but
  the 9 first-GOP misses are unchanged, so retest the lookback A/B on NV12
  capacity before enabling it.

### 5. Capture polish

Capture is hardware-only: `encoder_pick_capture` accepts NVENC, Quick Sync or
AMF and rejects `h264_mf`/x264; no hardware encoder is a clear error.

- Crash-safe fragmented output and cleanup, plus a streaming audio writer.
- Finish the audio-source seam: mic/system start, stop and offset behind ports.
- UI pass on the source picker, devices, recording state and errors.
- Capture performance gates on the `record` row.

Done when a long recording survives an induced stall and a process kill with a
playable file, and the record row has a committed gate.

### 6. UI polish

Done through 2026-12-06: the ruler band and one lane model, track headers and a
grouped toolbar; the Lucide icon set (per-theme tint, one GPU texture per icon);
the frame-number clock; a click and its release showing the same frame;
held-arrow stepping that keeps prefetch and walks a rewind window (backward
holds drive the scrub session); a preview GPU picker beside Preview quality plus
an Export panel (resolution, frame rate, quality) that reaches the child
process; and a themed native title bar with an in-panel export button and
progress. `shot-zoom` still fails at HEAD in this environment
(`scrub_zoom_draws=0`); the desktop-lock check can false-positive on a resident
`LockApp`.

- Remaining: horizontal scroll/zoom affordances for long timelines, a committed
  light-theme golden (the icon re-tint was verified with a throwaway offscreen
  render), and focus/hit-test polish.

### 7. Performance and regression loop (standing)

Done: the tiered loop, the `SUITE_ENABLED` suite host, the generated aggregate,
`src/runplan` and `scripts/affected.ps1`; the stale `baseline-default.json`
entries are retired or re-saved.

Remaining:

- A committed capture-like benchmark fixture and a multi-track preview benchmark
  (the `player-multi` correctness row exists; its fixture is 320x180).
- Presented-frame latency, `-Quick` and A/B interleave, and the separate app/suite
  split.
- Player acceptance robustness: the 60 s `drops=0` bar failed twice on run-to-run
  noise before a clean pass. Allow a small drop budget (for example one dropped
  frame) or run the acceptance twice and take the better result.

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
