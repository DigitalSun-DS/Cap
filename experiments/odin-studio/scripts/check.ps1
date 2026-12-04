[CmdletBinding()]
param(
    [string]$Fixture = "",
    [string]$CapProject,
    [string]$OpenProject,
    [switch]$SkipBuild,
    [switch]$SkipBenchmarks,
    [double]$PlayerSeconds = 60,
    [double]$AvSyncSeconds = 12,
    [double]$ExportBpp,
    [ValidateSet("0", "1", "2", "all")]
    [string]$Tier = "all",
    [switch]$DebugBuild,
    [switch]$ReleaseBuild,
    [switch]$Perf,
    [switch]$PerfLockHeld,
    [switch]$Bench,
    [switch]$DenySkips,
    [switch]$Headless,
    [switch]$UpdateGoldens,
    [string]$Only = "",
    [int]$LockWait = 0
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$modelTimeout = 120
$buildTimeout = 900

$studio = Split-Path -Parent $PSScriptRoot
$outDir = $env:CAP_BUILD_DIR
if (-not $outDir) { $outDir = Join-Path $studio ".build" }
if ($Headless) {
    $exe = Join-Path $outDir "cap-studio-headless.exe"
    $modeFile = Join-Path $outDir "cap-studio-headless.mode"
    $buildInfoPath = Join-Path $outDir "cap-studio-headless.buildinfo"
} else {
    $exe = Join-Path $outDir "cap-studio.exe"
    $modeFile = Join-Path $outDir "cap-studio.mode"
    $buildInfoPath = Join-Path $outDir "cap-studio.buildinfo"
}
$buildKeyPath = Join-Path $outDir "cap-studio.buildkey"
$buildScript = Join-Path $studio "build.ps1"
$fixturesScript = Join-Path $studio "scripts/fixtures.ps1"
$powershellExe = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
if (-not (Test-Path -LiteralPath $powershellExe)) {
    $powershellExe = "powershell.exe"
}
$taskkill = Join-Path $env:SystemRoot "System32\taskkill.exe"
if (-not (Test-Path -LiteralPath $taskkill)) {
    $taskkill = "taskkill.exe"
}
. (Join-Path $PSScriptRoot "CheckLib.ps1")

$script:runFailed = $false
$script:skipBuild = [bool]$SkipBuild
$script:buildSummary = ""
$script:buildMode = "Debug"
$script:buildModeReason = "unresolved"
$script:registryRows = @()
$script:tierIndex = 2
if ($Tier -ne "all") {
    $script:tierIndex = [int]$Tier
}
if ($Headless) {
    if ($Tier -eq "2") {
        Write-Host "check.ps1: -Headless cannot run tier 2; use the app binary" -ForegroundColor Red
        exit 1
    }
    $script:tierIndex = 1
}
if ($DebugBuild -and $ReleaseBuild) {
    Write-Host "check.ps1: use only one of -DebugBuild and -ReleaseBuild" -ForegroundColor Red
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
}
if ($Bench -and $SkipBenchmarks) {
    Write-Host "check.ps1: -Bench cannot be combined with -SkipBenchmarks" -ForegroundColor Red
    exit 1
}
if ($Bench) {
    $Perf = [switch]::new($true)
    if ($Only -eq "") {
        $Only = "scrub"
    }
}

$script:useOnly = ($Only -ne "")
$script:onlyNames = @()
if ($script:useOnly) {
    $script:onlyNames = @($Only -split "," | ForEach-Object { $_.Trim().ToLowerInvariant() } | Where-Object { $_ -ne "" })
    if ($script:onlyNames.Count -eq 0) {
        Write-Host "check.ps1: -Only needs at least one name" -ForegroundColor Red
        exit 1
    }
}

$script:fixtureWasSet = $PSBoundParameters.ContainsKey("Fixture") -and $Fixture -ne ""

$script:fixturePath = ""
$script:compareFixturePath = ""
$script:openProjectPath = ""
$script:capProjectPath = ""

function Stop-Check {
    param([string]$Message)
    Write-Host "check.ps1: $Message" -ForegroundColor Red
    exit 1
}

function Resolve-ToolPath {
    param([string]$Name, [string]$EnvironmentName, [string]$BundledPath)
    $override = [Environment]::GetEnvironmentVariable($EnvironmentName, "Process")
    if (-not [string]::IsNullOrEmpty($override)) {
        if (Test-Path -LiteralPath $override -PathType Leaf) {
            return [IO.Path]::GetFullPath($override)
        }
        return ""
    }
    if (Test-Path -LiteralPath $BundledPath -PathType Leaf) {
        return [IO.Path]::GetFullPath($BundledPath)
    }
    $command = Get-Command $Name -ErrorAction SilentlyContinue
    if ($null -ne $command) {
        return $command.Source
    }
    return ""
}

function Resolve-Odin {
    $odin = (Get-Command odin -ErrorAction SilentlyContinue).Source
    if (-not $odin) {
        $odin = "C:\development\tools\odin\odin.exe"
    }
    if (-not (Test-Path -LiteralPath $odin)) {
        return ""
    }
    return $odin
}

function Get-OdinVersion {
    param([string]$Odin)
    if ($Odin -eq "") {
        return ""
    }
    $text = (& $Odin version | Out-String).Trim()
    if ($text -match '(dev-\S+)') {
        return $Matches[1]
    }
    return $text
}

function Get-TestRegistry {
    $odin = Resolve-Odin
    if ($odin -eq "") {
        throw "tier 0 needs odin on PATH or at C:\development\tools\odin\odin.exe"
    }
    New-Item -ItemType Directory -Force $outDir | Out-Null
    $headlessExe = Join-Path $outDir "cap-studio-headless.exe"
    $listLock = Enter-StudioLock -Name ("build-" + (Resolve-UserPath $outDir $studio)) -WaitSeconds 120
    if ($null -eq $listLock) {
        throw "another check.ps1 or build.ps1 run is using the headless test binary in $outDir"
    }
    try {
        $sources = @(
            (Join-Path $studio "src"),
            (Join-Path $studio "tools/headless")
        )
        $odinSources = @(Get-ChildItem -Recurse -File -Filter *.odin -Path $sources)
        $newestSource = $odinSources |
            Sort-Object LastWriteTime -Descending |
            Select-Object -First 1
        $rebuild = -not (Test-Path -LiteralPath $headlessExe)
        if (-not $rebuild) {
            $exeItem = Get-Item -LiteralPath $headlessExe
            $rebuild = ($null -ne $newestSource -and $newestSource.LastWriteTime -gt $exeItem.LastWriteTime)
        }
        if ($rebuild -and $script:skipBuild -and $Headless) {
            if (-not (Test-Path -LiteralPath $headlessExe)) {
                throw "binary not found: $headlessExe"
            }
            $rebuild = $false
        }
        if ($rebuild) {
            Push-Location $studio
            try {
                & $odin build "tools/headless" "-out:$headlessExe" "-debug" | Out-Null
                if ($LASTEXITCODE -ne 0) {
                    throw "odin could not build the headless test binary"
                }
            } finally {
                Pop-Location
            }
            $headlessHashes = @($odinSources |
                    Sort-Object FullName |
                    ForEach-Object { (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash })
            Set-Content -LiteralPath (Join-Path $outDir "cap-studio-headless.mode") -Value "Debug" -Encoding ASCII
            Set-Content -LiteralPath (Join-Path $outDir "cap-studio-headless.buildinfo") -Value ($headlessHashes -join "`n") -Encoding ASCII
            Set-Content -LiteralPath (Join-Path $outDir "odin.version") -Value (Get-OdinVersion $odin) -Encoding ASCII
        }
        $playerSecondsText = ConvertTo-InvariantText $PlayerSeconds
        $avSyncSecondsText = ConvertTo-InvariantText $AvSyncSeconds
        $output = & $headlessExe --list-tests --json --all-tiers --player-seconds $playerSecondsText --av-sync-seconds $avSyncSecondsText
        if ($LASTEXITCODE -ne 0 -or $null -eq $output) {
            throw "could not read --list-tests --json from $headlessExe"
        }
        $rows = ConvertFrom-Json -InputObject ([string]::Join("", @($output)))
        return $rows
    } finally {
        Exit-StudioLock $listLock
    }
}

function Get-TierZeroChecks {
    param($Rows)
    if ($null -eq $Rows) {
        $Rows = @(Get-TestRegistry)
    }
    $checks = [ordered]@{}
    foreach ($row in @($Rows)) {
        if ([int]$row.tier -eq 0 -and [string]$row.scope -eq "package" -and [string]$row.package -ne "") {
            $checks[[string]$row.name] = [string]$row.package
        }
    }
    if ($checks.Count -eq 0) {
        throw "the test registry has no tier 0 package suites"
    }
    $checks["packages"] = "tools/test-all"
    return $checks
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

function Test-DesktopLocked {
    return $null -ne (Get-Process LogonUI, LockApp -ErrorAction SilentlyContinue)
}

function Invoke-PackageCheck {
    param(
        [string]$Name,
        [string]$Package,
        [switch]$AllPackages,
        [switch]$Vet
    )
    $odin = Resolve-Odin
    if ($odin -eq "") {
        Write-Host "[$Name] FAIL odin missing; tier 0 needs odin on PATH or at C:\development\tools\odin\odin.exe" -ForegroundColor Red
        $script:runFailed = $true
        return
    }

    Write-Host "[$Name] odin test $Package"
    $packageDir = Join-Path $script:runDir $Name
    New-Item -ItemType Directory -Force -Path $packageDir | Out-Null
    $packagePath = [IO.Path]::GetFullPath((Join-Path $studio $Package))
    $stdoutPath = Join-Path $script:runDir "$Name.out.log"
    $stderrPath = Join-Path $script:runDir "$Name.err.log"
    $environment = @{
        CAP_TEST_DIR      = $packageDir
        CAP_SETTINGS_PATH = (Join-Path $packageDir "settings.json")
    }
    $testArguments = @("test", $packagePath)
    if ($AllPackages) {
        $testArguments += "-all-packages"
    }
    if ($Vet) {
        $testArguments += "-vet"
    }
    $run = Invoke-ProcessWithTimeout -FilePath $odin -Arguments $testArguments -WorkingDirectory $studio -TimeoutSeconds $modelTimeout -StdOutPath $stdoutPath -StdErrPath $stderrPath -Environment $environment
    if ($run.TimedOut) {
        Write-Host ("[{0}] FAIL timeout after {1:0} s" -f $Name, $modelTimeout) -ForegroundColor Red
        $script:runFailed = $true
        return
    }
    if (-not $run.Started) {
        Write-Host "[$Name] FAIL not started: $($run.Error)" -ForegroundColor Red
        $script:runFailed = $true
        return
    }

    $text = (Read-LogText $stdoutPath) + "`n" + (Read-LogText $stderrPath)
    $summary = Get-SuiteSummary $text
    if ($null -eq $summary -or $summary.Count -lt 1) {
        Write-Host "[$Name] FAIL no tests ran; expected a 'Finished N tests' line" -ForegroundColor Red
        $script:runFailed = $true
        return
    }
    $measured = Format-SuiteMeasured $summary
    if ($null -eq $run.ExitCode -or $run.ExitCode -ne 0) {
        Write-Host "[$Name] FAIL exit code $($run.ExitCode); see $Name.out.log and $Name.err.log" -ForegroundColor Red
        $script:runFailed = $true
        return
    }
    Write-Host ("[{0}] PASS {1} ({2:0.0} s)" -f $Name, $measured, $run.Seconds)
}

function Invoke-VetCheck {
    $odin = Resolve-Odin
    if ($odin -eq "") {
        Write-Host "[vet] FAIL odin missing; tier 0 needs odin on PATH or at C:\development\tools\odin\odin.exe" -ForegroundColor Red
        $script:runFailed = $true
        return
    }
    $targets = @(
        @{ Name = "vet-src-release"; Arguments = @("check", "src", "-vet", "-vet-style", "-vet-tabs", "-vet-cast", "-vet-semicolon") },
        @{ Name = "vet-src"; Arguments = @("check", "src", "-vet", "-vet-style", "-vet-tabs", "-vet-cast", "-vet-semicolon", "-vet-unused-procedures", "-vet-packages:main", "-define:SUITE=true") },
        @{ Name = "vet-headless"; Arguments = @("check", "tools/headless", "-vet", "-vet-style", "-vet-tabs", "-vet-cast", "-vet-semicolon", "-vet-unused-procedures", "-vet-packages:main") },
        @{ Name = "vet-bench"; Arguments = @("check", "tools/bench", "-vet", "-vet-style", "-vet-tabs", "-vet-cast", "-vet-semicolon", "-vet-unused-procedures", "-vet-packages:main") },
        @{ Name = "vet-aggregate"; Arguments = @("check", "tools/gen-aggregate", "-vet", "-vet-style", "-vet-tabs", "-vet-cast", "-vet-semicolon") }
    )
    foreach ($target in $targets) {
        $name = [string]$target.Name
        $stdoutPath = Join-Path $script:runDir "$name.out.log"
        $stderrPath = Join-Path $script:runDir "$name.err.log"
        Write-Host ("[{0}] odin {1}" -f $name, ($target.Arguments -join " "))
        $run = Invoke-ProcessWithTimeout -FilePath $odin -Arguments $target.Arguments -WorkingDirectory $studio -TimeoutSeconds $modelTimeout -StdOutPath $stdoutPath -StdErrPath $stderrPath -Environment $null
        if ($run.TimedOut) {
            Write-Host ("[{0}] FAIL timeout after {1:0} s" -f $name, $modelTimeout) -ForegroundColor Red
            $script:runFailed = $true
            continue
        }
        if (-not $run.Started) {
            Write-Host "[$name] FAIL not started: $($run.Error)" -ForegroundColor Red
            $script:runFailed = $true
            continue
        }
        if ($null -eq $run.ExitCode -or $run.ExitCode -ne 0) {
            $text = (Read-LogText $stdoutPath) + "`n" + (Read-LogText $stderrPath)
            foreach ($line in @($text -split "`n" | Where-Object { $_ -match "Error:" } | Select-Object -First 8)) {
                Write-Host ("[{0}] {1}" -f $name, $line.Trim()) -ForegroundColor Red
            }
            Write-Host ("[{0}] FAIL exit code {1}; see {0}.out.log and {0}.err.log" -f $name, $run.ExitCode) -ForegroundColor Red
            $script:runFailed = $true
            continue
        }
        Write-Host ("[{0}] PASS ({1:0.0} s)" -f $name, $run.Seconds)
    }
}

function Get-CheckPlan {
    param(
        [string]$Fixture,
        [bool]$FixtureWasSet,
        [string]$OpenProject,
        [string]$CapProject,
        [switch]$Headless,
        [switch]$DebugBuild,
        [switch]$ReleaseBuild,
        [switch]$Perf
    )
    $headlessExe = Join-Path $outDir "cap-studio-headless.exe"
    if (-not (Test-Path -LiteralPath $headlessExe -PathType Leaf)) {
        throw "the headless binary is missing: $headlessExe"
    }
    $arguments = @("--check-plan", "--tier", [string]$script:tierIndex)
    if ($script:useOnly) {
        $arguments += @("--only", ($script:onlyNames -join ","))
    }
    if ($FixtureWasSet) {
        $arguments += @("--fixture", $Fixture)
    }
    if ($OpenProject -ne "") {
        $arguments += @("--open-project", $OpenProject)
    }
    if ($CapProject -ne "") {
        $arguments += @("--cap-project", $CapProject)
    }
    if ($Headless) { $arguments += "--headless" }
    if ($DebugBuild) { $arguments += "--debug" }
    if ($ReleaseBuild) { $arguments += "--release" }
    if ($Perf) { $arguments += "--perf" }

    $output = @(& $headlessExe @arguments 2>&1)
    if ($LASTEXITCODE -ne 0) {
        $message = @($output | Where-Object { ([string]$_).StartsWith("check-plan:") }) | Select-Object -First 1
        if ($null -eq $message) {
            $message = "the headless binary could not plan this run"
        }
        $text = [string]$message
        if ($text.StartsWith("check-plan: ")) {
            $text = $text.Substring("check-plan: ".Length)
        }
        throw $text
    }
    $plan = @{ Required = @() }
    foreach ($line in $output) {
        $text = [string]$line
        $split = $text.IndexOf("=")
        if ($split -le 0) { continue }
        $key = $text.Substring(0, $split)
        $value = $text.Substring($split + 1)
        if ($key -eq "require") {
            $plan.Required += $value
            continue
        }
        $plan[$key] = $value
    }
    if (-not $plan.ContainsKey("mode") -or -not $plan.ContainsKey("fixture")) {
        throw "the headless binary did not return a run plan"
    }
    return [pscustomobject]@{
        Mode              = [string]$plan["mode"]
        Reason            = [string]$plan["reason"]
        Fixture           = [string]$plan["fixture"]
        CompareFixture    = [string]$plan["compare_fixture"]
        TinyFixture       = [string]$plan["tiny_fixture"]
        CutProject        = [string]$plan["cut_project"]
        TinyCutProject    = [string]$plan["tiny_cut_project"]
        Need              = [string]$plan["needs"]
        Required          = @($plan.Required)
    }
}

function Get-StaleProblems {
    param(
        [string]$RecordedMode,
        [string]$RecordedDefines,
        [bool]$BuildInfoPresent,
        [bool]$HashesMatch,
        [bool]$BuildKeyPresent,
        [bool]$BuildKeyMatches,
        [string]$NewestSource,
        [bool]$SourceIsNewer,
        [switch]$Headless
    )
    $headlessExe = Join-Path $outDir "cap-studio-headless.exe"
    if ($RecordedMode -eq "") {
        return @("the binary has no recorded build mode")
    }
    if (-not (Test-Path -LiteralPath $headlessExe -PathType Leaf)) {
        return @("the headless binary is missing: $headlessExe")
    }
    $arguments = @(
        "--check-stale",
        "--recorded-mode", $RecordedMode,
        "--requested-mode", $script:buildMode,
        "--recorded-defines", $RecordedDefines,
        "--requested-defines", $(if ($Headless) { "" } else { "suite" }),
        "--build-info-present", (ConvertTo-FlagText $BuildInfoPresent),
        "--hashes-match", (ConvertTo-FlagText $HashesMatch),
        "--build-key-present", (ConvertTo-FlagText $BuildKeyPresent),
        "--key-matches", (ConvertTo-FlagText $BuildKeyMatches),
        "--newest-source", $NewestSource,
        "--source-is-newer", (ConvertTo-FlagText $SourceIsNewer)
    )
    $output = @(& $headlessExe @arguments 2>&1)
    foreach ($line in $output) {
        $text = [string]$line
        if (-not $text.StartsWith("stale=")) { continue }
        $message = $text.Substring("stale=".Length)
        if ($message -eq "none" -or $message -eq "") {
            return @()
        }
        return @($message)
    }
    return @("the stale check did not report a result")
}

function Invoke-AggregateCheck {    $odin = Resolve-Odin
    if ($odin -eq "") {
        Write-Host "[aggregate] FAIL odin missing; tier 0 needs odin on PATH or at C:\development\tools\odin\odin.exe" -ForegroundColor Red
        $script:runFailed = $true
        return
    }
    $stdoutPath = Join-Path $script:runDir "aggregate.out.log"
    $stderrPath = Join-Path $script:runDir "aggregate.err.log"
    Write-Host "[aggregate] odin run tools/gen-aggregate -- -check"
    $run = Invoke-ProcessWithTimeout -FilePath $odin -Arguments @("run", "tools/gen-aggregate", "--", "-check") -WorkingDirectory $studio -TimeoutSeconds $modelTimeout -StdOutPath $stdoutPath -StdErrPath $stderrPath -Environment $null
    if ($run.TimedOut) {
        Write-Host ("[aggregate] FAIL timeout after {0:0} s" -f $modelTimeout) -ForegroundColor Red
        $script:runFailed = $true
        return
    }
    if (-not $run.Started) {
        Write-Host "[aggregate] FAIL not started: $($run.Error)" -ForegroundColor Red
        $script:runFailed = $true
        return
    }
    if ($null -eq $run.ExitCode -or $run.ExitCode -ne 0) {
        $text = (Read-LogText $stdoutPath) + "`n" + (Read-LogText $stderrPath)
        foreach ($line in @($text -split "`n" | Where-Object { $_ -match "stale|missing|Error" } | Select-Object -First 4)) {
            Write-Host ("[aggregate] {0}" -f $line.Trim()) -ForegroundColor Red
        }
        Write-Host "[aggregate] FAIL; regenerate with: odin run tools/gen-aggregate" -ForegroundColor Red
        $script:runFailed = $true
        return
    }
    Write-Host ("[aggregate] PASS ({0:0.0} s)" -f $run.Seconds)
}

function Invoke-SelfCheck {    $scriptPath = Join-Path $PSScriptRoot "check-selftest.ps1"
    Write-Host "[selftest] $scriptPath"
    $stdoutPath = Join-Path $script:runDir "selftest.out.log"
    $stderrPath = Join-Path $script:runDir "selftest.err.log"
    $run = Invoke-ProcessWithTimeout -FilePath $powershellExe -Arguments @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $scriptPath) -WorkingDirectory $studio -TimeoutSeconds 60 -StdOutPath $stdoutPath -StdErrPath $stderrPath -Environment $null
    if ($run.TimedOut) {
        Write-Host "[selftest] FAIL the check runner self-test timed out" -ForegroundColor Red
        $script:runFailed = $true
        return
    }
    if (-not $run.Started) {
        Write-Host "[selftest] FAIL not started: $($run.Error)" -ForegroundColor Red
        $script:runFailed = $true
        return
    }
    if ($null -eq $run.ExitCode -or $run.ExitCode -ne 0) {
        Write-Host "[selftest] FAIL exit $($run.ExitCode); see selftest.out.log and selftest.err.log" -ForegroundColor Red
        $script:runFailed = $true
        return
    }
    Write-Host ("[selftest] PASS runner helpers ({0:0.0} s)" -f $run.Seconds)
}

function Test-FixtureHashes {
    param([string[]]$FixturePaths)
    $manifestPath = Join-Path $studio "scripts/fixtures.manifest.json"
    if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
        return
    }
    $manifest = ConvertFrom-Json -InputObject (Get-Content -LiteralPath $manifestPath -Raw)
    $entries = @{}
    foreach ($entry in @($manifest.fixtures)) {
        $entries[[string]$entry.name] = $entry
    }
    foreach ($path in $FixturePaths) {
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            continue
        }
        $name = Split-Path -Leaf $path
        if (-not $entries.ContainsKey($name)) {
            continue
        }
        $entry = $entries[$name]
        $item = Get-Item -LiteralPath $path
        if ([int64]$item.Length -ne [int64]$entry.bytes) {
            throw "fixture $name is $($item.Length) bytes, manifest says $($entry.bytes); run scripts/fixtures.ps1 -Force (add -UpdateManifest for a deliberate manifest rewrite)"
        }
        $hash = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($hash -ne [string]$entry.sha256) {
            throw "fixture $name hash $hash does not match the manifest; run scripts/fixtures.ps1 -Force (add -UpdateManifest for a deliberate manifest rewrite)"
        }
    }
}

function Initialize-Fixtures {
    param([string[]]$FixturePaths)
    $missing = @($FixturePaths | Where-Object { -not (Test-Path -LiteralPath $_ -PathType Leaf) })
    if ($missing.Count -eq 0) {
        return
    }
    $generatedFixtures = @(
        [IO.Path]::GetFullPath((Join-Path $studio ".build/fixtures/tiny-320x180-30.mp4")),
        [IO.Path]::GetFullPath((Join-Path $studio ".build/fixtures/tiny-b-320x180-30.mp4")),
        [IO.Path]::GetFullPath((Join-Path $studio ".build/fixtures/sync-a-1080p60.mp4")),
        [IO.Path]::GetFullPath((Join-Path $studio ".build/fixtures/sync-b-1080p60.mp4")),
        [IO.Path]::GetFullPath((Join-Path $studio ".build/fixtures/bars-1080p60.mp4")),
        [IO.Path]::GetFullPath((Join-Path $studio ".build/fixtures/cut-project.capodin.json")),
        [IO.Path]::GetFullPath((Join-Path $studio ".build/fixtures/cut-tiny-project.capodin.json")),
        [IO.Path]::GetFullPath((Join-Path $studio ".build/fixtures/multi-track-project.capodin.json"))
    )
    foreach ($missingFixture in $missing) {
        if ($generatedFixtures -notcontains [IO.Path]::GetFullPath($missingFixture)) {
            throw "fixture not found: $missingFixture (only generated fixtures are created automatically)"
        }
    }
    if (-not (Test-Path -LiteralPath $fixturesScript -PathType Leaf)) {
        throw "fixture missing and scripts/fixtures.ps1 was not found"
    }
    $fixtureDir = Split-Path -Parent ([IO.Path]::GetFullPath($missing[0]))
    $fixtureLock = Enter-StudioLock -Name ("fixtures-" + (Resolve-UserPath $fixtureDir $studio)) -WaitSeconds 120
    if ($null -eq $fixtureLock) {
        throw "another agent is generating fixtures in $fixtureDir; wait for it to finish or set CAP_BUILD_DIR for this agent"
    }
    try {
        $missing = @($FixturePaths | Where-Object { -not (Test-Path -LiteralPath $_ -PathType Leaf) })
        if ($missing.Count -eq 0) {
            return
        }
        Write-Host "fixtures missing; generating with scripts/fixtures.ps1 (one time, about 20 s) ..."
        $run = Invoke-ProcessWithTimeout -FilePath $powershellExe -Arguments @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $fixturesScript) -WorkingDirectory $studio -TimeoutSeconds 900 -StdOutPath (Join-Path $script:runDir "fixtures.out.log") -StdErrPath (Join-Path $script:runDir "fixtures.err.log") -Environment $null
        if ($run.TimedOut -or $null -eq $run.ExitCode -or $run.ExitCode -ne 0) {
            throw "scripts/fixtures.ps1 failed; see fixtures.out.log and fixtures.err.log"
        }
    } finally {
        Exit-StudioLock $fixtureLock
    }
}

$script:ffmpegPath = Resolve-ToolPath "ffmpeg" "CAP_FFMPEG" (Join-Path $studio "../../target/ffmpeg/bin/ffmpeg.exe")
$script:ffprobePath = Resolve-ToolPath "ffprobe" "CAP_FFPROBE" (Join-Path $studio "../../target/ffmpeg/bin/ffprobe.exe")
if ($script:ffmpegPath -ne "") {
    $env:CAP_FFMPEG = $script:ffmpegPath
}
if ($script:ffprobePath -ne "") {
    $env:CAP_FFPROBE = $script:ffprobePath
}
$env:CAP_GOLDENS_DIR = Join-Path $studio "goldens/render"
if ($UpdateGoldens) {
    $env:CAP_UPDATE_GOLDENS = "1"
} elseif (Test-Path Env:CAP_UPDATE_GOLDENS) {
    Remove-Item Env:CAP_UPDATE_GOLDENS
}

$runId = Get-Date -Format "yyyyMMdd-HHmmss"
$script:runDir = Join-Path (Join-Path $outDir "checks") "$runId-$PID"
$suffix = 1
while (Test-Path -LiteralPath $script:runDir) {
    $script:runDir = Join-Path (Join-Path $outDir "checks") "$runId-$PID-$suffix"
    $suffix += 1
}
New-Item -ItemType Directory -Force -Path $script:runDir | Out-Null
Write-Host "run dir: $script:runDir"

try {
    $script:registryRows = @(Get-TestRegistry)
    $script:packageChecks = Get-TierZeroChecks -Rows $script:registryRows
} catch {
    Stop-Check $_.Exception.Message
}

if ($CapProject -and $OpenProject) {
    Stop-Check "use only one of -CapProject and -OpenProject"
}
$preflightErrors = @()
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
if ($script:useOnly -and $script:onlyNames -contains "cap-project" -and $script:capProjectPath -eq "") {
    Stop-Check "-Only cap-project needs -CapProject <dir>"
}

$plan = $null
try {
    $plan = Get-CheckPlan -Fixture $Fixture -FixtureWasSet $script:fixtureWasSet -OpenProject $script:openProjectPath -CapProject $script:capProjectPath -Headless:([bool]$Headless) -DebugBuild:([bool]$DebugBuild) -ReleaseBuild:([bool]$ReleaseBuild) -Perf:([bool]$Perf)
} catch {
    Stop-Check $_.Exception.Message
}
$script:buildMode = $plan.Mode
$script:buildModeReason = $plan.Reason
$script:fixturePath = $plan.Fixture
$script:compareFixturePath = $plan.CompareFixture
$script:tinyFilePath = $plan.TinyFixture
$script:cutProjectPath = $plan.CutProject
$script:tinyCutProjectPath = $plan.TinyCutProject
$script:requiredFixtures = @($plan.Required)
$script:modelOnly = ($script:requiredFixtures.Count -eq 0)

$script:onlyPackageNames = @($script:onlyNames | Where-Object { $script:packageChecks.Contains($_) })
$script:onlySuiteNames = @($script:onlyNames | Where-Object { -not $script:packageChecks.Contains($_) })

if (-not $script:modelOnly) {
    try {
        Initialize-Fixtures $script:requiredFixtures
        Test-FixtureHashes $script:requiredFixtures
    } catch {
        $preflightErrors += $_.Exception.Message
    }
    foreach ($requiredFixture in $script:requiredFixtures) {
        if (-not (Test-Path -LiteralPath $requiredFixture -PathType Leaf)) {
            $preflightErrors += "fixture not found: $requiredFixture"
        }
    }
}
if (-not $script:modelOnly -and -not $script:skipBuild -and -not (Test-Path -LiteralPath $buildScript -PathType Leaf)) {
    $preflightErrors += "build script not found: $buildScript"
}
if ($script:skipBuild -and -not (Test-Path -LiteralPath $exe -PathType Leaf)) {
    $preflightErrors += "binary not found: $exe"
}

$canRun = $true
if ($preflightErrors.Count -gt 0) {
    Write-Host "check.ps1: preflight failed: $($preflightErrors -join '; ')" -ForegroundColor Red
    $script:runFailed = $true
    $canRun = $false
}

if ($script:useOnly) {
    foreach ($packageName in $script:onlyPackageNames) {
        if ($packageName -eq "packages") {
            Invoke-PackageCheck -Name "packages" -Package $script:packageChecks["packages"] -AllPackages -Vet
        } else {
            Invoke-PackageCheck -Name $packageName -Package $script:packageChecks[$packageName]
        }
    }
} else {
    Invoke-PackageCheck -Name "packages" -Package $script:packageChecks["packages"] -AllPackages -Vet
}

if ((-not $script:useOnly) -or ($script:onlyPackageNames.Count -gt 0)) {
    Invoke-VetCheck
    Invoke-AggregateCheck
}

if (-not $script:useOnly) {
    Invoke-SelfCheck
}

$desktopLocked = $false
if ($canRun -and -not $script:modelOnly) {
    $desktopLocked = Test-DesktopLocked
    if ($desktopLocked) {
        Write-Host "check.ps1: the desktop is locked; window-dependent checks will be reported as failures" -ForegroundColor Yellow
    }
}

if ($canRun -and -not $script:modelOnly) {
    if ($script:skipBuild) {
        $exeItem = Get-Item -LiteralPath $exe
        $recordedMode = ""
        if (Test-Path -LiteralPath $modeFile) {
            $recordedMode = (Get-Content -LiteralPath $modeFile -Raw).Trim()
        }
        $definesFile = Join-Path $outDir "cap-studio.defines"
        $recordedDefines = ""
        if (-not $Headless -and (Test-Path -LiteralPath $definesFile)) {
            $recordedDefines = (Get-Content -LiteralPath $definesFile -Raw).Trim()
        }
        $buildInfoPresent = Test-Path -LiteralPath $buildInfoPath
        $expectedHashes = @()
        if ($buildInfoPresent) {
            $expectedHashes = @(Get-Content -LiteralPath $buildInfoPath)
        }
        $hashSources = @((Join-Path $studio "src"))
        if ($Headless) {
            $hashSources += (Join-Path $studio "tools/headless")
        }
        $currentHashes = @(
            Get-ChildItem -Recurse -File -Filter *.odin -Path $hashSources |
                Sort-Object FullName |
                ForEach-Object { (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash }
        )
        $hashesMatch = (($expectedHashes -join ",") -eq ($currentHashes -join ","))
        $buildKeyPresent = $false
        $keyMatches = $true
        if (-not $Headless) {
            $buildKeyPresent = Test-Path -LiteralPath $buildKeyPath
            $recordedKey = ""
            if ($buildKeyPresent) {
                $recordedKey = (Get-Content -LiteralPath $buildKeyPath -Raw).Trim()
            }
            $keyOutput = & $powershellExe -NoProfile -ExecutionPolicy Bypass -File $buildScript -PrintKey
            $probeExit = $LASTEXITCODE
            $currentKey = ""
            if ($probeExit -eq 0) {
                $currentKey = ([string](@($keyOutput)[0])).Trim()
            }
            $keyMatches = ($probeExit -eq 0 -and $currentKey -ne "" -and $recordedKey -eq $currentKey)
        }
        $newestSource = Get-ChildItem -Recurse -File -Filter *.odin -Path $hashSources |
            Sort-Object LastWriteTime -Descending |
            Select-Object -First 1
        $newestName = ""
        $sourceIsNewer = $false
        if ($null -ne $newestSource) {
            $newestName = $newestSource.Name
            $sourceIsNewer = $newestSource.LastWriteTime -gt $exeItem.LastWriteTime
        }
        $versionPath = Join-Path $outDir "odin.version"
        $recordedVersion = ""
        if (Test-Path -LiteralPath $versionPath) {
            $recordedVersion = (Get-Content -LiteralPath $versionPath -Raw).Trim()
        }
        $currentVersion = Get-OdinVersion (Resolve-Odin)
        $stale = @(Get-StaleProblems -RecordedMode $recordedMode -RecordedDefines $recordedDefines -BuildInfoPresent $buildInfoPresent -HashesMatch $hashesMatch -BuildKeyPresent $buildKeyPresent -BuildKeyMatches $keyMatches -NewestSource $newestName -SourceIsNewer $sourceIsNewer -Headless:([bool]$Headless))
        if ($recordedVersion -ne $currentVersion) {
            $stale += "the Odin toolchain changed (recorded '$recordedVersion', current '$currentVersion')"
        }
        if ($stale.Count -gt 0) {
            Write-Host "check.ps1: stale binary: $($stale -join '; '); rebuild without -SkipBuild" -ForegroundColor Red
            $script:runFailed = $true
            $canRun = $false
        } else {
            Write-Host ("Skipping build; reusing a verified $recordedMode binary ({0:yyyy-MM-dd HH:mm})." -f $exeItem.LastWriteTime)
            $script:buildSummary = ("{0} (verified -SkipBuild, {1:yyyy-MM-dd HH:mm})" -f $recordedMode, $exeItem.LastWriteTime)
        }
    } else {
        if ($script:buildMode -eq "Release") {
            Write-Host "Building Release ($($script:buildModeReason); build.ps1 -Release -NoRun) ..."
        } else {
            Write-Host "Building Debug ($($script:buildModeReason); build.ps1 -NoRun) ..."
        }
        $buildOut = Join-Path $script:runDir "build.out.log"
        $buildErr = Join-Path $script:runDir "build.err.log"
        $buildArguments = @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $buildScript)
        if ($Headless) {
            $buildArguments += "-Headless"
        } else {
            $buildArguments += "-Suite"
        }
        if ($script:buildMode -eq "Release") {
            $buildArguments += "-Release"
        }
        $buildArguments += @("-LockWait", [string]$LockWait)
        $buildArguments += "-NoRun"
        $buildRun = Invoke-ProcessWithTimeout -FilePath $powershellExe -Arguments $buildArguments -WorkingDirectory $studio -TimeoutSeconds $buildTimeout -StdOutPath $buildOut -StdErrPath $buildErr -Environment $null
        if ($buildRun.TimedOut) {
            Write-Host ("check.ps1: build timed out after {0:0} s" -f $buildTimeout) -ForegroundColor Red
            $script:runFailed = $true
            $canRun = $false
        } elseif (-not $buildRun.Started) {
            Write-Host "check.ps1: build not started: $($buildRun.Error)" -ForegroundColor Red
            $script:runFailed = $true
            $canRun = $false
        } elseif ($null -eq $buildRun.ExitCode -or $buildRun.ExitCode -ne 0) {
            Write-Host "check.ps1: build failed with exit code $($buildRun.ExitCode); see build.out.log and build.err.log" -ForegroundColor Red
            $script:runFailed = $true
            $canRun = $false
        } else {
            Write-Host ("[build] PASS {0} ({1:0.0} s)" -f $script:buildMode, $buildRun.Seconds)
            $script:buildSummary = ("{0} (built, {1:0.0} s)" -f $script:buildMode, $buildRun.Seconds)
        }
        if ($canRun -and -not (Test-Path -LiteralPath $exe -PathType Leaf)) {
            Write-Host "check.ps1: build did not produce $exe" -ForegroundColor Red
            $script:runFailed = $true
            $canRun = $false
        }
    }
}

if ($canRun -and -not $script:modelOnly) {
    $suiteArguments = @(
        "--run-suite",
        "--suite-tier", "$script:tierIndex",
        "--fixture", $script:fixturePath,
        "--player-seconds", (ConvertTo-InvariantText $PlayerSeconds),
        "--av-sync-seconds", (ConvertTo-InvariantText $AvSyncSeconds)
    )
    if ($script:onlySuiteNames.Count -gt 0) {
        $suiteArguments += @("--only", ($script:onlySuiteNames -join ","))
    }
    if ($script:buildSummary -ne "") {
        $suiteArguments += @("--suite-build", $script:buildSummary)
    }
    if ($script:openProjectPath -ne "") {
        $suiteArguments += @("--open-project", $script:openProjectPath)
    }
    if ($script:capProjectPath -ne "") {
        $suiteArguments += @("--cap-project", $script:capProjectPath)
    }
    if ($Perf) {
        $suiteArguments += "--perf"
    }
    if ($Perf -or $DenySkips) {
        $suiteArguments += "--deny-skips"
    }
    if ($SkipBenchmarks) {
        $suiteArguments += "--skip-benchmarks"
    }
    if ($desktopLocked) {
        $suiteArguments += "--desktop-locked"
    }
    if ($null -ne $exportBppValue) {
        $suiteArguments += @("--export-bpp", $exportBppValue)
    }
    $suiteArguments += @("--suite-out", $script:runDir)

    $perfLock = $null
    if ($Perf -and -not $PerfLockHeld) {
        $perfLock = Enter-StudioLock -Name "perf" -WaitSeconds $LockWait
        if ($null -eq $perfLock) {
            Write-Host "check.ps1: another agent is running performance measurements on this machine." -ForegroundColor Red
            Write-Host "Wait for it to finish, or pass -LockWait <seconds>." -ForegroundColor Yellow
            exit 1
        }
    }
    try {
        & $exe @suiteArguments
    } catch {
        Stop-Check "could not run $exe --run-suite: $($_.Exception.Message)"
    } finally {
        Exit-StudioLock $perfLock
    }
    if ($null -eq $LASTEXITCODE -or $LASTEXITCODE -ne 0) {
        $script:runFailed = $true
    }
}

Write-Host ""
if ($script:runFailed) {
    Write-Host "Result: FAIL" -ForegroundColor Red
    exit 1
}
Write-Host "Result: PASS" -ForegroundColor Green
exit 0
