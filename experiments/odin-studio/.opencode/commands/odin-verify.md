---
description: Run the odin-studio validation ladder for the current change set
agent: build
---

Verify this odin-studio change set with the cheapest loop that can fail. Do not edit files.

1. Run `powershell -NoProfile -ExecutionPolicy Bypass -File scripts/affected.ps1` and execute the commands it prints.
2. Run `powershell -NoProfile -ExecutionPolicy Bypass -File scripts/check.ps1 -Tier 0`.
3. Run `powershell -NoProfile -ExecutionPolicy Bypass -File scripts/quick.ps1`.
4. If the affected mapping printed a `bench:` command, run that too.
5. Report pass/fail and the measured numbers. Call out any skipped check and why.

$ARGUMENTS
