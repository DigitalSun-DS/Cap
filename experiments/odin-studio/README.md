# Cap Studio — Odin + BUI spike

An exploration of a local-only Cap Studio built in Odin with
[BUI](https://github.com/ppmpreetham/BUI) for the UI. This branch does not
change the Rust desktop app; it adds a parallel implementation under
`experiments/`.

## Status

- **M0** — `bui_kit` (vendored BUI v0.6.0) links into an Odin binary; static
  MSVC CRT.
- **M1** — native Win32 window, BUI context, host callbacks, timer.
- **Capture** — display, window and area sources.
  - Display/area: DXGI Desktop Duplication with a fixed crop and cursor
    compositing.
  - Window: Windows Graphics Capture (follow the window, even when occluded)
    or a DXGI screen-region crop when **Follow window** is off.
  - Source picker for monitors and top-level windows, Refresh, and a
    full-screen layered area selector with a live size label.
  - FFmpeg hardware H.264 capture (NVENC/QSV/AMF only; x264 is diagnostic
    only), quality cap, one-second GOPs, CFR pacing, microphone and optional
    system audio with AAC mux. Capture feeds a bounded frame queue with a
    dedicated encoder worker, so an encoder stall does not stall capture;
    mic/loopback start offsets are aligned from their first callbacks.
    Timestamped cursor samples and clicks are saved beside the recording as a
    `.cursor.json` sidecar for the zoom milestone.
- **Editor** — ordered media and audio tracks with source-range clips,
  trimming, split, delete, undo/redo, speed presets, a JPEG filmstrip plus warm
  MF/DXVA
  exact-frame scrub texture cache (no CPU readback), preview audio for embedded
  tracks and audio tracks,
  zoom/Fit, Play/Pause, project save/open (`.capodin.json`, schema v3; v1 and
  v2 migrate on load), opening Rust Cap
  project directories (`recording-meta.json` plus an optional
  `project-config.json`), and **Save Cap…**, which writes a new Cap-compatible
  project directory. A finished recording loads automatically. A Cap project
  opens without being written back; Save still prompts for a new
  `.capodin.json`. Source-changing cuts stage the next reader and prebuffer the
  next audio session ahead of the boundary, so a prepared cut reopens neither
  side; preview follows the audio clock through play, pause and those cuts.
  The timeline has a ruler band with alignment guides and a playhead handle,
  then the zoom lane and one row per track, all the same height. Each track
  header carries a type icon and icon buttons for hide/mute, lock and audio
  gain; drag a clip to reorder it or drop it on another media lane, and drag
  header labels to reorder tracks. Click a header to select it (a media label
  also becomes the edit lane); the remove-track icon removes the selected lane.
  File and track actions (open, save, export, add/remove track) sit in the app
  bar and the editing actions are grouped in one icon toolbar; every icon button
  has a tooltip. A zoom lane
  above the tracks shows the output-time zoom regions; the add-zoom icon adds
  one around the playhead, dragging an edge or the body retimes it, the amount
  button cycles 1.5–5× and shows the selected region's amount, the glide/instant
  button switches the entry, and the x button deletes it. Preview and the scrub
  overlay both draw through the region's cursor-followed source crop. Editing
  targets one
  active media track (the first media track on
  open, or the lane you click); preview draws the active track as the program
  layer and composites the visible layers above it with a bounded two-reader
  pool (`src/composite`), so an upper lane covers the one below;
  every track and its state survive save/open and undo.
- **Export** — local MP4 from the timeline. The app runs the GPU export host in
  a child process pinned to the discrete adapter, with hardware H.264 and AAC,
  filling missing source audio with silence and mixing every unmuted audio track
  at its gain over the program audio. It renders the program media track and
  overlays the visible upper media layers in track order; a layer fully covered
  by a higher one is left out. Zoom regions crop the composed picture with the
  same cursor-follow rect preview draws. Export is GPU-only: it requires a
  hardware H.264 encoder on the selected adapter and never falls back to x264,
  which is diagnostic only. `CAP_EXPORT_BPP` (for example `0.12`) targets a
  bits-per-pixel bitrate like Rust's quality presets.
- **Render frame** — writes one PNG still at the project output size from the
  current playhead, through the same GPU child host as export. The requested
  time floors to the containing export frame, so the still is the frame a full
  export would write there; the child is hardware-only and leaves no partial
  file on cancel or failure. The toolbar button (or Ctrl+Shift+E) asks for the
  PNG path and names it from the snapped time as
  `<project>-frame-<seconds>.png`, beside a saved `.capodin` project or in the
  recordings directory otherwise.
- **Headless checks** — registry-driven cases, one JSON result line per test,
  exit code 1 on failure. `--list-tests [--json]`, `--test <name>`,
  `--run-suite` and `--all-tiers` are the machine interface; the app binary
  exposes them only in the `-Suite` build (see Build), and a plain app build
  exits 2. Windowless app cases (`--shot`, `--render-test`,
  `--commands-test`) render and edit without a window; the `render` scenes
  compare against committed goldens with per-scene
  diff artifacts. The `ui`, `export-ui` and `lifecycle` rows drive real
  windowless app
  wiring: source toggles, record guards, device dropdowns, the export command
  (empty, cancelled and completed) and the render-frame still, and repeated
  open/unload cycles with a live-resource gate. Unknown arguments exit 2
  instead of opening the UI. Tiers, gates and the registry are
  specified in [`docs/testing.md`](docs/testing.md); the mode catalogue is under
  Build.
- See [`docs/rust-parity.md`](docs/rust-parity.md) for the Rust comparison,
  [`docs/performance.md`](docs/performance.md) for the relative probes,
  [`docs/editor.md`](docs/editor.md) for the timeline/project/export model and
  [`docs/capture.md`](docs/capture.md) for the capture architecture.
- See [`plan.md`](plan.md) for milestones, verification, engineering limits and
  next steps.

Known limits: one monitor is captured at a time; an area that spans monitors is
clipped to the display with the largest overlap. The area overlay was verified
on a single 1920x1080 display at 100% scaling; multiple monitors, mixed-DPI
scaling, HDR and color-managed displays have not been exercised. A secure
desktop (UAC), lock screen or exclusive fullscreen content can hide or block the
overlay, and another topmost window can cover it. Window resizes are scaled to
the initial output size with DXGI cursors composited before the scale. The
cursor is burned in; timestamped samples and clicks are also saved beside the
recording for the zoom milestone. The click-derived region rule and the
cursor-following anchor live in `src/scene`; the editor's zoom lane creates and
edits regions manually (the add-zoom icon) and preview and the scrub overlay draw
the resolved crop; export applies the same crop to the composed picture.
Auto-generation from clicks is not wired to a button yet. The timeline
draws every media and audio track and edits the active media lane; a clip can
move between media tracks. Preview composites the visible media tracks bottom to
top with a bounded pool of two extra decoders, so an upper lane draws over the
active one; a stack taller than the pool keeps its top layers and drops the
bottom ones, and a layer under an opaque one is never decoded. The preview
decoder follows the active track, falling back to the top visible lane when the
active lane has no clip at that time. Layers are transparent-free today: opacity
comes from `scene` and is always 1 until transitions exist. The playhead and
scrub span the program duration, not the active lane. Export renders the primary
media track. Odin projects save
as `.capodin.json` (v3; v1 and v2 files migrate on load). Rust Cap project
directories open without being written back; **Save Cap…** writes a new
display-only Cap project directory with the timeline clips, remapped recording
segments and hardlinked or copied media. It points each segment's `mic` at the
same muxed `display.mp4`, ignores transitions, camera, cursor, keyboard,
separate mic/system tracks and the other Cap tracks, and Save still writes
`.capodin.json` unless Save Cap is used. Preview audio is audio-mastered and
mixes the primary media track's embedded audio, any unmuted audio-track clips
and Cap microphone and system tracks; contiguous
same-source cuts are gapless, and a prepared source-changing cut swaps in a
second prebuffered session plus a staged MF reader at the boundary without a
reader reopen. Preview video is a custom BUI node (`src/player.odin`):
MF/DXVA sequential decode at up to 1280x720, four decode-ahead frames, and a
smooth audio-mastered clock that corrects toward the audio device position. The
upper media tracks come from `src/composite`: bounded decoder pool of two extra
MF readers, each with its own double-buffered GPU texture, driven to the output
time the program frame presents. Layers draw bottom to top with the `scene`
layer opacity. It
requires BUI's GPU renderer; the CPU raster is not used for 1080p60 playback.
The player samples a BGRA8 slot texture on the shared D3D11 device
(`BUI_PIXMAP_TEXTURE`), so playback has no CPU readback: MF's RGB32 sample is
already a single-slice texture with `SHADER_RESOURCE`, and a
`VideoProcessorBlt` converts it into the slot. Exact-frame scrubbing uses the
same pattern: the scrub service caches BGRA8 textures and the overlay draws the
pinned one through `BUI_PIXMAP_TEXTURE`. Sources that MF rejects at open or on a
read error are reported as unsupported: there is no FFmpeg preview fallback. The tier-1 `decode-ffmpeg` / `scrub-engine`
rows are diagnostics of the offline PPM source, not an app path.
`CAP_MF_ADAPTER=<index>` selects the DXGI adapter for the shared MF/D3D
device; an unavailable index is a startup error. When it is unset, the persisted
Preview GPU setting (Auto/Integrated/Discrete) resolves the adapter at startup:
Auto keeps the display adapter default, and an explicit class that is
unavailable is a startup error. The choice applies at process start.
`CAP_PLAYER_STAGE=0` disables
the second staged reader for diagnosis. Output/mic/system devices and the
Preview GPU choice are enumerated and persisted in
`%APPDATA%\CapOdin\settings.json`.
Exact-frame scrubbing is hardware-only: one warm Media Foundation source
reader per source with DXVA decode at the drawn preview size (up to 1280x720),
decoding the requested frame into a BGRA8 texture on the shared D3D11 device.
`src/scrub` caches those textures, and the overlay draws the pinned one through
`BUI_PIXMAP_TEXTURE`; region seeks are bounded by GOP preroll and DXVA setup.
There is no ARGB readback and no FFmpeg scrub fallback: a non-DXGI sample or a
missing DXVA device is reported as unsupported. Exact frames always use Media
Foundation; no environment switch selects another decoder. Frozen scrub, player
and export measurements live in [`docs/performance.md`](docs/performance.md).
`--render-test` is the visual regression: it needs the app binary and a working
D3D11 raster but no window, and its committed goldens are per machine and raster
adapter; they cover layout, not playback. Export
fills missing source audio with silence; transitions, overlays, camera and
cursor compositing are not implemented; WGC window capture needs Windows 10
1903+ and an allowed screen capture policy (the free-threaded frame pool needs
2004+); audio buffers are capped at 10 minutes; system audio records the
selected output or the default, with no per-app capture. Window capture errors
instead of silently falling back when WGC is unavailable; turn **Follow window**
off to use the screen region. Capture is blocked by the OS (`E_ACCESSDENIED`)
while the desktop shows protected/DRM content, and the recorder wakes the display
and holds off idle sleep while recording.

## Build

Requirements:

- Odin (tested with `dev-2025-12-nightly`)
- CMake ≥ 3.20
- Visual Studio Build Tools (MSVC, x64)
- A Direct3D 11 GPU with hardware video decode and a video processor (the app
  exits with a diagnostic rather than starting on a software preview path)
- A hardware H.264 encoder (NVENC, Quick Sync or AMF) for capture; the app
  export also requires a hardware encoder on the discrete adapter and is
  GPU-only (x264 is diagnostic only)
- Windows 10 1903+ for Windows Graphics Capture
- FFmpeg + ffprobe (beside the executable, under `target/ffmpeg/bin`, or set
  `CAP_FFMPEG` / `CAP_FFPROBE`)
- PowerShell

```powershell
# pure package tests: no build, window, GPU or FFmpeg
odin test src/model        # timeline math, project JSON, playback selection
odin test src/scene        # layer/audio plan, auto zoom regions and cursor-follow anchor
odin test src/cursor       # cursor samples/clicks, sampler policy and sidecar JSON
odin test src/editor_state # view math, hit testing, trim sessions, cut transitions, playing tick
odin test src/app_actions  # source picker, selection clamps and capture status
odin test src/job          # background job lifecycle and autosave policy
odin test src/capture_geometry # capture rects, crop, display overlap and RGBA fit
odin test src/mf/format    # MF frame index, PAR output size and row packing
odin test src/options      # CAP_* environment parsing and defaults
odin test src/cli          # shared argument parsing and defaults
odin test src/ffmpeg       # tool names and encoder probes
odin test src/export       # render plan, audio graph, atempo, duration
odin test src/cap_project  # Cap import/write, path remap, non-destructive write
odin test src/settings     # settings persistence and CAP_SETTINGS_PATH
odin test src/history      # undo/redo snapshots
odin test src/recorder/queue # bounded capture queue eviction and release
odin test src/recorder/session_engine # capture start/stop sequence, cleanup and paths
odin test src/recorder/wav   # WAV header and sample count
odin test src/recorder/audio_align # mic/system offsets, pad/trim and mixing
odin test src/recorder/pacing      # CFR frame counts and encoder tick grid
odin test src/playback_engine       # player open/seek/drain, staged cut and clock decisions
odin test src/composite             # bounded layer decoder pool and composite plan
odin test src/media                 # source port, fallback selection and error ownership
odin test src/ppm                   # PPM header framing and ARGB packing
odin test src/media_ffmpeg          # PPM framing and frame timing in the process adapter
odin test src/scrub                 # request/cache/prefetch, session reuse and EOF handling
odin test src/preview_audio_engine  # audio pump, prepare/activate, position and stop
odin test src/audio_ring            # ring wrap, zero-fill and starvation accounting
odin test src/audio_sink            # playback device open/start/stop, latency and position
odin test src/recorder/loop         # capture/encoder pacing, eviction and frame repeat
odin test src/render                # render pass graph, adapter choice, pool and BT.709 color
odin test src/render_check          # RGBA image comparison and diff images
odin test src/child                 # child spawn, blocking read, kill and reap
odin test src/harness              # registry config and metric gates

# fast type check while editing one package, or the whole source tree
odin check src/model -no-entry-point
odin check src/export -no-entry-point
odin check src

# a non-headless build takes a named lock so parallel agents fail fast instead of
# racing the exe; -LockWait <seconds> waits. Builds BUI if needed (keyed lib
# cache), copies its libs, then runs the app.
powershell -NoProfile -File build.ps1

# compile only
powershell -NoProfile -File build.ps1 -NoRun

# compile only, with the test suite surface that check.ps1 drives
powershell -NoProfile -File build.ps1 -NoRun -Suite

# optimized build for performance probes
powershell -NoProfile -File build.ps1 -Release -NoRun

# BUI-free scrub benchmark target (about 5 s, no src/lib or MSVC)
powershell -NoProfile -File build.ps1 -Bench

# rebuild only the Odin package after the BUI libs exist (fast inner loop;
# refuses a src/lib whose .bui-key does not match the current BUI commit)
powershell -NoProfile -File build.ps1 -Release -NoRun -OdinOnly

# the BUI library key recorded by the last build (used by check.ps1 -SkipBuild)
powershell -NoProfile -File build.ps1 -PrintKey

# tier 0-1 binary: no BUI, no MSVC, no src/lib (clean-checkout lane)
powershell -NoProfile -File build.ps1 -Headless -Release

# one build, one case; app cases need the -Suite build
.\.build\cap-studio.exe --test export-gpu --open .build\fixtures\tiny-320x180-30.mp4
.\.build\cap-studio-headless.exe --list-tests
.\.build\cap-studio-headless.exe --test multi-track --open-project .build\fixtures\multi-track-project.capodin.json

# isolate a build from another agent (default is .build)
$env:CAP_BUILD_DIR = ".build\agent-a"

# deterministic fixtures
powershell -NoProfile -File scripts\fixtures.ps1
powershell -NoProfile -File scripts\fixtures.ps1 -Verify

# non-interactive checks (app cases need the -Suite build)
.\.build\cap-studio.exe --list-tests --json
.\.build\cap-studio.exe --shot
.\.build\cap-studio.exe --render-test
.\.build\cap-studio.exe --commands-test --open "C:\path\to\clip.mp4"
.\.build\cap-studio.exe --ui-test
.\.build\cap-studio.exe --test export-ui --open-project "C:\path\to\cut-project.capodin.json"
.\.build\cap-studio.exe --lifecycle-test --open-project "C:\path\to\two-source.capodin.json"
.\.build\cap-studio.exe --list-sources
.\.build\cap-studio.exe --record-test --record-seconds 2
.\.build\cap-studio.exe --record-test --record-window "Notepad" --record-seconds 2
.\.build\cap-studio.exe --record-test --record-window-region "Notepad" --record-seconds 2
.\.build\cap-studio.exe --record-test --record-area 100 100 800 600 --record-seconds 2
.\.build\cap-studio.exe --record-test --record-fps 120 --no-mic --record-seconds 2
.\.build\cap-studio.exe --area-test
.\.build\cap-studio.exe --thumbs-test --open "C:\path\to\clip.mp4"
.\.build\cap-studio.exe --project-test --open "C:\path\to\clip.mp4"
.\.build\cap-studio.exe --project-test --keep-project --open "C:\path\to\clip.mp4"
.\.build\cap-studio.exe --cap-project-test --open "C:\path\to\cap-project"
.\.build\cap-studio.exe --cap-write-test --open "C:\path\to\clip.mp4"
.\.build\cap-studio.exe --edit-test --open "C:\path\to\clip.mp4"
.\.build\cap-studio.exe --export-gpu-test --open "C:\path\to\clip.mp4"
.\.build\cap-studio.exe --export-parity-test --open "C:\path\to\clip.mp4"
.\.build\cap-studio.exe --render-frame "C:\path\to\cut-project.capodin.json" frame.png 1.0
.\.build\cap-studio.exe --decode-test --open "C:\path\to\clip.mp4"
.\.build\cap-studio.exe --decode-compare --open "C:\path\to\clip.mp4"
$env:CAP_MF_ADAPTER="1"  # select a DXGI adapter; logs the actual device
.\.build\cap-studio.exe --decode-compare --open "C:\path\to\clip.mp4"
Remove-Item Env:CAP_MF_ADAPTER
.\.build\cap-studio.exe --audio-test --open "C:\path\to\clip.mp4"
.\.build\cap-studio.exe --av-sync-test --open "C:\path\to\clip.mp4" --av-sync-seconds 10
.\.build\cap-studio.exe --av-sync-test --open-project "C:\path\to\two-source.capodin.json" --av-sync-seconds 12
.\.build\cap-studio.exe --list-audio-devices
.\.build\cap-studio.exe --audio-output "Speakers" --mic-device "Microphone"
.\.build\cap-studio.exe --rate-test --open "C:\path\to\clip.mp4" --rate-speed 2
.\.build\cap-studio.exe --scrub-benchmark --open "C:\path\to\clip.mp4" --bench-steps 30 --bench-step-frames 4
.\.build\cap-studio.exe --record-test --record-seconds 3 --system-audio
.\.build\cap-studio.exe --system-audio-test
$env:CAP_RECORD_ENCODER_STALL_MS="1000"  # one induced encoder stall
.\.build\cap-studio.exe --record-test --record-seconds 30 --record-fps 30 --no-mic
Remove-Item Env:CAP_RECORD_ENCODER_STALL_MS
$env:CAP_CUT_TIMING="1"  # timestamped source-change diagnostics
.\.build\cap-studio.exe --av-sync-test --open-project "C:\path\to\two-source.capodin.json" --av-sync-seconds 12
Remove-Item Env:CAP_CUT_TIMING
$env:CAP_PLAYER_STAGE="0"  # disable the staged next reader (fallback comparison)
.\.build\cap-studio.exe --player-test --open-project "C:\path\to\two-source.capodin.json" --player-seconds 12
Remove-Item Env:CAP_PLAYER_STAGE
$env:CAP_DIAG="1"  # stage log, UI watchdog and hang dump under %APPDATA%\CapOdin
.\.build\cap-studio.exe --open "C:\path\to\clip.mp4"
Remove-Item Env:CAP_DIAG
.\.build\cap-studio.exe --open-project "C:\path\to\project.capodin.json"
.\.build\cap-studio.exe --open-project "C:\path\to\cap-project"
.\.build\cap-studio.exe --encode-test
.\.build\cap-studio.exe --mic-test
.\.build\cap-studio.exe --mux-test
```

`CAP_DIAG` truncates both logs on start and writes per-frame stage lines, so a
run with it enabled measures the logging rather than playback. Use it to locate
a hang, not to compare frame rates.

`-NoRun` builds the plain app; `-NoRun -Suite` adds the test-suite surface
(`--list-tests`, `--run-suite`, `--test` and the windowless UI-test dispatch).
The build records `app` or `suite` in `.build/cap-studio.defines`; a plain app
build exits 2 for those arguments, and `check.ps1 -SkipBuild` rejects a recorded
kind that is not `suite`.

### One-command checks

`scripts/check.ps1` is a launcher: it asks the headless planner for the build
mode and fixtures, runs the tier 0 packages and the runner self-test, verifies
fixtures and `-SkipBuild` staleness, then hands the scheduled rows to the
binary's `--run-suite`, which lives in `src/suite`. The tiers, registry rows,
gate contract, isolation
variables, the `--run-suite` contract and build-mode selection are specified in
[`docs/testing.md`](docs/testing.md); this section only lists the commands.
Every child has a timeout and its own `CAP_TEST_DIR` / `CAP_SETTINGS_PATH`,
logs and `summary.txt` land under `.build/checks/<timestamp>/`, and
`-Only <name>` runs one case.

```powershell
# map the current diff to the cheapest checks; run this first after a change
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\affected.ps1

# fast agent gate: packages + software + windowless app rows (~24 s)
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\quick.ps1

# pure package suites only: one build, all suites (~3 s with the runner overhead)
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\check.ps1 -Tier 0

# the same aggregate explicitly, or one package suite
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\check.ps1 -Only packages
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\check.ps1 -Only export-unit

# one functional app case: -Only picks the Debug build automatically
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\check.ps1 -Only decode

# one app case with the Release build and its metric gates
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\check.ps1 -Only player -Perf

# benchmark loop: warmup, repeat, compare with the default-scale baseline
# scrub defaults to the BUI-free cap-studio-bench target; other rows use the suite host
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\bench.ps1 -Case scrub -Repeat 3
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\bench.ps1 -Case "player,player-cut" -Repeat 3
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\bench.ps1 -Case scrub -Repeat 3 -Save
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\bench.ps1 -Case scrub -Repeat 1 -NoBaseline
# acceptance scale uses benchmarks/baseline.json
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\bench.ps1 -Case scrub -Repeat 3 -Scale perf
# ad-hoc A/B baseline under .build; the committed baseline stays untouched
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\bench.ps1 -Case player -Repeat 3 -SaveTo .build/bench/hyp.json
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\bench.ps1 -Case player -Repeat 3 -Baseline .build/bench/hyp.json
# the app row is a separate scrub/app case; -Save gives it its own baseline
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\bench.ps1 -Case scrub -Target suite -Repeat 3 -NoBaseline
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\check.ps1 -Bench

# packages + software checks, no BUI and no window (~10 s)
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\check.ps1 -Tier 1 -Headless
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\check.ps1 -Tier 1

# the offscreen render scenes against the committed goldens, or record new ones
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\check.ps1 -Only render
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\check.ps1 -Only render -UpdateGoldens

# the full hardware suite in Release without the performance bars
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\check.ps1

# the full hardware suite with the acceptance bars and numeric gates
# (-Perf takes the machine-wide benchmark lock; -LockWait <seconds> waits)
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\check.ps1 -Perf

# use a different fixture
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\check.ps1 -Fixture .\.build\sync-fixture-65.mp4

# reuse a verified binary and shorten the playback probes
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\check.ps1 -SkipBuild -PlayerSeconds 5 -AvSyncSeconds 5

# Cap-project playback (player, seek and A/V checks)
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\check.ps1 -CapProject .\.build\cap-project-fixtures\a-two-clips

# .capodin.json playback and export, with a target export bpp
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\check.ps1 -OpenProject .\.build\fixtures\cut-project.capodin.json -ExportBpp 0.12

# functional checks only, without the two scrub benchmarks
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\check.ps1 -SkipBenchmarks
```

Fixtures are reproducible: `scripts/fixtures.ps1` generates `.build/fixtures/`
(a 2 s tiny clip, a 30 s 1080p60 sync pair, a `bars` clip for the decoder
comparison, `cut-project.capodin.json`, the fast
`cut-tiny-project.capodin.json` and a two-media/two-audio
`multi-track-project.capodin.json`) and refreshes
`scripts/fixtures.manifest.json`; `-Verify` checks them without writing.

The MF scrub and decode-compare checks require DXVA. Preview and scrub are
hardware-only now, so a software path is not a fallback but a failure; the
`decode-ffmpeg`/`scrub-engine` rows exercise the PPM source as offline
diagnostics. The A/V check needs a source with audio. Decode and
scrub checks always use `-Fixture`; `-CapProject` feeds the player/seek/A/V
checks and the Cap import check, while export uses `-OpenProject` or
`-Fixture`. `-SkipBuild` verifies the recorded build mode and that no `src`
file is newer than the binary; it fails instead of silently testing a stale
exe. The harness clears `CAP_EXPORT_BPP` around the checks; `-ExportBpp` sets it.
Set `CAP_BUILD_DIR` to build into a per-agent directory instead of `.build`.

BUI is a submodule pinned to tag `v0.6.0` and kept unmodified. The build copies
`bui_kit.lib` / `bui_gpu.lib` / `bui_core.lib` into `src/lib/` (gitignored) from
`.build/bui/`, then caches them under `.build/lib-cache/<bui-commit>-<patch-hash>/`
(override with `CAP_BUI_LIB_DIR`). The tracked delta in `patches/bui` is applied
to a throwaway git worktree of the pinned commit under `.build/bui-src/`; the
submodule stays clean. A fresh worktree or a cleaned `src/lib` restores the libs
from that cache instead of rebuilding the BUI kit; `-Rebuild` bypasses it.
`src/lib/.bui-key` records the commit and patch hash the libs came from;
`-OdinOnly` refuses a stale stamp instead of linking mismatched libs.

## Layout

```
build.ps1              CMake + odin driver; -Headless builds the tier 0-1 exe
scripts/fixtures.ps1   deterministic fixture generator and verifier
scripts/check.ps1      tiered runner launcher: build, tier 0, fixtures, --run-suite
scripts/check-selftest.ps1  launcher helpers: quoting, summaries and the named locks
scripts/quick.ps1      fast gate: tier 0-1 plus the windowless app rows
scripts/affected.ps1   maps changed paths to the cheapest checks
scripts/bench.ps1      benchmark loop: warmup, registry routing, repeats, comparison and results.jsonl
scripts/bench/         one-off probes: export CPU/RSS and SSIM/PSNR
benchmarks/            committed per-machine baselines (default and perf scale) and re-baseline notes
src/main.odin          app shell, source picker, recording actions
src/build_config.odin  SUITE_ENABLED: gates the app's test-suite surface
src/editor.odin             editor state types, globals, init/reset and unload
src/editor_timeline.odin    timeline draw/events, view math, speed, trim/edit/undo, labels
src/editor_tracks.odin      multi-lane headers, track add/remove/reorder, clip drag/drop
src/editor_transport.odin   play/pause/seek/scrub flow, audio handoff, playing tick
src/editor_media.odin       media load/attach, thumbs, preview/scrub overlay and requests
src/editor_project.odin     open/save/autosave (Cap and .capodin), probe and load
src/export_job.odin    background export worker and UI polling
src/decode.odin        scrub BUI node, imbuf conversion and thread hooks
src/preview_audio.odin miniaudio device adapter and app wrappers over preview_audio_engine
src/area_select.odin   full-screen layered area selector
src/*_test.odin        app-scope windowless runners (commands, ui, export-ui, lifecycle, shot)
src/harness/           registry-driven test tiers, gates, JSON results, --list-tests [--json]
src/testargs/          shared CLI/test argument defaults and gate list
src/project_io/        open kind, recording names, Cap folder targets, source metadata fill
src/cursor/            cursor samples/clicks, capture sampler policy and the sidecar format
src/runplan/           build-mode selection, -Only validation, fixture needs, staleness
src/suite/             --run-suite: row selection, child spawn, timeout and report
src/bench_report/      benchmark metric contract, aggregation, comparison and baseline merge
src/proc_metrics/      process CPU and peak RSS for the benchmark rows
src/headless/          tier 1 runners shared by the app and the headless exe
src/bui/bui.odin       hand-written Odin binding over BUI_kit.h (subset)
src/thumbs/            background JPEG filmstrip for trim previews
src/mf/                Media Foundation/DXVA reader; mf/format is the pure part
src/scrub_bench/       benchmark regions, percentiles and the request-to-frame loop
src/scrub_source/      MF scrub cell and its media.Source adapters
src/recorder/          capture adapters and session; loop/, queue/, session_engine/,
                       session_state/, wav/, audio_align/ and pacing/ are the pure parts
src/render.odin        offscreen raster capture and PNG I/O
src/render_test.odin   fixed render scenes: empty, timeline, zoom, trim and tracks
goldens/render/        committed baseline PNGs for the render row
tools/headless/        tier 0-1 entry point, no BUI or win32
tools/bench/           BUI-free scrub benchmark entry point
tools/gen-aggregate/   regenerates tools/test-all/aggregate.odin from the registry
tools/test-all/        one -all-packages build of every pure suite
vendor/bui             BUI, pinned v0.6.0; patches/bui is the tracked delta
patches/bui            host-device and external-texture patch applied by build.ps1
docs/                  testing.md (the loop), architecture.md (design),
                       editor.md, capture.md, rust-parity.md, performance.md
```

The package inventory is the registry, not this file: `--list-tests --json`
prints every row, and a package with `@(test)` procs beside the code is a
`scope: package` row. `docs/architecture.md` explains the structure and holds
the package routing table.

## Scope

Keep: Studio capture (display/window/area, camera, mic), local project files,
editor, local export, settings, permissions/onboarding, tray/hotkeys.

Drop: pro/licence, accounts/auth, uploads/sharing/comments, the web app and
server APIs, cloud AI, and all Notes/meetings/calendar/diarization. Also out of
scope for now: Instant mode, screenshots, local AI enhance/auto-zoom, Library.

## Licence

BUI is GPL-3.0 (kit headers GPL-2.0-or-later); linking it makes this app
GPL/AGPL-bound. The repository is AGPL-3.0.
