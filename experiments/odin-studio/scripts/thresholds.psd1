@{
    # Ceilings for the generated 1080p60 sync fixture (testsrc2 + sine,
    # `scripts/fixtures.ps1`), re-baselined 2026-11-28 on the i7-9750H /
    # RTX 2060 laptop (Intel UHD 630 is the default adapter). The previous
    # ad-hoc screen-capture fixture was cheaper to decode, so the FFmpeg p95
    # ceiling moved; these are regression ceilings, not targets, and a slower
    # machine needs a fresh baseline. Laptop thermals move scrub p95 by a few
    # milliseconds, so run one probe at a time on a Release build.
    Caveat = "Baseline 2026-11-28 generated testsrc2 fixture (i7-9750H / RTX 2060 laptop, Intel UHD 630 default adapter). Ceilings, not targets; re-baseline per machine/GPU. Laptop thermals move scrub p95; run one probe at a time on a Release build."
    DebugPerfCaveat = "Debug builds and tier <= 1 runs are for correctness; perf gates still report and gate but are informational, not authoritative."

    MfDragP95Ms = 26.0
    FfmpegDragP95Ms = 50.0
    PlayerMaxDrops = 0
    PlayerSeekToleranceSeconds = 0.1
    AvSyncAudioLimitMs = 50.0
    AvSyncVideoLimitMs = 50.0

    # Optional gates. 0 records the value without failing the run. The first
    # MF region seek pays DXVA initialization (119 ms in the baseline), so a
    # portable seek gate needs a machine-specific value. --export-test prints
    # duration/size/fps/audio but no wall time; the script measures process
    # wall time, so only set this for a machine-specific budget.
    ScrubSeekGateMs = 0.0
    ExportMaxWallSeconds = 0.0

    # Benchmark shape and harness timeouts (seconds). These are safety limits,
    # not performance thresholds.
    BenchSteps = 30
    BenchStepFrames = 4
    ModelTimeoutSeconds = 120
    BuildTimeoutSeconds = 900
    SmokeTimeoutSeconds = 60
    TimelineTimeoutSeconds = 60
    DecodeTimeoutSeconds = 120
    DecodeCompareTimeoutSeconds = 180
    ScrubTimeoutSeconds = 300
    PlayerTimeoutBaseSeconds = 90
    AvSyncTimeoutBaseSeconds = 90
    PlayerSeekTimeoutSeconds = 90
    ExportTimeoutSeconds = 300
}
