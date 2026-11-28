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
