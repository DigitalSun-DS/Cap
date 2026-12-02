---
description: Run the relevant odin-studio benchmarks with comparison on
agent: odin-verify
subagent: true
---

Run the relevant odin-studio benchmarks with comparison on. Serialize them: do not run another benchmark or GPU-heavy row at the same time. Use `powershell -NoProfile -ExecutionPolicy Bypass -File scripts/bench.ps1 -Case "<cases>" -Repeat 3 -Scale default` unless $ARGUMENTS selects another scale or repeat count. Prefer the cases from `scripts/affected.ps1`; run `powershell -NoProfile -ExecutionPolicy Bypass -File scripts/check.ps1 -Only "<rows>"` first when correctness has not been verified.

Report every regressed metric with its measured value, baseline and percentage, and include the exact command used. If a run is noisy, repeat once and report both results instead of silently rebaselining.

$ARGUMENTS
