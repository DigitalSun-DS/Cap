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

$fresh = @(Get-BuildSkipProblems -RecordedMode "Debug" -RequestedMode "Debug" -BuildInfoPresent $true -HashesMatch $true -BuildKeyPresent $true -BuildKeyMatches $true -NewestSource "main.odin" -SourceIsNewer $false)
Expect-Equal "a verified binary has no stale problems" $fresh.Count 0

$modeOnly = @(Get-BuildSkipProblems -RecordedMode "Release" -RequestedMode "Debug" -BuildInfoPresent $true -HashesMatch $true -BuildKeyPresent $false -BuildKeyMatches $true -NewestSource "" -SourceIsNewer $false)
Expect-Equal "a mode mismatch is one problem" $modeOnly.Count 1
Expect-Equal "a mode mismatch names both modes" $modeOnly[0] "recorded mode 'Release' does not match the requested Debug"

$hashes = @(Get-BuildSkipProblems -RecordedMode "Debug" -RequestedMode "Debug" -BuildInfoPresent $true -HashesMatch $false -BuildKeyPresent $false -BuildKeyMatches $true -NewestSource "" -SourceIsNewer $false)
Expect-Equal "a stale source tree is reported" $hashes[0] "the source tree differs from the last build"

$key = @(Get-BuildSkipProblems -RecordedMode "Debug" -RequestedMode "Debug" -BuildInfoPresent $false -HashesMatch $true -BuildKeyPresent $true -BuildKeyMatches $false -NewestSource "" -SourceIsNewer $false)
Expect-Equal "a BUI key mismatch is reported" $key[0] "the BUI library key differs from the last build"

$newer = @(Get-BuildSkipProblems -RecordedMode "Debug" -RequestedMode "Debug" -BuildInfoPresent $true -HashesMatch $true -BuildKeyPresent $true -BuildKeyMatches $true -NewestSource "editor.odin" -SourceIsNewer $true)
Expect-Equal "a newer source file is reported by name" $newer[0] "editor.odin is newer than the binary"

$everything = @(Get-BuildSkipProblems -RecordedMode "Release" -RequestedMode "Debug" -BuildInfoPresent $true -HashesMatch $false -BuildKeyPresent $true -BuildKeyMatches $false -NewestSource "main.odin" -SourceIsNewer $true)
Expect-Equal "every stale condition is reported" $everything.Count 4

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
