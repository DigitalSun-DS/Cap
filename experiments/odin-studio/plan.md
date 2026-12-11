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

Done. Every non-adapter decision runs in a package with `@(test)`; the document and its edit
composition are drivable end to end without BUI. Slice A: `composite.draw_plan`,
`render_check.evaluate`; B: `editor_state.Tick_Plan`, `duration_decision`, `capture_geometry`;
C: `editor_document` over `Ports` (`Editor` embeds it; tier-0 and headless `edit` rows drive it);
D: alias-safe `history`/`timeline_copy`, `Audio_State {Unknown, Present, Absent}`,
`model.timeline_validate`. `scene.draw_spec` is the one draw derivation for preview/export/
parity/scrub (tier-0 parity tests; windowed `player*` rows re-ran green).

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

Done. One GPU render core (`src/render` plan + `src/render_gpu` deferred-context executor) runs
`scene.Draw_Spec` for preview, scrub, stills and export from the same plan. Export (`src/export_gpu`)
is a GPU decode/compose/encode pipeline: bounded MF reader pool (`peak_readers` gated, LRU eviction),
`.partial.mp4` + rename, hardware-only (no x264/software fallback in the product path). Effects are
GPU-only and sized once from static timeline bounds. Frozen numbers live in `docs/performance.md`.

### 4.6 Architecture review follow-ups

Done. Decisions own their packages (`editor_state` tick/cut/transport, `composite`, `job`, `project_io`,
`recorder/loop` + `session_engine`); app service files are adapters only. Resource gates: the `lifecycle`
row proves zero image handles/leaks over 8 load/unload cycles (`handle_min_step=0`); export readers are
pool-bounded with eviction metrics.

### 4.7 Proxy mezzanine rendering

Done (slices 1–4; slice 1 at `a97e69d72` removed the retention scrub machinery, −6.5k lines). Editor
preview/scrub decode only all-intra `<source>.proxy.mp4` mezzanines: `project_io` stamp/decision,
`mf.writer_open_all_intra`, `proxy_gpu` transcode, `proxy_job` background generation, no fallback to
originals (preview audio/export stay original). Slice 3 set capture GOP to 0.5 s. Acceptance on proxies:
`scrub-capture-paced` misses=0, jump p95 ≈9 ms, back_small p95 ≈20–22 ms (25 ms gate — GTX 1050 Ti
seek-flush limit, see `docs/performance.md`); `shot-composite-mixed` proves ≥1080p multi-layer scrub.
Generated-proxy picture quality is poor — see 4.8.

### 4.8 Proxy quality

Done. Measured on the GTX 1050 Ti (testsrc2 1080p60 → 1280x720 product proxy): the SinkWriter
honors `MF_MT_AVG_BITRATE` exactly (13.840 vs 13.824 Mbps formula), but all-intra PSNR vs the
source is 35.1 dB against a 49.2 dB x264-crf18 ceiling at the same resolution. The gap is not
rate: 2x bitrate buys +0.16 dB (step 3 disproven). Quality-based rate control
(`CODECAPI_AVEncCommonQuality`=100 + `AVEncCommonRateControlMode`=Quality, GUIDs/enum verified
against Windows SDK 10.0.26100) buys +0.14 dB for +62% bytes and escapes the `AVG_BITRATE`
ceiling, so step 2 was implemented, measured, and reverted; PeakConstrainedVBR is a no-op on
this encoder. Isolation (MF encoder only at 720p, no decode scaler) puts the loss on the MF
hardware encoder's all-intra quality ceiling (~34.9 dB at any bitrate/mode vs x264 crf18
47.6 dB at lower bitrate); the decode scaler contributes ≤0.2 dB. Guard: `proxy_gpu_test`
asserts a PSNR floor (30.4 dB; measured 33.415 dB on its synthetic source) beside the all-intra
keyframe probe, and `scrub-capture-paced` re-measured PASS (jump p95 8.8 ms, back_small p95
18.1 ms, misses=0). testsrc2 is worst-case high-frequency content, so 35 dB is a pathological
floor, not a typical screen recording. Follow-ups: raise the encoder ceiling (direct-MFT
encoder path, or x264 proxies as offline work) if real footage reads as poor as testsrc2;
wire `proxy_gpu` into the tier-0 aggregate so the floor runs in the standing ladder. Raw
measurements: `.build/measure-48/results.txt` (scratch, not committed).

Follow-up slice landed: the pure parts moved to `src/proxy_gpu/policy`
(bitrate math, PSNR/keyframe probe parsing, the floor constant) and joined
tier 0 (`proxy-policy`, 1115 tests); the hardware check itself is shared
(`proxy_gpu/check.odin`) between the `@(test)` and the new windowless
`proxy-quality` suite row, which gates `proxy_psnr_db>=30.4` and skips only
on genuine absence (no hardware encoder, device init failure, path-like
tool missing — a bare tool name missing from PATH fails). Real footage
(`.build/rust-social.mp4`, first 10 s at 1280x720) reads at the same floor:
MF all-intra 34.88 dB vs x264 crf18 42.20 dB, so the conditional above was
triggered. The x264 offline branch has landed (direct-MFT rejected: same
MFTs, plus a muxer): proxy generation defaults to an ffmpeg libx264 child
(preset veryfast, crf 18, GOP 1 — measured 41.72 dB @ 21.25 Mbps, ~224 fps
encode, within 0.5 dB of medium at the same bitrate; see
`docs/performance.md`), selected by `CAP_PROXY_ENCODER` (unset/unknown ->
x264, `mf` reselects the hardware SinkWriter, unrecognized values warn
once). Generation is the existing staging-file flow with cancel-kill and
duration-based progress; preview decode stays MF/DXVA. Proxy stamps now
record the encoder (legacy stamps read as `mf`, aliases canonicalized), so
existing MF proxies regenerate once under the new default; fixture
sidecars already were libx264 and their stamps now say so. Quality gates:
synthetic x264 measures 45.813 dB against a 42.8 dB floor
(`proxy-quality-x264`, `.Software`, ffmpeg seek-decode) beside the MF row
(33.415 dB / 30.4 dB). The deferred review lows are fixed (owned tool
strings via one resolver in `src/ffmpeg`, shared hardware-encoder
enumeration, single `proxy_encoder_name_for` for planners/main);
accepted follow-ups: the package-level x264 test passes vacuously when
ffmpeg is unavailable (the suite row is the real gate), and bare-name vs
path-like tool-missing skip semantics stay as they were. Bare
`odin test src/proxy_gpu` needs ffmpeg on PATH (or the suite exe's
exe-relative bundled candidate); the standing ladder is unaffected.
Affected ladder: Tier 0, `quick.ps1` and every combo row pass
(scrub on x264-stamped fixtures: jump max 8.2 ms, back_small p95 0 ms;
`shot` bench no regressions). The windowed rows (`smoke`,
`lifecycle-multi`, the four `player*` rows, `record`) first aborted on a
locked-desktop false positive: `LockApp.exe` lingers after unlock and the
check keyed on it; keyed on `LogonUI` only, all seven pass (player
drops=5 at the <=5 gate, record drops=0). Raw
real-footage legs: `.build/measure-48-real/` and
`.build/measure-48-presets/` (scratch, not committed).

### 5. Capture polish (done)

Capture is hardware-only: `encoder_pick_capture` accepts NVENC, Quick Sync or
AMF and rejects `h264_mf`/x264; no hardware encoder is a clear error.

Done 2026-12-10: the encoder writes a fragmented MP4 partial
(`frag_keyframe+empty_moov+default_base_moof`, 0.5 s fragments); graceful stop
remuxes to the faststart final (video copy, AAC with audio), and stall-abort,
finish, mux and remux failures preserve the playable partial plus the streamed
per-source WAVs and name them in the session note. Mic/system callbacks stream
to per-source WAV partials (header re-patched every 65,536 frames; the 10-minute
in-memory caps and limit notes are gone), read back at stop behind the existing
slice ports; a source whose writer or readback failed is excluded and the
survivor still muxes. The capture panel shows live captured/encoded/drops, a
persistent failure/note label (failure and preserved-part note together), and a
device Refresh that persists a vanished device's fallback to the system default.
The `record` row gates `captured>=15`, `encoded>=29`, `drops<=5` and
`cursor_samples>=1` on its pinned 1 s @ 30 fps shape.

Evidence: `CAP_RECORD_ENCODER_STALL_MS=2500` on a 6 s hardware recording
captured 179 / encoded 180 with 80 evictions and probed exactly 180 frames /
6.000 s; a hard kill at ~1.5 s left a `.part.mp4` probing h264 47 frames /
1.567 s and a valid streamed mic WAV (see `docs/capture.md`).

Residuals: stop-time readback still materializes each source (multi-hour stop
peak), callbacks write chunks directly with no writer-thread ring, mic/system
adapter duplication and diagnostic temp WAVs remain, and `first_offset_ns == 0`
still conflates no samples with zero lead.

### 6. UI polish

Done through 2026-12-06: the ruler band and one lane model, track headers and a
grouped toolbar; the Lucide icon set (per-theme tint, one GPU texture per icon);
the frame-number clock; a click and its release showing the same frame;
held-arrow stepping that keeps prefetch and walks a rewind window (backward
holds drive the scrub session); a preview GPU picker beside Preview quality plus
an Export panel (resolution, frame rate, quality) that reaches the child
process; and a themed native title bar with an in-panel export button and
progress. `shot-zoom` still fails at HEAD in this environment
(`scrub_zoom_draws=0`); the desktop-lock check keys on `LogonUI` only
(`LockApp.exe` lingers after unlock and false-positived).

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
