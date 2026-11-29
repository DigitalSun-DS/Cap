# Odin Studio Plan

Status: local-only Odin + BUI experiment in `experiments/odin-studio`. The Rust
app and the rest of the repository are untouched. [`README.md`](README.md) owns
what works today, the build/command catalogue and user-facing limits; this file
is the milestone and handoff record. Design rationale is in `docs/`.

## Where we are

- Branch `explore/odin-bui` is pushed to `origin`
  (`DigitalSun-DS/Cap`); canonical `CapSoftware/Cap` is `upstream`.
- The branch is ahead of `upstream/main` by the experiment commits.
- Scratch/benchmark fixtures and build output live under the ignored `.build/`
  directory.
- Feature status is in [`README.md`](README.md) (Status); this file does not
  repeat the inventory.

### Performance (release build, 1080p60 fixture)

Frozen scrub, player and export measurements, including the matched-size export
comparison, live in [`docs/performance.md`](docs/performance.md). The scrub
benchmark runs at the 1280×720 preview cap while the editor decodes at the drawn
preview box, so the benchmark is the worst case and the editor holds the last
frame while the next frame decodes. The MF path is the default; the FFmpeg stream
is the fallback. The hardware scaler differs from FFmpeg in chroma upsampling,
which is acceptable for scrubbing but not pixel-identical. The export comparison
is a pipeline comparison, not a language result: Rust runs the full compositor;
Odin runs an FFmpeg filter graph. Quality and SSIM caveats are in the
performance doc.

### Verified

`--smoke`, `--decode-test` (fixture, a real recording,
H.264 4:4:4, H.264 4:2:2, HEVC 8/10-bit `hvc1`, rotated with a display matrix,
anamorphic, and HEVC `hev1`; unsupported files fall back once), `--decode-compare`
(within the 6 % RMSE allowance on the Intel UHD 630 and the RTX 2060),
`--scrub-benchmark` (zero misses at the 1280×720 cap),
`--project-test`,
`--cap-project-test`, `--cap-write-test`, `--thumbs-test`, `--audio-test`,
`--av-sync-test` (play, pause/resume and a source-changing cut, within both
50 ms limits), `--player-test`
(60 s single clip, two contiguous 4 s clips, a 30 fps source and a two-source
cut: zero dropped frames at source rate), `--player-seek-test`
(seek target presented; replay from 0 with no follow-seek storm),
`--list-audio-devices`, `--rate-test`,
`--record-test` (10 s baseline and a 30 s run with a 1 s induced stall: exact
frame count and duration with bounded evictions), `scripts/check.ps1` (full
serial suite passes on the two-source cut project, including the staged reader,
second audio session and export),
and `--export-test` on silent, real-audio and mixed-audio
sources. The mixed export was checked in its real 2× segment and its silent
segment. Numbers for every case are in
[`docs/performance.md`](docs/performance.md).

### Known limits

- Export quality presets are not byte-matched to Rust.
- High-profile H.264 with B-frames fails the MF read at frame 0 and falls back
  to FFmpeg on the Intel UHD 630 (found with the generated fixture; a
  `-profile:v main -bf 0` file decodes). Export uses x264 `medium`/NVENC `p5`,
  which produce B-frames, so some exported files and real recordings have no
  hardware preview. Repro: encode with `-profile:v high -bf 2` and run
  `--decode-test` or `--decode-compare`; no fixture in the default suite covers
  it yet.

## Next steps

### 1. Harden the MF scrub backend

Why: the default path is hardware-only and must stay fast and boring across
real machines and files.

Done:

- Removed the CPU readback path. MF now requires a DXGI surface per sample;
  a non-DXGI sample is rejected once, logged once, and the source uses FFmpeg.
  `mf.open` refuses to start without DXVA, so there is no software MF mode.
- The disable is per file (FNV hash of the path), so one unsupported file no
  longer downgrades every later file.
- Added `--decode-compare`; it decodes five matching frames through MF and
  FFmpeg at the production preview width, reports RMSE/PSNR and fails above a
  6 % allowance. Both adapters are under the allowance.
- 300 alternating seeks over five regions of the fixture pass with zero misses.
  The editor decodes at the drawn preview box (typically narrower than the
  1280×720 cap) and holds the last frame while the next decodes. Current and
  historical scrub numbers are in
  [`docs/performance.md`](docs/performance.md).
- H.264 4:4:4, H.264 4:2:2 and HEVC without the OS extension fall back with one
  log line (4:4:4/4:2:2 fail at `ReadSample`; HEVC is rejected at open with
  `0xc00d5212`).
- The FFmpeg stream also passes 306 requests on the HEVC file; the session
  start seeks 1 ms early to keep the final frame seekable.
- Added `CAP_MF_ADAPTER=<index>` plus a one-line actual-adapter log. The
  primary adapter here is the Intel UHD 630; index 1 is the NVIDIA RTX 2060.
  Both are under the 6 % allowance; the measured RMSE is in
  [`docs/performance.md`](docs/performance.md).
- Regenerated a real rotated phone fixture with a 90° display matrix. MF rejects
  it once and FFmpeg decodes it at 405x720 in the preview box. The test exposed
  that two MF error paths returned string literals while callers freed them,
  corrupting the heap after the fallback; all MF errors are allocator-owned now.
  Anamorphic video plays through MF at 1080x540; the old rotated fixture had no
  rotation metadata and was replaced.
- Scrubbing no longer alternates between the JPEG filmstrip and exact frames:
  the filmstrip is the drag-start placeholder under a separate exact-frame
  overlay, exact frames are never swapped back to thumbnails, and the displayed
  imbuf is pinned in the cache. A release keeps the last exact frame until the
  player presents the seeked position. Exact frames are decoded at the drawn
  preview size (up to 1280x720) instead of a fixed 640 px, removing the visible
  softness during a scrub. A drag now shows the newest decoded frame even when
  the pointer has moved past it, and superseded MF decodes are delivered: the
  preview used to freeze during a fast seek-bound drag because every frame was
  rejected until the pointer stopped. The windowed GPU path updates at the
  decode rate; a fast seek-bound drag is GOP-preroll bound. The exact overlay is
  a streaming custom node, so a drag no longer adds atlas entries or relayouts
  the whole window. Cadence numbers are in
  [`docs/performance.md`](docs/performance.md).
- `scripts/check.ps1` runs the MF and FFmpeg scrub checks in the serial suite.

Remaining:

- Exercise HEVC with the Windows HEVC Video Extension installed (absent on this
  machine; installing it is a system change) and RDP/VM DXVA (not available
  here). The second-adapter row is now covered by `CAP_MF_ADAPTER`.
- Keep the no-pool decision unless the matrix shows steady-state seeks
  regressing: current seek median is ~Rust parity and the first seek is
  bounded by DXVA initialization.
- Convert MF scrub frames straight to a borrowed ARGB `BKImBuf` (the player's
  `read_next_argb` path) instead of RGB24 → PPM → `BK_imbuf_decode`. That
  removes a full-frame copy and the PPM parse at 1280x720; measure before
  changing the shipped width.

Done when: 300 alternating seeks across the fixture and a real recording have
zero failures; unsupported files fall back once; first seek is bounded; no drag
regression at the played-back preview size. This holds for every file and
adapter available on this machine; the HEVC-extension and RDP/VM rows remain
environment-blocked.

### 2. Preview playback: audio master clock, devices and player

Why: audio is the largest remaining editor-parity gap, especially for Cap
projects with separate tracks.

Done:

- The audio device clock is authoritative. `editor.playhead` follows
  `preview_audio_position()` (latency compensated). A custom BUI player node
  advances a QPC video clock, corrects it toward the audio position, and snaps
  only on large jumps (above 150 ms; normal audio callback quantization is
  filtered); it never decodes on the render thread. Without audio (or
  after the audio track is exhausted) the same clock drives the playhead.
- Playback start waits for the first player frame and starts the prepared audio
  against that position, so the initial offset stays small. Pause takes the
  audio position before stopping.
- Contiguous clips from the same source at the same speed share one audio
  session, so splits and trims across those cuts are gapless. When the current
  run ends within 2.5 s, the editor prepares the next source-changing run:
  `preview_audio_prepare` fills a second ring in the inactive session slot and
  `player_stage` opens, seeks and decodes one frame on a separate MF thread. At
  the boundary `preview_audio_activate_pending` flips the callback to the
  prebuffered slot without a device stop and `player_switch` swaps the staged
  reader and queues its frame, so no reader reopen, first-read or audio-restart
  stall remains. `CAP_PLAYER_STAGE=0` disables staging for diagnosis. The shared
  D3D11 immediate context is serialized across the player, staging and scrub
  readers. Cut timing is in [`docs/performance.md`](docs/performance.md).
- A backward start (replay after a seek or a scrub) marks the last presented
  frame stale. It stays on screen until the new position decodes, but it is
  excluded from follow feedback, so the player no longer requests a rewind seek
  on every UI frame and discard each decoded result. `--player-seek-test` now
  seeks to 5 s and replays from 0; it presents new frames without a follow-seek
  storm.
- The scrub overlay hides the player node, and the player draws relative to its
  node origin, so a scrub shows one contained frame instead of a stale player
  frame at the raster's top-left plus the overlay.
- Preview audio stop polls the FFmpeg pipe with `PeekNamedPipe` and keeps the
  process handle killable through `process_wait`. A pipe write end inherited by
  another child can therefore no longer block the UI thread while pausing, and
  the read loop still ends at EOF because it also watches for the child's exit.
  The worker clears `has_process` before it closes the handle, so a concurrent
  stop cannot kill a closed handle.
- Multi-track mixer: embedded source audio, Cap microphone and Cap system
  tracks are mixed in one FFmpeg graph with `adelay`, `amix`, `apad`, `atempo`
  and per-track gain. Missing tracks are skipped; mute and
  `micVolumeDb`/`systemVolumeDb` are read from `project-config.json`.
- Cap import reads segment `mic`/`system_audio` (and legacy top-level `audio`),
  probes audio-only files with ffprobe, and computes
  `start = display.start_time - audio.start_time`. `.capodin.json` persists the
  tracks as optional `mic*`/`system*` fields with version 1 compatibility.
- One shared miniaudio context enumerates and opens playback/capture devices.
  `--list-audio-devices`, `--audio-output`, `--mic-device` and
  `--system-device` are headless; the UI has Output/Mic/System dropdowns.
  Choices persist in `%APPDATA%\CapOdin\settings.json` and survive restart.
  System loopback resolves playback endpoints, as WASAPI requires.
- `--audio-test` now reports maximum clock error; `--av-sync-test` plays through
  the real editor loop and covers play, pause/resume and a source-changing cut
  when the timeline has one, with settle windows and a separately reported cut
  gap. `CAP_CUT_TIMING=1` prints timestamped cut diagnostics. The generated Cap
  mix fixture (missing display audio, 440 Hz mic + 880 Hz system) plays through
  the mixer.

Measured results for the audio clock, player cadence, the two-source cut and
the av-sync runs are in [`docs/performance.md`](docs/performance.md).

Remaining:

- The decode path stages each DXGI surface to CPU and packs ARGB, so its p95 is
  higher than Rust's. Import NV12 textures directly into BUI's D3D11 raster to
  remove the readback.
- The player is single-track; camera, overlays and multi-track compositing
  remain.
- Clip offsets from `project-config.json` are still ignored; only per-segment
  start times and gains are applied.
- Export does not yet mix Cap separate tracks; that belongs with items 4–5.

Done when: a 60 s clip stays within ~50 ms A/V drift through play, pause, seek
and a clip boundary; selected devices survive restart; Cap separate tracks are
audible. Met on the 1080p60 fixture with a sub-frame source switch (see
[`docs/performance.md`](docs/performance.md)); device choices persist in
`settings.json`; the Cap mic/system mix fixture is audible. Remaining items are
NV12 import, single-track compositing, clip offsets and export track mixing.

### 3. Bounded capture queue and system-audio timestamps

Why: recording must not drop or stretch frames when the encoder hiccups.

Done:

- Capture now copies due frames into a bounded queue (four ready slots plus two
  encoder-held buffers) and a dedicated encoder worker claims CFR output ticks,
  repeats the last frame for late ticks, and evicts the oldest queued frame when
  full. Capture never waits on the encoder.
- `CAP_RECORD_ENCODER_STALL_MS` injects one stall before the first write for the
  headless test. The baseline encodes every captured frame with zero drops; the
  stalled run keeps the exact CFR frame count and duration with bounded
  evictions. Numbers are in [`docs/performance.md`](docs/performance.md).
- Fixed the first queue implementation, which compared a capture-order index
  against the wall-clock output tick and dropped 896/897 baseline frames.
- Microphone and WASAPI loopback callbacks store their first-sample QPC offset
  from the device-start tick. At stop, the later stream is padded (or the
  earlier one trimmed) before mixing, and the muxed AAC track matched the run
  duration. Offsets are in [`docs/performance.md`](docs/performance.md).
- The system-audio device picker is shared with preview via
  `%APPDATA%\CapOdin\settings.json`.

Remaining:

- Crash-safe fragmented output/cleanup and a streaming audio writer; the ten
  minute in-memory buffers and one selected loopback endpoint remain.

Done when: `--record-test --record-seconds 30` under an induced encoder stall
keeps duration and frame count, with bounded memory and no capture-thread stall.
Met: duration and frame count held with bounded evictions and capture continuing
throughout; numbers are in [`docs/performance.md`](docs/performance.md).

### 4. Export compositor parity

Why: the FFmpeg graph is fast for cuts but cannot render the preview's
transitions, camera, cursor or overlays.

- Reuse the preview renderer/compositor for export, or port its layout,
  cursor/camera and transition model into the export path.
- Match preview and export frames on a test project; keep audio in sync.
- Preserve the current FFmpeg fast path for simple cuts if useful.

Done when: a project with a transition, camera and cursor renders identically
in preview and export, with audio and CFR.

### 5. Cap writer tracks and transitions

Why: **Save Cap…** is display-only, so round-tripping into the Rust Studio is
partial.

- Write separate display, microphone, system-audio and camera tracks.
- Write transitions and the project config fields the reader currently ignores.
- Keep the writer non-destructive and refuse to overwrite an existing project.

Done when: the Rust Cap app opens the written project, shows the same clips and
tracks, and plays the same mix.

### 6. Timeline polish

- Snap playhead/trim to zero, clip edges and the current playhead (Rust currently
  snaps to zero; extend deliberately).
- Add transition editing and camera placement after the export/camera model
  exists.

### 7. Regression and performance automation

Landed:

- `scripts/check.ps1` drives every check from `--list-tests --json`; the
  registry in `src/harness/harness.odin` carries each case's flag, tier, scope,
  JSON contract and media `source` kind, so `-Only` names, argument defaults and
  the check list no longer live in the script. Tier 0 runs one
  `odin test tools/test-all -all-packages` by default (`-Only <package>` still
  runs a single suite); tier 1 runs in `tools/headless`; tier 2 runs in the app
  binary. The script builds a small `cap-studio-list.exe` from `tools/headless`
  on first use and derives the `-Only` package list from each row's `package`
  field. The default tier 0 run uses `tools/test-all`, whose imported
  `SUITE_PATH` constants a `@(test)` compares with the registry. It builds once (`-SkipBuild` verifies the
  recorded mode and source freshness) and runs the tier in order strictly one at
  a time, with per-check `CAP_TEST_DIR`/`CAP_SETTINGS_PATH`, timeouts and no
  machine-wide process kill.
- Test arguments and gates have one home. `src/testargs` owns the defaults and
  the `--gate` list; `check.ps1` passes always-on `gates` as `--gate metric=max`
  (or `>=min`), adds `perf_gates` with `-Perf`, and the binary fails itself, so
  the PowerShell layer only reports the measured value.
  Tier 2 stays in Release because the player, seek, A/V and rate cases are
  real-time; `-Perf` enables the playback acceptance bars and passes
  `src/harness/thresholds.odin`, and a functional `-Only` selection builds Debug
  automatically (`-DebugBuild` forces it). App test bodies moved to
  `src/ui_tests.odin` (one
  table for smoke/shot/player/seek/A/V/rate), `src/capture_test.odin` and
  `src/rate_test.odin`; `main.odin` only wires them. `history.Stack` owns the
  undo/redo cap and clears redo on a new edit, shared by the editor and the
  headless `edit` runner.
- Pure policy moved out of `package main`: `audio_graph` (preview filter/mix
  strings and the atempo chain now shared with `export`), `preview_policy`
  (preview width, scrub rate/frame key/cache victim, audio start) and
  `capture_options` (fps/quality presets). Tier 0 is one aggregate build of
  every pure suite in about a second; the tier 0 pass including the registry
  build and self-test is ~3 s.
- Tier 0 now includes `editor-state` (timeline view math, hit testing, trim
  sessions, audio run boundaries and the cut transition), `options` (environment
  parsing) and `cli` (shared argument parsing). Tier 1 now includes `edit`
  (`--edit-test`): a trim, split, delete, undo and redo sequence plus a project
  round trip without a window.
- `editor.odin` now applies, rather than implements, the interaction state:
  `editor_state` owns the trim session (begin, update, commit/cancel), the audio
  run boundary, the next-run prepare candidate and the cut transition, so the
  trim and source-cut paths are unit-testable without a window. The BUI node,
  thumbnail and player effects stay in `editor.odin`.
- `scripts/check-selftest.ps1` tests the runner itself (Windows argument
  quoting, JSON result parsing and suite-summary parsing) and runs as part of a
  full tier 0 pass.
- Scheduling data now lives in the registry. `TEST_CONFIGS` in
  `src/harness/harness.odin` carries each case's `window`/`desktop` needs,
  `preferred` order, timeout, extra args, metric gates, optional wall budget and
  variant environment; the binary expands its `{Threshold}` placeholders from
  `src/harness/thresholds.odin` and emits the resolved args, timeout, wall and a
  structured `gate_list` (plus `perf_gate_list`); `check.ps1` matches each row's scope to the binary it was
  rebuilt against, and runs the `variant_of` rows (the two scrub backends) with
  their environment. The old `$variants`, `$gates`, `$timeouts`,
  `$preferredOrder` and per-case `switch` are gone, so adding a case is one
  spec row, one optional config row and its runner. A locked desktop now fails
  only the rows marked `desktop`, not the whole tier: `--test shot`, `commands`,
  `decode`, `decode-compare`, `encode`, `mux`, `scale` and `list-sources` still
  run on a locked or RDP machine.
- `--shot` is scheduled and gated (`drag_accepted >= 30`), and
  `--commands-test` is a new windowless editor case: it opens a fixture or
  project, drives `editor_split_at_playhead`, `editor_delete_selected`,
  `editor_undo`, `editor_set_speed`, the trim begin/drag/end session and
  `editor_save_project`, reopens the saved file and writes a PNG. That covers
  the editor command wiring that `--edit-test` bypasses by calling `model`
  directly, and runs without a window.
- Every app case now prints the JSON contract; `encode`, `mic`, `mux`, `record`,
  `scale`, `list-sources`, `audio` and `system-audio` moved from ad-hoc prints to
  `harness` results with metrics. `mux` is self-contained (it generates its WAV)
  because each scheduled check gets its own `CAP_TEST_DIR`.
- The audio-master playhead policy moved out of the BUI frame callback into
  `editor_state.playhead_step` (advance, stop-audio, follow-audio with restart,
  follow-wall, hold) with 12 table tests over the drain margins, pending start,
  starvation restart and wall-clock fallback. `editor.odin` now applies the
  returned action.
- `recorder/audio_align` (lead frames, pad/trim, mic/system mix, start ms) and
  `recorder/pacing` (CFR frame counts, encoder tick grid) are pure packages with
  tests; the WASAPI file and the capture worker call them.
- Build correctness: `build.ps1` keys `src/lib` to the BUI commit plus patch
  every time (a submodule bump no longer reuses stale libs), builds CMake under
  `.build/bui/<key>`, copies libs atomically, serializes the build/copy with a
  cache lock, and writes build info for the headless binary too.
  `check.ps1 -SkipBuild` verifies the headless source hashes and compares the
  recorded BUI key via `build.ps1 -PrintKey`. Unknown CLI arguments exit 2
  instead of opening the UI, and the two pure suites that leaked (Cap import and
  settings) now report no leaks, so the default tier-0 loop is quiet.
- Project, Cap-project and settings JSON now write through
  `os2.write_entire_file` (non-inheritable handles) instead of
  `core:os.write_entire_file`. The old handles were inherited by a concurrently
  spawned thumbnail FFmpeg child, which made the atomic save rename fail with
  `Permission_Denied` (reproduced as a ~30 % save failure in the new `commands`
  case).
- `src/harness/thresholds.odin` gates MF drag p95 <= 26 ms, FFmpeg drag p95 <= 50 ms
  at the 1280x720 preview cap (the editor decodes at the drawn box), zero player
  drops, player fps within 1% of the source, player seek within the
  test's 100 ms tolerance, and A/V clock/video-follow errors <= 50 ms. The
  values are passed to the test binary as `--gate` only with `-Perf`.
  `--decode-compare` uses the app's printed 6% RMSE allowance. These are
  ceilings for the 1080p60 fixture on the 2026-11-27 laptop baseline;
  re-baseline per machine/GPU and keep the thermal caveat.
- Region seek and export wall are recorded but not gated by default: the first
  MF seek includes DXVA initialization, and `--export-test` prints no wall time.
  `ScrubSeekGateMs` and `ExportMaxWallSeconds` opt in.
- First end-to-end run passes the whole scheduled suite. A `-OpenProject` run on
  the two-source cut project also passes, including the cut checks and export. The
  first run exposed a harness bug:
  PowerShell 5.1's `Start-Process -PassThru` reported no exit code, so every
  check was marked failed. The runner now uses `Diagnostics.Process` with
  asynchronous stream capture and reads `ExitCode` after `WaitForExit()`.
- The double-buffer cut path was verified with `-OpenProject` on the two-source
  cut: every scheduled check passes, including the staged reader and second audio
  session.
  The cut project is the regression for that path; the default single-fixture
  run never crosses a source boundary. Numbers are in
  [`docs/performance.md`](docs/performance.md).
- `check.ps1 -Only` now chooses the build mode from the registry: a functional
  selection (commands, decode, encode, mux, scale, list-sources, shot, smoke)
  builds Debug, while any selected `realtime` row (scrub, player, seek, A/V,
  rate, record) builds Release. `-Perf`/`-ReleaseBuild` force Release and
  `-DebugBuild` forces Debug. `commands` dropped from ~12 s to ~5 s total.
- `scripts/thresholds.psd1` is gone. `src/harness/thresholds.odin` owns the
  baseline numbers, `--list-tests --json` emits resolved `args`/`timeout`/`wall`
  plus structured `gate_list`/`perf_gate_list`, and `check.ps1` only schedules
  and reports. Always-on `gates` apply to every run; `perf_gates` apply with
  `-Perf`. `--all-tiers` lets the registry binary see tier 2 before the app is
  built.
- The scrub session lives in `editor_state`, the player queue and staging
  matches in `player_state`, and preview-audio slot/activation/position in
  `preview_audio_state`, all with tier-0 tests. `src/scene.frame_at` is the
  output-time frame plan consumed by preview and `scene.segments` is the shared
  clip-range projection consumed by export; a parity test samples both at segment
  boundaries and midpoints.
- The default suite now includes source-cut coverage: `av-sync-cut` (1080p cut
  project), `player-cut` (fast tiny cut project) and `export-cut` (tier 1). The
  always-on gates catch coarse drop/frame-rate/A/V/drag regressions without
  `-Perf`. A full `check.ps1 -SkipBuild -SkipBenchmarks` run passes on
  2026-11-28 across all tier 0-2 rows; `-Perf` player and av-sync-cut pass. The
  scrub p95 perf bar is thermal-sensitive (27.0 ms, then 22.1 ms on an immediate
  rerun); the always-gated non-Perf default is stable.
- Test-infrastructure hardening: `tools/test-all` references each suite's
  `SUITE_PATH` so a missing import is a compile error; `check.ps1` verifies
  required fixture sizes/hashes against the manifest; `-OdinOnly` refuses a
  stale `src/lib` via `.bui-key`; `scripts/quick.ps1` is the fast tier 0-1 plus
  windowless-app gate.

Remaining:

- Keep the tier-2 hardware suite on a local machine with a desktop, DXVA and an
  audio device; there is deliberately no GitHub CI. Tier 0 needs only Odin;
  tier 1 needs Odin and FFmpeg and runs without BUI (`build.ps1 -Headless`,
  `check.ps1 -Tier 1 -Headless`), because `export`, `cap_project`, `thumbs` and
  the shared tier-1 runners are BUI-free packages. Run the local fast gate with
  `scripts/quick.ps1`.

### 8. Packaging and docs

- Package `cap-studio.exe` with the FFmpeg DLLs, licenses and a short README.
- Document the local-only scope, known limits and Cap writer behavior.
- Keep `docs/architecture.md`, `editor.md`, `capture.md`, `rust-parity.md` and
  `performance.md` current with each milestone.

## Risks / open questions

- MF hardware/color behavior varies by GPU and driver; the hardware scaler's
  chroma difference at the preview cap is a scrubbing-only trade-off. The
  measured RMSE is in [`docs/performance.md`](docs/performance.md).
- `os2.process_start` spawns children with handle inheritance turned on
  (`CreateProcessW(inherit_handles = true)`) and is not serialized across the
  recorder, thumbs, export and decode workers. Handles opened by `core:os.open`
  are inheritable by default, so a child can hold an app file until it exits;
  this made project saves fail with `Permission_Denied` when a thumbnail FFmpeg
  child was inherited the temp file. JSON writers therefore use
  `os2.write_entire_file`, whose handles are non-inheritable. If intermittent
  pipe/stall issues appear, add a process-spawn lock or use non-inheritable
  pipes.
- The Cap writer format is underdocumented relative to the Rust reader; keep
  fixtures and an explicit ignored-fields list.
- Benchmark numbers are laptop-thermal-sensitive; always report build mode and
  interleave comparison runs.

## Commands

The full catalogue, including every headless mode and `CAP_*` override, is in
[`README.md`](README.md). Handoff commands:

```powershell
# fast loops (no app binary)
cd experiments/odin-studio
odin check src
odin check src/export -no-entry-point
odin test tools/test-all -all-packages
odin test src/model
odin test src/editor_state
odin test src/preview_policy

# fast agent gate: tier 0-1 plus the windowless app rows
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/quick.ps1

# release build
powershell -NoProfile -File experiments/odin-studio/build.ps1 -Release -NoRun

# tier 0-1 binary and registry
powershell -NoProfile -File experiments/odin-studio/build.ps1 -Headless -Release
.\experiments\odin-studio\.build\cap-studio-headless.exe --list-tests --json

# one registered case (tier 2 is Release; add -Perf for the bars and gates)
powershell -NoProfile -File experiments/odin-studio/scripts/check.ps1 -Only export-unit
powershell -NoProfile -File experiments/odin-studio/scripts/check.ps1 -Only decode -DebugBuild
powershell -NoProfile -File experiments/odin-studio/scripts/check.ps1 -Only player -Perf

# one-command serial suite (Release correctness; add -Perf for the gates)
powershell -NoProfile -ExecutionPolicy Bypass -File experiments/odin-studio/scripts/check.ps1 -SkipBuild
```

## References

- `README.md` — features, build, headless checks, user-facing limits.
- `docs/architecture.md` — capture/editor/export architecture and design
  rationale.
- `docs/editor.md` — timeline, project, export, tests.
- `docs/capture.md` — display/window/area/cursor/encoder design.
- `docs/rust-parity.md` — comparison with the Rust Studio.
- `docs/performance.md` — scrub and export probes, caveats.
- `docs/mf-interop.md` — MF COM/DXVA reference and staging readback.
- `docs/mf-baseline.md` — FFmpeg restart decomposition.
- `docs/ffmpeg-warm-baseline.md` — alternative in-process libav probe.
