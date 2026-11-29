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
    AAC mux. Capture feeds a bounded frame queue with a dedicated encoder
    worker, so an encoder stall does not stall capture; mic/loopback start
    offsets are aligned from their first callbacks.
- **Editor** — multi-clip timeline with source-range clips, trimming, split,
  delete, undo/redo, speed presets, a JPEG filmstrip plus warm MF/DXVA
  exact-frame scrub frames (FFmpeg fallback), preview audio for embedded tracks,
  zoom/Fit, Play/Pause, project save/open (`.capodin.json`), opening Rust Cap
  project directories (`recording-meta.json` plus an optional
  `project-config.json`), and **Save Cap…**, which writes a new Cap-compatible
  project directory. A finished recording loads automatically. A Cap project
  opens without being written back; Save still prompts for a new
  `.capodin.json`. Source-changing cuts stage the next reader and prebuffer the
  next audio session ahead of the boundary, so a prepared cut reopens neither
  side; preview follows the audio clock through play, pause and those cuts.
- **Export** — local MP4 from the timeline through FFmpeg, with hardware H.264
  selection and AAC, filling missing source audio with silence. `CAP_ENCODER`
  forces an encoder; `CAP_EXPORT_BPP` (for example `0.12`) targets a
  bits-per-pixel bitrate like Rust's quality presets instead of the CQ/CRF
  default.
- **Headless checks** — registry-driven cases, one JSON result line per test,
  exit code 1 on failure. `--list-tests` prints the registry with
  tier/scope/window/desktop/mode/needs/source/summary; `--list-tests --json` adds
  `scope`, `package`, `source`, `window`, `desktop`, `preferred`, `realtime`,
  resolved `timeout`, `args`, raw `gates`, structured `gate_list` and
  `perf_gate_list`, `wall`, `variant_of` and `variant_env` on every row, and
  `--test <name>` runs one case. The registry's `source` kind selects the media argument
  (`--open <fixture>`, `--open <compare fixture>`, `--open <cap project>`, the
  selected project, a cut project, or none) and numeric defaults live in
  `src/testargs` and `src/harness/thresholds.odin`, so
  a new case is one row plus its runner. Per-case scheduling data lives in the
  same registry: `timeout`, extra `args`, always-on `gates`, `perf_gates`, an
  optional `wall` budget and `desktop`/`window` needs; the binary resolves the
  `{Threshold}` placeholders from `src/harness/thresholds.odin`, and
  `scripts/check.ps1` passes always gates to every run and `perf_gates` only
  with `-Perf`. `--all-tiers` makes the tier 0-1 list binary
  emit every tier. A `variant_of` row runs the base case with `variant_env`, so
  the two scrub backends are data, not script branches. `--gate name=max` and
  `--gate name>=min` assert named metrics inside the test binary. Tier 0 rows
  run as `odin test <package>`, tier 1 rows in `tools/headless` and tier 2 rows
  in the app binary; the scheduler matches the row scope to the binary. Pure
  suites also run as packages: `odin test src/model`,
  `odin test src/editor_state`, `odin test src/scene`,
  `odin test src/player_state`, `odin test src/options`, `odin test src/cli`,
  `odin test src/ffmpeg`, `odin test src/export`, `odin test src/audio_graph`,
  `odin test src/capture_options`, `odin test src/preview_policy`,
  `odin test src/recorder/audio_align` and `odin test src/recorder/pacing` need
  no build, window, GPU or FFmpeg. Headless modes include `--smoke`, `--shot`,
  `--commands-test`, `--record-test`, `--list-sources`, `--record-window`,
  `--record-window-region`,
  `--record-area`, `--record-fps`, `--no-mic`, `--area-test`, `--thumbs-test`,
  `--project-test`, `--cap-project-test`,
  `--cap-write-test`, `--edit-test`, `--export-test`, `--decode-test`,
  `--decode-compare`, `--audio-test`, `--av-sync-test`, `--player-test`,
  `--player-seek-test`, `--list-audio-devices`, `--system-audio-test`,
  `--scale-test`, `--rate-test`, `--scrub-benchmark`, `--encode-test`,
  `--mic-test`, `--mux-test`, and `scripts/check.ps1`. `--shot` and
  `--commands-test` render and edit without a window: `shot` drags the scrub
  overlay offscreen and writes PNGs, and `commands` drives the editor buttons'
  own handlers (split, delete, undo, speed, trim, save and reopen) and writes a
  PNG. Unknown arguments exit 2 instead of opening the UI.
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
the initial output size with DXGI cursors composited before the scale, and the
cursor is burned in with no cursor effects or click metadata. Odin projects save
as `.capodin.json`. Rust Cap project
directories open without being written back; **Save Cap…** writes a new
display-only Cap project directory with the timeline clips, remapped recording
segments and hardlinked or copied media. It points each segment's `mic` at the
same muxed `display.mp4`, ignores transitions, camera, cursor, keyboard,
separate mic/system tracks and the other Cap tracks, and Save still writes
`.capodin.json` unless Save Cap is used. Preview audio is audio-mastered and
mixes embedded source audio with Cap microphone and system tracks; contiguous
same-source cuts are gapless, and a prepared source-changing cut swaps in a
second prebuffered session plus a staged MF reader at the boundary without a
reader reopen. Preview video is a custom BUI node (`src/player.odin`):
MF/DXVA sequential decode at up to 1280x720, four decode-ahead frames, and a
smooth audio-mastered clock that corrects toward the audio device position. It
requires BUI's GPU renderer; the CPU raster is not used for 1080p60 playback.
The current MF path stages each DXGI surface through the CPU, so decode costs
more than Rust's; NV12 texture import is the next step. Sources that MF rejects
(4:4:4, 4:2:2, rotated, or HEVC without the OS extension) have no preview
player. `CAP_MF_ADAPTER=<index>` selects the DXGI adapter for the shared MF/D3D
device and logs the chosen adapter; `CAP_PLAYER_STAGE=0` disables the second
staged reader for diagnosis. Output/mic/system devices are enumerated and
persisted in `%APPDATA%\CapOdin\settings.json`.
Exact-frame scrubbing is hardware-only: one warm Media Foundation source
reader per source with DXVA decode at the drawn preview size (up to 1280x720)
and a D3D11 staging readback; region seeks are bounded by GOP preroll and DXVA
setup. A non-DXGI sample or a missing DXVA device is treated as unsupported,
logged once per file, and that source uses one persistent FFmpeg `image2pipe`
session; a different file retries the hardware path.
`CAP_SCRUB_DECODER=ffmpeg` forces the FFmpeg path. Frozen scrub, player and
export measurements live in [`docs/performance.md`](docs/performance.md). Export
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
- Windows 10 1903+ for Windows Graphics Capture
- FFmpeg + ffprobe (beside the executable, under `target/ffmpeg/bin`, or set
  `CAP_FFMPEG` / `CAP_FFPROBE`)
- PowerShell

```powershell
# pure package tests: no build, window, GPU or FFmpeg
odin test src/model        # timeline math, project JSON, playback selection
odin test src/editor_state # timeline view math, hit testing, trim sessions, cut transitions
odin test src/options      # CAP_* environment parsing and defaults
odin test src/cli          # shared argument parsing and defaults
odin test src/ffmpeg       # tool names and encoder arguments
odin test src/export       # filter graph, atempo, output duration, rate parsing
odin test src/cap_project  # Cap import/write, path remap, non-destructive write
odin test src/settings     # settings persistence and CAP_SETTINGS_PATH
odin test src/history      # undo/redo snapshots
odin test src/recorder/queue # bounded capture queue eviction and release
odin test src/recorder/wav   # WAV header and sample count
odin test src/recorder/audio_align # mic/system offsets, pad/trim and mixing
odin test src/recorder/pacing      # CFR frame counts and encoder tick grid
odin test src/harness              # registry config and metric gates

# fast type check while editing one package, or the whole source tree
odin check src/model -no-entry-point
odin check src/export -no-entry-point
odin check src

# builds BUI if needed (keyed lib cache, shared lock), copies its libs, then runs the app
powershell -NoProfile -File build.ps1

# compile only
powershell -NoProfile -File build.ps1 -NoRun

# optimized build for performance probes
powershell -NoProfile -File build.ps1 -Release -NoRun

# rebuild only the Odin package after the BUI libs exist (fast inner loop;
# refuses a src/lib whose .bui-key does not match the current BUI commit/patch)
powershell -NoProfile -File build.ps1 -Release -NoRun -OdinOnly

# the BUI library key recorded by the last build (used by check.ps1 -SkipBuild)
powershell -NoProfile -File build.ps1 -PrintKey

# tier 0-1 binary: no BUI, no MSVC, no src/lib (clean-checkout lane)
powershell -NoProfile -File build.ps1 -Headless -Release

# one build, one case
.\.build\cap-studio.exe --test export --open .build\fixtures\tiny-320x180-30.mp4
.\.build\cap-studio-headless.exe --list-tests
.\.build\cap-studio-headless.exe --test export --open .build\fixtures\tiny-320x180-30.mp4

# isolate a build from another agent (default is .build)
$env:CAP_BUILD_DIR = ".build\agent-a"

# deterministic fixtures
powershell -NoProfile -File scripts\fixtures.ps1
powershell -NoProfile -File scripts\fixtures.ps1 -Verify

# non-interactive checks
.\.build\cap-studio.exe --list-tests --json
.\.build\cap-studio.exe --shot
.\.build\cap-studio.exe --commands-test --open "C:\path\to\clip.mp4"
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
.\.build\cap-studio.exe --export-test --open "C:\path\to\clip.mp4"
.\.build\cap-studio.exe --export-test --open-project "C:\path\to\project.capodin.json"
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
$env:CAP_SCRUB_DECODER="ffmpeg"  # force the FFmpeg fallback for comparison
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

### One-command checks

`scripts/check.ps1` drives every check from `--list-tests --json`; the registry in
`src/harness/harness.odin` is the single source of names, tiers, scopes, source
kinds and argument defaults, so a new JSON-emitting case is one registry row
plus its runner. Tier 0 is the pure package suites (no binary, no GPU, no
FFmpeg); a normal run builds one `tools/test-all` binary and runs every suite
with `-all-packages` (about a second), while `-Only <package>` runs one package
for isolation. The script still builds a small `cap-studio-list.exe` from
`tools/headless` on first use to read the registry; the default aggregate lives
in `tools/test-all`, whose imports and `SUITE_PATH` constants a test compares
with the registry. Tier 1 builds the headless binary (no BUI, no MSVC) and runs
the software checks: export, export-cut, project, Cap write, thumbnails, Cap
import and edit. Tier 2 builds the app and runs the hardware suite serially:
smoke, decode, decode compare, scrub MF, scrub FFmpeg
(`CAP_SCRUB_DECODER=ffmpeg`), player, player-cut, player seek, A/V sync and
av-sync-cut. Tier 0/1 default to Debug; tier 2 defaults to Release
because the player, seek, A/V and rate cases are real-time. A `-Only`
selection of functional app cases (commands, encode, mux, scale, list-sources,
decode, decode-compare, shot, smoke) builds Debug automatically, while a
selection that includes a real-time case builds Release; `-Perf`/`-ReleaseBuild`
force Release and `-DebugBuild` forces Debug. Always-on `gates` (coarse drop,
frame-rate, A/V and drag budgets) apply to every run; `-Perf` adds the tighter
`perf_gates` and the playback acceptance bars from
`src/harness/thresholds.odin`. Tier 2 needs an unlocked interactive desktop;
the runner reports a `desktop: locked` failure for those rows instead of
attributing it to the app, and still runs the windowless rows. Every child has
a timeout and its own `CAP_TEST_DIR` / `CAP_SETTINGS_PATH`; only the started PID
tree is killed, so two agents can run concurrently in different worktrees. Logs
and `summary.txt` are written under `.build/checks/<timestamp>/`. Every
converted test prints one JSON result line; always gates are passed to the test
binary as `--gate name=max` / `--gate name>=min`, and `-Perf` adds `perf_gates`.
The assertion lives in the test and the script only reports the measured value. The numeric baseline lives in
`src/harness/thresholds.odin`; the machine/thermal caveat is a `check.ps1`
constant.
`scripts/check-selftest.ps1` tests the runner itself — Windows argument quoting,
JSON result parsing and suite-summary parsing — and runs as part of a full
tier 0 pass. The tier 0-1 lane runs locally with only Odin and FFmpeg; the
hardware tier stays on the local desktop/GPU/audio machine.

```powershell
# fast agent gate: packages + software + windowless app rows (~15 s)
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

# packages + software checks, no BUI and no window (~8 s)
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\check.ps1 -Tier 1 -Headless
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\check.ps1 -Tier 1

# the full hardware suite in Release without the performance bars
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\check.ps1

# the full hardware suite with the acceptance bars and numeric gates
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

Fixtures are reproducible: `scripts/fixtures.ps1` generates
`.build/fixtures/` (a 2 s tiny clip, a 30 s 1080p60 sync pair, a `bars` clip for
the decoder comparison, `cut-project.capodin.json` and the fast
`cut-tiny-project.capodin.json`) and refreshes `scripts/fixtures.manifest.json`;
`-Verify` checks them without writing. `check.ps1` verifies required fixture
sizes and SHA-256 hashes against the committed manifest before a run. The
harness generates missing default fixtures once. Set `CAP_TEST_DIR` and
`CAP_SETTINGS_PATH` to isolate concurrent runs from each other and from the
developer's real device settings.

The MF scrub and decode-compare checks require DXVA; a silent fallback to
FFmpeg fails the MF run. The A/V check needs a source with audio. Decode and
scrub checks always use `-Fixture`; `-CapProject` feeds the player/seek/A/V
checks and the Cap import check, while export uses `-OpenProject` or
`-Fixture`. `-SkipBuild` verifies the recorded build mode and that no `src`
file is newer than the binary; it fails instead of silently testing a stale
exe. The harness clears `CAP_SCRUB_DECODER` and `CAP_EXPORT_BPP` around the
checks; the FFmpeg scrub run sets the former and `-ExportBpp` sets the latter.
Set `CAP_BUILD_DIR` to build into a per-agent directory instead of `.build`.

BUI is a submodule pinned to tag `v0.5.1`. The vendored copy carries a playback
patch: `BK_video_set_rate` drops source frames when the frame rate asked for is
higher than the display can show, so clip speeds above 1× apply to the preview.
`build.ps1` applies `patches/bui-video-rate.patch` to the submodule (leaving it
modified in `git status`) and forces a BUI rebuild the first time. The build
copies `bui_kit.lib` / `bui_gpu.lib` / `bui_core.lib` into `src/lib/` (gitignored)
from `.build/bui/`, then caches them under
`.build/lib-cache/<bui-commit>-<patch-hash>/` (override with
`CAP_BUI_LIB_DIR`). A fresh worktree or a cleaned `src/lib` restores the libs
from that cache instead of rebuilding the BUI kit; `-Rebuild` bypasses it.
`src/lib/.bui-key` records the commit/patch the libs came from; `-OdinOnly`
refuses a stale stamp instead of linking mismatched libs.

## Layout

```
build.ps1              CMake + odin driver; -Headless builds the tier 0-1 exe
scripts/fixtures.ps1   deterministic fixture generator and verifier
scripts/check.ps1      tiered test runner, registry-driven, metric gates
scripts/check-selftest.ps1  runner tests: quoting, JSON parsing, gates, summaries
scripts/quick.ps1      fast gate: tier 0-1 plus the windowless app rows
src/main.odin          app shell, source picker, recording actions
src/ui_tests.odin      app-scope UI test table (smoke, shot, player, A/V, rate)
src/editor.odin        preview, timeline, playback, scrub coordination
src/harness/           registry-driven test tiers, gates, JSON results, --list-tests [--json]
src/testargs/          shared CLI/test argument defaults and gate list
src/model/             pure timeline/project/playback math, @(test) suites
src/editor_state/      view math, hit testing, trim/scrub sessions, cut transitions, @(test)
src/scene/             pure output-time frame plan and layer mapping, @(test)
src/player_state/      pure player queue selection, draining and stage matching, @(test)
src/options/           CAP_* environment parsing and defaults, @(test)
src/cli/               shared argument parsing and defaults, @(test)
src/history/           undo/redo stack over timeline clips, @(test)
src/ffmpeg/            FFmpeg tool paths and encoder args, no win32, @(test)
src/export/            FFmpeg timeline renderer (separate package)
src/audio_graph/       preview filter/mix graph strings, @(test)
src/preview_policy/    preview sizing, scrub and audio-start policy, @(test)
src/capture_options/   fps/quality presets to capture options, @(test)
src/cap_project/       Cap recording-meta/project-config import and write, @(test)
src/settings/          device settings persistence, @(test)
src/thumbs/            background JPEG filmstrip for trim previews
src/headless/          tier 1 runners shared by the app and the headless exe
src/export_job.odin    background export worker and UI polling
src/decode.odin        worker-owned exact frame decode and scrub cache
src/capture_test.odin  encode, mic, mux and record app runners
src/rate_test.odin     speed-preset app runner and timer
src/mf/decode.odin     warm Media Foundation/DXVA reader and staged RGB readback
src/preview_audio.odin miniaudio playback of FFmpeg-decoded preview audio
src/area_select.odin   full-screen layered area selector
src/recorder/          source model, capture, WGC, cursor, encoder, mic, system audio, session
src/recorder/queue/    bounded CFR capture queue, @(test)
src/recorder/wav/      WAV writer, @(test)
src/bui/bui.odin       hand-written Odin binding over BUI_kit.h (subset)
docs/bui-api-notes.md  source-grounded C API reference
docs/architecture.md   design rationale, project format, test tiers
docs/editor.md         timeline model, project file, export graph
docs/capture.md        display/window/area/cursor/encoder design
docs/rust-parity.md    comparison with the Rust Studio
tools/headless/        tier 0-1 entry point, no BUI or win32
tools/test-all/        one -all-packages build of every pure suite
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
