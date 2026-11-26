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
- At least three runs per case, sequentially, with no compiler or other benchmark
  running. The scrub figure combines two three-run sessions (before and after
  the long exports) and is reported as a range.

## Scrub / drag

Rust runs `apps/desktop-gpui/examples/scrub-benchmark` at its fixed 1248x702
preview and measures request-to-rendered-frame. Odin runs
`--scrub-benchmark` at 640x360 JPEG and measures request-to-decoded-frame; it
does **not** include UI composition. The comparison therefore favors Odin on
pixel work and favors Rust on what is actually measured.

| Metric | Odin | Rust |
|---|---:|---:|
| Drag median | 10–13 ms | 11.2 ms |
| Drag p95 | 14–25 ms | 20.9 ms |
| Region seek | 108–166 ms | 40–88 ms (median 49 ms) |
| Work per frame | 640x360 JPEG, no compositor | 1248x702 RGBA, editor render |
| CPU per 150 frames | not measured | 1.5–1.9 s |

The Odin benchmark issued 156 requests over a warmup and five regions, and
restarted FFmpeg only six times (once per region). All 150 drag steps reused the
live stream. Four-frame steps decode four 1080p frames at roughly 2.5–3.3 ms per
frame, including JPEG encode, pipe read and `BK_imbuf_decode`; the median is
inside a 60 Hz frame interval and p95 is one to one-and-a-half frames. The
spread widened on later runs as the laptop warmed, so compare the range rather
than a single session.

The path has moved in three steps:

| Stage | Drag median | Drag p95 | Region seek |
|---|---:|---:|---:|
| Batch per miss, polled | 15.6 ms | ~900 ms | ~800 ms |
| Batch per miss, condition variables and per-file cleanup | 0.04–0.05 ms | 292–387 ms | 230–310 ms |
| Live MJPEG stream | 10–13 ms | 14–25 ms | 108–166 ms |

The 0.04 ms median in the middle row was a cache hit; cold misses dominated p95
and were not usable at 60 Hz.

The live stream is one FFmpeg process per source. It seeks with `-ss` to the
requested frame, applies `fps=<rate>,scale=640:-2`, and writes concatenated
MJPEG frames to stdout. The worker reads and decodes them on the fly, prefetches
eight frames and caches up to 48. Requests within 24 frames of the stream's next
frame reuse it; backward or farther jumps kill and restart it. Because the `fps`
filter emits frames on its own timebase, sequential labels equal frame numbers;
at 60 fps the first JPEG at 16.2 s was byte-identical to the old disk batch's
`f-972.jpg`.

Two earlier stalls remain fixed in the current path: requests and results wake
through condition variables instead of Windows' 15.6 ms timer, and cached frames
are returned without touching disk.

The remaining gap is the restart: process start is about 30 ms, and accurate
input seeking decodes from the previous keyframe, so a 1 s GOP can add tens of
milliseconds. Rust keeps a Media Foundation source reader warm and seeks it with
`SetCurrentPosition`. FFmpeg cannot seek a running process through its pipes, so
matching Rust's seek latency needs a Media Foundation source reader or a warm
decoder pool; the drag path itself no longer waits on that.

## Export

Both exports used the same 32.433 s, 1920x1080, 60 fps video-only fixture and
produced 1946 frames. To compare at similar quality, each Rust preset was paired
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
is one fresh-process run per pipeline, unlike the three-run scrub medians above.

## Reproduce

```powershell
# Odin scrub and export
.\.build\cap-studio.exe --scrub-benchmark --open "C:\path\to\display.mp4" --bench-steps 30 --bench-step-frames 4
.\.build\cap-studio.exe --export-test --open "C:\path\to\display.mp4"
$env:CAP_EXPORT_BPP="0.12"   # 0.12 matched social, 0.07 matched web
$env:CAP_ENCODER="nvenc"
.\.build\cap-studio.exe --export-test --open "C:\path\to\display.mp4"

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
