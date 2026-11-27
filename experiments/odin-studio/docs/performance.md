# Performance probes

These are initial relative measurements, not a benchmark suite. They compare
the current Odin Studio pipeline with the Rust editor on one machine and one
fixture. Treat the numbers as a starting point for profiling, not as a language
comparison.

## Environment and fixture

- Windows 11 Home 26200, Intel i7-9750H (6 cores / 12 threads), NVIDIA RTX 2060
  and Intel UHD Graphics 630, laptop power and thermals uncontrolled.
- Fixture: a 32.433 s, 1920x1080, 60 fps H.264 capture from `Videos/Cap Odin`,
  stripped to video only, placed in a one-segment Cap project. Frame count:
  1946.
- Odin performance runs use `build.ps1 -Release -NoRun` (`-o:speed`); earlier
  probes used the default debug/minimal build. Rust examples are release builds.
- At least two runs per case, interleaved in one session. The export table is one
  fresh-process run per pipeline.

## Scrub / drag

Rust runs `apps/desktop-gpui/examples/scrub-benchmark` at its fixed 1248x702
preview and measures request-to-rendered-frame. Odin runs
`--scrub-benchmark` at 640x360 and measures request-to-decoded-frame; it does
**not** include UI composition. The comparison therefore favors Odin on pixel
work and favors Rust on what is actually measured.

| Path | Drag median | Drag p95 | Region seek |
|---|---:|---:|---:|
| Media Foundation + D3D11 (default) | 4.7–4.8 ms | 5.3–7.6 ms | 26–119 ms (median ~53) |
| FFmpeg `image2pipe` (fallback) | 9.7–9.9 ms | 13.0–13.8 ms | 105–157 ms |
| Rust | 11.2 ms | 20.9 ms | 40–88 ms (median 49 ms) |
| Work per frame | 640x360 RGB32/NV12, no compositor | 1248x702 RGBA, editor render |
| CPU per 150 frames | not measured | 1.5–1.9 s |

The Odin benchmark issues 156 requests over a warmup and five regions. With
Media Foundation it creates one reader and performs six seeks; all 150 drag
steps reuse that reader. The FFmpeg fallback restarts its process six times, once
per region.

The MF seek range includes the first far seek after warmup at ~119 ms, where the
DXVA decoder initializes; subsequent regions measured 26–72 ms. The five-region
median is about 53 ms, close to Rust's 49 ms, while the drag is about twice as
fast as Rust's rendered-frame measurement. Treat the first cold seek separately
from steady-state scrubbing.

A later 300-step run (60 one-frame steps over five regions, 306 requests) after
the hardware-only readback change measured 3.4 ms median and 4.8 ms p95 drag,
with zero missed frames, one restart and six seeks. The first cold seek was
119.5 ms; region seeks were 35–100 ms.

### Media Foundation reader

The default backend is one warm `IMFSourceReader` per source:

- a D3D11 device and `IMFDXGIDeviceManager` enable DXVA hardware decode;
- output is `MFVideoFormat_RGB32` at 640xH, scaled and converted by the video
  processor;
- each sample must be a DXGI surface; readback uses a cached staging texture
  plus `Map`. A non-DXGI sample is treated as unsupported: MF logs once, stays
  disabled for that path and the source moves to the FFmpeg stream. There is no
  `Lock2D`/`Lock` CPU copy path;
- a one-sample look-ahead keeps the next frame decoded, so repeated and
  one-frame-forward requests do no extra read;
- the scrub worker converts only the requested frame to PPM and `BK_imbuf`; it
  does not prefetch conversions, because a 4-frame drag would otherwise convert
  frames the UI never asks for;
- `SetCurrentPosition` seeks to the keyframe at/before the target; frames up to
  the target are decoded but not copied. Requests within 20 frames of the current
  position decode forward instead of seeking;
- 48 decoded frames are cached by source and requested frame number;
- timestamps are 100 ns and rounded, not truncated, before mapping to frames.

If D3D11 or DXVA is unavailable (RDP, VM, no hardware MFT), or the reader
rejects the file (rotated video, 4:4:4, 4:2:2, HEVC without the OS extension),
MF logs the reason once for that path and the source uses the FFmpeg stream. The
disable is per file, so opening a different file retries the hardware path.
`CAP_SCRUB_DECODER=ffmpeg` forces the fallback for comparison;
`CAP_SCRUB_DECODER=mf` is the default.

`CAP_MF_ADAPTER=<index>` selects a DXGI adapter for the shared D3D11 device and
logs the actual adapter name once per process. The default is the primary
adapter. On this laptop the primary display runs on the Intel UHD 630, so that
is the default; index 1 is the NVIDIA RTX 2060.

File matrix on the `sync-fixture.mp4` control:

| Case | Result |
|---|---|
| H.264 4:4:4 (`scrub-444`, `matrix/h264-444`) | one-line fallback at read; FFmpeg decodes |
| H.264 4:2:2 (`matrix/h264-422`) | one-line fallback at read; FFmpeg decodes |
| HEVC `hvc1`, 8-bit and 10-bit (`matrix/hevc8/10-hvc1`) | `RGB32 output type rejected: 0xc00d5212`; FFmpeg decodes |
| Rotated phone video (`matrix/rot90`, 90° display matrix) | `rotated video is left to the FFmpeg decoder`; FFmpeg decodes at 640x1138 |
| Anamorphic (`matrix/anamorphic`, SAR 4:3) | MF plays at 640x320 |
| Intel UHD 630 (`CAP_MF_ADAPTER=0`) | worst RMSE 3.60 %, PSNR 28.9 dB |
| NVIDIA RTX 2060 (`CAP_MF_ADAPTER=1`) | worst RMSE 1.25 %, PSNR 38.1 dB |
| Invalid adapter index | logs unavailable and falls back to the primary adapter |

Both adapters stay under the 6 % allowance; the discrete GPU is closer to
FFmpeg's software scaler. The hardware video processor's ~3.5 % RMSE on Intel is
a chroma-upsampling difference: fine for scrubbing but not pixel-identical to
the JPEG filmstrip. The remaining matrix gaps are HEVC with the Windows HEVC
extension installed, RDP/VM DXVA, and a true second-output machine; the
extension is absent on this machine and installing it is a system change. The
rotated-file test also exposed a memory-ownership bug: two MF error paths
returned string literals that callers freed, corrupting the heap after the
one-line fallback. All MF error strings are allocator-owned now.

### FFmpeg fallback

The fallback is one persistent FFmpeg process per source. It seeks with `-ss` to
the requested frame, applies `fps=<rate>,scale=640:-2`, and writes concatenated
MJPEG frames to stdout. The worker prefetches eight frames and caches up to 48;
requests within 24 frames reuse the stream, and backward or farther jumps restart
it. The `fps` filter emits frames on its own timebase, so sequential labels equal
frame numbers; at 60 fps the first JPEG at 16.2 s was byte-identical to the old
disk batch's `f-972.jpg`. Session starts seek 1 ms before the requested frame so
a request exactly on the final frame's PTS is not rounded past it.

Earlier stages remain for context:

| Stage | Drag median | Drag p95 | Region seek |
|---|---:|---:|---:|
| Batch per miss, polled | 15.6 ms | ~900 ms | ~800 ms |
| Batch per miss, condition variables and per-file cleanup | 0.04–0.05 ms | 292–387 ms | 230–310 ms |
| Live MJPEG stream | 10–13 ms | 14–25 ms | 108–166 ms |
| Media Foundation + D3D11 | 4.7–4.8 ms | 5.3–7.6 ms | 26–119 ms |

The 0.04 ms median in the middle row was a cache hit; cold misses dominated p95
and were not usable at 60 Hz. Requests and results wake through condition
variables rather than Windows' 15.6 ms timer, and cached frames never touch disk.

The remaining seek cost is the unavoidable GOP preroll: accurate seeking decodes
from the keyframe before the target, and a 1 s GOP can add up to ~60 hardware
frames (about 60 ms). The first seek after opening a file also pays DXVA decoder
setup, and the first scrub after app startup pays ~65 ms to create the D3D11
device and manager. Rust has the same preroll constraint; its 49 ms median comes
from comparable preroll plus a keyframe-indexed pool.

A separate probe showed a persistent in-process libav* decoder can reach 36–77 ms
region seeks with byte-identical output (`ffmpeg-warm-baseline.md`). It was not
adopted because MF+D3D is faster on drags, needs no extra C shim, and its ~3.5 %
chroma difference is acceptable for scrubbing.

## Preview playback

The preview is a custom BUI node backed by `src/player.odin`, not `BKVideo`. A
worker thread reads the active source sequentially through the hardware
MF/DXVA reader (1280x720 preview cap, ARGB), keeps four decoded frames queued,
and the UI selects the newest frame at or before the audio clock plus a 12 ms
lead. A QPC-based clock advances at playback speed and is corrected toward the
audio position; large jumps above 150 ms snap, while normal audio callback
quantization is filtered. The node draws through BUI's GPU
raster and requests display-paced frames. Playback requires the GPU renderer:
BUI's CPU raster p50 is already over the 60 fps budget at 1080p.

Results on the 1080p60 fixture (`--player-test`, Release):

| Case | FPS | Frame interval p50/p95/p99 (ms) | Decode p95 (ms) | A/V lag p95 (ms) | Dropped |
|---|---:|---:|---:|---:|---:|
| 60 s single clip | 59.9 | 16.7 / 17.2 / 20.9 | 6.9 | -8.0 | 0 |
| Two contiguous 4 s clips | 59.9 | 16.7 / 17.1 / 18.7 | 8.4 | -10.1 | 0 |
| Source-changing cut, two 5 s clips | 59.5 | 16.7 / 18.4 / 20.8 | 6.8 | -8.3 | 0 |
| Source-changing cut, no audio, 30 fps | 29.7 | 33.3 / 37.3 / 37.9 | 4.7 | -7.7 | 0 |
| 30 fps source | 30.0 | 33.3 / 33.6 / 33.7 | 8.0 | -9.2 | 0 |

Negative lag means video is presented slightly ahead of the audio clock. The
60 s audio clock stayed within 0 ms of wall time in that run; `--av-sync-test`
now covers play, pause/resume and a source-changing cut. A 10 s single-source
run measured 8.8 ms audio-clock and 16.7 ms video-follow error; the cut project
measured 6.9 ms audio clock, 6.2 ms pause audio, 6.9 ms cut audio, 13.3–16.7 ms
video follow, with a 152 ms cut gap reported separately. All limits are 50 ms.
`--player-seek-test` settles within one frame (10,000 ms target: 10,000 ms
presented). `--audio-test` remains the isolated device-clock probe; its maximum
error was 11.1 ms.

The source-changing cut row is new. Before the fix, the same 12 s project
measured 28.9 fps with a 5.05 s maximum frame interval: after the source
changed, `player_follow` compared the new clip's target against the previous
clip's stale presented timestamp and requested a seek on every UI frame, which
discarded the worker's freshly decoded frames. The cut also blocked the UI
thread while audio prebuffered. The player now compares only against times valid
for the current reader, and cut audio prebuffers while the new MF reader opens.
The first new frame now lands 88–172 ms after the boundary; the measured cut gap
is 152 ms, and the remaining cost is MF open plus the first hardware read.

Replay exposed the same feedback pattern without a cut. Starting from an earlier
position left the last presented frame on screen; its timestamp was still
compared against the new target, so every UI frame asked for a rewind seek and
the generation check discarded each decoded frame. The seek storm kept the
video frozen, made input lag for seconds, and only cleared when playback reached
the old position. A seek now marks the presented frame stale and excludes it
from follow feedback until a frame from the new position is presented. The
regression in `--player-seek-test` seeks to 5 s, then replays from 0 for 1.5 s:
it measured 90 frames / 0 follow seeks at 60 fps; the same run before the fix
produced no new frames and hundreds of seeks.

The Rust editor still decodes more efficiently: its 1080p reference reports a
3.03 ms p95 at 3024x1964, while this path measures 6.9 ms p95 at 1280x720. MF
decodes on the GPU, but the current reader copies each DXGI surface to a
staging texture and packs ARGB on the CPU. Removing that readback (NV12 texture
import into BUI's D3D11 raster) is the next decode-side improvement. Playback
cadence, dropped frames and A/V sync are already at Rust parity; the remaining
gap is CPU cost per decoded frame and multi-track compositing.

## Capture queue

The capture loop copies due frames into a bounded queue (four ready slots plus
two buffers owned by the encoder worker). A separate encoder worker claims CFR
output ticks from the session clock, writes the next queued frame, and repeats
the last frame for late ticks. When the queue is full the oldest ready frame is
evicted, so an encoder stall never stalls capture.

Measured at 1080p, 30 fps, NVENC, no microphone:

| Run | Captured | Encoded | Queue drops | File |
|---|---:|---:|---:|---|
| 10 s baseline | 299 | 300 | 0 | 300 frames / 10.000 s |
| 30 s, one 1000 ms stall before the first write | 889 | 900 | 30 | 900 frames / 30.000 s |

`CAP_RECORD_ENCODER_STALL_MS` injects the stall once. The stalled run evicts
about one second of captured frames and freezes on the last encoded frame, but
keeps the exact CFR frame count and duration. A first implementation dropped
896/897 baseline frames because a capture-order index was compared against the
wall-clock output tick; that check was removed, and the bounded queue alone now
controls latency.

The microphone and system-audio callbacks store their first-sample QPC offset
from the device-start tick. On a 5 s mic+loopback run the offsets were -90 ms
(microphone pre-roll trimmed) and +9 ms (loopback leading silence), and the muxed
AAC track measured 5.000 s. Offsets are quantized by the WASAPI period.

## Export

Both exports used the same 32.433 s, 1920x1080, 60 fps video-only fixture and
produced 1946 frames. These export runs predate the `-Release` switch; the work
is in the external FFmpeg process, so the Odin build mode has little effect.
To compare at similar quality, each Rust preset was paired
with the Odin bitrate that produced a matching file size: Rust `social`
(0.15 bpp target) against Odin at `CAP_EXPORT_BPP=0.12`, and Rust `web` (0.08
bpp target) against Odin at `0.07`. Odin's NVENC VBR undershoots the nominal
target on this simple screen content, so its bpp is lower to reach the same
achieved bitrate. Odin's encoder arguments mirror Rust's NVENC export options
(preset p4, `tune hq`, spatial/temporal AQ, VBR target and maxrate).

| Pipeline | Wall | CPU | Peak RSS | Size | Bitrate |
|---|---:|---:|---:|---:|---:|
| Rust Social | 113.2 s | 121.0 s | 756 MB | 34.9 MB | 8.60 Mbps |
| Odin NVENC, bpp 0.12 | 6.96 s | 25.3 s | 735 MB | 33.8 MB | 8.35 Mbps |
| Rust Web | 99.5 s | 107.3 s | 727 MB | 29.4 MB | 7.24 Mbps |
| Odin NVENC, bpp 0.07 | 6.59 s | 24.6 s | 739 MB | 29.4 MB | 7.26 Mbps |

Odin is 15–16x faster wall-clock and uses 4–5x less CPU at
essentially the same output size. The peak RSS values are close, but Odin's is
the sum of the separate `cap-studio` and `ffmpeg` peaks, while Rust's is one
process. These are pipeline differences: Odin runs a trim/concat filter graph
and hardware H.264, while Rust runs its full GPU compositor through a separate
export pipeline and pays for rendering, readback and muxing. They are not a
language comparison.

Quality was checked against the raw `display.mp4`: Odin measured SSIM 0.99976
and PSNR 60.9 dB (Social pair), Rust 0.99707 and 47.6 dB; the Web pair was
0.99969/58.9 dB and 0.99696/47.4 dB. That does **not** mean Odin's encoder is
better: Rust's compositor output already differs from the raw source (Rust vs
Odin SSIM 0.99699), likely through GPU RGB-to-NV12 conversion or resampling.
Sampled frames from both are visually indistinguishable. The SSIM numbers only
show that the Odin path preserves the source pixels more exactly.

The earlier Maximum comparison (Rust 76.4 s/46.6 MB, Odin CQ20 8.34 s/23.5 MB,
before silence fill) was not quality-matched and is superseded by these pairs.
It remains useful only as the default-settings result.

Caveats: both outputs now carry an AAC track. Odin fills the fixture's missing
source audio with silence; Rust's log also showed a likely-silent AAC track.
Rust logged Media Foundation read errors after the last frame, though every
output was valid. CPU and RSS were sampled externally at 100 ms, so the short
Odin runs are approximate; Rust's longer runs are more stable. The export table
is one fresh-process run per pipeline, unlike the interleaved scrub runs above.

## Reproduce

```powershell
# Odin, release build
powershell -NoProfile -File .\build.ps1 -Release -NoRun
.\.build\cap-studio.exe --decode-test --open "C:\path\to\display.mp4"
.\.build\cap-studio.exe --decode-compare --open "C:\path\to\display.mp4"
$env:CAP_MF_ADAPTER="1"  # second DXGI adapter; restart for a different index
.\.build\cap-studio.exe --decode-compare --open "C:\path\to\display.mp4"
Remove-Item Env:CAP_MF_ADAPTER
.\.build\cap-studio.exe --scrub-benchmark --open "C:\path\to\display.mp4" --bench-steps 30 --bench-step-frames 4
$env:CAP_SCRUB_DECODER="ffmpeg"  # force the fallback for comparison
.\.build\cap-studio.exe --scrub-benchmark --open "C:\path\to\display.mp4" --bench-steps 30 --bench-step-frames 4
Remove-Item Env:CAP_SCRUB_DECODER
.\.build\cap-studio.exe --audio-test --open "C:\path\to\audio-or-video.mp4"
.\.build\cap-studio.exe --av-sync-test --open "C:\path\to\video-with-audio.mp4" --av-sync-seconds 60
.\.build\cap-studio.exe --av-sync-test --open-project "C:\path\to\project.capodin.json" --av-sync-seconds 10
.\.build\cap-studio.exe --list-audio-devices
$env:CAP_RECORD_ENCODER_STALL_MS="1000"  # one stall before the first encoder write
.\.build\cap-studio.exe --record-test --record-seconds 30 --record-fps 30 --no-mic
Remove-Item Env:CAP_RECORD_ENCODER_STALL_MS
.\.build\cap-studio.exe --export-test --open "C:\path\to\display.mp4"
$env:CAP_EXPORT_BPP="0.12"   # 0.12 matched social, 0.07 matched web
$env:CAP_ENCODER="nvenc"
.\.build\cap-studio.exe --export-test --open "C:\path\to\display.mp4"

# one-command serial harness (builds once, writes .build/checks/<timestamp>/)
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\check.ps1

# Rust scrub and export (from apps/desktop-gpui)
cargo build --release --example scrub-benchmark --example export-benchmark
$env:PATH="C:\development\projects\cap\target\ffmpeg\bin;$env:PATH"
.\target\release\examples\scrub-benchmark.exe "C:\path\to\bench.cap" 30 4

# Rust matched-quality export (CLI)
$cap = "C:\path\to\cap.exe"
& $cap export "C:\path\to\bench.cap" -o "rust-social.mp4" --fps 60 --resolution 1920x1080 --quality social
& $cap export "C:\path\to\bench.cap" -o "rust-web.mp4" --fps 60 --resolution 1920x1080 --quality web
```

The Rust project is a Cap directory with `recording-meta.json` and
`project-config.json`; the Odin benchmark opens the same segment's
`display.mp4`. CPU and peak RSS were sampled with PowerShell
`TotalProcessorTime`/`PeakWorkingSet64` every 100 ms rather than reported by
either app.
