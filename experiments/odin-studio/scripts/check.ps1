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
    [switch]$Headless,
    [string]$Only = ""
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$studio = Split-Path -Parent $PSScriptRoot
$outDir = $env:CAP_BUILD_DIR
if (-not $outDir) { $outDir = Join-Path $studio ".build" }
if ($Headless) {
    $exe = Join-Path $outDir "cap-studio-headless.exe"
    $modeFile = Join-Path $outDir "cap-studio-headless.mode"
    $buildInfoPath = ""
} else {
    $exe = Join-Path $outDir "cap-studio.exe"
    $modeFile = Join-Path $outDir "cap-studio.mode"
    $buildInfoPath = Join-Path $outDir "cap-studio.buildinfo"
}
$buildScript = Join-Path $studio "build.ps1"
$fixturesScript = Join-Path $studio "scripts/fixtures.ps1"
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
if ($script:tierIndex -ge 2) { $script:buildMode = "Release" }
if ($ReleaseBuild) { $script:buildMode = "Release" }
if ($DebugBuild) { $script:buildMode = "Debug" }
$script:buildModeForced = [bool]($DebugBuild -or $ReleaseBuild)
$script:perfInformational = ($script:buildMode -eq "Debug") -or ($script:tierIndex -le 1)

$script:onlyNames = @()
$script:useOnly = ($Only -ne "")
$packageChecks = [ordered]@{
    "model"       = "src/model"
    "ffmpeg"      = "src/ffmpeg"
    "export-unit" = "src/export"
    "cap-project-unit" = "src/cap_project"
    "settings"    = "src/settings"
    "history"     = "src/history"
    "queue"       = "src/recorder/queue"
    "wav"         = "src/recorder/wav"
}
if ($script:useOnly) {
    $script:onlyNames = @($Only -split "," | ForEach-Object { $_.Trim().ToLowerInvariant() } | Where-Object { $_ -ne "" })
    if ($script:onlyNames.Count -eq 0) {
        Write-Host "check.ps1: -Only needs at least one name" -ForegroundColor Red
        exit 1
    }
}

$appOnlyNames = @($script:onlyNames | Where-Object { -not $packageChecks.Contains($_) })
if ($script:useOnly) {
    $script:modelOnly = ($appOnlyNames.Count -eq 0)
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

function Find-JsonResult {
    param([string]$Text)
    foreach ($line in ($Text -split "`r?`n")) {
        $trimmed = $line.Trim()
        if (-not $trimmed.StartsWith('{"test":')) {
            continue
        }
        try {
            return ($trimmed | ConvertFrom-Json)
        } catch {
            return $null
        }
    }
    return $null
}

function Test-JsonOutput {
    param([string]$Out, [string]$Err, [hashtable]$Context)
    $result = Find-JsonResult $Out
    if ($null -eq $result) {
        return New-Validation -Ok $false -Measured "no json" -Limit "-" -Details "the app did not print a JSON result line"
    }

    $problems = @()
    $measured = @()
    foreach ($property in $result.metrics.PSObject.Properties) {
        $value = [double]$property.Value
        $measured += ("{0}={1:0.###}" -f $property.Name, $value)
    }
    if ($measured.Count -eq 0) {
        $measured += "ok"
    }

    $limitText = @()
    if ($Context.ContainsKey("Gates")) {
        foreach ($gate in $Context.Gates) {
            $value = $null
            if ($null -ne $result.metrics.PSObject.Properties[$gate.Metric]) {
                $value = [double]$result.metrics.($gate.Metric)
            }
            if ($null -eq $value) {
                $problems += "metric $($gate.Metric) missing"
                continue
            }
            if ($gate.ContainsKey("Min") -and $value -lt [double]$gate.Min) {
                $problems += "$($gate.Metric) $value < $($gate.Min)"
            }
            if ($gate.ContainsKey("Max") -and [double]$gate.Max -gt 0 -and $value -gt [double]$gate.Max) {
                $problems += "$($gate.Metric) $value > $($gate.Max)"
            }
            $limitText += $gate.Label
        }
    }
    if ($Context.ContainsKey("MaxWallSeconds") -and [double]$Context.MaxWallSeconds -gt 0 -and $null -ne $Context.Seconds) {
        if ([double]$Context.Seconds -gt [double]$Context.MaxWallSeconds) {
            $problems += "wall $($Context.Seconds) s > $($Context.MaxWallSeconds) s"
        }
        $limitText += "wall <= $($Context.MaxWallSeconds) s"
    }
    if ($limitText.Count -eq 0) {
        $limitText += "report only"
    }

    $details = @()
    if ($null -ne $result.detail -and [string]$result.detail -ne "") {
        $details += [string]$result.detail
    }
    $details += $problems

    $ok = ([bool]$result.ok) -and ($problems.Count -eq 0)
    return New-Validation -Ok $ok -Measured ($measured -join ", ") -Limit ($limitText -join ", ") -Details ($details -join "; ")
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

function Invoke-PackageCheck {
    param(
        [string]$Name,
        [string]$Package
    )
    $odin = (Get-Command odin -ErrorAction SilentlyContinue).Source
    if (-not $odin) {
        $odin = "C:\development\tools\odin\odin.exe"
    }
    if (-not (Test-Path -LiteralPath $odin)) {
        Add-Result -Check $Name -Status "FAIL" -Measured "odin missing" -Limit "-" -Seconds $null -Details "tier 0 needs odin on PATH or at C:\development\tools\odin\odin.exe"
        return
    }

    Write-Host "[$Name] odin test $Package"
    $stdoutPath = Join-Path $script:runDir "$Name.out.log"
    $stderrPath = Join-Path $script:runDir "$Name.err.log"
    $run = Invoke-ProcessWithTimeout -FilePath $odin -Arguments @("test", $Package) -WorkingDirectory $studio -TimeoutSeconds $modelTimeout -StdOutPath $stdoutPath -StdErrPath $stderrPath -Environment $null
    if ($run.TimedOut) {
        Add-Result -Check $Name -Status "FAIL" -Measured "timeout" -Limit "-" -Seconds $run.Seconds -Details ("timed out after {0:0} s" -f $modelTimeout)
        return
    }
    if (-not $run.Started) {
        Add-Result -Check $Name -Status "FAIL" -Measured "not started" -Limit "-" -Seconds $run.Seconds -Details $run.Error
        return
    }

    $text = (Read-LogText $stdoutPath) + "`n" + (Read-LogText $stderrPath)
    $summary = Find-Match $text 'Finished (\d+) tests? in ([0-9.]+)\s*(\S+)'
    $measured = "tests ran"
    if ($summary.Success) {
        $count = $summary.Groups[1].Value
        $duration = [double]$summary.Groups[2].Value
        $unit = $summary.Groups[3].Value
        if ($unit.StartsWith("ms")) {
            $measured = "$count tests, $([Math]::Round($duration, 1)) ms"
        } elseif ($unit.StartsWith("s")) {
            $measured = "$count tests, $([Math]::Round($duration * 1000, 1)) ms"
        } else {
            $measured = "$count tests, $([Math]::Round($duration, 1)) us"
        }
    }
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

function Initialize-Fixtures {
    param([string[]]$FixturePaths)
    $missing = @($FixturePaths | Where-Object { -not (Test-Path -LiteralPath $_ -PathType Leaf) })
    if ($missing.Count -eq 0) {
        return
    }
    $generatedFixtures = @(
        [IO.Path]::GetFullPath((Join-Path $studio ".build/fixtures/tiny-320x180-30.mp4")),
        [IO.Path]::GetFullPath((Join-Path $studio ".build/fixtures/sync-a-1080p60.mp4")),
        [IO.Path]::GetFullPath((Join-Path $studio ".build/fixtures/bars-1080p60.mp4"))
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
    if ($script:buildModeForced) {
        $lines += "Build mode: $($script:buildMode) (forced)"
    } else {
        $lines += "Build mode: $($script:buildMode)"
    }
    if ($script:perfInformational) {
        $lines += "Perf gates: informational only, not authoritative ($($script:thresholds.DebugPerfCaveat))"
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
    $playerMaxDrops = [int](Get-ThresholdValue $thresholds "PlayerMaxDrops")
    $seekTolerance = [double](Get-ThresholdValue $thresholds "PlayerSeekToleranceSeconds")
    $avAudioLimit = [double](Get-ThresholdValue $thresholds "AvSyncAudioLimitMs")
    $avVideoLimit = [double](Get-ThresholdValue $thresholds "AvSyncVideoLimitMs")
    $seekGate = [double](Get-ThresholdValue $thresholds "ScrubSeekGateMs")
    $exportMaxWall = [double](Get-ThresholdValue $thresholds "ExportMaxWallSeconds")
    $benchSteps = [int](Get-ThresholdValue $thresholds "BenchSteps")
    $benchStepFrames = [int](Get-ThresholdValue $thresholds "BenchStepFrames")
    $modelTimeout = [double](Get-ThresholdValue $thresholds "ModelTimeoutSeconds")
    $buildTimeout = [double](Get-ThresholdValue $thresholds "BuildTimeoutSeconds")
    $smokeTimeout = [double](Get-ThresholdValue $thresholds "SmokeTimeoutSeconds")
    $decodeTimeout = [double](Get-ThresholdValue $thresholds "DecodeTimeoutSeconds")
    $decodeCompareTimeout = [double](Get-ThresholdValue $thresholds "DecodeCompareTimeoutSeconds")
    $scrubTimeout = [double](Get-ThresholdValue $thresholds "ScrubTimeoutSeconds")
    $playerTimeoutBase = [double](Get-ThresholdValue $thresholds "PlayerTimeoutBaseSeconds")
    $avSyncTimeoutBase = [double](Get-ThresholdValue $thresholds "AvSyncTimeoutBaseSeconds")
    $playerSeekTimeout = [double](Get-ThresholdValue $thresholds "PlayerSeekTimeoutSeconds")
    $exportTimeout = [double](Get-ThresholdValue $thresholds "ExportTimeoutSeconds")

    if ($mfP95 -le 0 -or $ffmpegP95 -le 0) { throw "scrub p95 thresholds must be positive" }
    if ($playerMaxDrops -lt 0) { throw "PlayerMaxDrops must be zero or greater" }
    if ($seekTolerance -le 0) { throw "PlayerSeekToleranceSeconds must be positive" }
    if ($avAudioLimit -le 0 -or $avVideoLimit -le 0) { throw "A/V sync limits must be positive" }
    if ($seekGate -lt 0 -or $exportMaxWall -lt 0) { throw "optional gates must be zero or greater" }
    if ($benchSteps -lt 1 -or $benchStepFrames -lt 1) { throw "benchmark steps must be at least one" }
    $timeouts = @($modelTimeout, $buildTimeout, $smokeTimeout, $decodeTimeout, $decodeCompareTimeout, $scrubTimeout, $playerTimeoutBase, $avSyncTimeoutBase, $playerSeekTimeout, $exportTimeout)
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
$defaultFixturePath = [IO.Path]::GetFullPath((Join-Path $studio ".build/fixtures/sync-a-1080p60.mp4"))
$script:compareFixturePath = $script:fixturePath
if ([IO.Path]::GetFullPath($script:fixturePath) -eq $defaultFixturePath) {
    $script:compareFixturePath = Join-Path (Split-Path -Parent $script:fixturePath) "bars-1080p60.mp4"
}
if (-not $script:modelOnly) {
    $requiredFixtures = @($script:fixturePath)
    if ($script:tierIndex -ge 2 -and $script:compareFixturePath -ne $script:fixturePath) {
        $requiredFixtures += $script:compareFixturePath
    }
    try {
        Initialize-Fixtures $requiredFixtures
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
            if ($packageChecks.Contains($packageName)) {
                Invoke-PackageCheck -Name $packageName -Package $packageChecks[$packageName]
            }
        }
    } else {
        foreach ($packageName in $packageChecks.Keys) {
            Invoke-PackageCheck -Name $packageName -Package $packageChecks[$packageName]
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
            $currentHashes = @(
                Get-ChildItem -Recurse -File -Filter *.odin -Path (Join-Path $studio "src") |
                    Sort-Object FullName |
                    ForEach-Object { (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash }
            )
            if ($buildInfoPath -ne "") {
                if (($expectedHashes -join ",") -ne ($currentHashes -join ",")) {
                    $stale += "the source tree differs from the last build"
                }
            }            $newestSource = Get-ChildItem -Recurse -File -Filter *.odin -Path (Join-Path $studio "src") |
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
                Write-Host "Building Release (build.ps1 -Release -NoRun) ..."
            } else {
                Write-Host "Building Debug (build.ps1 -NoRun) ..."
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
        $playerSecondsText = ConvertTo-InvariantText $PlayerSeconds
        $avSyncSecondsText = ConvertTo-InvariantText $AvSyncSeconds

        $registryOutput = & $exe --list-tests --json
        if ($LASTEXITCODE -ne 0 -or $null -eq $registryOutput) {
            throw "could not read --list-tests --json from $exe"
        }
        $registry = ConvertFrom-Json -InputObject ([string]::Join("", @($registryOutput)))

        if ($script:skipBenchmarks) {
            Write-Host "Skipping the two scrub benchmarks (-SkipBenchmarks)."
        }

        $sourceArguments = @("--open", $script:fixturePath)
        if ($script:openProjectPath -ne "") {
            $sourceArguments = @("--open-project", $script:openProjectPath)
        } elseif ($script:capProjectPath -ne "") {
            $sourceArguments = @("--open-project", $script:capProjectPath)
        }

        $tokens = @{
            "{fixture}"            = @($script:fixturePath)
            "{compare_fixture}"    = @($script:compareFixturePath)
            "{cap_project}"        = @($script:capProjectPath)
            "{open_source}"        = $sourceArguments
            "{player_seconds}"     = @($playerSecondsText)
            "{av_sync_seconds}"    = @($avSyncSecondsText)
            "{seek_seconds}"       = @("5")
            "{bench_steps}"        = @("$benchSteps")
            "{bench_step_frames}"  = @("$benchStepFrames")
        }
        $expandArguments = {
            param([object[]]$Template)
            $result = @()
            foreach ($piece in $Template) {
                $key = [string]$piece
                if ($tokens.ContainsKey($key)) {
                    $result += @($tokens[$key])
                } else {
                    $result += $key
                }
            }
            return $result
        }

        $variants = @{
            "scrub" = @(
                @{ Name = "scrub-mf"; Environment = @{} },
                @{ Name = "scrub-ffmpeg"; Environment = @{ CAP_SCRUB_DECODER = "ffmpeg" } }
            )
        }
        $gates = @{
            "decode"        = @(@{ Metric = "frames"; Min = 7; Label = ">= 7 frames" })
            "scrub-mf"      = @(@{ Metric = "drag_p95_ms"; Max = $mfP95; Label = "p95 <= $mfP95 ms" }, @{ Metric = "backend_mf"; Min = 1; Label = "MF backend" }, @{ Metric = "max_seek_ms"; Max = $seekGate; Label = "seek <= $seekGate ms" })
            "scrub-ffmpeg"  = @(@{ Metric = "drag_p95_ms"; Max = $ffmpegP95; Label = "p95 <= $ffmpegP95 ms" }, @{ Metric = "backend_ffmpeg"; Min = 1; Label = "FFmpeg backend" }, @{ Metric = "max_seek_ms"; Max = $seekGate; Label = "seek <= $seekGate ms" })
            "player"        = @(@{ Metric = "drops"; Max = $playerMaxDrops; Label = "drops <= $playerMaxDrops" })
            "player-seek"   = @(@{ Metric = "delta_ms"; Max = ($seekTolerance * 1000); Label = "delta <= $($seekTolerance * 1000) ms" })
            "av-sync"       = @(@{ Metric = "play_audio_ms"; Max = $avAudioLimit; Label = "audio <= $avAudioLimit ms" }, @{ Metric = "play_video_ms"; Max = $avVideoLimit; Label = "video <= $avVideoLimit ms" })
        }
        $timeouts = @{
            "smoke"         = $smokeTimeout
            "decode"        = $decodeTimeout
            "decode-compare"= $decodeCompareTimeout
            "scrub-mf"      = $scrubTimeout
            "scrub-ffmpeg"  = $scrubTimeout
            "player"        = ($playerTimeoutBase + $PlayerSeconds)
            "player-seek"   = $playerSeekTimeout
            "av-sync"       = ($avSyncTimeoutBase + $AvSyncSeconds)
            "export"        = $exportTimeout
        }
        $preferredOrder = @("smoke", "decode", "decode-compare", "scrub-mf", "scrub-ffmpeg", "player", "player-seek", "av-sync", "export")

        $checks = @()
        foreach ($spec in $registry) {
            if (-not [bool]$spec.json) { continue }
            if ([int]$spec.tier -lt 1 -or [int]$spec.tier -gt $script:tierIndex) { continue }
            if ($spec.name -eq "shot") { continue }
            if ($spec.name -eq "cap-project" -and $script:capProjectPath -eq "") { continue }

            $baseArguments = & $expandArguments ([object[]]$spec.args)
            $names = @($spec.name)
            if ($variants.ContainsKey($spec.name)) {
                $names = @($variants[$spec.name] | ForEach-Object { $_.Name })
            }

            for ($variantIndex = 0; $variantIndex -lt $names.Count; $variantIndex += 1) {
                $name = $names[$variantIndex]
                $checkEnvironment = @{ CAP_SCRUB_DECODER = $null; CAP_EXPORT_BPP = $null }
                if ($variants.ContainsKey($spec.name)) {
                    $variantEnvironment = $variants[$spec.name][$variantIndex].Environment
                    foreach ($key in $variantEnvironment.Keys) {
                        $checkEnvironment[$key] = $variantEnvironment[$key]
                    }
                }
                if ($name -eq "export" -and $null -ne $exportBppValue) {
                    $checkEnvironment["CAP_EXPORT_BPP"] = $exportBppValue
                }

                $timeout = 300.0
                if ($timeouts.ContainsKey($name)) { $timeout = [double]$timeouts[$name] }

                $context = @{}
                if ($gates.ContainsKey($name)) { $context["Gates"] = $gates[$name] }
                if ($name -eq "export") { $context["MaxWallSeconds"] = $exportMaxWall }

                $checks += [pscustomobject]@{
                    Name        = $name
                    Label       = $name
                    Arguments   = $baseArguments
                    Timeout     = $timeout
                    Environment = $checkEnvironment
                    Validator   = "Test-JsonOutput"
                    Context     = $context
                }
            }
        }

        $knownNames = @($packageChecks.Keys)
        $knownNames += @($registry | Where-Object { [bool]$_.json -and $_.name -ne "shot" } | ForEach-Object { $_.name })
        $knownNames += @("scrub-mf", "scrub-ffmpeg")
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
        }

        if (-not $script:useOnly) {
            if ($script:skipBenchmarks) {
                $checks = @($checks | Where-Object { $_.Name -ne "scrub-mf" -and $_.Name -ne "scrub-ffmpeg" })
            }
        }

        $ordered = @()
        foreach ($name in $preferredOrder) {
            $ordered += @($checks | Where-Object { $_.Name -eq $name })
        }
        $ordered += @($checks | Where-Object { $preferredOrder -notcontains $_.Name })
        $checks = $ordered

        $total = $checks.Count
        $index = 1
        foreach ($check in $checks) {
            Invoke-CapCheck -Name $check.Name -Label $check.Label -Arguments $check.Arguments -TimeoutSeconds $check.Timeout -Environment $check.Environment -Validator $check.Validator -Context $check.Context -Index $index -Total $total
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
