param(
    [Parameter(Mandatory = $true)][string]$Reference,
    [Parameter(Mandatory = $true)][string]$Directory,
    [string]$FFmpeg = "",
    [string[]]$Files = @(
        "rust-social.mp4",
        "odin-social-bpp012.mp4",
        "rust-web.mp4",
        "odin-web-bpp007.mp4"
    )
)

$ErrorActionPreference = "Stop"
if ($FFmpeg -eq "") {
    $bundled = Join-Path (Split-Path -Parent (Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)))) "target/ffmpeg/bin/ffmpeg.exe"
    if (Test-Path -LiteralPath $bundled -PathType Leaf) {
        $FFmpeg = $bundled
    } else {
        $command = Get-Command ffmpeg -ErrorAction SilentlyContinue
        if ($null -eq $command) {
            Write-Host "measure-quality: ffmpeg not found; pass -FFmpeg <path>" -ForegroundColor Red
            exit 1
        }
        $FFmpeg = $command.Source
    }
}
foreach ($name in $Files) {
    $path = Join-Path $Directory $name
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        continue
    }
    $previous = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $ssim = & $FFmpeg -hide_banner -loglevel info -i $path -i $Reference -lavfi "ssim" -f null - 2>&1
        $ssimExit = $LASTEXITCODE
        $psnr = & $FFmpeg -hide_banner -loglevel info -i $path -i $Reference -lavfi "psnr" -f null - 2>&1
        $psnrExit = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previous
    }
    if ($ssimExit -ne 0 -or $psnrExit -ne 0) {
        Write-Host "measure-quality: ffmpeg failed for $name" -ForegroundColor Yellow
    }
    $ssimLine = @($ssim | Select-String -Pattern "All:" | Select-Object -Last 1)
    $psnrLine = @($psnr | Select-String -Pattern "average:" | Select-Object -Last 1)
    $ssimText = if ($ssimLine.Count -gt 0) { ($ssimLine[0] -replace '.*All:', '').Trim() } else { "n/a" }
    $psnrText = if ($psnrLine.Count -gt 0) { ($psnrLine[0] -replace '.*average:', '').Trim() } else { "n/a" }
    $size = (Get-Item -LiteralPath $path).Length
    Write-Output ("{0} bytes={1} ssim={2} psnr={3}" -f $name, $size, $ssimText, $psnrText)
}
