# Cap Studio — Odin + BUI spike

An exploration of a local-only Cap Studio built in Odin with
[BUI](https://github.com/ppmpreetham/BUI) for the UI. This branch does not
change the Rust desktop app; it adds a parallel implementation under
`experiments/`.

## Status

- **M0** — `bui_kit` (vendored BUI v0.5.1) links into an Odin binary; static
  MSVC CRT.
- **M1** — native Win32 window, BUI context, host callbacks, timer.
- **Capture** — display, window and area sources.
  - Display/area: DXGI Desktop Duplication with a fixed crop and cursor
    compositing.
  - Window: Windows Graphics Capture (follow the window, even when occluded)
    or a DXGI screen-region crop when **Follow window** is off.
  - Source picker for monitors and top-level windows, Refresh, and a
    full-screen layered area selector with a live size label.
  - FFmpeg hardware H.264 selection (NVENC/QSV/AMF/MF, x264 fallback), quality
    cap, one-second GOPs, CFR pacing, microphone + AAC mux.
- **Editor** — preview and a single-clip timeline. Drag to seek with a JPEG
  scrub filmstrip, wheel or +/− to zoom, Fit, Play/Pause, time readout, and an
  Open… file dialog. A finished recording loads automatically.
- **Headless checks** — `--smoke`, `--shot`, `--record-test`, `--list-sources`,
  `--record-window`, `--record-window-region`, `--record-area`,
  `--record-fps`, `--no-mic`, `--area-test`, `--thumbs-test`, `--encode-test`,
  `--mic-test`, `--mux-test`.
- See [`docs/rust-parity.md`](docs/rust-parity.md) for the Rust comparison and
  [`docs/capture.md`](docs/capture.md) for the capture architecture.

Known limits: the editor handles one clip with no trimming, effects, project
files or export yet; preview audio is muted (BUI's video is silent); window
resizes do not rescale the output yet; WGC window capture needs Windows 10
1903+; the microphone buffer is capped at 10 minutes; system audio and camera
are not implemented. Window capture errors instead of silently falling back
when WGC is unavailable; turn **Follow window** off to use the screen region.
Capture is blocked by the OS (`E_ACCESSDENIED`) while the desktop shows
protected/DRM content, and the recorder wakes the display and holds off idle
sleep while recording.

## Build

Requirements:

- Odin (tested with `dev-2025-12-nightly`)
- CMake ≥ 3.20
- Visual Studio Build Tools (MSVC, x64)
- Windows 10 1903+ for Windows Graphics Capture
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
.\.build\cap-studio.exe --list-sources
.\.build\cap-studio.exe --record-test --record-seconds 2
.\.build\cap-studio.exe --record-test --record-window "Notepad" --record-seconds 2
.\.build\cap-studio.exe --record-test --record-window-region "Notepad" --record-seconds 2
.\.build\cap-studio.exe --record-test --record-area 100 100 800 600 --record-seconds 2
.\.build\cap-studio.exe --record-test --record-fps 120 --no-mic --record-seconds 2
.\.build\cap-studio.exe --area-test
.\.build\cap-studio.exe --thumbs-test --open "C:\path\to\clip.mp4"
.\.build\cap-studio.exe --encode-test
.\.build\cap-studio.exe --mic-test
.\.build\cap-studio.exe --mux-test
```

BUI is a submodule pinned to tag `v0.5.1`. The build copies
`bui_kit.lib` / `bui_gpu.lib` / `bui_core.lib` into `src/lib/` (gitignored) from
`.build/bui/`.

## Layout

```
build.ps1              CMake + odin driver
src/main.odin          app shell, source picker, recording actions
src/editor.odin        preview, timeline, scrub coordination
src/thumbs.odin        background JPEG filmstrip for scrubbing
src/area_select.odin   full-screen layered area selector
src/recorder/          source model, capture, WGC, cursor, encoder, mic, session
src/bui/bui.odin       hand-written Odin binding over BUI_kit.h (subset)
docs/bui-api-notes.md  source-grounded C API reference
docs/architecture.md   scope, engine plan, project format
docs/capture.md        display/window/area/cursor/encoder design
docs/rust-parity.md    comparison with the Rust Studio
tools/wgc_probe/       isolated WGC proof and frame capture
tools/area_probe/      isolated area-overlay proof
tools/                 capture and microphone probes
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
