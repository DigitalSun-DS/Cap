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
- Tier 1 is `src/headless` over BUI-free packages (`thumbs`,
  `model`, `scene`, `media`, `media_ffmpeg`, `scrub`,
  `preview_audio_engine`); `build.ps1 -Headless` links no `src/lib`. Tier 1 now
  includes `decode-ffmpeg` (the FFmpeg source-port diagnostic against a
  fixture), `player-engine` (the player pump over that diagnostic source, with no
  window or GPU), `scrub-engine` (the scrub cache's `gpu=false` ARGB diagnostic
  path; the app's MF scrub path is the texture path) and
  `preview-audio-engine` (the preview audio pump and a prepared cut over the
  real FFmpeg reader with a simulated sink), and `record-engine` (the capture
  and encoder loop over a synthetic frame source and a counting sink, with an
  injected stall; no capture device, window or GPU). `multi-track` loads the
  schema v4 project with two media and two audio tracks, saves it, reloads it
  and checks per-track frame/segment parity. The CPU FFmpeg video export rows
  (`export`, `export-perf`, `export-cut`, `export-multi`, `export-pad`,
  `export-cover`) are
  retired: `src/export` still owns the plan, frame grid and audio mix at tier 0,
  but every video export runs on the GPU host. The pad/cover plan decisions stay
  covered by the tier-0 plan tests, and `export-zoom` covers the multi-track
  scene plan, the 0.5/0.75 gain audio mix and the active zoom crop on the GPU
  host. Because the fixture's top layer fully covers the program layer, the
  render core legitimately draws one opaque layer; multi-layer composition
  truth is covered by `composite-pool`, `render-core` and the export-plan
  tests, not by the encoded pixels.
- Tier 2 is the `-Suite` app binary (the suite host). Windowless rows
  (`commands`, `lifecycle`, `ui`, `export-ui`, `export-zoom`, `shot`, `shot-composite`, `shot-composite-mixed`, `proxy-gen`, `proxy-quality`, `proxy-quality-x264`, `shot-zoom`, `render`, `render-core`, `export-gpu`, `export-parity`, `export-parity-mixed`, `decode`,
  `decode-compare`, `composite-pool`, `scrub`, `encode`,
  `mux`, `list-sources`, `audio`, `mic`, `system-audio`,
  `list-audio-devices`) run with a locked desktop; rows marked `desktop` need an
  unlocked interactive desktop. `audio`, `mic`, `system-audio` and
  `list-audio-devices` still need a real device, and report `SKIP` instead of a
  failure when the device is missing. `encode` and `record` need a hardware H.264
  encoder and also report `SKIP` when none is available. The `record` row gates
  `captured`/`encoded`/`drops`/`cursor_samples` on its pinned 1 s @ 30 fps shape
  (see [`capture.md`](capture.md)). `lifecycle` opens and unloads a project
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
  fails the row. The reader set is a bounded LRU pool
  (two readers per media track, `reader_cap` reported), so a long timeline
  cannot pin one decoder per source; `peak_readers`, `reader_opens` and
  `reader_evictions` show concurrent demand and cache churn, and the rows gate
  `reader_evictions=0` because these one- and two-source fixtures fit the pool.
  `export-parity` is the preview/export parity row: it exports
  the same fixture, then decodes the output at 1.0 s and 1.5 s and compares
  each frame against a preview-policy render at the same output time, gating
  `frames>=55`, `parity_rmse=0.07`, `zoom_parity_rmse=0.07` and `mf_users=0`.
  The parity render opens the display adapter (`Auto`, the default adapter
  because the export host has already shut MF down), resolves the frame and
  zoom view through `scene.frame_at`/`scene.zoom_view_for` (identity when the
  zoom is inactive, as the player does), decodes every frame layer at its
  layer source time, sizes the intermediate composite through the same
  `render.composite_anchor` rule the player uses (first drawn layer at or above
  the program layer) and keeps the final pass at the export output size,
  then runs the same `render.build`/`render_gpu.render_frame` the player runs
  before reading the target back. It therefore compares the encoded picture
  against a preview-policy render at export resolution, not against the player
  itself and not against the source pixels, and covers the
  NV12 conversion, encoder and decoder as one chain. Both samples sit inside
  the instant zoom plateau; the non-instant spring tail is not compared.
  `export-parity-transition` runs the same comparison on the transition project
  (adjacent clips with a crossfade and a camera), so the outgoing source decode,
  the Mix pass and the camera crop are covered on both the export and
  preview-policy hosts.
  `export-parity-mixed` runs it on the mixed-resolution project: the export
  canvas is the 320x180 program source, so the 1080p upper layer is scaled down
  into it, and the same preview-policy render must resolve each layer from its
  own source size and composite to the export size. It gates the parity row's
  metrics unchanged, so a per-layer size regression names itself instead of
  hiding behind matching small sources. It also pins the encoded canvas exactly:
  `out_w`/`out_h` are the output's native source size from `mf.info` (not the
  requested decode size, which `decode_w`/`decode_h` report), gated with both
  `=` and `>=` at 320x180. A 160x90 canvas fails the `>=` gate and a 1080p canvas
  fails the `=` gate even if the parity comparison agrees with itself.
  `export-zoom` runs the two-media/two-audio project (its 2x glide is active for
  0.2–1.8 s) through the GPU host and compares the encoded picture with the same
  preview-policy render at 1.0 s and 1.5 s, gating `duration_s>=1.9`,
  `rmse=0.08`, `zoom_rmse=0.08`, `zoom_src_min=0.35`, `layers>=2` and
  `audio_db>=-20`. The `layers` gate is the scene-plan layer count at the zoom
  sample; because the fixture's top layer fully covers the program layer, the
  render core correctly draws one opaque layer, so this is not a draw-count
  gate. Multi-layer composition truth comes from `composite-pool`,
  `render-core` and the export-plan tests. The audio gate proves the
  0.5/0.75-gain track mix survived, and the zoom area gate fails an uncropped
  frame. The `multi-track`
  tier-1 row checks the same fixture's inline cursor samples/clicks and zoom
  region survive load and save/reload. `ui` dispatches real
  clicks and
  changes against the built windowless UI: source toggles, record guards with no
  capture source, and the device dropdowns against an isolated settings file.
  `shot` drives a 60-step scrub over the real editor loop and reports
  `drag_latency_median_ms`, `drag_latency_p95_ms` and `drag_updates_per_s` from
  request to exact frame, so a frozen preview fails without a window.
  `shot-composite` runs the same loop against the two-media-track project with a
  grade on the program clip and the upper layer at half opacity, so both layers
  are actually drawn. It gates `scrub_layers>=2` (distinct layers that produced
  Draw passes), `scrub_composed_frames>=1`, `scrub_composite_draws>=1`,
  `scrub_effect_draws>=1`, `scrub_program_draws>=1`,
  `scrub_program_effect_draws>=1`, `scrub_program_override>=1` and
  `scrub_fallbacks=0`: the scrub overlay must draw the composed graph with the
  scrub texture as program source, not one decoded texture.
  `shot-composite-mixed` is the same loop over the mixed-res project (320x180
  program, 1080p60 upper layer) gating composite scrub at ≥1080p.
  `proxy-gen` copies the tiny fixture without sidecars and proves the
  Missing→generate→stamp→frame lifecycle end to end; under the default
  config it now generates via ffmpeg libx264 (`CAP_PROXY_ENCODER=mf` selects
  the hardware encoder and stamps `mf` instead). `proxy-quality-x264` is the
  same quality check through libx264, gating `proxy_psnr_db>=42.8`, and
  needs only ffmpeg/ffprobe with libx264 (no hardware encoder). `proxy-quality`
  synthesizes a 640x360@30 long-GOP source, generates the 320x180 proxy and
  gates all-intra plus `proxy_psnr_db>=30.4` (the same floor as the
  `proxy_gpu` package test); it skips when no hardware H.264 encoder or
  ffmpeg/ffprobe is available. `shot-zoom`
  runs the same loop against the two-media-track project and gates
  `scrub_zoom_draws>=1` and `scrub_zoom_src_min=0.9` (a maximum): the scrub
  overlay must resolve the project's zoom region and pass a crop smaller than
  the frame, not `nil`.
  `export-ui` drives the export command through the Export panel button and
  checks the render-frame action's empty guard with a real click; the PNG itself
  is started through `render_frame_to` (the dialog is the only untested step). An
  empty timeline, a rejected path, the render-frame PNG at the project output
  size (gated on `frame_png`, `frame_bytes>=1`, `frame_w`/`frame_h` >= 2 with
  `frame_size_ok` checking the even-rounded program size, and
  `frame_luma>=0.02`), a failed frame leaving no output file or partial PNG, the
  progress indicator (`progress_shown`, and a click while running must not
  cancel: `still_running`), the cancel path (which must leave neither the
  destination nor a staging file) and a completed export, then asserts the
  status text, the button/progress text and the written files. It exercises the product path end to end: the worker spawns the
  GPU host as a child process pinned to the discrete adapter, relays its
  `progress` lines and cancels it over stdin, so the row needs the GPU and a
  hardware H.264 encoder. `commands` covers the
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
  alone. `player-mixed` is the mixed-resolution variant: the 1080p upper lane
  plays over the 320x180 program, so each composite slot must open at its own
  source width; it repeats the `player-multi` gates and adds
  `resize_reopens=0`, which covers the program engine's reopen counter. The
  composite pool exposes no per-slot counter, so the row exercises the per-slot
  widths rather than gating them directly; the pure
  `test_each_slot_sizes_from_its_own_cover` pins that each slot's requested
  width comes from its own cover and a width change retargets only that slot.
  `player-zoom` plays the same project and gates
  `zoom_scale_max>=1.5`, `zoom_travel>=0.1`, `zoom_draws>=10`,
  `zoom_src_min=0.9` (a maximum), `composed_fallbacks=0` and
  `playhead_moves>=10`: the resolved view must leave identity, the anchor must
  follow the recorded cursor, the preview must apply the render-core Crop pass,
  and the crop actually passed to the graph must be smaller than the frame.
  `player-transition` plays the transition project and gates
  `transition_mixed>=1` and `composed_fallbacks=0`: the outgoing frame is
  captured once at the cut and mixed through the crossfade window.
  `transition_missing` is reported for any active transition without a capture
  (an upper track's crossfade, or a window entered by seek) instead of drawing a
  stale frame. Like the other windowed player rows it needs an active desktop.
`tools/bench` is a separate `main` over `scrub`, `scrub_bench`, `scrub_source`,
`mf` and the harness; it links no BUI and `build.ps1 -Bench` builds it in about
5 s. It runs the same loop as the app row (request → `scrub.take`, before the
imbuf conversion), so decoder work iterates without the suite host or a window.
Use the suite row for acceptance and the bench target for the inner loop.
`--bench-direction backward` drives the loop in reverse over the same source.
`CAP_SCRUB_NV12` (default on) selects NV12 decoder output for the
scrub source; `0` selects the ARGB32 path for A/B runs.
`--bench-pace-ms <ms>` spaces requests at pointer rate instead of
back-to-back (0, the default, keeps the current behavior): the loop waits until
the next scheduled slot and, when the worker is behind, coalesces to the newest
due slot so a slow frame does not build a backlog. It reports `bench_pace_ms`
and `bench_coalesced`; the idle time between requests is what lets the scrub
worker prefetch. The `scrub-perf` row passes `--bench-pace-ms {BenchPaceMs}`.
The backward drag is bimodal (hits plus a seek-and-decode miss), so it reports
`drag_back_misses`, `drag_back_mean_ms` and `drag_back_stall_ms` beside the
percentiles; do not read p95 alone as a regression.

The scrub rows also report the cache's `cache_entries`, `cache_bytes` and
`cache_peak_bytes` (live bytes, including textures waiting in the release
handoff queue), `scrub_misses` (a served frame more than one frame from the
request; the editor deliberately accepts a one-frame overshoot) and
`ui_block_max_ms` (the worst request/`take`/invalidate critical section). The
perf gates bound `cache_peak_bytes` by the 64 MiB cache budget plus a one-frame
handoff allowance, `ui_block_max_ms` by 5 ms and `scrub_misses` by 5.

The scrub bench also classifies every request as `fwd_small` or `back_small`
(a drag step within `step_frames`), `jump` (a region seek or retarget) or
`warmup` (the first decode and the start anchor). Per-class metrics are
analysis-only - they have no `bench_report` spec and never gate - and are named
`<class>_<field>`: `count`, `p50_ms`, `p95_ms`, `p99_ms`, `max_ms`, `misses`
(latency >= 50 ms), `frames` (decoder samples read), `reader_seeks` (the MF
`SetCurrentPosition` count, distinct from the top-level `seeks` service count),
`seek_ms`, `read_ms`, `blit_ms` and `restarts`. `blit_ms` is lock-inclusive CPU
submission time, not GPU completion. A counter snapshot waits for the worker to
publish the request's counters (`completed`); `counter_lag` counts a wait that
timed out and `counter_resets` a decoder reopen, which undercounts the part
before the reopen.

- `scripts/quick.ps1` runs tier 0-1 plus the windowless app rows (`commands`,
  `lifecycle`, `ui`, `export-ui`, `export-zoom`, `shot`, `render`, `mux`, `list-sources`) in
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
player, scene) also prints the default-scale benchmark command for the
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

Do not make a correctness check depend on a full-length hardware export or a 12 s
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
`scrub` is the current fast case and `scrub-capture` is a second one over the
capture-like fixture; player, capture engine and the editor drag rows use the
suite host. Do not add a per-case branch to `bench.ps1`; add or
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

Measured processes run at `-Priority High` by default. Windows does not
propagate a priority class to children, so a suite child is scheduled normally
unless it raises itself; `bench.ps1` warns nothing about that, it is a known
limit. `-Affinity <mask>` (default `0` = all processors) pins them to a fixed
processor set, which children inherit. Priority, not affinity, is what
deprioritizes a background browser: affinity only stops our own threads from
migrating, it does not reserve a core from other processes. Neither setting
arbitrates GPU contention from a browser, so close GPU-heavy tabs before a
benchmark; the perf lock serializes agents only.

`scrub-capture` is deliberately not a `variant_of` row: a variant shares its
base's `scrub/bench` baseline key, while this row must keep its own
`scrub-capture/bench` key so the capture-like fixture never re-baselines the
default scrub case. `scrub-capture-paced` follows the same rule with its own
`scrub-capture-paced/bench` key: it is a paced backward drag: each step is a
direct decode (seek to target, decode one frame), so pacing shows
request-to-frame latency at pointer rate.

`-Scale default` is the inner loop (3 s playback, 30-step scrub);
`-Scale perf` selects the acceptance rows (60 s playback, 60-step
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
`none`, `file`, `compare_file`, `file_or_project`,
`cut_project`, `tiny_cut_project`, `multi_track_project`, `mixed_project`, `tiny_file`. The two
cut sources are the source-changing regression for `player-cut` and
`av-sync-cut`; a single-fixture run never crosses a source boundary. The
`multi_track_project` source is the schema v4 project with two media and two
audio tracks and backs `export-zoom`. The `mixed_project` source is the schema v4
project whose 320x180 program track carries a 1080p upper layer, so the export
canvas (from the program source) and the per-layer draw sizes differ; it backs
`export-parity-mixed` and `player-mixed`. `--open-project` replaces the `cut`,
`transition` and `mixed` project paths. `tiny_file` is the 2 s 320x180 clip, so a
correctness export does not pay for a 30 s 1080p encode.

`variant_of` re-runs another row's runner with an optional `variant_env` or with
the measurement scale, and may switch the source fixture (the registry row's
`source` wins over the base's, as `export-parity-mixed` and `player-mixed` do).
It is data, not a branch in `check.ps1`. A measurement row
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
- `build.ps1` writes `<exe>.mode`, `cap-studio.buildinfo` (source and embedded
  asset hashes), `cap-studio.buildkey` and `odin.version` next to the binary
  after every successful build, not only under `-NoRun`.
- `check.ps1` refreshes the same `cap-studio-headless.exe` it will run (under the
  per-build-dir registry lock, using the source staleness rule) and writes the
  same `.mode`/`.buildinfo` record, so the registry and the tier-1 lane share one
  binary per build directory. With `-Headless -SkipBuild` it never rebuilds the
  binary it is about to test.
- `check.ps1 -SkipBuild` fails instead of reusing a stale binary: it compares the
  recorded mode, the recorded defines kind (`suite` is required unless
  `-Headless`), the BUI key, the source and embedded-asset hashes and the
  recorded Odin version. A
  missing build record or key is stale, not trusted; headless builds are exempt from the key requirement. The recorded mode must match
  the mode the current selection would build. A skipped build passes its state to
  `--run-suite`, so `summary.txt` still records whether the binary was built this
  run or verified by `-SkipBuild`.
- `src/runplan` owns the run policy; `check.ps1` passes it facts.
  `tools/headless --check-plan` takes `--tier`, `--only`, `--fixture`,
  `--open-project`, `--headless`, `--debug`, `--release` and
  `--perf`, and prints `mode=`, `reason=`, `fixture=`, `compare_fixture=`,
  `tiny_fixture=`, `cut_project=`, `tiny_cut_project=`,
  `multi_track_project=`, `mixed_project=`, `needs=` and one `require=` line per required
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
frequency content for the MF-vs-FFmpeg comparison.
`sync-capture-1080p60.mp4` is the same 30 s 1080p60 testsrc2 content with a 2 s
GOP (120 frames) instead of the default 1 s — a long-GOP stress source,
deliberately longer than the capture encoder's 0.5 s GOP; the
`scrub-capture` rows measure the drag over its all-intra proxy sidecar
(since plan 4.7 scrub rows open proxies, resolved in `src/suite`).
`scripts/fixtures.ps1` also generates `<fixture>.proxy.mp4` all-intra
sidecars plus `.proxy.mp4.json` stamps (size/mtime_ns/proxy_width) for
every manifest video fixture; editor rows decode only proxies (plan 4.7),
so these make the editor's Ready branch fire synchronously in tests. They
are unmanifested extras in `.build/fixtures/`; `-ProxiesOnly` refreshes
just the sidecars and skips fresh ones (exact stamp match). A
missing/stale sidecar makes the editor regenerate it in place during the
row.
`tiny-b-320x180-30.mp4` is SMPTE bars rather than a copy of the testsrc2 clip,
so the tiny cut project has two visibly different sources and its export can
prove the source change.
`multi-track-project.capodin.json` is the schema v4 project with two media and
two audio tracks (`Video 1`, `Video 2`, `Music`, `Voice`) whose overlay clip
carries a grade effect, that the `multi-track`
row loads, saves, reloads and resolves per track and that `player-multi` plays
through the preview composite. `export-zoom` exports it on the GPU host and
compares the encoded picture with the preview-policy render. `mixed-res-project.capodin.json`
is the schema v4 project with a 320x180 program track and a 1080p upper media
track whose overlay clip starts 0.25 s in, so rendered frames before that point
have one layer while the 1.0 s and 1.5 s parity samples have two; `player-mixed` plays it and
`export-parity-mixed` compares its export against the preview path. The CPU pad/cover
fixtures were retired with their rows; their plan decisions stay covered by the
tier-0 plan tests.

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
the D3D11 render core (`core-layers`, `core-zoom`, `core-fill`, `core-grade`),
but the
offscreen frame comes from `render_gpu` rather than the BUI raster. The grade
scene draws one source through the effect pipeline: the per-draw effect shader
and its packed parameters are exercised, so a missing shader or a swapped
parameter is named by both the pixel assertion and the golden. All these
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
cap-studio.exe --run-suite --suite-tier 1 --only project,multi-track `
    --fixture .build/fixtures/tiny-320x180-30.mp4 --suite-out .build/checks/manual
```

| Flag | Meaning |
|---|---|
| `--suite-tier 0\|1\|2` | highest tier to schedule (default 2); tier 0 has no binary rows |
| `--only a,b` | case-insensitive check names; a perf row is named after its base |
| `--fixture <path>` | `file` source and the directory for the derived fixtures |
| `--open-project <path>` | `file_or_project` and `cut_project` source |
| `--perf` | select `perf_scale` rows and pass `--perf` plus the perf gates |
| `--skip-benchmarks` | drop the base `scrub` rows unless `--only` names one |
| `--desktop-locked` | report `desktop` rows as failures without spawning them |
| `--deny-skips` | report a skipped row as a failure |
| `--suite-out <dir>` | run directory for logs and `summary.txt` |
| `--suite-json` | print the result as one JSON object instead of the table |
| `--export-bpp <value>` | `CAP_EXPORT_BPP` for the `export-gpu` and `export-zoom` rows |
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
