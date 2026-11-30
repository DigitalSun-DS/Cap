[CmdletBinding()]
param(
    [string]$Case = "scrub",
    [ValidateRange(1, 100)]
    [int]$Repeat = 3,
    [switch]$Save,
    [switch]$NoBaseline,
    [double]$Tolerance = 30,
    [double]$TailTolerance = 60,
    [string]$Fixture = "",
    [string[]]$Env = @(),
    [ValidateSet("auto", "suite", "bench")]
    [string]$Target = "auto",
    [int]$BenchSteps = 60,
    [int]$BenchStepFrames = 4,
    [switch]$SkipBuild,
    [int]$LockWait = 0,
    [string]$Out = "",
    [string]$Label = "",
    [switch]$Json
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

. (Join-Path $PSScriptRoot "CheckLib.ps1")

$studio = Split-Path -Parent $PSScriptRoot
$checkScript = Join-Path $PSScriptRoot "check.ps1"
$buildScript = Join-Path $studio "build.ps1"
$fixturesScript = Join-Path $PSScriptRoot "fixtures.ps1"
$baselinePath = Join-Path $studio "benchmarks/baseline.json"
if ($Out -ne "") {
    $benchDir = Resolve-UserPath $Out $studio
} else {
    $benchDir = Join-Path $studio ".build/bench"
}
$jsonlPath = Join-Path $benchDir "results.jsonl"
$buildRoot = $env:CAP_BUILD_DIR
if (-not $buildRoot) {
    $buildRoot = Join-Path $studio ".build"
} else {
    $buildRoot = Resolve-UserPath $buildRoot $studio
}
$headlessExe = Join-Path $buildRoot "cap-studio-headless.exe"
$benchExe = Join-Path $buildRoot "cap-studio-bench.exe"
$powershellExe = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
if (-not (Test-Path -LiteralPath $powershellExe)) {
    $powershellExe = "powershell.exe"
}
$utf8 = New-Object System.Text.UTF8Encoding($false)

function Stop-Bench {
    param([string]$Message)
    Write-Host "bench.ps1: $Message" -ForegroundColor Red
    exit 1
}

function Get-Sha256 {
    param([string]$Path)
    if ($Path -eq "" -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        return ""
    }
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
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

function Get-GitText {
    param([string[]]$Arguments)
    $previous = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $output = @(& git -C $studio @Arguments 2>$null)
        if ($LASTEXITCODE -ne 0) {
            return @()
        }
        return @($output | Where-Object { $_ -ne "" })
    } finally {
        $ErrorActionPreference = $previous
    }
}

function Get-OdinVersion {
    $previous = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $command = Get-Command odin -ErrorAction SilentlyContinue
        if ($null -eq $command) {
            return ""
        }
        $output = @(& $command.Source version 2>$null)
        if ($LASTEXITCODE -ne 0 -or $output.Count -eq 0) {
            return ""
        }
        $text = ([string]$output[0]).Trim()
        $marker = " version "
        $index = $text.IndexOf($marker)
        if ($index -ge 0) {
            return $text.Substring($index + $marker.Length)
        }
        return $text
    } finally {
        $ErrorActionPreference = $previous
    }
}

function Get-IdentityEnv {
    param($Overrides)
    $result = [ordered]@{}
    foreach ($entry in [Environment]::GetEnvironmentVariables("Process").GetEnumerator()) {
        $name = [string]$entry.Key
        if ($name -notlike "CAP_*") { continue }
        if ($name -eq "CAP_TEST_DIR" -or $name -eq "CAP_SETTINGS_PATH" -or $name -eq "CAP_BUILD_DIR") { continue }
        $result[$name] = [string]$entry.Value
    }
    foreach ($name in $Overrides.Keys) {
        $result[$name] = [string]$Overrides[$name]
    }
    return $result
}

function Get-SourceHashes {
    param([string[]]$Paths)
    $files = @()
    foreach ($path in $Paths) {
        $files += @(Get-ChildItem -Recurse -File -Filter *.odin -Path $path)
    }
    return @($files | Sort-Object FullName | ForEach-Object { (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash })
}

function Assert-BenchBinary {
    if (-not (Test-Path -LiteralPath $benchExe -PathType Leaf)) {
        Stop-Bench "no $benchExe; run without -SkipBuild"
    }
    $modePath = Join-Path $buildRoot "cap-studio-bench.mode"
    if (-not (Test-Path -LiteralPath $modePath)) {
        Stop-Bench "the benchmark binary has no recorded mode; rebuild without -SkipBuild"
    }
    if ((Get-Content -LiteralPath $modePath -Raw).Trim() -ne "Release") {
        Stop-Bench "the benchmark binary is not a Release build; rebuild without -SkipBuild"
    }
    $infoPath = Join-Path $buildRoot "cap-studio-bench.buildinfo"
    if (-not (Test-Path -LiteralPath $infoPath)) {
        Stop-Bench "the benchmark binary has no build info; rebuild without -SkipBuild"
    }
    $expected = @(Get-Content -LiteralPath $infoPath | Where-Object { $_ -ne "" })
    $current = @(Get-SourceHashes @((Join-Path $studio "src"), (Join-Path $studio "tools/bench")))
    if (($expected -join ",") -ne ($current -join ",")) {
        Stop-Bench "the benchmark binary is stale; rebuild without -SkipBuild"
    }
}

function Ensure-Headless {
    $infoPath = Join-Path $buildRoot "cap-studio-headless.buildinfo"
    if ((Test-Path -LiteralPath $headlessExe -PathType Leaf) -and (Test-Path -LiteralPath $infoPath -PathType Leaf)) {
        $expected = @(Get-Content -LiteralPath $infoPath | Where-Object { $_ -ne "" })
        $current = @(Get-SourceHashes @((Join-Path $studio "src"), (Join-Path $studio "tools/headless")))
        if (($expected -join ",") -eq ($current -join ",")) {
            return
        }
    }
    $logPath = Join-Path $benchDir "report-build.log"
    New-Item -ItemType Directory -Force $benchDir | Out-Null
    $arguments = @(
        "-NoProfile",
        "-ExecutionPolicy",
        "Bypass",
        "-File",
        $buildScript,
        "-Headless",
        "-NoRun",
        "-LockWait",
        [string]$LockWait
    )
    $previous = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        & $powershellExe @arguments *> $logPath
        if ($LASTEXITCODE -ne 0) {
            Stop-Bench "build.ps1 -Headless failed; see $logPath"
        }
    } finally {
        $ErrorActionPreference = $previous
    }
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

        $checkOutRoot = $buildRoot
        $started = Get-Date
        $resultsPath = ""
        $exitCode = 1
        if ($UseBenchTarget) {
            $benchFixture = if ($Fixture -ne "") { Resolve-UserPath $Fixture $studio } else { Join-Path $studio ".build/fixtures/sync-a-1080p60.mp4" }
            if (-not $SkipThisBuild) {
                $buildOut = Join-Path $passRoot "build.out.log"
                $buildErr = Join-Path $passRoot "build.err.log"
                $buildArgs = @(
                    "-NoProfile",
                    "-ExecutionPolicy",
                    "Bypass",
                    "-File",
                    $buildScript,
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
            } else {
                Assert-BenchBinary
            }
            if (-not (Test-Path -LiteralPath $benchExe -PathType Leaf)) {
                throw "no $benchExe; run build.ps1 -Bench or drop -SkipBuild"
            }
            if (-not (Test-Path -LiteralPath $benchFixture -PathType Leaf)) {
                & $powershellExe -NoProfile -ExecutionPolicy Bypass -File $fixturesScript | Out-Null
                if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $benchFixture -PathType Leaf)) {
                    throw "the fixture is missing: $benchFixture; run scripts/fixtures.ps1"
                }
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
                            args         = "--bench-steps $BenchSteps --bench-step-frames $BenchStepFrames"
                            env          = @{}
                            metrics      = $outcome.metrics
                            log          = $stdoutPath
                        })
                }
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

function Write-BenchHistory {
    param($Passes, $IdentityEnv, [string]$Machine, [string]$Runner, [string]$GitRev, [bool]$GitDirty, [string]$FixturePath)
    New-Item -ItemType Directory -Force $benchDir | Out-Null
    foreach ($pass in $Passes) {
        $entry = [ordered]@{
            timestamp = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
            pass      = $pass.Index
            machine   = $Machine
            build     = $(if ($null -ne $pass.Result) { [string]$pass.Result.build } else { "" })
            fixture   = $FixturePath
            runner    = $Runner
            label     = $Label
            git_rev   = $GitRev
            git_dirty = $GitDirty
            env       = $IdentityEnv
            exit      = $pass.ExitCode
            run_dir   = $(if ($pass.ResultsPath -ne "") { Split-Path -Parent $pass.ResultsPath } else { "" })
            cases     = [ordered]@{}
        }
        if ($null -ne $pass.Result) {
            foreach ($row in @($pass.Result.rows)) {
                $metrics = [ordered]@{}
                if ($null -ne $row.metrics) {
                    foreach ($property in $row.metrics.PSObject.Properties) {
                        $metrics[$property.Name] = $property.Value
                    }
                }
                $entry.cases[[string]$row.name] = $metrics
            }
        }
        [IO.File]::AppendAllText($jsonlPath, (($entry | ConvertTo-Json -Depth 8 -Compress) + "`n"), $utf8)
    }
}

if ($NoBaseline -and $Save) {
    Stop-Bench "use only one of -NoBaseline and -Save"
}
if ($Tolerance -lt 0) {
    Stop-Bench "-Tolerance must not be negative"
}
if ($TailTolerance -lt 0) {
    Stop-Bench "-TailTolerance must not be negative"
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
$runner = $(if ($useBenchTarget) { "bench" } else { "app" })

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
$identityEnv = Get-IdentityEnv $parsedEnv

$machine = $env:COMPUTERNAME
$gitRev = (@(Get-GitText @("rev-parse", "--short", "HEAD")) | Select-Object -First 1)
if ($null -eq $gitRev) { $gitRev = "" }
$gitStatus = @(Get-GitText @("status", "--porcelain"))
$gitDirty = ($gitStatus.Count -gt 0)
$odinVersion = Get-OdinVersion

$benchFixture = if ($Fixture -ne "") { Resolve-UserPath $Fixture $studio } else { Join-Path $studio ".build/fixtures/sync-a-1080p60.mp4" }
$fixturePath = $benchFixture
$fixtureSha = Get-Sha256 $fixturePath
$fixtureBytes = 0
if (Test-Path -LiteralPath $fixturePath -PathType Leaf) {
    $fixtureBytes = (Get-Item -LiteralPath $fixturePath).Length
}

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
                Write-Host "bench: pass $index/$Repeat ($caseList, build+run)"
            } else {
                Write-Host "bench: pass $index/$Repeat ($caseList, -SkipBuild)"
            }
        }
        $pass = Invoke-BenchPass -Index $index -SkipThisBuild $skipThisBuild -UseBenchTarget $useBenchTarget
        $passes.Add($pass)
        if ($pass.ResultsPath -eq "") {
            Stop-Bench "pass $index produced no results.json; see $($pass.ErrorLog)"
        }
        if ($pass.Result -and $pass.Result.fixture) {
            $fixturePath = [string]$pass.Result.fixture
        }
    }
} finally {
    Exit-StudioLock $perfLock
}

$fixtureSha = Get-Sha256 $fixturePath
$fixtureBytes = 0
if (Test-Path -LiteralPath $fixturePath -PathType Leaf) {
    $fixtureBytes = (Get-Item -LiteralPath $fixturePath).Length
}

Write-BenchHistory -Passes $passes -IdentityEnv $identityEnv -Machine $machine -Runner $runner -GitRev $gitRev -GitDirty $gitDirty -FixturePath $fixturePath

if ($Save) {
    foreach ($pass in $passes) {
        if ($pass.ExitCode -ne 0) {
            Stop-Bench "pass $($pass.Index) failed (exit $($pass.ExitCode)); refusing to save a baseline"
        }
    }
}

Ensure-Headless

$reportArgs = @("--bench-report")
foreach ($pass in $passes) {
    $reportArgs += @("--results", $pass.ResultsPath)
}
$reportArgs += @("--baseline", $baselinePath)
$reportArgs += @("--machine", $machine)
$reportArgs += @("--runner", $runner)
$reportArgs += @("--updated", (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ"))
$reportArgs += @("--fixture", $fixturePath)
if ($fixtureSha -ne "") {
    $reportArgs += @("--fixture-sha256", $fixtureSha)
}
$reportArgs += @("--fixture-bytes", [string]$fixtureBytes)
if ($gitRev -ne "") {
    $reportArgs += @("--git-rev", $gitRev)
}
$reportArgs += @("--git-dirty", $(if ($gitDirty) { "true" } else { "false" }))
if ($odinVersion -ne "") {
    $reportArgs += @("--odin-version", $odinVersion)
}
foreach ($name in $identityEnv.Keys) {
    $reportArgs += @("--env", ("{0}={1}" -f $name, $identityEnv[$name]))
}
if ($PSBoundParameters.ContainsKey("Tolerance")) {
    $reportArgs += @("--tolerance", (ConvertTo-InvariantText $Tolerance))
}
if ($PSBoundParameters.ContainsKey("TailTolerance")) {
    $reportArgs += @("--tail-tolerance", (ConvertTo-InvariantText $TailTolerance))
}
if ($Save) {
    $reportArgs += "--save"
}
if ($NoBaseline) {
    $reportArgs += "--no-baseline"
}
if ($Json) {
    $reportArgs += "--json"
}

& $headlessExe @reportArgs
$reportExit = $LASTEXITCODE
$passFailed = $false
foreach ($pass in $passes) {
    if ($pass.ExitCode -ne 0) {
        $passFailed = $true
        Write-Host "bench: pass $($pass.Index) exited $($pass.ExitCode); see $($pass.ResultsPath)" -ForegroundColor Red
    }
}
if ($passFailed -and $reportExit -eq 0) {
    exit 1
}
exit $reportExit
