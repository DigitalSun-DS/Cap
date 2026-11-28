# Odin Studio Plan

Status: local-only Odin + BUI experiment in `experiments/odin-studio`. The Rust
app and the rest of the repository are untouched.

## Where we are

- Branch `explore/odin-bui` is pushed to `origin`
  (`DigitalSun-DS/Cap`); canonical `CapSoftware/Cap` is `upstream`.
- The branch is ahead of `upstream/main` by the experiment commits.
- Scratch/benchmark fixtures and build output live under the ignored `.build/`
  directory.

### Working

- Display, window and area capture: DXGI for display/area, WGC for
  follow-window, cursor compositing, window-resize scaling.
- Hardware H.264 recording with NVENC → QSV → AMF → MF → x264 selection,
  one-second GOPs, CFR pacing, microphone and WASAPI loopback system audio,
  AAC mux. Capture feeds a bounded queue (4 ready + 2 worker-held frames) to a
  dedicated encoder worker; a full queue evicts the oldest frame, so an encoder
  stall never stalls capture. Mic and loopback align their first callback
  offsets when mixed.
- Multi-clip editor: trim, split, ripple delete, last-clip guard, undo/redo,
  speed presets, zoom/Fit, play/pause, JPEG filmstrip. The preview player fills
  the space above the timeline; dragging the grip above the timeline changes the
  split (100 px timeline floor, 160 px video floor) and the split follows window
  resizes. The video lane is a fixed 38 px inside the timeline, so extra timeline
  height does not stretch the clip bar.
- Exact-frame scrubbing:
  - default: warm Media Foundation source reader + D3D11/DXVA, RGB32 at the
    drawn preview size capped at 1280×720, staged DXGI readback, one-sample
    look-ahead, 48-frame cache. Hardware-only: missing DXVA or a non-DXGI sample
    is rejected once per file and that source uses the FFmpeg stream; there is
    no CPU copy path;
  - fallback: persistent FFmpeg `image2pipe` stream, eight-frame prefetch,
    24-frame catch-up, 48-frame cache;
  - drag preview: a decoded frame is shown as soon as it lands, even when the
    pointer has already moved past it, so a fast drag updates at the decode rate
    instead of freezing; superseded MF decodes are delivered rather than dropped.
    Exact frames draw through a custom streaming-texture node (no shared image
    atlas, no whole-window relayout per frame). The 1–4 thumbs/second filmstrip
    is the drag-start placeholder and the trim preview, never alternated with
    exact frames on the same node. The displayed imbuf is pinned so cache
    eviction cannot free it, and on release the overlay holds until the player
    presents the seeked frame. `CAP_PREVIEW_WIDTH` overrides the 1280×720 cap;
  - `CAP_SCRUB_DECODER=ffmpeg` forces the fallback; `CAP_MF_ADAPTER=<index>`
    selects a DXGI adapter and logs the actual adapter;
  - `--decode-compare` checks MF against FFmpeg frames (RMSE/PSNR) at the
    preview width so the hardware path's color and scaling stay within the
    recorded allowance.
- Projects: atomic `.capodin.json` save/open with 2 s debounced autosave;
  read-only Cap project import; **Save Cap…** display-only writer.
- Export: FFmpeg timeline graph, hardware H.264, AAC with silence fill for
  missing source audio, progress and cancellation; `CAP_ENCODER` and
  `CAP_EXPORT_BPP` controls.
- Preview audio: the audio clock is the playback master; a miniaudio device is
  fed by a multi-track FFmpeg ring buffer (embedded source audio plus Cap mic and
  system tracks), with output/mic/system device selection persisted in
  `%APPDATA%\CapOdin\settings.json`. Contiguous same-source cuts share one
  session. A source-changing cut arms a second prebuffered session and a second
  pre-seeked MF reader about 2.5 s ahead, then flips the audio callback to the
  new ring and swaps the reader at the boundary without stopping the device.
  Cut timing is in [`docs/performance.md`](docs/performance.md); the staged swap
  replaced a historical reader-reopen stall.
- Preview video: a custom BUI player node (`player.odin`) reads the active
  source through the MF/DXVA sequential reader at up to 1280x720, keeps four
  decoded frames queued, and follows the audio clock through a smooth QPC clock.
  It draws at the node origin and is hidden while the scrub overlay is visible,
  so a frame cannot land in the raster's top-left or show twice. A seek keeps the
  last frame on screen but marks it stale and excludes it from follow feedback;
  replaying from an earlier position no longer livelocks in a per-frame rewind
  seek. A staged second reader decodes the next source's first frame ahead of a
  cut and the worker swaps readers plus that frame without a reopen. Playback
  pauses when the window loses focus, and F9 pauses while the editor has focus;
  the frame
  callback also drains pending mouse, keyboard and focus messages, so switching
  to another app cannot leave playback running in the background and the render
  queue cannot hide clicks until playback ends. `--player-test` and
  `--player-seek-test` cover it; measured cadence and A/V lag are in
  [`docs/performance.md`](docs/performance.md). `--player-seek-test` replays
  from 0 after a 5 s seek and requires new frames with no follow-seek storm.
- Regression harness: tier 2 of `scripts/check.ps1` builds Release once and runs
  the headless suite serially with timeouts, stale-process cleanup, metric gates
  and logs under `.build/checks/<timestamp>/`. Tests print one JSON result line
  and exit nonzero on failure; `--list-tests` is the registry.
- Test loop: `src/model` (`odin test src/model`) covers timeline math,
  project JSON and the playback clock/selection rules; `src/cap_project` covers
  Cap import/write and path remap; `src/settings` covers persistence;
  `src/history` covers undo/redo snapshots; `src/recorder/queue` and
  `src/recorder/wav` cover capture-queue eviction and the WAV writer;
  `src/ffmpeg` covers tool/encoder arguments and `src/export` covers the filter
  graph, all without a binary or hardware. `check.ps1 -Tier 0|1|2` runs the
  fastest sufficient gate, `-Headless` keeps tier 0-1 free of BUI/MSVC,
  `-Only <name>` runs one case and `-DebugBuild` keeps correctness runs fast.
  Tier 0/1 default to Debug and the tiny fixture, tier 2 to Release and the
  1080p60 fixture. `scripts/fixtures.ps1` generates and verifies deterministic
  fixtures, and `CAP_TEST_DIR` / `CAP_SETTINGS_PATH` / `CAP_BUILD_DIR` isolate
  concurrent runs.
- Decoupling: `src/export` and `src/cap_project` now import `src/ffmpeg`
  instead of `recorder`, so export/cap-project tests no longer link BUI, DXGI,
  Media Foundation or miniaudio. `src/player.odin` keeps the device/thread
  paths; the clock and frame-selection rules live in `src/model/playback.odin`
  and are unit tested, with `CAP_PLAYER_*` overrides for one-build sweeps.

### Performance (release build, 1080p60 fixture)

Frozen scrub, player and export measurements live in
[`docs/performance.md`](docs/performance.md). The scrub benchmark runs at the
1280×720 preview cap while the editor decodes at the drawn preview box, so the
benchmark is the worst case and the editor holds the last frame while the next
frame decodes. The MF path is the default; the FFmpeg stream is the fallback.
The hardware scaler differs from FFmpeg in chroma upsampling, which is
acceptable for scrubbing but not pixel-identical.

Matched-size export comparison (the distinct Rust-pipeline comparison):

| Pair | Rust | Odin |
|---|---|---|
| Social (~34 MB) | 113.2 s, 121 CPU-s | 6.96 s, 25.3 CPU-s |
| Web (~29 MB) | 99.5 s, 107.3 CPU-s | 6.59 s, 24.6 CPU-s |

This is a pipeline comparison, not a language result: Rust runs the full
compositor; Odin runs an FFmpeg filter graph. Quality/SSIM caveats are in the
performance doc.

### Verified

`--smoke`, `--decode-test` (fixture, a real recording,
H.264 4:4:4, H.264 4:2:2, HEVC 8/10-bit `hvc1`, rotated with a display matrix,
anamorphic, and HEVC `hev1`; unsupported files fall back once), `--decode-compare`
(within the 6 % RMSE allowance on the Intel UHD 630 and the RTX 2060),
`--scrub-benchmark` (zero misses at the 1280×720 cap),
`--project-test`,
`--cap-project-test`, `--cap-write-test`, `--thumbs-test`, `--audio-test`,
`--av-sync-test` (play, pause/resume and a source-changing cut, within both
50 ms limits), `--player-test`
(60 s single clip, two contiguous 4 s clips, a 30 fps source and a two-source
cut: zero dropped frames at source rate), `--player-seek-test`
(seek target presented; replay from 0 with no follow-seek storm),
`--list-audio-devices`, `--rate-test`,
`--record-test` (10 s baseline and a 30 s run with a 1 s induced stall: exact
frame count and duration with bounded evictions), `scripts/check.ps1` (full
serial suite passes on the two-source cut project, including the staged reader,
second audio session and export),
and `--export-test` on silent, real-audio and mixed-audio
sources. The mixed export was checked in its real 2× segment and its silent
segment. Numbers for every case are in
[`docs/performance.md`](docs/performance.md).

### Known limits

- Cap writer is display-only: no transitions, camera, cursor, keyboard,
  separate microphone/system tracks, or other Cap tracks. Save still writes
  `.capodin.json` unless **Save Cap…** is used.
- Preview video is hardware-only and requires BUI's GPU renderer. It decodes
  at up to 1280x720 and has no fallback for sources MF rejects (4:4:4, 4:2:2,
  rotated, or HEVC without the OS extension). A source-changing cut stages a
  second reader and a second audio session while the current clip plays, so the
  switch costs about one decode instead of a reader reopen; only edits made
  within the 2.5 s preparation window fall back to the reopen path. The decode
  path still stages DXGI to CPU and packs ARGB, so its p95 is higher than
  Rust's. Scrub frames use the same cap but keep the PPM/`BKImBuf` conversion,
  so a 1280x720 scrub costs more than the editor's box-sized decode. See
  [`docs/performance.md`](docs/performance.md). A backward drag through uncached
  frames on the FFmpeg fallback restarts the `image2pipe` session (a visible
  stall); the 48-frame cache makes short reversals immediate.
- Export is a filter graph, not the preview compositor: no transitions,
  overlays, camera or cursor; quality presets are not byte-matched to Rust.
- Encoder stalls are bounded by the capture queue, but output is not
  crash-safe/fragmented. System audio records one selected endpoint and both
  audio buffers are still capped at ten minutes in memory.
- Camera, Instant mode, screenshots, local AI, Library and all server/account
  features are out of scope for now.
- MF is hardware-only: missing DXVA, a non-DXGI sample, rotated video, 4:4:4,
  4:2:2 or HEVC without the OS extension is unsupported for that file. MF logs
  once and the source uses FFmpeg; a different file retries the hardware path.
  The default adapter is the primary display's GPU; `CAP_MF_ADAPTER` can select
  another, but there is no automatic discrete-GPU preference.
- High-profile H.264 with B-frames fails the MF read at frame 0 and falls back
  to FFmpeg on the Intel UHD 630 (found with the generated fixture; a
  `-profile:v main -bf 0` file decodes). Export uses x264 `medium`/NVENC `p5`,
  which produce B-frames, so some exported files and real recordings have no
  hardware preview. Repro: encode with `-profile:v high -bf 2` and run
  `--decode-test` or `--decode-compare`; no fixture in the default suite covers
  it yet.

## Next steps

### 1. Harden the MF scrub backend

Why: the default path is hardware-only and must stay fast and boring across
real machines and files.

Done:

- Removed the CPU readback path. MF now requires a DXGI surface per sample;
  a non-DXGI sample is rejected once, logged once, and the source uses FFmpeg.
  `mf.open` refuses to start without DXVA, so there is no software MF mode.
- The disable is per file (FNV hash of the path), so one unsupported file no
  longer downgrades every later file.
- Added `--decode-compare`; it decodes five matching frames through MF and
  FFmpeg at the production preview width, reports RMSE/PSNR and fails above a
  6 % allowance. Both adapters are under the allowance.
- 300 alternating seeks over five regions of the fixture pass with zero misses.
  The editor decodes at the drawn preview box (typically narrower than the
  1280×720 cap) and holds the last frame while the next decodes. Current and
  historical scrub numbers are in
  [`docs/performance.md`](docs/performance.md).
- H.264 4:4:4, H.264 4:2:2 and HEVC without the OS extension fall back with one
  log line (4:4:4/4:2:2 fail at `ReadSample`; HEVC is rejected at open with
  `0xc00d5212`).
- The FFmpeg stream also passes 306 requests on the HEVC file; the session
  start seeks 1 ms early to keep the final frame seekable.
- Added `CAP_MF_ADAPTER=<index>` plus a one-line actual-adapter log. The
  primary adapter here is the Intel UHD 630; index 1 is the NVIDIA RTX 2060.
  Both are under the 6 % allowance; the measured RMSE is in
  [`docs/performance.md`](docs/performance.md).
- Regenerated a real rotated phone fixture with a 90° display matrix. MF rejects
  it once and FFmpeg decodes it at 405x720 in the preview box. The test exposed
  that two MF error paths returned string literals while callers freed them,
  corrupting the heap after the fallback; all MF errors are allocator-owned now.
  Anamorphic video plays through MF at 1080x540; the old rotated fixture had no
  rotation metadata and was replaced.
- Scrubbing no longer alternates between the JPEG filmstrip and exact frames:
  the filmstrip is the drag-start placeholder under a separate exact-frame
  overlay, exact frames are never swapped back to thumbnails, and the displayed
  imbuf is pinned in the cache. A release keeps the last exact frame until the
  player presents the seeked position. Exact frames are decoded at the drawn
  preview size (up to 1280x720) instead of a fixed 640 px, removing the visible
  softness during a scrub. A drag now shows the newest decoded frame even when
  the pointer has moved past it, and superseded MF decodes are delivered: the
  preview used to freeze during a fast seek-bound drag because every frame was
  rejected until the pointer stopped. The windowed GPU path updates at the
  decode rate; a fast seek-bound drag is GOP-preroll bound. The exact overlay is
  a streaming custom node, so a drag no longer adds atlas entries or relayouts
  the whole window. Cadence numbers are in
  [`docs/performance.md`](docs/performance.md).
- `scripts/check.ps1` runs the MF and FFmpeg scrub checks in the serial suite.

Remaining:

- Exercise HEVC with the Windows HEVC Video Extension installed (absent on this
  machine; installing it is a system change) and RDP/VM DXVA (not available
  here). The second-adapter row is now covered by `CAP_MF_ADAPTER`.
- Keep the no-pool decision unless the matrix shows steady-state seeks
  regressing: current seek median is ~Rust parity and the first seek is
  bounded by DXVA initialization.
- Convert MF scrub frames straight to a borrowed ARGB `BKImBuf` (the player's
  `read_next_argb` path) instead of RGB24 → PPM → `BK_imbuf_decode`. That
  removes a full-frame copy and the PPM parse at 1280x720; measure before
  changing the shipped width.

Done when: 300 alternating seeks across the fixture and a real recording have
zero failures; unsupported files fall back once; first seek is bounded; no drag
regression at the played-back preview size. This holds for every file and
adapter available on this machine; the HEVC-extension and RDP/VM rows remain
environment-blocked.

### 2. Preview playback: audio master clock, devices and player

Why: audio is the largest remaining editor-parity gap, especially for Cap
projects with separate tracks.

Done:

- The audio device clock is authoritative. `editor.playhead` follows
  `preview_audio_position()` (latency compensated). A custom BUI player node
  advances a QPC video clock, corrects it toward the audio position, and snaps
  only on large jumps (above 150 ms; normal audio callback quantization is
  filtered); it never decodes on the render thread. Without audio (or
  after the audio track is exhausted) the same clock drives the playhead.
- Playback start waits for the first player frame and starts the prepared audio
  against that position, so the initial offset stays small. Pause takes the
  audio position before stopping.
- Contiguous clips from the same source at the same speed share one audio
  session, so splits and trims across those cuts are gapless. When the current
  run ends within 2.5 s, the editor prepares the next source-changing run:
  `preview_audio_prepare` fills a second ring in the inactive session slot and
  `player_stage` opens, seeks and decodes one frame on a separate MF thread. At
  the boundary `preview_audio_activate_pending` flips the callback to the
  prebuffered slot without a device stop and `player_switch` swaps the staged
  reader and queues its frame, so no reader reopen, first-read or audio-restart
  stall remains. `CAP_PLAYER_STAGE=0` disables staging for diagnosis. The shared
  D3D11 immediate context is serialized across the player, staging and scrub
  readers. Cut timing is in [`docs/performance.md`](docs/performance.md).
- A backward start (replay after a seek or a scrub) marks the last presented
  frame stale. It stays on screen until the new position decodes, but it is
  excluded from follow feedback, so the player no longer requests a rewind seek
  on every UI frame and discard each decoded result. `--player-seek-test` now
  seeks to 5 s and replays from 0; it presents new frames without a follow-seek
  storm.
- The scrub overlay hides the player node, and the player draws relative to its
  node origin, so a scrub shows one contained frame instead of a stale player
  frame at the raster's top-left plus the overlay.
- Preview audio stop polls the FFmpeg pipe with `PeekNamedPipe` and keeps the
  process handle killable through `process_wait`. A pipe write end inherited by
  another child can therefore no longer block the UI thread while pausing, and
  the read loop still ends at EOF because it also watches for the child's exit.
  The worker clears `has_process` before it closes the handle, so a concurrent
  stop cannot kill a closed handle.
- Multi-track mixer: embedded source audio, Cap microphone and Cap system
  tracks are mixed in one FFmpeg graph with `adelay`, `amix`, `apad`, `atempo`
  and per-track gain. Missing tracks are skipped; mute and
  `micVolumeDb`/`systemVolumeDb` are read from `project-config.json`.
- Cap import reads segment `mic`/`system_audio` (and legacy top-level `audio`),
  probes audio-only files with ffprobe, and computes
  `start = display.start_time - audio.start_time`. `.capodin.json` persists the
  tracks as optional `mic*`/`system*` fields with version 1 compatibility.
- One shared miniaudio context enumerates and opens playback/capture devices.
  `--list-audio-devices`, `--audio-output`, `--mic-device` and
  `--system-device` are headless; the UI has Output/Mic/System dropdowns.
  Choices persist in `%APPDATA%\CapOdin\settings.json` and survive restart.
  System loopback resolves playback endpoints, as WASAPI requires.
- `--audio-test` now reports maximum clock error; `--av-sync-test` plays through
  the real editor loop and covers play, pause/resume and a source-changing cut
  when the timeline has one, with settle windows and a separately reported cut
  gap. `CAP_CUT_TIMING=1` prints timestamped cut diagnostics. The generated Cap
  mix fixture (missing display audio, 440 Hz mic + 880 Hz system) plays through
  the mixer.

Measured results for the audio clock, player cadence, the two-source cut and
the av-sync runs are in [`docs/performance.md`](docs/performance.md).

Remaining:

- The decode path stages each DXGI surface to CPU and packs ARGB, so its p95 is
  higher than Rust's. Import NV12 textures directly into BUI's D3D11 raster to
  remove the readback.
- The player is single-track; camera, overlays and multi-track compositing
  remain.
- Clip offsets from `project-config.json` are still ignored; only per-segment
  start times and gains are applied.
- Export does not yet mix Cap separate tracks; that belongs with items 4–5.

Done when: a 60 s clip stays within ~50 ms A/V drift through play, pause, seek
and a clip boundary; selected devices survive restart; Cap separate tracks are
audible. Met on the 1080p60 fixture with a sub-frame source switch (see
[`docs/performance.md`](docs/performance.md)); device choices persist in
`settings.json`; the Cap mic/system mix fixture is audible. Remaining items are
NV12 import, single-track compositing, clip offsets and export track mixing.

### 3. Bounded capture queue and system-audio timestamps

Why: recording must not drop or stretch frames when the encoder hiccups.

Done:

- Capture now copies due frames into a bounded queue (four ready slots plus two
  encoder-held buffers) and a dedicated encoder worker claims CFR output ticks,
  repeats the last frame for late ticks, and evicts the oldest queued frame when
  full. Capture never waits on the encoder.
- `CAP_RECORD_ENCODER_STALL_MS` injects one stall before the first write for the
  headless test. The baseline encodes every captured frame with zero drops; the
  stalled run keeps the exact CFR frame count and duration with bounded
  evictions. Numbers are in [`docs/performance.md`](docs/performance.md).
- Fixed the first queue implementation, which compared a capture-order index
  against the wall-clock output tick and dropped 896/897 baseline frames.
- Microphone and WASAPI loopback callbacks store their first-sample QPC offset
  from the device-start tick. At stop, the later stream is padded (or the
  earlier one trimmed) before mixing, and the muxed AAC track matched the run
  duration. Offsets are in [`docs/performance.md`](docs/performance.md).
- The system-audio device picker is shared with preview via
  `%APPDATA%\CapOdin\settings.json`.

Remaining:

- Crash-safe fragmented output/cleanup and a streaming audio writer; the ten
  minute in-memory buffers and one selected loopback endpoint remain.

Done when: `--record-test --record-seconds 30` under an induced encoder stall
keeps duration and frame count, with bounded memory and no capture-thread stall.
Met: duration and frame count held with bounded evictions and capture continuing
throughout; numbers are in [`docs/performance.md`](docs/performance.md).

### 4. Export compositor parity

Why: the FFmpeg graph is fast for cuts but cannot render the preview's
transitions, camera, cursor or overlays.

- Reuse the preview renderer/compositor for export, or port its layout,
  cursor/camera and transition model into the export path.
- Match preview and export frames on a test project; keep audio in sync.
- Preserve the current FFmpeg fast path for simple cuts if useful.

Done when: a project with a transition, camera and cursor renders identically
in preview and export, with audio and CFR.

### 5. Cap writer tracks and transitions

Why: **Save Cap…** is display-only, so round-tripping into the Rust Studio is
partial.

- Write separate display, microphone, system-audio and camera tracks.
- Write transitions and the project config fields the reader currently ignores.
- Keep the writer non-destructive and refuse to overwrite an existing project.

Done when: the Rust Cap app opens the written project, shows the same clips and
tracks, and plays the same mix.

### 6. Timeline polish

- Snap playhead/trim to zero, clip edges and the current playhead (Rust currently
  snaps to zero; extend deliberately).
- Add transition editing and camera placement after the export/camera model
  exists.

### 7. Regression and performance automation

Landed:

- `scripts/check.ps1` drives every check from `--list-tests --json`; the
  registry in `src/harness/harness.odin` carries each case's flag, tier, JSON
  contract and argument template, so `-Only` names and the check list no longer
  live in the script. It builds once (`-SkipBuild` verifies the recorded mode and
  source freshness) and runs the tier in order strictly one at a time, with
  per-check `CAP_TEST_DIR`/`CAP_SETTINGS_PATH`, timeouts and no machine-wide
  process kill.
- `scripts/thresholds.psd1` gates MF drag p95 <= 26 ms, FFmpeg drag p95 <= 42 ms
  at the 1280x720 preview cap (the editor decodes at the drawn box), zero player
  drops, player fps within 1% of the source, player seek within the
  test's 100 ms tolerance, and A/V clock/video-follow errors <= 50 ms.
  `--decode-compare` uses the app's printed 6% RMSE allowance. These are
  ceilings for the 1080p60 fixture on the 2026-11-27 laptop baseline;
  re-baseline per machine/GPU and keep the thermal caveat.
- Region seek and export wall are recorded but not gated by default: the first
  MF seek includes DXVA initialization, and `--export-test` prints no wall time.
  `ScrubSeekGateMs` and `ExportMaxWallSeconds` opt in.
- First end-to-end run passes all ten checks. A `-OpenProject` run on the
  two-source cut project also passes, including the cut checks and export. The
  first run exposed a harness bug:
  PowerShell 5.1's `Start-Process -PassThru` reported no exit code, so every
  check was marked failed. The runner now uses `Diagnostics.Process` with
  asynchronous stream capture and reads `ExitCode` after `WaitForExit()`.
- The double-buffer cut path was verified with `-OpenProject` on the two-source
  cut: all ten checks pass, including the staged reader and second audio session.
  The cut project is the regression for that path; the default single-fixture
  run never crosses a source boundary. Numbers are in
  [`docs/performance.md`](docs/performance.md).

Remaining:

- Push the tier-2 hardware suite into a CI lane on a machine with a desktop,
  DXVA and an audio device. Tier 0 needs only Odin; tier 1 needs Odin and FFmpeg
  and now runs without BUI (`build.ps1 -Headless`, `check.ps1 -Tier 1
  -Headless`), because `export`, `cap_project`, `thumbs` and the shared tier-1
  runners are BUI-free packages.

### 8. Packaging and docs

- Package `cap-studio.exe` with the FFmpeg DLLs, licenses and a short README.
- Document the local-only scope, known limits and Cap writer behavior.
- Keep `docs/architecture.md`, `editor.md`, `capture.md`, `rust-parity.md` and
  `performance.md` current with each milestone.

## Risks / open questions

- MF hardware/color behavior varies by GPU and driver; the hardware scaler's
  chroma difference at the preview cap is a scrubbing-only trade-off. The
  measured RMSE is in [`docs/performance.md`](docs/performance.md).
- `os2.process_start` mutates handle inheritance and is not serialized across
  the recorder, thumbs, export and decode workers. If intermittent pipe/stall
  issues appear, add a process-spawn lock or use non-inheritable pipes.
- The preview decode path still copies each DXGI surface to CPU and packs ARGB;
  removing that readback is the main remaining playback CPU cost.
- The Cap writer format is underdocumented relative to the Rust reader; keep
  fixtures and an explicit ignored-fields list.
- Benchmark numbers are laptop-thermal-sensitive; always report build mode and
  interleave comparison runs.

## Commands

```powershell
# fast loops (no app binary)
cd experiments/odin-studio
odin check src
odin check src/export -no-entry-point
odin test src/model
odin test src/ffmpeg
odin test src/export
odin test src/cap_project
odin test src/settings
odin test src/history
odin test src/recorder/queue
odin test src/recorder/wav

# release build
powershell -NoProfile -File experiments/odin-studio/build.ps1 -Release -NoRun

# tier 0-1 binary: no BUI, no MSVC, no src/lib
powershell -NoProfile -File experiments/odin-studio/build.ps1 -Headless -Release
.\experiments\odin-studio\.build\cap-studio-headless.exe --list-tests --json

# one registered case
.\experiments\odin-studio\.build\cap-studio.exe --list-tests --json
.\experiments\odin-studio\.build\cap-studio.exe --test export --open ".build\fixtures\tiny-320x180-30.mp4"
powershell -NoProfile -File experiments/odin-studio/scripts/check.ps1 -Only export-unit
powershell -NoProfile -File experiments/odin-studio/scripts/check.ps1 -Only decode -DebugBuild

# headless checks
.\experiments\odin-studio\.build\cap-studio.exe --smoke
.\experiments\odin-studio\.build\cap-studio.exe --decode-test --open "C:\path\clip.mp4"
.\experiments\odin-studio\.build\cap-studio.exe --decode-compare --open "C:\path\clip.mp4"
.\experiments\odin-studio\.build\cap-studio.exe --scrub-benchmark --open "C:\path\clip.mp4" --bench-steps 30 --bench-step-frames 4
.\experiments\odin-studio\.build\cap-studio.exe --player-test --open "C:\path\clip.mp4" --player-seconds 60
.\experiments\odin-studio\.build\cap-studio.exe --player-test --open-project "C:\path\two-source.capodin.json" --player-seconds 12
.\experiments\odin-studio\.build\cap-studio.exe --player-seek-test --open "C:\path\clip.mp4" --player-seek 10
.\experiments\odin-studio\.build\cap-studio.exe --av-sync-test --open-project "C:\path\two-source.capodin.json" --av-sync-seconds 14
.\experiments\odin-studio\.build\cap-studio.exe --export-test --open "C:\path\clip.mp4"

# force the FFmpeg fallback / select an adapter / disable staged cuts
$env:CAP_SCRUB_DECODER = "ffmpeg"
.\experiments\odin-studio\.build\cap-studio.exe --scrub-benchmark --open "C:\path\clip.mp4" --bench-steps 30 --bench-step-frames 4
Remove-Item Env:CAP_SCRUB_DECODER
$env:CAP_MF_ADAPTER = "1"
.\experiments\odin-studio\.build\cap-studio.exe --decode-compare --open "C:\path\clip.mp4"
Remove-Item Env:CAP_MF_ADAPTER
$env:CAP_PLAYER_STAGE = "0"
.\experiments\odin-studio\.build\cap-studio.exe --player-test --open-project "C:\path\two-source.capodin.json" --player-seconds 12
Remove-Item Env:CAP_PLAYER_STAGE

# capture stall acceptance
$env:CAP_RECORD_ENCODER_STALL_MS = "1000"
.\experiments\odin-studio\.build\cap-studio.exe --record-test --record-seconds 30 --record-fps 30 --no-mic
Remove-Item Env:CAP_RECORD_ENCODER_STALL_MS

# one-command serial suite
powershell -NoProfile -ExecutionPolicy Bypass -File experiments/odin-studio/scripts/check.ps1 -SkipBuild
```

## References

- `README.md` — features, build, headless checks.
- `docs/architecture.md` — capture/editor/export architecture.
- `docs/editor.md` — timeline, project, export, tests.
- `docs/capture.md` — display/window/area/cursor/encoder design.
- `docs/rust-parity.md` — comparison with the Rust Studio.
- `docs/performance.md` — scrub and export probes, caveats.
- `docs/mf-interop.md` — MF COM/DXVA reference and staging readback.
- `docs/mf-baseline.md` — FFmpeg restart decomposition.
- `docs/ffmpeg-warm-baseline.md` — alternative in-process libav probe.
