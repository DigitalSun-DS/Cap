[CmdletBinding()]
param(
    [string]$Fixture = ".build/sync-fixture.mp4",
    [string]$CapProject,
    [string]$OpenProject,
    [switch]$SkipBuild,
    [switch]$SkipBenchmarks,
    [double]$PlayerSeconds = 10,
    [double]$AvSyncSeconds = 10,
    [double]$ExportBpp
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$studio = Split-Path -Parent $PSScriptRoot
$exe = Join-Path $studio ".build\cap-studio.exe"
$buildScript = Join-Path $studio "build.ps1"
$thresholdsPath = Join-Path $PSScriptRoot "thresholds.psd1"
$powershellExe = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
if (-not (Test-Path -LiteralPath $powershellExe)) {
    $powershellExe = "powershell.exe"
}
$taskkill = Join-Path $env:SystemRoot "System32\taskkill.exe"
if (-not (Test-Path -LiteralPath $taskkill)) {
    $taskkill = "taskkill.exe"
}
$invariant = [Globalization.CultureInfo]::InvariantCulture

$script:results = New-Object System.Collections.ArrayList
$script:runFailed = $false
$script:runDir = ""
$script:startedAt = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
$script:fixturePath = ""
$script:openProjectPath = ""
$script:capProjectPath = ""
$script:builtRelease = $false
$script:skipBuild = [bool]$SkipBuild
$script:skipBenchmarks = [bool]$SkipBenchmarks
$script:playerSeconds = $PlayerSeconds
$script:avSyncSeconds = $AvSyncSeconds
$script:exportBppText = "default (CQ/CRF)"
$script:thresholds = $null

function ConvertTo-WindowsArgument {
    param([string]$Value)
    if ($null -eq $Value -or $Value.Length -eq 0) {
        return '""'
    }
    if ($Value -notmatch '[\s"]') {
        return $Value
    }
    $builder = New-Object System.Text.StringBuilder
    [void]$builder.Append('"')
    $backslashes = 0
    foreach ($character in $Value.ToCharArray()) {
        if ($character -eq '\') {
            $backslashes += 1
            continue
        }
        if ($character -eq '"') {
            [void]$builder.Append('\' * ($backslashes * 2 + 1))
            [void]$builder.Append('"')
            $backslashes = 0
            continue
        }
        if ($backslashes -gt 0) {
            [void]$builder.Append('\' * $backslashes)
            $backslashes = 0
        }
        [void]$builder.Append($character)
    }
    if ($backslashes -gt 0) {
        [void]$builder.Append('\' * ($backslashes * 2))
    }
    [void]$builder.Append('"')
    return $builder.ToString()
}

function ConvertTo-InvariantDouble {
    param([string]$Text)
    return [double]::Parse($Text, [Globalization.NumberStyles]::Float, $invariant)
}

function ConvertTo-InvariantText {
    param([double]$Value)
    return $Value.ToString($invariant)
}

function Resolve-UserPath {
    param([string]$Path, [string]$Base)
    if ([IO.Path]::IsPathRooted($Path)) {
        return [IO.Path]::GetFullPath($Path)
    }
    return [IO.Path]::GetFullPath([IO.Path]::Combine($Base, $Path))
}

function Stop-CapStudioProcesses {
    $processes = Get-Process -Name "cap-studio" -ErrorAction SilentlyContinue
    foreach ($process in $processes) {
        & $taskkill /PID $process.Id /T /F 2>$null | Out-Null
    }
    $remaining = Get-Process -Name "cap-studio" -ErrorAction SilentlyContinue
    foreach ($process in $remaining) {
        try {
            $process.Kill()
        } catch {
        }
    }
}

function Read-LogText {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) {
        return ""
    }
    try {
        $text = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 -ErrorAction Stop
        if ($null -eq $text) {
            return ""
        }
        return [string]$text
    } catch {
        return ""
    }
}

function Find-Match {
    param([string]$Text, [string]$Pattern)
    return [regex]::Match($Text, $Pattern, [Text.RegularExpressions.RegexOptions]::Multiline)
}

function New-Validation {
    param(
        [bool]$Ok,
        [string]$Measured,
        [string]$Limit,
        [string]$Details = ""
    )
    return [pscustomobject]@{
        Ok       = $Ok
        Measured = $Measured
        Limit    = $Limit
        Details  = $Details
    }
}

function Add-Result {
    param(
        [string]$Check,
        [string]$Status,
        [string]$Measured,
        [string]$Limit,
        $Seconds,
        [string]$Details = ""
    )
    [void]$script:results.Add([pscustomobject]@{
        Check    = $Check
        Status   = $Status
        Measured = $Measured
        Limit    = $Limit
        Seconds  = $Seconds
        Details  = $Details
    })
    if ($Status -eq "FAIL") {
        $script:runFailed = $true
    }
}

function Invoke-ProcessWithTimeout {
    param(
        [string]$FilePath,
        [string[]]$Arguments,
        [string]$WorkingDirectory,
        [double]$TimeoutSeconds,
        [string]$StdOutPath,
        [string]$StdErrPath,
        [hashtable]$Environment
    )

    $stopwatch = [Diagnostics.Stopwatch]::StartNew()
    $savedEnvironment = @{}
    if ($null -ne $Environment) {
        foreach ($key in $Environment.Keys) {
            $savedEnvironment[$key] = [Environment]::GetEnvironmentVariable($key, "Process")
            $value = $Environment[$key]
            if ($null -eq $value) {
                [Environment]::SetEnvironmentVariable($key, $null, "Process")
            } else {
                [Environment]::SetEnvironmentVariable($key, [string]$value, "Process")
            }
        }
    }

    $process = $null
    $outTask = $null
    $errTask = $null
    $timedOut = $false
    $exitCode = $null
    $startError = ""

    try {
        $quotedArguments = @()
        foreach ($argument in $Arguments) {
            $quotedArguments += ConvertTo-WindowsArgument $argument
        }
        try {
            $startInfo = New-Object System.Diagnostics.ProcessStartInfo
            $startInfo.FileName = $FilePath
            $startInfo.Arguments = ($quotedArguments -join " ")
            $startInfo.WorkingDirectory = $WorkingDirectory
            $startInfo.UseShellExecute = $false
            $startInfo.RedirectStandardOutput = $true
            $startInfo.RedirectStandardError = $true
            $startInfo.CreateNoWindow = $true
            $process = New-Object System.Diagnostics.Process
            $process.StartInfo = $startInfo
            if (-not $process.Start()) {
                $startError = "the process did not start"
            } else {
                $outTask = $process.StandardOutput.ReadToEndAsync()
                $errTask = $process.StandardError.ReadToEndAsync()
            }
        } catch {
            $startError = $_.Exception.Message
        }

        if ($null -ne $process -and $startError -eq "") {
            try {
                $timeoutMilliseconds = [int][Math]::Ceiling($TimeoutSeconds * 1000.0)
                if (-not $process.WaitForExit($timeoutMilliseconds)) {
                    $timedOut = $true
                    & $taskkill /PID $process.Id /T /F 2>$null | Out-Null
                    try {
                        if (-not $process.HasExited) {
                            $process.Kill()
                        }
                    } catch {
                    }
                    [void]$process.WaitForExit(5000)
                    Stop-CapStudioProcesses
                } else {
                    try {
                        $process.WaitForExit()
                        $process.Refresh()
                        $exitCode = $process.ExitCode
                    } catch {
                        $exitCode = $null
                    }
                }
            } catch {
                $startError = $_.Exception.Message
                & $taskkill /PID $process.Id /T /F 2>$null | Out-Null
            }
        }
    } finally {
        if ($null -ne $outTask) {
            $stdoutText = ""
            try {
                if ($outTask.Wait(5000)) {
                    $stdoutText = [string]$outTask.GetAwaiter().GetResult()
                }
            } catch {
            }
            try {
                [IO.File]::WriteAllText($StdOutPath, $stdoutText, [Text.Encoding]::UTF8)
            } catch {
            }
        }
        if ($null -ne $errTask) {
            $stderrText = ""
            try {
                if ($errTask.Wait(5000)) {
                    $stderrText = [string]$errTask.GetAwaiter().GetResult()
                }
            } catch {
            }
            try {
                [IO.File]::WriteAllText($StdErrPath, $stderrText, [Text.Encoding]::UTF8)
            } catch {
            }
        }
        if ($null -ne $process) {
            $process.Dispose()
        }
        foreach ($key in $savedEnvironment.Keys) {
            [Environment]::SetEnvironmentVariable($key, $savedEnvironment[$key], "Process")
        }
    }

    $stopwatch.Stop()
    return [pscustomobject]@{
        Started  = ($null -ne $process) -and ($startError -eq "")
        TimedOut = $timedOut
        ExitCode = $exitCode
        Seconds  = $stopwatch.Elapsed.TotalSeconds
        Error    = $startError
    }
}

function Test-SmokeOutput {
    param([string]$Out, [string]$Err, [hashtable]$Context)
    if (-not (Find-Match $Out '(?m)^smoke ok:').Success) {
        return New-Validation -Ok $false -Measured "no success line" -Limit "-" -Details "smoke did not print its success line"
    }
    return New-Validation -Ok $true -Measured "window rendered" -Limit "-"
}

function Test-TimelineOutput {
    param([string]$Out, [string]$Err, [hashtable]$Context)
    $failure = Find-Match $Err '(?m)^timeline-test:'
    if ($failure.Success) {
        return New-Validation -Ok $false -Measured "failed" -Limit "-" -Details $failure.Value.Trim()
    }
    $line = Find-Match $Out '(?m)^timeline-test ok'
    if (-not $line.Success) {
        return New-Validation -Ok $false -Measured "no success line" -Limit "-" -Details "timeline test did not print ok"
    }
    $duration = Find-Match $Out '(?m)^timeline-test ok\s+\S+\s+([0-9.]+)'
    $measured = "ok"
    if ($duration.Success) {
        $measured = "duration $($duration.Groups[1].Value) s"
    }
    return New-Validation -Ok $true -Measured $measured -Limit "-"
}

function Test-DecodeOutput {
    param([string]$Out, [string]$Err, [hashtable]$Context)
    $failure = Find-Match $Err '(?m)^decode-test:'
    if ($failure.Success) {
        return New-Validation -Ok $false -Measured "failed" -Limit "-" -Details $failure.Value.Trim()
    }
    if (-not (Find-Match $Out '(?m)^decode-test ok').Success) {
        return New-Validation -Ok $false -Measured "no success line" -Limit "-" -Details "decode test did not print ok"
    }
    $frames = [regex]::Matches($Out, '(?m)^decode-test frame ').Count
    $cache = Find-Match $Out '(?m)^decode-test cache ms\s+([0-9.]+)'
    $measured = "$frames frames"
    if ($cache.Success) {
        $measured += ", cache $($cache.Groups[1].Value) ms"
    }
    return New-Validation -Ok $true -Measured $measured -Limit "-"
}

function Test-DecodeCompareOutput {
    param([string]$Out, [string]$Err, [hashtable]$Context)
    $failure = Find-Match $Err '(?m)^decode-compare:'
    if ($failure.Success) {
        return New-Validation -Ok $false -Measured "failed" -Limit "-" -Details $failure.Value.Trim()
    }
    $summary = Find-Match $Out '(?m)^decode-compare worst rmse ([0-9.]+) allowance ([0-9.]+)'
    if (-not $summary.Success) {
        return New-Validation -Ok $false -Measured "no rmse summary" -Limit "-" -Details "decode compare did not print a worst-rmse summary"
    }
    $rmse = ConvertTo-InvariantDouble $summary.Groups[1].Value
    $allowance = ConvertTo-InvariantDouble $summary.Groups[2].Value
    if (-not (Find-Match $Out '(?m)^decode-compare ok').Success) {
        return New-Validation -Ok $false -Measured "rmse $rmse" -Limit "<= $allowance" -Details "decode compare did not print ok"
    }
    if ($rmse -gt $allowance) {
        return New-Validation -Ok $false -Measured "rmse $rmse" -Limit "<= $allowance" -Details "rmse above the app's printed allowance"
    }
    return New-Validation -Ok $true -Measured "rmse $rmse" -Limit "<= $allowance"
}

function Test-ScrubOutput {
    param([string]$Out, [string]$Err, [hashtable]$Context)
    $missed = Find-Match $Err '(?m)^bench_wait_frame missed'
    if ($missed.Success) {
        return New-Validation -Ok $false -Measured "missed frame" -Limit "-" -Details $missed.Value.Trim()
    }
    $failure = Find-Match $Err '(?m)^scrub-benchmark:'
    if ($failure.Success) {
        return New-Validation -Ok $false -Measured "failed" -Limit "-" -Details $failure.Value.Trim()
    }
    $summary = Find-Match $Out '(?m)^scrub-benchmark dragMedianMs=([0-9.]+) dragP95Ms=([0-9.]+) requests=(\d+) restarts=(\d+) seeks=(\d+) decoder=(\w+)'
    if (-not $summary.Success) {
        return New-Validation -Ok $false -Measured "no drag summary" -Limit "-" -Details "scrub benchmark returned before its drag summary"
    }

    $median = ConvertTo-InvariantDouble $summary.Groups[1].Value
    $p95 = ConvertTo-InvariantDouble $summary.Groups[2].Value
    $requests = [int]$summary.Groups[3].Value
    $decoder = $summary.Groups[6].Value
    $expectedDecoder = [string]$Context.ExpectedDecoder
    $p95Limit = [double]$Context.P95Limit
    $seekGate = [double]$Context.SeekGateMs

    $maxSeek = 0.0
    $regions = [regex]::Matches($Out, '(?m)^scrub-benchmark region at=[0-9.]+ seekMs=([0-9.]+) ')
    foreach ($region in $regions) {
        $seek = ConvertTo-InvariantDouble $region.Groups[1].Value
        if ($seek -gt $maxSeek) {
            $maxSeek = $seek
        }
    }

    $details = @()
    if ($decoder -ne $expectedDecoder) {
        $details += "decoder=$decoder, expected=$expectedDecoder"
    }
    if ($p95 -gt $p95Limit) {
        $details += "p95 $p95 ms > $p95Limit ms"
    }
    if ($seekGate -gt 0 -and $maxSeek -gt $seekGate) {
        $details += "region seek $maxSeek ms > $seekGate ms"
    }

    $measured = "p95 $p95 ms (median $median), $requests req, $decoder, max seek $maxSeek ms"
    $limitText = "p95 <= $p95Limit ms"
    if ($seekGate -gt 0) {
        $limitText += ", seek <= $seekGate ms"
    }
    return New-Validation -Ok ($details.Count -eq 0) -Measured $measured -Limit $limitText -Details ($details -join "; ")
}

function Test-PlayerOutput {
    param([string]$Out, [string]$Err, [hashtable]$Context)
    $failure = Find-Match $Err '(?m)^player-test:'
    if ($failure.Success) {
        return New-Validation -Ok $false -Measured "failed" -Limit "-" -Details $failure.Value.Trim()
    }
    $stdoutFailure = Find-Match $Out '(?m)^player-test(:| needs|could not)'
    if ($stdoutFailure.Success) {
        return New-Validation -Ok $false -Measured "failed" -Limit "-" -Details $stdoutFailure.Value.Trim()
    }
    $line = Find-Match $Out '(?m)^player-test frames=(\d+) fps=([0-9.]+)[^\r\n]*\bdrops=(\d+)[^\r\n]*\berror=(\w+)'
    if (-not $line.Success) {
        return New-Validation -Ok $false -Measured "no player summary" -Limit "-" -Details "player test did not print frames/fps/drops"
    }
    $frames = [int]$line.Groups[1].Value
    $fps = ConvertTo-InvariantDouble $line.Groups[2].Value
    $drops = [int]$line.Groups[3].Value
    $errorText = $line.Groups[4].Value

    $expectedLine = Find-Match $Out '(?m)^player-test expectedFps=([0-9.]+)'
    if (-not $expectedLine.Success) {
        return New-Validation -Ok $false -Measured "no expected fps" -Limit "-" -Details "player test did not print expectedFps"
    }
    $expectedFps = ConvertTo-InvariantDouble $expectedLine.Groups[1].Value

    if (-not (Find-Match $Out '(?m)^player-test ok').Success) {
        return New-Validation -Ok $false -Measured "fps $fps, drops $drops" -Limit "-" -Details "player test did not print ok"
    }

    $tolerancePct = [double]$Context.FpsTolerancePct
    $maxDrops = [int]$Context.MaxDrops
    $floor = $expectedFps * (1.0 - $tolerancePct / 100.0)
    $shortfallPct = 0.0
    if ($expectedFps -gt 0) {
        $shortfallPct = [Math]::Max(0.0, ($expectedFps - $fps) / $expectedFps * 100.0)
    }

    $details = @()
    if ($fps -lt $floor) {
        $details += "fps $fps < $floor (expected $expectedFps, shortfall $shortfallPct%, tolerance $tolerancePct%)"
    }
    if ($drops -gt $maxDrops) {
        $details += "drops $drops > $maxDrops"
    }
    if ($errorText -match '^(true|1)$') {
        $details += "error=$errorText"
    }

    $measured = "fps $fps/$expectedFps, drops $drops, frames $frames"
    $limitText = "fps >= $floor, drops <= $maxDrops"
    return New-Validation -Ok ($details.Count -eq 0) -Measured $measured -Limit $limitText -Details ($details -join "; ")
}

function Test-PlayerSeekOutput {
    param([string]$Out, [string]$Err, [hashtable]$Context)
    $failure = Find-Match $Err '(?m)^player-seek-test:'
    if ($failure.Success) {
        return New-Validation -Ok $false -Measured "failed" -Limit "-" -Details $failure.Value.Trim()
    }
    $stdoutFailure = Find-Match $Out '(?m)^player-seek-test (needs|could not)'
    if ($stdoutFailure.Success) {
        return New-Validation -Ok $false -Measured "failed" -Limit "-" -Details $stdoutFailure.Value.Trim()
    }
    $line = Find-Match $Out '(?m)^player-seek-test target=([0-9.]+) expected=([0-9.]+) presented=([0-9.]+) frame=(\w+) error=(\w+)'
    if (-not $line.Success) {
        return New-Validation -Ok $false -Measured "no seek summary" -Limit "-" -Details "player seek test did not print target/expected/presented"
    }
    $expected = ConvertTo-InvariantDouble $line.Groups[2].Value
    $presented = ConvertTo-InvariantDouble $line.Groups[3].Value
    $frameText = $line.Groups[4].Value
    $errorText = $line.Groups[5].Value

    if (-not (Find-Match $Out '(?m)^player-seek-test ok').Success) {
        return New-Validation -Ok $false -Measured "presented $presented s" -Limit "-" -Details "player seek test did not print ok"
    }

    $tolerance = [double]$Context.ToleranceSeconds
    $delta = [Math]::Abs($presented - $expected)
    $details = @()
    if ($frameText -notmatch '^(true|1)$') {
        $details += "frame=$frameText"
    }
    if ($errorText -match '^(true|1)$') {
        $details += "error=$errorText"
    }
    if ($delta -gt $tolerance) {
        $details += "delta $delta s > $tolerance s"
    }

    $measured = "frame=$frameText, delta $($delta * 1000) ms, presented $presented s"
    $limitText = "delta <= $($tolerance * 1000) ms, frame=true"
    return New-Validation -Ok ($details.Count -eq 0) -Measured $measured -Limit $limitText -Details ($details -join "; ")
}

function Test-AvSyncOutput {
    param([string]$Out, [string]$Err, [hashtable]$Context)
    $failure = Find-Match $Err '(?m)^av-sync-test:'
    if ($failure.Success) {
        return New-Validation -Ok $false -Measured "failed" -Limit "-" -Details $failure.Value.Trim()
    }
    $stdoutFailure = Find-Match $Out '(?m)^av-sync-test(:| needs|could not)'
    if ($stdoutFailure.Success) {
        return New-Validation -Ok $false -Measured "failed" -Limit "-" -Details $stdoutFailure.Value.Trim()
    }

    $failLine = Find-Match $Out '(?m)^av-sync-test fail:'
    if (-not $failLine.Success) {
        $failLine = Find-Match $Err '(?m)^av-sync-test fail:'
    }

    $line = Find-Match $Out '(?m)^av-sync-test audioClockMs=([0-9.]+) videoFollowMs=([0-9.]+) pauseAudioMs=([0-9.]+) pauseVideoMs=([0-9.]+) cutAudioMs=([0-9.]+) cutVideoMs=([0-9.]+) cutGapMs=([0-9.]+) audioLimit=([0-9.]+) videoLimit=([0-9.]+)'
    if (-not $line.Success) {
        $details = "av-sync test did not print its final summary"
        if ($failLine.Success) {
            $details = $failLine.Value.Trim()
        }
        return New-Validation -Ok $false -Measured "no sync summary" -Limit "-" -Details $details
    }

    $audioClockMs = ConvertTo-InvariantDouble $line.Groups[1].Value
    $videoFollowMs = ConvertTo-InvariantDouble $line.Groups[2].Value
    $pauseAudioMs = ConvertTo-InvariantDouble $line.Groups[3].Value
    $pauseVideoMs = ConvertTo-InvariantDouble $line.Groups[4].Value
    $cutAudioMs = ConvertTo-InvariantDouble $line.Groups[5].Value
    $cutVideoMs = ConvertTo-InvariantDouble $line.Groups[6].Value
    $cutGapMs = ConvertTo-InvariantDouble $line.Groups[7].Value

    $audioLimit = [double]$Context.AudioLimitMs
    $videoLimit = [double]$Context.VideoLimitMs
    $measured = "audio clock/pause/cut $audioClockMs/$pauseAudioMs/$cutAudioMs ms, video follow/pause/cut $videoFollowMs/$pauseVideoMs/$cutVideoMs ms, gap $cutGapMs ms"
    $limitText = "audio clock/pause/cut <= $audioLimit ms, video follow/pause/cut <= $videoLimit ms"

    $details = @()
    if ($failLine.Success) {
        $details += $failLine.Value.Trim()
    }
    if ($audioClockMs -gt $audioLimit) {
        $details += "audio clock $audioClockMs ms > $audioLimit ms"
    }
    if ($pauseAudioMs -gt $audioLimit) {
        $details += "pause audio $pauseAudioMs ms > $audioLimit ms"
    }
    if ($cutAudioMs -gt $audioLimit) {
        $details += "cut audio $cutAudioMs ms > $audioLimit ms"
    }
    if ($videoFollowMs -gt $videoLimit) {
        $details += "video follow $videoFollowMs ms > $videoLimit ms"
    }
    if ($pauseVideoMs -gt $videoLimit) {
        $details += "pause video $pauseVideoMs ms > $videoLimit ms"
    }
    if ($cutVideoMs -gt $videoLimit) {
        $details += "cut video $cutVideoMs ms > $videoLimit ms"
    }
    if (-not (Find-Match $Out '(?m)^av-sync-test ok').Success -and -not $failLine.Success) {
        $details += "av-sync test did not print ok"
    }

    return New-Validation -Ok ($details.Count -eq 0) -Measured $measured -Limit $limitText -Details ($details -join "; ")
}

function Test-ExportOutput {
    param([string]$Out, [string]$Err, [hashtable]$Context)
    $failure = Find-Match $Err '(?m)^export-test(?! ok )'
    if ($failure.Success) {
        return New-Validation -Ok $false -Measured "failed" -Limit "-" -Details $failure.Value.Trim()
    }
    $line = Find-Match $Out '(?m)^export-test ok (.+?) duration ([0-9.]+) size (\d+) (\d+) fps ([0-9.]+) audio (\w+)'
    if (-not $line.Success) {
        return New-Validation -Ok $false -Measured "no export summary" -Limit "-" -Details "export test did not print its ok summary"
    }

    $outputPath = $line.Groups[1].Value
    $duration = ConvertTo-InvariantDouble $line.Groups[2].Value
    $width = [int]$line.Groups[3].Value
    $height = [int]$line.Groups[4].Value
    $fps = ConvertTo-InvariantDouble $line.Groups[5].Value
    $audio = $line.Groups[6].Value

    $details = @()
    $outputExists = Test-Path -LiteralPath $outputPath -PathType Leaf
    if (-not $outputExists -and -not [IO.Path]::IsPathRooted($outputPath)) {
        $resolved = [IO.Path]::GetFullPath([IO.Path]::Combine([string]$Context.Studio, $outputPath))
        $outputExists = Test-Path -LiteralPath $resolved -PathType Leaf
        if ($outputExists) {
            $outputPath = $resolved
        }
    }
    if (-not $outputExists) {
        $details += "output file missing: $outputPath"
    }
    if ($duration -le 0) {
        $details += "duration $duration s"
    }
    if ($width -le 0 -or $height -le 0) {
        $details += "size ${width}x${height}"
    }
    if ($fps -le 0) {
        $details += "fps $fps"
    }

    $wallSeconds = [double]$Context.Seconds
    $maxWall = [double]$Context.MaxWallSeconds
    if ($maxWall -gt 0 -and $wallSeconds -gt $maxWall) {
        $details += "wall $wallSeconds s > $maxWall s"
    }

    $wallText = [Math]::Round($wallSeconds, 1)
    $measured = "wall $wallText s, duration $duration s, ${width}x${height} @ $fps fps, audio=$audio"
    $limitText = "wall report only"
    if ($maxWall -gt 0) {
        $limitText = "wall <= $maxWall s"
    }
    return New-Validation -Ok ($details.Count -eq 0) -Measured $measured -Limit $limitText -Details ($details -join "; ")
}

function Invoke-CapCheck {
    param(
        [string]$Name,
        [string]$Label,
        [string[]]$Arguments,
        [double]$TimeoutSeconds,
        [hashtable]$Environment,
        [string]$Validator,
        [hashtable]$Context,
        [int]$Index,
        [int]$Total
    )

    Write-Host ("[{0}/{1}] {2}" -f $Index, $Total, $Label)
    $stdoutPath = Join-Path $script:runDir "${Name}.out.log"
    $stderrPath = Join-Path $script:runDir "${Name}.err.log"

    Stop-CapStudioProcesses
    try {
        $run = Invoke-ProcessWithTimeout -FilePath $exe -Arguments $Arguments -WorkingDirectory $studio -TimeoutSeconds $TimeoutSeconds -StdOutPath $stdoutPath -StdErrPath $stderrPath -Environment $Environment
        if ($run.TimedOut) {
            Add-Result -Check $Name -Status "FAIL" -Measured "timeout" -Limit "-" -Seconds $run.Seconds -Details ("timed out after {0:0} s" -f $TimeoutSeconds)
            return
        }
        if (-not $run.Started) {
            Add-Result -Check $Name -Status "FAIL" -Measured "not started" -Limit "-" -Seconds $run.Seconds -Details $run.Error
            return
        }
        if ($null -eq $run.ExitCode -or $run.ExitCode -ne 0) {
            $exitText = "exit code unavailable"
            if ($null -ne $run.ExitCode) {
                $exitText = "exit code $($run.ExitCode)"
            }
            Add-Result -Check $Name -Status "FAIL" -Measured $exitText -Limit "-" -Seconds $run.Seconds -Details "see ${Name}.out.log and ${Name}.err.log"
            return
        }

        $outText = Read-LogText $stdoutPath
        $errText = Read-LogText $stderrPath
        $Context["Seconds"] = $run.Seconds
        $validation = $null
        try {
            $validation = & $Validator $outText $errText $Context
        } catch {
            Add-Result -Check $Name -Status "FAIL" -Measured "parse error" -Limit "-" -Seconds $run.Seconds -Details $_.Exception.Message
            return
        }
        if ($null -eq $validation) {
            Add-Result -Check $Name -Status "FAIL" -Measured "no validation" -Limit "-" -Seconds $run.Seconds -Details "validator returned no result"
            return
        }
        if (-not $validation.Ok) {
            Add-Result -Check $Name -Status "FAIL" -Measured $validation.Measured -Limit $validation.Limit -Seconds $run.Seconds -Details $validation.Details
            return
        }
        Add-Result -Check $Name -Status "PASS" -Measured $validation.Measured -Limit $validation.Limit -Seconds $run.Seconds -Details $validation.Details
    } finally {
        Stop-CapStudioProcesses
    }
}

function Format-Cell {
    param([string]$Text, [int]$Width)
    if ($null -eq $Text) {
        return ""
    }
    if ($Text.Length -le $Width) {
        return $Text
    }
    if ($Width -le 3) {
        return $Text.Substring(0, $Width)
    }
    return $Text.Substring(0, $Width - 3) + "..."
}

function Format-ResultTable {
    param($Results)
    $lines = @()
    $lines += ("{0,-14} {1,-6} {2,5} {3,-32} {4,-18}" -f "CHECK", "RESULT", "SEC", "MEASURED", "LIMIT")
    $lines += ("{0,-14} {1,-6} {2,5} {3,-32} {4,-18}" -f ("-" * 14), ("-" * 6), ("-" * 5), ("-" * 32), ("-" * 18))
    foreach ($result in $Results) {
        $secondsText = "-"
        if ($null -ne $result.Seconds) {
            $secondsText = "{0:0.0}" -f [double]$result.Seconds
        }
        $lines += ("{0,-14} {1,-6} {2,5} {3,-32} {4,-18}" -f $result.Check, $result.Status, $secondsText, (Format-Cell $result.Measured 32), (Format-Cell $result.Limit 18))
    }
    return $lines
}

function Write-Summary {
    param([string]$RunDirectory)

    $buildText = "not completed"
    if ($script:builtRelease) {
        $buildText = "Release (build.ps1 -Release -NoRun)"
    } elseif ($script:skipBuild) {
        $buildText = "skipped (-SkipBuild; existing binary, build mode not verified)"
    }

    $projectText = "none (fixture)"
    if ($script:openProjectPath -ne "") {
        $projectText = "open project $($script:openProjectPath)"
    } elseif ($script:capProjectPath -ne "") {
        $projectText = "Cap project $($script:capProjectPath)"
    }

    $lines = @()
    $lines += "Cap Studio headless checks"
    $lines += "Started: $script:startedAt"
    $lines += "Machine: $env:COMPUTERNAME ($([Environment]::OSVersion.VersionString))"
    $lines += "PowerShell: $($PSVersionTable.PSVersion)"
    $lines += "Studio: $studio"
    $lines += "Build: $buildText"
    $lines += "Fixture: $script:fixturePath"
    $lines += "Project: $projectText"
    $lines += "PlayerSeconds: $script:playerSeconds"
    $lines += "AvSyncSeconds: $script:avSyncSeconds"
    $lines += "ExportBpp: $script:exportBppText"
    $lines += "Benchmarks: $(if ($script:skipBenchmarks) { 'skipped (-SkipBenchmarks)' } else { 'run' })"
    $lines += "Thresholds: $thresholdsPath"
    $lines += ""
    $lines += @(Format-ResultTable $script:results)
    $lines += ""
    $lines += "Details:"
    $detailCount = 0
    foreach ($result in $script:results) {
        if ($null -ne $result.Details -and $result.Details -ne "") {
            $lines += ("  {0} {1}: {2}" -f $result.Status, $result.Check, $result.Details)
            $detailCount += 1
        }
    }
    if ($detailCount -eq 0) {
        $lines += "  none"
    }
    $lines += ""
    $lines += "Logs:"
    $logFiles = Get-ChildItem -LiteralPath $RunDirectory -Filter "*.log" -ErrorAction SilentlyContinue | Sort-Object Name
    if ($null -eq $logFiles) {
        $lines += "  none"
    } else {
        foreach ($file in $logFiles) {
            $lines += "  $($file.Name)"
        }
    }
    $lines += ""
    $lines += "Caveat: $($script:thresholds.Caveat)"
    $overall = "PASS"
    if ($script:runFailed) {
        $overall = "FAIL"
    }
    $lines += "Overall: $overall"

    $summaryPath = Join-Path $RunDirectory "summary.txt"
    [IO.File]::WriteAllLines($summaryPath, [string[]]$lines, [Text.Encoding]::UTF8)
}

$thresholds = $null
try {
    $thresholds = Import-PowerShellDataFile -Path $thresholdsPath
} catch {
    Write-Host "check.ps1: could not read ${thresholdsPath}: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
$script:thresholds = $thresholds

function Get-ThresholdValue {
    param([hashtable]$Table, [string]$Key)
    if (-not $Table.ContainsKey($Key)) {
        throw "thresholds.psd1 is missing '$Key'"
    }
    return $Table[$Key]
}

try {
    $mfP95 = [double](Get-ThresholdValue $thresholds "MfDragP95Ms")
    $ffmpegP95 = [double](Get-ThresholdValue $thresholds "FfmpegDragP95Ms")
    $fpsTolerance = [double](Get-ThresholdValue $thresholds "PlayerFpsTolerancePct")
    $playerMaxDrops = [int](Get-ThresholdValue $thresholds "PlayerMaxDrops")
    $seekTolerance = [double](Get-ThresholdValue $thresholds "PlayerSeekToleranceSeconds")
    $avAudioLimit = [double](Get-ThresholdValue $thresholds "AvSyncAudioLimitMs")
    $avVideoLimit = [double](Get-ThresholdValue $thresholds "AvSyncVideoLimitMs")
    $seekGate = [double](Get-ThresholdValue $thresholds "ScrubSeekGateMs")
    $exportMaxWall = [double](Get-ThresholdValue $thresholds "ExportMaxWallSeconds")
    $benchSteps = [int](Get-ThresholdValue $thresholds "BenchSteps")
    $benchStepFrames = [int](Get-ThresholdValue $thresholds "BenchStepFrames")
    $buildTimeout = [double](Get-ThresholdValue $thresholds "BuildTimeoutSeconds")
    $smokeTimeout = [double](Get-ThresholdValue $thresholds "SmokeTimeoutSeconds")
    $timelineTimeout = [double](Get-ThresholdValue $thresholds "TimelineTimeoutSeconds")
    $decodeTimeout = [double](Get-ThresholdValue $thresholds "DecodeTimeoutSeconds")
    $decodeCompareTimeout = [double](Get-ThresholdValue $thresholds "DecodeCompareTimeoutSeconds")
    $scrubTimeout = [double](Get-ThresholdValue $thresholds "ScrubTimeoutSeconds")
    $playerTimeoutBase = [double](Get-ThresholdValue $thresholds "PlayerTimeoutBaseSeconds")
    $avSyncTimeoutBase = [double](Get-ThresholdValue $thresholds "AvSyncTimeoutBaseSeconds")
    $playerSeekTimeout = [double](Get-ThresholdValue $thresholds "PlayerSeekTimeoutSeconds")
    $exportTimeout = [double](Get-ThresholdValue $thresholds "ExportTimeoutSeconds")

    if ($mfP95 -le 0 -or $ffmpegP95 -le 0) { throw "scrub p95 thresholds must be positive" }
    if ($fpsTolerance -lt 0 -or $fpsTolerance -ge 100) { throw "PlayerFpsTolerancePct must be between 0 and 100" }
    if ($playerMaxDrops -lt 0) { throw "PlayerMaxDrops must be zero or greater" }
    if ($seekTolerance -le 0) { throw "PlayerSeekToleranceSeconds must be positive" }
    if ($avAudioLimit -le 0 -or $avVideoLimit -le 0) { throw "A/V sync limits must be positive" }
    if ($seekGate -lt 0 -or $exportMaxWall -lt 0) { throw "optional gates must be zero or greater" }
    if ($benchSteps -lt 1 -or $benchStepFrames -lt 1) { throw "benchmark steps must be at least one" }
    $timeouts = @($buildTimeout, $smokeTimeout, $timelineTimeout, $decodeTimeout, $decodeCompareTimeout, $scrubTimeout, $playerTimeoutBase, $avSyncTimeoutBase, $playerSeekTimeout, $exportTimeout)
    foreach ($timeout in $timeouts) {
        if ($timeout -le 0) { throw "all harness timeouts must be positive" }
    }
} catch {
    Write-Host "check.ps1: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

if ($PlayerSeconds -le 0) {
    Write-Host "check.ps1: -PlayerSeconds must be positive" -ForegroundColor Red
    exit 1
}
if ($AvSyncSeconds -le 0) {
    Write-Host "check.ps1: -AvSyncSeconds must be positive" -ForegroundColor Red
    exit 1
}
$exportBppValue = $null
if ($PSBoundParameters.ContainsKey("ExportBpp")) {
    if ($ExportBpp -le 0) {
        Write-Host "check.ps1: -ExportBpp must be positive" -ForegroundColor Red
        exit 1
    }
    $exportBppValue = ConvertTo-InvariantText $ExportBpp
    $script:exportBppText = $exportBppValue
}

$runId = Get-Date -Format "yyyyMMdd-HHmmss"
$script:runDir = Join-Path (Join-Path $studio ".build") (Join-Path "checks" $runId)
$suffix = 1
while (Test-Path -LiteralPath $script:runDir) {
    $script:runDir = Join-Path (Join-Path $studio ".build") (Join-Path "checks" "$runId-$suffix")
    $suffix += 1
}
New-Item -ItemType Directory -Force -Path $script:runDir | Out-Null

$preflightErrors = @()
if ($script:skipBuild) {
    if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) {
        $preflightErrors += "binary not found: $exe"
    }
}
if ($CapProject -and $OpenProject) {
    $preflightErrors += "use only one of -CapProject and -OpenProject"
} else {
    if ($CapProject) {
        $candidate = Resolve-UserPath $CapProject $studio
        if (Test-Path -LiteralPath $candidate -PathType Container) {
            $script:capProjectPath = $candidate
        } else {
            $preflightErrors += "Cap project directory not found: $candidate"
        }
    }
    if ($OpenProject) {
        $candidate = Resolve-UserPath $OpenProject $studio
        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            $script:openProjectPath = $candidate
        } else {
            $preflightErrors += "project file not found: $candidate"
        }
    }
}
$script:fixturePath = Resolve-UserPath $Fixture $studio
if (-not (Test-Path -LiteralPath $script:fixturePath -PathType Leaf)) {
    $preflightErrors += "fixture not found: $script:fixturePath"
}
if (-not $script:skipBuild -and -not (Test-Path -LiteralPath $buildScript -PathType Leaf)) {
    $preflightErrors += "build script not found: $buildScript"
}

$canRun = $true
if ($preflightErrors.Count -gt 0) {
    Add-Result -Check "preflight" -Status "FAIL" -Measured "not ready" -Limit "-" -Seconds $null -Details ($preflightErrors -join "; ")
    $canRun = $false
}

try {
    if ($canRun) {
        if ($script:skipBuild) {
            $exeItem = Get-Item -LiteralPath $exe
            Write-Host "Skipping build; using existing .build/cap-studio.exe (Release mode not verified)."
            Add-Result -Check "build" -Status "SKIP" -Measured ("existing, {0:yyyy-MM-dd HH:mm}" -f $exeItem.LastWriteTime) -Limit "-" -Seconds $null -Details "Release mode not verified; run without -SkipBuild for a Release build"
        } else {
            Stop-CapStudioProcesses
            Write-Host "Building Release (build.ps1 -Release -NoRun) ..."
            $buildOut = Join-Path $script:runDir "build.out.log"
            $buildErr = Join-Path $script:runDir "build.err.log"
            $buildArguments = @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $buildScript, "-Release", "-NoRun")
            $buildRun = Invoke-ProcessWithTimeout -FilePath $powershellExe -Arguments $buildArguments -WorkingDirectory $studio -TimeoutSeconds $buildTimeout -StdOutPath $buildOut -StdErrPath $buildErr -Environment $null
            if ($buildRun.TimedOut) {
                Add-Result -Check "build" -Status "FAIL" -Measured "timeout" -Limit "-" -Seconds $buildRun.Seconds -Details ("build timed out after {0:0} s" -f $buildTimeout)
                $canRun = $false
            } elseif (-not $buildRun.Started) {
                Add-Result -Check "build" -Status "FAIL" -Measured "not started" -Limit "-" -Seconds $buildRun.Seconds -Details $buildRun.Error
                $canRun = $false
            } elseif ($null -eq $buildRun.ExitCode -or $buildRun.ExitCode -ne 0) {
                $exitText = "exit code unavailable"
                if ($null -ne $buildRun.ExitCode) {
                    $exitText = "exit code $($buildRun.ExitCode)"
                }
                Add-Result -Check "build" -Status "FAIL" -Measured $exitText -Limit "-" -Seconds $buildRun.Seconds -Details "see build.out.log and build.err.log"
                $canRun = $false
            } else {
                Add-Result -Check "build" -Status "PASS" -Measured "Release" -Limit "-" -Seconds $buildRun.Seconds
                $script:builtRelease = $true
            }
            if ($canRun -and -not (Test-Path -LiteralPath $exe -PathType Leaf)) {
                Add-Result -Check "preflight" -Status "FAIL" -Measured "binary missing" -Limit "-" -Seconds $null -Details "build did not produce $exe"
                $canRun = $false
            }
        }
    }

    if ($canRun) {
        $playerSecondsText = ConvertTo-InvariantText $PlayerSeconds
        $avSyncSecondsText = ConvertTo-InvariantText $AvSyncSeconds
        if ($script:skipBenchmarks) {
            Write-Host "Skipping the two scrub benchmarks (-SkipBenchmarks)."
        }
        $defaultEnvironment = @{ CAP_SCRUB_DECODER = $null; CAP_EXPORT_BPP = $null }
        $ffmpegEnvironment = @{ CAP_SCRUB_DECODER = "ffmpeg"; CAP_EXPORT_BPP = $null }
        $exportEnvironment = @{ CAP_SCRUB_DECODER = $null; CAP_EXPORT_BPP = $exportBppValue }

        $playerSourceArguments = @("--open", $script:fixturePath)
        if ($script:openProjectPath -ne "") {
            $playerSourceArguments = @("--open-project", $script:openProjectPath)
        } elseif ($script:capProjectPath -ne "") {
            $playerSourceArguments = @("--open-project", $script:capProjectPath)
        }
        $exportSourceArguments = @("--open", $script:fixturePath)
        if ($script:openProjectPath -ne "") {
            $exportSourceArguments = @("--open-project", $script:openProjectPath)
        }

        $scrubArguments = @("--scrub-benchmark", "--open", $script:fixturePath, "--bench-steps", "$benchSteps", "--bench-step-frames", "$benchStepFrames")
        $playerArguments = @("--player-test") + $playerSourceArguments + @("--player-seconds", $playerSecondsText)
        $playerSeekArguments = @("--player-seek-test") + $playerSourceArguments + @("--player-seek", "5")
        $avSyncArguments = @("--av-sync-test") + $playerSourceArguments + @("--av-sync-seconds", $avSyncSecondsText)
        $exportArguments = @("--export-test") + $exportSourceArguments

        $checks = @(
            @{ Name = "smoke"; Label = "smoke"; Arguments = @("--smoke"); Timeout = $smokeTimeout; Environment = $defaultEnvironment; Validator = "Test-SmokeOutput"; Context = @{} },
            @{ Name = "timeline"; Label = "timeline"; Arguments = @("--timeline-test"); Timeout = $timelineTimeout; Environment = $defaultEnvironment; Validator = "Test-TimelineOutput"; Context = @{} },
            @{ Name = "decode"; Label = "decode-test"; Arguments = @("--decode-test", "--open", $script:fixturePath); Timeout = $decodeTimeout; Environment = $defaultEnvironment; Validator = "Test-DecodeOutput"; Context = @{} },
            @{ Name = "decode-compare"; Label = "decode-compare"; Arguments = @("--decode-compare", "--open", $script:fixturePath); Timeout = $decodeCompareTimeout; Environment = $defaultEnvironment; Validator = "Test-DecodeCompareOutput"; Context = @{} },
            @{ Name = "scrub-mf"; Label = "scrub MF"; Arguments = $scrubArguments; Timeout = $scrubTimeout; Environment = $defaultEnvironment; Validator = "Test-ScrubOutput"; Context = @{ ExpectedDecoder = "mf"; P95Limit = $mfP95; SeekGateMs = $seekGate } },
            @{ Name = "scrub-ffmpeg"; Label = "scrub FFmpeg"; Arguments = $scrubArguments; Timeout = $scrubTimeout; Environment = $ffmpegEnvironment; Validator = "Test-ScrubOutput"; Context = @{ ExpectedDecoder = "ffmpeg"; P95Limit = $ffmpegP95; SeekGateMs = $seekGate } },
            @{ Name = "player"; Label = "player-test"; Arguments = $playerArguments; Timeout = ($playerTimeoutBase + $PlayerSeconds); Environment = $defaultEnvironment; Validator = "Test-PlayerOutput"; Context = @{ FpsTolerancePct = $fpsTolerance; MaxDrops = $playerMaxDrops } },
            @{ Name = "player-seek"; Label = "player-seek-test"; Arguments = $playerSeekArguments; Timeout = $playerSeekTimeout; Environment = $defaultEnvironment; Validator = "Test-PlayerSeekOutput"; Context = @{ ToleranceSeconds = $seekTolerance } },
            @{ Name = "av-sync"; Label = "av-sync-test"; Arguments = $avSyncArguments; Timeout = ($avSyncTimeoutBase + $AvSyncSeconds); Environment = $defaultEnvironment; Validator = "Test-AvSyncOutput"; Context = @{ AudioLimitMs = $avAudioLimit; VideoLimitMs = $avVideoLimit } },
            @{ Name = "export"; Label = "export-test"; Arguments = $exportArguments; Timeout = $exportTimeout; Environment = $exportEnvironment; Validator = "Test-ExportOutput"; Context = @{ Studio = $studio; MaxWallSeconds = $exportMaxWall; Seconds = 0.0 } }
        )

        $total = $checks.Count
        $index = 1
        foreach ($check in $checks) {
            if ($script:skipBenchmarks -and ($check.Name -eq "scrub-mf" -or $check.Name -eq "scrub-ffmpeg")) {
                Write-Host ("[{0}/{1}] {2}" -f $index, $total, $check.Label)
                Add-Result -Check $check.Name -Status "SKIP" -Measured "skipped" -Limit "-" -Seconds $null -Details "skipped by -SkipBenchmarks"
            } else {
                Invoke-CapCheck -Name $check.Name -Label $check.Label -Arguments $check.Arguments -TimeoutSeconds $check.Timeout -Environment $check.Environment -Validator $check.Validator -Context $check.Context -Index $index -Total $total
            }
            $index += 1
        }
    }
} catch {
    Add-Result -Check "harness" -Status "FAIL" -Measured "exception" -Limit "-" -Seconds $null -Details $_.Exception.Message
} finally {
    Stop-CapStudioProcesses
    try {
        Write-Summary -RunDirectory $script:runDir
    } catch {
        $script:runFailed = $true
        Write-Host "check.ps1: could not write summary: $($_.Exception.Message)" -ForegroundColor Red
    }

    Write-Host ""
    $tableLines = @(Format-ResultTable $script:results)
    foreach ($line in $tableLines) {
        Write-Host $line
    }

    $failures = @($script:results | Where-Object { $_.Status -eq "FAIL" })
    if ($failures.Count -gt 0) {
        Write-Host ""
        foreach ($failure in $failures) {
            Write-Host ("FAIL {0}: {1}" -f $failure.Check, $failure.Details)
        }
    }

    Write-Host ""
    Write-Host "Summary: $(Join-Path $script:runDir 'summary.txt')"
    if ($script:runFailed) {
        Write-Host "Result: FAIL"
    } else {
        Write-Host "Result: PASS"
    }
}

if ($script:runFailed) {
    exit 1
}
exit 0
