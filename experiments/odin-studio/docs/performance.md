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

| Metric | Odin after fixes | Rust |
|---|---:|---:|
| Drag median | 0.04–0.05 ms | 11.2 ms |
| Drag p95 | 292–387 ms | 20.9 ms |
| Region seek | 230–310 ms | 40–88 ms (median 49 ms) |
| Work per frame | 640x360 JPEG, no compositor | 1248x702 RGBA, editor render |
| CPU per 150 frames | not measured | 1.5–1.9 s |

Before the two fixes described below, Odin measured 15.6 ms median, about
900 ms p95, and about 800 ms region seeks.

What dominates Odin's p95 is the cold batch: one FFmpeg process decodes 24
1080p frames, writes 24 JPEGs, and the worker loads them into `BKImBuf`s. That
costs roughly 230–310 ms per miss. Cache hits are now effectively immediate.
Rust keeps Media Foundation decoders warm and decodes ahead, so its misses cost
tens of milliseconds.

Two Odin fixes came out of this probe:

- Batch directories were removed with `os2.remove_all`, which reaches Windows
  `SHFileOperationW` and blocked the decode worker for 150–700 ms. They are now
  removed with per-file `os.remove` calls followed by a directory remove.
- The worker polled for requests with `time.sleep(2 ms)`, which is about
  15.6 ms on Windows' default timer, and the benchmark polled for results on
  the same cadence. Request and ready condition variables now wake the worker
  and waiter directly.

The remaining gap is architectural: a persistent decoder or hardware decode
would remove the process spawn and JPEG staging from the hot path. That is the
next step, not a small tuning change.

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
