# Performance probes

This file is the only place frozen scrub, player and export measurements live;
other docs link here and describe behaviour instead. The historical tables below
are initial relative measurements from the Rust comparison; the reproducible
regression loop is `scripts/bench.ps1` with the committed baselines. They
compare the current Odin Studio pipeline with the Rust editor on one machine and
one fixture. Treat the historical numbers as a starting point for profiling, not
as a language comparison.

## Benchmark loop

`scripts/bench.ps1` is the reproducible loop: it asks
`cap-studio-headless --check-bench` for the row's target, runner, args and source,
runs a discarded warmup pass, then runs the case `-Repeat` times, appends each
pass to `.build/bench/results.jsonl`, and reports the median/min/max and the
delta from the selected baseline. Comparison is on by default and fails on a
regression; `-NoBaseline` is a measurement-only probe. `-Save` merges the
selected cases into the baseline (machine, git revision, fixture SHA-256, build
mode, env set, args, backend and tolerance), preserving unrelated cases.
`-Baseline <path>` and `-SaveTo <path>` support an ad-hoc A/B baseline under
`.build/bench/` without touching the committed files.

`-Scale default` uses `benchmarks/baseline-default.json` and the cheap rows a
plain `check.ps1` runs (30-step scrub, 3 s playback). `-Scale perf`
uses `benchmarks/baseline.json` and the acceptance rows (60-step scrub, 60 s
playback). For `scrub` the default target is the BUI-free
`cap-studio-bench.exe`. `-Target suite` runs the app row as a separate
`scrub/app` case, so save its own baseline or use `-NoBaseline`. Every suite run
writes `results.json` next to `summary.txt`, so a single case can be compared
without a second benchmark.
The comparison itself lives in `src/bench_report`, not in PowerShell; its metric
table is printed by `cap-studio-headless --list-metrics`.
The `scrub-perf` row passes `--bench-pace-ms 8` (120 Hz) explicitly; the CLI
default with no flag is 0 (unpaced).

The tables below were measured before the generated fixtures existed; they use
a 32.433 s real capture kept outside the repo and are not reproducible from a
clean checkout. Use them for the pipeline comparison and the caveats, and use
`bench.ps1` for regression decisions. Any number quoted from a run should name
the fixture and build mode.

## Environment and fixture

- Windows 11 Home 26200, Intel i7-9750H (6 cores / 12 threads), NVIDIA RTX 2060
  and Intel UHD Graphics 630, laptop power and thermals uncontrolled.
- Fixture: a 32.433 s, 1920x1080, 60 fps H.264 capture from `Videos/Cap Odin`,
  stripped to video only. Frame count: 1946.
- Odin performance runs use `build.ps1 -Release -NoRun` (`-o:speed`); earlier
  probes used the default debug/minimal build. Rust examples are release builds.
- At least two runs per case, interleaved in one session. The export table is one
  fresh-process run per pipeline.

## Scrub / drag

Rust runs `apps/desktop-gpui/examples/scrub-benchmark` at its fixed 1248x702
preview and measures request-to-rendered-frame. Odin runs
`--scrub-benchmark` at the 1280x720 preview cap and measures
request-to-decoded-frame; it does **not** include UI composition. The editor
itself decodes at the drawn preview box width (about 742 px in the default
1180x760 window), so the benchmark is the worst case. The comparison therefore
favors Odin on pixel work and favors Rust on what is actually measured.

| Path | Drag median | Drag p95 | Region seek |
|---|---:|---:|---:|
| MF + D3D11 texture, bench (156 req) | 5.00 ms | 6.68 ms | 36.7 first / 75.2 max |
| MF + D3D11 texture, app (306 req) | 5.17 ms | 7.86 ms | 69.4 first / 76.0 max |
| Media Foundation + D3D11 (pre-texture) | 5.4–6.2 ms | 7.9–11.0 ms | 24–108 ms (first cold 108) |
| FFmpeg `image2pipe` (diagnostic) | 32.0–32.1 ms | 35.9–36.2 ms | 166–243 ms |
| Rust | 11.2 ms | 20.9 ms | 40–88 ms (median 49 ms) |
| Work per frame (pre-texture) | 1280x720 ARGB readback, raw cache, direct imbuf | 1248x702 RGBA, editor render |
| CPU per 150 frames | not measured | 1.5–1.9 s |

The historical rows issue 156 requests (30 steps across five regions) on the
30 s fixture; the `scrub-perf` acceptance row uses 60 steps (306 requests). Both
the app row and the BUI-free `cap-studio-bench` target time request →
`scrub.take`; with the texture path the overlay draw is outside that interval.
`build.ps1 -Bench` builds the target in about 5 s. With Media Foundation it
creates one reader and reuses it for all 150 drag steps; each request writes only
the requested frame into a cached texture, so a GOP preroll no longer copies
every intermediate frame.

The first MF far seek after warmup measured 108 ms while the DXVA decoder
initializes; the remaining region seeks measured 24–70 ms. Before the texture
path, steady-state drag work was dominated by the 1280x720 ARGB readback; that
is why the direct `BK_imbuf_from_argb` path roughly halved the drag median
against the PPM round trip. The texture path removes the readback: the scrub
frame is decoded into a cached BGRA8 texture and the overlay samples it. The
FFmpeg diagnostic path is not part of the app; treat the first cold seek
separately from steady-state scrubbing.

Historical: an earlier run at the older 640x360 scrub width measured 3.4 ms
median and 4.8 ms p95 drag (306 requests, zero misses); that path is superseded
by the 1280x720 preview cap above. Raising the scrub frame to the preview cap
cost more per frame while the old readback dominated, but it stayed under the
60 Hz request interval while the editor holds the previous frame. Scrub frames
are now sized to the drawn preview box, so the common window decodes narrower
than the benchmark. `CAP_PREVIEW_WIDTH` overrides the width cap for
measurement; the Preview quality setting scales playback decode from the source
(quarter/half/full), the drawn pane caps it and re-targets it after a
quarter-width resize, while scrub stays at the 720p cap.

### Drag preview cadence

The scrub preview used to demand that a decoded frame's frame number match the
current pointer target exactly. When a seek took longer than one pointer step,
every in-flight frame was superseded before it could be shown, so the preview
froze until the drag stopped. The MF worker now delivers superseded decodes too,
and the editor displays the newest decoded frame even if the pointer has moved
on. Measured in the real window with the GPU raster and a synthetic sweep over
the 32 s fixture:

| Drag | Pointer steps | Decodes shown | Preview updates | UI render per frame |
|---|---:|---:|---:|---:|
| Medium (8-frame steps) | 200 over 3.1 s | 164 | ~53/s | 0.9 ms |
| Fast seek-bound (36-frame steps) | 60 over 0.93 s | 14 | ~15/s | 0.9 ms |

The harness `shot` row now reports `drag_latency_median_ms`,
`drag_latency_p95_ms` and `drag_updates_per_s` from request to exact frame in the
windowless UI loop, so a frozen preview fails without opening a window. The
table above remains the real-window cadence measurement and is not comparable to
the harness row.

The fast row is decode-bound: each 1 s GOP seek plus 36-frame preroll costs
about 66 ms. The exact-frame overlay is a custom node drawn through a streaming
texture (`BUI_raster_image` with `stream` set), so a drag frame updates one
texture in place instead of adding a 1280x720 entry to the 2048x2048 image atlas
(which reset every few frames) and does not trigger a whole-window relayout via
`BK_node_set_imbuf`. The filmstrip is only the drag-start placeholder; exact
frames are never alternated with it on the same node.

### Media Foundation reader

The default backend is one warm `IMFSourceReader` per source:

- a D3D11 device and `IMFDXGIDeviceManager` enable DXVA hardware decode;
- output is `MFVideoFormat_RGB32` at the requested preview width, up to
  1280x720, scaled and converted by the video processor. The sample is a
  **single-slice** `B8G8R8X8_UNORM` texture with
  `RENDER_TARGET | SHADER_RESOURCE`, not an NV12 DPB array; an NV12-output
  reader variant was also measured and its NV12 texture has no `SHADER_RESOURCE`,
  so it cannot be sampled directly;
- the player (`read_next_into` / `read_frame_into`) runs `VideoProcessorBlt`
  from that sample into a caller-owned BGRA8 slot texture on the same device and
  samples it through BUI. No staging texture, `Map` or ARGB pack runs on the
  playback path. `create_output_texture` uses `{RENDER_TARGET,
  SHADER_RESOURCE}`; an output view needs the render-target bind flag;
- the exact-frame scrub path (`read_frame_into`) decodes the requested sample
  into a cached BGRA8 texture on the same device; the overlay draws that texture
  through `BUI_PIXMAP_TEXTURE`. There is no staging texture, `Map` or ARGB pack
  on the scrub path. A non-DXGI sample is treated as unsupported;
- a one-sample held/pending pair keeps the next frame decoded, so repeated and
  one-frame-forward requests do no extra read; a target read writes only the
  requested frame, and `src/scrub` caches textures by source and decoded frame.
  `--decode-test` may read a texture back with `output_texture_argb` as a
  diagnostic probe; the overlay never does;
- `SetCurrentPosition` seeks to the keyframe at/before the target; frames up to
  the target are decoded but not packed. Requests within 20 frames of the current
  position decode forward instead of seeking;
- any backward request seeks straight to the target and decodes
  keyframe..target. There is no retention window: it was removed with the
  proxy pivot (plan §4.7) in favour of an all-intra mezzanine proxy, one
  decode per position. The proxy landed in slice 4.7.2: preview/scrub
  decode only `<source>.proxy.mp4` (all-intra, GOP=1; the `proxy_gpu`
  transcode is ffprobe-verified every-frame-keyframe), sized by
  `preview_policy.proxy_width` from static timeline zoom (cap 2560x1440)
  at 0.25 bits/pixel/frame (2–120 Mbit/s). With a Ready proxy the scrub
  cache is the only frame store and backward steps never re-decode from a
  keyframe. Measured after the landing (fixture sidecars are x264 crf18
  at native res, so these bound the decode side, not product proxy
  quality): the `scrub` bench drag_p95 median is ~1.0 ms with
  `scrub_misses=0`; `shot/app` cpu_s is −59% and drag_p95 −50% vs the
  pre-proxy baseline. On `scrub-capture-paced` (1080p60 proxy decoded at
  1280x720, GTX 1050 Ti): jump_p95 ≈ 9 ms, back_small_p95 ≈ 20–22 ms —
  above one 60 fps interval (16.7 ms) but 8.4× under the pre-proxy
  174 ms. The residual is MF seek-flush cost when requests arrive at
  8 ms pace (seek ≈5.5 ms pipelined vs ≈1.7 ms after idle; decode
  ≈4 ms at 720p) — a platform limit on this adapter, so the paced gate
  is 25 ms (`ScrubPacedP95Ms`) with misses gated at 0. The scrub cases
  are re-baselined on proxy fixture identity (scrub and paced, at both
  default and perf scales). The scrub reader
  requests NV12 by default (`CAP_SCRUB_NV12=0` selects ARGB32) and
  VideoProcessor-converts to BGRA on serve. The measurements below
  predate the pivot and describe the removed retention path; keep them
  as history, not current behaviour. Product-proxy picture quality (plan §4.8,
  GTX 1050 Ti, testsrc2 1080p60 → 1280x720): the SinkWriter honors the
  0.25 bits/pixel/frame `AVG_BITRATE` exactly (13.840 vs 13.824 Mbps), but
  all-intra PSNR vs the source is 35.1 dB against a 49.2 dB x264-crf18
  ceiling at the same resolution. The gap is rate- and mode-insensitive
  (2x bitrate +0.16 dB; quality-based rate control +0.14 dB for +62% bytes
  while escaping the `AVG_BITRATE` ceiling, so it was reverted;
  PeakConstrainedVBR is a no-op on this encoder), and encoder-only isolation
  puts it on the MF hardware encoder's all-intra ceiling (~34.9 dB vs
  47.6 dB x264 at lower bitrate; decode scaler ≤0.2 dB). testsrc2 is
  worst-case high-frequency content, so 35 dB is a pathological floor, not
  a typical screen recording. A PSNR floor (30.4 dB against a 33.415 dB
  synthetic-source measurement) gates `proxy_gpu` generation beside the
  keyframe probe. Real footage reads the same: on `.build/rust-social.mp4`
  (1080p60 capture, first 10 s at 1280x720) the MF leg measures 34.88 dB at
  14.5 Mbps against the x264 crf18 ceiling of 42.20 dB — a ~7.3 dB gap, so
  testsrc2 was representative. The floor now gates in the standing ladder:
  pure bitrate/probe parsing runs in tier 0 (`proxy-policy`), and the
  hardware check runs as the windowless `proxy-quality` suite row
  (33.415 dB on the synthetic source). Follow-up slice (plan §4.8): proxy
  generation defaults to the offline x264 branch (ffmpeg child, libx264
  `veryfast`/crf 18/GOP 1, `CAP_PROXY_ENCODER=mf` reselects the hardware
  SinkWriter). The preset was measured on the i5-7640X against the same
  10 s real-footage leg: medium 42.20 dB @ 21.55 Mbps / 157 fps, veryfast
  41.72 dB @ 21.25 Mbps / 224 fps, superfast 43.42 dB @ 25.74 Mbps /
  279 fps, ultrafast 45.34 dB @ 36.25 Mbps / 382 fps — veryfast was chosen
  (within 0.5 dB of medium at the same bitrate, ~1.4x the encode rate;
  ultrafast's extra fidelity costs nearly double the bytes). Synthetic
  check on the branch measures 45.813 dB, gated at 42.8 by the
  `.Software` `proxy-quality-x264` row. Proxy stamps record the encoder
  (legacy stamps read as `mf`), so existing MF proxies regenerate once
  under the new default.
- Measured on `.build\rust-social.mp4` (1080p60, 2 s GOP, Intel UHD 630), 30
  steps x 5 regions at 742 px wide, default 256 MiB / 256 frames: forward step-4
  p50 5.1 / p95 10.0 ms; backward step-4 p50 0.18 / p95 13.5 / p99 183 ms,
  7 misses, 1.13 s total stall; backward step-12 p95 162 ms. Region seeks
  (jumps) are 16-162 ms. The per-class counters split one backward run into
  9 retention misses: retention copy 772 ms, decode (`ReadSample`) 271 ms,
  seek 10.6 ms, context lock 0.8 ms, blit 4.9 ms. The copy is one 1:1
  `CopySubresourceRegion` per decoded frame plus one per retained serve, and
  its cost is size-independent (668 ms at 320x180 versus 772 ms at 742x416), so
  it tracks the decoder pipeline, not copy bandwidth or context handoff. A
  refill decodes about 90 of the 120-frame GOP and the total decode work over a
  drag is already near the minimum, so the remaining win is prefetching ahead
  of the drag, not more retention. The 5-miss floor is one refill per region;
  crossing a keyframe mid-drag adds one. The previous 24-frame / 96 MiB window
  measured p95 106 / 213 ms, mean 9.5 / 26.4, 9 / 24 misses. The reuse ring
  peaks at one 720p frame (3.5 MiB) and holds nothing when the window never
  reaches its cap; 384 MiB lowers 720p step 4 to 8 misses (mean 9.5) and 192 MiB
  preview stays at the floor;
- timestamps are 100 ns and rounded, not truncated, before mapping to frames.

If D3D11 or DXVA is unavailable, or the reader rejects the file (rotated video,
4:4:4, 4:2:2, HEVC without the OS extension), the source is unsupported and the
app reports it. There is no FFmpeg preview or scrub fallback under the hardware-
or-error policy; `media_ffmpeg` remains a headless diagnostic source.
`CAP_MF_ADAPTER=<index>` selects a DXGI adapter for the shared D3D11 device; an
unavailable index is a startup error rather than a silent default. On this laptop
the primary display runs on the Intel UHD 630, so that is the default; index 1 is
the NVIDIA RTX 2060.

File matrix on the `sync-fixture.mp4` control (the pre-2026-11-28 ad-hoc
fixture, Main profile, no B-frames):

Measurements below were taken before fixtures were generated by
`scripts/fixtures.ps1`. The generator now produces `sync-a-1080p60.mp4` (30 s,
1920x1080, 60 fps, Main profile, no B-frames, `testsrc2` + sine) and
`bars-1080p60.mp4` for the MF/FFmpeg comparison. `testsrc2` is harsher on
chroma-scaling differences than the old screen-capture control, so re-baseline
before comparing numbers across the fixture change.

| Case | Result |
|---|---|
| H.264 4:4:4 (`scrub-444`, `matrix/h264-444`) | reported unsupported; no preview/scrub decode (FFmpeg is a diagnostic only) |
| H.264 4:2:2 (`matrix/h264-422`) | reported unsupported; no preview/scrub decode |
| HEVC `hvc1`, 8-bit and 10-bit (`matrix/hevc8/10-hvc1`) | `RGB32 output type rejected: 0xc00d5212`; reported unsupported |
| Rotated phone video (`matrix/rot90`, 90° display matrix) | `rotated video is not supported by the hardware decoder`; reported unsupported |
| Anamorphic (`matrix/anamorphic`, SAR 4:3) | MF plays at 1080x540 |
| Intel UHD 630 (`CAP_MF_ADAPTER=0`) | worst RMSE 2.24 %, PSNR 33.1 dB at 1280x720 |
| NVIDIA RTX 2060 (`CAP_MF_ADAPTER=1`) | worst RMSE 1.39 %, PSNR 37.1 dB at 1280x720 |
| Invalid adapter index | startup error; the requested adapter is a contract |

Both adapters stay under the 6 % allowance; the discrete GPU is closer to
FFmpeg's software scaler. The hardware video processor's 1.4–2.2 % RMSE at
1280x720 is a chroma-upsampling difference: fine for scrubbing but not
pixel-identical to the JPEG filmstrip. The remaining matrix gaps are HEVC with
the Windows HEVC extension installed, RDP/VM DXVA, and a true second-output
machine; the extension is absent on this machine and installing it is a system
change. The rotated-file test also exposed a memory-ownership bug: two MF error
paths returned string literals that callers freed, corrupting the heap when the
old fallback ran. All MF error strings are allocator-owned now.

- Backward lookback A/B on `scrub-capture-paced` (1280x720 out, 8 ms pace, 30 x 4
  steps, 2 runs per arm, no baseline, this machine): lookback 0 vs 8 keeps
  retention misses equal (8-9, all first-GOP) and changes retain serves 11 vs
  2.5, back_small reader seeks 9 vs 18.5, seek 38 vs 112 ms, back_small p50 0.5
  vs 117 ms and drag mean 43.6 vs 63.0 ms. At 720p a 120-frame GOP pins the
  whole 72-frame window, so prefetch has zero capacity: lookback decodes and
  seeks without being able to retain. Not reference hardware; only the A/B
  separation is meaningful.

### FFmpeg diagnostic source

The PPM source is no longer a preview or scrub path. It remains a headless
diagnostic (`decode-ffmpeg`, `scrub-engine`, `decode-compare`) and an export
reader: one persistent FFmpeg process per source, `open_at`/`-ss`, and
`fps=<rate>,scale=<width>:-2` into concatenated PPM frames. Requests within 24
frames reuse the stream and prefetch eight frames; a backward or farther jump
restarts it. The scrub service's diagnostic `gpu=false` path caches raw ARGB
frames within a 64 MB budget; the app's MF scrub path caches textures instead.

Historical stages remain for context; they were measured on earlier
implementations and scrub widths, so they are not comparable with the current
table above:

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
adopted because MF+D3D is faster on drags, needs no extra C shim, and its
measured 1.4–2.2 % chroma difference is acceptable for scrubbing.

## Preview playback

The preview is a custom BUI node backed by `src/player.odin` and
`src/playback_engine`, not `BKVideo`. A worker thread reads the active source
sequentially through the hardware MF/DXVA reader (1280x720 preview cap), keeps
four decoded frames queued, and the UI selects the newest frame at or before the
audio clock plus a 12 ms lead. Each slot owns a BGRA8 texture on the shared
D3D11 device; the player samples the presented slot's texture with
`BUI_PIXMAP_TEXTURE`, so playback has no CPU readback. A QPC-based clock
advances at playback speed and is corrected toward the audio position; large
jumps above 150 ms snap, while normal audio callback quantization is filtered.
The node draws through BUI's GPU raster and requests display-paced frames.
Playback requires the GPU renderer: BUI's CPU raster p50 is already over the
60 fps budget at 1080p.

### GPU frame path (2026-12-01)

MF's RGB32 sample is a single-slice `B8G8R8X8_UNORM` texture with
`RENDER_TARGET | SHADER_RESOURCE` (measured 1280x720 and 1920x1080 on the Intel
UHD 630 and RTX 2060). `VideoProcessorBlt` converts it into a caller-owned
BGRA8 slot texture; measured on the Intel UHD 630, 40 frames after warmup:

| Fixture | Blt p50 / p95 | `read_next_gpu` p50 / p95 |
|---|---:|---:|
| 320x180 → 1280x720, RGB32 in | 0.294 / 0.690 ms | 0.376 / 1.857 ms |
| 1080p60 → 1920x1080, RGB32 in | 0.434 / 1.010 ms | 0.546 / 4.626 ms |
| 320x180 → 1280x720, NV12 in | 0.335 / 1.410 ms | — |
| 1080p60 → 1920x1080, NV12 in | 0.388 / 1.791 ms | — |

The RGB32 input wins: MF's internal NV12→X8 conversion is cheaper than converting
NV12 in our Blt on this adapter. The remaining copy is the decoder texture→slot
Blt; direct sampling would need to hold an `IMFSample` per slot and is under 1 ms
today, so it is not the bottleneck.

Output-view creation is 13–55 µs per texture switch, so rotating four slot
textures is under 1% of a 60 fps budget. The ARGB agreement check read 40
frames in lockstep with the old `read_next_argb` path and measured a maximum
channel difference of 0. The player row on the 1080p60 fixture, Release,
60 s:

| Case | FPS | Frame interval p50/p95/p99 (ms) | Decode p50/p95/p99 (ms) | A/V lag p95 (ms) | Dropped |
|---|---:|---:|---:|---:|---:|
| 60 s single clip, GPU frames | 59.97 | 16.6 / 21.5 / 25.5 | 1.0 / 1.9 / 2.8 | -4.6 | 0 |

A second 60 s run measured 59.96 fps with interval p99 22.0 ms and lag p95
-5.0 ms; the spread is the laptop's usual run-to-run noise. The 3 s and 10 s
probes measured the same p50/p95 trend (1.0/1.8 and 1.0/3.9 ms). The 60 s row is
the frozen number. The old table below stays for the cut/staging comparison and
was measured before the GPU frame path; its decode column includes the CPU
readback and is not directly comparable.

Results on the 1080p60 fixture (`--player-test`, Release):

| Case | FPS | Frame interval p50/p95/p99 (ms) | Decode p95 (ms) | A/V lag p95 (ms) | Dropped |
|---|---:|---:|---:|---:|---:|
| 60 s single clip | 59.9 | 16.7 / 17.2 / 20.9 | 6.9 | -8.0 | 0 |
| Two contiguous 4 s clips | 59.9 | 16.7 / 17.1 / 18.7 | 8.4 | -10.1 | 0 |
| Source-changing cut, two 5 s clips | 59.8 | 16.7 / 20.8 / 21.1 (max 37.5) | 7.1 | -3.3 | 0 |
| Source-changing cut, no audio, 30 fps | 29.8 | 33.3 / 33.7 / 37.2 (max 66.8) | 8.2 | -7.9 | 0 |
| 30 fps source | 30.0 | 33.3 / 33.6 / 33.7 | 8.0 | -9.2 | 0 |

Negative lag means video is presented slightly ahead of the audio clock. The
player acceptance bar gates the p99 frame interval at 33 ms (two frame periods at
60 fps) and lag p95 at 33 ms. The earlier 1.5-frame (25 ms) bar sat inside this
laptop's run-to-run spread: two interleaved 10 s runs on 2026-11-29 measured
25.8 ms and 24.6 ms at 59.8 fps with zero drops, so one passed and one failed.
Both numbers live in `src/harness/thresholds.odin` and are reported as
`interval_p99_ms` / `lag_p95_ms` gates. The
60 s audio clock stayed within 0 ms of wall time in that run; `--av-sync-test`
now covers play, pause/resume and a source-changing cut. A 12 s cut-project run
measured 7.3 ms audio-clock and 13.3 ms video-follow error; pause measured
5.2 ms audio / 13.3 ms video, and the cut measured 5.8 ms audio / 10.0 ms video.
The pause audio error is audio-callback phase noise: a five-pass default-scale
re-check on 2026-12-01 measured 5.45–7.81 ms (median 6.18), so only the 150 ms
comparison tolerance and the 50 ms acceptance limit are meaningful.
The cut gap is reported from the probe's 25 ms tick, so 41–55 ms is its floor;
`CAP_CUT_TIMING=1` shows the audio session swap at 0.01 ms and the reader switch
at ~8 ms. All limits are 50 ms.
`--player-seek-test` settles within one frame (10,000 ms target: 10,000 ms
presented). `--audio-test` remains the isolated device-clock probe; its maximum
error was 10.5 ms.

When MF rejects a file, the player reports the source as unsupported and stops;
there is no FFmpeg preview fallback. `src/media_ffmpeg` and `src/headless` keep
the PPM source as a diagnostic of the source port, not as an app path:
`--player-seek-test` on a generated H.264 4:4:4 320x180 file is no longer a
preview case.

### Gapless source-changing cuts

The source-changing cut row is the second iteration of this path. Before the
stale-timestamp fix, the same 12 s project measured 28.9 fps with a 5.05 s
maximum frame interval: after the source changed, `player_follow` compared the
new clip's target against the previous clip's stale presented timestamp and
requested a seek on every UI frame, which discarded the worker's freshly decoded
frames. The first fix prebuffered audio off the UI thread but still reopened the
MF reader at the boundary. Historical: on that removed reopen path the first new
frame landed 88–172 ms after the boundary and the cut gap measured 152 ms
(~150 ms); the staged swap below replaced it.

The `av-sync-cut` correctness row arms the cut 1.0 s before the boundary (1.5 s
at the perf scale), so a cold staged-source open fits; production still arms
about 2.5 s ahead. The current path prepares both sides about 2.5 s before the
boundary. The editor
fills the inactive audio session slot (`preview_audio_prepare`) and asks a
dedicated staging thread to open, seek and decode one frame from the next source
(`player_stage`). At the cut `preview_audio_activate_pending` flips the audio
callback to the prebuffered ring while the device keeps running (0.01 ms),
`player_switch` hands the staged reader and frame to the player worker (~8 ms),
and the A/V clock continues on the new source. A separate 12 s run on the two
5 s clip project (a separate run from the row above) measured 59.8 fps,
zero drops, 33.0 ms maximum frame interval, 21.2 ms p99, and 5.8–9.9 ms cut audio
error. The 30 fps no-audio cut measured 29.8 fps, zero
drops and a 66.8 ms maximum interval (two 33 ms frames).

The first working slice exposed a session-slot bug: `pending` defaulted to 0
instead of -1, so arming a cut stopped the *active* audio session and the editor
fell back to the wall clock (10–17 dropped frames and a ~300 ms interval). The
slot is initialized to -1 and `pending == active` is rejected. Frames also keep
their own draw size now, so a cut between sources of different sizes cannot draw
the previous frame with the new dimensions. The shared D3D11 immediate context
is serialized across the player, staging and scrub readers now that a second
decoder can run during playback.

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

The Rust editor's reference project reports a 3.03 ms p95 at 3024x1964; this
player now measures 1.9 ms p95 at 1280x720 (decode p50 1.0 ms) with the GPU
frame path, so decode is no longer the remaining gap. The exact-frame scrub
overlay now samples a cached texture too: the bench `drag_p50/p95` is
5.00/6.68 ms and the app row 5.17/7.86 ms, both within the bar. Playback
cadence, dropped frames and A/V sync are at Rust parity. Multi-track preview is
composited: see below for its measurement; the remaining work is the export
compositor and zoom.

### Multi-track preview compositor (2026-12-01)

`player-multi` plays the 2 s two-media-track project (`tiny-320x180-30.mp4` as
the program layer, `tiny-b-320x180-30.mp4` over it) through the app binary, so
the composite pool always has one real layer to decode. Measured on the Intel
UHD 630, Release build, `check.ps1 -Only player-multi`:

| Metric | Value |
|---|---:|
| Presented frames | 27 |
| fps / expected | 29.5 / 30 (98.4%) |
| Drops | 0 |
| Composite reads / layer draws | 29 / 27 (one draw per presented frame) |
| Layer plan / drawn max | 2 / 1 |
| Interval p50 / p99 / max | 33.3 / 37.6 / 37.6 ms |
| Lag p50 / p95 | -9.0 / -7.5 ms |

The pool is bounded at two extra readers, and a layer under an opaque program
layer is never decoded, so a single-track project pays only the plan call. The
fixture is 320x180, so this run proves the cadence and that the second decoder
presents in step with the program; the 1280x720 decode cost per layer is the
`player` row's (p95 1.9 ms) plus one `VideoProcessorBlt` (1.01 ms at 1080p
source). `player-multi` is not a benchmark row: the player bench cases cover the
single-layer path, and a 1080p two-layer fixture is the remaining measurement
item.

Zoom adds one pass. The resolved `{scale, centre, viewport}` becomes the render
graph's Crop pass over the composed target, so the texture set and fill are
unchanged; the only extra work is one allocation-free `zoom_at` per presented
frame, a cached cluster build per region/layer and one full-frame quad sample.
`player-zoom` reports `zoom_scale_max`, `zoom_travel`, `zoom_draws` and
`zoom_src_min` (the smallest crop area in the graph). Measured on the
multi-track fixture: 29.4 fps, 0 drops, `zoom_draws=27`, `zoom_src_min=0.25`,
`zoom_scale_max=2`, `zoom_travel=0.349`.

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
process. These are pipeline differences: Odin ran a trim/concat filter graph
and hardware H.264, while Rust runs its full GPU compositor through a separate
export pipeline and pays for rendering, readback and muxing. They are not a
language comparison. The Odin CPU video graph was retired in item 4.5; this
table is the historical CPU-path baseline, and the GPU host is measured below.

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

The retired CPU `export` and `export-perf` rows reported `wall_s`, `file_bytes` and
`bitrate_mbps`; `export-perf` also gated process wall at 30 s. The measured
value was the render call, not the whole process, so the row stays comparable
with the table above.

The historical tier-1 content gates used the tiny fixtures at 320x180 in a debug build:
`export` measured `out_luma` 0.480, `rmse_src` 0.0062 and `audio_db` -24.1 dB;
`export-cut` measured `ab_diff` 0.579 across the testsrc2-to-SMPTE-bars change,
with `rmse_src` 0.0062 again. A same-source control (two testsrc2 frames 1.3 s
apart) measured `ab_diff` 0.255, so the cut gate is 0.4 and the source gate is
0.05. The frame comparison opened the source at the output width so both frames
had the same size. `export-multi` (two media and two audio tracks) measured
`rmse_src` 0.003 against the top layer, `ab_diff` 0.013, `out_luma` 0.412 and
`audio_db` -17.1 dB in 0.62 s; the overlay over the program track cost one
extra input and filter chain per upper layer segment.

### Zoom export (2026-12-02, per-frame 2026-12-03; superseded by the GPU host)

The FFmpeg constant-viewport chunker below was deleted in item 4.5 Slice E1.
Zoom is now one render-core `.Crop` pass in the GPU export host, so the numbers
in this section are historical; the current signal is the `export-zoom` row
(`rmse`/`zoom_rmse`/`zoom_src_min`/`layers`/`audio_db`) and its wall time.

Shipped as constant-viewport chunks on the composed picture: one frame per
chunk, at most 1024 chunks, so at 60 fps the export follows the spring at 60
crop rects per second. `concat` cannot take single-frame inputs, so every chunk
of a zoomed run is padded with a cloned frame, the run chunks are joined and
the clones are selected out, and whole passthrough runs are concatenated with
the joined runs afterwards. The crop width/height stays constant inside a
chunk, which is the part FFmpeg actually supports.

- The first prototype used four-frame chunks (15 Hz). A 2 Hz spring moves the
  crop width by up to 390 px in one four-frame step on a 2x 1080p60 project
  (509 cursor samples, region 4.42-11.44 s), 206 px at two frames and 104 px per
  frame; the 390 px step is what reads as a low frame rate, so it is gone.
  (Probe: `scene.zoom_at` sampled at chunk midpoints under `.build/zoom_probe`.)
- The 2 s 1080p60 bars prototype with the chunk graph: no zoom 0.53 s, 4-frame
  chunks 1.35 s, 2-frame chunks 1.83 s (libx264 veryfast). Filter cost alone on a
  10 s 1080p60 synthetic (420 zoomed frames, null output, bundled FFmpeg 7.1):
  105 four-frame chunks 2.58 s, 210 two-frame chunks 4.29 s, 420 padded
  per-frame chunks 9.16 s. A plain one-frame concat is invalid (non-monotonic
  DTS), which is why the padding exists. The `export-zoom` row below is the
  end-to-end cost signal at fixture scale.
- `export-zoom` on the 320x180 multi-track fixture (a 0.2–1.8 s 2x glide on the
  program track): 54 crop chunks plus passthrough spans, `zoom_src_min=0.25`,
  `out_luma=0.54` (0.412 before zoom), `ab_diff=0.442`, wall 0.96–1.07 s across
  two runs (was 0.78 s with 27 crop chunks). Its `rmse_src` moved 0.006 to 0.016
  because the truth sample now lands between two different per-frame crops; the
  0.05 gate still passes. `export-multi` carries the same active zoom and
  measured `rmse_src=0.016`; the no-zoom rows are unchanged (`export`/`export-cut`
  `rmse_src=0.006`).
- Only frames whose emitted crop is smaller than the frame are chunked, and the
  scan walks the region spans, so a short zoom on a
  long timeline does not scan or split the whole project. Past 1024 total
  chunks the step widens, the padding path is skipped and the plain concat
  runs; a multi-minute continuous zoom trades smoothness for a bounded graph.
- The CPU `export,export-cut` bench cases are retired with the FFmpeg video
  graph. The `export-zoom` row is the zoom cost signal; run the GPU rows through
  `check.ps1 -Only` or the suite host instead of the retired bench case.
- The truth comparison for a zoomed frame samples the planned chunk rect with
  nearest resampling and compares 8x8 block means. The export scales the crop
  with FFmpeg, so a per-pixel comparison would report the resampler, not the
  framing; a shifted crop still moves edges across whole blocks.

### GPU encode spike (2026-12-03)

The first Slice A measurement of the planned export path: MF/DXVA decode into a
BGRA texture, a GPU video-processor crop/scale and BGRA→NV12 conversion, then
MF SinkWriter with a hardware H.264 MFT and an AAC track. No video pixel is
read back to system memory; the only CPU work is the silent AAC source for this
spike and the container.

The spike lives in `tools/encode-spike` and pins the RTX 2060 (`CAP_MF_ADAPTER`
equivalent `--adapter`), then filters `MFTEnum2` by that adapter's LUID. It
requires at least one hardware encoder, applies a 1.0→1.25 zoom crop on every
frame, writes MP4, reopens the output through the same DXVA reader and checks
the frame count.

| Run | Frames | Wall | FPS | CPU | Peak VRAM | Peak RSS | Size | Bitrate |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| 1080p60, 10 s | 600 | 1.029 s | 583.0 | 1.047 s | 380 MB | 385 MB | 1.44 MB | 11.19 Mbps |
| 1080p60, 30 s | 1800 | 2.602 s | 691.8 | 2.266 s | 380 MB | 388 MB | 4.67 MB | 14.37 Mbps |
| 4K60 (1080p source upscale), 5 s | 300 | 0.612 s | 490.4 | 0.422 s | 862 MB | 342 MB | 2.13 MB | 27.89 Mbps |

Per frame on the 30 s run: decode 0.45 ms, GPU crop/convert 0.86 ms, SinkWriter
submit 0.13 ms; the submit is asynchronous, so wall is lower than the sum. The
4K run measured 0.52 / 0.97 / 0.54 ms. Round-trip decode matched every frame
(600/1800/300), and `ffprobe` reports H.264 High + AAC LC 48 kHz for each file.
The 32.4 s FFmpeg NVENC export in the table above took 6.96 s; this path scales
to roughly 4.7 s for the same footage, and the CPU is about 0.07 core.

Encoder findings on the floor:

- **The NVIDIA H.264 Encoder MFT cannot be activated on this Optimus laptop.**
  `MFTEnum2` returns it (hardware URL and LUID match the RTX 2060), but
  `ActivateObject` fails with `E_UNEXPECTED` (0x8000FFFF). This is the known
  NVIDIA MFT failure when the display is not driven by the NVIDIA adapter.
- **The Microsoft AVC DX12 Encoder HMFT works** and is the hardware encoder
  SinkWriter uses here. It accepts D3D11 NV12 textures created with
  `D3D11_BIND_VIDEO_ENCODER` and a DXGI surface buffer, so no D3D12 render core
  is needed for this path.
- The floor registers **two hardware H.264 encoder MFTs and zero software
  encoder MFTs**, so SinkWriter has no software choice. `software_encoders`
  stays part of the spike output for machines where that is not true.
- Driving the MFT directly (`IMFTransform` + `MFTEnum2`) is not used yet: the
  DX12 HMFT rejects `ProcessOutput` until its rate-control parameters are set
  through `ICodecAPI`, which SinkWriter does. The direct path needs
  `CODECAPI_AVEncCommonRateControlMode`/`CommonMeanBitRate` before it can be
  used to assert the exact MFT.
- **HEVC import is a hard error**: an NVENC-encoded HEVC file fails `mf.open`
  with `0xC00D5212` (output type rejected) and the spike exits nonzero; there
  is no software fallback.

Caveats: the audio track is silence (the fixture source has audio, but this
slice only proves the AAC mux); the 4K number is a 1080p source upscaled by the
GPU video processor; and SinkWriter does not expose which MFT it selected, so
the spike asserts a hardware encoder through enumeration plus the absence of a
software MFT on the floor, not by reading the selected MFT back.



Measured with the vendored FFmpeg 7.1 at
`target/ffmpeg/bin/ffmpeg.exe` (the `ffmpeg` on `PATH` is ImageMagick's 4.x and
lacks `amix normalize`). The 2 s 320x180 fixture rendered through libx264
veryfast: no zoom 81–83 ms, `sendcmd` crop+scale 94–114 ms, `zoompan` 89–95 ms.
The 2 s 1080p60 bars fixture: no zoom 465 ms, `sendcmd` crop+scale 960x540 to
1920x1080 857 ms, animated `zoompan` 818 ms.

- A named `crop@z` with per-frame `x`/`y` from `sendcmd` and a constant `w`/`h`
  tracks the preview source rect to within 2 luma at 320x180. A plain `crop`
  whose `x`/`y` are `t` expressions is equivalent and needs no file.
- **`crop` `w`/`h` cannot change mid-stream.** `sendcmd` accepts the command and
  reports success, but the output silently truncates at that frame (30 of 60
  frames for one change, 1 of 60 for a per-frame table). The animated zoom
  amount therefore cannot be a `crop` size table.
- `zoompan` animates `z`/`x`/`y` from `on`/`time` expressions and is the
  cheapest animated path (f0 1.0x → f59 2.0x verified), but it cannot read the
  `scene.zoom_at` spring table; it is only viable for expression-shaped motion.
- `scale=eval=frame` (whole-frame upscale with the per-frame zoom factor) plus a
  constant-size `crop` reproduces the geometry when `crop` `x`/`y` come from
  `t`/`sendcmd`; per-frame `scale` reconfiguration is the cost to measure at
  1080p before choosing it over a chunked constant-viewport graph.
- Sizes and times are integer-quantized: `crop` silently rounds odd `w`/`h` down
  to even (and `exact=1` makes libx264 fail on an odd width), and `sendcmd`
  applies a command to the first frame whose PTS in integer µs is at or past the
  time (emit `floor(i*1e6/fps)`, never rounded up, or the crop lags one frame).
  `sendcmd=f='C\:/dir/zoom.cmd'` needs the quotes, forward slashes and the `\:`
  escape, and commands must target the named `crop@z`.

## Reproduce

```powershell
# Odin, release build
powershell -NoProfile -File .\build.ps1 -Release -NoRun
.\.build\cap-studio.exe --decode-test --open "C:\path\to\display.mp4"

# BUI-free scrub benchmark target (about 5 s to build)
powershell -NoProfile -File .\build.ps1 -Bench
.\.build\cap-studio-bench.exe --open .build/fixtures/sync-a-1080p60.mp4 --bench-steps 60 --bench-step-frames 4
.\.build\cap-studio.exe --decode-compare --open "C:\path\to\display.mp4"
$env:CAP_MF_ADAPTER="1"  # second DXGI adapter; restart for a different index
.\.build\cap-studio.exe --decode-compare --open "C:\path\to\display.mp4"
Remove-Item Env:CAP_MF_ADAPTER
# 60 steps matches scrub-perf; the historical table rows used 30
.\.build\cap-studio.exe --scrub-benchmark --open "C:\path\to\display.mp4" --bench-steps 60 --bench-step-frames 4
.\.build\cap-studio.exe --audio-test --open "C:\path\to\audio-or-video.mp4"
.\.build\cap-studio.exe --av-sync-test --open "C:\path\to\video-with-audio.mp4" --av-sync-seconds 60
.\.build\cap-studio.exe --av-sync-test --open-project "C:\path\to\project.capodin.json" --av-sync-seconds 10
.\.build\cap-studio.exe --list-audio-devices
$env:CAP_RECORD_ENCODER_STALL_MS="1000"  # one stall before the first encoder write
.\.build\cap-studio.exe --record-test --record-seconds 30 --record-fps 30 --no-mic
Remove-Item Env:CAP_RECORD_ENCODER_STALL_MS
.\.build\cap-studio.exe --export-gpu-test --open "C:\path\to\display.mp4"
$env:CAP_EXPORT_BPP="0.12"   # 0.12 matched social, 0.07 matched web
.\.build\cap-studio.exe --export-gpu-test --open "C:\path\to\display.mp4"
Remove-Item Env:CAP_EXPORT_BPP

# GPU encode spike (Slice A): hardware H.264 + AAC, no video readback
odin build tools/encode-spike -out:.build/encode-spike.exe
.\.build\encode-spike.exe --open .build/fixtures/sync-a-1080p60.mp4 --out .build/bench/encode-spike-1080.mp4 --seconds 30
.\.build\encode-spike.exe --open .build/fixtures/sync-a-1080p60.mp4 --out .build/bench/encode-spike-4k.mp4 --width 3840 --height 2160 --seconds 5
# HEVC import negative: the floor has no HEVC decoder extension, so open fails
& "C:\development\projects\cap\target\ffmpeg\bin\ffmpeg.exe" -y -f lavfi -i "testsrc2=size=640x360:rate=30:duration=1" -c:v hevc_nvenc .build/bench/hevc-negative.mp4
.\.build\encode-spike.exe --open .build/bench/hevc-negative.mp4 --out .build/bench/hevc-out.mp4

# one-command serial harness (builds once, writes .build/checks/<timestamp>/)
# thresholds: src/harness/thresholds.odin; --list-tests --json --all-tiers
# prints the resolved args, timeouts and structured gate_list
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\check.ps1

# benchmark loop: warmup, repeat, compare with the default-scale baseline
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\bench.ps1 -Case scrub -Repeat 3
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\bench.ps1 -Case "player,player-cut" -Repeat 3
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\bench.ps1 -Case scrub -Repeat 3 -Save
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\bench.ps1 -Case scrub -Repeat 3 -Scale perf
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\bench.ps1 -Case scrub -Repeat 1 -Warmup 0 -NoBaseline
# ad-hoc A/B without touching the committed baseline
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\bench.ps1 -Case player -Repeat 3 -SaveTo .build/bench/hyp.json
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\bench.ps1 -Case player -Repeat 3 -Baseline .build/bench/hyp.json
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\check.ps1 -Bench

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
