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
FFmpeg PPM stream is the fallback. `scripts/bench.ps1` is the regression loop:
the default scale compares with `benchmarks/baseline-default.json`, the
acceptance scale with `benchmarks/baseline.json`, and `-SaveTo`/`-Baseline`
support an ad-hoc A/B run under `.build/bench/`. `build.ps1 -Bench` builds the
BUI-free scrub target in about 5 s for decoder iteration; player, export and the
engine rows use the suite host. `scripts/affected.ps1` prints the cases for a
changed path. The hardware scaler differs from FFmpeg in chroma upsampling; the
export comparison is a pipeline comparison, not a language result. Quality and
SSIM caveats are in the performance doc.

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

Done: the hardware-only MF path with per-file fallback, the 300-seek case and
the 1280×720 cap. Numbers and caveats are in
[`docs/performance.md`](performance.md); feature status is in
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

Done: the audio-mastered clock, prepared contiguous and source-changing cuts,
and the `--av-sync-test` phases. Feature status is in [`README.md`](README.md).

Remaining:

- Import NV12 textures directly into BUI's D3D11 raster to remove the decode
  readback.
- Single-track player only: camera, overlays and multi-track compositing remain.
- Clip offsets from `project-config.json` are still ignored.
- Export does not mix Cap separate tracks yet (items 4–5).

Done when: a 60 s clip stays within ~50 ms A/V drift through play, pause, seek
and a clip boundary; devices survive restart; Cap tracks are audible.

### 3. Bounded capture queue and system-audio timestamps

Done: the bounded queue with a dedicated encoder worker, CFR claim/repeat/
eviction and first-sample audio offsets. The stall row is in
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

Done: the tiered loop, the `SUITE_ENABLED` suite host, the generated aggregate,
`src/runplan` and the `scripts/affected.ps1` mapping. [`docs/testing.md`](testing.md)
owns the mechanics and [`docs/architecture.md`](docs/architecture.md#where-decisions-live)
the ownership.

The benchmark loop writes `results.json` and a full-precision metrics block.
`scripts/bench.ps1` now runs a warmup, routes each case through
`--check-bench`, compares against `benchmarks/baseline-default.json` for the
cheap rows and `benchmarks/baseline.json` for the acceptance rows, and supports
an ad-hoc A/B baseline with `-SaveTo`/`-Baseline`. It also records distributions
(`p50`/`p99`/max and seek splits) and process CPU/RSS. Export reports wall time,
file size and bitrate against a wall ceiling.

Remaining:
- A committed capture-like benchmark fixture. The loop currently uses the
  generated, hashed `sync-a-1080p60.mp4`; the real-recording tables remain
  historical until a screen-content clip is committed or generated.
- Capture performance gates. The `record` row reports captured/encoded/drops,
  but the queue behaviour is gated only by the synthetic `record-engine`.
- A dedicated BUI-free export bench target. Export currently runs the cheap row
  in the suite host; it is fast, but still pays the suite build. The process
  CPU/RSS metrics exclude the FFmpeg child.
- Presented frame latency. `shot` now reports request-to-exact-frame latency in
  the windowless UI loop; request-to-presented remains a windowed measurement.
- The release app still compiles suite-named files because Odin cannot
  conditionally import; only the dispatch and runner tables are gated. Full
  exclusion needs the app as an importable package with a thin `main`, which is
  a separate milestone, not a test-loop tweak. `#+build` tags and file suffixes
  select OS/arch only, and a `when SUITE_ENABLED` file body still needs its
  unconditional imports, so neither replaces the separate suite host.
- Keep the tier-2 hardware suite on a local machine with a desktop, DXVA and an
  audio device; there is deliberately no GitHub CI.

### 8. Packaging and docs

- Package `cap-studio.exe` with the FFmpeg DLLs, licences and a short README.
- Document the local-only scope, known limits and Cap writer behaviour.
- Keep `docs/architecture.md`, `editor.md`, `capture.md`, `rust-parity.md` and
  `performance.md` current with each milestone.

### 9. Device ports and a testable playback engine

Done (9a–9e): the device ports and the testable player, scrub, preview-audio
and recorder engines; the routing table in
[`docs/architecture.md`](docs/architecture.md#where-decisions-live) names each
owner.

Done when: no worker handoff, staging transition or clock decision is only
covered by a real-time tier-2 row. The player, scrub, preview audio, capture
frame loop and recorder session sequence meet this. The capture device adapters
(DXGI/WGC, miniaudio capture) remain tier 2 by nature; the record session's
ordering now is not.

### 10. Architecture-review follow-ups

The landed items are the ownership rows in
[`docs/architecture.md`](docs/architecture.md#where-decisions-live) and the rows
in [`docs/testing.md`](testing.md); this file keeps only the open questions.

Remaining:

- The DXGI/WGC, MF COM and miniaudio adapters still need a tier-2 machine; their
  format and geometry policy is tier 0. Next seam:
  the audio-source half (mic/system start, stop and offset behind ports).
- The windowed player still costs a real desktop; the goldens stay per machine.
- A direct `CreateProcessW` in `src/child` would close the thread handle the
  Odin `os2` API leaks; only worth it if handle counts become a real limit.

### 11. Benchmark comparison contract

Goal: make `scripts/bench.ps1` answer "did this regress" for every row it can
run, with the measurement identity recorded and the comparison logic tested.

Done:

- `src/bench_report` owns the metric table (direction, tolerance class and
  absolute floor), pass aggregation, identity matching, comparison and baseline
  merge. `tools/headless` exposes `--bench-report` and `--list-metrics`.
- `scripts/bench.ps1` is a launcher: comparison is on by default, `-NoBaseline`
  is the measurement-only probe, and `-Save` merges by case identity instead of
  replacing the whole file. `-SkipBuild` verifies the bench build hashes.
- Each `results.json` row carries its resolved `args` and variant `env`; scrub
  rows report the measured output size and source configuration. The baseline
  records git revision, dirty state, Odin version, fixture hash, env, args,
  runner, backend and min/max/count.
- The committed baseline is regenerated at schema v2, and the comparison is
  covered by `src/bench_report` unit tests plus the synthetic report test in
  `scripts/check-selftest.ps1`.
- `bench_runner` on each benchmark row selects the target: `.Bench` runs the
  BUI-free `cap-studio-bench.exe`, `.App` runs the suite host.
  `src/suite/bench_plan.odin` resolves it for `--check-bench`, and
  `scripts/affected.ps1` prints the matching `bench.ps1` command and validates
  its case mapping against the registry.
- `cpu_s` and `peak_rss_mb` are recorded and compared, and the default baseline
  covers `export`, `export-cut`, `player-engine` and `record-engine`.

Remaining after this milestone:

- Add `-Quick` and A/B interleave for tuning.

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

The command catalogue is in [`README.md`](README.md); the loop and row
semantics are in [`docs/testing.md`](testing.md). Two commands are specific to
picking up a handoff:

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
- `docs/rust-parity.md` — comparison with the Rust Studio.
- `docs/performance.md` — scrub and export probes, caveats.
- `docs/mf-interop.md` — MF COM/DXVA reference and staging readback.
- `docs/mf-baseline.md` — FFmpeg restart decomposition.
- `docs/ffmpeg-warm-baseline.md` — alternative in-process libav probe.
