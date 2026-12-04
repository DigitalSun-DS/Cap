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
| 0 | `check.ps1 -Tier 0` | registry build, tier 0, both vet configurations, aggregate check, self-tests | ~5 s | Odin |
| 1 | `check.ps1 -Tier 1 -Headless` | `cap-studio-headless.exe` | ~10 s | Odin, FFmpeg |
| 1 | `check.ps1 -Only render` and the windowless app rows | the `-Suite` app build, no window or GPU work | ~3 s | BUI build |
| 2 | `check.ps1` | the `-Suite` app build (suite host) | serial, ~30-80 s (~2-3 min with `-Perf`) | BUI build, GPU; window and audio for some rows |

`scope` in the registry selects the binary and `tier` the needs class, so a
`software` app row runs in the app binary with a locked desktop.

- Tier 0 packages are real packages with `@(test)` procs beside the code. A
  registered suite is `.Pure` when it needs no BUI, GPU, window, audio device or
  media tool; `Pure` does not mean the package imports no OS or process code.
  `tools/test-all/purity_test.odin` enforces the actual rule: a suite's package
  may not import the BUI, `core:sys/` or `vendor:` trees, and every `src`
  package it imports must itself be registered. The packages that import
  `../child` include `src/ffmpeg`, `src/export`, `src/media_ffmpeg`,
  `src/headless`, `src/preview_audio_engine`, `src/recorder`, `src/thumbs` and
  `src/suite`; `ffmpeg`, `export`, `media-ffmpeg`, `preview-audio` and `suite`
  are registered `.Pure` suites, so a process import does not make a suite
  impure. The inventory is the registry, not this file: `--list-tests --json`
  prints every `scope: package` row, and the generated aggregate imports them
  and fails when a registered suite is missing from it.
  The aggregate also scans the source for direct spawns and inheritable
  `core:os.open` calls. `src/child` is the only package allowed to call
  `os2.process_start`; it spawns `cmd.exe` in its own tests, so tier 0 needs
  Windows.
- A package whose decision needs a device or a worker owns a port struct, and
  its suite scripts that port with fakes: `media.Source`, the player `Reader`,
  `audio_sink.Port`, the preview audio reader and sink, the scrub
  `media.Source`, the composite layer decoders, the recorder
  `session_engine.Ports` table, `recorder/loop`'s
  frame source and sink, and `job.Port`. A decision that needs no device gets no
  fake at all. The fake lives in the package's own `_test.odin` (Odin cannot
  share test-only code across packages), so each package scripts only what its
  own decisions observe.
- `check.ps1 -Tier 0` runs, in order: `odin test tools/test-all -all-packages`
  with `-vet`, `odin check src -vet` in the release configuration,
  `odin check src -vet -vet-unused-procedures -vet-packages:main -define:SUITE=true`
  in the suite configuration,
  `odin check tools/headless -vet -vet-unused-procedures -vet-packages:main`,
  `odin run tools/gen-aggregate -- -check`, and `scripts/check-selftest.ps1`,
  which also runs `scripts/affected.ps1 -SelfTest`. An unused import, a shadowed
  local or a dead proc therefore fails the cheapest lane instead of
  accumulating, and the same source is checked both without and with the suite
  surface. `src/bui` discards its `bui_core` foreign import on purpose:
  `bui_kit` links it and this subset binds no symbol from it.
- Tier 1 is `src/headless` over BUI-free packages (`export`, `cap_project`,
  `thumbs`, `model`, `scene`, `media`, `media_ffmpeg`, `scrub`,
  `preview_audio_engine`); `build.ps1 -Headless` links no `src/lib`. Tier 1 now
  includes `decode-ffmpeg` (the FFmpeg source-port diagnostic against a
  fixture), `player-engine` (the player pump over that diagnostic source, with no
  window or GPU), `scrub-engine` (the scrub cache's `gpu=false` ARGB diagnostic
  path; the app's MF scrub path is the texture path) and
  `preview-audio-engine` (the preview audio pump and a prepared cut over the
  real FFmpeg reader with a simulated sink), and `record-engine` (the capture
  and encoder loop over a synthetic frame source and a counting sink, with an
  injected stall; no capture device, window or GPU). `multi-track` loads the
  schema v2 project with two media and two audio tracks, saves it, reloads it
  and checks per-track frame/segment parity. The `export` and
  `export-cut` rows
  also decode three frames from the rendered file and from the source frame the
  scene plan names at the same time: `rmse_src` is the worst difference,
  `ab_diff` compares the first and last sample so a cut between two sources
  cannot silently export one of them, `out_luma` catches a black render and
  `audio_db` catches a silent mix. `export-multi` exports the two-media/two-audio
  project and gates `rmse_src=0.05` against the top layer `scene.frame_at`
  returns (Video 2) plus `audio_db>=-20`: without the overlay the render cannot
  match that layer, and the 0.5/0.75-gain track mix measures -17.1 dB so a
  dropped audio track fails instead of only turning quiet. Video 2 covers Video 1
  for the whole timeline, so the row proves the full-length top overlay, not a
  partial span or the coverage skip; the tier-0 graph tests cover the offsets,
  spans and speed retime. `export-pad` runs a 2 s program against a 3 s upper
  layer and gates `pads_audio>=1`, `duration_s>=2.9` and `audio_s>=2.9`, so the
  real `tpad`/`apad` path cannot silently regress; `export-cover` exports three
  media tracks whose middle layer is fully covered and gates `layers=1` and
  `dropped_layers=1` (plan layers, not draws), so the skip is proven with real
  decoders. `export-zoom` exports the same multi-track project (its 2x glide is
  active for 0.2–1.8 s) and gates `zoom_chunks>=1` plus `zoom_src_min=0.3`; its
  chunks are one frame each, so the row also exercises the concat padding and
  clone select. Its truth samples the planned chunk crop and compares 8x8 block
  means, so a wrong framing fails without punishing FFmpeg's own rescale. The
  `export-multi` fixture's audio tracks are single clips at zero,
  so that row proves the sum, not the placement;
  placement was checked by hand against the bundled FFmpeg with
  `-filter_complex "...adelay=1000:all=1..." -map "[aoutmix]" -f null` plus
  `silencedetect`, which reported 0–1 s silent for a clip at output 1.0 s. The
  `cap-project` row only runs with
  `-CapProject <dir>` (a manual external fixture), while `cap-write` covers the
  writer→reader round trip from the video fixture.
- Tier 2 is the `-Suite` app binary (the suite host). Windowless rows
  (`commands`, `lifecycle`, `ui`, `export-ui`, `shot`, `shot-zoom`, `render`, `render-core`, `export-gpu`, `export-parity`, `decode`,
  `decode-compare`, `composite-pool`, `scrub`, `encode`,
  `mux`, `list-sources`, `audio`, `mic`, `system-audio`,
  `list-audio-devices`) run with a locked desktop; rows marked `desktop` need an
  unlocked interactive desktop. `audio`, `mic`, `system-audio` and
  `list-audio-devices` still need a real device, and report `SKIP` instead of a
  failure when the device is missing. `encode` and `record` need a hardware H.264
  encoder and also report `SKIP` when none is available. `lifecycle` opens and unloads a project
  repeatedly after a warmup and gates on live media, player, scrub and
  thumbnail resources returning to zero. `lifecycle-multi` is the windowed
  sibling: it plays the two-media-track project until the compositor pool opens
  a real reader, unloads, and requires `composite_readers=0` and
  `live_leaks=0`; the windowless `lifecycle` never plays, so it cannot gate the
  pool. `composite-pool` drives two real MF readers over that same project at
  one output time and one frame later, with no window: both layer textures must
  be valid and distinct, both keys must swap, each target must be read once,
  and shutdown must release both readers. The same row checks the draw plan
  against those real frames: an opaque top layer is a single blit and a
  translucent top layer draws both, so the opaque-layer skip is covered without
  a window. It also resolves the project's zoom region through the real loader
  and the cursor samples (`zoom_scale>=1.5`, `zoom_travel>=0.1`), so the fixture
  and anchor resolver are gated even with a locked desktop. `render-core` is the
  windowless D3D11 render-core row: it opens the shared `mf` device, builds the
  pure `render` graph for an opaque+translucent pair, a zoom crop and a
  translucent layer over the fill, renders each offscreen at 320×180, checks
  their pixel content and compares committed goldens. It fails, rather than skipping, when the floor GPU or D3D11 device is
  absent; `render-plan` is the tier-0 pure suite for the same graph, adapter and
  color decisions. `export-gpu` is the windowless GPU export-host row: it pins
  the discrete adapter, requires a hardware H.264 encoder there, exports the
  tiny fixture through the render core → NV12 → SinkWriter into a staged MP4,
  muxes the fixture's audio through the FFmpeg audio mix into the AAC stream,
  and gates `frames>=55`, `duration_s>=1.9`, `rmse=0.06`, `zoom_rmse=0.08`,
  `zoom_src_min=0.3`, `out_luma>=0.02`, `audio_db>=-40`, `audio_s>=1.9` and
  `cancel_clean>=1`. The content check decodes the output at full size and
  compares it with the source at 1.0 s, then decodes the 2x zoom requested at
  1.5 s and compares the preview-resolved crop against the same rect of the
  source. `zoom_src_min` is the resolved viewport area (a maximum gate, 0.25 at
  2x) that proves the row exercised an active zoom; `zoom_rmse` is the check
  that the exported pixels match the preview-resolved crop. The audio level is
  decoded from the output, so a silently dropped stream
  fails the row instead of only shrinking the file; `audio_frames` reports the
  PCM frames written to the encoder. `cancel_clean` runs a pre-cancelled
  control and requires neither a destination nor a `.partial` file;
  `live_cancel_clean` cancels after the first frame from another thread, so the
  audio child is live, and requires the same clean state plus the removed audio
  filter script. It reports
  `mf_users` balance and `staged_clean`, so a leaked reader or staging file
  fails the row. `export-parity` is the preview/export parity row: it exports
  the same fixture, then decodes the output at 1.0 s and 1.5 s and compares
  each frame against a preview-policy render at the same output time, gating
  `frames>=55`, `parity_rmse=0.07`, `zoom_parity_rmse=0.07` and `mf_users=0`.
  The parity render opens the display adapter (`Auto`, the default adapter
  because the export host has already shut MF down), resolves the frame and
  zoom view through `scene.frame_at`/`scene.zoom_view_for` (identity when the
  zoom is inactive, as the player does), decodes every frame layer at its
  layer source time (the fixture is one media track, so this is the program
  layer), and runs the same `render.build`/`render_gpu.render_frame` the
  player runs before reading the target back. It therefore compares the
  encoded picture against a preview-policy render at export resolution, not
  against the player itself and not against the source pixels, and covers the
  NV12 conversion, encoder and decoder as one chain. Both samples sit inside
  the instant zoom plateau; the non-instant spring tail is not compared. The
  `multi-track`
  tier-1 row checks the same fixture's inline cursor samples/clicks and zoom
  region survive load and save/reload. `ui` dispatches real
  clicks and
  changes against the built windowless UI: source toggles, record guards with no
  capture source, and the device dropdowns against an isolated settings file.
  `shot` drives a 60-step scrub over the real editor loop and reports
  `drag_latency_median_ms`, `drag_latency_p95_ms` and `drag_updates_per_s` from
  request to exact frame, so a frozen preview fails without a window. `shot-zoom`
  runs the same loop against the two-media-track project and gates
  `scrub_zoom_draws>=1` and `scrub_zoom_src_min=0.9` (a maximum): the scrub
  overlay must resolve the project's zoom region and pass a crop smaller than
  the frame, not `nil`.
  `export-ui` drives the export command through real button clicks: an empty
  timeline, a rejected path, the cancel path (which must leave neither the
  destination nor a staging file) and a completed export, then asserts the
  status text, the button text and the written file. It exercises the product
  path end to end: the worker spawns the GPU export host as a child process
  pinned to the discrete adapter, relays its `progress` lines and cancels it
  over stdin, so the row needs the GPU and a hardware H.264 encoder. `commands`
  covers the
  save-to-known-path branch the same way, plus a multi-track pass: it adds a video
  and an audio lane, splits and deletes on the new lane, drives a real
  press/motion/release clip drag between lanes, clicks an audio mute header,
  drags a header to reorder tracks and checks the locked/removal paths, so only
  the native file dialog itself is left untested. `commands` also drives the
  zoom lane: add at the playhead, cycle the amount, toggle instant, drag the
  right handle through a real press/motion/release, undo the span and remove the
  region. `player-multi` plays the
  two-media-track project and gates on `layers`, `layer_draws`,
  `layer_draws_max`, `composite_draws>=10`, `composed_fallbacks=0`,
  `composite_reads_per_frame` and `playhead_moves>=10`: the upper lane must be
  drawn by the composed render plan from its own decoder while the program
  layer runs, every presented frame must come from the composed path, the pool
  must read about once per presented frame, and the timeline must repaint as the
  playhead moves, so one frozen or missing layer cannot pass on program redraws
  alone. `player-zoom` plays the same project and gates
  `zoom_scale_max>=1.5`, `zoom_travel>=0.1`, `zoom_draws>=10`,
  `zoom_src_min=0.9` (a maximum), `composed_fallbacks=0` and
  `playhead_moves>=10`: the resolved view must leave identity, the anchor must
  follow the recorded cursor, the preview must apply the render-core Crop pass,
  and the crop actually passed to the graph must be smaller than the frame.
`tools/bench` is a separate `main` over `scrub`, `scrub_bench`, `scrub_source`,
`mf` and the harness; it links no BUI and `build.ps1 -Bench` builds it in about
5 s. It runs the same loop as the app row (request → `scrub.take`, before the
imbuf conversion), so decoder work iterates without the suite host or a window.
Use the suite row for acceptance and the bench target for the inner loop.

- `scripts/quick.ps1` runs tier 0-1 plus the windowless app rows (`commands`,
  `lifecycle`, `ui`, `export-ui`, `shot`, `render`, `mux`, `list-sources`) in
  about 30 s. It passes `-DenySkips` to the windowless app invocation, so a row
  that skips there fails the quick gate. Use it before a windowed run. `encode`
  and `record` are hardware-tier and stay out of the quick gate.
- A pure suite is also runnable alone: `odin test src/model`. Use that only to
  isolate a suspected cross-suite collision; the aggregate is one build and one
  process.

## Affected changes

`scripts/affected.ps1` maps a change set to the cheapest checks:
`odin test src/<package>` for a pure package, the matching
`check.ps1 -Only "<rows>"` for a package or app file with rows, the tier 0 lane
for registry, testargs, tool, script and build edits, the tier-1 headless lane
for `src/headless/`, `quick.ps1` for `src/suite/` and anything else, and
`build.ps1 -NoRun` for a BUI submodule change. With no arguments it
reads `git diff --name-only HEAD` plus untracked files; pass paths explicitly,
or `-Json` for a structured result. A performance-relevant path (decode, scrub,
player, export, scene) also prints the default-scale benchmark command for the
rows it owns and sets `bench: true` plus `bench_cases` in `-Json`; run it when
the change is about speed, not only correctness. A mixed change can print one
bench-target and one suite command; run them separately. It is the recommended
first command after a change set: run it, then the cheapest command it prints. `-SelfTest` asserts the
mapping and, when `.build/cap-studio-headless.exe` exists, that every row name
in the mapping is in the registry; it also fails when a `src/*.odin` app file is
unmapped or a package with `@(test)` procs has no registry/affected mapping.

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
  place of the default row; a plain run never schedules it. The acceptance
  lengths are 60 s for `player-perf`, 12 s for `av-sync-perf` and
  `av-sync-cut-perf`, and 60 drag steps for `scrub-perf`; `-PlayerSeconds` and
  `-AvSyncSeconds` shorten a probe deliberately, not by default.

Do not make a correctness check depend on a 30 s 1080p export or a 12 s
playback. If a bound is only reachable at acceptance size, it is a `perf_gate`.

Thresholds (frame budgets, latency ceilings, timeouts that scale with a run
length) live in `src/harness/thresholds.odin` and are referenced as
`{Name}` placeholders in the registry. `src/testargs` owns the numeric defaults
and the `--gate` list. A registry test asserts every placeholder resolves, so a
typo fails at `odin test src/harness` instead of at run time.

## Benchmarks and baselines

`scripts/bench.ps1` is the benchmark loop. It asks
`cap-studio-headless --check-bench --case <row> --scale default|perf` for the
target, runner, resolved args, source and environment, then runs the selected
cases `-Repeat` times, appends each pass to `.build/bench/results.jsonl`, and
gives the pass `results.json` files to `cap-studio-headless --bench-report`.
Comparison is on by default; a missing baseline or an identity mismatch fails
with an actionable message. `-NoBaseline` is the measurement-only probe.

The registry owns the routing. A `TEST_CONFIGS` row with `bench_runner = .Bench`
runs in the BUI-free `cap-studio-bench.exe`; `.App` rows run in the suite host.
`scrub` is the current fast case; player, export, capture engine and the editor
drag rows use the suite host. Do not add a per-case branch to `bench.ps1`; add or
change the registry row.

Two baseline files keep the cheap and acceptance scales separate:
`benchmarks/baseline-default.json` for `-Scale default` (the same rows a plain
`check.ps1` runs) and `benchmarks/baseline.json` for `-Scale perf` (the
`perf_scale` variants). `-Save` merges into the selected file and preserves
unrelated cases. `-Baseline <path>` compares against an ad-hoc file, and
`-SaveTo <path>` writes one, so an optimization can use
`.build/bench/<hypothesis>.json` without touching the committed baseline.
`-Save` requires at least two repeats so the noise range is real. `-Warmup`
discards one pass before the measured repeats so device creation and a cold
disk read do not land in the median; pass `-Warmup 0` only for a deliberate
cold-start probe.

`-Scale default` is the inner loop (3 s playback, tiny export, 30-step scrub);
`-Scale perf` selects the acceptance rows (60 s playback, 1080p export, 60-step
scrub). `-Target suite` forces a bench-target row through the suite host, which
is how `scrub/app` is measured. Bench-target and suite cases are separate
baseline keys (`scrub/bench`, `player/app`, ...) and never
compare against each other. A run may not mix bench and suite cases.

`src/bench_report` owns the comparison contract. Its metric table gives each
metric a direction (`lower`, `higher`, `none`), a tolerance class (`percent`,
`tail`, `absolute`), an optional per-metric percentage or absolute floor, and an
absolute-value flag for signed metrics such as `lag_p95_ms`. `--list-metrics`
prints the table. A value inside the baseline's observed `[min, max]` is noise;
outside it, a regression must exceed both the relative tolerance and the floor.
A missing compared metric fails. A new metric is recorded with a warning until
it gets a spec. `-Save` is a re-baseline, not a check: it compares the saved
cases with the merged baseline, reports a regression or a dropped metric as a
warning instead of a failure, and exits 0 once the file is written. A first-seen
case is reported as `new` instead of warning about a missing baseline.

A baseline case records its identity: machine, git revision and dirty state,
Odin version, fixture path and SHA-256, resolved `args`, the effective `CAP_*`
set, runner, build mode and backend, plus `repeats` and a
`{median, min, max, count}` per metric. A different fixture hash, args, env set,
backend or runner makes the case incomparable instead of producing a misleading
delta; a different machine or Odin version warns. `-Save` also warns when the
working tree is dirty, because the revision alone does not reproduce that
baseline. This is why `-Save` must follow a deliberate change in the scale or
environment.

Benchmark runners carry their own path-health checks so a "faster" result cannot
come from doing less work: the scrub loop requires the expected request count,
a live backend and a measured output size. Distribution metrics (`drag_p50_ms`,
`drag_p99_ms`, `drag_max_ms`, `seek_median_ms`, `first_seek_ms`,
`interval_p50_ms`, `interval_max_ms`, `lag_p50_ms`, `lag_max_ms`,
`drag_latency_min_ms`, `drag_latency_max_ms`) are recorded beside the existing
tails, so a p95 move can be attributed without another run. Export, capture,
playback and drag rows also emit `peak_rss_mb` and `cpu_s` for the measured
process; the export value does not include the FFmpeg child.

The registry ceilings remain the acceptance bar; the baseline answers "did this
change help or regress". Keep both: a fast absolute ceiling catches a broken
path, and a baseline catches the 2x regression that still passes the ceiling.
Only one benchmark runs at a time (the machine-wide perf lock), and a benchmark
never runs beside another GPU-heavy case. `scripts/bench.ps1` holds the lock for
the whole repeat set, bench and suite targets alike; `check.ps1 -Perf` suppresses
its own acquisition when it is launched from that loop (`-PerfLockHeld`), so a
suite pass never deadlocks against the outer lock. `scripts/affected.ps1` prints the
cases for the changed path (for example `player`, `player-cut`, `player-seek`
for `src/player.odin`) at default scale; run the command it prints instead of a
hand-written scrub probe.

The loop uses the generated, hashed `sync-a-1080p60.mp4`, so numbers reproduce on
a clean checkout. The real-recording tables in
[`performance.md`](performance.md) predate the generated fixtures and are kept
as historical context; quote the fixture and build mode with any number.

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
`cut_project`, `tiny_cut_project`, `multi_track_project`, `pad_project`,
`cover_project`, `tiny_file`. The two
cut sources are the source-changing regression for `player-cut`, `av-sync-cut`
and `export-cut`; a single-fixture run never crosses a source boundary. The
`multi_track_project` source is the schema v2 project with two media and two
audio tracks. `pad_project` is a 2 s program with a 3 s upper layer (the padded
base and audio), and `cover_project` has three media tracks whose middle layer is
fully covered by the top one. `tiny_file` is the 2 s 320x180 clip, so a
correctness export does not pay for a 30 s 1080p encode.

`variant_of` re-runs another row's runner with an optional `variant_env` or with
the measurement scale. It is data, not a branch in `check.ps1`. A measurement row
reports under its base case name, so `-Only player -Perf` still selects it and
the summary
stays comparable between runs.

`--list-tests --json` is the contract between the registry and the PowerShell
launcher; `src/suite` reads the same tables directly: tier, scope, package,
needs, summary, source, resolved `args`/`timeout`/`wall`, raw `gates`,
structured `gate_list`/`perf_gate_list`, `variant_of`, `variant_env`.
`--all-tiers` makes the tier 0-1 binary list tier 2 as well. `--test <name>`
runs one case.

Registry tests keep the tables honest: every config names a spec, every app and
headless spec has a config and a runner, names and flags are unique, variants
match their base tier and scope, and the generated `tools/test-all` aggregate
imports every registered suite (tier 0 checks it is current).
`validate_registry` fails the binary if a runner and a row disagree.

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
4. If it is a pure suite, add the package's `SUITE_PATH` constant and one
   `TEST_SPECS` row, then run `odin run tools/gen-aggregate` to regenerate
   `tools/test-all/aggregate.odin`. Do not hand-edit the aggregate: its header
   says so, and tier 0's `-check` fails on a stale file.
5. Add the export ceiling to `src/harness/thresholds.odin` only if it is a
   number, not a boolean.
6. For a metric a baseline should compare, add its direction, tolerance class
   and floor to `src/bench_report/metrics.odin`. An unclassified metric is
   recorded but not compared.
7. For a row a benchmark should cover, set `bench_runner` on its
   `TEST_CONFIGS` entry (`.Bench` for the BUI-free target, `.App` for the suite
   host), then record its baseline with
   `scripts/bench.ps1 -Case <row> -Save`. `scripts/affected.ps1` maps the owning
   source path to that case.
8. If it needs media, add the fixture to `scripts/fixtures.ps1` and the manifest,
   then regenerate with `scripts/fixtures.ps1 -UpdateManifest`.
9. If it renders a scene, add the scene to `src/render_test.odin` and record the
   golden with `check.ps1 -Only render -UpdateGoldens`. The row reports
   `<scene>_pct` and `<scene>_max_delta`; `render_check.evaluate` owns the shared
   limits and fails the row, so a new scene needs no gate row.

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
benchmark: never run two GPU-heavy or timed cases at once. `scripts/bench.ps1`
holds the perf lock for a whole bench-target repeat set; a suite pass takes it
per row through `check.ps1`. The scripts enforce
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
- `build.ps1 -NoRun -Suite` builds the suite host `check.ps1` drives:
  `-define:SUITE=true` enables `--list-tests`, `--run-suite`, `--test` and the
  windowless UI-test dispatch, and records `suite` in
  `.build/cap-studio.defines`. A plain app build records `app`, has no suite
  surface (those arguments exit 2 with `cli: this build has no test suite; use build.ps1 -Suite for --list-tests, --run-suite and --test`), and
  `check.ps1 -SkipBuild` rejects it.
- `build.ps1 -Headless` builds `cap-studio-headless.exe` with no BUI, MSVC or
  `src/lib`.
- `build.ps1 -Bench` builds `cap-studio-bench.exe` over `tools/bench` with
  `-o:speed`, no BUI, MSVC or `src/lib`, and records `Release` in
  `cap-studio-bench.mode` plus the source hashes in
  `cap-studio-bench.buildinfo`; `scripts/bench.ps1 -SkipBuild` verifies both. It
  is the fast scrub-benchmark target.
- `build.ps1 -PrintKey` prints the BUI library key the next build would record.
- `build.ps1` writes `<exe>.mode`, `cap-studio.buildinfo` (source hashes) and
  `cap-studio.buildkey` next to the binary after every successful build, not
  only under `-NoRun`.
- `check.ps1` refreshes the same `cap-studio-headless.exe` it will run (under the
  per-build-dir registry lock, using the source staleness rule) and writes the
  same `.mode`/`.buildinfo` record, so the registry and the tier-1 lane share one
  binary per build directory. With `-Headless -SkipBuild` it never rebuilds the
  binary it is about to test.
- `check.ps1 -SkipBuild` fails instead of reusing a stale binary: it compares the
  recorded mode, the recorded defines kind (`suite` is required unless
  `-Headless`), the BUI key and the source hashes. A missing build record or key
  is stale, not trusted; headless builds are exempt from the key requirement. The recorded mode must match
  the mode the current selection would build. A skipped build passes its state to
  `--run-suite`, so `summary.txt` still records whether the binary was built this
  run or verified by `-SkipBuild`.
- `src/runplan` owns the run policy; `check.ps1` passes it facts.
  `tools/headless --check-plan` takes `--tier`, `--only`, `--fixture`,
  `--open-project`, `--cap-project`, `--headless`, `--debug`, `--release` and
  `--perf`, and prints `mode=`, `reason=`, `fixture=`, `compare_fixture=`,
  `tiny_fixture=`, `cut_project=`, `tiny_cut_project=`,
  `multi_track_project=`, `needs=` and one `require=` line per required
  fixture (absolute paths). An unknown or out-of-scope `-Only` name exits 2 with
  a `check-plan: ...` message.
- `tools/headless --check-stale` takes `--recorded-mode`, `--requested-mode`,
  `--recorded-defines`, `--requested-defines`, `--build-info-present`,
  `--hashes-match`, `--build-key-present`, `--key-matches`, `--newest-source`
  and `--source-is-newer`; it prints `stale=none` or a `stale=` line with the
  messages separated by `; `, and exits 1 when stale.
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

`scripts/fixtures.ps1` generates `.build/fixtures/` and writes the local
`.build/fixtures/manifest.json`. The tracked `scripts/fixtures.manifest.json` is
only rewritten with `-UpdateManifest`, for a deliberate fixture change; a normal
regeneration leaves it alone, so a validation run cannot dirty the tree with
ffmpeg-version-specific hashes. Do not hand-edit either manifest. `check.ps1`
verifies the required sizes and SHA-256 hashes before a run and fails with a
regenerate hint; `-Verify` also probes the media. The sync pair is Main profile
without B-frames to match the capture encoder, and `bars-1080p60.mp4` is the low
frequency content for the MF-vs-FFmpeg comparison. `tiny-b-320x180-30.mp4` is
SMPTE bars rather than a copy of the testsrc2 clip, so the tiny cut project has
two visibly different sources and its export can prove the source change.
`multi-track-project.capodin.json` is the schema v2 project with two media and
two audio tracks (`Video 1`, `Video 2`, `Music`, `Voice`) that the `multi-track`
row loads, saves, reloads and resolves per track and that `player-multi` plays
through the preview composite. `tiny-pad-320x180-30.mp4` is the 3 s clip for
`pad-project.capodin.json`, and `tiny-c-320x180-30.mp4` is the third distinct
source for `cover-project.capodin.json`; the two projects back the `export-pad`
and `export-cover` rows.

## Goldens

The `render` row rasterizes the app offscreen with `BUI_raster_create` and
`BK_render`, so it needs the app binary and a working D3D11 raster but no window,
desktop or media. It sets a fixed source/device list and a synthetic two-clip
timeline, then compares five scenes (`empty`, `timeline`, `zoom`, `trim`,
`tracks`) with `goldens/render/*.png`; `tracks` adds a second media lane and an
audio lane to check the multi-lane headers and drop layout. Each scene reports
`<scene>_pct` and `<scene>_max_delta`; the limits live once in `render_check`
(0.35 % changed pixels and a 128 channel delta above a tolerance of 8), and
`evaluate` fails the row itself, which absorbs font and rounding noise but fails
a layout or colour change. The row carries no gate numbers, so a deliberate
limit change edits one package and its tests.

`render-core` uses the same `render_check` comparison and 320×180 goldens for
the D3D11 render core (`core-layers`, `core-zoom`, `core-fill`), but the
offscreen frame comes from `render_gpu` rather than the BUI raster. All three
scenes resolve to flat colors, so the goldens are adapter-independent; the row
also asserts the composed pixel values and the graph shape, so a crop or blend
regression is named even when a tolerant golden would pass. The zoom source
carries a green stripe outside the crop viewport, so the row fails if the crop
pass is dropped even when the composed colors are plausible. The goldens are recorded on the display
adapter (`Auto`: the Intel UHD 630 here); the export host drives the discrete
adapter in Slice D and owns its own parity row. Regenerate these with
`check.ps1 -Only render-core -UpdateGoldens`.

A failure writes `render-<scene>.png` and `render-<scene>-diff.png` under the
case directory and names both paths in the result detail. A missing baseline
fails with the `-UpdateGoldens` hint. Goldens are per machine and per raster
adapter; regenerate them after a theme, font or BUI change, and commit them with
the scene change. They are not a substitute for a windowed row: playback,
device and camera behaviour still needs the hardware tiers.

## Reading a failure

`--run-suite` writes `summary.txt`, `results.json` plus `<case>.out.log` /
`<case>.err.log` under the suite directory (`.build/checks/<timestamp>/` when
`check.ps1` picks it). The console and the summary carry a `Metrics:` block with
every numeric metric at full precision, so a benchmark result does not have to
be recovered from the case log. `results.json` is the machine-readable contract
for `scripts/bench.ps1`: each row has `status`, `wall_seconds`, `seconds`,
`measured`, `limit`, `details`, `args`, `env`, `metrics` and `log`, and the
document carries `machine`, `started`, `build`, `fixture` and `compare_fixture`.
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
row is appended to its base (for example `scrub-perf`), and a `perf_scale`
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
`CAP_BUILD_DIR`/exe and fixture path resolution, the tier 0 package runs and
self-tests, fixture generation and hash verification, desktop-lock detection,
the named-mutex locks, build invocation and the facts for the stale verdict. It
asks `--check-plan` for the mode and required fixtures, asks `--check-stale` to
judge the recorded build, then calls `--run-suite` and passes its exit code
through. `scripts/bench.ps1` follows the same split: it runs the passes and
passes their `results.json` paths and identity to `--bench-report`; aggregation,
comparison and baseline merge live in `src/bench_report`.

`scripts/check-selftest.ps1` tests the remaining PowerShell helpers (argument
quoting, path and flag helpers, suite summary parsing and the named locks), plus
a synthetic save/compare/probe round trip through `--bench-report`, and
runs `scripts/affected.ps1 -SelfTest`. It runs as part of a full tier 0 pass;
run it directly after editing `scripts/CheckLib.ps1`.
