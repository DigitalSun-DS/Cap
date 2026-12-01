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
  fidelity, no byte-matched presets, no `rust-parity.md` backlog. The Cap reader
  stays frozen as a convenience for opening old recordings.
- **Order of work:** multi-track editing and a Cap-like zoom first, then polish
  UI, capture and export. Big features wait for that polish pass.
- **Performance is a product feature.** Scrubbing and preview rendering stay
  best in class. A new capability ships with a measured loop, not after one.
- **Hardware or error.** Preview, scrub, the UI raster and capture are hardware
  paths. A machine that cannot run them gets a clear error; there is no silent
  CPU/software fallback. Transient device loss may recover within a bounded
  retry budget; unsupported media is an error, not a reason to switch decoders.
  Export, thumbnails and diagnostics may use software. The full rule is in
  [`AGENTS.md`](AGENTS.md#failure-policy-hardware-or-error).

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
  scrub cache and audio-mastered playback. Projects store ordered media and
  audio tracks (schema v2, v1 migrates on load); multi-lane editing and the
  multi-decoder compositor are the following items.

### Performance

Frozen scrub, player and export measurements live in
[`docs/performance.md`](docs/performance.md). The MF path is the only preview and
scrub path; FFmpeg is used for export, thumbnails and diagnostics, never as a
preview fallback. `scripts/bench.ps1` is the regression loop.
The 60 s preview run measures decode p50/p95/p99 1.0/1.9/2.8 ms at 1280×720
with 59.97 fps and zero drops; the old 6.9 ms p95 staging readback is gone.
The GPU copy (`VideoProcessorBlt` X8→BGRA8) measures 0.29/0.69 ms p50/p95 at
720p and 0.43/1.01 ms at 1080p on the Intel UHD 630. The scrub bench measures
5.00/6.68 ms p50/p95 with a 36.7 ms first seek.

### Verified

`--smoke`, `--decode-test`, `--decode-compare`, `--scrub-benchmark`,
`--project-test`, `--cap-project-test`, `--cap-write-test`, `--thumbs-test`,
`--audio-test`, `--av-sync-test`, `--player-test`, `--player-seek-test`,
`--rate-test`, `--record-test`, `--ui-test`, `--lifecycle-test`, the tier-1
rows, `render` and `--export-test` pass as recorded in
[`README.md`](README.md) and [`docs/performance.md`](docs/performance.md).

### Known limits

- One active media track: the project stores ordered media and audio tracks,
  but the editor draws one lane and previews/edits the active track (the first
  media track). Overlapping video tracks are not composited yet and export
  renders the primary media track; audio tracks are mixed in preview.
- No zoom or transition rendering in preview or export.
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
- Cap project import is frozen at display video plus embedded/mic/system audio.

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

### 1. Multi-track timeline model (in progress)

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
  file never rewrites it. Undo/redo snapshots every track.
- Done: the editor edits and previews one active track (the first media track on
  open); `editor_state` is track-scoped and `scene` resolves the preview layer
  for that track. Export renders the primary media track.
- Remaining: the item 1.5 foundations below, then the multi-lane timeline UI,
  add/remove/reorder tracks, clip moves between tracks and the bounded
  multi-decoder compositor. The multi-track export render plan is item 4.

Done when a project with two media tracks and two audio tracks loads, saves,
round-trips and resolves the same output time in preview and export.

### 1.5 Iteration foundations (before video-track editing)

The item-1 change set was correct but wide: 41 files, and package main needed a
BUI/MSVC compile before any of its track logic could be checked. Clear this
before adding the multi-lane editing surface so item 2 is not another
package-main-wide edit.

- **Pure `editor_core` package.** Move the track-aware decisions out of
  `editor*.odin` into a BUI-free package: the commit/history clamp, selection
  clamping, the load-path track and `active_source` choice, and the split/delete
  guards now in `editor_timeline.odin`. `package main` keeps the BUI, FFmpeg,
  player and status wiring. Done when those decisions have tier-0 tests and the
  editor files only translate inputs and call the core.
- **One track mutation API.** `src/model/timeline.odin` exposes both
  track-scoped mutations (`track_split`, `track_delete`, `track_trim_*`) and
  timeline wrappers (`timeline_split(timeline, track_index, ...)`). Keep one
  form and let callers resolve `^Timeline_Track` once. Done when add/split/
  delete/trim have a single shape and no call site mixes a track pointer with a
  track index.
- **Explicit program track for audio.** `scene.audio_at` assumes the primary
  media track while preview video uses the active track; they agree only because
  the editor opens the primary track. Pass the active/program track (or a
  `Program` value) explicitly and pin it with a scene test, so track selection
  in item 2 cannot silently play another track's audio.
- **Benchmark hygiene.** Re-save the stale `export`, `export-cut`, `player-cut`
  and `av-sync-cut` baseline identities from one measured run (plan item 7),
  and give noisy timing metrics an absolute floor or a wider tolerance so audio
  callback jitter cannot report a regression. Done when the affected bench set
  is green without a manual re-run.
- **One multi-track end-to-end row.** Add a committed two-media/two-audio
  `.capodin.json` fixture and one `project`/`commands` assertion that loads,
  saves, round-trips and checks per-track `scene` parity. Done when item 1's
  done-condition runs as one registry row.
- **Agent iteration.** Inventory an API change with one explore agent before
  writing the brief; reference a checked-in interface note instead of restating
  the API in every prompt; do not add speculative procs (strict
  `-vet-unused-procedures` fails them); set `CAP_TEST_DIR`/`CAP_BUILD_DIR` for
  concurrent agents and never edit sources while a validation run is in flight.

Done when the foundations above are checked in and the first item-2 slice can be
written, tested and checked without a package-main-wide edit.

### 2. Video-track editing (start after 1.5)

- Trim, split, delete and ripple on any track; move clips between tracks and
  reorder within a track; add, remove and reorder tracks.
- Drag-and-drop, a track-aware hit test, snapping to zero/clip edges/playhead.
- Track headers: name, mute/hide/lock, gain for audio tracks.

Done when the edits are covered by `src/editor_state` unit tests and the
`commands` row, with no regression in scrub latency.

### 3. Cursor-follow zoom

- **Capture records cursor events first:** position samples and button presses
  with QPC timestamps, stored in the project and remapped through trim/split/
  retime. Without cursor data there is nothing to follow.
- **Auto regions use Cap's rules as the reference:** a click opens a range from
  300 ms before to 2.5 s after; ranges merge at a gap of ≤2.5 s; clicks in the
  final second are ignored; a range stops 800 ms before the end; minimum 100 ms;
  ranges land only in free space; whole milliseconds. Constants live in
  `src/scene` with tests.
- **The anchor follows the cursor:** cluster cursor positions inside the region
  so the cluster fits the zoomed viewport, interpolate between clusters, clamp
  the viewport to the frame edges. Distant clusters glide; scale and centre are
  spring-smoothed with an instant option. A region without cursor samples
  centres on the frame.
- **No manual anchor picking.** Create a region (or auto-generate), drag edges,
  set the amount (1.0–5.0), toggle instant/glide.
- `scene` owns the pure resolver `{scale, centre, viewport}`; preview and export
  consume the same result. Zoom is one GPU quad transform, no CPU resample.

Done when a zoom region follows the recorded cursor identically in preview and
export, and the player holds its frame budget with zoom active.

### 4. Export polish

- Build the render plan from `scene` (tracks, layer order, zoom) and keep the
  straight-cut FFmpeg fast path when there is no effect.
- Mix audio from the track plan (per-track gain/mute, gaps as silence).
- Quality presets we own; progress and cancel stay.
- A BUI-free export bench target and gates for wall time, CPU/RSS and quality.

Done when a project with two video tracks, an audio track and a zoom exports
with the same framing, layer order and audio as preview, inside the wall gate.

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

- Timeline: ruler, track headers, zoom lane, scroll/zoom, selection and drag
  affordances, empty states.
- Editor chrome: toolbar, shortcuts, focus/hit-test consistency, theming.
- Render goldens for the new layout.

### 7. Performance and regression loop (standing)

Done: the tiered loop, the `SUITE_ENABLED` suite host, the generated aggregate,
`src/runplan` and the `scripts/affected.ps1` mapping.

Remaining:

- A committed capture-like benchmark fixture and a multi-track preview benchmark.
- Presented-frame latency, `-Quick` and A/B interleave, and the separate app/suite
  split.
- Player acceptance robustness: the 60 s `drops=0` bar failed twice on run-to-run
  noise before a clean pass. Allow a small drop budget (for example one dropped
  frame) or run the acceptance twice and take the better result.
- Retire the stale benchmark entries left in `benchmarks/baseline-default.json`:
  `scrub-ffmpeg/bench`, and the `export`, `export-cut`, `player-cut` and
  `av-sync-cut` cases whose recorded fixture is `sync-a-1080p60.mp4` while the
  current rows use the tiny or cut-project fixture, so the comparison reports
  INCOMPARABLE. Re-save only those cases after one measured run.

### 8. Packaging and docs

- Package `cap-studio.exe` with the FFmpeg DLLs, licences and a short README.
- Keep `docs/architecture.md`, `editor.md`, `capture.md` and `performance.md`
  current; reframe `docs/rust-parity.md` as reference notes.
- Document the local-only scope and the frozen Cap import path.

## Legacy: Cap project import

`cap_project` remains for opening old recordings: display video, embedded audio
and the separate mic/system tracks. It is frozen. Do not add fields,
transitions, camera, cursor or zoom support to it, and do not let it shape the
new model. **Save Cap…** and `--cap-write-test` may be removed once existing
projects have a migration path into the v2 `.capodin.json` schema.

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
- **Export architecture.** Keep the FFmpeg fast path; decide effects with a
  measured prototype, not by assumption.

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
