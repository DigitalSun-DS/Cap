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
    staged DXGI readback, one-sample look-ahead, 48-frame cache;
  - fallback: persistent FFmpeg `image2pipe` stream, eight-frame prefetch,
    24-frame catch-up, 48-frame cache;
  - `CAP_SCRUB_DECODER=ffmpeg` forces the fallback.
- Projects: atomic `.capodin.json` save/open with 2 s debounced autosave;
  read-only Cap project import; **Save Cap…** display-only writer.
- Export: FFmpeg timeline graph, hardware H.264, AAC with silence fill for
  missing source audio, progress and cancellation; `CAP_ENCODER` and
  `CAP_EXPORT_BPP` controls.
- Preview audio: miniaudio device fed by an FFmpeg PCM ring buffer for embedded
  source audio.

### Performance (release build, 1080p60 fixture)

| Path | Drag median | Drag p95 | Region seek |
|---|---:|---:|---:|
| MF + DXVA (default) | 4.7–4.8 ms | 5.3–7.6 ms | 26–119 ms (median ~53) |
| FFmpeg stream (fallback) | 9.7–9.9 ms | 13.0–13.8 ms | 105–157 ms |
| Rust scrub benchmark | 11.2 ms | 20.9 ms | 40–88 ms (median 49) |

The 119 ms MF case is the first far seek after warmup, where DXVA initializes;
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

`--smoke`, `--timeline-test`, `--decode-test` (fixture and a real recording),
`--scrub-benchmark`, `--project-test`, `--cap-project-test`,
`--cap-write-test`, `--thumbs-test`, `--audio-test`, `--rate-test`, and
`--export-test` on silent, real-audio and mixed-audio sources. The mixed export
was checked at −17.2 dB in the real 2× segment and −91 dB in the silent segment.

### Known limits

- Cap writer is display-only: no transitions, camera, cursor, keyboard,
  separate microphone/system tracks, or other Cap tracks. Save still writes
  `.capodin.json` unless **Save Cap…** is used.
- Preview audio is best-effort: video remains the master clock, there are no
  device pickers, Cap separate tracks are silent, and prebuffer/resync is
  simple.
- Export is a filter graph, not the preview compositor: no transitions,
  overlays, camera or cursor; quality presets are not byte-matched to Rust.
- Capture-to-encoder is synchronous; a slow encoder stalls capture instead of
  using a bounded queue. System audio records the default output only and uses
  ten-minute in-memory buffers.
- Camera, Instant mode, screenshots, local AI, Library and all server/account
  features are out of scope for now.
- MF is skipped for unsupported codecs, rotated video or missing DXVA; those
  fall back to FFmpeg. HEVC needs the OS extension.

## Next steps

### 1. Harden the MF scrub backend

Why: the default path is fast but needs to be boring across real machines and
files.

- Detect the case where the D3D manager exists but the sample is not a DXGI
  surface/hardware decode; log once and fall back instead of paying Lock2D.
- Test HEVC, H.264 4:4:4, rotated phone video, RDP/VM and a second GPU adapter;
  verify fallback, no crash, and one clear log line.
- Decide whether a small keyframe/reader pool or first-seek warmup is worth the
  added memory; current steady-state seek median is already ~Rust parity.
- Add a regression test that compares MF and FFmpeg frame content and records
  the RMSE/PSNR allowance.

Done when: 300 alternating seeks across the fixture and a real recording have
zero failures; unsupported files fall back once; first seek is bounded; no drag
regression.

### 2. Preview audio master clock and devices

Why: audio is the largest remaining editor-parity gap, especially for Cap
projects with separate tracks.

- Make the audio clock (or a shared clock) authoritative, with video dropping
  or repeating frames to follow it.
- Enumerate and persist input/output devices; add microphone/system selection.
- Mix separate Cap microphone and system tracks, including silence fill and
  clip-speed changes.
- Replace the 500 ms drift/restart check with a tighter resync policy and
  prebuffer across cuts.

Done when: a 60 s clip stays within ~50 ms A/V drift through play, pause, seek
and a clip boundary; selected devices survive restart; Cap separate tracks are
audible.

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
  smoke, timeline, decode (MF + FFmpeg), scrub benchmark and export probe.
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
- Preview audio as master clock may expose BUI's playback cadence; test before
  committing to the architecture.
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
.\experiments\odin-studio\.build\cap-studio.exe --scrub-benchmark --open "C:\path\clip.mp4" --bench-steps 30 --bench-step-frames 4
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
