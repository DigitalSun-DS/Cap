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
  `check.ps1 -Tier 0` adds the registry build and runner self-test.
- Pure logic belongs in a package with `@(test)` procs beside it, not in
  `package main`. Keep pure packages free of win32, BUI and process imports.
  Use the app-binary harness for integration and hardware behavior. Route new
  decisions to the matching package: timeline/project/playback math and
  selection to `src/model`; view math, hit testing, trim/scrub sessions, audio
  run boundaries, the cut transition and speed presets to `src/editor_state`;
  output-time frame/layer plans and export segments to `src/scene`; player
  queue selection, draining and stage matching to `src/player_state`; preview
  audio slot selection, activation and position to `src/preview_audio_state`;
  export graph decisions to `src/export`. Do not grow decision logic in the app
  service files (`editor.odin`, `player.odin`, `decode.odin`,
  `preview_audio.odin`).
- Use the lowest sufficient tier: tier 0 package tests (one `tools/test-all`
  `-all-packages` run by default; `-Only <package>` for isolation), tier 1
  software/process work (`check.ps1 -Tier 1 -Headless`; no BUI, MSVC or
  `src/lib`), tier 2 window/GPU/audio and app wiring. Use the windowless app
  rows before a windowed case: `-Only commands` drives
  split/delete/undo/speed/trim/save, and `-Only shot` covers the scrub overlay;
  both run with a locked desktop. Reserve the window/GPU/audio cases for player,
  decoder, capture and audio changes. `scripts/quick.ps1` runs tier 0-1 plus the
  windowless app rows in one command.
- `scripts/check.ps1` schedules and times out. Assertions belong in the test:
  pass `--gate metric=max` (or `metric>=min`) and let the binary fail itself.
  `gates` are applied to every run; `perf_gates` only with `-Perf`. A full tier-2
  run builds Release because the player, seek, A/V and rate cases
  are real-time; `-Perf` enables the playback acceptance bars and passes the
  thresholds from `src/harness/thresholds.odin`. `-Only` picks Debug for a
  functional selection (commands, encode, mux, scale, list-sources, decode,
  decode-compare, shot, smoke) and Release when any selected case is real-time;
  `-DebugBuild` forces Debug and `-Perf`/`-ReleaseBuild` force Release. Tier 2
  rows marked `desktop` need an unlocked desktop; `check.ps1` reports a
  `desktop: locked` failure for them instead of attributing it to the app, and
  windowless rows still run. Use `-Only <name>` to run one case. The runner's
  own helpers are covered by `scripts/check-selftest.ps1`, which runs as part of
  a full tier 0 pass; run it directly after editing `scripts/CheckLib.ps1`.
- Every converted test prints one JSON result line and exits nonzero on
  failure. Prefer adding a metric over widening a regex. Metric names are the
  harness contract; rename one only with its gate in the same change.
- A new case is one row in `src/harness/harness.odin` (flag, tier, scope,
  `json`, `source`, summary) plus a runner in the matching runner table: the
  `headless` package table for tier 1, the UI table in `src/ui_tests.odin` or
  `src/runners.odin` for the app binary. Scheduling data that only the runner
  needs goes in `TEST_CONFIGS` in the same file (`window`, `desktop`,
  `preferred`, `realtime`, `timeout`, `args`, `gates`, `wall`, `variant_of`,
  `variant_env`); `realtime` marks the cases that need the Release build. Use
  `{ThresholdName}` placeholders resolved by the registry binary from
  `src/harness/thresholds.odin` and a `?metric=` gate for a threshold that may be
  zero. A `variant_of` row re-runs its base case with `variant_env` (the scrub
  backends are the example), so do not add per-case branches to `check.ps1`.
  `source` selects the media argument (`file`, `compare_file`, `cap_project`,
  `file_or_project`, `cut_project`, `tiny_cut_project`, `none`). The two cut
  sources are the source-changing regression: `player-cut`, `av-sync-cut` and
  `export-cut` use them by default. Scope is `package` (tier 0, `odin test
  <package>`), `headless` (tier 1) or `app` (tier 2); `check.ps1` matches the
  row scope to the binary it built. Mark `desktop` only for a case that needs
  an unlocked desktop; windowless app cases still run when the desktop is
  locked. `--list-tests --json` is the machine-readable inventory and emits
  resolved `args`, `timeout`, `wall` and structured `gate_list`/`perf_gate_list`; `--all-tiers`
  makes the tier 0-1 list binary emit every tier. `check.ps1` derives the `-Only`
  package list from it, builds `cap-studio-list.exe` on demand, and reads the
  same rows before the app build to choose Debug or Release. The default tier 0
  run uses `tools/test-all`; its imports and each package's `SUITE_PATH` are
  compared with the registry by a `@(test)`, so a missing import is a compile
  error and a missing registry row fails the suite.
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
- The preview player is MF/DXVA hardware-only and decodes at up to 1280x720.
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
- Write files with `os2.write_entire_file` (or `core:os.open` with `O_CLOEXEC`).
  `core:os.open` marks the handle inheritable, and `os2.process_start` spawns
  children with `CreateProcessW(inherit_handles = true)`, so a concurrent
  FFmpeg child can inherit a temp file and the atomic rename then fails with
  `Permission_Denied`. The project, Cap and settings writers follow this rule.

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
