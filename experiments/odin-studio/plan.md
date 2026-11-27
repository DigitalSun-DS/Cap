# Odin Studio Plan

Status: local-only Odin + BUI experiment in `experiments/odin-studio`. The Rust
app and the rest of the repository are untouched.

## Where we are

- Branch `explore/odin-bui` is pushed to `origin`
  (`DigitalSun-DS/Cap`); canonical `CapSoftware/Cap` is `upstream`.
- The branch is ahead of `upstream/main` (26 experiment commits plus this
  plan/AGENTS update).
- Scratch/benchmark fixtures and build output live under the ignored `.build/`
  directory.

### Working

- Display, window and area capture: DXGI for display/area, WGC for
  follow-window, cursor compositing, window-resize scaling.
- Hardware H.264 recording with NVENC → QSV → AMF → MF → x264 selection,
  one-second GOPs, CFR pacing, microphone and WASAPI loopback system audio,
  AAC mux.
- Multi-clip editor: trim, split, ripple delete, last-clip guard, undo/redo,
  speed presets, zoom/Fit, play/pause, JPEG filmstrip.
- Exact-frame scrubbing:
  - default: warm Media Foundation source reader + D3D11/DXVA, RGB32 at 640×H,
    staged DXGI readback, one-sample look-ahead, 48-frame cache. Hardware-only:
    missing DXVA or a non-DXGI sample is rejected once per file and that source
    uses the FFmpeg stream; there is no CPU copy path;
  - fallback: persistent FFmpeg `image2pipe` stream, eight-frame prefetch,
    24-frame catch-up, 48-frame cache;
  - `CAP_SCRUB_DECODER=ffmpeg` forces the fallback;
  - `--decode-compare` checks MF against FFmpeg frames (RMSE/PSNR) so the
    hardware path's color and scaling stay within the recorded allowance.
- Projects: atomic `.capodin.json` save/open with 2 s debounced autosave;
  read-only Cap project import; **Save Cap…** display-only writer.
- Export: FFmpeg timeline graph, hardware H.264, AAC with silence fill for
  missing source audio, progress and cancellation; `CAP_ENCODER` and
  `CAP_EXPORT_BPP` controls.
- Preview audio: the audio clock is the playback master; a miniaudio device is
  fed by a multi-track FFmpeg ring buffer (embedded source audio plus Cap mic and
  system tracks), with output/mic/system device selection persisted in
  `%APPDATA%\CapOdin\settings.json`. Contiguous same-source cuts share one
  session; other cuts prebuffer before switching.
- Preview video: a custom BUI player node (`player.odin`) reads the active
  source through the MF/DXVA sequential reader at up to 1280x720, keeps four
  decoded frames queued, and follows the audio clock through a smooth QPC clock.
  `--player-test` and `--player-seek-test` cover it; 60 s at 1080p60 measured
  59.9 fps, zero dropped frames, 20.9 ms p99 frame interval and ~8 ms A/V lag.

### Performance (release build, 1080p60 fixture)

| Path | Drag median | Drag p95 | Region seek |
|---|---:|---:|---:|
| MF + DXVA (default) | 4.7–4.8 ms | 5.3–7.6 ms | 26–119 ms (median ~53) |
| FFmpeg stream (fallback) | 9.7–9.9 ms | 13.0–13.8 ms | 105–157 ms |
| Rust scrub benchmark | 11.2 ms | 20.9 ms | 40–88 ms (median 49) |

The latest 300-request MF run (60 one-frame steps over five regions) measured
3.4 ms median and 4.8 ms p95 with zero misses and a 119.5 ms cold seek. The
119 ms MF case is the first far seek after warmup, where DXVA initializes;
steady-state region seeks are 26–72 ms. The hardware scaler differs from
FFmpeg by about 3.5 % RMSE (chroma upsampling), acceptable for scrubbing but not
pixel-identical. See `docs/performance.md`.

Matched-size export comparison:

| Pair | Rust | Odin |
|---|---|---|
| Social (~34 MB) | 113.2 s, 121 CPU-s | 6.96 s, 25.3 CPU-s |
| Web (~29 MB) | 99.5 s, 107.3 CPU-s | 6.59 s, 24.6 CPU-s |

This is a pipeline comparison, not a language result: Rust runs the full
compositor; Odin runs an FFmpeg filter graph. Quality/SSIM caveats are in the
performance doc.

### Verified

`--smoke`, `--timeline-test`, `--decode-test` (fixture, a real recording, a
4:4:4 file and an HEVC file, both falling back once), `--decode-compare`
(2.98–3.60 % RMSE), `--scrub-benchmark` (306 requests, zero misses),
`--project-test`, `--cap-project-test`, `--cap-write-test`, `--thumbs-test`,
`--audio-test` (max clock error 11 ms), `--av-sync-test` (10 s: 5.9–7.7 ms
audio clock, 13.3–16.7 ms worst video follow; both limits 50 ms), `--player-test`
(60 s single clip, two contiguous 4 s clips and a 30 fps source; 59.9–60.1 fps
on the 60 fps clips and 30.0 fps on the 30 fps source, zero dropped frames),
`--player-seek-test` (10 s target, 10.000 s presented),
`--list-audio-devices`, `--rate-test`, and `--export-test` on silent,
real-audio and mixed-audio sources. The mixed export was checked at −17.2 dB in
the real 2× segment and −91 dB in the silent segment.

### Known limits

- Cap writer is display-only: no transitions, camera, cursor, keyboard,
  separate microphone/system tracks, or other Cap tracks. Save still writes
  `.capodin.json` unless **Save Cap…** is used.
- Preview video is hardware-only and requires BUI's GPU renderer. It decodes
  at up to 1280x720 and has no fallback for sources MF rejects (4:4:4, rotated,
  or HEVC without the OS extension). Source-changing cuts reopen or seek and
  briefly hold the last frame. The decode path still stages DXGI to CPU and
  packs ARGB: 6.9 ms p95 at 720p versus Rust's 3.0 ms at 1080p.
- Export is a filter graph, not the preview compositor: no transitions,
  overlays, camera or cursor; quality presets are not byte-matched to Rust.
- Capture-to-encoder is synchronous; a slow encoder stalls capture instead of
  using a bounded queue. System audio records the default output only and uses
  ten-minute in-memory buffers.
- Camera, Instant mode, screenshots, local AI, Library and all server/account
  features are out of scope for now.
- MF is hardware-only: missing DXVA, a non-DXGI sample, rotated video, 4:4:4 or
  HEVC without the OS extension is unsupported for that file. MF logs once and
  the source uses FFmpeg; a different file retries the hardware path.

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
  FFmpeg, reports RMSE/PSNR and fails above a 6 % allowance. Measured worst
  case: 3.60 % RMSE / 28.9 dB.
- 300 alternating seeks over five regions of the fixture pass with zero misses;
  drag median 3.4 ms, p95 4.8 ms, first cold seek 119.5 ms.
- H.264 4:4:4 and HEVC without the OS extension fall back with one log line
  (4:4:4 fails at `ReadSample` with `E_FAIL`; HEVC is rejected at open with
  `0xc00d5212`).
- The FFmpeg stream also passes 306 requests on the HEVC file; the session
  start seeks 1 ms early to keep the final frame seekable.

Remaining:

- Run the rest of the file matrix: HEVC with the OS extension, rotated phone
  video, RDP/VM and a second GPU adapter. Expect a single log line and FFmpeg
  playback, or an explicit open error.
- Keep the no-pool decision unless the matrix shows steady-state seeks
  regressing: current seek median is ~Rust parity and the first seek is
  bounded by DXVA initialization.

Done when: 300 alternating seeks across the fixture and a real recording have
zero failures; unsupported files fall back once; first seek is bounded; no drag
regression.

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
  session, so splits and trims across those cuts are gapless. Other cuts
  prebuffer the next session (~250 ms) before switching.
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
  the real editor loop and reports audio-clock and video-follow error. The
  generated Cap mix fixture (missing display audio, 440 Hz mic + 880 Hz
  system) plays through the mixer.

Measured on the 1080p60 laptop fixture:

- `--audio-test`: max clock error 11.1 ms (5.6–10.8 ms across runs).
- 60 s `--player-test`: 59.9 fps, zero dropped frames; frame interval
  p50/p95/p99 16.7/17.2/20.9 ms; decode p95 6.9 ms; A/V lag p95 −8.0 ms
  (video slightly ahead); audio clock 0 ms drift.
- Two contiguous 4 s clips: 59.9 fps, zero drops, p99 interval 18.7 ms.
- 30 fps source: 30.0 fps, zero drops, p99 interval 33.7 ms.
- 10 s `--av-sync-test`: 5.9–7.7 ms audio-clock error, 13.3–16.7 ms worst
  video-follow error, both limits 50 ms.

Remaining:

- Source-changing cuts still have a ~250 ms prebuffer gap and reopen or seek
  the player. A two-session double buffer would make them gapless.
- The decode path stages each DXGI surface to CPU and packs ARGB, so p95 is
  6.9 ms at 720p versus Rust's 3.0 ms at 1080p. Import NV12 textures directly
  into BUI's D3D11 raster to remove the readback.
- The player is single-track; camera, overlays and multi-track compositing
  remain.
- Clip offsets from `project-config.json` are still ignored; only per-segment
  start times and gains are applied.
- The sync test covers play, a contiguous cut and 60 s playback; add explicit
  pause and source-changing-cut cases.
- Export does not yet mix Cap separate tracks; that belongs with items 4–5.

Done when: a 60 s clip stays within ~50 ms A/V drift through play, pause, seek
and a clip boundary; selected devices survive restart; Cap separate tracks are
audible. (The audio clock and single-track video meet this; source-changing
cuts and multi-track compositing remain.)

### 3. Bounded capture queue and system-audio timestamps

Why: recording must not drop or stretch frames when the encoder hiccups.

- Add a bounded frame queue between capture and encoder with a documented
  drop/duplicate policy that keeps CFR duration.
- Add a timestamp offset for WASAPI loopback and a device picker.
- Consider crash-safe fragmented output/cleanup.

Done when: `--record-test --record-seconds 30` under an induced encoder stall
keeps duration and frame count, with bounded memory and no capture-thread stall.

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

- Turn the headless checks into one script that builds release once and runs
  smoke, timeline, decode (MF + FFmpeg), scrub benchmark, `--player-test`,
  `--player-seek-test` and export probe.
- Store thresholds (drag p95, seek, export wall) and fail on clear regressions;
  keep thermal/quality caveats in the report.
- Add a minimal CI path for the experiment that does not build the Rust app.

### 8. Packaging and docs

- Package `cap-studio.exe` with the FFmpeg DLLs, licenses and a short README.
- Document the local-only scope, known limits and Cap writer behavior.
- Keep `docs/architecture.md`, `editor.md`, `capture.md`, `rust-parity.md` and
  `performance.md` current with each milestone.

## Risks / open questions

- MF hardware/color behavior varies by GPU and driver; the ~3.5 % RMSE is a
  scrubbing-only trade-off.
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
# release build
powershell -NoProfile -File experiments/odin-studio/build.ps1 -Release -NoRun

# headless checks
.\experiments\odin-studio\.build\cap-studio.exe --smoke
.\experiments\odin-studio\.build\cap-studio.exe --timeline-test
.\experiments\odin-studio\.build\cap-studio.exe --decode-test --open "C:\path\clip.mp4"
.\experiments\odin-studio\.build\cap-studio.exe --decode-compare --open "C:\path\clip.mp4"
.\experiments\odin-studio\.build\cap-studio.exe --scrub-benchmark --open "C:\path\clip.mp4" --bench-steps 30 --bench-step-frames 4
.\experiments\odin-studio\.build\cap-studio.exe --player-test --open "C:\path\clip.mp4" --player-seconds 60
.\experiments\odin-studio\.build\cap-studio.exe --player-seek-test --open "C:\path\clip.mp4" --player-seek 10
.\experiments\odin-studio\.build\cap-studio.exe --export-test --open "C:\path\clip.mp4"

# force the FFmpeg fallback
$env:CAP_SCRUB_DECODER = "ffmpeg"
.\experiments\odin-studio\.build\cap-studio.exe --scrub-benchmark --open "C:\path\clip.mp4" --bench-steps 30 --bench-step-frames 4
Remove-Item Env:CAP_SCRUB_DECODER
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
