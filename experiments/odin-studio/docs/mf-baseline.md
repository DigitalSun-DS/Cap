# Media Foundation baseline: what an Odin scrub seek costs today

> Historical baseline from before the MF/DXVA backend. Final implemented
> numbers are in `performance.md`; this file remains the FFmpeg decomposition.

Measured 2026-11-26 on the 1080p60 fixture. This is the baseline a warm Media
Foundation source reader has to beat, with the FFmpeg restart decomposed far
enough to say where a no-MF warm decoder would have to save time.

## TL;DR

| Path | Far/region seek |
|---|---:|
| Current app, cold FFmpeg restart | **107–169 ms** |
| Current app, drag median / p95 | **11.0–11.7 / 15.4–18.0 ms** |
| Warm MF source reader, existing probe (`mf-interop.md`) | **30–80 ms** at keyframes/few discards; **150–160 ms** at 24–31 discards; **~210–250 ms** at 54 discards (extrapolated) |
| Rust editor, existing baseline | **49 ms** median |
| Warm in-process FFmpeg, estimate from this decomposition | **~30–80 ms** typical, up to **~95 ms** at 54-frame GOP (not built) |

The current seek is roughly **78 ms of fixed FFmpeg process cost** (30 ms spawn,
11 ms pipeline init, 27 ms input open/probe, 10 ms teardown), **0–50 ms of
keyframe preroll** (~0.9 ms per discarded frame), **~10 ms** of filter/scale/
JPEG/pipe work for the first frame, **~2 ms** of BUI JPEG decode, and **~10–20 ms**
of app restart/worker scheduling.

MF removes the process cost and the JPEG round trip, but its own keyframe seek +
first sample costs 30–80 ms and each discarded frame costs 3.2–3.5 ms. A naive
MF exact-frame seek is therefore ~110–240 ms on these regions — **not a win on
four of the five**. Rust's 49 ms median is an architectural result (pooled
readers at strategic keyframes plus a frame cache), not a raw MF seek number. A
warm in-process FFmpeg keeps the cheap ~0.9 ms/frame decode-only preroll, so it is
the more promising no-MF path to 50–80 ms — but it needs a persistent session, not
a CLI pool.

## Setup and method

- Windows 11 Home 26200, Intel i7-9750H (6 cores / 12 threads), laptop power and
  thermals uncontrolled. FFmpeg 7.1 full build (gyan.dev), Odin
  `dev-2025-12-nightly:6ef91e2`.
- Fixture: `.build/bench-fixture.cap/content/segments/segment-0/display.mp4`,
  29,326,657 bytes, 1920x1080, 60 fps, H.264 Main, video only, 32.433 s,
  1946 frames.
- The fixture has a constant 1 s GOP: 33 keyframes at 0, 1, …, 32 s. A seek
  therefore decodes and discards 0–59 frames before the target.
- Scratch harnesses live under `.build/` and use the same `core:os/os2` pipe and
  process calls as `src/decode.odin`. Each case ran nine timed passes after one
  untimed warm-up pass, alternating forward and reverse case order to spread
  thermal drift. Values below are medians; parentheses are min–max over the nine
  runs unless stated otherwise.
- The harness reads stdout in 64 KiB chunks and timestamps: process start, first
  byte, first complete JPEG (FF D9), EOF, and process exit. "First frame" is the
  seek-critical number; "wall" is process exit and is what a batch/prefetch
  costs. The OS file cache was warm.

The five benchmark regions are the ones the app uses. Because the app reserves
120 frames for the drag and computes `last_frame = int(duration * fps) - 1`, its
last two starts are frames 1613 and 1824, not 1614 and 1825. The harness used
1614/1825; the one-frame difference is immaterial.

| Fraction | App frame | App time | Previous keyframe | Frames to discard |
|---:|---:|---:|---:|---:|
| 0.02 | 38 | 0.633 s | 0.0 s | 38 |
| 0.17 | 330 | 5.500 s | 5.0 s | 30 |
| 0.50 | 972 | 16.200 s | 16.0 s | 12 |
| 0.83 | 1613 | 26.883 s | 26.0 s | 53 |
| 0.98 | 1824 | 30.400 s | 30.0 s | 24 |

## 1. FFmpeg restart decomposition

### 1.1 Spawn floor

`ffmpeg -hide_banner -version` read to EOF: **30.2 ms** median, 28.4–40.7 ms
over 9 runs, 2,166 bytes. This is CreateProcess, DLL load, and basic ffmpeg
init, with the same pipe setup the decoder uses. It is not the whole fixed
cost: opening an input and initialising the decode/filter graph costs more.

### 1.2 Single-frame pipe by region

Command template (identical to `decode_session_start`, plus an output frame
limit so the process exits):

```text
ffmpeg -hide_banner -loglevel error -threads 4 -ss <t> -i <fixture>
  -an -sn -dn -frames:v <N> -vf "fps=60,scale=640:-2"
  -f image2pipe -vcodec mjpeg -q:v 4 -
```

| Region | Frame | Gap | 1 frame: first JPEG | 1 frame: wall | JPEG bytes | 8 frames: wall | 24 frames: wall | 24-frame bytes |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| 0.02 | 38 | 38 | **92.3** (86.2–124.9) | 105.2 (99.3–141.7) | 22,900 | 123.1 | 156.9 | 638,567 |
| 0.17 | 330 | 30 | **104.8** (102.2–117.3) | 119.0 (114.9–130.8) | 34,388 | 130.8 | 160.9 | 827,202 |
| 0.50 | 972 | 12 | **95.6** (89.9–101.5) | 112.2 (106.0–118.6) | 33,725 | 126.4 | 157.2 | 798,684 |
| 0.83 | 1614 | 54 | **134.3** (127.7–212.0) | 164.6 (157.2–253.1) | 32,792 | 169.7 | 184.7 | 787,345 |
| 0.98 | 1825 | 25 | **102.6** (94.2–157.1) | 117.0 (107.0–179.1) | 32,864 | 118.7 | 158.5 | 787,547 |
| 0.00 | 0 | 0 | **74.7** (72.5–86.2) | 88.1 (85.3–101.9) | 22,821 | 96.0 | 118.2 | 546,868 |

The 0.83 and 0.98 rows use the harness's 1614/1825 frames; the app's own starts
are 1613/1824 (one frame earlier, 53/24 discards). Across regions, 8 frames
produced 0.18–0.28 MB of MJPEG and 24 frames produced 0.55–0.83 MB; the 24-frame
byte count varies with content complexity, not with seek position. Per-run
min/max for every point are in `.build/seek-bench/raw.csv`; the 8-frame walls
ranged 92.6–296.8 ms and the 24-frame walls 108.0–294.4 ms, with the widest
spread on the 0.83 region.

The no-seek row (0.00 s) is the floor: opening the input, decoding the first
frame, scaling, JPEG-encoding and writing it costs 74.7 ms before any seek or
preroll. The 0.83 region is the outlier because it is 54 frames past its
keyframe; it costs ~39 ms more than the 12-frame 0.50 region, i.e. **~0.9 ms per
discarded 1080p frame**. The noisier `-frames:v 0` probes suggest up to
~1.4 ms/frame, so use 0.9–1.4 ms as the catch-up range. That is decode-only
work: preroll samples are discarded before the filter graph, so they are not
scaled or encoded.

### 1.3 Where the time goes

The ladder below is for the 0.50 region (12-frame preroll). It comes from a
separate PowerShell probe; the `cmd /c` wrapper overhead (~21 ms) was removed
using the `-version` baseline. Treat the increments as ±10 ms and the Odin
harness as the authority for the totals.

| Stage | Added | Cumulative |
|---|---:|---:|
| Spawn floor (`ffmpeg -version`) | 30.2 | 30.2 |
| Initialise decode/filter pipeline (`-f lavfi` source, `-frames:v 0`) | +10.9 | 41.1 |
| Open input and probe streams (no `-ss`, `-frames:v 0`) | +26.8 | 67.9 |
| Seek to previous keyframe and decode 12 frames to 16.2 s (`-ss 16.2`, `-frames:v 0`) | +28.5 | 96.4 |
| Initialise filter graph, scale the final frame, JPEG-encode, write | +9.1 | 105.5 |
| **FFmpeg first frame at 16.2 s** | | **~105** (Odin: 95.6; wall 112.2) |

The ladder's ~105 ms is about 10 ms above the Odin harness's 95.6 ms first-frame
median, which is the uncertainty in subtracting the PowerShell wrapper. Using
the Odin figure, the app's 10–17 ms of restart/teardown/worker work plus 1.85 ms
of `BK_imbuf_decode` gives 107–115 ms, matching the 112.2–114.9 ms measured in
the three app runs. Treat the ladder as the stage breakdown, not a precise sum. At 0.83 s
(54-frame gap), add ~42 ms of preroll: 134.3 ms FFmpeg-side, 151.7–169.2 ms in
the app.

The app-side 10–17 ms is real: killing and waiting for the old FFmpeg session
alone measured **10.3–10.8 ms** median (close pipe + `TerminateProcess` + wait;
`TerminateProcess` itself was 0.33–0.80 ms, the wait dominated). The current
restart path pays that on the critical path before spawning the replacement.

### 1.4 Scale, JPEG encode, and pipe

Same regions, `-threads 4`, one and 24 frames. `noscale` is `-vf fps=60` only
(1080p frames to `-f null`); `null` adds `scale=640:-2`; `nullmjpeg` adds
`-c:v mjpeg -q:v 4 -f null -`; `pipe` is the real image2pipe command. All values
are wall ms.

| Region | noscale f1 | null f1 | nullmjpeg f1 | pipe f1 | noscale f24 | null f24 | nullmjpeg f24 | pipe f24 |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| 0.02 | 92.5 | 108.1 | 109.4 | 105.2 | 136.7 | 150.7 | 161.1 | 156.9 |
| 0.17 | 110.5 | 114.7 | 120.5 | 119.0 | 120.3 | 147.0 | 162.9 | 160.9 |
| 0.50 | 101.1 | 113.4 | 108.7 | 112.2 | 145.7 | 151.2 | 154.0 | 157.2 |
| 0.83 | 157.2 | 166.9 | 169.8 | 164.6 | 164.5 | 180.1 | 186.6 | 184.7 |
| 0.98 | 96.6 | 106.1 | 115.3 | 117.0 | 106.2 | 125.2 | 146.8 | 158.5 |

Read this as:

- **Scaling adds ~0.2–1.1 ms per frame**, plus a few ms of swscale/filter init on
  the first frame. The f1 columns are noisy because the init is a large fraction
  of one frame.
- **MJPEG encoding adds ~0.1–0.9 ms per frame** (about 3–22 ms per 24 frames).
  One frame is ~1–6 ms including encoder init.
- **The pipe is not the problem**: 22–34 KiB per frame, and pipe-vs-encode-
  discard differences are within run noise for 24 frames. The 24-frame pipe
  writes 0.64–0.83 MB total.
- The first frame's filter/scale/encode bundle is ~10 ms. A warm decoder that
  keeps its scaler and encoder alive would not pay that per seek.

### 1.5 Thread count

First-frame ms, `-threads N`; 24-frame wall at 0.50 s in the last row.

| Region | 1 | 2 | 4 | 0 (auto) |
|---|---:|---:|---:|---:|
| 0.02 | 124.2 | 99.8 | **92.3** | 98.2 |
| 0.17 | 137.5 | 108.6 | **104.8** | 108.0 |
| 0.50 | 130.6 | 108.1 | **95.6** | 98.6 |
| 0.83 | 220.4 | 173.3 | 134.3 | **118.1** |
| 0.98 | 109.4 | 97.8 | 102.6 | 102.5 |
| 24 frames @0.50 | 239.5 | 198.5 | **157.2** | 165.3 |

`-threads 1` is 20–86 ms slower and is not viable for scrub. Four threads is
best in four of five regions and for throughput; auto is better only on the
worst 54-frame GOP. The current `-threads 4` is the right default. Thread count
is not the lever here; process startup and preroll are.

`-noaccurate_seek` (output from the prior keyframe) did not help: it avoids
preroll but returns the larger, more expensive I-frame (64 KiB JPEG vs 33 KiB),
so first-frame times were 91.9–146.7 ms, essentially the same as accurate seek.
The catch-up itself is cheaper than decoding and encoding a keyframe in its
place.

### 1.6 Prefetch tail

The decoder prefetches eight frames after delivering the target. That work does
not affect the seek timestamp, but it keeps the worker busy afterwards and
raises drag p95.

- 8 frames: 16–35 ms after the first frame.
- 24 frames: 43–65 ms after the first frame.
- 60 frames at 0.50 s: 237.4 ms wall, 103.7 ms first frame, i.e. **~2.3 ms per
  additional frame** for decode + scale + JPEG + pipe.
- Add ~1.85 ms for the BUI decode of each frame actually consumed; that puts the
  steady-state cost at ~4 ms/frame, consistent with a 60 Hz four-frame drag step
  fitting in ~16.7 ms only when the prefetch keeps ahead.

### 1.7 App end-to-end validation

Three runs of:

```text
.build\cap-studio.exe --scrub-benchmark --open "<fixture>"
  --bench-steps 30 --bench-step-frames 4
```

| Run | 0.633 s | 5.500 s | 16.200 s | 26.883 s | 30.400 s | drag median | drag p95 |
|---|---:|---:|---:|---:|---:|---:|---:|
| 1 | 107.3 | 123.5 | 112.2 | 151.7 | 114.8 | 10.96 | 15.4 |
| 2 | 134.4 | 135.7 | 114.9 | 169.2 | 121.9 | 11.70 | 18.0 |
| 3 | 109.9 | 126.9 | 113.9 | 162.3 | 118.4 | 11.36 | 16.8 |

This matches `docs/performance.md` (108–166 ms seek, 14–25 ms drag p95; the
current runs are slightly better on drag p95). The app does 156 requests and 6
FFmpeg restarts (one warm-up plus five regions), so each region seek is a true
restart, not a cache hit.

## 2. BUI decode: P6 PPM vs q:v 4 JPEG

Both files were generated from the same fixture frame at 16.2 s, scaled to
640x360:

```text
frame.jpg   33,725 bytes   (image2pipe mjpeg, q:v 4)
frame.ppm  691,215 bytes   (P6, 640x360, maxval 255)
```

The benchmark links the real `src/lib/bui_kit.lib`, `bui_gpu.lib`, and
`bui_core.lib` and calls `BK_imbuf_decode(data, len, 640, 0)` exactly as
`decode.odin` does. It warms up five times, then runs 100 measured decodes
(stopwatch stops before `BK_imbuf_free`) per process. Six processes were run
per build, alternating release and debug. The C library is always optimised;
build mode does not change these numbers materially.

| Format | Bytes | Median | p95 (100-iteration run) | Six-run median range | Pixels/s |
|---|---:|---:|---:|---:|---:|
| JPEG q:v 4 | 33,725 | **1.84–1.85 ms** | 1.93–1.94 ms | 1.80–2.21 ms | ~125 MP/s |
| P6 PPM | 691,215 | **2.10–2.12 ms** | 2.35 ms | 2.01–2.42 ms | ~109 MP/s |

PPM is 20.5x larger and still ~15% slower to decode. The PNM loop's
division-per-channel (`(min(s,maxval) * 255 + maxval/2) / maxval`) costs more
than it looks; libjpeg-turbo's IDCT, upsampling and BGRA write are competitive
even in this build. This build of libjpeg-turbo has **no SIMD** (`kit/CMakeLists.txt`
excludes it because NASM is unavailable), so the JPEG number is a scalar
baseline; a SIMD build would widen the gap further.

`BK_imbuf_decode` includes the allocator and a header probe (the JPEG header is
parsed twice, once by `probe`/`imb_header_jpeg` and once by `imb_load_jpeg`), so
this is the real app cost, not a decoder-only microbenchmark.

PPM transport through FFmpeg is also not a win. With output to NUL, 24 frames
took 177.0 ms as PPM versus 173.9 ms as MJPEG (+3.1 ms) despite 16.6 MB versus
0.8 MB of output; the pipe can move the bytes. The cost is the PPM decode on the
receiving side (2.1 ms/frame) and the 20x memory traffic. There is no reason to
put PPM between FFmpeg and BUI.

## 3. RGB32 to P6 PPM staging cost

The source is a 640x360 BGRA buffer (921,600 bytes) from FFmpeg; the conversion
writes the 691,200-byte P6 payload (header excluded), with and without a
bottom-up row flip. Release is `-o:speed`; debug is the default build used by
`build.ps1` without `-Release`.

| Build | Variant | Median | Six-run median range | p95 |
|---|---|---:|---:|---:|
| release | BGRX→RGB, top-down | **349 µs** | 325–399 µs | 404 µs |
| release | BGRX→RGB, row flip | **358 µs** | 325–411 µs | 404 µs |
| release | `memcpy` 921,600 B | **29.7 µs** | 28.2–31.7 µs | 33 µs |
| debug | BGRX→RGB, top-down | **5.47 ms** | 5.19–5.50 ms | 6.42 ms |
| debug | BGRX→RGB, row flip | **5.63 ms** | 5.51–6.09 ms | 6.42–7.55 ms |
| debug | `memcpy` 921,600 B | **29.3 µs** | 28.2–33.7 µs | 35.6 µs |

The flip is free: rows are copied in reverse order but each row is still
sequential, and the compiler/CPU hides it. The byte reorder is the cost, not the
row order.

This is the strongest argument against a PPM transport for MF. A direct
RGB32/BGRA copy into a `BKImBuf` rect is a `memcpy` of 921,600 bytes, ~30 µs, and
the MF reader can already produce RGB32 at 640x360 (`mf-interop.md`). A PPM
round trip costs ~2.1 ms decode + ~0.35 ms conversion per frame in release and
~7.7 ms in the debug build, for no quality or latency benefit.

## 4. What a warm MF source reader has to beat

### 4.1 The budget

The current cold restart is, at the 0.50 s region:

```text
spawn                         30.2 ms
pipeline init                +10.9
open/probe                   +26.8
seek + 12-frame preroll      +28.5
filter/scale/JPEG/pipe       +9.1
                             ------
FFmpeg first frame           ~105   (Odin: 95.6, wall 112.2)
app teardown/worker          +10–17
BUI JPEG decode              +1.85
                             ------
app region seek              107–115 (measured 112.2–114.9 in three app runs;
                                      the ladder is ~10 ms high on this case)
```

The fixed process cost is **~78 ms** (spawn 30 + init 11 + open/probe 27 +
teardown 10). The irreducible decoder cost is the keyframe preroll: 0–54 frames
at ~0.9 ms/frame for FFmpeg's decode-only discard, plus one output frame's
scale/encode/convert.

A warm MF reader removes the 78 ms and the JPEG round trip. What remains is:

| Remaining cost | Estimate |
|---|---:|
| `SetCurrentPosition` + decoder flush + first sample | ~30–80 ms (probe: 70–78 ms at a keyframe) |
| Preroll, 0–54 frames (MF probe: 3.2–3.5 ms/frame marginal) | 0–190 ms |
| Downscale/convert to 640x360 RGB32 | included in MF's per-frame cost |
| Copy RGB32 rows into `BKImBuf` (`memcpy` 921,600 B) | ~0.03 ms |

The measured MF probe on this fixture (`docs/mf-interop.md`, not re-run here)
gives the realistic shape:

| MF probe case | Measured |
|---|---:|
| Seek to 10.0 s (keyframe) + 1 read | 70.3 / 71.3 ms |
| Seek to 10.0 s + 2 reads (exact frame) | 76–78 ms |
| Seek to 10.4 s + decode 26 samples | 157–160 ms |
| Seek to 0.5 s + decode 31 samples | 150–157 ms |
| Sequential read, no seek | 3.2–3.5 ms/frame |
| Alternating 10.0 s ↔ 0.5 s, earlier run | 47.8 ms average per seek+first sample (not the exact frame at 0.5 s) |

The 70 ms keyframe seek is the dominant fixed term. Applying the measured
3.2 ms/frame marginal to the five benchmark regions gives a naive warm-MF
estimate:

| Region | Discards | Current FFmpeg first frame | Naive warm MF (70 + 3.2/frame) |
|---|---:|---:|---:|
| 0.02 | 38 | 92.3 | ~192 |
| 0.17 | 30 | 104.8 | ~166 |
| 0.50 | 12 | 95.6 | ~108 |
| 0.83 | 54 | 134.3 | ~243 |
| 0.98 | 25 | 102.6 | ~150 |

Using the probe's 25–31-frame preroll figure (~80 ms, i.e. ~2.7 ms/frame) instead
of the 3.2 ms/frame steady-state marginal lowers these estimates by ~10–20 ms;
using the earlier 47.8 ms alternating-seek average instead of 70 ms lowers them
by another ~22 ms. At most the 0.50 region flips to a small win; the other four
stay behind FFmpeg. The 3.2 ms/frame column is the conservative upper bound.

So the honest summary is: **a naive warm MF reader is not a win on these cold
region seeks.** It ties at 0.50 s (within ~13 ms) and is 47–109 ms worse at the
other four, because its per-discard-frame cost (3.2–3.5 ms) is 3–4x FFmpeg's
decode-only preroll (~0.9 ms). The 30–80 ms figure describes keyframe-aligned or
near-keyframe seeks. Rust's 49 ms median is consistent with its architecture
(pooled readers at strategic keyframes, a frame cache, and decode-forward within
a GOP), which can avoid the 70 ms seek and most of the preroll. MF alone does not remove the preroll. To hit 50–80 ms
on all five regions, pair MF with Rust's pooling/cache, or make the preroll path
cheaper (for example, negotiate native NV12 for discarded samples and convert
only the target). The preview player now uses sequential MF reads with a
four-frame queue rather than `BKVideo`'s decode-forward threshold.

### 4.2 Could a warm FFmpeg process pool reach 50–80 ms?

There are two different things called a "warm pool":

**A pool of idle `ffmpeg.exe` CLI processes cannot do it.** `-ss` is fixed at
launch; the CLI has no seek command over stdin, and each process is bound to the
position it was started with. Pre-spawning at guessed positions is not a general
answer for arbitrary drags, and killing/respawning still pays the measured
30 ms spawn + 10 ms teardown.

**A persistent in-process libavformat/libavcodec session (or a long-lived helper
process with a seek command) can plausibly do it.** It removes the same ~78 ms
of fixed cost, and unlike MF it can discard preroll frames before scaling or
colour conversion. The remaining cost is:

```text
seek + flush                 ~1–5 ms
preroll, 0–54 frames         ~0–76 ms   (0.9–1.4 ms/frame, decode-only)
scale + JPEG + pipe, 1 frame ~10 ms     (or less if the graph stays warm)
BUI JPEG decode              ~1.85 ms
IPC, if a helper process     ~1–3 ms
                             --------
                             14–96 ms
```

With a typical 30-frame gap that is ~41–62 ms; with the worst 54-frame gap it is
~62–96 ms. **50–80 ms is realistic for typical gaps; the worst full-GOP case may
land at the top of that range or slightly above it, but it is still far below the
current 151–169 ms.** The win comes from keeping a warm decoder session, not from
a pool of CLI processes. It also needs the scaler/JPEG encoder to stay alive;
recreating the filter graph per seek is part of the ~10 ms first-frame bundle
above.

The engineering trade-off is real: `mf-interop.md` is already a code-ready,
measured path with RGB32 640x360 output, while an in-process libav* session
needs new bindings and a decode loop. A helper process with a seek protocol is a
middle ground but adds IPC and serialization. If the goal is the smallest change
that hits 50–80 ms, moving the kill/teardown off the critical path (start the
new FFmpeg before waiting for the old one) saves ~10 ms immediately; the rest
needs a persistent decoder.

### 4.3 Bottom line

- The current cold seek is dominated by ~78 ms of process/init/open/teardown,
  not by JPEG or BUI decode. Removing the process boundary is the single
  biggest win.
- A naive warm MF reader is not automatically faster on cold far seeks: its
  70 ms keyframe seek plus 3.2–3.5 ms/frame preroll gives ~110–240 ms here,
  versus 92–134 ms for FFmpeg's first frame. MF wins when the seek lands on or
  near a keyframe, or when pooled readers/cache avoid the preroll (Rust's 49 ms).
- A persistent in-process FFmpeg session keeps the cheap 0.9–1.4 ms/frame
  decode-only preroll and removes the ~78 ms fixed cost; ~30–80 ms is plausible
  for typical gaps, up to ~95 ms for a full 54-frame GOP, so 50–80 ms is a
  realistic target. A pool of idle `ffmpeg.exe` CLI processes cannot seek and
  does not solve the problem.
- If MF is the path, pair it with keyframe pooling/cache and feed RGB32 directly
  into `BKImBuf`; do not use PPM (2.1 ms decode + 0.35 ms convert per frame vs a
  30 µs memcpy).

## 5. Reproduce

All scratch artifacts are under `.build/` (gitignored).

### Seek matrix

```powershell
cd C:\development\projects\cap\experiments\odin-studio
odin build .build/seek-bench -out:.build/seek-bench.exe -o:speed
.\.build\seek-bench.exe
# -> .build/seek-bench/results.txt, raw.csv
```

Command built by the harness (the `<t>` values are 0.633333, 5.500000,
16.200000, 26.900000, 30.416667, plus 0.000000 and 31.766667 for the extras):

```text
ffmpeg -hide_banner -loglevel error -threads 4 -ss <t> -i <fixture>
  -an -sn -dn -frames:v <N> -vf "fps=60,scale=640:-2"
  -f image2pipe -vcodec mjpeg -q:v 4 -
```

Variants: `-f null -`; `-c:v mjpeg -q:v 4 -f null -`; `-vf fps=60 -f null -`;
`-threads 1|2|0`; `-noaccurate_seek`; `-frames:v 0`.

### Image fixtures and BUI decode

```powershell
ffmpeg -ss 16.2 -i <fixture> -frames:v 1 -vf "fps=60,scale=640:-2" `
  -f image2pipe -vcodec mjpeg -q:v 4 -y .build/img-bench/frame.jpg
ffmpeg -ss 16.2 -i <fixture> -frames:v 1 -vf "fps=60,scale=640:-2" `
  -c:v ppm -f image2 -y .build/img-bench/frame.ppm
ffmpeg -ss 16.2 -i <fixture> -frames:v 1 -vf "fps=60,scale=640:-2" `
  -pix_fmt bgra -f rawvideo -y .build/img-bench/frame.bgra

odin build .build/img-bench -out:.build/img-bench-release.exe -o:speed `
  "-extra-linker-flags:user32.lib gdi32.lib imm32.lib libcpmt.lib /LIBPATH:src/lib bui_core.lib bui_gpu.lib"
odin build .build/img-bench -out:.build/img-bench-debug.exe -debug `
  "-extra-linker-flags:user32.lib gdi32.lib imm32.lib libcpmt.lib /LIBPATH:src/lib bui_core.lib bui_gpu.lib"

.\.build\img-bench-release.exe release
.\.build\img-bench-debug.exe debug
powershell -NoProfile -ExecutionPolicy Bypass -File .build\img-bench\run-all.ps1
```

`run-all.ps1` alternates release/debug six times and prints the median of the
six per-run medians. The per-run results files contain the p95/min/max.

### Teardown

```powershell
odin build .build/kill-bench -out:.build/kill-bench.exe -o:speed
.\.build\kill-bench.exe
```

Spawns an unbounded live stream, waits 120 ms, then times close +
`TerminateProcess` + wait. `TerminateProcess` alone is 0.33–0.80 ms; the wait
after it is 8.9–18.1 ms; close+kill+wait is 9.2–18.8 ms (median 10.3–10.8 ms
across runs). The phase medians do not add because the work overlaps: closing
the pipe wakes the blocked writer, so the process can exit during the close or
during the wait, but the total is consistently ~10 ms.

### App and keyframes

```powershell
.\.build\cap-studio.exe --scrub-benchmark --open "<fixture>" `
  --bench-steps 30 --bench-step-frames 4

ffprobe -v error -select_streams v:0 -show_entries `
  stream=codec_name,width,height,r_frame_rate,nb_frames,duration `
  -of default=noprint_wrappers=1 <fixture>
ffprobe -v error -select_streams v:0 -skip_frame nokey `
  -show_entries frame=pts_time -of csv=p=0 <fixture> > .build/keyframes.txt
```

## 6. Caveats

- One machine, one fixture, laptop power and thermals uncontrolled. The three
  full seek runs disagreed by 10–30 ms on the same case (0.83 s first frame:
  149.5 / 172.1 / 134.3 ms), so use the ranges, not a single number.
- OS file cache was warm. A first-ever open on a cold disk would be slower; the
  27 ms open/probe figure in particular includes the local file system and any
  antivirus filter on this machine.
- The harness spawns from a small console process. The app spawns from a GUI
  process with a worker thread and pays an extra ~10–17 ms; that is measured
  end-to-end in §1.7, not modelled.
- `-f null` uses `wrapped_avframe`; the MJPEG path also converts yuv420p to
  yuvj420p and initialises the encoder. The "encode" delta therefore includes
  pixel-format conversion, which is what the real pipeline pays.
- `-frames:v 0` is not a pure open probe: ffmpeg still reads packets and decodes
  toward the seek target (1.17 MB read at 16.2 s versus 164 KB with no `-ss`).
  It was used only as a cross-check, not as a decomposition term.
- `-noaccurate_seek` outputs the prior keyframe, whose I-frame content and
  64 KiB JPEG are not comparable to the target P-frame. Its first-frame times are
  not a clean "no preroll" lower bound.
- The BUI JPEG decoder is built without SIMD, so 1.85 ms is a scalar baseline.
  A NASM-enabled libjpeg-turbo could be faster; that would make PPM look even
  worse, not better.
- The app's 0.83/0.98 regions start one frame earlier than the harness (1613/1824
  vs 1614/1825). The effect is well under the run-to-run noise.
- The MF numbers in §4.1 are from `docs/mf-interop.md`'s existing probe on the
  same fixture and machine, not re-run for this report. Its 47.8 ms average was
  an earlier alternating-seek run; treat 30–80 ms as the range.
- The app's `seekMs` is request-to-decoded-frame and excludes UI composition;
  Rust's 49 ms includes editor render. The comparison favors Odin on pixel work.
