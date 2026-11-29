[CmdletBinding()]
param(
    [string]$Fixture = "",
    [string]$CapProject,
    [string]$OpenProject,
    [switch]$SkipBuild,
    [switch]$SkipBenchmarks,
    [double]$PlayerSeconds = 10,
    [double]$AvSyncSeconds = 10,
    [double]$ExportBpp,
    [ValidateSet("0", "1", "2", "all")]
    [string]$Tier = "all",
    [switch]$DebugBuild,
    [switch]$ReleaseBuild,
    [switch]$Perf,
    [switch]$Headless,
    [string]$Only = ""
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$modelTimeout = 120
$buildTimeout = 900
$baselineCaveat = "Baseline 2026-11-28 generated testsrc2 fixture (i7-9750H / RTX 2060 laptop, Intel UHD 630 default adapter). Ceilings, not targets; re-baseline per machine/GPU. Laptop thermals move scrub p95; run one probe at a time on a Release build."
$debugPerfCaveat = "Debug builds and tier <= 1 runs are for correctness; perf gates still report and gate but are informational, not authoritative."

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

$script:ffmpegPath = Resolve-ToolPath "ffmpeg" "CAP_FFMPEG" (Join-Path $studio "../../target/ffmpeg/bin/ffmpeg.exe")
$script:ffprobePath = Resolve-ToolPath "ffprobe" "CAP_FFPROBE" (Join-Path $studio "../../target/ffmpeg/bin/ffprobe.exe")

$script:results = New-Object System.Collections.ArrayList
$script:runFailed = $false
$script:runDir = ""
$script:tier = $Tier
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
$script:buildMode = "Debug"
$script:buildModeReason = "unresolved"
$script:perfInformational = $false
$script:registryRows = @()

$script:onlyNames = @()
$script:useOnly = ($Only -ne "")
$script:packageChecks = [ordered]@{}
if ($script:useOnly) {
    $script:onlyNames = @($Only -split "," | ForEach-Object { $_.Trim().ToLowerInvariant() } | Where-Object { $_ -ne "" })
    if ($script:onlyNames.Count -eq 0) {
        Write-Host "check.ps1: -Only needs at least one name" -ForegroundColor Red
        exit 1
    }
}

$appOnlyNames = @()
if ($script:useOnly) {
    $script:modelOnly = $false
} else {
    $script:modelOnly = ($Tier -eq "0")
}

if (-not $PSBoundParameters.ContainsKey("Fixture") -or $Fixture -eq "") {
    if ($script:tierIndex -le 1) {
        $Fixture = ".build/fixtures/tiny-320x180-30.mp4"
    } else {
        $Fixture = ".build/fixtures/sync-a-1080p60.mp4"
    }
}

$script:startedAt = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
$script:fixturePath = ""
$script:openProjectPath = ""
$script:capProjectPath = ""
$script:builtBinary = $false
$script:skipBuild = [bool]$SkipBuild
$script:skipBenchmarks = [bool]$SkipBenchmarks
$script:playerSeconds = $PlayerSeconds
$script:avSyncSeconds = $AvSyncSeconds
$script:exportBppText = "default (CQ/CRF)"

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

function Get-TestRegistry {
    $odin = Resolve-Odin
    if ($odin -eq "") {
        throw "tier 0 needs odin on PATH or at C:\development\tools\odin\odin.exe"
    }
    New-Item -ItemType Directory -Force $outDir | Out-Null
    $listExe = Join-Path $outDir "cap-studio-list.exe"
    $sources = @(
        (Join-Path $studio "src"),
        (Join-Path $studio "tools/headless")
    )
    $newestSource = Get-ChildItem -Recurse -File -Filter *.odin -Path $sources |
        Sort-Object LastWriteTime -Descending |
        Select-Object -First 1
    $rebuild = -not (Test-Path -LiteralPath $listExe)
    if (-not $rebuild) {
        $listItem = Get-Item -LiteralPath $listExe
        $rebuild = ($null -ne $newestSource -and $newestSource.LastWriteTime -gt $listItem.LastWriteTime)
    }
    if ($rebuild) {
        Push-Location $studio
        try {
            & $odin build "tools/headless" "-out:$listExe" "-debug" | Out-Null
            if ($LASTEXITCODE -ne 0) {
                throw "odin could not build the test list binary"
            }
        } finally {
            Pop-Location
        }
    }
    $playerSecondsText = ConvertTo-InvariantText $PlayerSeconds
    $avSyncSecondsText = ConvertTo-InvariantText $AvSyncSeconds
    $output = & $listExe --list-tests --json --all-tiers --player-seconds $playerSecondsText --av-sync-seconds $avSyncSecondsText
    if ($LASTEXITCODE -ne 0 -or $null -eq $output) {
        throw "could not read --list-tests --json from $listExe"
    }
    $rows = ConvertFrom-Json -InputObject ([string]::Join("", @($output)))
    return $rows
}

function Get-TierZeroChecks {
    param($Rows)
    if ($null -eq $Rows) {
        $Rows = @(Get-TestRegistry)
    }
    $checks = [ordered]@{}
    foreach ($row in @($Rows)) {
        if ([int]$row.tier -eq 0 -and [string]$row.package -ne "") {
            $checks[[string]$row.name] = [string]$row.package
        }
    }
    if ($checks.Count -eq 0) {
        throw "the test registry has no tier 0 package suites"
    }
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
        [switch]$AllPackages
    )
    $odin = Resolve-Odin
    if ($odin -eq "") {
        Add-Result -Check $Name -Status "FAIL" -Measured "odin missing" -Limit "-" -Seconds $null -Details "tier 0 needs odin on PATH or at C:\development\tools\odin\odin.exe"
        return
    }

    Write-Host "[$Name] odin test $Package"
    $packageDir = Join-Path $script:runDir $Name
    New-Item -ItemType Directory -Force -Path $packageDir | Out-Null
    $workDir = Join-Path $packageDir "work"
    New-Item -ItemType Directory -Force -Path $workDir | Out-Null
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
    $run = Invoke-ProcessWithTimeout -FilePath $odin -Arguments $testArguments -WorkingDirectory $workDir -TimeoutSeconds $modelTimeout -StdOutPath $stdoutPath -StdErrPath $stderrPath -Environment $environment
    if ($run.TimedOut) {
        Add-Result -Check $Name -Status "FAIL" -Measured "timeout" -Limit "-" -Seconds $run.Seconds -Details ("timed out after {0:0} s" -f $modelTimeout)
        return
    }
    if (-not $run.Started) {
        Add-Result -Check $Name -Status "FAIL" -Measured "not started" -Limit "-" -Seconds $run.Seconds -Details $run.Error
        return
    }

    $text = (Read-LogText $stdoutPath) + "`n" + (Read-LogText $stderrPath)
    $summary = Get-SuiteSummary $text
    if ($null -eq $summary -or $summary.Count -lt 1) {
        $details = "expected a 'Finished N tests' line; the suite is empty or crashed"
        Add-Result -Check $Name -Status "FAIL" -Measured "no tests ran" -Limit "-" -Seconds $run.Seconds -Details $details
        return
    }
    $measured = Format-SuiteMeasured $summary
    if ($null -eq $run.ExitCode -or $run.ExitCode -ne 0) {
        $exitText = "exit code unavailable"
        if ($null -ne $run.ExitCode) {
            $exitText = "exit code $($run.ExitCode)"
        }
        Add-Result -Check $Name -Status "FAIL" -Measured $exitText -Limit "-" -Seconds $run.Seconds -Details "see $Name.out.log and $Name.err.log"
        return
    }
    Add-Result -Check $Name -Status "PASS" -Measured $measured -Limit "-" -Seconds $run.Seconds
}

function Invoke-SelfCheck {
    $scriptPath = Join-Path $PSScriptRoot "check-selftest.ps1"
    Write-Host "[selftest] $scriptPath"
    $stdoutPath = Join-Path $script:runDir "selftest.out.log"
    $stderrPath = Join-Path $script:runDir "selftest.err.log"
    $run = Invoke-ProcessWithTimeout -FilePath $powershellExe -Arguments @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $scriptPath) -WorkingDirectory $studio -TimeoutSeconds 60 -StdOutPath $stdoutPath -StdErrPath $stderrPath -Environment $null
    if ($run.TimedOut) {
        Add-Result -Check "selftest" -Status "FAIL" -Measured "timeout" -Limit "-" -Seconds $run.Seconds -Details "the check runner self-test timed out"
        return
    }
    if (-not $run.Started) {
        Add-Result -Check "selftest" -Status "FAIL" -Measured "not started" -Limit "-" -Seconds $run.Seconds -Details $run.Error
        return
    }
    if ($null -eq $run.ExitCode -or $run.ExitCode -ne 0) {
        Add-Result -Check "selftest" -Status "FAIL" -Measured "exit $($run.ExitCode)" -Limit "-" -Seconds $run.Seconds -Details "see selftest.out.log and selftest.err.log"
        return
    }
    Add-Result -Check "selftest" -Status "PASS" -Measured "runner helpers" -Limit "-" -Seconds $run.Seconds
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
            throw "fixture $name is $($item.Length) bytes, manifest says $($entry.bytes); run scripts/fixtures.ps1 -Force"
        }
        $hash = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($hash -ne [string]$entry.sha256) {
            throw "fixture $name hash $hash does not match the manifest; run scripts/fixtures.ps1 -Force"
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
        [IO.Path]::GetFullPath((Join-Path $studio ".build/fixtures/cut-tiny-project.capodin.json"))
    )
    if ($generatedFixtures -notcontains [IO.Path]::GetFullPath($FixturePaths[0])) {
        throw "fixture not found: $($missing -join ', ') (only generated fixtures are created automatically)"
    }
    if (-not (Test-Path -LiteralPath $fixturesScript -PathType Leaf)) {
        throw "fixture missing and scripts/fixtures.ps1 was not found"
    }
    Write-Host "fixtures missing; generating with scripts/fixtures.ps1 (one time, about 20 s) ..."
    $run = Invoke-ProcessWithTimeout -FilePath $powershellExe -Arguments @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $fixturesScript) -WorkingDirectory $studio -TimeoutSeconds 900 -StdOutPath (Join-Path $script:runDir "fixtures.out.log") -StdErrPath (Join-Path $script:runDir "fixtures.err.log") -Environment $null
    if ($run.TimedOut -or $null -eq $run.ExitCode -or $run.ExitCode -ne 0) {
        throw "scripts/fixtures.ps1 failed; see fixtures.out.log and fixtures.err.log"
    }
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

    $checkEnvironment = @{}
    if ($null -ne $Environment) {
        foreach ($key in $Environment.Keys) {
            $checkEnvironment[$key] = $Environment[$key]
        }
    }
    $checkEnvironment["CAP_TEST_DIR"] = (Join-Path $script:runDir $Name)
    $checkEnvironment["CAP_SETTINGS_PATH"] = (Join-Path $script:runDir "$Name/settings.json")
    if ($script:ffmpegPath -ne "") {
        $checkEnvironment["CAP_FFMPEG"] = $script:ffmpegPath
    }
    if ($script:ffprobePath -ne "") {
        $checkEnvironment["CAP_FFPROBE"] = $script:ffprobePath
    }

    $run = Invoke-ProcessWithTimeout -FilePath $exe -Arguments $Arguments -WorkingDirectory $studio -TimeoutSeconds $TimeoutSeconds -StdOutPath $stdoutPath -StdErrPath $stderrPath -Environment $checkEnvironment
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
    if ($script:builtBinary) {
        if ($script:buildMode -eq "Release") {
            $buildText = "Release (build.ps1 -Release -NoRun)"
        } else {
            $buildText = "Debug (build.ps1 -NoRun)"
        }
    } elseif ($script:skipBuild) {
        $buildText = "skipped (-SkipBuild; existing binary, build mode not verified; requested $($script:buildMode))"
    }

    $projectText = "none (fixture)"
    if ($script:openProjectPath -ne "") {
        $projectText = "open project $($script:openProjectPath)"
    } elseif ($script:capProjectPath -ne "") {
        $projectText = "Cap project $($script:capProjectPath)"
    }

    $onlyText = "all in tier"
    if ($script:useOnly) {
        $onlyText = $script:onlyNames -join ", "
    }

    $lines = @()
    $lines += "Cap Studio headless checks"
    $lines += "Started: $script:startedAt"
    $lines += "Machine: $env:COMPUTERNAME ($([Environment]::OSVersion.VersionString))"
    $lines += "PowerShell: $($PSVersionTable.PSVersion)"
    $lines += "Studio: $studio"
    $lines += "Tier: $script:tier"
    $lines += "Only: $onlyText"
    $lines += "Build: $buildText"
    $lines += "Build mode: $($script:buildMode) ($($script:buildModeReason))"
    if ($Perf) {
        if ($script:perfInformational) {
            $lines += "Gates: always gates enforced; perf gates informational only, not authoritative ($debugPerfCaveat)"
        } else {
            $lines += "Gates: always gates enforced; perf gates enforced (acceptance bars + thresholds)"
        }
    } else {
        $lines += "Gates: always gates enforced; perf gates off (pass -Perf to enforce the acceptance bars and thresholds)"
    }
    $lines += "Fixture: $script:fixturePath"
    if ($script:compareFixturePath -ne $script:fixturePath) {
        $lines += "Compare fixture: $script:compareFixturePath"
    }
    $lines += "Project: $projectText"
    $lines += "PlayerSeconds: $script:playerSeconds"
    $lines += "AvSyncSeconds: $script:avSyncSeconds"
    $lines += "ExportBpp: $script:exportBppText"
    $lines += "Benchmarks: $(if ($script:skipBenchmarks) { 'skipped (-SkipBenchmarks)' } else { 'run' })"
    $lines += "Thresholds: registry baseline (src/harness/thresholds.odin)"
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
    $lines += "Caveat: $baselineCaveat"
    $overall = "PASS"
    if ($script:runFailed) {
        $overall = "FAIL"
    }
    $lines += "Overall: $overall"

    $summaryPath = Join-Path $RunDirectory "summary.txt"
    [IO.File]::WriteAllLines($summaryPath, [string[]]$lines, [Text.Encoding]::UTF8)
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
$script:runDir = Join-Path (Join-Path $outDir "checks") "$runId-$PID"
$suffix = 1
while (Test-Path -LiteralPath $script:runDir) {
    $script:runDir = Join-Path (Join-Path $outDir "checks") "$runId-$PID-$suffix"
    $suffix += 1
}
New-Item -ItemType Directory -Force -Path $script:runDir | Out-Null

$packageListError = ""
try {
    $script:registryRows = @(Get-TestRegistry)
    $script:packageChecks = Get-TierZeroChecks -Rows $script:registryRows
} catch {
    $packageListError = $_.Exception.Message
}
if ($packageListError -ne "") {
    Add-Result -Check "registry" -Status "FAIL" -Measured "unavailable" -Limit "-" -Seconds $null -Details $packageListError
    Write-Host "check.ps1: $packageListError" -ForegroundColor Red
    exit 1
}

$script:buildMode = Select-BuildMode -TierIndex $script:tierIndex -UseOnly $script:useOnly -OnlyNames $script:onlyNames -Rows $script:registryRows -DebugBuild ([bool]$DebugBuild) -ReleaseBuild ([bool]$ReleaseBuild) -Perf ([bool]$Perf)
$script:onlyRealtime = $false
if ($script:useOnly) {
    $script:onlyRealtime = @($script:registryRows | Where-Object { $script:onlyNames -contains ([string]$_.name).ToLowerInvariant() -and [bool]$_.realtime }).Count -gt 0
}
if ($DebugBuild) {
    $script:buildModeReason = "forced by -DebugBuild"
} elseif ($ReleaseBuild) {
    $script:buildModeReason = "forced by -ReleaseBuild"
} elseif ($Perf) {
    $script:buildModeReason = "forced by -Perf"
} elseif ($script:useOnly -and $script:onlyRealtime) {
    $script:buildModeReason = "auto: real-time -Only selection"
} elseif ($script:useOnly) {
    $script:buildModeReason = "auto: functional -Only selection"
} else {
    $script:buildModeReason = "auto: tier $($script:tierIndex)"
}
$script:perfInformational = ($script:buildMode -eq "Debug") -or ($script:tierIndex -le 1)
$script:packageChecks["packages"] = "tools/test-all"
$appOnlyNames = @($script:onlyNames | Where-Object { -not $script:packageChecks.Contains($_) })
if ($script:useOnly) {
    $script:modelOnly = ($appOnlyNames.Count -eq 0)
} else {
    $script:modelOnly = ($Tier -eq "0")
}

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
$defaultFixturePath = [IO.Path]::GetFullPath((Join-Path $studio ".build/fixtures/sync-a-1080p60.mp4"))
$script:compareFixturePath = $script:fixturePath
if ([IO.Path]::GetFullPath($script:fixturePath) -eq $defaultFixturePath) {
    $script:compareFixturePath = Join-Path (Split-Path -Parent $script:fixturePath) "bars-1080p60.mp4"
}
$fixtureDir = Split-Path -Parent $script:fixturePath
$defaultFixtureDir = [IO.Path]::GetFullPath((Join-Path $studio ".build/fixtures"))
$isDefaultFixtureDir = [string]::Equals([IO.Path]::GetFullPath($fixtureDir), $defaultFixtureDir, [StringComparison]::OrdinalIgnoreCase)
$script:cutProjectPath = Join-Path $defaultFixtureDir "cut-project.capodin.json"
if ($script:openProjectPath -ne "") {
    $script:cutProjectPath = $script:openProjectPath
}
$script:tinyCutProjectPath = Join-Path $defaultFixtureDir "cut-tiny-project.capodin.json"
if (-not $script:modelOnly) {
    $selectedNeedsCut = $false
    $selectedNeedsTinyCut = $false
    $selectedNeedsCompare = $false
    foreach ($row in @($script:registryRows)) {
        if (-not [bool]$row.json) { continue }
        if ([string]$row.scope -eq "package") { continue }
        if ($Headless -and [string]$row.scope -ne "headless") { continue }
        if ([int]$row.tier -lt 1 -or [int]$row.tier -gt $script:tierIndex) { continue }
        if ($script:useOnly -and -not ($script:onlyNames -contains ([string]$row.name).ToLowerInvariant())) { continue }
        if ([string]$row.variant_of -ne "") { continue }
        switch ([string]$row.source) {
            "cut_project" { $selectedNeedsCut = $true }
            "tiny_cut_project" { $selectedNeedsTinyCut = $true }
            "compare_file" { $selectedNeedsCompare = $true }
        }
    }
    $requiredFixtures = @($script:fixturePath)
    if ($selectedNeedsTinyCut) {
        $requiredFixtures += @(
            $script:tinyCutProjectPath,
            (Join-Path $defaultFixtureDir "tiny-b-320x180-30.mp4")
        )
    }
    if ($selectedNeedsCompare -and $script:compareFixturePath -ne $script:fixturePath) {
        $requiredFixtures += $script:compareFixturePath
    }
    if ($selectedNeedsCut) {
        $requiredFixtures += $script:cutProjectPath
        if ($script:openProjectPath -eq "") {
            $requiredFixtures += (Join-Path $defaultFixtureDir "sync-b-1080p60.mp4")
        }
    }
    try {
        Initialize-Fixtures $requiredFixtures
        Test-FixtureHashes $requiredFixtures
    } catch {
        $preflightErrors += $_.Exception.Message
    }
    foreach ($requiredFixture in $requiredFixtures) {
        if (-not (Test-Path -LiteralPath $requiredFixture -PathType Leaf)) {
            $preflightErrors += "fixture not found: $requiredFixture"
        }
    }
}
if (-not $script:modelOnly -and -not $script:skipBuild -and -not (Test-Path -LiteralPath $buildScript -PathType Leaf)) {
    $preflightErrors += "build script not found: $buildScript"
}

$canRun = $true
if ($preflightErrors.Count -gt 0) {
    Add-Result -Check "preflight" -Status "FAIL" -Measured "not ready" -Limit "-" -Seconds $null -Details ($preflightErrors -join "; ")
    $canRun = $false
}

try {
    if ($script:useOnly) {
        foreach ($packageName in $script:onlyNames) {
            if ($packageName -eq "packages") {
                Invoke-PackageCheck -Name "packages" -Package "tools/test-all" -AllPackages
            } elseif ($script:packageChecks.Contains($packageName)) {
                Invoke-PackageCheck -Name $packageName -Package $script:packageChecks[$packageName]
            }
        }
    } else {
        Invoke-PackageCheck -Name "packages" -Package "tools/test-all" -AllPackages
    }

    if (-not $script:useOnly -and $canRun) {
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
            $stale = @()
            if ($recordedMode -ne $script:buildMode) {
                $stale += "recorded mode '$recordedMode' does not match the requested $($script:buildMode)"
            }
            $expectedHashes = @()
            if ($buildInfoPath -ne "" -and (Test-Path -LiteralPath $buildInfoPath)) {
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
            if ($buildInfoPath -ne "") {
                if (($expectedHashes -join ",") -ne ($currentHashes -join ",")) {
                    $stale += "the source tree differs from the last build"
                }
            }
            if (-not $Headless) {
                $recordedKey = ""
                if (Test-Path -LiteralPath $buildKeyPath) {
                    $recordedKey = (Get-Content -LiteralPath $buildKeyPath -Raw).Trim()
                }
                $keyOutput = & $powershellExe -NoProfile -ExecutionPolicy Bypass -File $buildScript -PrintKey
                $currentKey = ""
                if ($LASTEXITCODE -eq 0) {
                    $currentKey = ([string](@($keyOutput)[0])).Trim()
                }
                if ($currentKey -ne "" -and $recordedKey -ne $currentKey) {
                    $stale += "the BUI library key differs from the last build"
                }
            }
            $newestSource = Get-ChildItem -Recurse -File -Filter *.odin -Path $hashSources |
                Sort-Object LastWriteTime -Descending |
                Select-Object -First 1
            if ($null -ne $newestSource -and $newestSource.LastWriteTime -gt $exeItem.LastWriteTime) {
                $stale += "$($newestSource.Name) is newer than the binary"
            }
            if ($stale.Count -gt 0) {
                Add-Result -Check "build" -Status "FAIL" -Measured "stale binary" -Limit "-" -Seconds $null -Details (($stale -join "; ") + "; rebuild without -SkipBuild")
                $canRun = $false
            } else {
                Write-Host "Skipping build; reusing a verified $recordedMode binary."
                Add-Result -Check "build" -Status "SKIP" -Measured ("verified $recordedMode, {0:yyyy-MM-dd HH:mm}" -f $exeItem.LastWriteTime) -Limit "-" -Seconds $null -Details "reused by -SkipBuild"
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
            }
            if ($script:buildMode -eq "Release") {
                $buildArguments += "-Release"
            }
            $buildArguments += "-NoRun"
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
                Add-Result -Check "build" -Status "PASS" -Measured $script:buildMode -Limit "-" -Seconds $buildRun.Seconds
                $script:builtBinary = $true
            }
            if ($canRun -and -not (Test-Path -LiteralPath $exe -PathType Leaf)) {
                Add-Result -Check "preflight" -Status "FAIL" -Measured "binary missing" -Limit "-" -Seconds $null -Details "build did not produce $exe"
                $canRun = $false
            }
        }
    }

    if ($canRun -and -not $script:modelOnly) {
        $registry = $script:registryRows

        if ($script:skipBenchmarks) {
            Write-Host "Skipping the two scrub benchmarks (-SkipBenchmarks)."
        }

        $sourceArguments = @("--open", $script:fixturePath)
        if ($script:openProjectPath -ne "") {
            $sourceArguments = @("--open-project", $script:openProjectPath)
        } elseif ($script:capProjectPath -ne "") {
            $sourceArguments = @("--open-project", $script:capProjectPath)
        }

        $sourceArgumentsFor = {
            param([string]$Source)
            switch ($Source) {
                "file" { return @("--open", $script:fixturePath) }
                "compare_file" { return @("--open", $script:compareFixturePath) }
                "cap_project" { return @("--open", $script:capProjectPath) }
                "file_or_project" { return $sourceArguments }
                "cut_project" { return @("--open-project", $script:cutProjectPath) }
                "tiny_cut_project" { return @("--open-project", $script:tinyCutProjectPath) }
                default { return @() }
            }
        }

        $checks = @()
        $allowedScopes = @("headless", "app")
        if ($Headless) {
            $allowedScopes = @("headless")
        }
        foreach ($spec in $registry) {
            if (-not [bool]$spec.json) { continue }
            if ($allowedScopes -notcontains [string]$spec.scope) { continue }
            if ([int]$spec.tier -lt 1 -or [int]$spec.tier -gt $script:tierIndex) { continue }
            if ([string]$spec.variant_of -ne "") { continue }
            if ($spec.name -eq "cap-project" -and $script:capProjectPath -eq "") { continue }

            $rows = @($spec)
            $rows += @($registry | Where-Object { [string]$_.variant_of -eq [string]$spec.name })

            foreach ($row in $rows) {
                $sourceKind = [string]$spec.source
                $sourceProject = ""
                if ($sourceKind -eq "cut_project") {
                    $sourceProject = $script:cutProjectPath
                } elseif ($sourceKind -eq "tiny_cut_project") {
                    $sourceProject = $script:tinyCutProjectPath
                }
                if ($sourceProject -ne "" -and -not (Test-Path -LiteralPath $sourceProject -PathType Leaf)) {
                    continue
                }
                $checkArguments = @("--test", [string]$spec.name)
                if ($Perf) {
                    $checkArguments += "--perf"
                }
                $checkArguments += @(& $sourceArgumentsFor ([string]$spec.source))
                $extra = @(([string]$row.args) -split '\s+' | Where-Object { $_ -ne "" })
                if ($extra.Count -gt 0) {
                    $checkArguments += @($extra)
                }

                $checkEnvironment = @{ CAP_SCRUB_DECODER = $null; CAP_EXPORT_BPP = $null }
                foreach ($assignment in (([string]$row.variant_env) -split ';')) {
                    if ($assignment -eq "") { continue }
                    $split = $assignment.IndexOf("=")
                    if ($split -lt 1) {
                        throw "invalid variant environment '$assignment' in the test registry"
                    }
                    $checkEnvironment[$assignment.Substring(0, $split)] = $assignment.Substring($split + 1)
                }
                if (($spec.name -eq "export" -or $spec.name -eq "export-cut") -and $null -ne $exportBppValue) {
                    $checkEnvironment["CAP_EXPORT_BPP"] = $exportBppValue
                }

                $context = @{}
                $rowGates = @(Convert-GateList $row.gate_list)
                $perfGates = @(Convert-GateList $row.perf_gate_list)
                $passGates = @($rowGates)
                if ($Perf) {
                    $passGates += $perfGates
                }
                if ($passGates.Count -gt 0) {
                    $context["Gates"] = $passGates
                }
                $wallText = [string]$row.wall
                if ($wallText -ne "" -and [double]$wallText -gt 0) {
                    $context["MaxWallSeconds"] = [double]$wallText
                }
                foreach ($gate in $passGates) {
                    if ($gate.ContainsKey("Max")) {
                        $checkArguments += @("--gate", ("{0}={1}" -f $gate.Metric, (ConvertTo-InvariantText ([double]$gate.Max))))
                    } else {
                        $checkArguments += @("--gate", ("{0}>={1}" -f $gate.Metric, (ConvertTo-InvariantText ([double]$gate.Min))))
                    }
                }

                $timeout = [double]([string]$row.timeout)
                if ($timeout -le 0) {
                    throw "the test registry gives $($row.name) no timeout"
                }
                $checks += [pscustomobject]@{
                    Name        = [string]$row.name
                    Base        = [string]$spec.name
                    Desktop     = [bool]$row.desktop
                    Preferred   = [bool]$row.preferred
                    Arguments   = $checkArguments
                    Timeout     = $timeout
                    Environment = $checkEnvironment
                    Validator   = "Test-JsonOutput"
                    Context     = $context
                }
            }
        }

        $knownNames = @($script:packageChecks.Keys)
        $knownNames += @($registry | Where-Object { [bool]$_.json -and $allowedScopes -contains [string]$_.scope } | ForEach-Object { $_.name })
        $knownNames = @($knownNames | Select-Object -Unique)
        if ($script:useOnly) {
            foreach ($name in $script:onlyNames) {
                if ($knownNames -notcontains $name) {
                    Add-Result -Check "harness" -Status "FAIL" -Measured "unknown check" -Limit "-" -Seconds $null -Details "unknown -Only name '$name'; known names: $($knownNames -join ', ')"
                    Write-Host "check.ps1: unknown -Only name '$name'; known names: $($knownNames -join ', ')" -ForegroundColor Red
                    exit 1
                }
            }
            if ($script:onlyNames -contains "cap-project" -and $script:capProjectPath -eq "") {
                Add-Result -Check "harness" -Status "FAIL" -Measured "missing -CapProject" -Limit "-" -Seconds $null -Details "-Only cap-project needs -CapProject <dir>"
                Write-Host "check.ps1: -Only cap-project needs -CapProject <dir>" -ForegroundColor Red
                exit 1
            }
            $checks = @($checks | Where-Object { $script:onlyNames -contains $_.Name })
            if ($checks.Count -eq 0) {
                Add-Result -Check "harness" -Status "FAIL" -Measured "no checks" -Limit "-" -Seconds $null -Details ("no scheduled checks for {0} at tier {1}" -f ($script:onlyNames -join ", "), $script:tierIndex)
            }
        }

        if (-not $script:useOnly) {
            if ($script:skipBenchmarks) {
                $checks = @($checks | Where-Object { $_.Base -ne "scrub" })
            }
        }

        $ordered = @($checks | Where-Object { $_.Preferred })
        $ordered += @($checks | Where-Object { -not $_.Preferred })
        $checks = $ordered

        $total = $checks.Count
        $index = 1
        foreach ($check in $checks) {
            if ($check.Desktop -and $desktopLocked) {
                Add-Result -Check $check.Name -Status "FAIL" -Measured "desktop: locked" -Limit "-" -Seconds $null -Details "the desktop is locked; unlock it and rerun this check"
            } else {
                Invoke-CapCheck -Name $check.Name -Label $check.Name -Arguments $check.Arguments -TimeoutSeconds $check.Timeout -Environment $check.Environment -Validator $check.Validator -Context $check.Context -Index $index -Total $total
            }
            $index += 1
        }
    }
} catch {
    $failureDetail = $_.Exception.Message
    if ($null -ne $_.InvocationInfo) {
        $failureDetail = "$failureDetail (line $($_.InvocationInfo.ScriptLineNumber): $($_.InvocationInfo.Line.Trim()))"
    }
    Add-Result -Check "harness" -Status "FAIL" -Measured "exception" -Limit "-" -Seconds $null -Details $failureDetail
} finally {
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
