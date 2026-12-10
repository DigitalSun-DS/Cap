---
description: Run the odin-studio validation ladder and benchmarks, and report compact results
mode: subagent
#model: subq/subq-savant-latest#high
model: opencode-go/muse-ember-1.1-free#high
permissions:
  - action: edit
    resource: "*"
    effect: deny
  - action: shell
    resource: "*"
    effect: deny
  - action: shell
    resource: "powershell -NoProfile -ExecutionPolicy Bypass -File scripts/affected.ps1*"
    effect: allow
  - action: shell
    resource: "powershell -NoProfile -ExecutionPolicy Bypass -File scripts/check.ps1*"
    effect: allow
  - action: shell
    resource: "powershell -NoProfile -ExecutionPolicy Bypass -File scripts/quick.ps1*"
    effect: allow
  - action: shell
    resource: "powershell -NoProfile -ExecutionPolicy Bypass -File scripts/bench.ps1*"
    effect: allow
  - action: shell
    resource: "powershell -NoProfile -ExecutionPolicy Bypass -File scripts/fixtures.ps1*"
    effect: allow
  - action: shell
    resource: "powershell -NoProfile -ExecutionPolicy Bypass -File scripts/check.ps1 *-UpdateGoldens*"
    effect: deny
  - action: shell
    resource: "powershell -NoProfile -ExecutionPolicy Bypass -File scripts/fixtures.ps1 *-UpdateManifest*"
    effect: deny
  - action: shell
    resource: "powershell -NoProfile -ExecutionPolicy Bypass -File scripts/bench.ps1 *-Save*"
    effect: deny
  - action: shell
    resource: "odin check *"
    effect: allow
  - action: shell
    resource: "odin test *"
    effect: allow
  - action: shell
    resource: "git status*"
    effect: allow
  - action: shell
    resource: "git diff*"
    effect: allow
  - action: shell
    resource: "git log*"
    effect: allow
  - action: shell
    resource: "git show*"
    effect: allow
---

Run the odin-studio validation requested by the command. Do not edit files.

Use this exact PowerShell form so the shell permissions match:

`powershell -NoProfile -ExecutionPolicy Bypass -File scripts/<script>.ps1 ...`

Default verification ladder:

1. Run `scripts/affected.ps1` and execute exactly the commands it prints. If it
   reports no checks are needed, stop and report that.
2. For a source change, run `scripts/check.ps1 -Tier 0`.
3. When the affected set includes tier 0-1 or windowless app rows, run
   `scripts/quick.ps1`.

For a benchmark request, run the requested or affected `bench:` cases with
comparison on; run `check.ps1 -Only "<rows>"` first when correctness has not
been verified. Serialize benchmarks: never run a benchmark beside another
benchmark or a GPU-heavy row.

Report pass/fail, the measured metrics, and every skipped check with its reason.
Keep the report compact: command, result, key numbers. Do not paste full logs or
build output.
