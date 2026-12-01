---
name: Odin Studio
description: Use for any work under experiments/odin-studio: plan items, Odin/BUI builds, tiered checks, benchmarks, render goldens, project formats, or the multi-track editor.
---

# Odin Studio workflow

This skill is the short operational loop for the Odin/BUI experiment. `AGENTS.md`
is the authority; `plan.md` owns milestones and handoff; `docs/architecture.md`
has the decision-routing table; `docs/testing.md` owns the test registry.

## Start a slice

1. Read the current item in `plan.md` and the matching rows in
   `docs/architecture.md` and `docs/testing.md`.
2. Use `/odin-explore <area>` for a read-only map when the slice spans more than
   two packages. Do not re-read the whole repository in the root.
3. Decide which package owns each decision before editing. App files
   (`editor*.odin`, `player.odin`, `main.odin`, `session.odin`,
   `export_job.odin`) keep adapters and wiring only.
4. For parallel implementers, create a worktree per agent
   (`tools.opencode.worktree_create`). Odin compiles and tests a package as one
   unit, so "disjoint files" in the same package is not isolation.

## Commands and agents

- `/odin-explore <area>` — read-only map with `odin-explore`.
- `/odin-review` — severity-ranked review of the working tree with
  `odin-reviewer`.
- `/odin-verify` — affected checks, tier 0 and quick.
- `/odin-bench` — serialized benchmark comparison.
- `/odin-handoff` — update `plan.md`/docs and summarize the next item.

## Validation ladder

Run the cheapest loop that can fail:

1. `powershell -NoProfile -ExecutionPolicy Bypass -File scripts/affected.ps1`
2. the commands it prints (`odin test <package>`, `-Only <rows>`, `quick`, or a
   rebuild)
3. `odin test tools/test-all -all-packages` for all pure suites
4. `scripts/check.ps1 -Tier 0` for the registry, strict vet lanes, generated
   aggregate and runner selftest
5. `scripts/quick.ps1` for tier 0-1 plus the windowless app rows
6. targeted `-Only` rows; `-Perf` for acceptance gates
7. a `bench:` command when affected prints one

Do not guess a row. New app files need a `scripts/affected.ps1` mapping row or
an explicit exemption. New pure packages need a `SUITE_PATH`, a registry row,
and `odin run tools/gen-aggregate`.

## Build modes

- `build.ps1 -NoRun` — plain app.
- `build.ps1 -NoRun -Suite` — suite host for `check.ps1`.
- `build.ps1 -Headless` — tier 0-1 binary; no BUI, MSVC or `src/lib`.
- `build.ps1 -NoRun -OdinOnly` — fast rebuild after `src/lib` exists.
- Redirect build output to a log; check `$LASTEXITCODE` and the exe timestamp.
- Never edit `tools/test-all/aggregate.odin`, `scripts/fixtures.manifest.json`,
  `src/lib/*.lib` or `vendor/bui` by hand.

## Golden and app rows

- After a timeline/layout change run `check.ps1 -Only render`; record a
  deliberate visual change with `-UpdateGoldens` and commit the PNGs.
- Windowless app rows before windowed ones: `commands`, `render`, `ui`,
  `export-ui`, `lifecycle`, `shot`.
- Window/GPU/audio rows only for changes that need them.
- No settle sleeps in tests; await state or a deadline loop.

## Benchmarks

- Serialize benchmarks; never overlap with another GPU-heavy run.
- Inner loop: `scripts/bench.ps1 -Case <rows> -Repeat 3 -Scale default`.
- Acceptance: `-Scale perf`; `-Save` only for a deliberate measured change.
- A noisy run is repeated, not silently rebaselined. Record the command,
  fixture, build mode and caveat when numbers freeze.

## Finish and hand off

- Run the affected checks and report measured numbers, not just PASS.
- Commit in conventional style; no attribution trailers.
- Update `plan.md` with the completed item, validation numbers, remaining risks
  and the next item. Update the owning doc when behavior or a frozen number
  changes.
- Start the next plan item in a fresh session.
