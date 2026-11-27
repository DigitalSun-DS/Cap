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
- `src/timeline.odin`, `src/cap_project.odin`, `src/export/` — model, Cap
  import/write and FFmpeg export.
- `build.ps1`, `plan.md`, `docs/`.

## Build And Checks

- Fast type check from `experiments/odin-studio`: `odin check src`.
- Full build: `powershell -NoProfile -ExecutionPolicy Bypass -File build.ps1 -NoRun`.
- Use `-Release` for performance probes; debug builds are for functional tests
  only.
- Run the built executable from the experiment directory so relative fixtures
  under `.build/` resolve: `.\.build\cap-studio.exe ...`.
- Odin style: tabs, snake_case procedures and fields, `proc "c"` for C
  bindings. Do not add formatter overrides.
- The root comments policy applies. Prefer better names and types over comments.

## Headless Tests

Every headless mode must exit. Run one with a timeout and never let it block the
session. If a windowed mode hangs, kill `cap-studio` before starting another.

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

Run performance tests **one at a time**. Two `cap-studio` instances at once
contend for the GPU, decoder and audio device and produce false regressions.
Use summary-only output for long probes; keep raw logs under `.build/`.

Player-specific test rules:

- Use 5–10 s runs while tuning and one 60 s acceptance run per milestone.
- `--player-test` starts the scrub worker too, so it also covers the shared
  MF/D3D lifetime path.
- `--player-seek-test` checks paused seek accuracy; it should land on the
  requested frame.

## Preview And Player Constraints

- Preview playback requires BUI's GPU raster. Do not add a CPU-raster playback
  path for 1080p60; it is over budget.
- The preview player is MF/DXVA hardware-only and decodes at up to 1280×720.
  Sources MF rejects have no preview player. Export remains full resolution.
- Audio is the master clock. The player advances a QPC video clock, corrects
  toward the audio position, snaps only on large jumps (150 ms), selects with a
  12 ms lead and a 2.5-frame stale cutoff, and keeps four decode-ahead frames.
  These are tuned defaults; measure before changing them.
- Contiguous same-source cuts reuse the open reader and are gapless.
  Source-changing cuts reopen or seek and briefly hold the last frame.
- NV12 texture import into BUI's D3D11 raster is the next decode improvement.
  Do not add a CPU readback fallback for the player.

## Performance Tuning Loop

- **Parameterize before tuning.** Expose tuning values as environment or CLI
  options (`CAP_PLAYER_*`) so one build can sweep lead, stale cutoff, snap
  threshold, selection mode and pacing. Do not edit a constant and rebuild for
  each value.
- **Batch changes.** Make 2–5 related edits, then run `odin check` once, build
  once, and run one short probe. Target no more than ~10 builds and ~15 short
  runs for a milestone.
- **Combine build and test.** Prefer one script or shell call that runs
  `odin check`, builds, and only runs the probe if the build passes. Avoid
  spending one turn on a build and the next on its test.
- **Use short probes.** 5–10 s is enough to compare frame pacing and A/V.
  Reserve the 60 s run for milestone acceptance; do not run it after every
  tweak.
- **Serialize benchmarks.** Never run two performance tests concurrently.
  A contaminated result costs more time than the test.
- **Audit the first working slice.** Spend five minutes on a focused
  threading/lifetime review before optimizing. Hand high-severity findings to a
  fresh implementer subagent instead of growing the root context.
- **Write results once.** Keep one results table under `.build/` and update
  `docs/performance.md`, `docs/rust-parity.md` and `plan.md` when the numbers
  freeze. Avoid number-churn edits after every run.
- **Batch tool calls.** Aim for at least 2.5 tool calls per turn. Use ranged
  reads; after an edit, read the changed range or grep the symbol instead of
  re-reading the file.
- **Start each plan item in a fresh session.** Hand off through `plan.md` and
  stop when the item is done. A milestone carried in an old root becomes
  expensive because every turn replays the accumulated context.

## Subagents

- Use subagents for independent modules, research, benchmark harnesses and
  audits. Give each a narrow deliverable and require a concise summary with
  numbers and file paths.
- Do not let two subagents run performance tests at the same time. Assign one
  test owner.
- The audit subagent is high value after the first vertical slice. A fresh
  implementer can apply the report; keep fixes out of the root transcript.
- Do not repeat a subagent's research in the root; read only the sections
  needed to integrate it.
