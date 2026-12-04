[CmdletBinding()]
param(
    [switch]$SkipBuild
)

$ErrorActionPreference = "Stop"

$studio = Split-Path -Parent $PSScriptRoot
$check = Join-Path $PSScriptRoot "check.ps1"
$powershellExe = Join-Path $env:SystemRoot "System32/WindowsPowerShell/v1.0/powershell.exe"
if (-not (Test-Path -LiteralPath $powershellExe)) {
    $powershellExe = "powershell.exe"
}
$fixture = Join-Path $studio ".build/fixtures/tiny-320x180-30.mp4"
$skip = @()
if ($SkipBuild) {
    $skip = @("-SkipBuild")
}

Write-Host "quick: packages + software cases"
& $powershellExe -NoProfile -ExecutionPolicy Bypass -File $check -Tier 1 -Headless @skip
if ($LASTEXITCODE -ne 0) {
    Write-Host "quick: FAIL (tier 0-1)" -ForegroundColor Red
    exit $LASTEXITCODE
}

Write-Host "quick: windowless app cases"
& $powershellExe -NoProfile -ExecutionPolicy Bypass -File $check -Only "commands,lifecycle,ui,export-ui,export-zoom,shot,render,mux,list-sources" -Fixture $fixture -DenySkips @skip
if ($LASTEXITCODE -ne 0) {
    Write-Host "quick: FAIL (windowless app)" -ForegroundColor Red
    exit $LASTEXITCODE
}

Write-Host "quick: PASS" -ForegroundColor Green
exit 0
