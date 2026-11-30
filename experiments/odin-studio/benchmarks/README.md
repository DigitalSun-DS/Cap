# Benchmark baselines

`baseline.json` is the per-machine reference for `scripts/bench.ps1` (the
`scrub` case defaults to the fast `cap-studio-bench` target; `-Target suite`
uses the app row). It is not
the acceptance bar: the registry ceilings in `src/harness/thresholds.odin` stay
authoritative for "is this still acceptable". The baseline answers the other
question, "did this change help or regress".

Fields:

- `machine`: `COMPUTERNAME` at record time. A different machine only warns.
- `fixture`, `fixture_sha256`: the input the numbers came from. A different
  fixture only warns; the delta is then advisory.
- `build`: the build mode the numbers came from (Release for benchmarks).
- `env`: the `-Env KEY=VALUE` set the numbers came from (empty for a plain run).
- `tolerance_pct`, `tail_tolerance_pct`: the regression allowances recorded
  with the baseline (defaults 30 % and 60 %). `-Baseline` uses them when
  `-Tolerance` / `-TailTolerance` are not passed. Tail metrics (`*_p95_ms`,
  `*_p99_ms`) use the wider bound because this laptop moves 25–50 % between a
  cool and a throttled run; a 2x regression still fails.
- `cases`: one object per row; each metric is the median across the saved
  repeats.

Re-baseline only for a deliberate, measured change:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/bench.ps1 -Case scrub -Repeat 3 -Save
```

Check a change against it:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/bench.ps1 -Case scrub -Repeat 3 -Baseline
```

Every pass is appended to `.build/bench/results.jsonl` (ignored), so a later
session can read the history instead of re-running the comparison. Run one
benchmark at a time; the scripts take the machine-wide perf lock. Keep the
default `-BenchSteps 60 -BenchStepFrames 4` when comparing with the baseline;
change them only for a deliberate scaling probe.
