[CmdletBinding()]
param(
	[switch]$SkipBuild
)

$ErrorActionPreference = "Stop"

$studioRoot = (Resolve-Path (Join-Path $PSScriptRoot "..\..")).Path
$buildDir = Join-Path $studioRoot ".build"
$exe = Join-Path $buildDir "area-probe.exe"
$screenshotPath = Join-Path $buildDir "area-probe.png"
$baselinePath = Join-Path $buildDir "area-probe-baseline.png"
$logPath = Join-Path $buildDir "area-probe-test.log"

New-Item -ItemType Directory -Force -Path $buildDir | Out-Null

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

if (-not ("AreaProbeWin32" -as [type])) {
	Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;

public static class AreaProbeWin32 {
	[DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
	public static extern IntPtr FindWindowW(string lpClassName, string lpWindowName);

	[DllImport("user32.dll", SetLastError = true)]
	public static extern bool PostMessageW(IntPtr hWnd, uint Msg, IntPtr wParam, IntPtr lParam);

	[DllImport("user32.dll")]
	public static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);

	[DllImport("user32.dll", EntryPoint = "GetWindowLongPtrW")]
	public static extern IntPtr GetWindowLongPtrW(IntPtr hWnd, int nIndex);

	[DllImport("user32.dll")]
	public static extern bool IsWindowVisible(IntPtr hWnd);

	[DllImport("user32.dll")]
	public static extern IntPtr GetDC(IntPtr hWnd);

	[DllImport("user32.dll")]
	public static extern int ReleaseDC(IntPtr hWnd, IntPtr hDC);

	[DllImport("gdi32.dll", SetLastError = true)]
	public static extern bool BitBlt(IntPtr hdcDest, int xDest, int yDest, int width, int height, IntPtr hdcSrc, int xSrc, int ySrc, int rop);

	[StructLayout(LayoutKind.Sequential)]
	public struct RECT { public int Left, Top, Right, Bottom; }

	public static IntPtr Point(int x, int y) {
		return (IntPtr)((y << 16) | (x & 0xFFFF));
	}
}
"@
}

$script:transcript = [System.Collections.Generic.List[string]]::new()

function Log([string]$Message) {
	Write-Host $Message
	$script:transcript.Add($Message)
}

function Assert-True([bool]$Condition, [string]$Message) {
	if (-not $Condition) {
		throw "ASSERT FAILED: $Message"
	}
	Log "PASS: $Message"
}

function Assert-Near([double]$Actual, [double]$Expected, [double]$Tolerance, [string]$Message) {
	if ([math]::Abs($Actual - $Expected) -gt $Tolerance) {
		throw "ASSERT FAILED: $Message (actual=$Actual expected=$Expected +/-$Tolerance)"
	}
	Log ("PASS: {0} (actual={1:N2})" -f $Message, $Actual)
}

function Start-Probe {
	$psi = New-Object System.Diagnostics.ProcessStartInfo
	$psi.FileName = $exe
	$psi.WorkingDirectory = $studioRoot
	$psi.UseShellExecute = $false
	$psi.RedirectStandardOutput = $true
	$psi.RedirectStandardError = $true
	$psi.CreateNoWindow = $true
	return [System.Diagnostics.Process]::Start($psi)
}

function Wait-ProbeWindow([int]$TimeoutMs = 3000) {
	$sw = [System.Diagnostics.Stopwatch]::StartNew()
	while ($sw.ElapsedMilliseconds -lt $TimeoutMs) {
		$h = [AreaProbeWin32]::FindWindowW("OdinAreaProbe", "Odin Area Probe")
		if ($h -ne [IntPtr]::Zero -and [AreaProbeWin32]::IsWindowVisible($h)) {
			return $h
		}
		Start-Sleep -Milliseconds 20
	}
	throw "probe window did not appear within $TimeoutMs ms"
}

function Wait-ProbeExit([System.Diagnostics.Process]$Process, [int]$TimeoutMs = 3000) {
	if (-not $Process.WaitForExit($TimeoutMs)) {
		$Process.Kill()
		$Process.WaitForExit()
		throw "probe did not exit within $TimeoutMs ms"
	}
}

function Stop-Probe([System.Diagnostics.Process]$Process) {
	if ($null -ne $Process -and -not $Process.HasExited) {
		$Process.Kill()
		$Process.WaitForExit()
	}
}

function Get-VirtualScreen {
	return [System.Windows.Forms.SystemInformation]::VirtualScreen
}

function Capture-Screen([string]$Path) {
	$vs = Get-VirtualScreen
	$bmp = New-Object System.Drawing.Bitmap($vs.Width, $vs.Height)
	$g = [System.Drawing.Graphics]::FromImage($bmp)
	$destDc = $g.GetHdc()
	$screenDc = [AreaProbeWin32]::GetDC([IntPtr]::Zero)
	try {
		$rop = 0x40CC0020
		if (-not [AreaProbeWin32]::BitBlt($destDc, 0, 0, $vs.Width, $vs.Height, $screenDc, $vs.Left, $vs.Top, $rop)) {
			throw "BitBlt failed with Win32 error $([System.Runtime.InteropServices.Marshal]::GetLastWin32Error())"
		}
	} finally {
		[void][AreaProbeWin32]::ReleaseDC([IntPtr]::Zero, $screenDc)
		$g.ReleaseHdc($destDc)
		$g.Dispose()
	}
	$bmp.Save($Path, [System.Drawing.Imaging.ImageFormat]::Png)
	return $bmp
}

function Get-RegionLuma($Bitmap, [int]$X, [int]$Y, [int]$Width, [int]$Height) {
	$sum = 0.0
	$count = 0
	for ($yy = $Y; $yy -lt ($Y + $Height); $yy += 2) {
		for ($xx = $X; $xx -lt ($X + $Width); $xx += 2) {
			$c = $Bitmap.GetPixel($xx, $yy)
			$sum += 0.2126 * $c.R + 0.7152 * $c.G + 0.0722 * $c.B
			$count++
		}
	}
	return $sum / $count
}

function Get-PixelText($Bitmap, [int]$X, [int]$Y) {
	$c = $Bitmap.GetPixel($X, $Y)
	return "({0},{1},{2})" -f $c.R, $c.G, $c.B
}

try {
	Log ("area_probe verification " + (Get-Date).ToString("s"))

	if (-not $SkipBuild) {
		Log "building $exe"
		Push-Location $studioRoot
		try {
			$buildOutput = & odin build tools/area_probe -out:.build/area-probe.exe -extra-linker-flags:"gdi32.lib user32.lib" 2>&1
			if ($LASTEXITCODE -ne 0) {
				throw "odin build failed:`n$buildOutput"
			}
		} finally {
			Pop-Location
		}
		Log "PASS: odin build"
	}
	Assert-True (Test-Path $exe) "probe binary exists"

	$vs = Get-VirtualScreen
	Log ("virtual screen: {0},{1} {2}x{3}" -f $vs.Left, $vs.Top, $vs.Width, $vs.Height)

	$baseline = Capture-Screen $baselinePath
	try {
		$baselineInside = Get-RegionLuma $baseline 450 320 100 60
		$baselineOutside = Get-RegionLuma $baseline 620 1045 80 22
		$baselineDark = Get-RegionLuma $baseline 0 0 $baseline.Width $baseline.Height
		Log ("baseline luma: inside={0:N2} outside={1:N2} full={2:N2}" -f $baselineInside, $baselineOutside, $baselineDark)
	} finally {
		$baseline.Dispose()
	}

	Log "--- drag selection run ---"
	$proc = Start-Probe
	$hwnd = [IntPtr]::Zero
	$screenshot = $null
	try {
		$hwnd = Wait-ProbeWindow
		Start-Sleep -Milliseconds 300

		$rect = New-Object AreaProbeWin32+RECT
		[void][AreaProbeWin32]::GetWindowRect($hwnd, [ref]$rect)
		Assert-True ($rect.Left -eq $vs.Left -and $rect.Top -eq $vs.Top -and
			($rect.Right - $rect.Left) -eq $vs.Width -and ($rect.Bottom - $rect.Top) -eq $vs.Height) `
			"window covers the virtual screen"

		$exStyle = [AreaProbeWin32]::GetWindowLongPtrW($hwnd, -20).ToInt64()
		Assert-True (($exStyle -band 0x00000008) -ne 0) "WS_EX_TOPMOST is set"
		Assert-True (($exStyle -band 0x00080000) -ne 0) "WS_EX_LAYERED is set"
		Assert-True (($exStyle -band 0x00000080) -ne 0) "WS_EX_TOOLWINDOW is set"

		[void][AreaProbeWin32]::PostMessageW($hwnd, 0x0201, [IntPtr]1, [AreaProbeWin32]::Point(100, 100))
		Start-Sleep -Milliseconds 80
		[void][AreaProbeWin32]::PostMessageW($hwnd, 0x0200, [IntPtr]1, [AreaProbeWin32]::Point(900, 600))
		Start-Sleep -Milliseconds 250

		$screenshot = Capture-Screen $screenshotPath
		Assert-True ($screenshot.Width -eq $vs.Width -and $screenshot.Height -eq $vs.Height) "screenshot has virtual screen size"

		$accent = $screenshot.GetPixel(500, 100)
		Assert-True ([math]::Abs($accent.R - 74) -le 2 -and [math]::Abs($accent.G - 158) -le 2 -and [math]::Abs($accent.B - 255) -le 2) `
			("2px accent border is visible at (500,100), got {0}" -f (Get-PixelText $screenshot 500 100))

		$handle = $screenshot.GetPixel(100, 100)
		Assert-True ($handle.R -ge 250 -and $handle.G -ge 250 -and $handle.B -ge 250) `
			("corner handle is visible at (100,100), got {0}" -f (Get-PixelText $screenshot 100 100))

		$inside = Get-RegionLuma $screenshot 450 320 100 60
		$outside = Get-RegionLuma $screenshot 620 1045 80 22
		$full = Get-RegionLuma $screenshot 0 0 $screenshot.Width $screenshot.Height
		Log ("overlay luma: inside={0:N2} outside={1:N2} full={2:N2}" -f $inside, $outside, $full)

		$insideRatio = $inside / $baselineInside
		$outsideRatio = $outside / $baselineOutside
		Assert-Near $insideRatio 1.0 0.06 "selection interior shows the live desktop unmodified"
		Assert-True ($outsideRatio -ge 0.30 -and $outsideRatio -le 0.70) `
			("outside selection is dimmed to about half, ratio={0:N2}" -f $outsideRatio)
		Assert-True ($full -gt 2.0) "screenshot is not black"

		[void][AreaProbeWin32]::PostMessageW($hwnd, 0x0202, [IntPtr]0, [AreaProbeWin32]::Point(900, 600))
		Wait-ProbeExit $proc
		$stdout = $proc.StandardOutput.ReadToEnd().Trim()
		$stderr = $proc.StandardError.ReadToEnd().Trim()
		Log ("stdout: '$stdout'")
		Log ("exit code: {0}" -f $proc.ExitCode)
		foreach ($line in ($stderr -split "`r?`n" | Where-Object { $_ })) {
			Log ("stderr: $line")
		}
		Assert-True ($stdout -eq "AREA 100 100 800 500") "drag reports AREA 100 100 800 500"
		Assert-True ($proc.ExitCode -eq 0) "drag exits with code 0"
	} finally {
		if ($null -ne $screenshot) { $screenshot.Dispose() }
		Stop-Probe $proc
	}

	Log "--- reverse drag run ---"
	$proc = Start-Probe
	try {
		$hwnd = Wait-ProbeWindow
		Start-Sleep -Milliseconds 200
		[void][AreaProbeWin32]::PostMessageW($hwnd, 0x0201, [IntPtr]1, [AreaProbeWin32]::Point(900, 600))
		Start-Sleep -Milliseconds 60
		[void][AreaProbeWin32]::PostMessageW($hwnd, 0x0200, [IntPtr]1, [AreaProbeWin32]::Point(100, 100))
		Start-Sleep -Milliseconds 60
		[void][AreaProbeWin32]::PostMessageW($hwnd, 0x0202, [IntPtr]0, [AreaProbeWin32]::Point(100, 100))
		Wait-ProbeExit $proc
		$stdout = $proc.StandardOutput.ReadToEnd().Trim()
		Log ("stdout: '$stdout'")
		Assert-True ($stdout -eq "AREA 100 100 800 500") "reverse drag normalizes to AREA 100 100 800 500"
		Assert-True ($proc.ExitCode -eq 0) "reverse drag exits with code 0"
	} finally {
		Stop-Probe $proc
	}

	Log "--- escape cancel run ---"
	$proc = Start-Probe
	try {
		$hwnd = Wait-ProbeWindow
		Start-Sleep -Milliseconds 200
		[void][AreaProbeWin32]::PostMessageW($hwnd, 0x0100, [IntPtr]0x1B, [IntPtr]0)
		Wait-ProbeExit $proc
		$stdout = $proc.StandardOutput.ReadToEnd().Trim()
		Log ("stdout: '$stdout'")
		Assert-True ($stdout -eq "CANCELLED") "Escape prints CANCELLED"
		Assert-True ($proc.ExitCode -eq 1) "Escape exits with code 1"
	} finally {
		Stop-Probe $proc
	}

	Log "--- right click cancel run ---"
	$proc = Start-Probe
	try {
		$hwnd = Wait-ProbeWindow
		Start-Sleep -Milliseconds 200
		[void][AreaProbeWin32]::PostMessageW($hwnd, 0x0204, [IntPtr]2, [AreaProbeWin32]::Point(400, 400))
		Wait-ProbeExit $proc
		$stdout = $proc.StandardOutput.ReadToEnd().Trim()
		Log ("stdout: '$stdout'")
		Assert-True ($stdout -eq "CANCELLED") "right click prints CANCELLED"
		Assert-True ($proc.ExitCode -eq 1) "right click exits with code 1"
	} finally {
		Stop-Probe $proc
	}

	Log "--- click without drag cancel run ---"
	$proc = Start-Probe
	try {
		$hwnd = Wait-ProbeWindow
		Start-Sleep -Milliseconds 200
		[void][AreaProbeWin32]::PostMessageW($hwnd, 0x0201, [IntPtr]1, [AreaProbeWin32]::Point(400, 400))
		Start-Sleep -Milliseconds 60
		[void][AreaProbeWin32]::PostMessageW($hwnd, 0x0202, [IntPtr]0, [AreaProbeWin32]::Point(400, 400))
		Wait-ProbeExit $proc
		$stdout = $proc.StandardOutput.ReadToEnd().Trim()
		Log ("stdout: '$stdout'")
		Assert-True ($stdout -eq "CANCELLED") "click without drag prints CANCELLED"
		Assert-True ($proc.ExitCode -eq 1) "click without drag exits with code 1"
	} finally {
		Stop-Probe $proc
	}

	Log "--- undersized drag cancel run ---"
	$proc = Start-Probe
	try {
		$hwnd = Wait-ProbeWindow
		Start-Sleep -Milliseconds 200
		[void][AreaProbeWin32]::PostMessageW($hwnd, 0x0201, [IntPtr]1, [AreaProbeWin32]::Point(400, 400))
		Start-Sleep -Milliseconds 60
		[void][AreaProbeWin32]::PostMessageW($hwnd, 0x0200, [IntPtr]1, [AreaProbeWin32]::Point(404, 404))
		Start-Sleep -Milliseconds 60
		[void][AreaProbeWin32]::PostMessageW($hwnd, 0x0202, [IntPtr]0, [AreaProbeWin32]::Point(404, 404))
		Wait-ProbeExit $proc
		$stdout = $proc.StandardOutput.ReadToEnd().Trim()
		Log ("stdout: '$stdout'")
		Assert-True ($stdout -eq "CANCELLED") "5x5 drag prints CANCELLED"
		Assert-True ($proc.ExitCode -eq 1) "5x5 drag exits with code 1"
	} finally {
		Stop-Probe $proc
	}

	Log ("screenshot: {0}" -f $screenshotPath)
	Log ("baseline:   {0}" -f $baselinePath)
	Log "ALL CHECKS PASSED"
} finally {
	Get-Process -Name "area-probe" -ErrorAction SilentlyContinue | Stop-Process -Force
	$script:transcript | Set-Content -Path $logPath -Encoding utf8
}
