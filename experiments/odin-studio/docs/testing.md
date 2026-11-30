# Testing and the agent loop

This file is the single home for the test architecture: tiers, the registry, the
gate contract, isolation, build modes and fixtures. `README.md` lists features
and commands, `plan.md` holds milestones, `docs/architecture.md` holds design
rationale. Do not restate the mechanics below in those files.

Goal: an agent validates the cheapest thing that can fail. Odin has no
incremental compilation, so package boundaries are not a build-time
optimisation: the whole app type-checks in ~0.3 s and a Debug build including
the script and source hashing takes ~3 s on the reference machine. The
boundaries exist so logic can live in a package with `@(test)` and so a lane can
run without BUI, MSVC, a GPU or a window.

## Tiers

| Tier | Entry point | Runs in | Cost | Needs |
|---|---|---|---|---|
| 0 | `odin test tools/test-all -all-packages` | one process, all pure suites | ~2 s | Odin |
| 0 | `check.ps1 -Tier 0` | registry build, tier 0, runner self-test | ~3 s | Odin |
| 1 | `check.ps1 -Tier 1 -Headless` | `cap-studio-headless.exe` | ~10 s | Odin, FFmpeg |
| 2 | `check.ps1` | `cap-studio.exe` | serial, ~30-80 s | BUI build, GPU; window and audio for some rows |

- Tier 0 packages are real packages with `@(test)` procs beside the code. They
  import no `bui`, no `core:sys/windows`, no win32 bindings and no child
  process, so they run without a window, GPU, audio device or media tool.
  `src/suite` is the first exception: it
  imports `os2` to spawn rows, and its tests cover only selection, argument
  construction and result parsing. `src/child` is the second: it spawns
  `cmd.exe` in its own tests, so tier 0 needs Windows, and it is the only
  package allowed to call `os2.process_start`; the aggregate also scans the
  source for direct spawns and inheritable `core:os.open` calls.
  `src/playback_engine` is the first tier-0 suite over a driver: it scripts a
  fake `Reader` and an explicit clock, so the player open/seek/read pump, queue
  limit, staged cut and selection fail in milliseconds without a window.
  `src/media` tests the source port and fallback with fakes; `src/ppm` tests
  PPM framing and ARGB packing without a process; `src/audio_ring` tests
  wrap, zero-fill and starvation without a device; `src/audio_sink` tests the
  playback device state machine (open/start/stop, latency and position) with a
  fake adapter; `src/scrub` scripts a fake `media.Source` for request/cache/
  prefetch, session reuse, failed-request retry and geometry/backend/EOF
  handling; `src/preview_audio_engine` scripts a fake audio reader and a fake
  sink for play/prebuffer, prepare/activate, stop/join, position and spawn
  failure. `src/media_ffmpeg` is a registered tier-0 suite over `ppm` (PPM
  framing, reads and end of stream); the tier-1 rows exercise the process path.
  `src/recorder/session_state` plans a capture session's start and stop (fps
  clamp, output size, audio trim and channel choice, note precedence) without a
  device, thread or process.
  `src/recorder/session_engine` runs that start/stop sequence over ports: the
  capture handshake and timeout, encoder and loop setup, audio start, ordered
  partial-release on failure, path naming, audio alignment and mux/rename
  cleanup. Its fake table scripts every failure leg, so the recorder's ordering
  is tier 0. `src/app_actions` owns the source picker (selection clamps, refresh
  identity, missing-source status). `src/job` owns the background job lifecycle
  (start/finish/take-once, cancel latch, owned strings, elapsed clock) and the
  autosave policy. `src/child.run_capture` collects a child's stdout/stderr and
  closes its process handle.
  `src/recorder/loop` scripts a synthetic frame source and a counting sink for
  the capture/encoder pacing, eviction and frame-repeat decisions.
  `src/capture_geometry` covers capture rectangles, display overlap, crop and the
  RGBA fit without a device; `src/mf/format` covers the Media Foundation frame
  index, PAR output size and ARGB/RGB24 row packing without a GPU;
  `src/editor_state.tick_plan` scripts a playing tick for the pause,
  prepare, audio-start, playhead-step and cut-selection order.
  `src/render_check` compares RGBA buffers and builds diff images for the
  golden render row.
- Tier 1 is `src/headless` over BUI-free packages (`export`, `cap_project`,
  `thumbs`, `model`, `scene`, `media`, `media_ffmpeg`, `scrub`,
  `preview_audio_engine`); `build.ps1 -Headless` links no `src/lib`. Tier 1 now
  includes `decode-ffmpeg` (the FFmpeg source port against a fixture),
  `player-engine` (the player pump and fallback over that source, with no
  window or GPU), `scrub-engine` (the scrub cache over the same source,
  including an open-fallback and a read-fallback case) and
  `preview-audio-engine` (the preview audio pump and a prepared cut over the
  real FFmpeg reader with a simulated sink), and `record-engine` (the capture
  and encoder loop over a synthetic frame source and a counting sink, with an
  injected stall; no capture device, window or GPU). The `export` and
  `export-cut` rows
  also decode three frames from the rendered file and from the source frame the
  scene plan names at the same time: `rmse_src` is the worst difference,
  `ab_diff` compares the first and last sample so a cut between two sources
  cannot silently export one of them, `out_luma` catches a black render and
  `audio_db` catches a silent mix. The `cap-project` row only runs with
  `-CapProject <dir>` (a manual external fixture), while `cap-write` covers the
  writer→reader round trip from the video fixture.
- Tier 2 is the app binary. Windowless rows (`commands`, `lifecycle`, `ui`,
  `shot`, `render`, `decode`, `decode-compare`, `scrub`, `encode`, `mux`,
  `list-sources`, `audio`, `mic`, `system-audio`,
  `list-audio-devices`) run with a locked desktop; rows marked `desktop` need an
  unlocked interactive desktop. `audio`, `mic`, `system-audio` and
  `list-audio-devices` still need a real device, and report `SKIP` instead of a
  failure when the device is missing. `lifecycle` opens and unloads a project
  repeatedly after a warmup and gates on live media, player, scrub and
  thumbnail resources returning to zero. `ui` dispatches real clicks and
  changes against the built windowless UI: source toggles, record guards with no
  capture source, and the device dropdowns against an isolated settings file.
- `scripts/quick.ps1` runs tier 0-1 plus the windowless app rows (`commands`,
  `lifecycle`, `ui`, `shot`, `render`, `encode`, `mux`,
  `list-sources`) in about 24 s. It passes `-DenySkips` to the windowless app
  invocation, so a row that skips there fails the quick gate. Use it before a
  windowed run.
- A pure suite is also runnable alone: `odin test src/model`. Use that only to
  isolate a suspected cross-suite collision; the aggregate is one build and one
  process.

## Correctness scale versus measurement scale

A default run answers "did this change break anything". A `-Perf` run answers
"how fast is it". Regressions should fail in the default run; the numbers that
are only meaningful at acceptance size belong to `-Perf`.

Registry rows therefore come in two scales:

- The default row uses a small fixture and a short run so the whole suite stays
  cheap (a 3 s cut project, a 3 s playback window). Its `gates` are coarse
  correctness bounds, and they apply on every run.
- The measurement row is a `variant_of` row: same runner, longer `args`, and
  `perf_gates` carrying the acceptance ceilings. `check.ps1 -Perf` selects it in
  place of the default row; a plain run never schedules it.

Do not make a correctness check depend on a 30 s 1080p export or a 12 s
playback. If a bound is only reachable at acceptance size, it is a `perf_gate`.

Thresholds (frame budgets, latency ceilings, timeouts that scale with a run
length) live in `src/harness/thresholds.odin` and are referenced as
`{Name}` placeholders in the registry. `src/testargs` owns the numeric defaults
and the `--gate` list. A registry test asserts every placeholder resolves, so a
typo fails at `odin test src/harness` instead of at run time.

## The registry

`src/harness/harness.odin` is the machine-readable inventory. A case is three
things:

1. A `TEST_SPECS` row: `name`, `flag`, `tier`, `scope`, `package_path`,
   `needs`, `summary`, `json`, `source`.
2. A `TEST_CONFIGS` row when it needs scheduling data: `window`, `desktop`,
   `preferred`, `realtime`, `timeout`, `args`, `gates`, `perf_gates`, `wall`,
   `variant_of`, `variant_env`.
3. A runner in the table for its scope: `tools/test-all` for a pure suite,
   `src/headless/runners.odin` for tier 1, `src/ui_tests.odin` or
   `src/runners.odin` for tier 2, or a `variant_of` row reusing a base runner.

`scope` is the tier boundary (`package`, `headless`, `app`) and `check.ps1`
matches each row to the binary it built. `source` selects the media argument:
`none`, `file`, `compare_file`, `cap_project`, `file_or_project`,
`cut_project`, `tiny_cut_project`, `tiny_file`. The two cut sources are the
source-changing regression for `player-cut`, `av-sync-cut` and `export-cut`; a
single-fixture run never crosses a source boundary. `tiny_file` is the 2 s
320x180 clip, so a correctness export does not pay for a 30 s 1080p encode.

`variant_of` re-runs another row's runner with `variant_env`
(`CAP_SCRUB_DECODER=ffmpeg` for the fallback scrub) or with the measurement
scale. It is data, not a branch in `check.ps1`. A measurement row reports under
its base case name, so `-Only player -Perf` still selects it and the summary
stays comparable between runs.

`--list-tests --json` is the contract between the registry and the PowerShell
launcher; `src/suite` reads the same tables directly: tier, scope, package,
needs, summary, source, resolved `args`/`timeout`/`wall`, raw `gates`,
structured `gate_list`/`perf_gate_list`, `variant_of`, `variant_env`.
`--all-tiers` makes the tier 0-1 binary list tier 2 as well. `--test <name>`
runs one case.

Registry tests keep the tables honest: every config names a spec, every app and
headless spec has a config and a runner, names and flags are unique, variants
match their base tier and scope, and `tools/test-all` imports every registered
suite. `validate_registry` fails the binary if a runner and a row disagree.

## Gates

The test binary is authoritative. It prints one JSON line per case:

```
{"test":"player","tier":2,"ok":true,"seconds":...,"metrics":{"fps":59.8},"detail":""}
```

A skipped row is not a failure and appends `"skip":true,"skip_reason":"..."`.
The binary exits nonzero on failure. `--run-suite` schedules, times out and
reports; it does not decide pass/fail.

- `--gate name=max` fails above the value, `--gate name>=min` fails below it.
- A gate naming a metric the case did not emit fails as `gate name missing`, so a
  renamed metric or a dropped print is a failure, not a silent pass.
- Registry `gates` apply to every run; `perf_gates` only with `-Perf`.
- `?` prefixes an optional gate (`?max_seek_ms={ScrubSeekGateMs}`) that is
  omitted while its threshold is zero.
- Thresholds are resolved in `src/harness`, so neither the suite nor the
  PowerShell launcher duplicates a number.

### Skips

A missing device produces `SKIP`, not `PASS` or `FAIL`: the runner calls
`test_skip` before any measurement and the suite reports the reason. A skip
never satisfies a gate (gates are not evaluated, and the row has no metrics),
and the summary still prints `Overall: PASS` while the row stays visible; a
non-zero skip count is appended as `Overall: PASS (n skipped)` in the console
and `summary.txt`. `--deny-skips` turns every skip into a failure, for a machine
that is expected to have the hardware; `check.ps1 -Perf` and
`check.ps1 -DenySkips` pass it, so an acceptance run or a gate that expects the
hardware cannot pass on a missing device or a window that never drew. A skip
after a recorded failure reports the failure instead of hiding it. A windowed
row whose frame callbacks stay below the drawing rate with nothing presented
reports the same skip (`window_not_drawing`), instead of a decode failure an
agent has to interpret from `calls`.

## Adding a case

1. Put the decision in a package with `@(test)` if it can be pure; otherwise use
   the lowest tier that can exercise it.
2. Add the `TEST_SPECS` row and, if needed, the `TEST_CONFIGS` row.
3. Add the runner (or a `variant_of` row) in the matching table.
4. If it is a pure suite, import the package in `tools/test-all` and add its
   `SUITE_PATH`.
5. Add the export ceiling to `src/harness/thresholds.odin` only if it is a
   number, not a boolean.
6. If it needs media, add the fixture to `scripts/fixtures.ps1` and the manifest,
   then regenerate with `scripts/fixtures.ps1`.
7. If it renders a scene, add the scene to `src/render_test.odin`, record the
   golden with `check.ps1 -Only render -UpdateGoldens`, and add its `_pct` and
   `_max_delta` gates to the `render` config.

A new case edits no scheduler: `src/suite` and `check.ps1` both read the
registry, and a `variant_of` row reuses its base runner.

## Isolation and parallel agents

Every scheduled case gets its own directory and settings file:

- `CAP_TEST_DIR` — artifacts (exports, PNGs, WAVs, projects). Use it, never a
  bare relative path, and give each suite a unique filename.
- `CAP_SETTINGS_PATH` — device settings, so a test never writes the developer's
  `%APPDATA%\CapOdin\settings.json`.
- `CAP_BUILD_DIR` — build output, so two agents do not share `.build`.
- `CAP_GOLDENS_DIR` — the golden image directory for the `render` row; it is an
  input, so a run never writes a baseline unless `CAP_UPDATE_GOLDENS` is set.

`--run-suite` kills only the PID tree it started, so two agents can run tier 0/1
concurrently in different worktrees. Serialize tier 2 builds and every
benchmark: never run two GPU-heavy or timed cases at once. The scripts enforce
the shared resources with named mutexes: a non-headless `build.ps1` takes a lock
scoped to its resolved build directory (so separate `CAP_BUILD_DIR`s do not
contend), `check.ps1` takes the same kind of per-build-dir lock while it builds
and reads the registry binary, `check.ps1` takes a fixture-directory lock while
it generates missing fixtures, and `check.ps1 -Perf` takes one fixed
machine-wide lock. The build locks and the perf lock fail fast with an
agent-specific message; pass `-LockWait <seconds>` to wait instead, and
`check.ps1` forwards it to `build.ps1`. The registry/check lock and the fixture
lock wait up to 120 s regardless, because the registry build is a single link
and failing a launcher there is never useful.
Tier 0/1 headless builds take the same per-build-dir `build-` lock as the app
build, so the registry refresh and a concurrent `build.ps1 -Headless` cannot
write the same binary. Concurrent builds still assume a stable source tree;
give each agent its own worktree while another is editing.

Tier 0 suites run in parallel in one process. Do not mutate a package global in
a test and do not give two suites the same output filename. `-Only <package>`
restores per-package isolation when a collision is suspected.

## Builds and staleness

- `build.ps1 -NoRun` builds the app; `-Release` selects `-o:speed`;
  `-OdinOnly` rebuilds only Odin against an existing `src/lib`.
- `build.ps1 -Headless` builds `cap-studio-headless.exe` with no BUI, MSVC or
  `src/lib`.
- `build.ps1 -PrintKey` prints the BUI library key the next build would record.
- `build.ps1` writes `<exe>.mode`, `cap-studio.buildinfo` (source hashes) and
  `cap-studio.buildkey` next to the binary.
- `check.ps1` refreshes the same `cap-studio-headless.exe` it will run (under the
  per-build-dir registry lock, using the source staleness rule) and writes the
  same `.mode`/`.buildinfo` record, so the registry and the tier-1 lane share one
  binary per build directory. With `-Headless -SkipBuild` it never rebuilds the
  binary it is about to test.
- `check.ps1 -SkipBuild` fails instead of reusing a stale binary: it compares the
  recorded mode, the BUI key and the source hashes. The recorded mode must match
  the mode the current selection would build. A skipped build passes its state to
  `--run-suite`, so `summary.txt` still records whether the binary was built this
  run or verified by `-SkipBuild`.
- `-Only` picks the mode for you: a selection containing a `realtime` row builds
  Release, a functional selection builds Debug. `-Perf` and `-ReleaseBuild`
  force Release, `-DebugBuild` forces Debug. Debug builds are not performance
  evidence.
- `-LockWait <seconds>` makes `build.ps1`, the app build `check.ps1` starts, or a
  `-Perf` run wait for the lock instead of failing fast; the default is 0 (fail
  with a message). The registry/check and fixture locks wait up to 120 s
  regardless.
- `check.ps1 -UpdateGoldens` sets `CAP_UPDATE_GOLDENS=1` for the run, so the
  `render` row rewrites `goldens/render/*.png` instead of comparing. Commit the
  changed PNGs with the scene change.

## Fixtures

`scripts/fixtures.ps1` generates `.build/fixtures/` and refreshes
`scripts/fixtures.manifest.json`. Do not hand-edit either. `check.ps1` verifies
the required sizes and SHA-256 hashes before a run and fails with a regenerate
hint; `-Verify` also probes the media. The sync pair is Main profile without
B-frames to match the capture encoder, and `bars-1080p60.mp4` is the low
frequency content for the MF-vs-FFmpeg comparison. `tiny-b-320x180-30.mp4` is
SMPTE bars rather than a copy of the testsrc2 clip, so the tiny cut project has
two visibly different sources and its export can prove the source change.

## Goldens

The `render` row rasterizes the app offscreen with `BUI_raster_create` and
`BK_render`, so it needs the app binary and a working D3D11 raster but no window,
desktop or media. It sets a fixed source/device list and a synthetic two-clip
timeline, then compares four scenes (`empty`, `timeline`, `zoom`, `trim`) with
`goldens/render/*.png`. Each scene reports `<scene>_pct` and `<scene>_max_delta`;
the default gates allow 0.35 % changed pixels and a 128 channel delta, which
absorbs font and rounding noise but fails a layout or colour change.

A failure writes `render-<scene>.png` and `render-<scene>-diff.png` under the
case directory and names both paths in the result detail. A missing baseline
fails with the `-UpdateGoldens` hint. Goldens are per machine and per raster
adapter; regenerate them after a theme, font or BUI change, and commit them with
the scene change. They are not a substitute for a windowed row: playback,
device and camera behaviour still needs the hardware tiers.

## Reading a failure

`--run-suite` writes `summary.txt` plus `<case>.out.log` / `<case>.err.log`
under the suite directory (`.build/checks/<timestamp>/` when `check.ps1` picks
it). The summary carries the measured value and the limit for every row.
`smoke` is the GPU check: `gpu`, `gpu_wait_ms` and `frames` show whether BUI's
D3D11 raster attached, and `-Perf` gates `gpu>=1`. A windowed playback row that
reports few frame callbacks presented nothing because its window was throttled,
not because decode failed; check `calls` before blaming the decoder.
`CAP_DIAG=1` truncates the app logs and writes per-stage lines under
`%APPDATA%\CapOdin`; use it to find a hang, never to compare frame rates.

## The suite runner (`--run-suite`)

`src/suite` owns the scheduling loop: row selection, argument construction,
one child per row, the per-row timeout, result parsing and the report. Both
binaries expose it and re-spawn `os.args[0]` for each row, so the app binary
runs headless and app rows and the headless binary runs headless rows only.

```powershell
cap-studio.exe --run-suite --suite-tier 1 --only project,export `
    --fixture .build/fixtures/tiny-320x180-30.mp4 --suite-out .build/checks/manual
```

| Flag | Meaning |
|---|---|
| `--suite-tier 0\|1\|2` | highest tier to schedule (default 2); tier 0 has no binary rows |
| `--only a,b` | case-insensitive check names; a perf row is named after its base |
| `--fixture <path>` | `file` source and the directory for the derived fixtures |
| `--open-project <path>` | `file_or_project` and `cut_project` source |
| `--cap-project <path>` | `cap_project` source and the `cap-project` row |
| `--perf` | select `perf_scale` rows and pass `--perf` plus the perf gates |
| `--skip-benchmarks` | drop the base `scrub` rows unless `--only` names one |
| `--desktop-locked` | report `desktop` rows as failures without spawning them |
| `--deny-skips` | report a skipped row as a failure |
| `--suite-out <dir>` | run directory for logs and `summary.txt` |
| `--suite-json` | print the result as one JSON object instead of the table |
| `--export-bpp <value>` | `CAP_EXPORT_BPP` for the export rows |
| `--player-seconds`, `--av-sync-seconds` | threshold placeholders for the perf rows |

Selection reproduces the registry data, not per-case branches: a `variant_of`
row is appended to its base (for example `scrub-ffmpeg`), and a `perf_scale`
row replaces its base when `--perf` is set, inheriting the base `desktop` and
`preferred` flags. `preferred` rows run first. Each row gets `--test <name>`,
the source argument from its `source` kind, its resolved `args`, and one
`--gate name=max` / `--gate name>=min` per always gate plus its perf gates
under `--perf`. The child receives its own `CAP_TEST_DIR` and
`CAP_SETTINGS_PATH`, inherits the parent environment minus the per-variant
variables it does not set, and is killed by PID tree on timeout.

A row the current binary cannot run is an error, not a silent skip: the
headless binary refuses app rows and unknown `--only` names exit nonzero. The
console prints the `CHECK/RESULT/SEC/MEASURED/LIMIT` table, the details, the
log names and `Overall: PASS|FAIL`; `summary.txt` carries the same report with
the resolved fixture, project and gate mode.

The PowerShell layer keeps only what cannot move: parameter parsing,
`CAP_BUILD_DIR`/exe and fixture path resolution, build-mode selection from
`--list-tests --json`, the tier 0 package runs, the runner self-test, fixture
generation and hash verification, desktop-lock detection, build invocation and
the `-SkipBuild` mode/BUI-key/source-hash check. It then calls `--run-suite`
and passes its exit code through.

`scripts/check-selftest.ps1` tests the remaining helpers (argument quoting,
build-mode selection, staleness messages and the tier 0 summary parse). It
runs as part of a full tier 0 pass; run it directly after editing
`scripts/CheckLib.ps1`.
