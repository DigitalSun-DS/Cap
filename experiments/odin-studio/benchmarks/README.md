# Benchmark baselines

The committed baselines are the per-machine reference for `scripts/bench.ps1`.
They are not the acceptance bar: the registry ceilings in
`src/harness/thresholds.odin` stay authoritative for "is this still acceptable".
The baselines answer the other question, "did this change help or regress".

- `baseline-default.json` is the inner loop: the cheap rows a plain
  `check.ps1` runs (30-step scrub, 3 s playback, tiny export, engine rows).
- `baseline.json` is the acceptance scale: the `perf_scale` variants
  (60-step scrub, 60 s playback, 1080p export).

`scripts/bench.ps1 -Scale default` selects the first and `-Scale perf` the
second. `-Save` merges only the selected cases into the selected file.

The file is schema 2. Each case is keyed by `<row>/<runner>` (`scrub/bench`,
`player/app`, ...), so the BUI-free bench target and the suite host never
overwrite each other. Retired cases may remain in an old baseline; they are
ignored unless selected. A case records the measurement identity
next to the numbers:

- `machine`, `git_rev`, `git_dirty`, `odin_version`
- `fixture_path`, `fixture_sha256`, `fixture_bytes`
- `args` (the resolved scale, e.g. `--bench-steps 30 --bench-step-frames 4`)
- `env` (the effective `CAP_*` values, excluding the test-isolation paths)
- `runner`, `build`, `backend`
- `repeats` and one `{median, min, max, count}` per metric

## Reading the result

`scripts/bench.ps1` runs a discarded warmup pass, then the selected passes, and
hands their `results.json` files to `cap-studio-headless --bench-report`. The
report compares every metric through the table in
`src/bench_report/metrics.odin`:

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
producing a misleading delta. A different machine or Odin version only warns. A
missing baseline fails the run; use `-NoBaseline` for a measurement-only probe.

## Re-baseline and compare

```powershell
# record or refresh only the selected cases; unrelated cases are preserved
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/bench.ps1 -Case scrub -Repeat 3 -Save

# compare against the committed default-scale baseline; exits nonzero on a regression
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/bench.ps1 -Case scrub -Repeat 3

# compare against an acceptance-scale baseline
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/bench.ps1 -Case scrub -Repeat 3 -Scale perf

# measurement only, no baseline required and no pass/fail on the numbers
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/bench.ps1 -Case scrub -Repeat 3 -NoBaseline

# ad-hoc A/B: save one side, compare the other, keep the committed file untouched
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/bench.ps1 -Case player -Repeat 3 -SaveTo .build/bench/hyp.json
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/bench.ps1 -Case player -Repeat 3 -Baseline .build/bench/hyp.json
```

Every pass is appended to `.build/bench/results.jsonl` (ignored) with the
identity, label and raw metrics, so a later session can read the history instead
of re-running the comparison. Run one benchmark at a time; the scripts take the
machine-wide perf lock. Keep the registry scale (`-Scale default`, or
`-Scale perf` for acceptance) when comparing with a baseline; change it only for
a deliberate scaling probe, and re-save because the scale is part of the
identity.
