[CmdletBinding()]
param(
    [string]$Case = "scrub",
    [ValidateRange(1, 100)]
    [int]$Repeat = 3,
    [ValidateRange(0, 100)]
    [int]$Warmup = 1,
    [ValidateSet("auto", "default", "perf")]
    [string]$Scale = "default",
    [switch]$Save,
    [string]$Baseline = "",
    [string]$SaveTo = "",
    [switch]$NoBaseline,
    [double]$Tolerance = 30,
    [double]$TailTolerance = 60,
    [string]$Fixture = "",
    [string[]]$Env = @(),
    [ValidateSet("auto", "suite", "bench")]
    [string]$Target = "auto",
    [int]$BenchSteps = 0,
    [int]$BenchStepFrames = 0,
    [switch]$SkipBuild,
    [int]$LockWait = 0,
    [ValidateSet("Idle", "BelowNormal", "Normal", "AboveNormal", "High")]
    [string]$Priority = "High",
    [long]$Affinity = 0,
    [ValidateRange(1, 86400)]
    [int]$TimeoutSeconds = 3600,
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
$defaultBaselinePath = Join-Path $studio "benchmarks/baseline-default.json"
$perfBaselinePath = Join-Path $studio "benchmarks/baseline.json"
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
$taskkill = Join-Path $env:SystemRoot "System32\taskkill.exe"
if (-not (Test-Path -LiteralPath $taskkill)) {
    $taskkill = "taskkill.exe"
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

function Get-PassResultsPath {
    param($Pass)
    $path = [string]$Pass.ResultsPath
    if ($path -ne "" -and (Test-Path -LiteralPath $path -PathType Leaf)) {
        return $path
    }
    if ($path -ne "") {
        $candidate = Join-Path (Split-Path -Parent $path) "results.json"
        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            return $candidate
        }
    }
    $candidate = Join-Path ([string]$Pass.RunDir) "results.json"
    if (Test-Path -LiteralPath $candidate -PathType Leaf) {
        return $candidate
    }
    return ""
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
                if ($affinityMask -ne 0) {
                    try {
                        $process.ProcessorAffinity = [IntPtr]$affinityMask
                    } catch {
                        Write-Host "bench.ps1: warning: could not set affinity: $($_.Exception.Message)" -ForegroundColor Yellow
                    }
                }
                if ($Priority -ne "Normal") {
                    try {
                        $process.PriorityClass = [System.Diagnostics.ProcessPriorityClass]$Priority
                    } catch {
                        Write-Host "bench.ps1: warning: could not set priority: $($_.Exception.Message)" -ForegroundColor Yellow
                    }
                }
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
                } else {
                    try {
                        [void]$process.WaitForExit(5000)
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

function Get-BenchPlan {
    param([string]$Name)
    $planScale = $(if ($Scale -eq "auto") { "default" } else { $Scale })
    $arguments = @(
        "--check-bench",
        "--case",
        $Name,
        "--scale",
        $planScale,
        "--root",
        $studio
    )
    if ($Fixture -ne "") {
        $arguments += @("--fixture", (Resolve-UserPath $Fixture $studio))
    }
    $output = @(& $headlessExe @arguments)
    if ($LASTEXITCODE -ne 0) {
        Stop-Bench "check-bench failed for $Name"
    }
    $plan = [ordered]@{
        case  = $Name
        gates = @()
        env   = @()
    }
    foreach ($line in $output) {
        $text = [string]$line
        $separator = $text.IndexOf("=")
        if ($separator -lt 1) { continue }
        $key = $text.Substring(0, $separator)
        $value = $text.Substring($separator + 1)
        if ($key -eq "env") {
            $plan.env += $value
        } elseif ($key -eq "gate") {
            $plan.gates += $value
        } else {
            $plan[$key] = $value
        }
    }
    foreach ($required in @("test", "target", "runner", "scale", "source", "fixture", "args")) {
        if (-not $plan.Contains($required)) {
            Stop-Bench "check-bench did not report $required for $Name"
        }
    }
    return [pscustomobject]$plan
}

function Invoke-BenchBinary {
    param($Plans, [string]$PassRoot, [bool]$SkipThisBuild)
    if (-not $SkipThisBuild) {
        $buildOut = Join-Path $PassRoot "build.out.log"
        $buildErr = Join-Path $PassRoot "build.err.log"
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

    $rows = @()
    $exitCode = 0
    $fixture = ""
    foreach ($plan in $Plans) {
        if ($plan.fixture -eq "") {
            throw "$($plan.case) has no fixture"
        }
        if (-not (Test-Path -LiteralPath $plan.fixture -PathType Leaf)) {
            & $powershellExe -NoProfile -ExecutionPolicy Bypass -File $fixturesScript | Out-Null
            if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $plan.fixture -PathType Leaf)) {
                throw "the fixture is missing: $($plan.fixture); run scripts/fixtures.ps1"
            }
        }
        if ($fixture -eq "") {
            $fixture = $plan.fixture
        }
        $stdoutPath = Join-Path $PassRoot ("{0}.out.log" -f $plan.case)
        $stderrPath = Join-Path $PassRoot ("{0}.err.log" -f $plan.case)
        $commandArgs = @("--test", $plan.test, "--open", $plan.fixture)
        if ($plan.args -ne "") {
            $commandArgs += @($plan.args -split " ")
        }
        if ($plan.gates.Count -gt 0) {
            foreach ($gate in $plan.gates) {
                $commandArgs += @("--gate", $gate)
            }
        }
        $recordedArgs = $plan.args
        if ($BenchSteps -gt 0) {
            $commandArgs += @("--bench-steps", [string]$BenchSteps)
            $recordedArgs = ("{0} --bench-steps {1}" -f $recordedArgs, $BenchSteps).Trim()
        }
        if ($BenchStepFrames -gt 0) {
            $commandArgs += @("--bench-step-frames", [string]$BenchStepFrames)
            $recordedArgs = ("{0} --bench-step-frames {1}" -f $recordedArgs, $BenchStepFrames).Trim()
        }

        $saved = @{}
        $names = @("CAP_TEST_DIR", "CAP_SETTINGS_PATH")
        foreach ($assignment in $plan.env) {
            $separator = $assignment.IndexOf("=")
            if ($separator -gt 0) {
                $names += $assignment.Substring(0, $separator)
            }
        }
        foreach ($name in $names) {
            $saved[$name] = [Environment]::GetEnvironmentVariable($name, "Process")
        }
        try {
            [Environment]::SetEnvironmentVariable("CAP_TEST_DIR", (Join-Path $PassRoot "test"), "Process")
            [Environment]::SetEnvironmentVariable("CAP_SETTINGS_PATH", (Join-Path $PassRoot "settings.json"), "Process")
            foreach ($assignment in $plan.env) {
                $separator = $assignment.IndexOf("=")
                if ($separator -gt 0) {
                    [Environment]::SetEnvironmentVariable($assignment.Substring(0, $separator), $assignment.Substring($separator + 1), "Process")
                }
            }
            $run = Invoke-ProcessWithTimeout -FilePath $benchExe -Arguments $commandArgs `
                -WorkingDirectory $studio -TimeoutSeconds $TimeoutSeconds `
                -StdOutPath $stdoutPath -StdErrPath $stderrPath -Environment $null
        } finally {
            foreach ($name in $saved.Keys) {
                [Environment]::SetEnvironmentVariable($name, $saved[$name], "Process")
            }
        }

        if ($run.TimedOut) {
            Stop-Bench "$($plan.case) timed out after $TimeoutSeconds s; killed its process tree (see $stdoutPath)"
        }
        if (-not $run.Started) {
            Stop-Bench "$($plan.case) did not start: $($run.Error)"
        }
        $caseExit = $run.ExitCode
        if ($null -ne $caseExit -and $caseExit -ne 0) {
            $exitCode = $caseExit
        }
        $jsonLine = $null
        if (Test-Path -LiteralPath $stdoutPath) {
            $jsonLine = Get-Content -LiteralPath $stdoutPath -Encoding UTF8 |
                Where-Object { $_.TrimStart().StartsWith('{"test":') } |
                Select-Object -Last 1
        }
        if ($null -eq $jsonLine) {
            throw "$($plan.case) printed no JSON result; see $stdoutPath"
        }
        $outcome = $jsonLine | ConvertFrom-Json
        $status = $(if ($caseExit -eq 0 -and $outcome.ok) { "PASS" } else { "FAIL" })
        $limit = $(if ($plan.gates.Count -gt 0) { $plan.gates -join ";" } else { "baseline" })
        $envMap = [ordered]@{}
        foreach ($assignment in $plan.env) {
            $separator = $assignment.IndexOf("=")
            if ($separator -gt 0) {
                $envMap[$assignment.Substring(0, $separator)] = $assignment.Substring($separator + 1)
            }
        }
        $rows += [ordered]@{
            name         = [string]$outcome.test
            base         = [string]$outcome.test
            status       = $status
            tier         = 2
            ok           = [bool]$outcome.ok
            wall_seconds = 0
            seconds      = $outcome.seconds
            measured     = ""
            limit        = $limit
            details      = [string]$outcome.detail
            args         = $recordedArgs
            env          = $envMap
            metrics      = $outcome.metrics
            log          = $stdoutPath
        }
    }
    return [pscustomobject]@{
        ExitCode = $exitCode
        Fixture  = $fixture
        Rows     = $rows
    }
}

function Invoke-SuiteBinary {
    param($Plans, [string]$PassRoot, [bool]$SkipThisBuild)
    $stdoutPath = Join-Path $PassRoot "check.out.log"
    $stderrPath = Join-Path $PassRoot "check.err.log"
    $testNames = @($Plans | ForEach-Object { $_.test } | Select-Object -Unique)
    $arguments = @(
        "-NoProfile",
        "-ExecutionPolicy",
        "Bypass",
        "-File",
        $checkScript,
        "-Only",
        ($testNames -join ","),
        "-ReleaseBuild",
        "-LockWait",
        [string]$LockWait
    )
    if ($effectiveScale -eq "perf") {
        $arguments += "-Perf"
    }
    $arguments += "-PerfLockHeld"
    if ($Fixture -ne "") {
        $arguments += @("-Fixture", $Fixture)
    }
    if ($SkipThisBuild) {
        $arguments += "-SkipBuild"
    }
    $run = Invoke-ProcessWithTimeout -FilePath $powershellExe -Arguments $arguments `
        -WorkingDirectory $studio -TimeoutSeconds $TimeoutSeconds `
        -StdOutPath $stdoutPath -StdErrPath $stderrPath -Environment $null
    if ($run.TimedOut) {
        Stop-Bench "the suite and its children timed out after $TimeoutSeconds s; killed the process tree (see $stdoutPath)"
    }
    if (-not $run.Started) {
        Stop-Bench "check.ps1 did not start: $($run.Error)"
    }
    $exitCode = $run.ExitCode
    $resultsPath = ""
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
        $resultsPath = Get-NewestResultsPath -ChecksRoot (Join-Path $buildRoot "checks") -Started (Get-Date).AddMinutes(-5)
    }
    return [pscustomobject]@{
        ExitCode    = $exitCode
        ResultsPath = $resultsPath
        Log         = $stdoutPath
        ErrorLog    = $stderrPath
    }
}

function Invoke-BenchPass {
    param([int]$Index, [bool]$SkipThisBuild, $Plans, [bool]$UseBenchTarget, [string]$Runner)
    $stamp = Get-Date -Format "yyyyMMdd-HHmmss"
    $passRoot = Join-Path $benchDir ("pass-$stamp-$PID-$Index")
    New-Item -ItemType Directory -Force $passRoot | Out-Null
    $testDir = Join-Path $passRoot "test"
    New-Item -ItemType Directory -Force $testDir | Out-Null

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
    $started = Get-Date
    try {
        [Environment]::SetEnvironmentVariable("CAP_TEST_DIR", $testDir, "Process")
        [Environment]::SetEnvironmentVariable("CAP_SETTINGS_PATH", (Join-Path $passRoot "settings.json"), "Process")
        foreach ($name in $parsedEnv.Keys) {
            [Environment]::SetEnvironmentVariable($name, $parsedEnv[$name], "Process")
        }

        $exitCode = 1
        $resultsPath = ""
        if ($UseBenchTarget) {
            $run = Invoke-BenchBinary -Plans $Plans -PassRoot $passRoot -SkipThisBuild $SkipThisBuild
            $exitCode = $run.ExitCode
            $status = $(if ($exitCode -eq 0) { "PASS" } else { "FAIL" })
            $document = [ordered]@{
                overall         = $status
                run_dir         = $passRoot
                tier            = 2
                fixture         = $run.Fixture
                compare_fixture = $run.Fixture
                machine         = $env:COMPUTERNAME
                started         = $started.ToUniversalTime().ToString("yyyy-MM-dd HH:mm:ss") + " UTC"
                build           = "Release (bench target)"
                only            = (($Plans | ForEach-Object { $_.case }) -join ",")
                gates           = "baseline only"
                project         = ""
                rows            = $run.Rows
            }
            $resultsPath = Join-Path $passRoot "results.json"
            [IO.File]::WriteAllText($resultsPath, (($document | ConvertTo-Json -Depth 8) + "`n"), $utf8)
        } else {
            $run = Invoke-SuiteBinary -Plans $Plans -PassRoot $passRoot -SkipThisBuild $SkipThisBuild
            $exitCode = $run.ExitCode
            $resultsPath = $run.ResultsPath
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
        RunDir      = $passRoot
        Result      = $result
        Log         = $(if ($UseBenchTarget) { $passRoot } else { Join-Path $passRoot "check.out.log" })
        ErrorLog    = $(if ($UseBenchTarget) { $passRoot } else { Join-Path $passRoot "check.err.log" })
        Runner      = $Runner
    }
}

function Write-BenchHistory {
    param($Passes, $IdentityEnv, [string]$Machine, [string]$GitRev, [bool]$GitDirty, [string]$FixturePath)
    New-Item -ItemType Directory -Force $benchDir | Out-Null
    foreach ($pass in $Passes) {
        $entry = [ordered]@{
            timestamp = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
            pass      = $pass.Index
            machine   = $Machine
            build     = $(if ($null -ne $pass.Result) { [string]$pass.Result.build } else { "" })
            fixture   = $FixturePath
            runner    = $pass.Runner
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

if ($NoBaseline -and ($Save -or $SaveTo -ne "")) {
    Stop-Bench "use only one of -NoBaseline and -Save/-SaveTo"
}
if ($Baseline -ne "" -and $SaveTo -ne "") {
    Stop-Bench "use only one of -Baseline and -SaveTo"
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
$affinityMask = [long]0
if ($Affinity -ne 0) {
    $allowedMask = [long][System.Diagnostics.Process]::GetCurrentProcess().ProcessorAffinity
    if (($Affinity -band (-bnot $allowedMask)) -ne 0) {
        Stop-Bench ("-Affinity 0x{0:x} selects processors this machine does not have (allowed 0x{1:x})" -f $Affinity, $allowedMask)
    }
    $affinityMask = $Affinity
}
if ($BenchSteps -lt 0 -or $BenchStepFrames -lt 0) {
    Stop-Bench "-BenchSteps and -BenchStepFrames must not be negative"
}
if (-not (Test-Path -LiteralPath $checkScript -PathType Leaf)) {
    Stop-Bench "check.ps1 not found: $checkScript"
}

$cases = @($Case -split "," | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne "" })
if ($cases.Count -eq 0) {
    Stop-Bench "-Case needs at least one row name"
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
$identityEnv = Get-IdentityEnv $parsedEnv

$machine = $env:COMPUTERNAME
$gitRev = (@(Get-GitText @("rev-parse", "--short", "HEAD")) | Select-Object -First 1)
if ($null -eq $gitRev) { $gitRev = "" }
$gitStatus = @(Get-GitText @("status", "--porcelain"))
$gitDirty = ($gitStatus.Count -gt 0)
$odinVersion = Get-OdinVersion

New-Item -ItemType Directory -Force $benchDir | Out-Null
Ensure-Headless

$plans = @()
foreach ($name in $cases) {
    $plans += Get-BenchPlan -Name $name
}
$scales = @($plans | ForEach-Object { $_.scale } | Select-Object -Unique)
if ($scales.Count -ne 1) {
    Stop-Bench "the selected cases use different scales ($($scales -join ',')); run them separately"
}
$effectiveScale = [string]$scales[0]
$targets = @($plans | ForEach-Object { $_.target } | Select-Object -Unique)
if ($targets.Count -ne 1 -and $Target -eq "auto") {
    Stop-Bench "the selected cases mix bench and suite targets; run them separately or pass -Target"
}
$target = [string]$targets[0]
if ($Target -ne "auto") {
    $target = $Target
}
if ($Target -eq "bench" -and $targets -contains "suite") {
    Stop-Bench "-Target bench cannot run suite cases: $(($plans | Where-Object { $_.target -eq 'suite' }).case -join ',')"
}
if ($Target -eq "suite") {
    foreach ($plan in $plans) {
        if ($plan.scale -eq "perf" -and $plan.case -ne $plan.test) {
            Stop-Bench "$($plan.case) has no perf-scale suite row; use -Target bench or -Scale default"
        }
    }
}
$useBenchTarget = ($target -eq "bench")
$runner = $(if ($useBenchTarget) { "bench" } else { "app" })

$selectedBaseline = if ($Baseline -ne "") {
    Resolve-UserPath $Baseline $studio
} elseif ($effectiveScale -eq "perf") {
    $perfBaselinePath
} else {
    $defaultBaselinePath
}
$savePath = ""
if ($SaveTo -ne "") {
    $savePath = Resolve-UserPath $SaveTo $studio
} elseif ($Save) {
    $savePath = $selectedBaseline
}
if ($savePath -ne "" -and $Repeat -lt 2) {
    Stop-Bench "-Save and -SaveTo need -Repeat 2 or more so the baseline keeps a noise range"
}
if ($savePath -ne "" -and $gitDirty) {
    Write-Host "bench.ps1: warning: saving a baseline from a dirty tree; the git revision is recorded but the tree is not reproducible" -ForegroundColor Yellow
}

$benchFixture = if ($Fixture -ne "") {
    Resolve-UserPath $Fixture $studio
} elseif ($plans.Count -gt 0 -and $plans[0].fixture -ne "") {
    [string]$plans[0].fixture
} else {
    ""
}
$fixturePath = $benchFixture

$perfLock = Enter-StudioLock -Name "perf" -WaitSeconds $LockWait
if ($null -eq $perfLock) {
    Stop-Bench "another agent is running performance measurements on this machine; pass -LockWait <seconds>"
}
if (-not $Json) {
    $affinityText = $(if ($affinityMask -ne 0) { "0x{0:x}" -f $affinityMask } else { "default (all processors)" })
    Write-Host "bench: measured processes run at $Priority priority, affinity $affinityText; children inherit the affinity mask"
}
$passes = New-Object System.Collections.Generic.List[object]
try {
    for ($warm = 1; $warm -le $Warmup; $warm += 1) {
        if (-not $Json) {
            Write-Host "bench: warmup $warm/$Warmup ($Case, $effectiveScale scale; result discarded)"
        }
        $warmPass = Invoke-BenchPass -Index 0 -SkipThisBuild $SkipBuild -Plans $plans -UseBenchTarget $useBenchTarget -Runner $runner
        if ($warmPass.ResultsPath -eq "") {
            Stop-Bench "warmup produced no results; see $($warmPass.ErrorLog)"
        }
        if ($warmPass.ExitCode -ne 0) {
            Write-Host "bench.ps1: warning: the warmup failed; the measured passes follow (see $($warmPass.ResultsPath))" -ForegroundColor Yellow
        }
    }
    for ($index = 1; $index -le $Repeat; $index += 1) {
        $skipThisBuild = $SkipBuild -or ($Warmup -gt 0) -or ($index -gt 1)
        if (-not $Json) {
            if ($index -eq 1 -and -not $skipThisBuild) {
                Write-Host "bench: pass $index/$Repeat ($Case, $effectiveScale scale, build+run)"
            } else {
                Write-Host "bench: pass $index/$Repeat ($Case, $effectiveScale scale, -SkipBuild)"
            }
        }
        $pass = Invoke-BenchPass -Index $index -SkipThisBuild $skipThisBuild -Plans $plans -UseBenchTarget $useBenchTarget -Runner $runner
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

Write-BenchHistory -Passes $passes -IdentityEnv $identityEnv -Machine $machine -GitRev $gitRev -GitDirty $gitDirty -FixturePath $fixturePath

if ($savePath -ne "") {
    foreach ($pass in $passes) {
        if ($pass.ExitCode -ne 0) {
            Stop-Bench "pass $($pass.Index) failed (exit $($pass.ExitCode)); refusing to save a baseline"
        }
        $resultsPath = Get-PassResultsPath $pass
        if ($resultsPath -eq "") {
            Stop-Bench "pass $($pass.Index) wrote no results.json; refusing to save a baseline"
        }
        $document = Get-Content -LiteralPath $resultsPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $rows = @($document.rows)
        if ($rows.Count -eq 0) {
            Stop-Bench "pass $($pass.Index) has no result rows in $resultsPath; refusing to save a baseline"
        }
        foreach ($row in $rows) {
            $status = [string]$row.status
            if ($status -ne "PASS") {
                Stop-Bench "pass $($pass.Index) row '$([string]$row.name)' is '$status' in $resultsPath; refusing to save a baseline"
            }
        }
    }
}

$rowFixtures = @{}
foreach ($plan in $plans) {
    $planFixture = [string]$plan.fixture
    if ($planFixture -eq "") { continue }
    foreach ($key in @([string]$plan.case, [string]$plan.test)) {
        if ($key -ne "" -and -not $rowFixtures.ContainsKey($key)) {
            $rowFixtures[$key] = $planFixture
        }
    }
}

$fixtureGroups = [ordered]@{}
foreach ($pass in $passes) {
    if ($null -eq $pass.Result) { continue }
    foreach ($row in @($pass.Result.rows)) {
        $name = [string]$row.name
        $fixture = $(if ($rowFixtures.ContainsKey($name)) { [string]$rowFixtures[$name] } else { $fixturePath })
        if (-not $fixtureGroups.Contains($fixture)) {
            $fixtureGroups[$fixture] = New-Object System.Collections.Generic.List[string]
        }
        if (-not $fixtureGroups[$fixture].Contains($name)) {
            $fixtureGroups[$fixture].Add($name)
        }
    }
}

$reports = New-Object System.Collections.Generic.List[object]
$groupIndex = 0
foreach ($fixture in $fixtureGroups.Keys) {
    $groupIndex += 1
    $cases = @($fixtureGroups[$fixture])
    $inputs = @()
    if ($fixtureGroups.Count -eq 1) {
        $inputs = @($passes | ForEach-Object { $_.ResultsPath })
    } else {
        foreach ($pass in $passes) {
            $source = Get-PassResultsPath $pass
            if ($source -eq "") {
                Stop-Bench "pass $($pass.Index) wrote no results.json; cannot report '$fixture'"
            }
            $document = Get-Content -LiteralPath $source -Raw -Encoding UTF8 | ConvertFrom-Json
            $groupDocument = [ordered]@{}
            foreach ($property in $document.PSObject.Properties) {
                $groupDocument[$property.Name] = $property.Value
            }
            $groupDocument.fixture = $fixture
            $groupDocument.compare_fixture = $fixture
            $groupDocument.rows = @($document.rows | Where-Object { $cases -contains [string]$_.name })
            $outputPath = Join-Path ([string]$pass.RunDir) ("report-{0}-{1}.json" -f $groupIndex, $pass.Index)
            [IO.File]::WriteAllText($outputPath, (($groupDocument | ConvertTo-Json -Depth 12) + "`n"), $utf8)
            $inputs += $outputPath
        }
    }
    $reports.Add([pscustomobject]@{
        Fixture = [string]$fixture
        Inputs  = $inputs
    })
}
if ($reports.Count -eq 0) {
    $reports.Add([pscustomobject]@{
        Fixture = $fixturePath
        Inputs  = @($passes | ForEach-Object { $_.ResultsPath })
    })
}

Ensure-Headless

$reportExit = 0
foreach ($report in $reports) {
    $reportFixture = [string]$report.Fixture
    $reportArgs = @("--bench-report")
    foreach ($resultsPath in $report.Inputs) {
        $reportArgs += @("--results", [string]$resultsPath)
    }
    if ($savePath -ne "") {
        $reportArgs += @("--baseline", $savePath)
        $reportArgs += "--save"
    } else {
        $reportArgs += @("--baseline", $selectedBaseline)
    }
    $reportArgs += @("--machine", $machine)
    $reportArgs += @("--runner", $runner)
    $reportArgs += @("--updated", (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ"))
    $reportArgs += @("--fixture", $reportFixture)
    $fixtureSha = Get-Sha256 $reportFixture
    if ($fixtureSha -ne "") {
        $reportArgs += @("--fixture-sha256", $fixtureSha)
    }
    $fixtureBytes = 0
    if ($reportFixture -ne "" -and (Test-Path -LiteralPath $reportFixture -PathType Leaf)) {
        $fixtureBytes = (Get-Item -LiteralPath $reportFixture).Length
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
    if ($NoBaseline) {
        $reportArgs += "--no-baseline"
    }
    if ($Json) {
        $reportArgs += "--json"
    }

    & $headlessExe @reportArgs
    if ($null -ne $LASTEXITCODE -and $LASTEXITCODE -ne 0 -and $reportExit -eq 0) {
        $reportExit = [int]$LASTEXITCODE
    }
}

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
