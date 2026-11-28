# Odin Studio Branch Rules

Scope: work under `experiments/odin-studio` on the Odin/BUI branch. The root
`AGENTS.md` still applies for the comments policy, commits, deep investigation
and general safety. This file overrides it only where the Odin experiment needs
something more specific.

## Branch Context

- This is a local-only Odin + BUI experiment. Do not modify the Rust app, the
  root crates, or shared packages to make this experiment work.
- `plan.md` is the milestone and handoff source; `docs/` holds the architecture,
  performance, editor and Rust-parity notes.
- `.build/` is ignored scratch space: fixtures, logs, screenshots, temporary
  projects and benchmark output. Never commit it.
- `vendor/bui` is a submodule. Do not edit it by hand. `build.ps1` applies
  `patches/bui-video-rate.patch` when needed; a dirty submodule is expected
  until immediately before committing.
- `src/lib/*.lib` are copied build artifacts. Do not edit them; rebuild with
  `build.ps1`.
- Inside `vendor/bui` and `vendor/bui/website`, their own `AGENTS.md` files
  apply. Do not modify those submodules.

## Layout

- `src/main.odin` — app shell, window setup, test dispatch.
- `src/editor.odin` — timeline, preview, playback, editing.
- `src/player.odin` — custom BUI preview player and audio-mastered clock.
- `src/preview_audio.odin` — miniaudio output and FFmpeg mix ring.
- `src/decode.odin`, `src/mf/decode.odin` — scrub and player frame decode.
- `src/bui/bui.odin` — hand-written C bindings.
- `src/model/` — pure timeline math, project JSON and the `@(test)` suite. No
  win32, BUI or process dependencies; `odin test src/model` runs it in
  milliseconds.
- `src/test_harness.odin` — test tiers, JSON result lines, `--list-tests`,
  `CAP_TEST_DIR` isolation and process exit codes.
- `src/timeline_smoke.odin` — app-level timeline/project test through the real
  model package.
- `src/cap_project.odin`, `src/export/` — Cap import/write and FFmpeg export.
- `scripts/fixtures.ps1` — deterministic fixture generator and verifier.
- `build.ps1`, `plan.md`, `docs/`.

## Build And Checks

- Fast type check from `experiments/odin-studio`: `odin check src` (~0.2 s).
- Model unit tests: `odin test src/model` (~1 s, no binary, no hardware). This
  is the inner loop for timeline math, trims/splits, speed and project JSON.
- If `src/lib/bui_kit.lib` already exists, `build.ps1 -OdinOnly -Release -NoRun`
  rebuilds only the Odin package and skips the BUI patch/copy work.
- Full build: `powershell -NoProfile -ExecutionPolicy Bypass -File build.ps1 -NoRun`.
  Redirect every build to a log (`> .build/build.log 2>&1`); BUI emits hundreds
  of warnings and they do not belong in the conversation.
- Tiered checks: `scripts/check.ps1 -Tier 0` (model unit tests only),
  `-Tier 1` (model + software tests: timeline, export) and `-Tier 2` (adds
  window, GPU decode, playback and audio). Use the lowest tier that can validate
  the change; reserve tier 2 for player/decoder/capture work.
- Fixtures: `scripts/fixtures.ps1` regenerates `.build/fixtures/` and refreshes
  `scripts/fixtures.manifest.json`; `scripts/fixtures.ps1 -Verify` checks
  duration/dimensions/fps without writing. `check.ps1` generates missing default
  fixtures once. Do not hand-edit fixtures or their manifest.
- Every converted test prints one JSON result line and the process exits 1 on
  failure; `check.ps1` parses that line. Prefer adding a metric over widening a
  regex.
- Use `-Release` for performance probes; debug builds are for functional tests
  only.
- After a build, check `$LASTEXITCODE` and the `.build/cap-studio.exe` timestamp
  before running a probe. A probe against a stale binary wastes a full cycle.
- Run the built executable from the experiment directory so relative fixtures
  under `.build/` resolve: `.\.build\cap-studio.exe ...`.
- Odin style: tabs, snake_case procedures and fields, `proc "c"` for C
  bindings. Do not add formatter overrides.
- The root comments policy applies. Prefer better names and types over comments.
- Edit Odin sources with the edit tool. Never rewrite a source file with
  PowerShell `Set-Content`/`Replace`; use `edit` with `replaceAll` for renames.

## Test Architecture

Tiers are part of the design, not a label:

| Tier | Runs | Needs | Parallel |
|---|---|---|---|
| 0 | `odin test src/model` | odin only | yes |
| 1 | `--timeline-test`, `--export-test`, file/process work | fixtures, FFmpeg | yes |
| 2 | window, DXVA decode, playback, audio | GPU, display, audio device | correctness yes; benchmarks no |

Rules:

- Pure logic belongs in `src/model` with no win32, BUI or process imports. The
  app reaches it through the aliases in `src/model_shim.odin`, so call sites do
  not change. Add `@(test)` procs beside the code; `odin test src/model` is the
  default loop for math and project JSON.
- A test proc calls `test_begin(name, tier)`, records `test_metric(...)`, and
  finishes with `test_end()`; failure paths use `test_fail`/`test_abort` so the
  JSON line and exit code are still produced. The registry entry in
  `src/test_harness.odin` drives `--list-tests` and the docs.
- The harness (`scripts/check.ps1`) only schedules, times out and gates on
  named metrics. Assertions belong in the test, not in PowerShell.
- Wait on state, never a fixed sleep: `player_wait_media`, `decode_wait`,
  `thumbs_wait` or a deadline loop that pumps the window. A new `time.sleep`
  in a test path must be justified as a measured interval, not a settle window.
- Keep the JSON metric names stable; they are the harness contract. Rename a
  metric only with the `check.ps1` gate in the same change.

## Output And Tool Discipline

- Use `glob` to find fixtures; do not list `.build/` (hundreds of entries) just
  to find one file.
- Read build and probe logs with `read`/`grep`. Do not pipe `Get-Content` into
  `Select-String` or `Select-Object`.
- Keep each shell command single-purpose; use the tool's `workdir` instead of
  `Set-Location`. Do not chain unrelated commands with `;` or `&&`.
- When a probe needs env vars and arguments, put it in `scripts/` or use
  `check.ps1` instead of inline `set ... && exe` chains.

## Headless Tests

Every headless mode must exit. Run one with a timeout and never let it block the
session. If a windowed mode hangs, kill `cap-studio` before starting another.

- `--list-tests` prints the test registry with tier, needs and summary.
- `--smoke`, `--shot`, `--timeline-test`
- `--decode-test --open <video>`
- `--decode-compare --open <video>`
- `--scrub-benchmark --open <video> [--bench-steps N] [--bench-step-frames N]`
- `--project-test --open <video>`, `--cap-project-test`, `--cap-write-test`
- `--audio-test`, `--av-sync-test`, `--rate-test`
- `--player-test`, `--player-seek-test`
- `--export-test`
- `--list-audio-devices`, `--audio-output`, `--mic-device`, `--system-device`
  (setters must return immediately)

Parallel agents are expected. Correctness tests, unit tests and builds may run
at the same time; each test writes under `CAP_TEST_DIR` (default: the directory
next to the exe) and reads `CAP_SETTINGS_PATH` (default:
`%APPDATA%\CapOdin\settings.json`), so set both when two runs share a machine.
Only performance measurements are serialized: never run two benchmarks, or a
benchmark and another GPU-heavy run, at the same time. Two instances contend for
the GPU, decoder and audio device and produce false regressions. Use
summary-only output for long probes; keep raw logs under `.build/`.
Kill a stale `cap-studio` before a probe and confirm the process exited.

`CAP_CUT_TIMING=1` prints timestamped cut diagnostics; `CAP_PLAYER_STAGE=0`
forces the reader-reopen fallback for comparison.

For a playback milestone, run the serial suite on a project with a
source-changing cut (`check.ps1 -OpenProject <cut>.capodin.json`). The default
single-fixture run never crosses a source boundary.

Player-specific test rules:

- Use 5–10 s runs while tuning and one 60 s acceptance run per milestone.
- `--player-test` starts the scrub worker too, so it also covers the shared
  MF/D3D lifetime path.
- `--player-seek-test` checks paused seek accuracy; it should land on the
  requested frame.
- `check.ps1 -SkipBuild` reports the build as unverified. Only use it after
  confirming `.build/cap-studio.exe` matches the last successful build.

## Preview And Player Constraints

- Preview playback requires BUI's GPU raster. Do not add a CPU-raster playback
  path for 1080p60; it is over budget.
- The preview player is MF/DXVA hardware-only and decodes at up to 1280×720.
  Sources MF rejects have no preview player. Export remains full resolution.
- Audio is the master clock. The player advances a QPC video clock, corrects
  toward the audio position, snaps only on large jumps (150 ms), selects with a
  12 ms lead and a 2.5-frame stale cutoff, and keeps four decode-ahead frames.
  These are tuned defaults; measure before changing them.
- Contiguous same-source cuts reuse the open reader and audio session.
  Source-changing cuts prepare the next audio session and stage the next MF
  reader about 2.5 s ahead; the boundary swaps both without a device stop or
  reader reopen. Edits inside that window fall back to the reopen path.
- Preview audio keeps two fixed session slots. A prepared session must stay in
  the inactive slot until it is activated; never move a session struct while its
  worker thread is running.
- The player, staging and scrub readers share one D3D11 immediate context;
  `readback_dxgi` serializes the copy/map section. Do not add a reader path
  that bypasses that mutex.
- Each player slot carries its own draw size. Do not draw a frame with the
  active source's dimensions after a cut between differently sized sources.
- NV12 texture import into BUI's D3D11 raster is the next decode improvement.
  Do not add a CPU readback fallback for the player.

## Performance Tuning Loop

- **Parameterize before tuning.** Expose tuning values as environment or CLI
  options (`CAP_PLAYER_*`) so one build can sweep lead, stale cutoff, snap
  threshold, selection mode and pacing. Do not edit a constant and rebuild for
  each value.
- **Batch changes and instrumentation.** Make 2–5 related edits, add every
  diagnostic mark the hypothesis needs (gated by a `CAP_*` env), then run
  `odin check` once, build once, and run one short probe. A second build just
  for another log line is waste. Target no more than ~8 builds and ~12 short
  runs per milestone; count a build whose output was swallowed or a probe on a
  stale binary as waste.
- **Use a script for a probe.** Put env-var + argument combinations in
  `scripts/` or use `check.ps1`; do not chain `set ... && exe` or multi-step
  PowerShell with `;` in the conversation. The script also documents the exact
  command line.
- **Use short probes.** 5–10 s is enough to compare frame pacing and A/V.
  Reserve the 60 s run for milestone acceptance; do not run it after every
  tweak.
- **Serialize benchmarks.** Never run two performance tests concurrently.
  A contaminated result costs more time than the test.
- **Audit the first working slice.** Before optimizing, run the audit subagent
  described under Subagents over threading, lifetime and resource ownership
  (session slots, reader hand-off, D3D context, process handles). Apply
  high-severity findings in a separate pass, not in the root transcript.
- **Write results once.** Keep one results table under `.build/` and update
  `docs/performance.md`, `docs/rust-parity.md` and `plan.md` when the numbers
  freeze. Avoid number-churn edits after every run.
- **Batch independent tool calls.** Use ranged reads; after an edit, read the
  changed range or grep the symbol instead of re-reading the file.
- **Use `todowrite` for a multi-step milestone.** Keep the visible steps in
  sync with `plan.md`; mark each one done as it lands.
- **Start each plan item in a fresh session.** Hand off through `plan.md` and
  stop when the item is done. A milestone carried in an old root becomes
  expensive because every turn replays the accumulated context.

## Subagents

- Use subagents for divisible work: research, fixtures, benchmark harnesses and
  audits. Run as many subagents in parallel as the work allows; keep edits to
  disjoint files. Give each a narrow deliverable and require a concise summary
  with numbers and file paths.
- Only performance measurements are serialized: one subagent owns benchmarks at
  a time. Unit tests, correctness tests and source research can run in parallel.
- Use one audit subagent after the first vertical slice. It should read the
  working code, not the root transcript, and report severity-ranked findings.
- Do not repeat a subagent's research in the root; read only the sections
  needed to integrate it.
