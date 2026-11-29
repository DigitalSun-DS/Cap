# Odin Studio Plan

Status: local-only Odin + BUI experiment in `experiments/odin-studio`. The Rust
app and the rest of the repository are untouched. [`README.md`](README.md) owns
what works today, the build/command catalogue and user-facing limits;
[`docs/testing.md`](docs/testing.md) owns the test loop; this file is the
milestone and handoff record. Design rationale is in `docs/`.

## Where we are

- Branch `explore/odin-bui` is pushed to `origin`
  (`DigitalSun-DS/Cap`); canonical `CapSoftware/Cap` is `upstream`.
- The branch is ahead of `upstream/main` by the experiment commits.
- Scratch/benchmark fixtures and build output live under the ignored `.build/`
  directory.
- Feature status is in [`README.md`](README.md) (Status); this file does not
  repeat the inventory.

### Performance (release build, 1080p60 fixture)

Frozen scrub, player and export measurements, including the matched-size export
comparison, live in [`docs/performance.md`](docs/performance.md). The scrub
benchmark runs at the 1280×720 preview cap while the editor decodes at the drawn
preview box, so the benchmark is the worst case and the editor holds the last
frame while the next frame decodes. The MF path is the default; the FFmpeg stream
is the fallback. The hardware scaler differs from FFmpeg in chroma upsampling,
which is acceptable for scrubbing but not pixel-identical. The export comparison
is a pipeline comparison, not a language result: Rust runs the full compositor;
Odin runs an FFmpeg filter graph. Quality and SSIM caveats are in the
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
`decode-ffmpeg`, `player-engine`, `scrub-engine`, `preview-audio-engine` and
`record-engine` (tier 1: FFmpeg source seek/EOF, the player pump over the
fallback, 40 frames with zero drops and no window, the scrub cache over the same
source with open/read fallback, the preview audio pump plus a prepared cut
against a simulated sink, and 300 synthetic capture frames with a 1 s encoder
stall, bounded evictions and capture progress), `render` (four offscreen app
scenes compared with committed goldens; zero changed pixels in Debug and
Release), and `--export-test` on silent, real-audio and mixed-audio sources. The mixed export was checked in its real 2× segment and its silent
segment. Numbers for every case are in
[`docs/performance.md`](docs/performance.md).

### Known limits

- Export quality presets are not byte-matched to Rust.
- High-profile H.264 with B-frames fails the MF read at frame 0 and falls back
  to FFmpeg on the Intel UHD 630 (found with the generated fixture; a
  `-profile:v main -bf 0` file decodes). Export uses x264 `medium`/NVENC `p5`,
  which produce B-frames, so some exported files and real recordings have no
  hardware preview; they now use the FFmpeg PPM preview source instead, which is
  correct but slower than MF. Repro: encode with `-profile:v high -bf 2` and run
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

Landed: the tiered loop specified in [`docs/testing.md`](testing.md). The
registry is the only case inventory; gates are asserted inside the test binary;
tier 0 runs every pure suite in one build; tier 1 runs the software cases with
no BUI or MSVC; tier 2 is the hardware suite. `scripts/quick.ps1` is the fast
gate, `scripts/check-selftest.ps1` covers the runner, `-SkipBuild` refuses a
stale binary, and `-Only` picks Debug or Release from the registry. The full
Release suite exposed one dispatch gap: `--test <variant>` now resolves
`variant_of` to its base runner, so `scrub-ffmpeg` and `player-perf` run instead
of exiting 2. Registry validation lives in `harness` and is covered at tier 0,
so the app and headless binaries share one contract. A non-headless build takes
a build-directory mutex and `-Perf` takes a machine-wide one, so parallel agents
fail fast instead of racing the exe or contaminating timings (`-LockWait`
waits). The change history is in git; the open work is below.

The loop also carries the visual regression: `render` rasterizes four scenes
offscreen and compares them with `goldens/render/*.png`; a layout change fails in
about a second with an actual and diff PNG. Tier 1 gained `record-engine`, the
synthetic capture/encoder loop, so recording pacing no longer depends only on a
desktop run.

The export rows now carry content gates: `export`/`export-cut` decode three
frames from the rendered file and from the source frame the scene plan names,
with `rmse_src`, `ab_diff` (cut rows), `out_luma` and `audio_db` asserted inside
the binary. The tiny cut's second source is SMPTE bars, so a source change is
visible in the output. Tier-0 rows use the `.Pure` tier name, and a missing
capture/playback device reports `SKIP` with a reason (`--deny-skips` turns it
into a failure) instead of a false red.

Remaining:

- Keep the tier-2 hardware suite on a local machine with a desktop, DXVA and an
  audio device; there is deliberately no GitHub CI. Tier 0 needs only Odin;
  tier 1 needs Odin and FFmpeg and runs without BUI (`build.ps1 -Headless`,
  `check.ps1 -Tier 1 -Headless`), because `export`, `cap_project`, `thumbs` and
  the shared tier-1 runners are BUI-free packages. Run the local fast gate with
  `scripts/quick.ps1`.

### 8. Packaging and docs

- Package `cap-studio.exe` with the FFmpeg DLLs, licenses and a short README.
- Document the local-only scope, known limits and Cap writer behavior.
- Keep `docs/architecture.md`, `editor.md`, `capture.md`, `rust-parity.md` and
  `performance.md` current with each milestone.

### 9. Device ports and a testable playback engine

Why: the pure seams stop at data. The code that owns threads, lifetimes and
handoff still talks to Media Foundation, miniaudio and BUI directly, so the
highest-risk code can only be exercised by a real-time tier-2 run on a GPU
machine. State-machine tests cannot catch the class of bug already seen here:
MF error strings owned by the caller, a capture queue that dropped 896/897
frames, an inherited handle breaking an atomic save.

Done (9a): the player is driven by `src/playback_engine`.

- `src/playback_engine` owns the slots, `player_state.Queue`, the
  open/seek/read pump, the skip window, the staged-reader takeover, the clock
  step, selection and stats. Its `Reader` is a `media.Source` proc-table handle
  with a `rawptr` payload, so it is movable without moving the implementation and
  a fake is a few lines.
- `src/playback_engine/engine_test.odin` scripts a fake reader and passes an
  explicit clock. Ten tier-0 tests cover open/seek/read, queue capacity, one
  seek per rewind, selection drops, the skip window, a staged source cut that
  does not reopen the incoming source, reader-close ownership across that cut,
  presenting-slot geometry across differently sized sources, the error-latch
  reset on replay, and a failed open that clears the pending seek.
- `player.odin` is now the BUI node, the MF/DXVA adapter, the thread hooks and
  the `--test` accessors. `main.odin` asks `player_seek_pending()` and
  `player_playing()` instead of reading the old globals.
- Porting exposed one real stall: `select` drained the queue but did not wake
  the worker, so playback presented one frame and stopped. `select_locked` now
  broadcasts, and `--test player` reports 58.5 fps with zero drops.
- A second-pass audit fixed the cut invariants: the swap parks the old reader
  for the next `stage_pump` to close (one owner), resize skips the presenting
  slot so the draw never uploads a resized buffer at the old geometry, and
  `play`/`show` clear the error latch while a failed open clears the pending
  seek.
- `src/child` now owns child-process creation (`spawn` and `start_desc`),
  non-blocking poll and kill, with a tier-0 suite. `decode_compare`, preview
  audio, `decode`, `export`, `encoder`, `suite` and `thumbs` use it; the
  inherited-handle reason for polling is in one place.
- Re-ran the full tier-2 suite on the hardware machine: all rows pass,
  including `smoke` (`gpu=1`), `player`, `player-cut`, `player-seek`,
  `av-sync-cut` and `audio`.

Done (9a-2, player half): the FFmpeg preview fallback and the shared source port.

- `src/media` owns the source port, a non-allocating fixed-buffer `Error`, and
  the `Fallback` composite. The composite tries adapters in order, switches on
  a failed open or a read error (not end of stream), keeps the seek position, closes the failed
  adapter, and disables the primary per file. Eleven tier-0 tests cover open,
  read fallback, end of stream, stickiness, both-fail, close ownership and the
  positioned open/read paths.
- `src/media_ffmpeg` is the BUI-free FFmpeg source: probe, `fps,scale=w:-2`,
  PPM framing from `image2pipe`, RGB→ARGB packing and CFR PTS from the seek
  frame. The header/framing/packing helpers live in `src/ppm` with tier-0 tests;
  the process adapter's two-frame framing test runs directly. `decode-ffmpeg`
  covers the real pipe.
- `player.odin` builds one fallback per player slot (MF first, FFmpeg second).
  The MF adapter validates one frame at open, so a source that MF cannot decode
  falls through before the engine sizes its slots; the FFmpeg dimensions are
  used. Thread-init failure no longer latches a source error, so a machine
  without DXVA can still play through FFmpeg.
- New tier-1 rows: `decode-ffmpeg` (5 frames after a seek, 57 frames to EOF)
  and `player-engine` (40 open-fallback frames and 40 read-fallback frames, no
  window or GPU). Both
  pass in the tier 1 lane.
- `--test player-seek` on a generated H.264 4:4:4 file now presents the exact
  2.900 s frame (delta 0) through the fallback, and `player` still reports
  59.8 fps / 0 drops on the MF path.

Done (9a-2, scrub half): the scrub cache is `src/scrub` over `media.Source`.

- `src/scrub` owns requests, the raw ARGB cache (48 frames), the 8-frame
  prefetch, the 24-frame catch-up window, session reuse, hardware target reads,
  EOF backoff and geometry/backend-change restarts. A failed request clears the
  duplicate key so the same frame can be retried. Its source is a `media.Source`,
  so the tier-0 suite scripts a fake.
- `media.Source` gained optional `open_at` and `read_at`: `open_at` lets the
  FFmpeg source spawn at the target instead of opening at 0 and restarting, and
  `read_at` lets the MF adapter use its held/pending target read and pack only
  the requested frame. `media.Fallback` implements both, including the
  disabled-path switch.
- `mf.read_frame` is now a thin wrapper over `read_frame_sample`;
  `read_frame_argb` packs only the held sample. `media_ffmpeg` peeks the PPM
  header for dimensions without consuming the first frame, so a session start is
  one spawn.
- `decode.odin` keeps the BUI node, the MF/DXVA adapter, the imbuf conversion
  (`BK_imbuf_from_argb`) and the thread hooks. It owns the converted imbuf and
  frees it when the overlay is hidden or the decoder stops.
- Fifteen tier-0 scrub tests cover request/cache/prefetch, hardware target reads,
  session reuse and backward seeks, FFmpeg reopen outside the window, open and
  read failures, failed-request retry, source-filtered takes, invalidate,
  dedupe, geometry changes after a successful or failed read, backend changes
  and EOF delivery. The tier-1 `scrub-engine` row runs the FFmpeg source with an
  open-fallback and a read-fallback.
- `decode` still measures 7/7 fixture frames. The registered 30 s scrub runs
  measured 5.4–6.2 ms median / 7.9–11.0 ms p95 on MF with 24–108 ms region seeks
  (the old PPM path was 15.3–15.7 / 16.6–20.9); the FFmpeg fallback measured
  32.0–32.1 / 35.9–36.2. `scrub` and `scrub-ffmpeg` pass their p95 and backend
  gates.

Done (9a-3): the prepared-cut handoff is a port.

- `editor_state.activate_prepared` owns the order: activate audio, then switch
  the reader, then restart on either failure. `Handoff` is a proc-table port, so
  the six tier-0 tests cover success, audio failure, reader failure, video-only
  anchoring, a mismatched prepared run and the end of the timeline.
- `editor.odin` only supplies the real callbacks (`preview_audio_*`,
  `player_switch`, `editor_play_from`). `player-cut` and `av-sync-cut` pass on
  the hardware machine after the change.

Done (9b, ring half): the preview ring is testable without a device.

- `src/audio_ring` owns the interleaved ring, zero-fill, starvation count,
  discard and reset; the miniaudio callback is now one `read_into` call and the
  worker one `write` loop. Five tier-0 tests cover wrap, channel order,
  partial fills, starvation accumulation and reset.
- `audio` and `av-sync-cut` pass after the swap (`max_clock_error` unchanged).

Done (9b, device half): the playback device is `src/audio_sink`.

- `src/audio_sink` owns open/start/stop/close, the failed latch and reset, the
  latency default/clamp (`rate/100`, ceiling `rate/10`) and position. Its
  `Device` proc table has a fake adapter for the eleven tier-0 tests.
- `preview_audio.odin` keeps only the miniaudio adapter (`Preview_Sink`: config,
  data callback, device init/uninit) and the settings device-name change; the
  ring callback, stop, start and position go through the port.
- `audio` and `av-sync-cut` behavior is unchanged; the port does not touch the
  ring or the position math.

Done (9d): the preview audio pump is `src/preview_audio_engine`.

- The package owns the two session slots, the worker, prepare/activate/stop, the
  ring fill, the prebuffer gate, position/starved/EOF and session cleanup. Its
  `Reader` is a proc table (spawn/poll/read/kill/wait/close); `audio_sink.Port`
  is the device port. The FFmpeg adapter lives beside it and is the only
  FFmpeg audio process owner; `preview_audio.odin` keeps the miniaudio adapter
  and the app wrappers. The old `src/preview_audio_state` package was folded in
  as `slots.odin`, so the audio seam count did not grow.
- Twenty-two tier-0 tests script a fake reader and a fake sink: play/prebuffer,
  prepare and activate a pending slot, cancel pending, stop/join/close, failed
  spawn, device-open recovery, position discard, latency and empty tracks.
- `preview-audio-engine` (tier 1, real FFmpeg reader + simulated sink) plays
  0.8 s, prepares and activates a cut at 0.6 s, and holds
  `max_clock_error_ms` near 10 ms against the 100 ms gate. It runs in about
  0.8 s with no audio device, so the pump no longer needs a tier-2 run.
- `scene.audio_at` now owns the output-run -> embedded/mic/system track mapping
  (the audio sibling of `scene.frame_at`); `editor.odin` no longer builds tracks
  and the tier-0 `scene` suite covers it. Export can reuse it for track mixing.

Done (contracts): process creation and inheritable opens have one owner.
- `src/child.start_desc` is the only `os2.process_start` site; `decode`,
  `export`, `encoder`, `suite`, `thumbs` and `child.spawn` call it. A tier-0
  source scan fails a direct spawn or a `core:os.open` outside the directory
  reader. The `child` row moved from tier 2 to the `src/child` tier-0 suite
  (3 tests, spawn/echo/kill/reap).
- The new port uses a fixed-buffer `Error`; no caller deletes an error string.
  The older `(ok, err: string)` packages still need the same conversion.

Audit follow-up (same slice): the source port now carries an explicit end of
stream, so a normal EOF leaves the active adapter and mask alone; the engine
re-reads `info` and resizes on a read error or a successful geometry change;
the PPM header/framing/ARGB helpers moved to `src/ppm` (tier 0) and the process
adapter keeps only the pipe and timing; the audio session frees its tracks and
ring if begin fails; the disabled set remembers four paths rather than one;
`activate_prepared` rejects an invalid prepared run; the child test uses a
deadline instead of a blocking read; the tier-1 gates assert
`presents`/`read_frames`/`total_frames` rather than only frame count.

Done (9c, decision layer): `src/recorder/session_state` owns the capture
session's start/stop planning — the already-recording check, the fps clamp,
output sizing, the encoded-frame/sample trim, the mic/system channel choice,
the mix gate and the note precedence (capture error, then the two 10-minute
buffer limits). Twenty tier-0 tests cover it; `session.odin` keeps the threads,
DXGI/WGC capture, encoder pipe, miniaudio devices, WAV/mux and file handling.

Done (9c, loop half): the frame/encoder loop is `src/recorder/loop`.

- `Source` and `Sink` ports carry the frames and encoder writes; `capture_step`
  and `encoder_step` own the CFR tick claim, queue eviction, last-frame repeat
  and failure latch. `session.odin` keeps the threads, DXGI/WGC, miniaudio and
  FFmpeg adapters, and calls the same steps the tests call.
- Seven tier-0 tests cover due ticks, eviction and drop counts, late-tick
  repeats, the final CFR limit, sink failure, source loss and an empty queue.
- `record-engine` (tier 1) drives 300 synthetic frames in a baseline and in a
  run with a 1 s injected encoder stall: both encode 300 frames, the stall
  evicts with bounded memory, and capture keeps stepping.

Remaining (9c): the device adapters and the audio half. `capture.odin`,
`wgc.odin`, `mic.odin`, `system_audio.odin` and the encoder still need DXGI/WGC
and miniaudio; `session.odin` still reads one package global and polls with 1 ms
sleeps. The mic/system start, stop and offsets can move behind audio-source ports
next. Until then, `record` remains the tier-2 acceptance row.

Done (9e): the playback transport is `editor_state.Transport` — playing, the
pending audio start, the play anchor, the start time and the restart backoff.
`transport_start`, `transport_resume`, `transport_stop`, `transport_audio_began`,
`transport_elapsed`, `transport_since_restart`, `transport_mark_restart` and
`transport_pending_overdue` are tier-0 tested with an explicit clock; `editor.odin`
and `player.odin` read the struct instead of four scattered `editor` fields.

Done when: no worker handoff, staging transition or clock decision is only
covered by a real-time tier-2 row; `--test decode`, `--test player`,
`--test player-cut` and `--test av-sync` still pass on the hardware machine;
the sources MF rejects get the FFmpeg preview fallback. The player fallback, the
prepared-cut handoff, the preview audio pump, the audio ring, the scrub service,
the audio sink, the output-run audio mapping, the transport and the capture
frame/encoder loop meet this; only the capture device adapters and the audio
source half (9c) remain.

The player half needs a working GPU raster and an unoccluded window. On the last
full run the windowed player rows presented no frames with `calls` around 15 in
3 s, while the windowless `shot` row, the tier-1 `player-engine` row and `audio`
passed; that is the documented occluded-window symptom, not a decode failure.
Rerun those rows with the desktop unlocked and the test window visible. Earlier
runs measured ~59 fps with zero drops, and the audio error stayed inside 10 ms.
A windowed row that loses the draw loop presents nothing and only shows up as low
frame callbacks, so keep windowed rows serialized and check `calls`/`frames`
when a playback row fails.

## Risks / open questions

- MF hardware/color behavior varies by GPU and driver; the hardware scaler's
  chroma difference at the preview cap is a scrubbing-only trade-off. The
  measured RMSE is in [`docs/performance.md`](docs/performance.md).
- `os2.process_start` still creates children with handle inheritance turned on
  (`CreateProcessW(inherit_handles = true)`). All creation now goes through
  `src/child.start_desc`, and a tier-0 source scan fails a direct spawn or a
  `core:os.open` outside the directory reader, so the handle-hygiene rule has one
  audited place. The residual risk is the flag itself: a future handle-list
  spawn would remove it. JSON writers use `os2.write_entire_file`, whose handles
  are non-inheritable; `core:os.open` is the remaining inheritable open.
- The Cap writer format is underdocumented relative to the Rust reader; keep
  fixtures and an explicit ignored-fields list.
- Benchmark numbers are laptop-thermal-sensitive; always report build mode and
  interleave comparison runs.
- `render` goldens are per machine and raster adapter. A theme, font or BUI
  change needs `check.ps1 -Only render -UpdateGoldens` and the changed PNGs in
  the same commit. The goldens cover layout, not playback or device behavior.

## Commands

The full catalogue, including every headless mode and `CAP_*` override, is in
[`README.md`](README.md). Handoff commands:

```powershell
# fast loops (no app binary)
cd experiments/odin-studio
odin check src
odin check src/export -no-entry-point
odin test tools/test-all -all-packages
odin test src/model
odin test src/editor_state
odin test src/preview_policy
odin test src/playback_engine
odin test src/media
odin test src/ppm
odin test src/media_ffmpeg
odin test src/scrub
odin test src/preview_audio_engine
odin test src/audio_ring
odin test src/audio_sink
odin test src/recorder/loop
odin test src/render_check
odin test src/child

# fast agent gate: tier 0-1 plus the windowless app rows
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/quick.ps1

# release build
powershell -NoProfile -File experiments/odin-studio/build.ps1 -Release -NoRun

# tier 0-1 binary and registry
powershell -NoProfile -File experiments/odin-studio/build.ps1 -Headless -Release
.\experiments\odin-studio\.build\cap-studio-headless.exe --list-tests --json

# one registered case (tier 2 is Release; add -Perf for the bars and gates)
powershell -NoProfile -File experiments/odin-studio/scripts/check.ps1 -Only export-unit
powershell -NoProfile -File experiments/odin-studio/scripts/check.ps1 -Only decode-ffmpeg
powershell -NoProfile -File experiments/odin-studio/scripts/check.ps1 -Tier 1 -Headless -Only player-engine
powershell -NoProfile -File experiments/odin-studio/scripts/check.ps1 -Tier 1 -Headless -Only scrub-engine
powershell -NoProfile -File experiments/odin-studio/scripts/check.ps1 -Tier 1 -Headless -Only preview-audio-engine
powershell -NoProfile -File experiments/odin-studio/scripts/check.ps1 -Tier 1 -Headless -Only record-engine
powershell -NoProfile -File experiments/odin-studio/scripts/check.ps1 -Only render
powershell -NoProfile -File experiments/odin-studio/scripts/check.ps1 -Only render -UpdateGoldens
powershell -NoProfile -File experiments/odin-studio/scripts/check.ps1 -Only decode -DebugBuild
powershell -NoProfile -File experiments/odin-studio/scripts/check.ps1 -Only player -Perf

# one-command serial suite (Release correctness; add -Perf for the gates)
powershell -NoProfile -ExecutionPolicy Bypass -File experiments/odin-studio/scripts/check.ps1 -SkipBuild
```

## References

- `README.md` — features, build, headless checks, user-facing limits.
- `docs/testing.md` — tiers, registry, gates, isolation, build modes, fixtures.
- `docs/architecture.md` — capture/editor/export architecture and design
  rationale.
- `docs/editor.md` — timeline, project, export, tests.
- `docs/capture.md` — display/window/area/cursor/encoder design.
- `docs/rust-parity.md` — comparison with the Rust Studio.
- `docs/performance.md` — scrub and export probes, caveats.
- `docs/mf-interop.md` — MF COM/DXVA reference and staging readback.
- `docs/mf-baseline.md` — FFmpeg restart decomposition.
- `docs/ffmpeg-warm-baseline.md` — alternative in-process libav probe.
