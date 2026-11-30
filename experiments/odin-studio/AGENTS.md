When asked for a code review, you should do the following:
    - Check for technical debt. Look for code no longer relevant and needlessly duplicated code. Function names that no longer match what the function does.
    - Look for code that may have become overly complex for no clear reason and can be simplified with no loss of function.
    - Look for methods or code that can improve performance and efficiency without negative tradeoffs.
    - Look for any resource leaks or memory leaks.
    - Look for any general concerning or improper use of APIs
    - Look for any security concerns.
    - Look for tests that don't actually test any application code.
    - Always prefer better code over just adding more code when possible.
    - Ensure code remains easily testable with quick iterations by making it modular for proper fast builds of only what is needed for testing.

When asked for an architecture review, you should do the following:
    - Examine the "big picture" of the code, its organization, structure, and purpose.
    - Determine if there are better design choices to achieve the objectives of the code.
    - Consider if there are any alternative applicable libraries, technologies, etc., but only if they would offer significant advantages.
    - Only make recommendations that offer significant advantages

# Odin Studio Branch Rules

Scope: work under `experiments/odin-studio` on the Odin/BUI branch. The root
`AGENTS.md` still applies for the comments policy, commits, deep investigation
and general safety. This file overrides it only where the Odin experiment needs
something more specific.

Discover the layout with `glob`/`grep`/`read`; do not add a file inventory here.

## Boundaries

- This is a local-only Odin + BUI experiment. Do not modify the Rust app, the
  root crates, or shared packages to make it work.
- `.build/` is ignored scratch space: fixtures, logs, screenshots, temporary
  projects and benchmark output. Never commit it.
- `vendor/bui` is a submodule. Do not edit it by hand. `build.ps1` applies
  `patches/bui-video-rate.patch` when needed; a dirty submodule is expected until
  immediately before committing. To clean it for a commit, run
  `git -C vendor/bui checkout -- .`; the next build reapplies the patch. Inside
  the submodule, its own `AGENTS.md` applies.
- `src/lib/*.lib` are copied build artifacts. Do not edit them; rebuild with
  `build.ps1`.
- `plan.md` is the milestone and handoff source. `docs/` holds design,
  performance and parity notes. Update them when behavior or frozen numbers
  change; do not duplicate their content here.

## Validation Rules

- Use the cheapest loop that can fail: package type check, then package unit
  tests, then the app binary. Link the app only for work that needs FFmpeg, a
  process, a window, a GPU or an audio device. After an edit, run
  `odin check <package> -no-entry-point` (or `odin check src` for `package
  main`), then `odin test <package>`, then the lowest tier that can fail.
  `odin test tools/test-all -all-packages` runs every pure suite;
  `check.ps1 -Tier 0` adds the registry build, the `-vet` check and the runner
  self-test.
- Pure logic belongs in a package with `@(test)` procs beside it, not in
  `package main`. Keep pure packages free of win32, BUI and process imports
  (`src/child` and `src/suite` are the audited exceptions: `child` is the only
  process-creation site, and `suite` re-execs the test binary).
  Use the app-binary harness for integration and hardware behavior. Route new
  decisions to the matching package: timeline/project/playback math and
  selection to `src/model`; view math, hit testing, trim/scrub sessions, audio
  run boundaries, the cut transition, the prepared-cut handoff, the playback
  transport (playing, pending audio start, anchor, restart backoff), the playing
  tick plan (pause reason, prepare, audio start, playhead step, cut selection)
  and speed
  presets and input-to-action mapping to `src/editor_state`; the capture source
  picker, selection clamps and missing-source status to `src/app_actions`;
  background job lifecycle and autosave policy to `src/job`;
  the recorder session start/stop sequence, handshake, partial release and
  mux/rename cleanup to `src/recorder/session_engine`;
  capture rectangle, crop, display-overlap and RGBA fit decisions to
  `src/capture_geometry`; Media Foundation frame index, output size and row
  packing to `src/mf/format`;
  output-time
  frame/layer plans, the output-run audio track mapping and export segments to
  `src/scene`; player queue
  selection, draining and stage matching to `src/player_state`; the player
  open/seek/read pump, skip window, staged cut and clock step to
  `src/playback_engine`; source-port types, fallback selection and error
  ownership to `src/media`; the FFmpeg source adapter to `src/media_ffmpeg`;
  PPM framing and ARGB packing to `src/ppm`; the preview sample ring, zero-fill
  and starvation to `src/audio_ring`; the preview audio session pump, slot
  activation and position to `src/preview_audio_engine`; capture session
  start/stop planning, output size and note precedence to
  `src/recorder/session_state`; capture/encoder pacing, queue eviction and
  frame repeat to `src/recorder/loop`; RGBA image comparison and diff images to
  `src/render_check`; export graph decisions, the export command, output naming
  and the export status text to `src/export`. Do not
  grow decision logic in the app service files (`editor.odin`, `player.odin`,
  `decode.odin`, `preview_audio.odin`, `main.odin`, `session.odin`,
  `export_job.odin`).
- Use the lowest sufficient tier: tier 0 package tests (one `tools/test-all`
  `-all-packages` run by default; `-Only <package>` for isolation), tier 1
  software/process work (`check.ps1 -Tier 1 -Headless`; no BUI, MSVC or
  `src/lib`), tier 2 window/GPU/audio and app wiring. The tier-0 lane also runs
  `odin check src -vet` (and `tools/headless -vet`, with
  `-vet-unused-procedures` for `package main`): fix an unused import, a shadowed
  local or a dead proc in the source, never by widening the flags. Use the
  windowless app rows before a windowed case: `-Only commands` drives
  split/delete/undo/speed/trim/save, `-Only render` compares the layout scenes
  with the committed goldens, `-Only ui` drives the source toggles, record
  guards and device dropdowns, `-Only export-ui` drives the export command
  through an empty timeline, a rejected path, a cancel and a completed export,
  `-Only lifecycle` repeats open/unload and gates
  on live resources, and `-Only shot` covers the scrub overlay; all run
  with a locked desktop. Reserve the window/GPU/audio cases for player,
  decoder, capture and audio changes. `scripts/quick.ps1` runs tier 0-1 plus the
  windowless app rows in one command. After a timeline or layout change, run
  `-Only render`; record a deliberate visual change with `-UpdateGoldens` and
  commit the goldens with it.
- `--run-suite` (`src/suite`) schedules and times out; assertions belong in the
  test: pass `--gate metric=max` (or `metric>=min`) and let the binary fail
  itself. `gates` apply to every run and `perf_gates` only with `-Perf`.
  Build-mode selection, `desktop` rows, thresholds and the runner contract are in
  [`docs/testing.md`](testing.md); run `scripts/check-selftest.ps1` after editing
  `scripts/CheckLib.ps1` or `scripts/check.ps1`.
- Every converted test prints one JSON result line and exits nonzero on
  failure. Prefer adding a metric over widening a regex. Metric names are the
  harness contract; rename one only with its gate in the same change.
- A row that needs a device calls `harness.test_skip(reason)` when the device is
  absent; a skip is not a pass (gates are skipped) and `--deny-skips` turns it
  into a failure where the hardware is expected.
- A new case is one `TEST_SPECS` row, an optional `TEST_CONFIGS` row and a
  runner in the matching table. `variant_of` reuses a base runner with an
  environment or a measurement-scale row, so do not add per-case branches to
  `src/suite` or `check.ps1`. Keep a default row at correctness scale (short
  media, short run); acceptance-length runs and their `perf_gates` go on the
  `variant_of` row. Field semantics, `source` kinds and the registry tests are in
  [`docs/testing.md`](testing.md).
- Wait on state, never a settle sleep. Await a ready condition, a decoded frame
  or a deadline loop that pumps the window. A new `time.sleep` in a test path
  must be a measured interval, not a settling window.
- Tier 0 tests run in parallel in one process. Do not mutate package globals in
  a test or give two suites the same output filename; use `CAP_TEST_DIR` and
  unique names.
- Build with `build.ps1 -NoRun` for agent work. After `src/lib` exists,
  `build.ps1 -NoRun -OdinOnly` is the fast Odin-only rebuild; it refuses a
  `src/lib` whose `.bui-key` does not match the current BUI commit/patch. Use the
  full build after a submodule or patch change. Redirect build output to a log; BUI
  warnings do not belong in the conversation. Check `$LASTEXITCODE` and the exe
  timestamp before running a probe.
- Let `check.ps1 -Only` choose Debug or Release. Use `-Release` explicitly only
  for a deliberate performance probe, `-Perf` for the acceptance gates, and
  `-DebugBuild` only to force a functional case that would otherwise be Release.
  Debug builds are not performance evidence.
- Fixtures are generated by `scripts/fixtures.ps1` and described by the
  manifest. Do not hand-edit either. Regenerate missing fixtures with the
  script. `check.ps1` verifies required fixture sizes and hashes against
  `scripts/fixtures.manifest.json`; a mismatch fails with a regenerate hint.
  `-Verify` checks the same hashes plus media probes.
- Every headless mode must exit. Run one with a timeout, kill a stale
  `cap-studio` before starting another, and never let a windowed run block the
  session. Headless setters must return immediately.
- Parallel agents are expected. Correctness tests, unit tests and builds may
  run concurrently; each test writes under `CAP_TEST_DIR`, reads
  `CAP_SETTINGS_PATH`, and `CAP_BUILD_DIR` moves the build output out of the
  shared `.build` default. Set all three when two runs share a machine. The
  harness kills only the PID it started. Only performance measurements are
  serialized: never run two benchmarks, or a benchmark and another GPU-heavy
  run, at the same time. Concurrent builds assume a stable source tree: a build
  compiles every file, so serialize app-tier builds or give each agent a
  worktree while another is editing.
- `-SkipBuild` verifies the recorded build mode, the recorded BUI library key
  and that the source hashes match the last build (for the headless binary too);
  it fails instead of silently reusing a stale exe. The recorded mode must match
  the mode `-Only` selects, so a functional selection after a Release build
  fails rather than reusing it. Use `build.ps1 -Headless` for the tier 0-1
  binary; it needs no BUI or MSVC. `build.ps1 -PrintKey` prints the key the next
  build would record.
- For a playback milestone, include a project with a source-changing cut. The
  default single-fixture run never crosses a source boundary.

## Design Invariants

- Preview playback requires BUI's GPU raster. Do not add a CPU-raster playback
  path for 1080p60.
- The preview player is MF/DXVA first and decodes at up to 1280x720. When MF
  rejects the file at open, or a read fails with an error (not end of stream),
  `media.Fallback` switches to the FFmpeg PPM source at the same position; keep
  both adapters behind `media.Source` and keep the fallback mask per file.
  Export remains full resolution. Do not add a CPU readback fallback for the
  player; direct NV12 texture import is the intended improvement.
- Audio is the master clock. The video clock corrects toward the audio device
  position and snaps only on large jumps. These are tuned defaults; measure
  before changing them.
- Contiguous same-source cuts reuse the open reader and audio session.
  Source-changing cuts prepare the next audio session and stage the next reader
  ahead of the boundary; do not reintroduce a reader-reopen or device-restart
  stall.
- Preview audio keeps two fixed session slots. A prepared session stays in the
  inactive slot until activated; never move a session struct while its worker
  thread is running.
- The player, staging and scrub readers share one D3D11 immediate context. Do
  not add a reader path that bypasses the serialized copy/map section.
- Each player slot carries its own draw size. Do not draw a frame with the
  previous source's dimensions after a cut between differently sized sources.
- Output-time layer selection goes through `scene.frame_at`. It returns the
  layer list for an output time; preview draws those layers. Do not re-derive
  output→source mapping in `editor.odin` or a compositor. Transitions, camera and
  overlays add layers and opacity in `scene`; export compositing must consume the
  same plan (the current FFmpeg fast path is the no-effect case).
- Player queue order, free slots, presenting slot and drain accounting live in
  `player_state.Queue`; do not index the slot arrays directly. Staging matches go
  through `player_state.stage_matches`.
- Player, pending audio start, play anchor and restart backoff live in
  `editor_state.Transport`; do not add another copy on `editor` or read them from
  `player.odin` directly. Pending audio start is decided once per editor tick by
  `editor_state.pending_audio_due` (over `model.audio_start_due`); the player
  receives `player_hold_clock` and exposes `player_target`, `player_has_frame`
  and `player_presented_time` as observations instead of owning that policy.
- The playing tick is planned by `editor_state.tick_plan`: pause reason, prepare
  candidate, audio start, playhead step and cut selection are decided there.
  `timeline_frame` only applies the plan; do not add tick ordering back into
  `editor.odin`.
- The export rows assert content, not only the container: keep `out_luma`,
  `rmse_src`, the cut `ab_diff` and `audio_db` in the default rows, and keep
  `tiny-b` visibly different from `tiny` so a source change is observable.
- Export writes `<output>.partial.mp4` and renames it into place on success, so
  a cancelled or failed export leaves no file at the destination and no staging
  file behind. Keep the rename (not a direct write) and keep the cancel cleanup.
- `editor_reset` owns the document and interaction reset; the render scenes and
  `editor_unload` both call it. Add a new editor field there, not to a second
  hand-written list.
- Write files with `os2.write_entire_file` (or `core:os.open` with `O_CLOEXEC`).
  `core:os.open` marks the handle inheritable, and `os2.process_start` spawns
  children with `CreateProcessW(inherit_handles = true)`, so a concurrent
  FFmpeg child can inherit a temp file and the atomic rename then fails with
  `Permission_Denied`. The project, Cap and settings writers follow this rule.
  All process creation goes through `child.start_desc`; the tier-0 source scan
  fails a direct `os2.process_start` and a `core:os.open` outside
  `suite/report.odin` and test files.
- Preview audio keeps its samples in `audio_ring.Ring`; the callback only calls
  `read_into` (zero-fill and starvation included) and the worker calls `write`.
  Do not copy the ring in the callback or read the raw counters at call sites.
- The prepared cut is applied by `editor_state.activate_prepared` over a
  `Handoff` port. The ordering is audio activation, then the reader switch, then
  the restart fallback; do not move that sequence back into `editor.odin`.
- Input mapping lives in `editor_state.timeline_action`; `timeline_event` only
  translates BUI events and executes the returned `Action`. Do not add new key
  or gesture dispatch to `editor.odin`.
- `preview_audio_engine.step` is the worker body; the worker only sleeps on
  `.Idle`. Keep `step` free of sleeps and wall-clock waits so tests can drive it
  deterministically.
- Capture tick claiming, queue eviction and encoder repeat live in
  `src/recorder/loop`; the two workers only poll, sleep and call the steps. Do
  not move that logic back into `session.odin`.
- Recorder start/stop ordering, the capture handshake timeout, partial release
  and mux/rename cleanup live in `src/recorder/session_engine` over its port
  table; `session.odin` supplies adapters only.
- Background job state (start/finish/take-once, cancel latch, owned strings,
  elapsed) and the autosave policy live in `src/job`; `export_job.odin` keeps
  the thread and BUI, and `editor_autosave_tick` asks `job.autosave_due`.
- Windowed rows treat a non-drawing window (GPU ready, frame callbacks below
  `harness.WINDOW_MIN_CALLBACK_RATE`, nothing presented) as an environment
  skip, not a decode failure; `-Perf` passes `--deny-skips` so acceptance
  cannot hide it.
- The `render` scenes rasterize the app offscreen. A layout change updates
  `goldens/render/*.png` with `check.ps1 -Only render -UpdateGoldens` and commits
  the PNGs; never hand-edit a golden.

## Performance Tuning

- Parameterize before tuning. Expose tuning values as `CAP_*` environment
  variables parsed once in `src/options` and handed to the service through its
  configure proc; do not read environment variables at call sites. Sweep one
  build; do not edit a constant and rebuild per value.
- Batch 2-5 related edits and all diagnostics the hypothesis needs, then check,
  build once and run one short probe. A build for another log line is waste.
- Use 5-10 s probes while tuning; one 60 s acceptance run per milestone.
- Put probe command lines in `scripts/` or `check.ps1`, not inline shell chains.
- Serialize benchmarks. A contaminated result costs more than the run.
- Write results once. Keep one table under `.build/` and update the docs when
  the numbers freeze.
- Audit the first working slice for threading, lifetime and resource ownership
  before optimizing. Apply high-severity findings in a separate pass.

## Working Style

- Use `todowrite` for a multi-step milestone; keep it in sync with `plan.md`.
- Start each plan item in a fresh session and hand off through `plan.md`.
- Batch independent tool calls; after an edit, read the changed range or grep
  the symbol instead of re-reading the file.
- Use `glob` to find fixtures. Do not list `.build/` just to find one file.
- Read build and probe logs with `read`/`grep`; do not pipe `Get-Content` into
  `Select-String` or `Select-Object`.
- Keep shell commands single-purpose; use the tool's `workdir` instead of
  `Set-Location`. Do not chain unrelated commands with `;` or `&&`.
- Edit Odin sources with the `edit` tool. Never rewrite a source file with
  PowerShell `Set-Content`/`Replace`; use `edit` with `replaceAll` for renames.
- Odin style: tabs, snake_case procedures and fields, `proc "c"` for C bindings.
  Do not add formatter overrides. The root comments policy applies; prefer
  better names and types over comments.

## Subagents

- Use subagents for divisible work: research, fixtures, harnesses and audits.
  Run as many in parallel as the work allows, keep edits to disjoint files, and
  require a concise summary with numbers and paths.
- One subagent owns benchmarks at a time. Unit tests, correctness tests and
  research can run in parallel.
- Use one audit subagent after the first vertical slice. It reads the working
  code, not the root transcript, and reports severity-ranked findings.
- Do not repeat a subagent's research in the root; read only the sections
  needed to integrate it.
