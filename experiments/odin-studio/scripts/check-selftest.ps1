$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "CheckLib.ps1")

$failures = New-Object System.Collections.ArrayList

function Expect-Equal {
    param([string]$Label, $Actual, $Expected)
    if ($Actual -ne $Expected) {
        [void]$failures.Add("$Label`: got '$Actual', want '$Expected'")
        return
    }
    Write-Host "ok  $Label"
}

function Expect-True {
    param([string]$Label, $Condition)
    if (-not $Condition) {
        [void]$failures.Add("$Label`: expected true")
        return
    }
    Write-Host "ok  $Label"
}

Expect-Equal "a bare argument stays bare" (ConvertTo-WindowsArgument "clip.mp4") "clip.mp4"
Expect-Equal "an empty argument is quoted" (ConvertTo-WindowsArgument "") '""'
Expect-Equal "a space is quoted" (ConvertTo-WindowsArgument "two words") '"two words"'
Expect-Equal "a quote is escaped" (ConvertTo-WindowsArgument 'say "hi"') '"say \"hi\""'
Expect-Equal "a trailing backslash doubles" (ConvertTo-WindowsArgument 'dir\') 'dir\'
Expect-Equal "a backslash before the closing quote doubles" (ConvertTo-WindowsArgument 'dir\ two') '"dir\ two"'

Expect-Equal "invariant text uses a dot" (ConvertTo-InvariantText 0.125) "0.125"
Expect-Equal "a rooted path is unchanged" (Resolve-UserPath "C:/a/b" "C:/base") "C:\a\b"

$gates = @(Convert-GateList @(
    [pscustomobject]@{ metric = "drag_p95_ms"; min = $null; max = 26 },
    [pscustomobject]@{ metric = "backend_mf"; min = 1; max = $null },
    [pscustomobject]@{ metric = "report_only"; min = $null; max = $null }
))
Expect-Equal "a structured gate list drops unbounded rows" $gates.Count 2
Expect-Equal "a maximum gate keeps its metric" $gates[0].Metric "drag_p95_ms"
Expect-Equal "a maximum gate keeps its bound" $gates[0].Max 26
Expect-Equal "a maximum gate labels in invariant text" $gates[0].Label "drag_p95_ms <= 26"
Expect-Equal "a minimum gate keeps its bound" $gates[1].Min 1
Expect-Equal "a minimum gate labels in invariant text" $gates[1].Label "backend_mf >= 1"

$decimalGate = @(Convert-GateList @([pscustomobject]@{ metric = "wall"; min = $null; max = 0.125 }))
Expect-Equal "a fractional bound labels in invariant text" $decimalGate[0].Label "wall <= 0.125"

$modeRows = @(
    [pscustomobject]@{ name = "commands"; realtime = $false },
    [pscustomobject]@{ name = "decode"; realtime = $false },
    [pscustomobject]@{ name = "player"; realtime = $true },
    [pscustomobject]@{ name = "scrub"; realtime = $true }
)

$modeCases = @(
    @{ Label = "tier 0 builds Debug"; TierIndex = 0; UseOnly = $false; OnlyNames = @(); DebugBuild = $false; ReleaseBuild = $false; Perf = $false; Expected = "Debug" },
    @{ Label = "tier 1 builds Debug"; TierIndex = 1; UseOnly = $false; OnlyNames = @(); DebugBuild = $false; ReleaseBuild = $false; Perf = $false; Expected = "Debug" },
    @{ Label = "full tier 2 builds Release"; TierIndex = 2; UseOnly = $false; OnlyNames = @(); DebugBuild = $false; ReleaseBuild = $false; Perf = $false; Expected = "Release" },
    @{ Label = "-Only commands builds Debug"; TierIndex = 2; UseOnly = $true; OnlyNames = @("commands"); DebugBuild = $false; ReleaseBuild = $false; Perf = $false; Expected = "Debug" },
    @{ Label = "-Only decode builds Debug"; TierIndex = 2; UseOnly = $true; OnlyNames = @("decode"); DebugBuild = $false; ReleaseBuild = $false; Perf = $false; Expected = "Debug" },
    @{ Label = "-Only player builds Release"; TierIndex = 2; UseOnly = $true; OnlyNames = @("player"); DebugBuild = $false; ReleaseBuild = $false; Perf = $false; Expected = "Release" },
    @{ Label = "-Only commands,player builds Release"; TierIndex = 2; UseOnly = $true; OnlyNames = @("commands", "player"); DebugBuild = $false; ReleaseBuild = $false; Perf = $false; Expected = "Release" },
    @{ Label = "-Perf forces Release"; TierIndex = 2; UseOnly = $true; OnlyNames = @("commands"); DebugBuild = $false; ReleaseBuild = $false; Perf = $true; Expected = "Release" },
    @{ Label = "-ReleaseBuild forces Release"; TierIndex = 2; UseOnly = $true; OnlyNames = @("commands"); DebugBuild = $false; ReleaseBuild = $true; Perf = $false; Expected = "Release" },
    @{ Label = "-DebugBuild forces Debug"; TierIndex = 2; UseOnly = $true; OnlyNames = @("player"); DebugBuild = $true; ReleaseBuild = $false; Perf = $false; Expected = "Debug" },
    @{ Label = "-Only names match case-insensitively"; TierIndex = 2; UseOnly = $true; OnlyNames = @("COMMANDS"); DebugBuild = $false; ReleaseBuild = $false; Perf = $false; Expected = "Debug" },
    @{ Label = "an unknown -Only name falls back to Release"; TierIndex = 2; UseOnly = $true; OnlyNames = @("nope"); DebugBuild = $false; ReleaseBuild = $false; Perf = $false; Expected = "Release" },
    @{ Label = "an unknown -Only name at tier 1 stays Debug"; TierIndex = 1; UseOnly = $true; OnlyNames = @("nope"); DebugBuild = $false; ReleaseBuild = $false; Perf = $false; Expected = "Debug" }
)

foreach ($modeCase in $modeCases) {
    $mode = Select-BuildMode -TierIndex $modeCase.TierIndex -UseOnly $modeCase.UseOnly -OnlyNames $modeCase.OnlyNames -Rows $modeRows -DebugBuild $modeCase.DebugBuild -ReleaseBuild $modeCase.ReleaseBuild -Perf $modeCase.Perf
    Expect-Equal $modeCase.Label $mode $modeCase.Expected
}

$noisy = "stage line`n" + '{"test":"decode","tier":2,"ok":true,"seconds":0.5,"metrics":{"frames":7},"detail":""}' + "`nepilogue"
$result = Find-JsonResult $noisy
Expect-True "a noisy line is found" ($null -ne $result)
Expect-Equal "the test name is parsed" $result.test "decode"
Expect-Equal "a metric is parsed" $result.metrics.frames 7

Expect-True "a malformed json line is rejected" ($null -eq (Find-JsonResult '{"test":'))
Expect-True "no json line is rejected" ($null -eq (Find-JsonResult "plain output"))
Expect-True "a malformed json line stops the scan" ($null -eq (Find-JsonResult ("`n" + '{"test":' + "`n" + '{"test":"ok","ok":true}')))

$pass = Test-JsonOutput -Out $noisy -Err "" -Context @{ Gates = @(@{ Metric = "frames"; Min = 7; Label = ">= 7 frames" }) }
Expect-True "a passing result is accepted" $pass.Ok
Expect-Equal "the measured text reports the metric" $pass.Measured "frames=7"
Expect-Equal "the gate label is reported" $pass.Limit ">= 7 frames"

$low = Test-JsonOutput -Out $noisy -Err "" -Context @{ Gates = @(@{ Metric = "frames"; Min = 8; Label = ">= 8 frames" }) }
Expect-True "a gate is not enforced by the script" $low.Ok
Expect-Equal "the gate label is still reported" $low.Limit ">= 8 frames"

$high = Test-JsonOutput -Out $noisy -Err "" -Context @{ Gates = @(@{ Metric = "frames"; Max = 6; Label = "<= 6 frames" }) }
Expect-True "a maximum gate is not enforced by the script" $high.Ok

$missing = Test-JsonOutput -Out $noisy -Err "" -Context @{ Gates = @(@{ Metric = "drops"; Max = 0; Label = "drops <= 0" }) }
Expect-True "the script accepts metrics the binary did not gate" $missing.Ok
Expect-Equal "a zero maximum is a real ceiling" $missing.Limit "drops <= 0"

$off = Test-JsonOutput -Out $noisy -Err "" -Context @{ Gates = @(@{ Metric = "seek"; Max = $null; Label = "seek <= 0 ms" }) }
Expect-True "a null maximum is not enforced by the script" $off.Ok
Expect-Equal "a null maximum is not reported as a limit" $off.Limit "report only"

$report = Test-JsonOutput -Out $noisy -Err "" -Context @{}
Expect-True "a report-only case passes" $report.Ok
Expect-Equal "a report-only case says so" $report.Limit "report only"

$none = Test-JsonOutput -Out "no json here" -Err "" -Context @{}
Expect-True "a case without json fails" (-not $none.Ok)

$failing = Test-JsonOutput -Out '{"test":"x","tier":2,"ok":false,"seconds":1,"metrics":{},"detail":"boom"}' -Err "" -Context @{}
Expect-True "an ok=false result fails" (-not $failing.Ok)
Expect-True "the detail is reported" ($failing.Details -like "*boom*")

$print = Format-SuiteMeasured (Get-SuiteSummary "Finished 21 tests in 10.2912ms. All tests were successful.")
Expect-Equal "milliseconds are reported" $print "21 tests, 10.3 ms"
$micro = Format-SuiteMeasured (Get-SuiteSummary "Finished 4 tests in 472µs. All tests were successful.")
Expect-Equal "microseconds are reported" $micro "4 tests, 472 us"
Expect-True "an empty suite has no summary" ($null -eq (Get-SuiteSummary "No tests to run."))
Expect-True "a crashed suite has no summary" ($null -eq (Get-SuiteSummary "thread panicked"))

if ($failures.Count -gt 0) {
    Write-Host ""
    Write-Host "check-selftest: $($failures.Count) failure(s)" -ForegroundColor Red
    foreach ($failure in $failures) {
        Write-Host "  $failure" -ForegroundColor Red
    }
    exit 1
}

Write-Host ""
Write-Host "check-selftest: all checks passed"
exit 0
