[CmdletBinding()]
param(
    [switch]$Rebuild,
    [switch]$BuildOnly,
    [switch]$NoRun,
    [switch]$Release,
    [switch]$OdinOnly
)

$ErrorActionPreference = "Stop"

$studio = $PSScriptRoot
$bui = Join-Path $studio "vendor/bui"
$build = Join-Path $studio ".build/bui"
$libDir = Join-Path $studio "src/lib"
$exe = Join-Path $studio ".build/cap-studio.exe"

$odin = (Get-Command odin -ErrorAction SilentlyContinue).Source
if (-not $odin) { $odin = "C:\development\tools\odin\odin.exe" }
if (-not (Test-Path $odin)) { throw "Odin not found. Set PATH or install it at C:\development\tools\odin." }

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

    $patch = Join-Path $studio "patches/bui-video-rate.patch"
    $patchApplied = $false
    if (Test-Path $patch) {
        & cmd.exe /d /c "git -C `"$bui`" apply --check `"$patch`" >nul 2>nul"
        if ($LASTEXITCODE -eq 0) {
            & cmd.exe /d /c "git -C `"$bui`" apply `"$patch`" >nul 2>nul"
            if ($LASTEXITCODE -ne 0) { throw "Applying $patch failed with exit code $LASTEXITCODE" }
            $patchApplied = $true
        }
        else {
            & cmd.exe /d /c "git -C `"$bui`" apply --reverse --check `"$patch`" >nul 2>nul"
            if ($LASTEXITCODE -ne 0) { throw "BUI at $bui has neither the base nor the patched video-rate sources." }
        }
    }

    $needBuild = $Rebuild -or $patchApplied -or -not (Test-Path (Join-Path $libDir "bui_kit.lib"))
    if ($needBuild) {
        New-Item -ItemType Directory -Force $build | Out-Null
        $configure = "call `"$vcvars`" >nul && `"$cmake`" -S `"$bui`" -B `"$build`" -G `"NMake Makefiles`" " +
            "-DCMAKE_BUILD_TYPE=Release -DCMAKE_MSVC_RUNTIME_LIBRARY=MultiThreaded " +
            "-DBUI_BUILD_TESTS=OFF -DBUI_BUILD_EXAMPLES=OFF -DBUI_BUILD_PYTHON_BINDINGS=OFF " +
            "-DBUI_BUILD_LUA_BINDINGS=OFF -DBUI_BUILD_QT_BACKEND=OFF -DBUI_BUILD_IMGUI=OFF " +
            "&& `"$cmake`" --build `"$build`" --target bui_kit"
        Write-Host "> building bui_kit" -ForegroundColor DarkGray
        & cmd.exe /d /c $configure
        if ($LASTEXITCODE -ne 0) { throw "BUI build failed with exit code $LASTEXITCODE" }
    }

    New-Item -ItemType Directory -Force $libDir | Out-Null
    Get-ChildItem -Path $build -Recurse -Filter *.lib | Copy-Item -Destination $libDir -Force
}
elseif (-not (Test-Path (Join-Path $libDir "bui_kit.lib"))) {
    throw "-OdinOnly needs src/lib/bui_kit.lib; run build.ps1 -BuildOnly once first."
}

if ($BuildOnly) {
    Write-Host "libs: $libDir"
    exit 0
}

$linkFlags = "-extra-linker-flags:user32.lib gdi32.lib imm32.lib libcpmt.lib /LIBPATH:src/lib bui_core.lib bui_gpu.lib"
$mode = "run"
if ($NoRun) { $mode = "build" }
$odinArgs = @($mode, "src", "-out:$exe", $linkFlags)
if ($Release) {
    $odinArgs += "-o:speed"
} else {
    $odinArgs += "-debug"
}

Push-Location $studio
try {
    & $odin @odinArgs
    if ($LASTEXITCODE -ne 0) { throw "odin exited with $LASTEXITCODE" }
}
finally {
    Pop-Location
}
