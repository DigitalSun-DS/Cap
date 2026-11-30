[CmdletBinding()]
param(
    [switch]$Rebuild,
    [switch]$BuildOnly,
    [switch]$NoRun,
    [switch]$Release,
    [switch]$OdinOnly,
    [switch]$Headless,
    [switch]$Bench,
    [switch]$Suite,
    [switch]$PrintKey,
    [int]$LockWait = 0
)

$ErrorActionPreference = "Stop"

$studio = $PSScriptRoot
. (Join-Path $studio "scripts/CheckLib.ps1")
$bui = Join-Path $studio "vendor/bui"
$libDir = Join-Path $studio "src/lib"
$outDir = $env:CAP_BUILD_DIR
if (-not $outDir) { $outDir = Join-Path $studio ".build" }
$exe = Join-Path $outDir "cap-studio.exe"
$patch = Join-Path $studio "patches/bui-video-rate.patch"

$buiCommit = "unknown"
$revParse = & cmd.exe /d /c "git -C `"$bui`" rev-parse --short HEAD 2>nul"
if ($LASTEXITCODE -eq 0) {
    $revLines = @($revParse)
    if ($revLines.Count -gt 0) {
        $firstLine = [string]$revLines[0]
        if ($firstLine.Trim() -ne "") { $buiCommit = $firstLine.Trim() }
    }
}
$patchKey = "nopatch"
if (Test-Path $patch) {
    $patchKey = (Get-FileHash -LiteralPath $patch -Algorithm SHA256).Hash.ToLowerInvariant().Substring(0, 12)
}
$cacheKey = "$buiCommit-$patchKey"
$cacheRoot = $env:CAP_BUI_LIB_DIR
if (-not $cacheRoot) {
    if ($env:LOCALAPPDATA) {
        $cacheRoot = Join-Path $env:LOCALAPPDATA "CapOdin/bui-lib-cache"
    } else {
        $cacheRoot = Join-Path $studio ".build/lib-cache"
    }
}
$cacheDir = Join-Path $cacheRoot $cacheKey
$buildDir = Join-Path (Join-Path $studio ".build/bui") $cacheKey
$libNames = @("bui_kit.lib", "bui_core.lib", "bui_gpu.lib")

if ($PrintKey) {
    Write-Output $cacheKey
    exit 0
}

function Test-BuiLibCache {
    param([string]$Dir)
    foreach ($name in $libNames) {
        if (-not (Test-Path -LiteralPath (Join-Path $Dir $name))) { return $false }
    }
    return $true
}

function Copy-BuiLibCache {
    param([string]$Dir)
    New-Item -ItemType Directory -Force $libDir | Out-Null
    foreach ($name in $libNames) {
        $temporary = Join-Path $libDir "$name.tmp"
        Copy-Item -LiteralPath (Join-Path $Dir $name) -Destination $temporary -Force
        Move-Item -LiteralPath $temporary -Destination (Join-Path $libDir $name) -Force
    }
    Set-Content -LiteralPath (Join-Path $libDir ".bui-key") -Value $cacheKey -Encoding ASCII
}

function Save-BuiLibCache {
    param([string]$Dir)
    New-Item -ItemType Directory -Force $Dir | Out-Null
    Get-ChildItem -LiteralPath $libDir -Filter *.lib | Copy-Item -Destination $Dir -Force
}

function Get-SourceHashes {
    param([string[]]$Paths)
    $files = Get-ChildItem -Recurse -File -Filter *.odin -Path $Paths | Sort-Object FullName
    return @($files | ForEach-Object { (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash })
}

$odin = (Get-Command odin -ErrorAction SilentlyContinue).Source
if (-not $odin) { $odin = "C:\development\tools\odin\odin.exe" }
if (-not (Test-Path $odin)) { throw "Odin not found. Set PATH or install it at C:\development\tools\odin." }

if ($Headless) {
    $headlessExe = Join-Path $outDir "cap-studio-headless.exe"
    $headlessArgs = @("build", "tools/headless", "-out:$headlessExe")
    if ($Release) {
        $headlessArgs += "-o:speed"
    } else {
        $headlessArgs += "-debug"
    }
    New-Item -ItemType Directory -Force $outDir | Out-Null
    $buildLock = Enter-StudioLock -Name ("build-" + (Resolve-UserPath $outDir $studio)) -WaitSeconds $LockWait
    if ($null -eq $buildLock) {
        Write-Host "build.ps1: another agent is building in this build directory ($outDir)." -ForegroundColor Red
        Write-Host "Wait for it to finish, pass -LockWait <seconds>, or set a separate CAP_BUILD_DIR for this agent." -ForegroundColor Yellow
        exit 1
    }
    Push-Location $studio
    try {
        & $odin @headlessArgs
        if ($LASTEXITCODE -ne 0) { throw "odin exited with $LASTEXITCODE" }

        Write-Host "headless: $headlessExe"
        $headlessMode = "Debug"
        if ($Release) { $headlessMode = "Release" }
        Set-Content -LiteralPath (Join-Path $outDir "cap-studio-headless.mode") -Value $headlessMode -Encoding ASCII
        $headlessHashes = Get-SourceHashes @((Join-Path $studio "src"), (Join-Path $studio "tools/headless"))
        Set-Content -LiteralPath (Join-Path $outDir "cap-studio-headless.buildinfo") -Value ($headlessHashes -join "`n") -Encoding ASCII
    }
    finally {
        Pop-Location
        Exit-StudioLock $buildLock
    }
    exit 0
}

if ($Bench) {
    $benchExe = Join-Path $outDir "cap-studio-bench.exe"
    New-Item -ItemType Directory -Force $outDir | Out-Null
    $buildLock = Enter-StudioLock -Name ("build-" + (Resolve-UserPath $outDir $studio)) -WaitSeconds $LockWait
    if ($null -eq $buildLock) {
        Write-Host "build.ps1: another agent is building in this build directory ($outDir)." -ForegroundColor Red
        Write-Host "Wait for it to finish, pass -LockWait <seconds>, or set a separate CAP_BUILD_DIR for this agent." -ForegroundColor Yellow
        exit 1
    }
    Push-Location $studio
    try {
        & $odin build tools/bench "-out:$benchExe" -o:speed
        if ($LASTEXITCODE -ne 0) { throw "odin exited with $LASTEXITCODE" }

        Set-Content -LiteralPath (Join-Path $outDir "cap-studio-bench.mode") -Value "Release" -Encoding ASCII
        $benchHashes = Get-SourceHashes @((Join-Path $studio "src"), (Join-Path $studio "tools/bench"))
        Set-Content -LiteralPath (Join-Path $outDir "cap-studio-bench.buildinfo") -Value ($benchHashes -join "`n") -Encoding ASCII
        Write-Host "bench: $benchExe"
    }
    finally {
        Pop-Location
        Exit-StudioLock $buildLock
    }
    exit 0
}

if (-not $OdinOnly) {
    $cmake = "C:\Program Files\CMake\bin\cmake.exe"
    if (-not (Test-Path $cmake)) {
        $cmake = (Get-Command cmake -ErrorAction SilentlyContinue).Source
        if (-not $cmake) { throw "CMake not found. Install it (winget install Kitware.CMake) or add it to PATH." }
    }

    $vswhere = Join-Path ${env:ProgramFiles(x86)} "Microsoft Visual Studio/Installer/vswhere.exe"
    if (-not (Test-Path $vswhere)) { throw "vswhere not found; Visual Studio Build Tools are required." }
    $vsPath = & $vswhere -latest -products * -property installationPath
    $vcvars = Join-Path $vsPath "VC/Auxiliary/Build/vcvars64.bat"
    if (-not (Test-Path $vcvars)) { throw "vcvars64.bat not found under $vsPath." }

    New-Item -ItemType Directory -Force $cacheRoot | Out-Null
    $lock = Join-Path $cacheRoot "build.lock"
    $deadline = (Get-Date).AddMinutes(10)
    while (-not (New-Item -ItemType Directory -Path $lock -ErrorAction SilentlyContinue)) {
        if ((Get-Date) -gt $deadline) {
            throw "another build is using the BUI cache at $cacheRoot; remove $lock if no build is running"
        }
        Start-Sleep -Milliseconds 500
    }
    try {
        if (Test-Path $patch) {
            & cmd.exe /d /c "git -C `"$bui`" apply --check `"$patch`" >nul 2>nul"
            if ($LASTEXITCODE -eq 0) {
                & cmd.exe /d /c "git -C `"$bui`" apply `"$patch`" >nul 2>nul"
                if ($LASTEXITCODE -ne 0) { throw "Applying $patch failed with exit code $LASTEXITCODE" }
            }
            else {
                & cmd.exe /d /c "git -C `"$bui`" apply --reverse --check `"$patch`" >nul 2>nul"
                if ($LASTEXITCODE -ne 0) { throw "BUI at $bui has neither the base nor the patched video-rate sources." }
            }
        }

        if (-not $Rebuild -and (Test-BuiLibCache $cacheDir)) {
            Write-Host "> bui lib cache hit: $cacheDir" -ForegroundColor DarkGray
        }
        else {
            New-Item -ItemType Directory -Force $buildDir | Out-Null
            $configure = "call `"$vcvars`" >nul && `"$cmake`" -S `"$bui`" -B `"$buildDir`" -G `"NMake Makefiles`" " +
                "-DCMAKE_BUILD_TYPE=Release -DCMAKE_MSVC_RUNTIME_LIBRARY=MultiThreaded " +
                "-DBUI_BUILD_TESTS=OFF -DBUI_BUILD_EXAMPLES=OFF -DBUI_BUILD_PYTHON_BINDINGS=OFF " +
                "-DBUI_BUILD_LUA_BINDINGS=OFF -DBUI_BUILD_QT_BACKEND=OFF -DBUI_BUILD_IMGUI=OFF " +
                "&& `"$cmake`" --build `"$buildDir`" --target bui_kit"
            Write-Host "> building bui_kit" -ForegroundColor DarkGray
            & cmd.exe /d /c $configure
            if ($LASTEXITCODE -ne 0) { throw "BUI build failed with exit code $LASTEXITCODE" }

            New-Item -ItemType Directory -Force $libDir | Out-Null
            Get-ChildItem -Path $buildDir -Recurse -Filter *.lib | Copy-Item -Destination $libDir -Force
            Save-BuiLibCache $cacheDir
            Write-Host "> bui lib cache filled: $cacheDir" -ForegroundColor DarkGray
        }
        Copy-BuiLibCache $cacheDir
    }
    finally {
        Remove-Item -LiteralPath $lock -Recurse -Force -ErrorAction SilentlyContinue
    }
}
else {
    if (-not (Test-Path (Join-Path $libDir "bui_kit.lib"))) {
        if (Test-BuiLibCache $cacheDir) {
            Copy-BuiLibCache $cacheDir
            Write-Host "> bui lib cache hit: $cacheDir" -ForegroundColor DarkGray
        }
        else {
            throw "-OdinOnly needs src/lib/bui_kit.lib; run build.ps1 -BuildOnly once first."
        }
    }
    $buiKeyPath = Join-Path $libDir ".bui-key"
    $stamp = $null
    if (Test-Path -LiteralPath $buiKeyPath) {
        $stamp = (Get-Content -LiteralPath $buiKeyPath -Raw).Trim()
    }
    if ($stamp -ne $cacheKey) {
        throw "src/lib is stale for this BUI commit/patch; run build.ps1 -NoRun (without -OdinOnly)"
    }
}

if ($BuildOnly) {
    Write-Host "libs: $libDir"
    exit 0
}

$linkFlags = "-extra-linker-flags:user32.lib gdi32.lib imm32.lib libcpmt.lib /LIBPATH:src/lib bui_core.lib bui_gpu.lib"
$mode = "run"
if ($NoRun) { $mode = "build" }
$odinArgs = @($mode, "src", "-out:$exe", $linkFlags)
$buildMode = "Debug"
$buildDefines = "app"
if ($Suite) {
    $odinArgs += "-define:SUITE=true"
    $buildDefines = "suite"
}
if ($Release) {
    $odinArgs += "-o:speed"
    $buildMode = "Release"
} else {
    $odinArgs += "-debug"
}

New-Item -ItemType Directory -Force $outDir | Out-Null
$buildLock = Enter-StudioLock -Name ("build-" + (Resolve-UserPath $outDir $studio)) -WaitSeconds $LockWait
if ($null -eq $buildLock) {
    Write-Host "build.ps1: another agent is building in this build directory ($outDir)." -ForegroundColor Red
    Write-Host "Wait for it to finish, pass -LockWait <seconds>, or set a separate CAP_BUILD_DIR for this agent." -ForegroundColor Yellow
    exit 1
}

Push-Location $studio
try {
    & $odin @odinArgs
    if ($LASTEXITCODE -ne 0) { throw "odin exited with $LASTEXITCODE" }

    if ($NoRun) {
        New-Item -ItemType Directory -Force $outDir | Out-Null
        Set-Content -LiteralPath (Join-Path $outDir "cap-studio.mode") -Value $buildMode -Encoding ASCII
        Set-Content -LiteralPath (Join-Path $outDir "cap-studio.defines") -Value $buildDefines -Encoding ASCII
        Set-Content -LiteralPath (Join-Path $outDir "cap-studio.buildkey") -Value $cacheKey -Encoding ASCII
        $hashLines = Get-SourceHashes @((Join-Path $studio "src"))
        Set-Content -LiteralPath (Join-Path $outDir "cap-studio.buildinfo") -Value ($hashLines -join "`n") -Encoding ASCII
    }
}
finally {
    Pop-Location
    Exit-StudioLock $buildLock
}

if (-not $NoRun) { return }
