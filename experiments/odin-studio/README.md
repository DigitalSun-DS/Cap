# Cap Studio — Odin + BUI spike

An exploration of a local-only Cap Studio built in Odin with
[BUI](https://github.com/ppmpreetham/BUI) for the UI. This branch does not
change the Rust desktop app; it adds a parallel implementation under
`experiments/`.

## Status

- **M0** — `bui_kit` (vendored BUI v0.5.1) links into an Odin binary; static
  MSVC CRT.
- **M1** — native Win32 window, BUI context, host callbacks, timer.
- **M2** — Studio placeholder shell: capture panel, preview and timeline
  placeholders, demo settings, light/dark toggle, live recording clock.
- Headless verification: `--smoke` creates and renders a native window;
  `--shot` renders the same tree to `.build/shot.png`.

No capture, encoding, editing or export exists yet. Nothing in this app talks
to a server.

## Build

Requirements:

- Odin (tested with `dev-2025-12-nightly`)
- CMake ≥ 3.20
- Visual Studio Build Tools (MSVC, x64)
- PowerShell

```powershell
# builds BUI if needed, copies its libs, then runs the app
powershell -NoProfile -File build.ps1

# compile only
powershell -NoProfile -File build.ps1 -NoRun

# force a fresh BUI build
powershell -NoProfile -File build.ps1 -Rebuild

# non-interactive checks
.\.build\cap-studio.exe --smoke
.\.build\cap-studio.exe --shot
```

BUI is a submodule pinned to tag `v0.5.1`. The build copies
`bui_kit.lib` / `bui_gpu.lib` / `bui_core.lib` into `src/lib/` (gitignored) from
`.build/bui/`.

## Layout

```
build.ps1              CMake + odin driver
src/main.odin          app shell and demo state
src/bui/bui.odin       hand-written Odin binding over BUI_kit.h (subset)
docs/bui-api-notes.md  source-grounded C API reference
docs/architecture.md   scope and engine plan
vendor/bui             BUI, pinned v0.5.1
```

## Scope

Keep: Studio capture (display/window/area, camera, mic), local project files,
editor, local export, settings, permissions/onboarding, tray/hotkeys.

Drop: pro/licence, accounts/auth, uploads/sharing/comments, the web app and
server APIs, cloud AI, and all Notes/meetings/calendar/diarization. Also out of
scope for now: Instant mode, screenshots, local AI enhance/auto-zoom, Library.

## Licence

BUI is GPL-3.0 (kit headers GPL-2.0-or-later); linking it makes this app
GPL/AGPL-bound. The repository is AGPL-3.0.
