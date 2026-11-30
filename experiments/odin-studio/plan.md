# Odin Studio Plan

Status: local-only Odin + BUI experiment in `experiments/odin-studio`. The Rust
app and the rest of the repository are untouched. [`README.md`](README.md) owns
what works today, the build/command catalogue and user-facing limits;
[`docs/testing.md`](docs/testing.md) owns the test loop; this file is the
milestone and handoff record. Design rationale is in `docs/`.

## Where we are

- Branch `explore/odin-bui` is pushed to `origin`
  (`DigitalSun-DS/Cap`); canonical `CapSoftware/Cap` is `upstream`.
- Scratch/benchmark fixtures and build output live under the ignored `.build/`
  directory.
- Feature status is in [`README.md`](README.md) (Status); this file does not
  repeat the inventory.

### Performance

Frozen scrub, player and export measurements live in
[`docs/performance.md`](docs/performance.md). The MF path is the default and the
FFmpeg PPM stream is the fallback. The hardware scaler differs from FFmpeg in
chroma upsampling; the export comparison is a pipeline comparison, not a
language result. Quality and SSIM caveats are in the performance doc.

### Verified

`--smoke`, `--decode-test` (fixture, a real recording, H.264 4:4:4/4:2:2, HEVC
8/10-bit `hvc1`, rotated, anamorphic and `hev1`; unsupported files fall back
once), `--decode-compare` (inside the 6 % RMSE allowance on the Intel UHD 630 and
the RTX 2060), `--scrub-benchmark` (zero misses at the 1280×720 cap),
`--project-test`, `--cap-project-test`, `--cap-write-test`, `--thumbs-test`,
`--audio-test`, `--av-sync-test` (play, pause/resume and a source-changing cut,
inside both 50 ms limits), `--player-test` (zero drops on a 60 s clip, two
contiguous clips, a 30 fps source and a two-source cut), `--player-seek-test`,
`--rate-test`, `--record-test` (10 s and a 30 s run with a 1 s induced stall;
exact frame count and duration with bounded evictions), `--ui-test` and
`--lifecycle-test` (windowless UI wiring and live-resource cleanup), the tier-1
rows (`decode-ffmpeg`, `player-engine`, `scrub-engine`, `preview-audio-engine`,
`record-engine`), `render` (four offscreen scenes, zero changed pixels in Debug
and Release), and `--export-test` on silent, real-audio and mixed-audio sources.
The full serial `scripts/check.ps1` suite passes on the two-source cut project.
Numbers are in [`docs/performance.md`](docs/performance.md).

### Known limits

- Export quality presets are not byte-matched to Rust.
- High-profile H.264 with B-frames fails the MF read at frame 0 on the Intel UHD
  630 and falls back to FFmpeg. Export uses x264 `medium`/NVENC `p5`, which emit
  B-frames, so some exported files and real recordings have no hardware preview.
  Repro: encode with `-profile:v high -bf 2` and run `--decode-test`; no default
  fixture covers it yet.
- The Odin `os2` process API does not close the `CreateProcessW` thread handle,
  so each child costs one process handle until exit. `src/child.run_capture`
  closes the process handle that `os2.process_exec` leaked. The `lifecycle` row
  therefore gates application-owned resources, not total handle count.

## Next steps

### 1. Harden the MF scrub backend

Done: hardware-only MF (no CPU readback), per-file fallback, `--decode-compare`,
the 300-seek case, HEVC/4:4:4/4:2:2 fallback, `CAP_MF_ADAPTER`, the rotated
fixture, filmstrip/exact-frame behaviour, and the 1280×720 decode cap. Numbers
and caveats are in [`docs/performance.md`](performance.md); feature status is in
[`README.md`](README.md).

Remaining:

- Exercise HEVC with the Windows HEVC extension installed and RDP/VM DXVA (both
  environment-blocked on this machine).
- Convert MF scrub frames straight to a borrowed ARGB `BKImBuf` instead of
  RGB24 → PPM → `BK_imbuf_decode`; measure before changing the shipped width.

Done when: 300 alternating seeks across the fixture and a real recording have
zero failures; unsupported files fall back once; first seek is bounded; no drag
regression at the played-back preview size.

### 2. Preview playback: audio master clock, devices and player

Done: audio device clock authority, smooth video clock with large-jump snap,
play start against the first frame, contiguous-cut session reuse, staged reader
and prepared audio at a source cut, stale-frame handling on backward starts,
scrub overlay containment, pipe-safe audio stop, multi-track Cap mixing,
device enumeration/persistence, and the `--av-sync-test` phases. Feature status
is in [`README.md`](README.md).

Remaining:

- Import NV12 textures directly into BUI's D3D11 raster to remove the decode
  readback.
- Single-track player only: camera, overlays and multi-track compositing remain.
- Clip offsets from `project-config.json` are still ignored.
- Export does not mix Cap separate tracks yet (items 4–5).

Done when: a 60 s clip stays within ~50 ms A/V drift through play, pause, seek
and a clip boundary; devices survive restart; Cap tracks are audible.

### 3. Bounded capture queue and system-audio timestamps

Done: the bounded queue, dedicated encoder worker, CFR tick claim, repeat,
eviction, `CAP_RECORD_ENCODER_STALL_MS`, first-sample QPC offsets, pad/trim
mixing, and the shared system-audio device picker. The 30 s stall row is in
[`docs/performance.md`](performance.md).

Remaining:

- Crash-safe fragmented output/cleanup and a streaming audio writer; the ten
  minute in-memory buffers and one loopback endpoint remain.

Done when: a 30 s run under an induced stall keeps duration and frame count with
bounded memory and no capture-thread stall. Met.

### 4. Export compositor parity

- Reuse the preview renderer/compositor for export, or port its layout,
  cursor/camera and transition model into the export path.
- Match preview and export frames on a test project; keep audio in sync.
- Preserve the current FFmpeg fast path for simple cuts if useful.

Done when: a project with a transition, camera and cursor renders identically in
preview and export, with audio and CFR.

### 5. Cap writer tracks and transitions

- Write separate display, microphone, system-audio and camera tracks.
- Write transitions and the project config fields the reader ignores.
- Keep the writer non-destructive and refuse to overwrite.

Done when: the Rust Cap app opens the written project, shows the same clips and
tracks, and plays the same mix.

### 6. Timeline polish

- Snap playhead/trim to zero, clip edges and the current playhead.
- Transition editing and camera placement after the export/camera model exists.

### 7. Regression and performance automation

Landed: the tiered loop in [`docs/testing.md`](testing.md). The registry is the
only case inventory; gates are asserted inside the binary; tier 0 runs every
pure suite in one build; tier 1 runs software cases with no BUI or MSVC; tier 2
is the hardware suite. `scripts/quick.ps1` is the fast gate,
`scripts/check-selftest.ps1` covers the runner, `-SkipBuild` refuses a stale
binary, and `-Only` picks Debug or Release from the registry. Parallel agents
are supported with build-directory, registry, fixture and perf locks. The
export rows carry content gates (`out_luma`, `rmse_src`, `ab_diff`,
`audio_db`). Windowed rows now report `window not drawing` as a skip instead of
a decode failure, and `check.ps1 -Perf` passes `--deny-skips` so acceptance
cannot pass without the hardware.

Landed in the agent-loop pass: the suite host is a `-define:SUITE=true` build
and a plain app build has no test surface (`src/build_config.odin`), with the
kind recorded in `.build/cap-studio.defines` so `-SkipBuild` rejects the wrong
binary; `tools/gen-aggregate` generates `tools/test-all/aggregate.odin` from the
registry and `-check` fails drift; `src/runplan` owns build-mode selection,
`-Only` validation, fixture needs and the stale verdict, served by
`cap-studio-headless --check-plan` / `--check-stale`; `src/project_io` owns the
project open kind, naming and source-metadata fill; and `scripts/affected.ps1`
maps changed paths to the cheapest checks with a registry-validated self-test.

Remaining:

- The release app still compiles suite-named files because Odin cannot
  conditionally import; only the dispatch and runner tables are gated. Full
  exclusion needs the app as an importable package with a thin `main`, which is
  a separate milestone, not a test-loop tweak.
- Keep the tier-2 hardware suite on a local machine with a desktop, DXVA and an
  audio device; there is deliberately no GitHub CI.

### 8. Packaging and docs

- Package `cap-studio.exe` with the FFmpeg DLLs, licences and a short README.
- Document the local-only scope, known limits and Cap writer behaviour.
- Keep `docs/architecture.md`, `editor.md`, `capture.md`, `rust-parity.md` and
  `performance.md` current with each milestone.

### 9. Device ports and a testable playback engine

Done (9a–9e): `playback_engine`, the `media` source port and FFmpeg fallback,
`src/scrub` over `media.Source`, the prepared-cut `Handoff` port, the preview
ring and `audio_sink`, `preview_audio_engine`, `scene.audio_at`,
`recorder/session_state`, `recorder/loop`, `recorder/session_engine`,
`editor_state.Transport`, `editor_state.tick_plan` and `src/child` as the only
spawn site with `run_capture`.

Done when: no worker handoff, staging transition or clock decision is only
covered by a real-time tier-2 row. The player, scrub, preview audio, capture
frame loop and recorder session sequence meet this. The capture device adapters
(DXGI/WGC, miniaudio capture) remain tier 2 by nature; the record session's
ordering now is not.

### 10. Architecture-review follow-ups

Landed in this pass:

- `src/recorder/session_engine`: the recorder start/stop sequence, handshake
  timeout, ordered partial release, path naming, alignment and mux/rename
  cleanup are tier 0 over a fake port table; `session.odin` is adapters only.
- `src/app_actions`: the capture source picker and status decisions are tier 0;
  `src/ui_dispatch_test.odin` drives the real windowless UI dispatch (toggles,
  record guards, device dropdowns) as the `ui` row.
- `src/job`: the background job lifecycle and autosave policy are tier 0;
  `export_job.odin` delegates to it and `editor_autosave_tick` asks
  `job.autosave_due`.
- `lifecycle` row: repeated open/unload after a warmup, gated on live media,
  player, scrub and thumbnail resources returning to zero; it found and fixed
  the `ffprobe` process-handle leak (`child.run_capture`).
- Window-not-drawing classification in the player, A/V and rate rows; `-Perf`
  now denies skips.
- Launcher friction: fixture-generation lock, one headless registry binary per
  build dir, registry-derived `packages` alias, and scrub width in
  `src/preview_policy`.
- Trust in green: a `variant_of` row inherits its base correctness gates, so
  `export-perf` asserts content instead of only exiting 0; `rate`, `audio` and
  `list-audio-devices` carry gates; `av-sync` fails an unmeasured play phase;
  `test_skip` cannot erase a prior failure; `src/media_ffmpeg` is a tier-0
  suite; `cap-write` asserts the writer→reader round trip; `list-audio-devices`
  emits a result; `check.ps1 -DenySkips` (used by `quick.ps1` for the windowless
  rows) and the run-directory print.
- Pending audio start has one owner: `editor_state.pending_audio_due` over
  `model.audio_start_due`, applied by the editor tick. `player.odin` holds its
  clock through `player_hold_clock` and exposes `player_target`/frame
  observations instead of reading or writing `editor_state.Transport`.
- `editor_state.tick_plan` plans the playing tick (pause reason, prepare,
  audio start, playhead step and cut selection) over observations; the app
  applies the plan. The pause/prepare/start/cut ordering now runs at tier 0.
- `src/capture_geometry` owns the rect, crop, display-overlap and RGBA-fit
  decisions; `recorder/source.odin`, `recorder/capture.odin`,
  `recorder/wgc.odin` and `area_select.odin` adapt to it. The old app-tier
  `scale` row is gone because its only assertion is now a tier-0 test.
- `src/mf/format` owns the frame index, PAR output size, size check and row
  packing; `mf/decode.odin` keeps the COM/D3D adapter.
- The tier-0 lane now runs `odin -vet` over `src` and `tools/headless` (with
  `-vet-unused-procedures` for `package main`), so dead procs, unused imports
  and shadowed locals fail the cheapest lane. First run removed six dead procs
  from the app package.
- `export-ui`: the export command decision (`command`, `default_name`,
  `output_path`) is tier 0 in `src/export`, the native dialog is the only
  adapter, and a windowless row drives the real button through an empty
  timeline, a rejected path, a cancel and a completed export. The cancel leg
  found that a killed FFmpeg left a corrupt file at the destination; export now
  writes `<output>.partial.mp4` and renames it into place, so a cancel leaves
  neither file. `commands` also covers the save-to-known-path branch, so only
  the native file dialog itself is untested.
- `editor_reset` owns the document/interaction reset; the render scenes and
  `editor_unload` both call it instead of two hand-written field lists.

Remaining:

- The DXGI/WGC, MF COM and miniaudio adapters still need a tier-2 machine; their
  format and geometry policy is tier 0. Next seam:
  the audio-source half (mic/system start, stop and offset behind ports).
- The windowed player still costs a real desktop; the goldens stay per machine.
- A direct `CreateProcessW` in `src/child` would close the thread handle the
  Odin `os2` API leaks; only worth it if handle counts become a real limit.

## Risks / open questions

- MF hardware/colour behaviour varies by GPU and driver; the measured RMSE is in
  [`performance.md`](performance.md).
- `os2.process_start` creates children with handle inheritance on. All creation
  goes through `src/child.start_desc`, and the tier-0 scan fails a direct spawn
  or a `core:os.open` outside the directory reader. The residual risks are the
  flag itself and the thread handle noted above.
- The Cap writer format is underdocumented relative to the Rust reader; keep
  fixtures and an explicit ignored-fields list.
- Benchmark numbers are laptop-thermal-sensitive; always report build mode and
  interleave comparison runs.
- `render` goldens are per machine and raster adapter. A theme, font or BUI
  change needs `-Only render -UpdateGoldens` and the changed PNGs in the same
  commit. They cover layout, not playback or device behaviour.

## Commands

The full catalogue is in [`README.md`](README.md). Handoff commands:

```powershell
cd experiments/odin-studio

# cheapest checks for the changed files
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/affected.ps1

# pure suites, one build
odin test tools/test-all -all-packages
odin test src/recorder/session_engine
odin test src/job
odin test src/app_actions

# regenerate the tier-0 aggregate after adding a package row
odin run tools/gen-aggregate

# fast agent gate: tier 0-1 plus the windowless app rows
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/quick.ps1

# one windowless app row
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/check.ps1 -Only ui
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/check.ps1 -Only export-ui
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/check.ps1 -Only lifecycle

# one hardware case with its gates
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/check.ps1 -Only player -Perf
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/check.ps1 -Only record

# full serial suite (Release correctness; add -Perf for the gates)
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/check.ps1 -SkipBuild

# type check while editing
odin check src
odin check src/recorder/session_engine -no-entry-point

# build
powershell -NoProfile -File build.ps1 -NoRun
powershell -NoProfile -File build.ps1 -NoRun -OdinOnly
powershell -NoProfile -File build.ps1 -NoRun -Suite
powershell -NoProfile -File build.ps1 -Headless -Release
```

## References

- `README.md` — features, build, headless checks, user-facing limits.
- `docs/testing.md` — tiers, registry, gates, isolation, build modes, fixtures.
- `docs/architecture.md` — capture/editor/export architecture and design
  rationale.
- `docs/editor.md` — timeline, project, export, tests.
- `docs/capture.md` — display/window/area/cursor/encoder design.
- `docs/rust-parity.md` — comparison with the Rust Studio.
- `docs/performance.md` — scrub and export probes, caveats.
- `docs/mf-interop.md` — MF COM/DXVA reference and staging readback.
- `docs/mf-baseline.md` — FFmpeg restart decomposition.
- `docs/ffmpeg-warm-baseline.md` — alternative in-process libav probe.
