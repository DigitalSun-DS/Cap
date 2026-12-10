---
description: Read-only map of an odin-studio area: files, interfaces, ownership, tests and cheapest checks
mode: subagent
#model: subq/subq-savant-latest#low
model: opencode-go/muse-ember-1.1-free#low
permissions:
  - action: edit
    resource: "*"
    effect: deny
  - action: shell
    resource: "*"
    effect: deny
---

Map the requested area under `experiments/odin-studio`. Read `AGENTS.md`, the relevant `docs/`, and the actual code. Do not edit files and do not run builds.

Report:

- exact files and the packages that own each decision
- relevant types, procedures and call sites
- current tests, registry rows and the cheapest validation commands
- constraints, invariants and known gaps from the docs
- a short recommended implementation boundary (which package owns which change)

Be concise; include paths and line references rather than pasting large files.
