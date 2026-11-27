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
    cap, one-second GOPs, CFR pacing, microphone and optional system audio with
    AAC mux.
- **Editor** — multi-clip timeline with source-range clips, trimming, split,
  delete, undo/redo, speed presets, a JPEG filmstrip plus warm MF/DXVA
  exact-frame scrub frames (FFmpeg fallback), preview audio for embedded tracks,
  zoom/Fit, Play/Pause, project save/open (`.capodin.json`), opening Rust Cap
  project directories (`recording-meta.json` plus an optional
  `project-config.json`), and **Save Cap…**, which writes a new Cap-compatible
  project directory. A finished recording loads automatically. A Cap project
  opens without being written back; Save still prompts for a new
  `.capodin.json`.
- **Export** — local MP4 from the timeline through FFmpeg, with hardware H.264
  selection and AAC, filling missing source audio with silence. `CAP_ENCODER`
  forces an encoder; `CAP_EXPORT_BPP` (for example `0.12`) targets a
  bits-per-pixel bitrate like Rust's quality presets instead of the CQ/CRF
  default.
- **Headless checks** — `--smoke`, `--shot`, `--record-test`, `--list-sources`,
  `--record-window`, `--record-window-region`, `--record-area`,
  `--record-fps`, `--no-mic`, `--area-test`, `--thumbs-test`, `--timeline-test`,
  `--project-test`, `--cap-project-test`, `--cap-write-test`, `--export-test`,
  `--decode-test`, `--audio-test`, `--system-audio-test`, `--scale-test`,
  `--rate-test`, `--scrub-benchmark`, `--encode-test`, `--mic-test`, `--mux-test`.
- See [`docs/rust-parity.md`](docs/rust-parity.md) for the Rust comparison,
  [`docs/performance.md`](docs/performance.md) for the relative probes,
  [`docs/editor.md`](docs/editor.md) for the timeline/project/export model and
  [`docs/capture.md`](docs/capture.md) for the capture architecture.
- See [`plan.md`](plan.md) for current status, priorities and next steps.

Known limits: Odin projects save as `.capodin.json`. Rust Cap project
directories open without being written back; **Save Cap…** writes a new
display-only Cap project directory with the timeline clips, remapped recording
segments and hardlinked or copied media. It points each segment's `mic` at the
same muxed `display.mp4`, ignores transitions, camera, cursor, keyboard,
separate mic/system tracks and the other Cap tracks, and Save still writes
`.capodin.json` unless Save Cap is used. Preview audio is best-effort and only
plays audio embedded in the source MP4; separate Cap microphone/system tracks are
silent. Exact-frame scrubbing uses one warm Media Foundation source reader per
source with DXVA hardware decode and a D3D11 staging readback, so release builds
measure a 4.7 ms drag median and 26–119 ms region seeks on 1080p60. If MF or
DXVA is unavailable it falls back to one persistent FFmpeg `image2pipe` session
per source; `CAP_SCRUB_DECODER=ffmpeg` forces that path. Export fills
missing source audio with silence; transitions,
overlays and camera are not implemented; WGC window capture needs Windows 10
1903+; audio buffers are capped at 10 minutes; system audio records the default
output only. Window capture errors
instead of silently falling back when WGC is unavailable; turn **Follow window**
off to use the screen region. Capture is blocked by the OS (`E_ACCESSDENIED`)
while the desktop shows protected/DRM content, and the recorder wakes the display
and holds off idle sleep while recording.

## Build

Requirements:

- Odin (tested with `dev-2025-12-nightly`)
- CMake ≥ 3.20
- Visual Studio Build Tools (MSVC, x64)
- Windows 10 1903+ for Windows Graphics Capture
- FFmpeg + ffprobe (beside the executable, under `target/ffmpeg/bin`, or set
  `CAP_FFMPEG` / `CAP_FFPROBE`)
- PowerShell

```powershell
# builds BUI if needed, copies its libs, then runs the app
powershell -NoProfile -File build.ps1

# compile only
powershell -NoProfile -File build.ps1 -NoRun

# optimized build for performance probes
powershell -NoProfile -File build.ps1 -Release -NoRun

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
.\.build\cap-studio.exe --timeline-test
.\.build\cap-studio.exe --project-test --open "C:\path\to\clip.mp4"
.\.build\cap-studio.exe --project-test --keep-project --open "C:\path\to\clip.mp4"
.\.build\cap-studio.exe --cap-project-test --open "C:\path\to\cap-project"
.\.build\cap-studio.exe --cap-write-test --open "C:\path\to\clip.mp4"
.\.build\cap-studio.exe --export-test --open "C:\path\to\clip.mp4"
.\.build\cap-studio.exe --export-test --open-project "C:\path\to\project.capodin.json"
.\.build\cap-studio.exe --decode-test --open "C:\path\to\clip.mp4"
.\.build\cap-studio.exe --audio-test --open "C:\path\to\clip.mp4"
.\.build\cap-studio.exe --rate-test --open "C:\path\to\clip.mp4" --rate-speed 2
.\.build\cap-studio.exe --scrub-benchmark --open "C:\path\to\clip.mp4" --bench-steps 30 --bench-step-frames 4
$env:CAP_SCRUB_DECODER="ffmpeg"  # force the FFmpeg fallback for comparison
.\.build\cap-studio.exe --record-test --record-seconds 3 --system-audio
.\.build\cap-studio.exe --system-audio-test
.\.build\cap-studio.exe --open-project "C:\path\to\project.capodin.json"
.\.build\cap-studio.exe --open-project "C:\path\to\cap-project"
.\.build\cap-studio.exe --encode-test
.\.build\cap-studio.exe --mic-test
.\.build\cap-studio.exe --mux-test
```

BUI is a submodule pinned to tag `v0.5.1`. The vendored copy carries a playback
patch: `BK_video_set_rate` drops source frames when the frame rate asked for is
higher than the display can show, so clip speeds above 1× apply to the preview.
`build.ps1` applies `patches/bui-video-rate.patch` to the submodule (leaving it
modified in `git status`) and forces a BUI rebuild the first time. The build
copies `bui_kit.lib` / `bui_gpu.lib` / `bui_core.lib` into `src/lib/` (gitignored)
from `.build/bui/`.

## Layout

```
build.ps1              CMake + odin driver
src/main.odin          app shell, source picker, recording actions
src/timeline.odin      source-range clips, mapping, edits, project JSON
src/editor.odin        preview, timeline, playback, scrub coordination
src/cap_project.odin   Cap recording-meta/project-config import and write
src/export/            FFmpeg timeline renderer (separate package)
src/export_job.odin    background export worker and UI polling
src/thumbs.odin        background JPEG filmstrip for scrubbing
src/decode.odin        worker-owned exact frame decode and scrub cache
src/mf/decode.odin     warm Media Foundation/DXVA reader and staged RGB readback
src/preview_audio.odin miniaudio playback of FFmpeg-decoded preview audio
src/area_select.odin   full-screen layered area selector
src/recorder/          source model, capture, WGC, cursor, encoder, mic, system audio, session
src/bui/bui.odin       hand-written Odin binding over BUI_kit.h (subset)
docs/bui-api-notes.md  source-grounded C API reference
docs/architecture.md   scope, engine plan, project format
docs/editor.md         timeline model, project file, export graph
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
