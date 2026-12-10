[CmdletBinding()]
param(
    [string]$Dir = ".build/fixtures",
    [switch]$Force,
    [switch]$Verify,
    [switch]$UpdateManifest,
    [switch]$ProxiesOnly
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$studio = Split-Path -Parent $PSScriptRoot
$invariant = [Globalization.CultureInfo]::InvariantCulture
$durationTolerance = 0.5
$fpsTolerance = 0.5

$videoFixtures = @(
    [ordered]@{
        name = "tiny-320x180-30.mp4"
        duration = 2.0
        width = 320
        height = 180
        fps = 30
        crf = 28
        gop = 30
        audioBitrate = "96k"
    },
    [ordered]@{
        name = "tiny-b-320x180-30.mp4"
        duration = 2.0
        width = 320
        height = 180
        fps = 30
        crf = 28
        gop = 30
        audioBitrate = "96k"
        pattern = "bars"
    },
    [ordered]@{
        name = "sync-a-1080p60.mp4"
        duration = 30.0
        width = 1920
        height = 1080
        fps = 60
        crf = 18
        gop = 60
        audioBitrate = "192k"
    },
    [ordered]@{
        name = "bars-1080p60.mp4"
        duration = 10.0
        width = 1920
        height = 1080
        fps = 60
        crf = 18
        gop = 60
        audioBitrate = "192k"
        pattern = "bars"
        filter = "drawbox=x='mod(t*80,1800)':y=400:w=320:h=240:color=0x00A0FF@0.8:t=fill"
    },
    [ordered]@{
        name = "sync-capture-1080p60.mp4"
        duration = 30.0
        width = 1920
        height = 1080
        fps = 60
        crf = 18
        gop = 120
        audioBitrate = "192k"
    }
)
$copyFixture = "sync-b-1080p60.mp4"
$tinyBarsFixture = "tiny-b-320x180-30.mp4"
$projectFixture = "cut-project.capodin.json"
$tinyProjectFixture = "cut-tiny-project.capodin.json"
$multiTrackProjectFixture = "multi-track-project.capodin.json"
$mixedProjectFixture = "mixed-res-project.capodin.json"
$transitionProjectFixture = "transition-project.capodin.json"

$syncSpec = $videoFixtures | Where-Object { $_["name"] -eq "sync-a-1080p60.mp4" } | Select-Object -First 1
if ($null -eq $syncSpec) {
    throw "the sync source fixture is missing from the fixture specs"
}

function Resolve-UserPath {
    param([string]$Path, [string]$Base)
    if ([IO.Path]::IsPathRooted($Path)) {
        return [IO.Path]::GetFullPath($Path)
    }
    return [IO.Path]::GetFullPath([IO.Path]::Combine($Base, $Path))
}

function Resolve-Tool {
    param([string]$Name, [string]$EnvironmentName, [string]$BundledPath)
    $override = [Environment]::GetEnvironmentVariable($EnvironmentName)
    if (-not [string]::IsNullOrEmpty($override)) {
        if (-not (Test-Path -LiteralPath $override -PathType Leaf)) {
            throw "$EnvironmentName points at '$override', but that file does not exist."
        }
        return (Resolve-Path -LiteralPath $override).ProviderPath
    }
    if (Test-Path -LiteralPath $BundledPath -PathType Leaf) {
        return [IO.Path]::GetFullPath($BundledPath)
    }
    $command = Get-Command $Name -ErrorAction SilentlyContinue
    if ($null -eq $command) {
        throw "$Name was not found. Set $EnvironmentName, or add $Name to PATH."
    }
    return $command.Path
}

function Write-TextFile {
    param([string]$Path, [string]$Text)
    $encoding = New-Object System.Text.UTF8Encoding($false)
    [IO.File]::WriteAllText($Path, $Text, $encoding)
}

function ConvertTo-QuotedArgument {
    param([string]$Value)
    if ($Value.Length -gt 0 -and $Value -notmatch '[\s"]') {
        return $Value
    }
    return '"' + ($Value -replace '"', '\"') + '"'
}

function ConvertTo-CommandLine {
    param([string]$Executable, [string[]]$Arguments)
    $parts = New-Object System.Collections.ArrayList
    [void]$parts.Add((ConvertTo-QuotedArgument $Executable))
    foreach ($argument in $Arguments) {
        [void]$parts.Add((ConvertTo-QuotedArgument $argument))
    }
    return ($parts -join " ")
}

function New-VideoArguments {
    param([System.Collections.Specialized.OrderedDictionary]$Spec, [string]$Output)
    $duration = $Spec["duration"].ToString($invariant)
    $rate = $Spec["fps"].ToString($invariant)
    $size = "$($Spec["width"])x$($Spec["height"])"
    $pattern = "testsrc2=size=${size}:rate=${rate}:duration=${duration}"
    if ($Spec.Contains("pattern")) {
        switch ($Spec["pattern"]) {
            "bars" { $pattern = "smptehdbars=size=${size}:rate=${rate}:duration=${duration}" }
            "testsrc" { $pattern = "testsrc=size=${size}:rate=${rate}:duration=${duration}" }
        }
    }
    $arguments = New-Object System.Collections.ArrayList
    # Main profile without B-frames matches the capture encoder (p1/ull) and the
    # MF/DXVA preview path. High-profile B-frame files are a separate repro:
    # the preview decoder falls back to FFmpeg on them.
    foreach ($argument in @(
            "-y",
            "-hide_banner",
            "-loglevel", "error",
            "-f", "lavfi",
            "-i", $pattern,
            "-f", "lavfi",
            "-i", "sine=frequency=440:sample_rate=48000:duration=${duration}"
        )) {
        [void]$arguments.Add($argument)
    }
    if ($Spec.Contains("filter")) {
        [void]$arguments.Add("-vf")
        [void]$arguments.Add($Spec["filter"])
    }
    foreach ($argument in @(
            "-c:v", "libx264",
            "-preset", "veryfast",
            "-profile:v", "main",
            "-bf", "0",
            "-crf", $Spec["crf"].ToString($invariant),
            "-g", $Spec["gop"].ToString($invariant),
            "-pix_fmt", "yuv420p",
            "-c:a", "aac",
            "-b:a", $Spec["audioBitrate"],
            "-shortest",
            "-movflags", "+faststart",
            $Output
        )) {
        [void]$arguments.Add($argument)
    }
    return $arguments.ToArray()
}

function ConvertTo-PortableCommand {
    param([string]$Text)
    $portable = $Text.Replace((ConvertTo-QuotedArgument $script:ffmpeg), "ffmpeg")
    $portable = $portable.Replace($script:ffmpeg, "ffmpeg")
    if ($portable.StartsWith($studio, [StringComparison]::OrdinalIgnoreCase)) {
        $portable = "." + $portable.Substring($studio.Length)
    }
    $portable = $portable.Replace($studio + "\", ".\").Replace($studio + "/", "./")
    return $portable
}

function Invoke-Ffmpeg {
    param([string[]]$Arguments, [string]$Output)
    & $script:ffmpeg @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "ffmpeg exited $LASTEXITCODE while writing $(Split-Path -Leaf $Output)."
    }
}

function ConvertTo-Rate {
    param([string]$Value)
    $parts = $Value.Split("/")
    if ($parts.Length -ne 2) {
        return [double]::Parse($Value, $invariant)
    }
    $numerator = [double]::Parse($parts[0], $invariant)
    $denominator = [double]::Parse($parts[1], $invariant)
    if ($denominator -eq 0) {
        return 0.0
    }
    return $numerator / $denominator
}

function Get-MediaProbe {
    param([string]$Path)
    $arguments = @(
        "-v", "error",
        "-show_entries", "stream=codec_type,width,height,r_frame_rate",
        "-show_entries", "format=duration",
        "-of", "json",
        $Path
    )
    $raw = & $script:ffprobe @arguments 2>&1
    $exitCode = $LASTEXITCODE
    if ($exitCode -ne 0) {
        throw "ffprobe exited $exitCode for $Path"
    }
    $data = (($raw | Out-String).Trim() | ConvertFrom-Json)
    if ($null -eq $data -or $null -eq $data.format) {
        throw "ffprobe returned no format data for $Path"
    }
    $duration = [double]::Parse([string]$data.format.duration, $invariant)
    $video = @($data.streams) | Where-Object { $_.codec_type -eq "video" } | Select-Object -First 1
    if ($null -eq $video) {
        throw "ffprobe found no video stream in $Path"
    }
    return [ordered]@{
        duration = $duration
        width = [int]$video.width
        height = [int]$video.height
        fps = ConvertTo-Rate ([string]$video.r_frame_rate)
    }
}

function Add-ProbeProblems {
    param([string]$Name, $Probe, $Spec, [System.Collections.ArrayList]$Problems)
    if ([math]::Abs($Probe["duration"] - $Spec["duration"]) -gt $durationTolerance) {
        [void]$Problems.Add(("{0} duration {1:N3}s, expected {2:N3}s +-{3}s" -f $Name, $Probe["duration"], $Spec["duration"], $durationTolerance))
    }
    if ($Probe["width"] -ne $Spec["width"] -or $Probe["height"] -ne $Spec["height"]) {
        [void]$Problems.Add(("{0} size {1}x{2}, expected {3}x{4}" -f $Name, $Probe["width"], $Probe["height"], $Spec["width"], $Spec["height"]))
    }
    if ([math]::Abs($Probe["fps"] - $Spec["fps"]) -gt $fpsTolerance) {
        [void]$Problems.Add(("{0} fps {1:N2}, expected {2}" -f $Name, $Probe["fps"], $Spec["fps"]))
    }
}

function Test-ProxyFresh {
    param([string]$SourcePath)
    $proxyPath = "$SourcePath.proxy.mp4"
    $stampPath = "$proxyPath.json"
    if (-not (Test-Path -LiteralPath $proxyPath -PathType Leaf)) {
        return $false
    }
    if ((Get-Item -LiteralPath $proxyPath).Length -le 0) {
        return $false
    }
    if (-not (Test-Path -LiteralPath $stampPath -PathType Leaf)) {
        return $false
    }
    try {
        $stamp = (Get-Content -LiteralPath $stampPath -Raw | ConvertFrom-Json)
        if ($null -eq $stamp) {
            return $false
        }
        if ([int]$stamp.proxy_width -le 0) {
            return $false
        }
        if ([string]$stamp.encoder -ne "x264") {
            return $false
        }
        $item = Get-Item -LiteralPath $SourcePath
        $mtimeNs = ($item.LastWriteTimeUtc.ToFileTimeUtc() - 116444736000000000) * 100
        return ([long]$stamp.size -eq [long]$item.Length -and [long]$stamp.mtime_ns -eq [long]$mtimeNs)
    } catch {
        return $false
    }
}

function New-ProxySidecars {
    param([string]$FixtureDir)
    $names = New-Object System.Collections.ArrayList
    foreach ($spec in $videoFixtures) {
        [void]$names.Add([string]$spec["name"])
    }
    [void]$names.Add($copyFixture)
    foreach ($name in $names) {
        $sourcePath = Join-Path $FixtureDir $name
        if (-not (Test-Path -LiteralPath $sourcePath -PathType Leaf)) {
            Write-Output "proxy: $name missing, skipped $sourcePath"
            continue
        }
        $proxyPath = "$sourcePath.proxy.mp4"
        if (Test-ProxyFresh $sourcePath) {
            Write-Output "proxy: $name fresh, skipped $proxyPath"
            continue
        }
        $tempPath = "$proxyPath.partial.mp4"
        $arguments = @(
            "-y",
            "-hide_banner",
            "-loglevel", "error",
            "-i", $sourcePath,
            "-an",
            "-c:v", "libx264",
            "-preset", "veryfast",
            "-crf", "18",
            "-g", "1",
            "-pix_fmt", "yuv420p",
            "-keyint_min", "1",
            "-sc_threshold", "0",
            $tempPath
        )
        try {
            Invoke-Ffmpeg $arguments $tempPath
            Move-Item -LiteralPath $tempPath -Destination $proxyPath -Force
        } catch {
            if (Test-Path -LiteralPath $tempPath -PathType Leaf) {
                Remove-Item -LiteralPath $tempPath -Force
            }
            throw
        }
        $probe = Get-MediaProbe $proxyPath
        $item = Get-Item -LiteralPath $sourcePath
        $mtimeNs = ($item.LastWriteTimeUtc.ToFileTimeUtc() - 116444736000000000) * 100
        $stamp = [ordered]@{
            size = [long]$item.Length
            mtime_ns = [long]$mtimeNs
            proxy_width = [int]$probe["width"]
            encoder = "x264"
        }
        $stampPath = "$proxyPath.json"
        Write-TextFile $stampPath (($stamp | ConvertTo-Json -Compress -Depth 2) + [Environment]::NewLine)
        Write-Output ([string]::Format($invariant, "proxy: {0} {1} bytes width {2} stamp {3} {4}", $name, (Get-Item -LiteralPath $proxyPath).Length, $probe["width"], $stampPath, $proxyPath))
    }
}

function Add-ProjectProblems {
    param([string]$Name, [string]$Path, [System.Collections.ArrayList]$Problems, [int]$Version = 1, [int]$ExpectedTracks = 0, [int]$ExpectedClips = 0, [switch]$ProbeSources)
    try {
        $project = (Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json)
        $sources = @($project.sources)
        $tracks = @()
        if ($null -ne $project.PSObject.Properties["tracks"]) {
            $tracks = @($project.tracks)
        }
        $clips = @()
        if ($null -ne $project.PSObject.Properties["clips"]) {
            $clips = @($project.clips)
        }
        if ([int]$project.version -ne $Version) {
            [void]$Problems.Add("$Name version is $($project.version), expected $Version")
        }
        if ($sources.Count -eq 0) {
            [void]$Problems.Add("$Name has no sources")
        }
        foreach ($source in $sources) {
            $relative = [string]$source.path
            if ([string]::IsNullOrWhiteSpace($relative)) {
                [void]$Problems.Add("$Name has a source without a path")
                continue
            }
            $resolved = Resolve-UserPath $relative (Split-Path -Parent $Path)
            if (-not (Test-Path -LiteralPath $resolved -PathType Leaf)) {
                [void]$Problems.Add("$Name references missing media: $relative")
                continue
            }
            if ($ProbeSources) {
                try {
                    $probe = Get-MediaProbe $resolved
                    $spec = [ordered]@{
                        duration = [double]$source.duration
                        width = [int]$source.width
                        height = [int]$source.height
                        fps = [double]$source.fps
                    }
                    Add-ProbeProblems $relative $probe $spec $Problems
                } catch {
                    [void]$Problems.Add("$Name source $relative could not be probed: $($_.Exception.Message)")
                }
            }
        }
        if ($Version -ge 2) {
            if ($tracks.Count -eq 0) {
                [void]$Problems.Add("$Name has no tracks")
            }
            $clips = @()
            foreach ($track in $tracks) {
                $trackClips = @($track.clips)
                if ($trackClips.Count -eq 0) {
                    [void]$Problems.Add("$Name has a $($track.name) track with no clips")
                }
                $clips += $trackClips
            }
        }
        if ($clips.Count -eq 0) {
            [void]$Problems.Add("$Name has no clips")
        }
        if ($ExpectedTracks -gt 0 -and $tracks.Count -ne $ExpectedTracks) {
            [void]$Problems.Add("$Name has $($tracks.Count) tracks, expected $ExpectedTracks")
        }
        if ($ExpectedClips -gt 0 -and $clips.Count -ne $ExpectedClips) {
            [void]$Problems.Add("$Name has $($clips.Count) clips, expected $ExpectedClips")
        }
        foreach ($clip in $clips) {
            $segment = [int]$clip.recordingSegment
            if ($segment -lt 0 -or $segment -ge $sources.Count) {
                [void]$Problems.Add("$Name has a clip for missing source $segment")
            }
        }
        Write-Output ([string]::Format($invariant, "fixture: {0} {1} clips {2} sources {3} bytes {4}", $Name, $clips.Count, $sources.Count, (Get-Item -LiteralPath $Path).Length, $Path))
    } catch {
        [void]$Problems.Add("$Name does not parse: $($_.Exception.Message)")
    }
}

function Add-ManifestProblems {
    param([string]$ManifestPath, [string]$Dir, [System.Collections.ArrayList]$Problems)
    if (-not (Test-Path -LiteralPath $ManifestPath -PathType Leaf)) {
        [void]$Problems.Add("missing manifest: $ManifestPath")
        return
    }
    try {
        $manifest = (Get-Content -LiteralPath $ManifestPath -Raw | ConvertFrom-Json)
    } catch {
        [void]$Problems.Add("manifest does not parse: $($_.Exception.Message)")
        return
    }
    foreach ($entry in @($manifest.fixtures)) {
        $name = [string]$entry.name
        $path = Join-Path $Dir $name
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            [void]$Problems.Add("missing fixture: $path")
            continue
        }
        $length = (Get-Item -LiteralPath $path).Length
        if ($length -ne [long]$entry.bytes) {
            [void]$Problems.Add(("{0} size {1} bytes, manifest says {2}" -f $name, $length, $entry.bytes))
        }
        $hash = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($hash -ne [string]$entry.sha256) {
            [void]$Problems.Add(("{0} sha256 {1}, manifest says {2}" -f $name, $hash, $entry.sha256))
        }
    }
}

function New-CutProject {
    $sources = @()
    foreach ($name in @("sync-a-1080p60.mp4", "sync-b-1080p60.mp4")) {
        $sources += [ordered]@{
            path = $name
            duration = 30
            width = 1920
            height = 1080
            fps = 60
            hasAudio = $true
        }
    }
    $clips = @(
        [ordered]@{ recordingSegment = 0; timescale = 1; start = 0; end = 8; name = "same-source-a" },
        [ordered]@{ recordingSegment = 0; timescale = 1; start = 8; end = 14; name = "same-source-b" },
        [ordered]@{ recordingSegment = 1; timescale = 1; start = 2; end = 10; name = "source-change" }
    )
    $project = [ordered]@{
        version = 1
        name = "cut-project"
        sources = $sources
        clips = $clips
    }
    return ($project | ConvertTo-Json -Depth 6)
}

function New-TinyCutProject {
    $sources = @()
    foreach ($name in @("tiny-320x180-30.mp4", $tinyBarsFixture)) {
        $sources += [ordered]@{
            path = $name
            duration = 2
            width = 320
            height = 180
            fps = 30
            hasAudio = $true
        }
    }
    $clips = @(
        [ordered]@{ recordingSegment = 0; timescale = 1; start = 0; end = 1; name = "same-source" },
        [ordered]@{ recordingSegment = 0; timescale = 1; start = 1; end = 2; name = "same-source-boundary" },
        [ordered]@{ recordingSegment = 1; timescale = 1; start = 0; end = 1; name = "source-change" }
    )
    $project = [ordered]@{
        version = 1
        name = "cut-tiny-project"
        sources = $sources
        clips = $clips
    }
    return ($project | ConvertTo-Json -Depth 6)
}

function New-MultiTrackProject {
    $sources = @()
    foreach ($name in @("tiny-320x180-30.mp4", $tinyBarsFixture)) {
        $sources += [ordered]@{
            path = $name
            duration = 2
            width = 320
            height = 180
            fps = 30
            hasAudio = $true
        }
    }
    $sources[0]["cursorSamples"] = @(
        @(0.0, 0.2, 0.45), @(0.2, 0.25, 0.46), @(0.4, 0.35, 0.5), @(0.6, 0.45, 0.55),
        @(0.8, 0.55, 0.6), @(1.0, 0.65, 0.62), @(1.2, 0.75, 0.6), @(1.4, 0.8, 0.55),
        @(1.6, 0.7, 0.5), @(1.8, 0.55, 0.45), @(2.0, 0.45, 0.4)
    )
    $sources[0]["cursorClicks"] = @(, @(0.8, 0))
    $tracks = @(
        [ordered]@{
            kind = "media"
            name = "Video 1"
            clips = @([ordered]@{ recordingSegment = 0; timescale = 1; start = 0; end = 2; name = "base" })
            gain = 1
        },
        [ordered]@{
            kind = "media"
            name = "Video 2"
            clips = @([ordered]@{
                recordingSegment = 1
                timescale = 1
                start = 0
                end = 2
                name = "overlay"
                effects = @([ordered]@{ id = "grade"; version = 1; params = @(0.5, 1.2, 0.8, 0) })
            })
            gain = 1
        },
        [ordered]@{
            kind = "audio"
            name = "Music"
            clips = @([ordered]@{ recordingSegment = 0; timescale = 1; start = 0; end = 2 })
            gain = 0.5
        },
        [ordered]@{
            kind = "audio"
            name = "Voice"
            clips = @([ordered]@{ recordingSegment = 1; timescale = 1; start = 0; end = 2 })
            gain = 0.75
        }
    )
    $project = [ordered]@{
        version = 4
        name = "multi-track-project"
        sources = $sources
        tracks = $tracks
        zoomRegions = @([ordered]@{ start = 0.2; end = 1.8; amount = 2 })
    }
    return ($project | ConvertTo-Json -Depth 8)
}

function New-ProjectSource {
    param([string]$Name)
    $spec = $videoFixtures | Where-Object { $_["name"] -eq $Name } | Select-Object -First 1
    if ($null -eq $spec) {
        throw "the fixture spec for $Name is missing from the video fixtures"
    }
    return [ordered]@{
        path = $Name
        duration = $spec["duration"]
        width = $spec["width"]
        height = $spec["height"]
        fps = $spec["fps"]
        hasAudio = $true
    }
}

function New-MixedResProject {
    $sources = @(
        (New-ProjectSource "tiny-320x180-30.mp4"),
        (New-ProjectSource "bars-1080p60.mp4")
    )
    $tracks = @(
        [ordered]@{
            kind = "media"
            name = "Video 1"
            clips = @([ordered]@{ recordingSegment = 0; timescale = 1; start = 0; end = 2; name = "program" })
            gain = 1
        },
        [ordered]@{
            kind = "media"
            name = "Video 2"
            clips = @([ordered]@{
                recordingSegment = 1
                timescale = 1
                start = 0.25
                end = 2
                name = "overlay"
                effects = @([ordered]@{ id = "grade"; version = 1; params = @(0.5, 1.2, 0.8, 0) })
            })
            gain = 1
        }
    )
    $project = [ordered]@{
        version = 4
        name = "mixed-res-project"
        sources = $sources
        tracks = $tracks
    }
    return ($project | ConvertTo-Json -Depth 8)
}

function New-TransitionProject {
    $sources = @()
    foreach ($name in @("tiny-320x180-30.mp4", $tinyBarsFixture)) {
        $sources += [ordered]@{
            path = $name
            duration = 2
            width = 320
            height = 180
            fps = 30
            hasAudio = $true
        }
    }
    $tracks = @(
        [ordered]@{
            kind = "media"
            name = "Video 1"
            clips = @(
                [ordered]@{ recordingSegment = 0; timescale = 1; start = 0; end = 0.5; name = "base-a" },
                [ordered]@{
                    recordingSegment = 1
                    timescale = 1
                    start = 0.5
                    end = 2
                    name = "base-b"
                    transition = [ordered]@{ id = "crossfade"; version = 1; params = @(1.2) }
                    camera = [ordered]@{ id = "camera"; version = 1; params = @(1, 2, 0.5, 0.5) }
                }
            )
            gain = 1
        },
        [ordered]@{
            kind = "media"
            name = "Video 2"
            clips = @(
                [ordered]@{ recordingSegment = 1; timescale = 1; start = 0; end = 0.5; name = "overlay-a" },
                [ordered]@{
                    recordingSegment = 0
                    timescale = 1
                    start = 0.5
                    end = 2
                    name = "overlay-b"
                    transition = [ordered]@{ id = "crossfade"; version = 1; params = @(1.2) }
                }
            )
            gain = 1
        }
    )
    $project = [ordered]@{
        version = 5
        name = "transition-project"
        sources = $sources
        tracks = $tracks
    }
    return ($project | ConvertTo-Json -Depth 8)
}

$fixtureDir = Resolve-UserPath $Dir $studio
$ffmpeg = Resolve-Tool "ffmpeg" "CAP_FFMPEG" (Join-Path $studio "../../target/ffmpeg/bin/ffmpeg.exe")
$ffprobe = Resolve-Tool "ffprobe" "CAP_FFPROBE" (Join-Path $studio "../../target/ffmpeg/bin/ffprobe.exe")

if ($ProxiesOnly) {
    if (-not (Test-Path -LiteralPath $fixtureDir -PathType Container)) {
        throw "the fixtures directory does not exist: $fixtureDir (run scripts/fixtures.ps1 without -ProxiesOnly first)"
    }
    New-ProxySidecars $fixtureDir
    Write-Output "proxies ok: $fixtureDir"
    exit 0
}

if ($Verify) {
    $problems = New-Object System.Collections.ArrayList
    foreach ($spec in $videoFixtures) {
        $name = $spec["name"]
        $path = Join-Path $fixtureDir $name
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            [void]$problems.Add("missing fixture: $path")
            continue
        }
        try {
            $probe = Get-MediaProbe $path
        } catch {
            [void]$problems.Add("$name could not be probed: $($_.Exception.Message)")
            continue
        }
        Add-ProbeProblems $name $probe $spec $problems
        Write-Output ([string]::Format(
                $invariant,
                "fixture: {0} {1:N3}s {2}x{3} @{4:N2}fps {5} bytes {6}",
                $name,
                $probe["duration"],
                $probe["width"],
                $probe["height"],
                $probe["fps"],
                (Get-Item -LiteralPath $path).Length,
                $path))
    }

    $copyPath = Join-Path $fixtureDir $copyFixture
    if (-not (Test-Path -LiteralPath $copyPath -PathType Leaf)) {
        [void]$problems.Add("missing fixture: $copyPath")
    } else {
        try {
            $copyProbe = Get-MediaProbe $copyPath
            Add-ProbeProblems $copyFixture $copyProbe $syncSpec $problems
            Write-Output ([string]::Format(
                    $invariant,
                    "fixture: {0} {1:N3}s {2}x{3} @{4:N2}fps {5} bytes {6}",
                    $copyFixture,
                    $copyProbe["duration"],
                    $copyProbe["width"],
                    $copyProbe["height"],
                    $copyProbe["fps"],
                    (Get-Item -LiteralPath $copyPath).Length,
                    $copyPath))
        } catch {
            [void]$problems.Add("$copyFixture could not be probed: $($_.Exception.Message)")
        }
    }

    $projectPath = Join-Path $fixtureDir $projectFixture
    if (-not (Test-Path -LiteralPath $projectPath -PathType Leaf)) {
        [void]$problems.Add("missing fixture: $projectPath")
    } else {
        Add-ProjectProblems $projectFixture $projectPath $problems
    }

    $tinyProjectPath = Join-Path $fixtureDir $tinyProjectFixture
    if (-not (Test-Path -LiteralPath $tinyProjectPath -PathType Leaf)) {
        [void]$problems.Add("missing fixture: $tinyProjectPath")
    } else {
        Add-ProjectProblems $tinyProjectFixture $tinyProjectPath $problems
    }

    $multiTrackPath = Join-Path $fixtureDir $multiTrackProjectFixture
    if (-not (Test-Path -LiteralPath $multiTrackPath -PathType Leaf)) {
        [void]$problems.Add("missing fixture: $multiTrackPath")
    } else {
        Add-ProjectProblems $multiTrackProjectFixture $multiTrackPath $problems -Version 4 -ExpectedTracks 4 -ExpectedClips 4
    }

    $mixedPath = Join-Path $fixtureDir $mixedProjectFixture
    if (-not (Test-Path -LiteralPath $mixedPath -PathType Leaf)) {
        [void]$problems.Add("missing fixture: $mixedPath")
    } else {
        Add-ProjectProblems $mixedProjectFixture $mixedPath $problems -Version 4 -ExpectedTracks 2 -ExpectedClips 2 -ProbeSources
    }

    $transitionPath = Join-Path $fixtureDir $transitionProjectFixture
    if (-not (Test-Path -LiteralPath $transitionPath -PathType Leaf)) {
        [void]$problems.Add("missing fixture: $transitionPath")
    } else {
        Add-ProjectProblems $transitionProjectFixture $transitionPath $problems -Version 5 -ExpectedTracks 2 -ExpectedClips 4
    }

    Add-ManifestProblems (Join-Path $PSScriptRoot "fixtures.manifest.json") $fixtureDir $problems

    if ($problems.Count -gt 0) {
        foreach ($problem in $problems) {
            Write-Output "problem: $problem"
        }
        Write-Output "fixtures verify failed: $($problems.Count) problem(s) in $fixtureDir"
        exit 1
    }
    Write-Output "fixtures ok: $fixtureDir"
    exit 0
}

if (-not (Test-Path -LiteralPath $fixtureDir -PathType Container)) {
    New-Item -ItemType Directory -Force -Path $fixtureDir | Out-Null
}

foreach ($spec in $videoFixtures) {
    $name = $spec["name"]
    $path = Join-Path $fixtureDir $name
    $arguments = New-VideoArguments $spec $path
    if ((Test-Path -LiteralPath $path -PathType Leaf) -and -not $Force) {
        Write-Output "fixture: $name exists, skipped (use -Force to regenerate) $path"
        continue
    }
    Invoke-Ffmpeg $arguments $path
    $size = (Get-Item -LiteralPath $path).Length
    Write-Output ([string]::Format($invariant, "fixture: {0} generated {1} bytes {2}", $name, $size, $path))
}

$sourcePath = Join-Path $fixtureDir $syncSpec["name"]
$copyPath = Join-Path $fixtureDir $copyFixture
$copyCommand = "Copy-Item -LiteralPath " + (ConvertTo-QuotedArgument $sourcePath) + " -Destination " + (ConvertTo-QuotedArgument $copyPath) + " -Force"
if ((Test-Path -LiteralPath $copyPath -PathType Leaf) -and -not $Force) {
    Write-Output "fixture: $copyFixture exists, skipped (use -Force to regenerate) $copyPath"
} else {
    Copy-Item -LiteralPath $sourcePath -Destination $copyPath -Force
    Write-Output ([string]::Format($invariant, "fixture: {0} generated {1} bytes {2}", $copyFixture, (Get-Item -LiteralPath $copyPath).Length, $copyPath))
}

$projectPath = Join-Path $fixtureDir $projectFixture
if ((Test-Path -LiteralPath $projectPath -PathType Leaf) -and -not $Force) {
    Write-Output "fixture: $projectFixture exists, skipped (use -Force to regenerate) $projectPath"
} else {
    $projectJson = New-CutProject
    Write-TextFile $projectPath ($projectJson + [Environment]::NewLine)
    Write-Output ([string]::Format($invariant, "fixture: {0} generated {1} bytes {2}", $projectFixture, (Get-Item -LiteralPath $projectPath).Length, $projectPath))
}

$tinyProjectPath = Join-Path $fixtureDir $tinyProjectFixture
if ((Test-Path -LiteralPath $tinyProjectPath -PathType Leaf) -and -not $Force) {
    Write-Output "fixture: $tinyProjectFixture exists, skipped (use -Force to regenerate) $tinyProjectPath"
} else {
    $tinyProjectJson = New-TinyCutProject
    Write-TextFile $tinyProjectPath ($tinyProjectJson + [Environment]::NewLine)
    Write-Output ([string]::Format($invariant, "fixture: {0} generated {1} bytes {2}", $tinyProjectFixture, (Get-Item -LiteralPath $tinyProjectPath).Length, $tinyProjectPath))
}

$multiTrackPath = Join-Path $fixtureDir $multiTrackProjectFixture
if ((Test-Path -LiteralPath $multiTrackPath -PathType Leaf) -and -not $Force) {
    Write-Output "fixture: $multiTrackProjectFixture exists, skipped (use -Force to regenerate) $multiTrackPath"
} else {
    $multiTrackJson = New-MultiTrackProject
    Write-TextFile $multiTrackPath ($multiTrackJson + [Environment]::NewLine)
    Write-Output ([string]::Format($invariant, "fixture: {0} generated {1} bytes {2}", $multiTrackProjectFixture, (Get-Item -LiteralPath $multiTrackPath).Length, $multiTrackPath))
}

$transitionPath = Join-Path $fixtureDir $transitionProjectFixture
if ((Test-Path -LiteralPath $transitionPath -PathType Leaf) -and -not $Force) {
    Write-Output "fixture: $transitionProjectFixture exists, skipped (use -Force to regenerate) $transitionPath"
} else {
    $transitionJson = New-TransitionProject
    Write-TextFile $transitionPath ($transitionJson + [Environment]::NewLine)
    Write-Output ([string]::Format($invariant, "fixture: {0} generated {1} bytes {2}", $transitionProjectFixture, (Get-Item -LiteralPath $transitionPath).Length, $transitionPath))
}

$mixedPath = Join-Path $fixtureDir $mixedProjectFixture
if ((Test-Path -LiteralPath $mixedPath -PathType Leaf) -and -not $Force) {
    Write-Output "fixture: $mixedProjectFixture exists, skipped (use -Force to regenerate) $mixedPath"
} else {
    $mixedJson = New-MixedResProject
    Write-TextFile $mixedPath ($mixedJson + [Environment]::NewLine)
    Write-Output ([string]::Format($invariant, "fixture: {0} generated {1} bytes {2}", $mixedProjectFixture, (Get-Item -LiteralPath $mixedPath).Length, $mixedPath))
}

$manifestFixtures = New-Object System.Collections.ArrayList
$copyProbe = Get-MediaProbe $copyPath
foreach ($spec in $videoFixtures) {
    $name = $spec["name"]
    $path = Join-Path $fixtureDir $name
    $probe = Get-MediaProbe $path
    $arguments = New-VideoArguments $spec $path
    [void]$manifestFixtures.Add([ordered]@{
            name = $name
            bytes = (Get-Item -LiteralPath $path).Length
            sha256 = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
            duration = $probe["duration"]
            width = $probe["width"]
            height = $probe["height"]
            fps = $probe["fps"]
            command = ConvertTo-PortableCommand (ConvertTo-CommandLine $ffmpeg $arguments)
        })
    Write-Output ([string]::Format(
            $invariant,
            "fixture: {0} {1:N3}s {2}x{3} @{4:N2}fps {5} bytes {6}",
            $name,
            $probe["duration"],
            $probe["width"],
            $probe["height"],
            $probe["fps"],
            (Get-Item -LiteralPath $path).Length,
            $path))
}
[void]$manifestFixtures.Add([ordered]@{
        name = $copyFixture
        bytes = (Get-Item -LiteralPath $copyPath).Length
        sha256 = (Get-FileHash -LiteralPath $copyPath -Algorithm SHA256).Hash.ToLowerInvariant()
        duration = $copyProbe["duration"]
        width = $copyProbe["width"]
        height = $copyProbe["height"]
        fps = $copyProbe["fps"]
        command = ConvertTo-PortableCommand $copyCommand
    })
Write-Output ([string]::Format(
        $invariant,
        "fixture: {0} {1:N3}s {2}x{3} @{4:N2}fps {5} bytes {6}",
        $copyFixture,
        $copyProbe["duration"],
        $copyProbe["width"],
        $copyProbe["height"],
        $copyProbe["fps"],
        (Get-Item -LiteralPath $copyPath).Length,
        $copyPath))
[void]$manifestFixtures.Add([ordered]@{
        name = $projectFixture
        bytes = (Get-Item -LiteralPath $projectPath).Length
        sha256 = (Get-FileHash -LiteralPath $projectPath -Algorithm SHA256).Hash.ToLowerInvariant()
        command = "scripts/fixtures.ps1 New-CutProject"
    })
Write-Output ([string]::Format($invariant, "fixture: {0} {1} bytes {2}", $projectFixture, (Get-Item -LiteralPath $projectPath).Length, $projectPath))
[void]$manifestFixtures.Add([ordered]@{
        name = $tinyProjectFixture
        bytes = (Get-Item -LiteralPath $tinyProjectPath).Length
        sha256 = (Get-FileHash -LiteralPath $tinyProjectPath -Algorithm SHA256).Hash.ToLowerInvariant()
        command = "scripts/fixtures.ps1 New-TinyCutProject"
    })
Write-Output ([string]::Format($invariant, "fixture: {0} {1} bytes {2}", $tinyProjectFixture, (Get-Item -LiteralPath $tinyProjectPath).Length, $tinyProjectPath))
[void]$manifestFixtures.Add([ordered]@{
        name = $multiTrackProjectFixture
        bytes = (Get-Item -LiteralPath $multiTrackPath).Length
        sha256 = (Get-FileHash -LiteralPath $multiTrackPath -Algorithm SHA256).Hash.ToLowerInvariant()
        command = "scripts/fixtures.ps1 New-MultiTrackProject"
    })
Write-Output ([string]::Format($invariant, "fixture: {0} {1} bytes {2}", $multiTrackProjectFixture, (Get-Item -LiteralPath $multiTrackPath).Length, $multiTrackPath))
[void]$manifestFixtures.Add([ordered]@{
        name = $transitionProjectFixture
        bytes = (Get-Item -LiteralPath $transitionPath).Length
        sha256 = (Get-FileHash -LiteralPath $transitionPath -Algorithm SHA256).Hash.ToLowerInvariant()
        command = "scripts/fixtures.ps1 New-TransitionProject"
    })
Write-Output ([string]::Format($invariant, "fixture: {0} {1} bytes {2}", $transitionProjectFixture, (Get-Item -LiteralPath $transitionPath).Length, $transitionPath))
[void]$manifestFixtures.Add([ordered]@{
        name = $mixedProjectFixture
        bytes = (Get-Item -LiteralPath $mixedPath).Length
        sha256 = (Get-FileHash -LiteralPath $mixedPath -Algorithm SHA256).Hash.ToLowerInvariant()
        command = "scripts/fixtures.ps1 New-MixedResProject"
    })
Write-Output ([string]::Format($invariant, "fixture: {0} {1} bytes {2}", $mixedProjectFixture, (Get-Item -LiteralPath $mixedPath).Length, $mixedPath))
$generator = $PSCommandPath
if ($generator.StartsWith($studio, [StringComparison]::OrdinalIgnoreCase)) {
    $generator = $generator.Substring($studio.Length).TrimStart([char[]]@('\', '/')) -replace '\\', '/'
}
$manifest = [ordered]@{
    generator = $generator
    fixtures = $manifestFixtures.ToArray()
}
$manifestJson = $manifest | ConvertTo-Json -Depth 6
$manifestPath = Join-Path $fixtureDir "manifest.json"
Write-TextFile $manifestPath ($manifestJson + [Environment]::NewLine)
Write-Output "manifest: $manifestPath"
if ($UpdateManifest) {
    $committedManifestPath = Join-Path $PSScriptRoot "fixtures.manifest.json"
    Write-TextFile $committedManifestPath ($manifestJson + [Environment]::NewLine)
    Write-Output "manifest: $committedManifestPath"
}
New-ProxySidecars $fixtureDir
Write-Output "fixtures ok: $fixtureDir"
