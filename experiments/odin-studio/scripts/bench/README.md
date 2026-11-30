# Bench probes

Durable one-off measurements that `scripts/bench.ps1` does not cover. Both take
their inputs as parameters, so run them from any directory.

- `measure-export.ps1 -Exe <binary> -ArgumentString <args> -Stdout <log> -Stderr <log>`
  reports wall time, aggregate CPU time and peak RSS for one process tree
  (including FFmpeg children). Use it to compare a single export or render
  invocation before and after an optimization.
- `measure-quality.ps1 -Reference <source> -Directory <outputs>`
  prints bytes, SSIM and PSNR for each encoded file against the reference. Use
  it when an export tuning change trades size or quality for speed.
  `-FFmpeg <path>` and `-Files <names>` override the defaults.

For repeatable row timings use `scripts/bench.ps1`, which runs the selected rows,
aggregates repeats and hands the passes to `cap-studio-headless --bench-report`
for the comparison against `benchmarks/baseline-default.json` (or
`benchmarks/baseline.json` with `-Scale perf`). For a before/after hypothesis use
`-SaveTo .build/bench/<name>.json` and then `-Baseline .build/bench/<name>.json`;
the committed baseline stays untouched.
