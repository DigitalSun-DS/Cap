@{
    # Ceilings for the 1080p60 sync fixture, baselined 2026-11-27 on the
    # i7-9750H / RTX 2060 laptop used in docs/performance.md. These are
    # regression ceilings, not targets: a faster machine should land well
    # below them, and a slower machine needs a fresh baseline. Laptop thermals
    # move scrub p95 by a few milliseconds, so run one probe at a time on a
    # Release build and do not compare runs from different power profiles.
    # --scrub-benchmark now decodes at the 1280x720 preview cap (the editor
    # itself decodes at the drawn preview box, typically narrower).
    Caveat = "Baseline 2026-11-27 (i7-9750H / RTX 2060 laptop, default display adapter). Ceilings, not targets; re-baseline per machine/GPU. Laptop thermals move scrub p95; run one probe at a time on a Release build."

    MfDragP95Ms = 26.0
    FfmpegDragP95Ms = 42.0
    PlayerFpsTolerancePct = 1.0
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
