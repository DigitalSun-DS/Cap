# Benchmark baselines

`baseline.json` is the per-machine reference for `scripts/bench.ps1`. It is not
the acceptance bar: the registry ceilings in `src/harness/thresholds.odin` stay
authoritative for "is this still acceptable". The baseline answers the other
question, "did this change help or regress".

The file is schema 2. Each case is keyed by `<row>/<runner>` (`scrub/bench`,
`scrub/app`, `player/app`, ...), so the BUI-free bench target and the suite host
never overwrite each other. A case records the measurement identity next to the
numbers:

- `machine`, `git_rev`, `git_dirty`, `odin_version`
- `fixture_path`, `fixture_sha256`, `fixture_bytes`
- `args` (the resolved scale, e.g. `--bench-steps 60 --bench-step-frames 4`)
- `env` (the effective `CAP_*` values, excluding the test-isolation paths)
- `runner`, `build`, `backend`
- `repeats` and one `{median, min, max, count}` per metric

## Reading the result

`scripts/bench.ps1` runs the selected passes and hands their `results.json`
files to `cap-studio-headless --bench-report`. The report compares every metric
through the table in `src/bench_report/metrics.odin`:

- direction (`lower`, `higher`, `none`)
- tolerance class (`percent`, `tail`, `absolute`) and an optional per-metric
  percentage or absolute floor
- an absolute-value flag for signed metrics such as `lag_p95_ms`

A value inside the baseline's observed `[min, max]` is noise. Otherwise a
regression must exceed both the relative tolerance and the metric's floor. A
metric that is missing from the new run fails when it is compared; a new metric
is recorded with a warning until it gets a spec. Run
`cap-studio-headless --list-metrics` for the current table.

The identity is part of the comparison. A different fixture hash, resolved
args, `CAP_*` set, backend or runner makes the case incomparable instead of
producing a misleading delta. A different machine only warns. A missing
baseline fails the run; use `-NoBaseline` for a measurement-only probe.

## Re-baseline and compare

```powershell
# record or refresh only the selected cases; unrelated cases are preserved
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/bench.ps1 -Case scrub -Repeat 3 -Save

# compare against the committed baseline; exits nonzero on a regression
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/bench.ps1 -Case scrub -Repeat 3

# measurement only, no baseline required and no pass/fail on the numbers
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/bench.ps1 -Case scrub -Repeat 3 -NoBaseline
```

Every pass is appended to `.build/bench/results.jsonl` (ignored) with the
identity, label and raw metrics, so a later session can read the history instead
of re-running the comparison. Run one benchmark at a time; the scripts take the
machine-wide perf lock. Keep the default `-BenchSteps 60 -BenchStepFrames 4`
when comparing with the baseline; change them only for a deliberate scaling
probe, and re-save because the scale is part of the identity.
