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
- Three runs per case, sequentially, with no compiler or other benchmark
  running. Values below are medians with the observed range where useful.

## Scrub / drag

Rust runs `apps/desktop-gpui/examples/scrub-benchmark` at its fixed 1248x702
preview and measures request-to-rendered-frame. Odin runs
`--scrub-benchmark` at 640x360 JPEG and measures request-to-decoded-frame; it
does **not** include UI composition. The comparison therefore favors Odin on
pixel work and favors Rust on what is actually measured.

| Metric | Odin | Rust |
|---|---:|---:|
| Drag median | 10.2–11.5 ms | 11.2 ms |
| Drag p95 | 14.2–16.2 ms | 20.9 ms |
| Region seek | 108–166 ms | 40–88 ms (median 49 ms) |
| Work per frame | 640x360 JPEG, no compositor | 1248x702 RGBA, editor render |
| CPU per 150 frames | not measured | 1.5–1.9 s |

The Odin benchmark issued 156 requests over a warmup and five regions, and
restarted FFmpeg only six times (once per region). All 150 drag steps reused the
live stream. Four-frame steps decode four 1080p frames at about 2.5 ms per
frame, including JPEG encode, pipe read and `BK_imbuf_decode`; the median is
inside a 60 Hz frame interval and p95 is about one frame.

The path has moved in three steps:

| Stage | Drag median | Drag p95 | Region seek |
|---|---:|---:|---:|
| Batch per miss, polled | 15.6 ms | ~900 ms | ~800 ms |
| Batch per miss, condition variables and per-file cleanup | 0.04–0.05 ms | 292–387 ms | 230–310 ms |
| Live MJPEG stream | 10.2–11.5 ms | 14.2–16.2 ms | 108–166 ms |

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
produced 1946 frames. The Rust benchmark uses the full editor compositor and
`ExportCompression::Maximum`; Odin uses an FFmpeg trim/concat graph and hardware
NVENC by default. The outputs are not quality-matched, so compare wall time and
file size together, not wall time alone.

| Pipeline | Wall | Output rate | Size | Settings |
|---|---:|---:|---:|---|
| Odin NVENC | 8.30–8.62 s (median 8.34) | 233 fps | 23.5 MB | `h264_nvenc`, p5, CQ 20 |
| Odin x264 | 14.10–14.25 s (median 14.15) | 138 fps | 14.3 MB | `libx264`, medium, CRF 18 |
| Rust Maximum | 75.2–87.9 s (median 76.4) | 25.5 fps | 46.6 MB | editor compositor, Maximum |

Rust spent about 80 CPU-seconds per export. Odin's exports are currently 5–9x
faster wall-clock on this simple cut, at roughly one-third to one-half the file
size. That reflects the difference between a simple FFmpeg filter graph with
hardware H.264 and a compositor-based renderer with a high-quality preset; it
is not evidence about the languages themselves.

Caveats: Rust's muxer logged an AAC track even though the fixture had no
microphone (likely silent), while Odin reported `audio false`; Rust also logged
Media Foundation read errors after the last frame, though every output was
valid. The quality presets are not matched, so compare file size and CPU along
with wall time.

## Reproduce

```powershell
# Odin scrub and export
.\.build\cap-studio.exe --scrub-benchmark --open "C:\path\to\display.mp4" --bench-steps 30 --bench-step-frames 4
.\.build\cap-studio.exe --export-test --open "C:\path\to\display.mp4"
$env:CAP_ENCODER="x264"
.\.build\cap-studio.exe --export-test --open "C:\path\to\display.mp4"

# Rust scrub and export (from apps/desktop-gpui)
cargo build --release --example scrub-benchmark --example export-benchmark
$env:PATH="C:\development\projects\cap\target\ffmpeg\bin;$env:PATH"
.\target\release\examples\scrub-benchmark.exe "C:\path\to\bench.cap" 30 4
.\target\release\examples\export-benchmark.exe "C:\path\to\bench.cap" 1920 1080 60 3
```

The Rust project is a Cap directory with `recording-meta.json` and
`project-config.json`; the Odin benchmark opens the same segment's
`display.mp4`.
