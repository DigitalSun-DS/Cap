[CmdletBinding()]
param(
    [string]$Case = "scrub",
    [ValidateRange(1, 100)]
    [int]$Repeat = 3,
    [switch]$Save,
    [switch]$Baseline,
    [double]$Tolerance = 30,
    [double]$TailTolerance = 60,
    [string[]]$SkipMetric = @(),
    [string]$Fixture = "",
    [string[]]$Env = @(),
    [ValidateSet("auto", "suite", "bench")]
    [string]$Target = "auto",
    [int]$BenchSteps = 60,
    [int]$BenchStepFrames = 4,
    [switch]$Build,
    [switch]$SkipBuild,
    [int]$LockWait = 0,
    [string]$Out = "",
    [switch]$Json
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

. (Join-Path $PSScriptRoot "CheckLib.ps1")

$studio = Split-Path -Parent $PSScriptRoot
$checkScript = Join-Path $PSScriptRoot "check.ps1"
$baselinePath = Join-Path $studio "benchmarks/baseline.json"
if ($Out -ne "") {
    $benchDir = Resolve-UserPath $Out $studio
} else {
    $benchDir = Join-Path $studio ".build/bench"
}
$jsonlPath = Join-Path $benchDir "results.jsonl"
$invariant = [Globalization.CultureInfo]::InvariantCulture

$defaultSkipMetrics = @(
    "max_seek_ms",
    "requests",
    "restarts",
    "seeks",
    "backend_mf",
    "backend_ffmpeg",
    "drag_steps",
    "drag_accepted",
    "frames",
    "clips",
    "active_clip",
    "width",
    "height",
    "audio",
    "fps",
    "expected_fps",
    "read_frames",
    "presents"
)
$skipMetrics = @($defaultSkipMetrics + $SkipMetric |
        ForEach-Object { ([string]$_).Trim() } |
        Where-Object { $_ -ne "" })
$powershellExe = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
if (-not (Test-Path -LiteralPath $powershellExe)) {
    $powershellExe = "powershell.exe"
}

function Stop-Bench {
    param([string]$Message)
    Write-Host "bench.ps1: $Message" -ForegroundColor Red
    exit 1
}

function Format-BenchNumber {
    param([double]$Value)
    return $Value.ToString("0.###", $invariant)
}

function Format-BenchDelta {
    param([double]$Value)
    return $Value.ToString("0.#", $invariant)
}

function Get-Median {
    param([double[]]$Values)
    if ($Values.Count -eq 0) {
        return 0
    }
    $sorted = [double[]]($Values | Sort-Object)
    $count = $sorted.Count
    if ($count % 2 -eq 1) {
        return $sorted[($count - 1) / 2]
    }
    return ($sorted[$count / 2 - 1] + $sorted[$count / 2]) / 2
}

function ConvertTo-MetricNumber {
    param($Value)
    if ($null -eq $Value) {
        return $null
    }
    if ($Value -is [bool]) {
        return $null
    }
    if ($Value -is [int] -or $Value -is [long] -or $Value -is [double] -or $Value -is [decimal] -or $Value -is [single]) {
        return [double]$Value
    }
    $parsed = 0.0
    if ([double]::TryParse([string]$Value, [Globalization.NumberStyles]::Float, $invariant, [ref]$parsed)) {
        return $parsed
    }
    return $null
}

function Get-Sha256 {
    param([string]$Path)
    if ($Path -eq "" -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        return ""
    }
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Get-BaselineValue {
    param($Cases, [string]$Row, [string]$Metric)
    if ($null -eq $Cases) {
        return $null
    }
    $rowProperty = $Cases.PSObject.Properties[$Row]
    if ($null -eq $rowProperty) {
        return $null
    }
    $metricProperty = $rowProperty.Value.PSObject.Properties[$Metric]
    if ($null -eq $metricProperty) {
        return $null
    }
    return [double]$metricProperty.Value
}

function Get-NewestResultsPath {
    param([string]$ChecksRoot, [datetime]$Started)
    if (-not (Test-Path -LiteralPath $ChecksRoot)) {
        return ""
    }
    $newest = Get-ChildItem -LiteralPath $ChecksRoot -Filter "results.json" -File -Recurse -ErrorAction SilentlyContinue |
        Where-Object { $_.LastWriteTime -ge $Started.AddSeconds(-2) } |
        Sort-Object LastWriteTime -Descending |
        Select-Object -First 1
    if ($null -eq $newest) {
        return ""
    }
    return $newest.FullName
}

function Invoke-BenchPass {
    param([int]$Index, [bool]$SkipThisBuild, [bool]$UseBenchTarget)
    $stamp = Get-Date -Format "yyyyMMdd-HHmmss"
    $passRoot = Join-Path $benchDir ("pass-$stamp-$PID-$Index")
    New-Item -ItemType Directory -Force $passRoot | Out-Null
    $testDir = Join-Path $passRoot "test"
    New-Item -ItemType Directory -Force $testDir | Out-Null
    $stdoutPath = Join-Path $passRoot "check.out.log"
    $stderrPath = Join-Path $passRoot "check.err.log"

    $saved = @{}
    $names = @("CAP_TEST_DIR", "CAP_SETTINGS_PATH")
    foreach ($assignment in $parsedEnv.Keys) {
        if (-not ($names -contains $assignment)) {
            $names += $assignment
        }
    }
    foreach ($name in $names) {
        $saved[$name] = [Environment]::GetEnvironmentVariable($name, "Process")
    }
    try {
        [Environment]::SetEnvironmentVariable("CAP_TEST_DIR", $testDir, "Process")
        [Environment]::SetEnvironmentVariable("CAP_SETTINGS_PATH", (Join-Path $passRoot "settings.json"), "Process")
        foreach ($name in $parsedEnv.Keys) {
            [Environment]::SetEnvironmentVariable($name, $parsedEnv[$name], "Process")
        }

        $checkOutRoot = $env:CAP_BUILD_DIR
        if (-not $checkOutRoot) {
            $checkOutRoot = Join-Path $studio ".build"
        }
        $started = Get-Date
        $resultsPath = ""
        $exitCode = 1
        if ($UseBenchTarget) {
            $buildRoot = Resolve-UserPath $checkOutRoot $studio
            $benchExe = Join-Path $buildRoot "cap-studio-bench.exe"
            $benchFixture = if ($Fixture -ne "") { Resolve-UserPath $Fixture $studio } else { Join-Path $studio ".build/fixtures/sync-a-1080p60.mp4" }
            if (-not $SkipThisBuild) {
                $buildOut = Join-Path $passRoot "build.out.log"
                $buildErr = Join-Path $passRoot "build.err.log"
                $buildArgs = @(
                    "-NoProfile",
                    "-ExecutionPolicy",
                    "Bypass",
                    "-File",
                    (Join-Path $studio "build.ps1"),
                    "-Bench",
                    "-LockWait",
                    [string]$LockWait
                )
                $buildString = ($buildArgs | ForEach-Object { ConvertTo-WindowsArgument ([string]$_) }) -join " "
                $buildProcess = Start-Process -FilePath $powershellExe -ArgumentList $buildString `
                    -WorkingDirectory $studio -NoNewWindow -PassThru -Wait `
                    -RedirectStandardOutput $buildOut -RedirectStandardError $buildErr
                if ($buildProcess.ExitCode -ne 0) {
                    throw "build.ps1 -Bench exited $($buildProcess.ExitCode); see $buildErr"
                }
            }
            if (-not (Test-Path -LiteralPath $benchExe -PathType Leaf)) {
                throw "no $benchExe; run build.ps1 -Bench or drop -SkipBuild"
            }
            $benchArguments = @(
                "--open",
                $benchFixture,
                "--bench-steps",
                [string]$BenchSteps,
                "--bench-step-frames",
                [string]$BenchStepFrames
            )
            $benchString = ($benchArguments | ForEach-Object { ConvertTo-WindowsArgument ([string]$_) }) -join " "
            $benchProcess = Start-Process -FilePath $benchExe -ArgumentList $benchString `
                -WorkingDirectory $studio -NoNewWindow -PassThru -Wait `
                -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath
            $exitCode = $benchProcess.ExitCode
            $jsonLine = $null
            if (Test-Path -LiteralPath $stdoutPath) {
                $jsonLine = Get-Content -LiteralPath $stdoutPath -Encoding UTF8 |
                    Where-Object { $_.TrimStart().StartsWith('{"test":') } |
                    Select-Object -Last 1
            }
            if ($null -ne $jsonLine) {
                $outcome = $jsonLine | ConvertFrom-Json
                $resultsPath = Join-Path $passRoot "results.json"
                $status = $(if ($exitCode -eq 0 -and $outcome.ok) { "PASS" } else { "FAIL" })
                $document = [ordered]@{
                    overall         = $status
                    run_dir         = $passRoot
                    tier            = 2
                    fixture         = $benchFixture
                    compare_fixture = $benchFixture
                    machine         = $env:COMPUTERNAME
                    started         = $started.ToUniversalTime().ToString("yyyy-MM-dd HH:mm:ss") + " UTC"
                    build           = "Release (bench target)"
                    only            = "scrub"
                    gates           = "baseline only"
                    project         = ""
                    rows            = @([ordered]@{
                            name         = "scrub"
                            base         = "scrub"
                            status       = $status
                            tier         = 2
                            ok           = [bool]$outcome.ok
                            wall_seconds = [Math]::Round(((Get-Date) - $started).TotalSeconds, 3)
                            seconds      = $outcome.seconds
                            measured     = ""
                            limit        = "baseline"
                            details      = [string]$outcome.detail
                            metrics      = $outcome.metrics
                            log          = $stdoutPath
                        })
                }
                $utf8 = New-Object System.Text.UTF8Encoding($false)
                [IO.File]::WriteAllText($resultsPath, (($document | ConvertTo-Json -Depth 8) + "`n"), $utf8)
            }
        } else {
            $arguments = @(
                "-NoProfile",
                "-ExecutionPolicy",
                "Bypass",
                "-File",
                $checkScript,
                "-Only",
                $caseList,
                "-Perf",
                "-LockWait",
                [string]$LockWait
            )
            if ($Fixture -ne "") {
                $arguments += @("-Fixture", $Fixture)
            }
            if ($SkipThisBuild) {
                $arguments += "-SkipBuild"
            }
            $argumentString = ($arguments | ForEach-Object { ConvertTo-WindowsArgument ([string]$_) }) -join " "
            $process = Start-Process -FilePath $powershellExe -ArgumentList $argumentString `
                -WorkingDirectory $studio -NoNewWindow -PassThru -Wait `
                -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath
            $exitCode = $process.ExitCode
            if (Test-Path -LiteralPath $stdoutPath) {
                foreach ($line in (Get-Content -LiteralPath $stdoutPath -Encoding UTF8)) {
                    if ($line.StartsWith("run dir: ")) {
                        $candidate = Join-Path $line.Substring("run dir: ".Length).Trim() "results.json"
                        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
                            $resultsPath = $candidate
                        }
                        break
                    }
                }
            }
            if ($resultsPath -eq "") {
                $resultsPath = Get-NewestResultsPath -ChecksRoot (Join-Path $checkOutRoot "checks") -Started $started
            }
        }
    } finally {
        foreach ($name in $saved.Keys) {
            [Environment]::SetEnvironmentVariable($name, $saved[$name], "Process")
        }
    }

    $result = $null
    if ($resultsPath -ne "") {
        $result = Get-Content -LiteralPath $resultsPath -Raw -Encoding UTF8 | ConvertFrom-Json
    }
    return [pscustomobject]@{
        Index       = $Index
        ExitCode    = $exitCode
        ResultsPath = $resultsPath
        Result      = $result
        Log         = $stdoutPath
        ErrorLog    = $stderrPath
    }
}

if ($Build -and $SkipBuild) {
    Stop-Bench "use only one of -Build and -SkipBuild"
}
if ($Tolerance -lt 0) {
    Stop-Bench "-Tolerance must not be negative"
}
if ($LockWait -lt 0) {
    Stop-Bench "-LockWait must not be negative"
}
if (-not (Test-Path -LiteralPath $checkScript -PathType Leaf)) {
    Stop-Bench "check.ps1 not found: $checkScript"
}

$cases = @($Case -split "," | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne "" })
if ($cases.Count -eq 0) {
    Stop-Bench "-Case needs at least one row name"
}
$caseList = $cases -join ","
$scrubOnly = $cases.Count -eq 1 -and [string]::Equals([string]$cases[0], "scrub", [StringComparison]::OrdinalIgnoreCase)
$useBenchTarget = $Target -eq "bench" -or ($Target -eq "auto" -and $scrubOnly)
if ($useBenchTarget -and -not $scrubOnly) {
    Stop-Bench "-Target $Target only runs the scrub case; pass -Target suite for different rows"
}

$parsedEnv = [ordered]@{}
foreach ($entry in $Env) {
    $separator = $entry.IndexOf("=")
    if ($separator -lt 1) {
        Stop-Bench "-Env expects KEY=VALUE, got '$entry'"
    }
    $key = $entry.Substring(0, $separator).Trim()
    $value = $entry.Substring($separator + 1)
    if ($key -eq "") {
        Stop-Bench "-Env expects KEY=VALUE, got '$entry'"
    }
    $parsedEnv[$key] = $value
}
$envKey = (($parsedEnv.GetEnumerator() | Sort-Object Key | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join ";")

New-Item -ItemType Directory -Force $benchDir | Out-Null

$perfLock = $null
if ($useBenchTarget) {
    $perfLock = Enter-StudioLock -Name "perf" -WaitSeconds $LockWait
    if ($null -eq $perfLock) {
        Stop-Bench "another agent is running performance measurements on this machine; pass -LockWait <seconds>"
    }
}
$passes = New-Object System.Collections.Generic.List[object]
try {
    for ($index = 1; $index -le $Repeat; $index += 1) {
        $skipThisBuild = $SkipBuild -or ($index -gt 1)
        if (-not $Json) {
            if ($index -eq 1 -and -not $SkipBuild) {
                Write-Host "bench: pass $index/$Repeat ($caseList, build+perf)"
            } else {
                Write-Host "bench: pass $index/$Repeat ($caseList, -SkipBuild)"
            }
        }
        $pass = Invoke-BenchPass -Index $index -SkipThisBuild $skipThisBuild -UseBenchTarget $useBenchTarget
        $passes.Add($pass)
        if ($pass.ResultsPath -eq "") {
            Write-Host "bench: pass $index produced no results.json; see $($pass.ErrorLog)" -ForegroundColor Red
        }
    }
} finally {
    Exit-StudioLock $perfLock
}

$caseMetrics = [ordered]@{}
$limits = [ordered]@{}
$buildLabel = ""
$machine = $env:COMPUTERNAME
$fixturePath = ""
foreach ($pass in $passes) {
    if ($null -ne $pass.Result) {
        if ($buildLabel -eq "") {
            $buildLabel = [string]$pass.Result.build
        }
        if ($pass.Result.machine) {
            $machine = [string]$pass.Result.machine
        }
        if ($pass.Result.fixture) {
            $fixturePath = [string]$pass.Result.fixture
        }
        foreach ($row in @($pass.Result.rows)) {
            $rowName = [string]$row.name
            if (-not $caseMetrics.Contains($rowName)) {
                $caseMetrics[$rowName] = [ordered]@{}
            }
            if (-not $limits.Contains($rowName)) {
                $limits[$rowName] = [string]$row.limit
            }
            if ($null -eq $row.metrics) {
                continue
            }
            foreach ($property in $row.metrics.PSObject.Properties) {
                $value = ConvertTo-MetricNumber $property.Value
                if ($null -eq $value) {
                    continue
                }
                if (-not $caseMetrics[$rowName].Contains($property.Name)) {
                    $caseMetrics[$rowName][$property.Name] = New-Object System.Collections.Generic.List[double]
                }
                $caseMetrics[$rowName][$property.Name].Add($value)
            }
        }
    }
}

$loadedBaseline = $null
if ($Baseline) {
    if (-not (Test-Path -LiteralPath $baselinePath -PathType Leaf)) {
        Stop-Bench "no baseline at $baselinePath; run bench.ps1 -Save first"
    }
    $loadedBaseline = Get-Content -LiteralPath $baselinePath -Raw -Encoding UTF8 | ConvertFrom-Json
    if (-not $PSBoundParameters.ContainsKey("Tolerance") -and $null -ne $loadedBaseline.tolerance_pct) {
        $Tolerance = [double]$loadedBaseline.tolerance_pct
    }
    if (-not $PSBoundParameters.ContainsKey("TailTolerance") -and $null -ne $loadedBaseline.tail_tolerance_pct) {
        $TailTolerance = [double]$loadedBaseline.tail_tolerance_pct
    }
}

$jsonlLines = New-Object System.Collections.Generic.List[string]
foreach ($pass in $passes) {
    $entry = [ordered]@{
        timestamp = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
        pass      = $pass.Index
        machine   = $(if ($null -ne $pass.Result) { [string]$pass.Result.machine } else { $env:COMPUTERNAME })
        build     = $(if ($null -ne $pass.Result) { [string]$pass.Result.build } else { "" })
        fixture   = $(if ($null -ne $pass.Result) { [string]$pass.Result.fixture } else { "" })
        env       = $parsedEnv
        exit      = $pass.ExitCode
        run_dir   = $(if ($pass.ResultsPath -ne "") { Split-Path -Parent $pass.ResultsPath } else { "" })
        cases     = [ordered]@{}
    }
    if ($null -ne $pass.Result) {
        foreach ($row in @($pass.Result.rows)) {
            $rowName = [string]$row.name
            $metrics = [ordered]@{}
            if ($null -ne $row.metrics) {
                foreach ($property in $row.metrics.PSObject.Properties) {
                    $value = ConvertTo-MetricNumber $property.Value
                    if ($null -ne $value) {
                        $metrics[$property.Name] = $value
                    }
                }
            }
            $entry.cases[$rowName] = $metrics
        }
    }
    $jsonlLines.Add(($entry | ConvertTo-Json -Depth 8 -Compress))
}
$utf8 = New-Object System.Text.UTF8Encoding($false)
foreach ($line in $jsonlLines) {
    [IO.File]::AppendAllText($jsonlPath, $line + "`n", $utf8)
}

$aggregated = [ordered]@{}
foreach ($rowName in $caseMetrics.Keys) {
    $metricRows = [ordered]@{}
    foreach ($metricName in ($caseMetrics[$rowName].Keys | Sort-Object)) {
        $values = $caseMetrics[$rowName][$metricName]
        $sorted = [double[]]($values | Sort-Object)
        $metricRows[$metricName] = [pscustomobject]@{
            Median = Get-Median $sorted
            Min    = $sorted[0]
            Max    = $sorted[$sorted.Count - 1]
            Count  = $sorted.Count
        }
    }
    $aggregated[$rowName] = $metricRows
}

if ($Save) {
    $baselineDir = Split-Path -Parent $baselinePath
    New-Item -ItemType Directory -Force $baselineDir | Out-Null
    $casesObject = [ordered]@{}
    foreach ($rowName in $aggregated.Keys) {
        $metricsObject = [ordered]@{}
        foreach ($metricName in $aggregated[$rowName].Keys) {
            $metricsObject[$metricName] = [Math]::Round($aggregated[$rowName][$metricName].Median, 6)
        }
        $casesObject[$rowName] = $metricsObject
    }
    $payload = [ordered]@{
        machine        = $env:COMPUTERNAME
        updated        = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
        fixture        = $fixturePath
        fixture_sha256 = (Get-Sha256 $fixturePath)
        build          = $buildLabel
        env            = $envKey
        tolerance_pct  = $Tolerance
        tail_tolerance_pct = $TailTolerance
        cases          = $casesObject
    }
    $baselineJson = $payload | ConvertTo-Json -Depth 10
    [IO.File]::WriteAllText($baselinePath, $baselineJson + "`n", $utf8)
}

$warnings = New-Object System.Collections.Generic.List[string]
$failures = New-Object System.Collections.Generic.List[string]
$missingBaseline = New-Object System.Collections.Generic.List[string]
$currentFixtureHash = Get-Sha256 $fixturePath
$comparisonIsAdvisory = $false
$lagMetricsCompared = New-Object System.Collections.Generic.List[string]
if ($Baseline) {
    $machineMatches = ([string]$loadedBaseline.machine -eq $env:COMPUTERNAME)
    if (-not $machineMatches) {
        $warnings.Add("baseline machine is '$($loadedBaseline.machine)', not '$env:COMPUTERNAME'; deltas are advisory")
    }
    $hashMatches = ($currentFixtureHash -ne "" -and [string]$loadedBaseline.fixture_sha256 -eq $currentFixtureHash)
    if (-not $hashMatches) {
        if ($currentFixtureHash -eq "") {
            $warnings.Add("could not hash the current fixture '$fixturePath'; deltas are advisory")
        } else {
            $warnings.Add("fixture_sha256 differs from the baseline; deltas are advisory")
        }
    }
    $envMatches = ([string]$loadedBaseline.env -eq $envKey)
    if (-not $envMatches) {
        $warnings.Add(("baseline env is '{0}', not '{1}'; deltas are advisory" -f [string]$loadedBaseline.env, $envKey))
    }
    $comparisonIsAdvisory = -not ($machineMatches -and $hashMatches -and $envMatches)
}

$tableRows = New-Object System.Collections.Generic.List[object]
foreach ($rowName in $aggregated.Keys) {
    foreach ($metricName in $aggregated[$rowName].Keys) {
        $stats = $aggregated[$rowName][$metricName]
        $baselineValue = $null
        $delta = $null
        $comparisonSkipped = $false
        if ($Baseline) {
            $baselineValue = Get-BaselineValue -Cases $loadedBaseline.cases -Row $rowName -Metric $metricName
            if ($skipMetrics -contains $metricName) {
                $comparisonSkipped = $true
            } elseif ($null -eq $baselineValue) {
                $missingBaseline.Add("$rowName/$metricName")
            } else {
                $currentValue = $stats.Median
                $previousValue = $baselineValue
                if ($metricName.EndsWith("lag_p95_ms")) {
                    $currentValue = [Math]::Abs($currentValue)
                    $previousValue = [Math]::Abs($previousValue)
                    $lagMetricsCompared.Add($metricName)
                }
                if ($previousValue -ne 0) {
                    $delta = ($currentValue - $previousValue) / $previousValue * 100.0
                }
                $metricTolerance = $Tolerance
                if ($metricName.EndsWith("_p95_ms") -or $metricName.EndsWith("_p99_ms")) {
                    $metricTolerance = $TailTolerance
                }
                if ($null -ne $delta -and $delta -gt $metricTolerance) {
                    $message = ("$rowName/$metricName regressed {0}% (median {1} vs baseline {2}; allowed {3}%)" -f (Format-BenchDelta $delta), (Format-BenchNumber $stats.Median), (Format-BenchNumber $baselineValue), (Format-BenchDelta $metricTolerance))
                    if ($comparisonIsAdvisory) {
                        $warnings.Add("advisory: $message")
                    } else {
                        $failures.Add($message)
                    }
                }
            }
        }
        $tableRows.Add([pscustomobject]@{
                Case     = $rowName
                Metric   = $metricName
                Median   = $stats.Median
                Min      = $stats.Min
                Max      = $stats.Max
                Baseline = $baselineValue
                Delta    = $delta
                Skipped  = ($skipMetrics -contains $metricName)
                Limit    = $limits[$rowName]
            })
    }
}

$table = New-Object System.Collections.Generic.List[object]
if (-not $Json) {
    $headers = @("CASE", "METRIC", "MEDIAN", "MIN", "MAX")
    if ($Baseline) {
        $headers += @("BASELINE", "DELTA%")
    }
    $headers += "LIMIT"
    $table.Add($headers)
    foreach ($entry in $tableRows) {
        $line = @(
            $entry.Case,
            $entry.Metric,
            (Format-BenchNumber $entry.Median),
            (Format-BenchNumber $entry.Min),
            (Format-BenchNumber $entry.Max)
        )
        if ($Baseline) {
            if ($null -eq $entry.Baseline) {
                if ($entry.Skipped) {
                    $line += @("-", "skip")
                } else {
                    $line += @("-", "n/a")
                }
            } else {
                $line += (Format-BenchNumber $entry.Baseline)
                if ($entry.Skipped) {
                    $line += "skip"
                } elseif ($null -eq $entry.Delta) {
                    $line += "n/a"
                } else {
                    $line += (Format-BenchDelta $entry.Delta)
                }
            }
        }
        $line += $entry.Limit
        $table.Add($line)
    }

    $widths = @()
    $columnCount = ($table[0] | Measure-Object).Count
    for ($column = 0; $column -lt $columnCount; $column += 1) {
        $width = 0
        foreach ($line in $table) {
            $text = [string]$line[$column]
            if ($text.Length -gt $width) {
                $width = $text.Length
            }
        }
        $widths += $width
    }
    foreach ($line in $table) {
        $cells = @()
        for ($column = 0; $column -lt $columnCount; $column += 1) {
            $cells += ([string]$line[$column]).PadRight($widths[$column])
        }
        Write-Host (($cells -join "  ").TrimEnd())
    }
}

foreach ($pass in $passes) {
    if ($pass.ExitCode -ne 0) {
        $failures.Add("pass $($pass.Index) exited $($pass.ExitCode); see $($pass.ResultsPath)")
    }
}
if ($aggregated.Count -eq 0) {
    $failures.Add("no numeric metrics were measured")
}

if (-not $Json) {
    if ($Baseline) {
        Write-Host ("bench: comparison skips {0} (printed and stored)" -f ($skipMetrics -join ", "))
        if ($lagMetricsCompared.Count -gt 0) {
            Write-Host ("bench: {0} deltas compare absolute values (negative = video ahead of the audio clock)" -f (($lagMetricsCompared | Select-Object -Unique) -join ", "))
        }
        if ($comparisonIsAdvisory) {
            Write-Host "bench: deltas are advisory on a different machine or fixture; only a matching baseline fails" -ForegroundColor Yellow
        }
    }
    if ($Baseline -and $missingBaseline.Count -gt 0) {
        Write-Host ("bench: no baseline for {0} (not a failure)" -f ($missingBaseline -join ", ")) -ForegroundColor Yellow
    }
    foreach ($warning in $warnings) {
        Write-Host "bench: warning: $warning" -ForegroundColor Yellow
    }
    Write-Host "bench: jsonl  $jsonlPath"
    Write-Host "bench: baseline $baselinePath"
    if ($Save) {
        Write-Host "bench: saved baseline for $($aggregated.Keys -join ', ')"
    }
    if ($failures.Count -gt 0) {
        foreach ($failure in $failures) {
            Write-Host "bench: $failure" -ForegroundColor Red
        }
        Write-Host "Result: FAIL" -ForegroundColor Red
        exit 1
    }
    Write-Host "Result: PASS" -ForegroundColor Green
    exit 0
}

$summaryCases = [ordered]@{}
foreach ($entry in $tableRows) {
    if (-not $summaryCases.Contains($entry.Case)) {
        $summaryCases[$entry.Case] = [ordered]@{}
    }
    $summaryCases[$entry.Case][$entry.Metric] = [ordered]@{
        median   = $entry.Median
        min      = $entry.Min
        max      = $entry.Max
        baseline = $entry.Baseline
        delta    = $entry.Delta
        skipped  = $entry.Skipped
        limit    = $entry.Limit
    }
}
$summary = [ordered]@{
    overall            = $(if ($failures.Count -gt 0) { "FAIL" } else { "PASS" })
    machine            = $machine
    build              = $buildLabel
    fixture            = $fixturePath
    env                = $envKey
    repeats            = $Repeat
    tolerance          = $Tolerance
    tail_tolerance     = $TailTolerance
    advisory           = $comparisonIsAdvisory
    skipped_metrics    = @($skipMetrics)
    cases              = $summaryCases
    jsonl     = $jsonlPath
    baseline  = $baselinePath
    warnings  = @($warnings)
    failures  = @($failures)
}
Write-Output ($summary | ConvertTo-Json -Depth 8)
if ($failures.Count -gt 0) {
    exit 1
}
exit 0
