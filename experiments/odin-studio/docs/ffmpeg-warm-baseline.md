# Warm in-process FFmpeg baseline: scrub seek cost with a persistent libav* decoder

> Alternative investigation. The shipped scrub backend is Media Foundation with
> DXVA (`src/mf/decode.odin`); this probe shows a persistent libav decoder also
> closes most of the gap and stays byte-identical to FFmpeg. Keep it as the
> fallback design if MF/DXVA is unavailable or pixel-exact scrubbing is needed.

Measured 2026-11-26 on the 1080p60 fixture, on the same laptop as
`mf-baseline.md` and `performance.md`. This probe asks a narrower question than
the CLI measurements: if a libav* decoder stays open, how much does a region
seek actually cost, and does the answer remove the need for Media Foundation or
DXVA?

## TL;DR

A persistent libav* decoder **does** close most of the seek gap. With 8 frame
threads and bilinear RGB24 output at 640x360, the five app regions cost
**36-77 ms median** (p95 43-89 ms), including decode from the previous keyframe
and the scale. The current FFmpeg CLI path costs **92-134 ms** to the first
JPEG. Even the warm p95 beats the CLI median at every region. Once a region is
open, a 30 x 4-frame drag is **3.3 ms median / 18.3 ms p95** with zero
re-seeks; only the occasional keyframe/complex-frame step breaks the 16.7 ms
frame budget.

| Path | 0.02 | 0.17 | 0.50 | 0.83 | 0.98 |
|---|---:|---:|---:|---:|---:|
| CLI restart, first JPEG | 92.3 | 104.8 | 95.6 | 134.3 | 102.6 |
| Warm libav, 4 frame threads | 50.9 | 69.9 | 57.0 | 108.3 | 47.6 |
| **Warm libav, 8 frame threads** | **36.3** | **47.3** | **51.6** | **76.8** | **51.3** |

The remaining dominant cost is **not the seek call** (`av_seek_frame` is
0.01 ms). It is decoding from the previous keyframe: a ~21-26 ms keyframe/first
frame floor plus roughly 0.9-1.8 ms per discarded frame, plus 2.3-3.7 ms of
`sws_scale`. The worst region (0.83, 53 discarded frames) is ~77 ms; the seek
itself contributes nothing measurable.

**Recommendation: build the persistent libav* decoder.** MF/DXVA is not
necessary for this 1080p fixture; the measured warm MF source reader is
150-160 ms at 24-31 discards and ~210-250 ms at 54 (extrapolated), while
software libav is 2-3x faster on the same preroll. Keep MF/DXVA as a fallback
for 4K/high-bitrate or low-power targets, not as the primary path.

Correctness is exact: the warm 10.4 s RGB24 frame is **byte-identical** to
`ffmpeg -ss 10.4 ... -pix_fmt rgb24` (ImageMagick RMSE **0**, AE **0**, same
SHA-256), at 640x360, top-left origin, no flip.

## Setup and method

- Windows 11 Home 26200, Intel i7-9750H (6 cores / 12 threads), NVIDIA RTX 2060
  and Intel UHD Graphics 630. Laptop power and thermals uncontrolled; runs were
  sequential and the latter runs were warmer than the first.
- Fixture: `.build/bench-fixture.cap/content/segments/segment-0/display.mp4`,
  29,326,657 bytes, H.264 Main, 1920x1080, yuv420p, 60 fps, 1 s GOP, 1946
  frames, 32.433 s. SAR 1:1, stream time base 1/15360.
- FFmpeg 7.1-full_build (gyan.dev), shared libraries:
  libavformat 61.7.100, libavcodec 61.19.100, libavutil 59.39.100,
  libswscale 8.3.100. MSVC 19.50.35721 x64, `/O2 /MD`.
- The probe is `.build/ffmpeg-warm-probe/probe.c` (gitignored). It opens the
  file with `avformat_open_input`, probes with `avformat_find_stream_info`,
  selects the best video stream, and opens the decoder once. It computes the
  640-wide RGB24 height from the decoded dimensions and sample aspect ratio
  (640x360 here), caches one `SwsContext` and one output buffer, and reuses
  them for every seek.
- A seek is `av_seek_frame(..., AVSEEK_FLAG_BACKWARD)` on the video stream
  time base followed by `avcodec_flush_buffers`, then decode forward from the
  keyframe. The reader keeps the newest frame with PTS <= target and decodes
  one frame past it as look-ahead, so a repeated or next-frame request can be
  served from the current/look-ahead frame. Targets are computed with
  `av_rescale_q` from frame indices and clamped to `[0, duration]`.
- Measurement order alternates forward/reverse over the 8 regions each
  iteration to spread thermal drift. The headline run is 100 iterations per
  region (800 forced seeks), one persistent reader after 12 separate
  open/init reps, then 60-frame decode bursts, 100 sequential frame steps, and
  a 30-request x 4-frame drag after each of the five app-region seeks.
- "First RGB" is request-to-RGB24 in the probe: seek + flush + decode to the
  target + look-ahead confirmation + `sws_scale`. "Target ready" excludes the
  look-ahead and scale, and is the earliest a UI could render. The app still
  adds its worker handoff and compositor on top; the Odin benchmark also
  measures to decoded frame, not to present.
- Every FFmpeg return value is checked. All frames, packets, the scaler, the
  codec context, the format context, and the RGB buffer are freed. EOS is
  handled and seeks are clamped to the file duration; the last region (frame
  1824, drag to 1940) does not crash. All 800 seeks and 150 drag requests
  selected the requested frame (0 mismatches).

## Open/init

Median of 12 warm opens (ms):

| Stage | min | median | p95 | max |
|---|---:|---:|---:|---:|
| `avformat_open_input` | 0.52 | 0.57 | 1.12 | 1.71 |
| `avformat_find_stream_info` | 12.20 | 12.59 | 13.02 | 13.08 |
| codec open (`avcodec_open2`) | 1.74 | 1.94 | 2.29 | 2.45 |
| `sws_getCachedContext` | 0.42 | 0.45 | 0.57 | 0.62 |
| **open + init total** | **15.06** | **15.48** | **16.63** | **17.49** |
| close | 1.80 | 2.15 | 2.42 | 2.46 |

The first open took 17.49 ms. This is the entire fixed cost a persistent
decoder pays per file; it is paid once, not per seek. The CLI pays a 30.2 ms
process spawn plus roughly this open/probe cost plus ~2 ms of teardown on every
restart. Removing ~46 ms of fixed cost is the first and largest win.

The earlier decomposition's ~78 ms fixed estimate also bundled CLI filter-graph
setup, JPEG/pipe setup, and the app's 10-17 ms restart/worker work. The pure
libav open here is 15.5 ms and close 2.2 ms, so the observed 44-58 ms region
savings are consistent: the process spawn is gone, the libav open is cheaper
than the CLI's open-plus-pipeline stage, and the JPEG/pipe round trip is gone.
The exact split matters less than the result: no per-seek process or input
probe remains.

`find_stream_info` is 81% of the open. It is unavoidable for correct stream
selection, but it is per file, not per scrub.

## Seek + first RGB

Headline configuration: 8 frame threads (`FF_THREAD_FRAME`), bilinear sws,
100 iterations per region. All times are ms.

| Region | Frame | Keyframe | Preroll | Target ready med | First RGB med | p95 | Min | Max |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| 10.000 s keyframe | 600 | 10.000 | 0 | 26.20 | **28.95** | 38.67 | 21.85 | 41.37 |
| 10.400 s +24 | 624 | 10.000 | 24 | 44.08 | **47.88** | 60.90 | 39.72 | 64.07 |
| 0.500 s +30 | 30 | 0.000 | 30 | 31.39 | **35.34** | 41.62 | 28.96 | 46.16 |
| 0.02 / 0.633 s | 38 | 0.000 | 38 | 32.02 | **36.28** | 43.13 | 32.97 | 58.08 |
| 0.17 / 5.500 s | 330 | 5.000 | 30 | 43.14 | **47.30** | 55.52 | 42.21 | 64.67 |
| 0.50 / 16.200 s | 972 | 16.000 | 12 | 47.09 | **51.64** | 63.72 | 36.52 | 73.18 |
| 0.83 / 26.883 s | 1613 | 26.000 | 53 | 72.89 | **76.84** | 89.38 | 68.78 | 121.30 |
| 0.98 / 30.400 s | 1824 | 30.000 | 24 | 48.08 | **51.30** | 60.44 | 33.69 | 69.08 |

The five app fractions use the app's actual start frames (38/330/972/1613/1824)
from `mf-baseline.md`. The 0.98 row is 30.400 s, not 98% of 32.433 s (31.78 s),
because the app reserves 120 frames for the drag.

The decoder's frame-thread pipeline means the keyframe case is not ~1 ms:
decoding the 10.0 s I-frame and filling the 8-thread pipeline costs ~21 ms
before the first frame is output. That ~26 ms target-ready floor is the single
biggest fixed cost left in the warm path. The extra 24 frames (0.4 s) to 10.4 s
add ~19 ms on top of it, so the fixed floor and the preroll are comparable
terms even at a modest GOP offset.

### Where the time goes

Medians of the independently timed stages (they do not sum exactly because
each is a median over different iterations):

| Region | `av_seek_frame` | flush | decode incl. keyframe | look-ahead confirm | `sws_scale` | First RGB |
|---|---:|---:|---:|---:|---:|---:|
| 10.000 s | 0.010 | 4.01 | 21.47 | 0.11 | 2.54 | 28.95 |
| 10.400 s | 0.010 | 0.45 | 43.51 | 0.12 | 2.76 | 47.88 |
| 0.500 s | 0.011 | 5.02 | 26.61 | 0.37 | 3.46 | 35.34 |
| 0.633 s | 0.011 | 0.57 | 31.09 | 0.22 | 3.70 | 36.28 |
| 5.500 s | 0.010 | 3.10 | 40.41 | 0.55 | 3.04 | 47.30 |
| 16.200 s | 0.010 | 11.41 | 33.17 | 2.17 | 2.66 | 51.64 |
| 26.883 s | 0.010 | 2.73 | 70.32 | 0.50 | 2.87 | 76.84 |
| 30.400 s | 0.011 | 10.30 | 32.58 | 0.25 | 2.95 | 51.30 |

- **Seek: 0.01 ms.** The MP4 index is already in memory; this is effectively
  free. It is not the problem.
- **Decode from the keyframe: 21-70 ms.** This is 63-92% of every region. At
  0.83 it is 53 discarded frames plus the keyframe; at 10.4 it is 24. The
  per-frame cost varies with content (see below).
- **Flush: 0.1-11 ms.** `avcodec_flush_buffers` joins/drains the frame-thread
  workers. It is larger when the benchmark seeks again immediately after a
  decode; an idle reader would probably flush faster. Treat 11 ms as a
  conservative upper end, not a constant.
- **Scale: 2.5-3.7 ms.** `sws_scale` yuv420p -> RGB24 at 640x360, bilinear.
  This is single-threaded and is the second-largest per-frame term.
- **Look-ahead: 0.1-2.2 ms.** The one-frame look-ahead is usually already
  decoded by the frame-thread pipeline. At 16.2 s it is 2.2 ms, which is why
  the first RGB is ~4.5 ms above target-ready there.

### Thread count and scaler

The 4-thread configuration is the closest match to the current CLI's
`-threads 4`. It is still a large win, but 8 frame threads is materially
better on preroll-heavy regions:

| Region | 4t median | 4t p95 | 8t median | 8t p95 |
|---|---:|---:|---:|---:|
| 0.02 / 0.633 s | 50.85 | 59.38 | **36.28** | 43.13 |
| 0.17 / 5.500 s | 69.86 | 80.55 | **47.30** | 55.52 |
| 0.50 / 16.200 s | 56.97 | 66.94 | **51.64** | 63.72 |
| 0.83 / 26.883 s | 108.27 | 126.18 | **76.84** | 89.38 |
| 0.98 / 30.400 s | **47.57** | **58.09** | 51.30 | 60.44 |
| 10.400 s | 66.92 | 77.19 | **47.88** | 60.90 |
| 10.000 s | 31.39 | 38.09 | **28.95** | 38.67 |
| 0.500 s | 45.75 | 53.65 | **35.34** | 41.62 |

8 threads is faster on 7 of 8 regions. The exception is 0.98, where
`avcodec_flush_buffers` measured 10.3 ms median; more workers can mean more
state to drain. The net is still strongly positive (the median of the five
region medians drops from 57.0 to 51.3 ms, and the worst region from 108 to
77 ms).

Threading and scaler sensitivity (40 iterations for the variant rows, except
the 4t/8t 100-iteration rows; seek medians only):

| Config | 10.400 | 0.500 | 0.833 | 0.980 | Note |
|---|---:|---:|---:|---:|---|
| 4t frame, bilinear (100) | 66.9 | 45.8 | 108.3 | 47.6 | CLI-like threads |
| 4t slice, bilinear | 92.1 | 58.1 | 173.3 | 58.0 | Slice threading is slower |
| 1t, bilinear | 98.6 | 62.5 | 163.3 | 54.3 | No overlap, worst |
| **8t frame, bilinear (100)** | **47.9** | **35.3** | **76.8** | **51.3** | Best overall |
| auto (13t), bilinear | 54.1 | 41.4 | 80.3 | 55.2 | Oversubscribed, worse than 8 |
| 8t frame, fast bilinear | 49.5 | 35.7 | 82.5 | 51.9 | Scale 0.53 ms, but quality loss |
| 8t, skip-loop + fast decode | 47.7 | 29.9 | 79.4 | 51.7 | No clear win on this fixture |

Frame threading is essential: slice threading and 1 thread lose up to ~96 ms
on the heaviest 24-53-frame prerolls and are never faster. 8 frame threads is
the best point on this 6c/12t CPU; FFmpeg's auto choice (13) is worse because
the extra workers contend. Leave headroom for the UI/compositor on a production
machine; 6-8 is the sensible range to tune.

Bilinear is the right default. `SWS_FAST_BILINEAR` cuts scale from ~2.3 ms to
~0.53 ms, but the 10.4 s frame differs from the CLI reference by RMSE 4561
(0.0696 normalised, PSNR 23.1 dB) and 61,845 of 230,400 pixels. That is visible
and not suitable for a paused/preview frame. It is a reasonable drag-only
fallback if the last 1-2 ms matter, followed by a bilinear frame on release.

Skipping the H.264 deblocking filter and setting `AV_CODEC_FLAG2_FAST` did not
give a consistent improvement: 5 ms better at 0.5 s, no change at 10.4/0.98,
and 2.6 ms worse at 0.83, with RMSE 71 (0.0011, PSNR 59.3 dB). The quality loss
is small, but the speedup is inside run-to-run noise on this fixture, so it is
not part of the recommendation.

## Per-frame costs

The sequential test seeks to 10.4 s, then decodes 100 frames one at a time
with the one-frame look-ahead and scales each frame (8t, bilinear):

| Metric | median | p95 | min | max |
|---|---:|---:|---:|---:|
| decode next frame (call time) | 0.04 | 0.11 | 0.02 | 7.99 |
| `sws_scale` next frame | 2.08 | 2.86 | 1.93 | 5.09 |
| **decode + scale per displayed frame** | **2.13** | **3.42** | **1.95** | **10.09** |
| scale-only, cached frame | 2.28 | 3.54 | 1.92 | 3.78 |
| same-frame request + scale | 2.49 | 4.66 | 1.98 | 4.88 |

The 0.04 ms "decode next frame" call time is not the decode throughput: with
frame threading, worker threads decode ahead while the caller scales the
previous frame. The honest throughput number is the 60-frame burst after a warm
seek, measured across regions:

| Region | Decode burst, ms/frame |
|---|---:|
| 10.000 s | 1.04 |
| 10.400 s | 1.28 |
| 0.500 s | 1.11 |
| 0.633 s | 1.06 |
| 5.500 s | 1.69 |
| 16.200 s | 1.77 |
| 26.883 s | 0.86 |
| 30.400 s | 0.95 |

So the real software decode cost is **0.86-1.77 ms per 1080p frame**,
content-dependent; the 16.2 s content is the most expensive, the 26.9 s content
the cheapest. Scaling adds **2.3-3.7 ms** per displayed frame. In the drag path
(4 frames decoded, 1 scaled) that combines to the 3.3 ms median below because
the four decodes overlap in the worker pool.

The effective per-frame cost during preroll (decode time / discarded frames)
is higher for short gaps because the keyframe/pipeline fill is amortized over
fewer frames: ~2.76 ms/frame at 16.2 s with 12 discards, ~1.81 at 10.4 s with
24, ~1.33 at 26.9 s with 53, ~0.89 at 0.5 s with 30. That is expected; use the
burst table for steady-state throughput.

## Drag: 30 requests x 4 frames after each region seek

Each row: forced seek to the region start, then 30 requests stepping 4 frames,
each request served by forward decode (no re-seek) plus one-frame look-ahead
and a bilinear RGB conversion. All 150 requests stayed in the same region and
issued **0 re-seeks**.

| Region | Start frame | Median | p95 | Min | Max | Mean |
|---|---:|---:|---:|---:|---:|---:|
| 0.02 / 0.633 s | 38 | 3.80 | 18.49 | 2.27 | 21.39 | 6.31 |
| 0.17 / 5.500 s | 330 | 3.37 | 15.90 | 2.55 | 23.30 | 4.88 |
| 0.50 / 16.200 s | 972 | 3.57 | 11.30 | 2.63 | 20.20 | 5.10 |
| 0.83 / 26.883 s | 1613 | 3.13 | 14.37 | 2.58 | 24.27 | 4.80 |
| 0.98 / 30.400 s | 1824 | 2.97 | 8.07 | 2.64 | 19.75 | 3.94 |
| **All regions** | | **3.29** | **18.31** | **2.27** | **24.27** | **5.01** |

The median is comfortably inside a 60 Hz frame (16.7 ms). The p95 is slightly
outside it. The spikes are not caused by seeks (there are none); they line up
with keyframe crossings and occasional complex frames/scheduler hiccups. A
production reader with the current app's 8-frame prefetch, or a small prefetch
thread, should hide most of that tail. The 1-frame look-ahead specified here is
enough for same/next-frame requests but not for a 4-frame drag step, which
must decode four new frames on demand.

The initial forced seek before each drag costs the same as the seek table:
median 36.4 ms over the five starts (33.3-77.1 ms). That cost is paid once per
region, not per drag step.

## Correctness

The probe wrote the 10.4 s frame (frame 624, PTS 10.400000 s) as binary PPM
(P6, 640x360, RGB24, rows top to bottom, origin top-left). The reference was:

```powershell
ffmpeg -hide_banner -loglevel error -y -ss 10.4 -i "<fixture>" `
  -frames:v 1 -vf "scale=640:360:flags=bilinear" -pix_fmt rgb24 `
  -f image2 .\cli-10.4.ppm
magick compare -metric RMSE .\warm-t8-10.4.ppm .\cli-10.4.ppm null:
magick compare -metric AE   .\warm-t8-10.4.ppm .\cli-10.4.ppm null:
```

| Check | Result |
|---|---|
| RMSE (ImageMagick, Q16) | **0 (0)** |
| Absolute error (AE) | **0 of 230,400 pixels** |
| SHA-256 | identical: `4A80431CD22F70106D348191E603B77F153F8CEFFD88DAD619E12FB9BBF9A021` |
| PPM size | both 691,215 bytes |
| Geometry / depth | 640x360, 8-bit sRGB |
| Orientation | top-left origin, no vertical flip or channel swap |

A vertically flipped or BGR-ordered output could not be pixel-identical, so the
zero RMSE also establishes the orientation. The `--sws fast` variant gives
RMSE 4561 (0.0696), PSNR 23.1 dB, AE 61,845; the skip-loop variant gives RMSE
71 (0.0011), PSNR 59.3 dB, AE 7,995. Those are the quality costs of the
optional speed modes above.

Every one of the 800 forced seeks and 150 drag requests was checked against
the requested frame index; there were **0 mismatches**. The probe also handles
EOF, the 0.98 drag ending at frame 1940, and seeks clamped to the file
duration without crashing.

## Comparison with the CLI and with Media Foundation

CLI figures are from `mf-baseline.md`: first JPEG at the five regions, with the
min-max over nine runs in parentheses. The CLI's 24-frame stream walls were
157-185 ms. Those runs used `-threads 4`, accurate input seek, `scale=640:-2`,
MJPEG q4, and a pipe.

| Region | CLI first JPEG | Warm 4t | Warm 8t | 8t vs CLI |
|---|---:|---:|---:|---:|
| 0.02 / 0.633 s | 92.3 (86.2-124.9) | 50.9 | **36.3** | -61% |
| 0.17 / 5.500 s | 104.8 (102.2-117.3) | 69.9 | **47.3** | -55% |
| 0.50 / 16.200 s | 95.6 (89.9-101.5) | 57.0 | **51.6** | -46% |
| 0.83 / 26.883 s | 134.3 (127.7-212.0) | 108.3 | **76.8** | -43% |
| 0.98 / 30.400 s | 102.6 (94.2-157.1) | 47.6 | **51.3** | -50% |
| 10.400 s | within the 92-134 range | 66.9 | **47.9** | |
| 0.500 s | within the 92-134 range | 45.8 | **35.3** | |
| 10.000 s keyframe | 74.7 at 0.0 s (no seek) | 31.4 | **29.0** | |

The 0.0 s CLI row is 74.7 ms for a fresh process that does not seek; subtracting
the ~30 ms spawn and ~15 ms open leaves ~30 ms for the first frame, which is
the same keyframe/first-frame floor the warm probe sees. That cross-check is
why the 29 ms warm keyframe result is believable rather than a missing stage.

The CLI's 157-185 ms 24-frame stream wall is not directly comparable to the
seek table: it includes the ~46 ms fixed cost plus 24 JPEG encodes and pipe
writes. The warm path removes the fixed cost and the JPEG round trip; its
marginal cost is ~2.1 ms per displayed frame once the first frame is ready
(sequential test below), so a 24-frame display would be roughly 36-77 ms +
23 x 2.1 ms = 84-125 ms. This probe times 4-frame drag steps rather than a
24-frame pipe, so treat that as an estimate.

The warm p95 is also below the CLI median everywhere: 43.1 vs 92.3, 55.5 vs
104.8, 63.7 vs 95.6, 89.4 vs 134.3, 60.4 vs 102.6. This is not a marginal
tuning difference; removing the process and open costs changes the class of
the seek.

Against the warm MF source reader from `mf-baseline.md`:

| Preroll | MF warm | Warm libav 8t |
|---|---:|---:|
| keyframe / few discards | 30-80 | 29-36 |
| 24-31 discards | 150-160 | 47-51 |
| ~54 discards | ~210-250 | 77 |

MF's per-sample cost is 3.2-3.5 ms; libav's is 0.86-1.77 ms, and MF's seek does
not remove the same fixed cost. The warm libav decoder matches MF at keyframes
and beats it by roughly 3x once any preroll is involved. The MF numbers come
from a different probe with its own source-reader setup; compare the preroll
trend rather than individual milliseconds. Rust's 49 ms median region
seek is matched or beaten at 0.02 (36), 0.17 (47), and roughly matched at 0.50
(52) and 0.98 (51); only 0.83 (77) remains above it. Rust's number is also an
architectural result (pooled readers plus a frame cache), not a raw seek.

## Recommendation

**Yes, an in-process libav* decoder is the right way to close the seek gap on
this codebase and fixture.** It removes ~46 ms of fixed CLI cost and turns a
region seek into a 36-77 ms operation (p95 43-89 ms) at the five app regions,
with exact pixels and no process lifecycle. All five medians are inside or
below the 50-80 ms target; the worst region is at the top of the range, and its
p95 is 89 ms.

**MF/DXVA is not necessary for 1080p.** The measured MF reader is slower than
software libav once preroll is involved (150-160 vs 47-51 ms at 24-31 frames),
and it does not solve the keyframe floor better than libav (30-80 vs 29-36 ms).
DXVA would mainly attack the ~21 ms I-frame decode and the 0.86-1.77 ms/frame,
potentially taking the 53-frame region to ~40-50 ms, but it adds device
initialization, surface-pool management, and a GPU->CPU readback before the
same swscale. Build the software path first; keep DXVA as a fallback for 4K,
10-bit, high-bitrate, or low-power modes, and measure it against this baseline
before committing to it.

Implementation notes from the data:

- Use **8 frame threads** on a 6c/12t machine (tune 6-8 on the target); FFmpeg
  auto chose 13 and was worse. Do not use slice threading for this workload.
- Keep **bilinear** sws for visible frames; it is pixel-identical to the CLI.
  Fast bilinear is a drag-only option at a real quality cost.
- Keep the one-frame look-ahead for same/next-frame requests, but add a small
  prefetch (the existing app uses 8 frames) or a worker thread to hide the
  4-frame drag tail; the current p95 is 18.3 ms against a 16.7 ms frame.
- The keyframe/first-frame floor (~21-26 ms) is now the dominant fixed term.
  If the product needs sub-50 ms at the 53-frame region, a decoded-keyframe or
  region cache is a cheaper next step than MF/DXVA.

## Caveats

- One laptop, one fixture, uncontrolled power and thermals. The 100-iteration
  medians drifted upward as the machine warmed; the 8t run was later (warmer)
  than the 4t run and still won on 7 of 8 regions, but cross-config differences
  of a few ms are not controlled measurements. The min column is closer to a
  cool-machine result; the median/p95 reflect sustained scrubbing.
- The probe measures decode + convert only. The app adds worker handoff, UI
  composition, and present; the Odin benchmark's existing region number is
  also decode-side, so the comparison is like-for-like, but absolute
  request-to-render latency will be a few ms higher.
- The CLI first-JPEG numbers include MJPEG encoding, the pipe, and (in the app)
  a 1.85 ms BUI decode. The warm probe ends at RGB24 and avoids the JPEG round
  trip, so part of its advantage is the removed codec/pipe stage, not only the
  process/open cost. Both paths scale to 640 wide.
- FFmpeg 7.1 gyan shared build and MSVC 19.50 `/MD`. A static, LGPL, or newer
  build may differ in thread defaults and swscale paths; the 8-thread tuning
  should be rechecked on the shipping build.
- OS file cache was warm. Cold disk I/O and antivirus scanning would add to
  the open and the first seek.
- The benchmark seeks immediately after each decode, so the measured
  `avcodec_flush_buffers` (0.1-11 ms) includes draining a busy frame-thread
  pipeline. An idle reader will likely flush faster; this is conservative.
- The fixture is 1080p60 H.264 Main, 8-bit 4:2:0, 1 s GOP, screen content. The
  results do not directly transfer to 4K, 10-bit, long-GOP, or high-motion
  camera footage. The 0.83 region is the stress case at 53 discarded frames.
- The fixture is CFR, so frame index -> PTS uses `avg_frame_rate` and
  `av_rescale_q`; a VFR source would need PTS-based requests or the container
  index.
- The drag test steps forward. Backward drag steps hit the seek path and cost
  the region-seek number again; only forward targets within the same region
  are served by decode-from-current.
- The drag test uses one-frame look-ahead, not the app's 8-frame prefetch, so
  its p95 is a worst case for on-demand decoding. The 4-frame step decodes 4
  new frames per request by design.
- The 0.500 s case is not in the CLI region table; its CLI comparison is the
  stated 92-134 ms range, not a measured row.

## Reproduce

Build (from a normal PowerShell prompt):

```powershell
cd C:\development\projects\cap\experiments\odin-studio\.build\ffmpeg-warm-probe
cmd /c .\build.cmd
```

`build.cmd` calls the VS 18 BuildTools `vcvars64.bat` and then:

```text
cl /nologo /O2 /MD /W4 /Fe:ffmpeg-warm-probe.exe probe.c ^
  /I"C:\development\projects\cap\target\ffmpeg\include" ^
  /link /LIBPATH:"C:\development\projects\cap\target\ffmpeg\lib" ^
  avformat.lib avcodec.lib avutil.lib swscale.lib
```

`build.cmd` hardcodes the VS 18 BuildTools path on this machine; replace it
with the `vswhere` result if building elsewhere.

The VS installation was resolved with:

```powershell
& "C:\Program Files (x86)\Microsoft Visual Studio\Installer\vswhere.exe" `
  -latest -products * `
  -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 `
  -property installationPath
# C:\Program Files (x86)\Microsoft Visual Studio\18\BuildTools
```

Run the headline configuration:

```powershell
$env:PATH = "C:\development\projects\cap\target\ffmpeg\bin;$env:PATH"
$fixture = "C:\development\projects\cap\experiments\odin-studio\.build\bench-fixture.cap\content\segments\segment-0\display.mp4"
.\ffmpeg-warm-probe.exe $fixture `
  --iters 100 --drag-steps 30 --drag-stride 4 `
  --threads 8 --thread-type frame --sws bilinear `
  --csv .\ffmpeg-warm-probe-t8.csv `
  --raw .\ffmpeg-warm-probe-t8-raw.csv `
  --ppm .\warm-t8-10.4.ppm
```

The 4-thread/CLI-like run is the same command with `--threads 4`. The variants
in the tuning table add `--thread-type slice`, `--threads 1`, `--threads 0`
(auto), `--sws fast`, or `--skip-loop --fast-decode`, and can use
`--iters 40 --drag-steps 10` for a quicker pass.

Reference and correctness check:

```powershell
ffmpeg -hide_banner -loglevel error -y -ss 10.4 -i $fixture `
  -frames:v 1 -vf "scale=640:360:flags=bilinear" -pix_fmt rgb24 `
  -f image2 .\cli-10.4.ppm

magick compare -metric RMSE .\warm-t8-10.4.ppm .\cli-10.4.ppm null:
magick compare -metric AE   .\warm-t8-10.4.ppm .\cli-10.4.ppm null:
Get-FileHash .\warm-t8-10.4.ppm, .\cli-10.4.ppm -Algorithm SHA256
```

Artifacts left by the run (all under the gitignored `.build/ffmpeg-warm-probe/`):

- `probe.c`, `build.cmd`, `ffmpeg-warm-probe.exe`
- `ffmpeg-warm-probe-t8.csv`, `ffmpeg-warm-probe-t8-raw.csv` (headline, 8t)
- `ffmpeg-warm-probe.csv`, `ffmpeg-warm-probe-raw.csv` (4t)
- `variant-slice4.csv`, `variant-t1.csv`, `variant-t8.csv`, `variant-auto.csv`,
  `variant-fastsws.csv`, `variant-t6-fast.csv`, `variant-t8-fast.csv`,
  `variant-t8-skiploop.csv`
- `warm-t8-10.4.ppm`, `warm-10.4.ppm`, `warm-fast-10.4.ppm`,
  `warm-t8fast-10.4.ppm`, `warm-skiploop-10.4.ppm`, `cli-10.4.ppm`
