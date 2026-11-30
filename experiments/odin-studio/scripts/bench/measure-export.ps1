param(
    [Parameter(Mandatory = $true)][string]$Exe,
    [Parameter(Mandatory = $true)][string]$ArgumentString,
    [Parameter(Mandatory = $true)][string]$Stdout,
    [Parameter(Mandatory = $true)][string]$Stderr
)

$ErrorActionPreference = "Stop"

$startInfo = New-Object System.Diagnostics.ProcessStartInfo
$startInfo.FileName = $Exe
$startInfo.Arguments = $ArgumentString
$startInfo.UseShellExecute = $false
$startInfo.RedirectStandardOutput = $true
$startInfo.RedirectStandardError = $true

$process = New-Object System.Diagnostics.Process
$process.StartInfo = $startInfo
$outStream = [IO.File]::Create($Stdout)
$errStream = [IO.File]::Create($Stderr)
$started = [Diagnostics.Stopwatch]::StartNew()
[void]$process.Start()
$outCopy = $process.StandardOutput.BaseStream.CopyToAsync($outStream)
$errCopy = $process.StandardError.BaseStream.CopyToAsync($errStream)

$cpu = @{}
$rss = @{}
while (-not $process.HasExited) {
    foreach ($candidate in Get-Process -ErrorAction SilentlyContinue) {
        if ($candidate.Id -eq $process.Id -or $candidate.ProcessName -eq "ffmpeg") {
            $elapsed = $candidate.TotalProcessorTime.TotalSeconds
            if (-not $cpu.ContainsKey($candidate.Id) -or $cpu[$candidate.Id] -lt $elapsed) {
                $cpu[$candidate.Id] = $elapsed
            }
            if (-not $rss.ContainsKey($candidate.Id) -or $rss[$candidate.Id] -lt $candidate.PeakWorkingSet64) {
                $rss[$candidate.Id] = $candidate.PeakWorkingSet64
            }
        }
    }
    Start-Sleep -Milliseconds 100
}
$process.WaitForExit()
$outCopy.Wait()
$errCopy.Wait()
$outStream.Dispose()
$errStream.Dispose()
$started.Stop()
$totalCpu = ($cpu.Values | Measure-Object -Sum).Sum
$totalRss = ($rss.Values | Measure-Object -Sum).Sum
Write-Output ("exit={0} wallSecs={1:N3} cpuSecs={2:N3} peakRssMB={3:N1} processes={4}" -f $process.ExitCode, $started.Elapsed.TotalSeconds, $totalCpu, ($totalRss / 1MB), $cpu.Count)
exit $process.ExitCode
