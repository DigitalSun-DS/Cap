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
Expect-Equal "a relative path is combined" (Resolve-UserPath "fixtures/a.mp4" "C:/base") "C:\base\fixtures\a.mp4"
Expect-Equal "a true flag text" (ConvertTo-FlagText $true) "true"
Expect-Equal "a false flag text" (ConvertTo-FlagText $false) "false"

$print = Format-SuiteMeasured (Get-SuiteSummary "Finished 21 tests in 10.2912ms. All tests were successful.")
Expect-Equal "milliseconds are reported" $print "21 tests, 10.3 ms"
$micro = Format-SuiteMeasured (Get-SuiteSummary "Finished 4 tests in 472µs. All tests were successful.")
Expect-Equal "microseconds are reported" $micro "4 tests, 472 us"
Expect-True "an empty suite has no summary" ($null -eq (Get-SuiteSummary "No tests to run."))
Expect-True "a crashed suite has no summary" ($null -eq (Get-SuiteSummary "thread panicked"))

Expect-Equal "a path scope is sanitized" (Get-StudioLockName -Name "build-C:\Work Tree\app.exe") "Global\CapOdin-build-c__work_tree_app_exe"
$longName = Get-StudioLockName -Name ("build-" + ("x" * 200))
Expect-True "a long scope stays within the cap" ($longName.Length -le ("Global\CapOdin-").Length + 96)
Expect-True "a long scope keeps a readable prefix" ($longName.StartsWith("Global\CapOdin-build-xxxx"))

$testLockName = "selftest-$PID-$([DateTime]::UtcNow.Ticks)"
$testLock = Enter-StudioLock -Name $testLockName -WaitSeconds 0
Expect-True "a test lock is acquired" ($null -ne $testLock)
Expect-Equal "the test lock name is global" $testLock.Name "Global\CapOdin-$testLockName"

$probeText = @'
param($Name)
$probe = New-Object System.Threading.Mutex($false, $Name)
try {
    try {
        $got = $probe.WaitOne(0)
    } catch [System.Threading.AbandonedMutexException] {
        $got = $true
    }
} finally {
    $probe.Dispose()
}
$got
'@
$probeRunspace = [runspacefactory]::CreateRunspace()
$probeRunspace.Open()
$probeShell = [powershell]::Create()
try {
    $probeShell.Runspace = $probeRunspace
    [void]$probeShell.AddScript($probeText).AddArgument($testLock.Name)
    $probeResult = @($probeShell.Invoke())
}
finally {
    $probeShell.Dispose()
    $probeRunspace.Close()
    $probeRunspace.Dispose()
}
Expect-True "a held lock blocks another thread" ($probeResult.Count -eq 1 -and -not [bool]$probeResult[0])

Exit-StudioLock $testLock
$testLock = $null
$reacquired = Enter-StudioLock -Name $testLockName -WaitSeconds 0
Expect-True "the lock is re-acquired after release" ($null -ne $reacquired)
Exit-StudioLock $reacquired

Exit-StudioLock $null
Write-Host "ok  a null lock release is safe"

$affectedScript = Join-Path $PSScriptRoot "affected.ps1"
$affectedOutput = @(& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $affectedScript -SelfTest 2>&1)
if ($LASTEXITCODE -ne 0) {
    [void]$failures.Add("affected.ps1 -SelfTest failed: $($affectedOutput -join ' ')")
} else {
    Write-Host "ok  the affected-files oracle passes its self-test"
}

$studio = Split-Path -Parent $PSScriptRoot
$buildDir = $env:CAP_BUILD_DIR
$buildDirWasSet = -not [string]::IsNullOrEmpty($buildDir)
if (-not $buildDirWasSet) {
    $buildDir = Join-Path $studio ".build"
}
$headlessExe = Join-Path $buildDir "cap-studio-headless.exe"
if (-not (Test-Path -LiteralPath $headlessExe -PathType Leaf)) {
    if ($buildDirWasSet) {
        [void]$failures.Add("CAP_BUILD_DIR is set but $headlessExe is missing; run build.ps1 -Headless or unset CAP_BUILD_DIR")
    } else {
        Write-Host "ok  the benchmark report test is skipped (no cap-studio-headless.exe)"
    }
} else {
    $reportDir = Join-Path $buildDir "selftest-bench"
    try {
        if (Test-Path -LiteralPath $reportDir) {
            Remove-Item -LiteralPath $reportDir -Recurse -Force
        }
        New-Item -ItemType Directory -Force $reportDir | Out-Null
        $pass1 = Join-Path $reportDir "pass1.json"
        $pass2 = Join-Path $reportDir "pass2.json"
        $baseline = Join-Path $reportDir "baseline.json"
        $fixture = Join-Path $reportDir "selftest.mp4"
        $pass1Text = @'
{"overall":"PASS","machine":"selftest","build":"Release (bench target)","fixture":"selftest.mp4","rows":[{"name":"scrub","base":"scrub","status":"PASS","limit":"baseline","args":"--bench-steps 60 --bench-step-frames 4","env":{},"metrics":{"drag_p95_ms":8.0,"max_seek_ms":80.0,"requests":306,"restarts":1,"seeks":0,"backend_mf":1,"backend_ffmpeg":0}}]}
'@
        $pass2Text = @'
{"overall":"PASS","machine":"selftest","build":"Release (bench target)","fixture":"selftest.mp4","rows":[{"name":"scrub","base":"scrub","status":"PASS","limit":"baseline","args":"--bench-steps 60 --bench-step-frames 4","env":{},"metrics":{"drag_p95_ms":13.0,"max_seek_ms":82.0,"requests":306,"restarts":1,"seeks":0,"backend_mf":1,"backend_ffmpeg":0}}]}
'@
        $utf8 = New-Object System.Text.UTF8Encoding($false)
        [IO.File]::WriteAllText($pass1, $pass1Text, $utf8)
        [IO.File]::WriteAllText($pass2, $pass2Text, $utf8)
        [IO.File]::WriteAllText($fixture, "selftest", $utf8)
        $identity = @(
            "--machine", "selftest",
            "--fixture", $fixture,
            "--fixture-sha256", "selftest",
            "--fixture-bytes", "8",
            "--runner", "bench",
            "--updated", "2026-11-30T00:00:00Z"
        )
        $saveOutput = @(& $headlessExe --bench-report --results $pass1 --baseline $baseline --save @identity 2>&1)
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $baseline -PathType Leaf)) {
            [void]$failures.Add("the benchmark report could not save a baseline: $($saveOutput -join ' ')")
        } else {
            Write-Host "ok  the benchmark report saves a baseline"
        }
        $failOutput = @(& $headlessExe --bench-report --results $pass2 --baseline $baseline @identity 2>&1)
        if ($LASTEXITCODE -eq 0) {
            [void]$failures.Add("a 60% regression did not fail the benchmark report")
        } elseif (($failOutput -join " ") -notmatch "REGRESSED") {
            [void]$failures.Add("a regression did not print REGRESSED: $($failOutput -join ' ')")
        } else {
            Write-Host "ok  the benchmark report fails a regression"
        }
        $probeOutput = @(& $headlessExe --bench-report --results $pass2 --no-baseline @identity 2>&1)
        if ($LASTEXITCODE -ne 0 -or ($probeOutput -join " ") -notmatch "Result: PASS") {
            [void]$failures.Add("the benchmark report probe mode did not pass: $($probeOutput -join ' ')")
        } else {
            Write-Host "ok  the benchmark report probe mode skips the baseline"
        }
        $resaveOutput = @(& $headlessExe --bench-report --results $pass2 --baseline $baseline --save @identity 2>&1)
        if ($LASTEXITCODE -ne 0) {
            [void]$failures.Add("re-saving a regression over an existing baseline did not exit 0: $($resaveOutput -join ' ')")
        } elseif (($resaveOutput -join " ") -notmatch "saved baseline") {
            [void]$failures.Add("the benchmark report did not confirm the re-save: $($resaveOutput -join ' ')")
        } else {
            Write-Host "ok  the benchmark report re-baselines a regression"
        }
    } finally {
        if (Test-Path -LiteralPath $reportDir) {
            Remove-Item -LiteralPath $reportDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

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
