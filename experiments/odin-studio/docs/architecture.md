# Architecture and scope

The spike replaces the Rust + GPUI desktop shell with an Odin + BUI shell. The
long-term goal is a full Odin implementation of the local Studio: capture,
editing and local export. No server, account or cloud path exists in this app.

This file keeps the design rationale and structure; status and next steps are
linked from the status section below.

## Capture architecture

See [`capture.md`](capture.md) for the source model and Win32 details.

The short version:

- **Display / area** use DXGI Desktop Duplication and copy only the crop. Area
  coordinates come from the full-screen layered selector in
  `src/area_select.odin`.
- **Window** defaults to Windows Graphics Capture (`src/recorder/wgc.odin`),
  which captures the window surface even when it is occluded. The **Follow
  window** toggle can be turned off to record the window's screen region
  through DXGI instead.
- **Cursor** is part of WGC window capture; for DXGI it is composited with GDI.
- **Encoder** is FFmpeg over a raw BGRA pipe, preferring hardware H.264
  (NVENC, QSV, AMF, MF) with x264 fallback. Keyframes are every second.
- **Audio** is microphone plus optional system audio: miniaudio capture → WAV →
  AAC mux. System audio uses WASAPI loopback with a silent playback keepalive.
  Selected capture/playback devices are persisted in
  `%APPDATA%\CapOdin\settings.json`.
- **Pacing** is CFR. Capture copies due frames into a bounded queue; a separate
  encoder worker repeats the newest frame for late ticks, and a full queue
  evicts its oldest frame, so an encoder stall never stalls capture.

## Editor architecture

`src/model/timeline.odin` owns the editable model; `src/editor_state` owns the
pure view, trim/scrub sessions and cut-transition decisions; `src/scene` owns the
output-time frame plan and the export segment projection; `src/editor.odin` owns
preview, playback and the custom timeline node; `src/export/` consumes
`scene.segments` for the same ranges. See [`editor.md`](editor.md) for the full
model and formulas.

```
Timeline
  sources[]                 path, duration, size, fps, audio flag
  clips[]                   source, source_in, source_out, speed, name
editor
  editor_state              view math, hit tests, trim/scrub session, run/cut action
  scene.frame_at            output time -> layer list (today one opaque layer)
  scene.segments            timeline -> clip ranges consumed by export
  player                    one active source: MF/DXVA reader, player_state queue
  BKVideo per source        metadata only (duration/size)
  timeline custom node      ruler, clip bars, trim handles, playhead
  Thumb_Set per source      background JPEG filmstrip
  undo/redo                 clip-list snapshots
```

`editor_player_target`, `editor_show_time` and `editor_scrub_to` consume
`scene.frame_at` instead of re-deriving output→source mapping. Export consumes
`scene.segments`, which derives the same output→source mapping for clip ranges;
a parity test samples both projections at segment boundaries and midpoints.
Today a frame has one layer at opacity 1; transitions, camera and overlays extend
the same layer list and the segment/effect model, and export compositing must
consume that plan instead of duplicating the geometry.

The timeline is gapless: a clip's output start is the sum of the previous clip
durations. A clip's duration is `(source_out - source_in) / speed`, matching the
Rust `TimelineSegment`. Seeking maps output time to source time; playback follows
the audio clock and advances at clip boundaries.

Preview video is a custom BUI node (`player.odin`) with its own MF/DXVA reader
on a worker thread. It queues four decoded frames, advances a QPC clock at clip
speed, and corrects that clock toward the audio device position. A seek
repositions the reader and drains to the requested frame off the render thread.
The editor also keeps a JPEG filmstrip at 1–4 thumbs/second for trim previews and
a worker-owned exact-frame decoder for scrubbing. During a drag the editor:

1. pauses playback and remembers whether it was playing;
2. shows the nearest filmstrip thumb and asks the decoder for the exact source
   frame at the drawn preview size (up to 1280x720); the newest request wins. The
   default backend is a warm Media Foundation source reader with DXVA hardware
   decode and a D3D11 staging readback; a bounded cache makes nearby revisits
   immediate. If MF or DXVA is unavailable, a persistent FFmpeg `image2pipe`
   session decodes forward instead;
3. draws each decoded frame as soon as it lands, even if the pointer has already
   moved past it: the newest frame is always shown, so a fast drag updates at the
   decode rate instead of freezing until the pointer stops. The exact frame is a
   custom node drawn through a streaming texture, not the shared image atlas, so
   it causes no whole-window relayout and no atlas reset per frame. The filmstrip
   stays underneath as the drag-start placeholder; exact frames are never
   alternated with thumbnails on the same node. The displayed imbuf is pinned in
   the cache so eviction cannot free it;
4. updates the playhead/labels immediately;
5. on release holds the last exact frame until one exact `player_show` seek
   presents the final position (250 ms bound), then shows the player again and
   resumes if it was playing.

Trimming keeps the filmstrip fallback: a generated strip shows 1–4 thumbs per
second, and if no strip is ready the trim preview uses a throttled `player_show`
seek every 100 ms. A one-second GOP keeps the final exact seek short.

Preview audio is the master clock: `preview_audio.odin` keeps a miniaudio
playback device and streams FFmpeg `s16le` PCM for the active clip into a small
ring buffer. It starts at the mapped source time, applies the clip speed with an
`atempo` chain, and stops on pause. Two session slots share the one device.
Contiguous same-source cuts keep consuming one slot. About 2.5 s before a
source-changing run ends, the editor fills the inactive slot and stages the next
MF reader; at the boundary the callback is flipped to the new ring without
stopping the device and the player worker swaps readers plus the predecoded
first frame. The player corrects its smooth clock toward the device position
and snaps only on large jumps (above 150 ms; normal audio callback quantization
is filtered).

`--av-sync-test` covers play, pause/resume and that cut. It asserts that the
audio-clock and video-follow errors stay within the 50 ms limits;
`CAP_CUT_TIMING=1` prints the timestamped swap. Frozen numbers are in
[`performance.md`](performance.md).

Edits are trims, split and ripple delete; undo/redo stores up to 64 clip-list
snapshots. A trim drag records one snapshot at pointer-down and drops it if the
drag did not change anything.

## Status and remaining work

The feature inventory, build commands and user-facing limits live in
[`../README.md`](../README.md). Ordered next steps are in
[`../plan.md`](../plan.md); per-concern gaps and deliberate non-parity are in
[`rust-parity.md`](rust-parity.md). This file does not keep a second status or
phase list.

## Project format

The Odin app writes a versioned `.capodin.json` containing sources and
source-range clips. Paths are absolute, a relative path is resolved against the
project file, and saves are atomic. It deliberately copies the Rust clip
semantics (`recordingSegment`, `timescale`, `start`, `end`, derived output
offsets). Cap project directories can be opened read-only through
`cap_project.odin`; the existing directory format keeps old Studio recordings
openable during the transition, and a Cap writer is the next persistence step.

## Performance notes

Frozen measurements live in [`performance.md`](performance.md); this section
describes behaviour, caps and the design trade-offs behind them.

- The recorder already avoids the two biggest avoidable costs: full-frame
  readback for small areas (crop) and software encoding (hardware H.264).
- Scrubbing deliberately does not seek the preview at pointer rate. The paused
  player frame hides keyframe decode latency, the exact-frame worker replaces it
  with the next decoded frame, and one exact seek is committed on release. The
  overlay holds the last exact frame until that seek presents, so a stale player
  frame is never flashed.
- Preview playback decodes on a worker, queues four frames and presents through
  BUI's GPU raster from the audio-mastered clock. Measured cadence and A/V sync
  are in [`performance.md`](performance.md).
- Recordings use 1 s GOPs; longer GOPs make paused seeks and post-scrub frames
  slower.
- The worker keeps one warm Media Foundation source reader per source. A D3D11
  device plus `IMFDXGIDeviceManager` enables DXVA; the reader outputs RGB32 at
  the drawn preview width (up to 1280x720) and the worker reads each DXGI surface
  through a cached staging texture.
  A one-sample look-ahead keeps the next frame decoded, and only the requested
  frame is converted to PPM/`BKImBuf`; up to 48 frames are cached by source and
  frame. Requests within 20 frames of the reader position decode forward,
  otherwise `SetCurrentPosition` seeks to the keyframe before the target. The
  editor decodes at the drawn preview box, so the common window decodes narrower
  than the 1280x720 cap. If MF or DXVA is unavailable, the worker falls back to
  one persistent FFmpeg MJPEG stream per source (`-ss`, 8-frame prefetch,
  24-frame catch-up, 48-frame cache). A request and a ready condition variable
  wake the worker and waiter directly, so a cached frame is ready immediately.
  Drag, region-seek and fallback numbers are in
  [`performance.md`](performance.md).
  Preview audio uses a separate miniaudio device and an FFmpeg PCM stream; the
  two clocks are reconciled periodically rather than sample-locked.

## Configuration

`src/options` parses the `CAP_*` environment once at startup into one `Options`
struct. `main` then configures each service once (`ffmpeg.configure`,
`settings.configure`, `player_configure`, `decode_configure`,
`mf.configure_adapter`, `diag_configure` and `export_job_configure`) instead of
reading environment variables at call sites. A value therefore has one parse
site, one default and one test surface (`odin test src/options`); changing a
`CAP_*` variable takes effect on the next start. `src/cli` holds the shared
command-line parsing used by the app and `tools/headless`; `src/testargs` holds
the defaults and the `--gate` list so the harness and the CLI share one type.
Gate assertions run inside the test binary: `check.ps1` passes always
`--gate metric=max` (or `metric>=min`) values, adds `perf_gates` with `-Perf`,
and reports the measured value; the registry's `source` kind supplies the media
argument instead of a per-case
argument template.

## Test architecture

The test surface is layered so an agent can validate the cheapest thing that
can fail, instead of linking the whole app for every change.

| Tier | Entry point | Scope | Cost |
|---|---|---|---|
| 0 | `check.ps1 -Tier 0` (one `odin test tools/test-all -all-packages`) | timeline, project JSON, playback selection, editor view math, hit testing, trim/scrub sessions, frame plan and export segments, player queue and staging, preview sizing/scrub/audio-start policy, preview audio slots/position, audio graph strings, capture presets, environment and CLI parsing, encoder args, export graph, Cap import/write, settings, undo/redo, capture queue, WAV | ~3 s total, no app binary (includes the registry build and the runner self-test) |
| 1 | `check.ps1 -Tier 1 -Headless` (runs in `tools/headless`) | packages + export, export-cut, project, Cap write, thumbnails, Cap import and edit against real media | ~8 s, no BUI/MSVC |
| 2 | `check.ps1` (runs in the app binary) | window, DXVA decode, playback and source-cut playback, audio, editor commands | serial; GPU/audio-bound; needs an unlocked desktop only for the `desktop` rows, Release by default, Debug for a functional `-Only` selection, always-on correctness gates plus `-Perf` acceptance bars, `-DebugBuild`/`-ReleaseBuild` to force the mode |

`src/model`, `src/editor_state`, `src/scene`, `src/player_state`, `src/options`,
`src/cli`, `src/history`, `src/ffmpeg`, `src/export`, `src/audio_graph`,
`src/preview_policy`, `src/preview_audio_state`, `src/capture_options`,
`src/cap_project`, `src/settings`, `src/harness`, `src/testargs`, `src/thumbs`,
`src/headless`, `src/recorder/queue`, `src/recorder/wav`,
`src/recorder/audio_align` and `src/recorder/pacing` are real packages with
`@(test)` suites where the code is pure. `export` imports `audio_graph`, `ffmpeg`,
`model` and `scene` only, so it never links BUI, DXGI, Media Foundation or miniaudio, and it
consumes `model.Timeline`/`scene.Segment` directly instead of mirroring them.
`preview_policy` owns the preview width, scrub rate/frame key/cache victim and
audio-start decision; `preview_audio_state` owns slot selection, activation and
position math; `audio_graph` owns the preview filter/mix strings shared with
`export`'s atempo chain; `capture_options` maps the fps/quality dropdowns to
recorder options; `scene` is the video counterpart of `audio_graph` and the
compositor boundary.
Packages are imported with qualified names; the former `src/*_shim.odin` alias
files were removed. `tools/headless` is a second `main` package over
`harness`/`headless` that links no BUI, no win32 and no `src/lib`, so tier 1
runs on a clean checkout with only Odin and FFmpeg. `tools/test-all` imports
every pure package, collects each package's `SUITE_PATH`, and `check.ps1` runs
it with `-all-packages`, so tier 0 pays one build and one process instead of one
per package. The imports are compile-time sentinels: a missing import or a
missing registry row fails the suite instead of silently skipping tests. Odin has
no incremental compilation, so these boundaries are also build boundaries:
package tests and the headless build never pay the full app link; the shipped app
still links everything reachable from `src/main.odin`. The aggregate runs every
pure suite in one process with a shared `CAP_TEST_DIR`/`CAP_SETTINGS_PATH`;
suites use distinct filenames, do not mutate package globals, and
`-Only <package>` restores per-package isolation when a collision is suspected.

Every converted headless test prints one JSON line:

```
{"test":"scrub","tier":2,"ok":true,"seconds":...,"metrics":{"drag_p95_ms":...},"detail":""}
```

and exits nonzero on failure. `scripts/check.ps1` schedules tests and applies
timeouts; the test binary applies the `--gate` assertions and is authoritative
for pass/fail. Always-on `gates` are applied to every run; `perf_gates` are
passed only with `-Perf`. The registry in `src/harness/harness.odin` drives
`--list-tests`, `--test`, the tier-0 package inventory and the media `source`
kind for each case, so the inventory and its arguments are not duplicated in
prose or in the PowerShell script. A second table, `TEST_CONFIGS`, holds only the
rows that need scheduling data: `window`/`desktop` needs, `preferred` order,
`realtime`, `timeout`, extra `args`, `gates`/`perf_gates`, an optional `wall`
budget and `variant_of`/`variant_env`; `realtime` is what makes `check.ps1` build
Release for that case. `--list-tests --json` emits those fields with resolved
`args`, `timeout`, `wall`, structured `gate_list` and `perf_gate_list`, plus `tier`, `scope`,
`package`, `needs`, `summary` and `source` for every row; `--all-tiers` makes the
tier 0-1 binary list every row. `scope`/`package` are the tier boundary (package,
`tools/headless` or app binary) and the `{Threshold}` placeholders resolve from
`src/harness/thresholds.odin`. Entry points, tier contents and the `check.ps1`
schedule are in [`../README.md`](../README.md).

Fixtures come from `scripts/fixtures.ps1` and are described by
`scripts/fixtures.manifest.json`. The sync pair is generated as Main profile
without B-frames to match the capture encoder.
`bars-1080p60.mp4` is low-frequency content for the MF-vs-FFmpeg comparison,
because dense test patterns overstate chroma-scaling differences.
`cut-project.capodin.json` is the 1080p source-cut regression;
`cut-tiny-project.capodin.json` is the fast 3 s cut used by `player-cut` and
`export-cut`. `check.ps1` verifies required fixture sizes and SHA-256 hashes
against the manifest before a run; `fixtures.ps1 -Verify` does the same plus
media probes. `CAP_TEST_DIR` and `CAP_SETTINGS_PATH` isolate artifacts and device
settings so two runs (or two agents) can share a machine.

## Risks

- BUI is pre-1.0 and its C API may change between releases. The binding is a
  thin subset and the submodule is pinned; upgrades need a `BK_version()` check
  and a scan of BUI's `CHANGELOG.md` "C API changes".
- The static kit links Blender-derived C++ objects. The build uses the MSVC
  static CRT (`/MT`) and Odin adds `libcpmt.lib`; keep those in sync.
- WGC and Media Foundation are hand-written bindings. WGC is verified for
  window capture and resize scaling; multi-monitor edge cases still need work.
- Child processes inherit inheritable handles (`os2.process_start`). File
  writers must use `os2.write_entire_file`; `core:os.open` handles are
  inheritable and can be held by a concurrent FFmpeg child until it exits.
- BUI's video has no audio path. Preview audio uses a separate miniaudio device
  and FFmpeg PCM stream; it is not sample-locked to the video clock.
- `src/editor.odin`, `src/player.odin`, `src/decode.odin` and
  `src/preview_audio.odin` still contain UI or hardware effects, but the policy
  decisions live in `model` (timeline, playback selection and clock), `history`
  (undo stack), `editor_state` (view, trim/scrub session, cut transition and the
  audio-master playhead step), `scene` (frame plan and export segments),
  `player_state` (queue selection/draining and staging matches), `preview_policy`
  (sizing, scrub rate/key/victim, audio start), `preview_audio_state` (slot
  selection, activation and position), `audio_graph`, `capture_options`,
  `recorder/audio_align` and `recorder/pacing`; `main` applies them and keeps the
  BUI wiring.
- Preview/export parity now shares `scene.segments` for the clip-range mapping,
  so the old mirrored types cannot drift; pixel parity for transitions, camera
  and overlays still needs the compositor and a real-media export check.
- GPL/AGPL applies to the whole linked app.
