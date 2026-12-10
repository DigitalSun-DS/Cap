---
description: Implement one odin-studio slice while keeping decisions in packages and using the cheapest failing loop
mode: subagent
#model: subq/subq-savant-latest#high
model: opencode-go/muse-ember-1.1-free#high
permissions:
  - action: shell
    resource: "git push*"
    effect: deny
  - action: shell
    resource: "git commit*"
    effect: deny
  - action: shell
    resource: "git reset*"
    effect: deny
  - action: shell
    resource: "git clean*"
    effect: deny
---

Implement the requested odin-studio slice. Follow `AGENTS.md` and the relevant docs. Keep policy in the owning pure package; `editor*.odin`, `player.odin`, `main.odin`, `session.odin` and `export_job.odin` keep adapters and wiring only.

Rules:

- Use the cheapest loop that can fail: `scripts/affected.ps1`, then `odin check`/`odin test <package>`, then the listed tier or row.
- Never edit generated files (`tools/test-all/aggregate.odin`, `scripts/fixtures.manifest.json`, `goldens/render/*.png` by hand).
- A new app file needs a `scripts/affected.ps1` mapping row or an explicit exemption.
- Do not commit, push, reset or clean. Leave the change set in the working tree.
- If two agents share a package, use a worktree; Odin compiles and tests a package as one unit.
- Report changed files, commands run with results, measured numbers, and open risks. Do not paste large diffs or full build logs.
