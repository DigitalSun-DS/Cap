[CmdletBinding()]
param(
    [string[]]$Path = @(),
    [switch]$Json,
    [switch]$SelfTest
)

$ErrorActionPreference = "Stop"

$studio = Split-Path -Parent $PSScriptRoot
$repo = Split-Path -Parent (Split-Path -Parent $studio)
$studioPrefix = "experiments/odin-studio/"

$packageRows = [ordered]@{
    "recorder" = @("record", "encode", "mux")
    "recorder/session_engine" = @("record")
    "recorder/session_state" = @("record")
    "recorder/loop" = @("record-engine")
    "recorder/queue" = @("record-engine")
    "recorder/pacing" = @("record-engine")
    "recorder/wav" = @("mic", "mux")
    "recorder/audio_align" = @("audio", "record")
    "mf" = @("decode", "decode-compare", "scrub", "export-gpu", "export-parity", "export-parity-transition", "export-zoom")
    "mf/format" = @("decode", "decode-compare")
    "mf/context_owner" = @("decode", "decode-compare", "scrub", "export-gpu", "export-parity", "export-parity-transition", "export-zoom")
    "frame_budget" = @("scrub", "decode", "player", "player-engine", "composite-pool", "export-gpu")
    "scrub" = @("scrub")
    "scrub_bench" = @("scrub")
    "scrub_source" = @("scrub", "decode")
    "media" = @("decode-ffmpeg", "player-engine", "scrub-engine")
    "media_ffmpeg" = @("decode-ffmpeg", "player-engine", "scrub-engine")
    "playback_engine" = @("player-engine", "player-cut")
    "composite" = @("composite-pool", "player", "player-multi", "player-mixed", "player-zoom", "player-cut", "player-seek", "lifecycle-multi")
    "preview_audio_engine" = @("preview-audio-engine", "av-sync")
    "player_state" = @("player-engine", "player-cut")
    "scene" = @("export-zoom", "player-multi", "player-mixed", "player-zoom", "composite-pool", "export-gpu", "export-parity", "export-parity-mixed", "export-parity-transition")
    "effect" = @("render-core", "export-zoom", "player-multi", "player-mixed", "multi-track", "export-parity-mixed", "export-parity-transition")
    "export" = @("export-zoom", "export-ui", "export-gpu", "export-parity", "export-parity-transition")
    "model" = @("commands", "edit", "multi-track", "export-zoom", "export-gpu", "export-parity", "export-parity-mixed", "export-parity-transition", "player-mixed")
    "cursor" = @("multi-track", "composite-pool", "export-zoom", "player-zoom")
    "editor_core" = @("commands", "edit")
    "editor_document" = @()
    "editor_state" = @("commands", "shot", "render", "player-zoom")
    "thumbs" = @("thumbs")
    "render" = @("render-core", "export-gpu", "export-parity", "export-parity-mixed", "export-parity-transition", "export-zoom")
    "render_gpu" = @("render-core", "export-gpu", "export-parity", "export-parity-mixed", "export-parity-transition", "export-zoom")
    "export_gpu" = @("export-gpu", "export-parity", "export-parity-mixed", "export-parity-transition", "export-ui", "export-zoom")
    "proxy_gpu" = @("scrub", "player", "composite-pool", "shot", "shot-composite", "proxy-quality", "proxy-quality-x264", "proxy-gen")
    "proxy_gpu/policy" = @("proxy-quality", "proxy-quality-x264", "proxy-gen")
    "render_check" = @("render")
    "capture_geometry" = @("record")
    "capture_options" = @("record")
    "cli" = @("ui")
    "options" = @("ui")
    "settings" = @("ui")
    "audio_sink" = @("audio")
    "audio_ring" = @("audio")
    "audio_graph" = @("audio")
    "ppm" = @("decode-ffmpeg", "export-gpu", "export-zoom", "export-parity", "export-parity-mixed", "export-parity-transition")
    "bui" = @("smoke")
    "project_io" = @("commands")
    "jsonfile" = @()
    "app_actions" = @("ui")
    "history" = @("commands")
    "job" = @("export-ui", "lifecycle")
    "child" = @("export-gpu", "export-zoom", "export-parity", "export-parity-mixed", "export-parity-transition", "export-ui", "decode", "thumbs", "lifecycle")
    "ffmpeg" = @("export-gpu", "export-zoom", "export-parity", "export-parity-mixed", "export-parity-transition", "export-ui", "encode", "mux", "decode", "thumbs")
    "preview_policy" = @("decode", "decode-compare", "scrub", "player", "player-cut", "player-seek", "shot", "rate")
    "preview_transition" = @("player", "player-cut", "player-transition")
    "runplan" = @()
    "suite" = @()
}

$appRows = [ordered]@{
    "editor" = @("render", "commands", "ui", "export-ui", "lifecycle", "shot", "shot-composite")
    "editor_timeline" = @("render", "commands", "ui", "shot")
    "editor_tracks" = @("render", "commands", "ui", "shot")
    "editor_zoom" = @("render", "commands", "player-zoom")
    "editor_attributes" = @("render", "commands", "ui")
    "icon_assets" = @("render", "ui", "shot")
    "ui_icons" = @("render", "ui", "shot")
    "ui_style" = @("render", "ui", "shot")
    "editor_transport" = @("player", "player-cut", "player-seek", "player-transition", "av-sync", "av-sync-cut", "rate", "shot", "shot-composite")
    "editor_media" = @("decode", "decode-compare", "scrub", "thumbs", "shot", "shot-composite", "render", "proxy-gen")
    "editor_project" = @("commands", "lifecycle", "export-ui")
    "diagnostics" = @("ui", "lifecycle")
    "input_pump" = @("ui")
    "list_commands" = @("list-sources", "list-audio-devices")
    "main" = @("ui", "lifecycle", "commands", "smoke", "render")
    "player" = @("player", "player-multi", "player-mixed", "player-zoom", "player-cut", "player-transition", "player-seek", "shot-composite")
    "decode" = @("decode", "decode-compare", "scrub")
    "decode_compare" = @("decode-compare")
    "sharpness" = @("decode")
    "composite_check" = @("composite-pool")
    "proxy_check" = @("proxy-quality", "proxy-quality-x264")
    "bench" = @("scrub")
    "preview_audio" = @("audio")
    "audio_devices" = @("audio", "list-audio-devices")
    "area_select" = @("record")
    "export_job" = @("export-ui")
    "proxy_job" = @("player", "scrub", "shot", "proxy-gen")
    "render" = @("render", "shot")
    "render_core_check" = @("render-core")
    "export_gpu_check" = @("export-gpu", "export-zoom")
    "export_parity_check" = @("export-parity", "export-parity-transition", "export-parity-mixed", "export-zoom")
    "av_sync_test" = @("av-sync", "av-sync-cut")
    "player_test" = @("player", "player-multi", "player-mixed", "player-zoom", "player-cut", "player-transition", "player-seek")
    "rate_test" = @("rate")
    "ui_tests" = @("ui", "lifecycle-multi", "player-zoom", "player-transition", "shot-composite", "proxy-gen")
    "ui_dispatch_test" = @("ui")
    "commands_test" = @("commands")
    "export_ui_test" = @("export-ui")
    "lifecycle_test" = @("lifecycle", "lifecycle-multi")
    "render_test" = @("render")
    "capture_test" = @("encode", "mic", "mux", "record")
    "runners" = @("ui", "commands", "composite-pool", "proxy-quality", "proxy-quality-x264", "lifecycle-multi", "export-gpu", "export-parity", "export-parity-mixed", "export-parity-transition", "export-zoom", "player-mixed")
}

$headlessRows = [ordered]@{
    "multitrack" = @("multi-track")
}

$tierZeroPrefixes = @(
    "src/bench_report/",
    "src/harness/",
    "src/proc_metrics/",
    "src/testargs/",
    "tools/",
    "scripts/",
    "build.ps1"
)

$tierOnePrefixes = @(
    "src/headless/"
)

$quickPrefixes = @(
    "src/suite/"
)

$quickPackages = @(
    "runplan"
)

$exemptAppFiles = @("build_config")

$benchCaseMap = [ordered]@{
    "src/mf/" = @("scrub")
    "src/scrub" = @("scrub")
    "src/decode" = @("scrub", "decode")
    "src/player" = @("player", "player-cut", "player-seek")
    "src/playback_engine/" = @("player", "player-cut")
    "src/composite/" = @("player", "player-cut")
    "src/editor_state/" = @("shot", "player")
    "src/editor.odin" = @("shot")
    "src/editor_timeline.odin" = @("shot")
    "src/editor_tracks.odin" = @("shot")
    "src/editor_zoom.odin" = @("shot")
    "src/editor_transport.odin" = @("shot")
    "src/editor_media.odin" = @("shot")
    "src/editor_project.odin" = @("shot")
    "src/recorder/" = @("record-engine")
    "src/media" = @("player-engine", "scrub-engine")
    "src/av_sync" = @("av-sync", "av-sync-cut")
    "src/render.odin" = @("shot")
    "src/render_test.odin" = @("shot")
}
$benchFastCases = @("scrub")

$appNotes = [ordered]@{
    "input_pump" = "input_pump has no automated row; a windowed interactive smoke is required"
}

function New-Result {
    return [pscustomobject]@{
        Packages = New-Object System.Collections.Generic.List[string]
        Rows     = New-Object System.Collections.Generic.List[string]
        TierZero = $false
        TierOne  = $false
        Quick    = $false
        Bench    = $false
        BenchCases = New-Object System.Collections.Generic.List[string]
        Build    = $false
        Notes    = New-Object System.Collections.Generic.List[string]
    }
}

function Add-Row {
    param($Result, [string]$Name)
    if (-not $Result.Rows.Contains($Name)) {
        $Result.Rows.Add($Name)
    }
}

function Add-Package {
    param($Result, [string]$Package)
    if (-not $Result.Packages.Contains($Package)) {
        $Result.Packages.Add($Package)
    }
}

function Test-Prefix {
    param([string]$Value, [string[]]$Prefixes)
    foreach ($prefix in $Prefixes) {
        if ($prefix.EndsWith("/")) {
            if ($Value.StartsWith($prefix)) { return $true }
        } elseif ($Value -eq $prefix) {
            return $true
        }
    }
    return $false
}

function Get-BenchCases {
    param([string]$Value)
    $cases = New-Object System.Collections.Generic.List[string]
    foreach ($prefix in $benchCaseMap.Keys) {
        if (-not $Value.StartsWith($prefix)) { continue }
        foreach ($name in $benchCaseMap[$prefix]) {
            if (-not $cases.Contains($name)) {
                $cases.Add($name)
            }
        }
    }
    return $cases
}

function Get-AffectedCommands {
    param([string[]]$Paths)

    $result = New-Result
    foreach ($entry in $Paths) {
        $normalized = ($entry -replace '\\', '/').Trim()
        if ($normalized -eq "") { continue }
        if (-not $normalized.StartsWith($studioPrefix)) {
            [void]$result.Notes.Add("$normalized is outside experiments/odin-studio")
            continue
        }
        $relative = $normalized.Substring($studioPrefix.Length)
        if ($relative.StartsWith("src/lib/") -or $relative.StartsWith(".build/") -or $relative.StartsWith("goldens/")) {
            continue
        }
        foreach ($benchCase in (Get-BenchCases $relative)) {
            $result.Bench = $true
            if (-not $result.BenchCases.Contains($benchCase)) {
                $result.BenchCases.Add($benchCase)
            }
        }
        if ($relative.EndsWith(".md")) {
            continue
        }
        if ($relative -eq "vendor/bui" -or $relative.StartsWith("vendor/bui/")) {
            [void]$result.Notes.Add("vendor/bui changed; run build.ps1 -NoRun if its commit moved")
            continue
        }
        if (Test-Prefix $relative $tierZeroPrefixes) {
            $result.TierZero = $true
            continue
        }
        if (Test-Prefix $relative $tierOnePrefixes) {
            $result.TierOne = $true
            if ($relative.StartsWith("src/headless/") -and $relative.EndsWith(".odin")) {
                $stem = [IO.Path]::GetFileNameWithoutExtension($relative)
                $rows = $headlessRows[$stem]
                if ($null -ne $rows) {
                    foreach ($name in $rows) { Add-Row $result $name }
                }
            }
            continue
        }
        if (Test-Prefix $relative $quickPrefixes) {
            $result.Quick = $true
            continue
        }
        if (-not $relative.StartsWith("src/")) {
            $result.Quick = $true
            continue
        }

        $inside = $relative.Substring("src/".Length)
        if ($inside.Contains("/")) {
            $package = $inside.Substring(0, $inside.LastIndexOf("/"))
            $packageDir = Join-Path $studio (Join-Path "src" $package)
            if (Test-Path -LiteralPath $packageDir) {
                Add-Package $result "src/$package"
            }
            $rows = $packageRows[$package]
            if ($null -ne $rows) {
                foreach ($name in $rows) { Add-Row $result $name }
            }
            if ($quickPackages -contains $package) {
                $result.Quick = $true
            }
            continue
        }
        if (-not $inside.EndsWith(".odin")) {
            $result.Quick = $true
            continue
        }
        $stem = [IO.Path]::GetFileNameWithoutExtension($inside)
        $rows = $appRows[$stem]
        if ($null -ne $rows) {
            foreach ($name in $rows) { Add-Row $result $name }
            $note = $appNotes[$stem]
            if ($null -ne $note) { [void]$result.Notes.Add($note) }
        } else {
            $result.TierZero = $true
            $result.Quick = $true
        }
    }
    return $result
}

function Get-CommandList {
    param($Result)
    $commands = New-Object System.Collections.Generic.List[string]
    foreach ($package in $Result.Packages) {
        $commands.Add("odin test $package")
    }
    if ($Result.TierZero) {
        $commands.Add("powershell -NoProfile -ExecutionPolicy Bypass -File scripts/check.ps1 -Tier 0")
    }
    if ($Result.TierOne) {
        $commands.Add("powershell -NoProfile -ExecutionPolicy Bypass -File scripts/check.ps1 -Tier 1 -Headless")
    }
    if ($Result.Quick) {
        $commands.Add("powershell -NoProfile -ExecutionPolicy Bypass -File scripts/quick.ps1")
    }
    if ($Result.Rows.Count -gt 0) {
        $commands.Add("powershell -NoProfile -ExecutionPolicy Bypass -File scripts/check.ps1 -Only `"$($Result.Rows -join ',')`"")
    }
    if ($Result.Bench) {
        $fast = @($Result.BenchCases | Where-Object { $benchFastCases -contains $_ })
        $suite = @($Result.BenchCases | Where-Object { $benchFastCases -notcontains $_ })
        foreach ($group in @($fast, $suite)) {
            if ($group.Count -eq 0) { continue }
            $caseList = ($group -join ",")
            $commands.Add("powershell -NoProfile -ExecutionPolicy Bypass -File scripts/bench.ps1 -Case `"$caseList`" -Repeat 3 -Scale default")
        }
    }
    if ($Result.Build) {
        $commands.Add("powershell -NoProfile -ExecutionPolicy Bypass -File build.ps1 -NoRun")
    }
    return $commands
}

function Get-KnownRows {
    $buildDir = $env:CAP_BUILD_DIR
    if ([string]::IsNullOrEmpty($buildDir)) {
        $buildDir = Join-Path $studio ".build"
    }
    $headlessExe = Join-Path $buildDir "cap-studio-headless.exe"
    if (-not (Test-Path -LiteralPath $headlessExe -PathType Leaf)) {
        return $null
    }
    $previous = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $output = @(& $headlessExe --list-tests --json --all-tiers 2>$null)
    } finally {
        $ErrorActionPreference = $previous
    }
    if ($LASTEXITCODE -ne 0 -or $output.Count -eq 0) {
        return $null
    }
    $rows = ConvertFrom-Json -InputObject ([string]::Join("", $output))
    $names = @{}
    foreach ($row in @($rows)) {
        $names[([string]$row.name).ToLowerInvariant()] = [string]$row.package
    }
    return $names
}

function Get-AppFileStems {
    $root = Join-Path $studio "src"
    $stems = New-Object System.Collections.Generic.List[string]
    foreach ($file in Get-ChildItem -LiteralPath $root -Filter "*.odin" -File) {
        $stems.Add([IO.Path]::GetFileNameWithoutExtension($file.Name))
    }
    return $stems
}

function Get-MissingAppFiles {
    param([string[]]$Stems, [string[]]$Exempt)
    $missing = New-Object System.Collections.Generic.List[string]
    foreach ($stem in $Stems) {
        if ($appRows.Contains($stem)) { continue }
        if ($Exempt -contains $stem) { continue }
        $missing.Add($stem)
    }
    return $missing
}

function Get-TestPackages {
    $root = Join-Path $studio "src"
    $packages = New-Object System.Collections.Generic.List[string]
    foreach ($file in Get-ChildItem -LiteralPath $root -Filter "*.odin" -File -Recurse) {
        $relative = $file.FullName.Substring($studio.Length).TrimStart([char[]]@('\', '/')) -replace '\\', '/'
        if ($relative.StartsWith("src/lib/")) { continue }
        $slash = $relative.LastIndexOf("/")
        if ($slash -lt 0) { continue }
        if (-not (Select-String -LiteralPath $file.FullName -Pattern "@(test)" -SimpleMatch -Quiet)) { continue }
        $package = $relative.Substring(0, $slash)
        if (-not $packages.Contains($package)) {
            $packages.Add($package)
        }
    }
    return $packages
}

function Get-MissingTestPackages {
    param([string[]]$Packages, $Table, [string[]]$Prefixes)
    $missing = New-Object System.Collections.Generic.List[string]
    foreach ($package in $Packages) {
        $key = $package
        if ($key.StartsWith("src/")) { $key = $key.Substring("src/".Length) }
        if ($Table.Contains($key)) { continue }
        if (Test-Prefix "$package/" $Prefixes) { continue }
        $missing.Add($package)
    }
    return $missing
}

function Invoke-SelfTest {
    $failures = New-Object System.Collections.ArrayList
    function Expect-Contains {
        param([string]$Label, $List, [string]$Value)
        if (-not ($List -contains $Value)) {
            [void]$failures.Add("$Label`: missing '$Value'")
            return
        }
        Write-Host "ok  $Label"
    }
    function Expect-NotContains {
        param([string]$Label, $List, [string]$Value)
        if ($List -contains $Value) {
            [void]$failures.Add("$Label`: unexpected '$Value'")
            return
        }
        Write-Host "ok  $Label"
    }

    $docs = Get-AffectedCommands @("experiments/odin-studio/docs/testing.md")
    $docsCommands = Get-CommandList $docs
    Expect-NotContains "docs need no commands" $docsCommands "powershell -NoProfile -ExecutionPolicy Bypass -File scripts/quick.ps1"

    $player = Get-AffectedCommands @("experiments/odin-studio/src/player.odin")
    Expect-Contains "a player edit selects the player rows" $player.Rows "player"
    $playerCommands = @(Get-CommandList $player)
    $playerBench = 'powershell -NoProfile -ExecutionPolicy Bypass -File scripts/bench.ps1 -Case "player,player-cut,player-seek" -Repeat 3 -Scale default'
    Expect-Contains "a player edit prints the player bench command" $playerCommands $playerBench

    $scrub = Get-AffectedCommands @("experiments/odin-studio/src/scrub/cache.odin")
    $scrubCommands = @(Get-CommandList $scrub)
    $scrubBench = 'powershell -NoProfile -ExecutionPolicy Bypass -File scripts/bench.ps1 -Case "scrub" -Repeat 3 -Scale default'
    Expect-Contains "a scrub edit prints the scrub bench command" $scrubCommands $scrubBench

    $editor = Get-AffectedCommands @("experiments/odin-studio/src/editor.odin")
    Expect-Contains "an editor edit selects the render row" $editor.Rows "render"
    Expect-Contains "an editor edit selects the commands row" $editor.Rows "commands"
    $editorCommands = @(Get-CommandList $editor)
    $shotBench = 'powershell -NoProfile -ExecutionPolicy Bypass -File scripts/bench.ps1 -Case "shot" -Repeat 3 -Scale default'
    Expect-Contains "an editor edit prints the shot bench command" $editorCommands $shotBench

    $document = Get-AffectedCommands @("experiments/odin-studio/src/editor_document/editor_document.odin")
    Expect-Contains "a document edit runs the document package" $document.Packages "src/editor_document"
    $documentCommands = @(Get-CommandList $document)
    Expect-NotContains "a document edit needs no window bench" $documentCommands $shotBench

    $model = Get-AffectedCommands @("experiments/odin-studio/src/model/timeline.odin")
    Expect-Contains "a model edit runs the model package" $model.Packages "src/model"
    $modelCommands = @(Get-CommandList $model)
    Expect-NotContains "a model edit needs no bench" $modelCommands $playerBench

    $harness = Get-AffectedCommands @("experiments/odin-studio/src/harness/harness.odin")
    if (-not $harness.TierZero) {
        [void]$failures.Add("a harness edit needs the tier 0 lane")
    } else {
        Write-Host "ok  a harness edit needs the tier 0 lane"
    }

    $scripts = Get-AffectedCommands @("experiments/odin-studio/scripts/check.ps1")
    if (-not $scripts.TierZero) {
        [void]$failures.Add("a check.ps1 edit needs the tier 0 lane")
    } else {
        Write-Host "ok  a check.ps1 edit needs the tier 0 lane"
    }

    $headless = Get-AffectedCommands @("experiments/odin-studio/src/headless/runners.odin")
    $headlessCommands = @(Get-CommandList $headless)
    if (-not $headless.TierOne -or $headless.TierZero) {
        [void]$failures.Add("a headless edit needs the tier 1 lane only")
    } else {
        Write-Host "ok  a headless edit needs the tier 1 lane only"
    }
    Expect-Contains "a headless edit prints the tier 1 command" $headlessCommands "powershell -NoProfile -ExecutionPolicy Bypass -File scripts/check.ps1 -Tier 1 -Headless"
    Expect-NotContains "a headless edit needs no bench" $headlessCommands $playerBench

    $multiTrack = Get-AffectedCommands @("experiments/odin-studio/src/headless/multitrack.odin")
    Expect-Contains "a multi-track edit selects the multi-track row" $multiTrack.Rows "multi-track"
    if (-not $multiTrack.TierOne) {
        [void]$failures.Add("a multi-track edit needs the tier 1 lane")
    } else {
        Write-Host "ok  a multi-track edit needs the tier 1 lane"
    }

    $inputPump = Get-AffectedCommands @("experiments/odin-studio/src/input_pump.odin")
    Expect-Contains "an input_pump edit selects the ui row" $inputPump.Rows "ui"
    if ($inputPump.Notes.Count -eq 0) {
        [void]$failures.Add("an input_pump edit notes the windowed smoke")
    } else {
        Write-Host "ok  an input_pump edit notes the windowed smoke"
    }

    $listCommands = Get-AffectedCommands @("experiments/odin-studio/src/list_commands.odin")
    Expect-Contains "a list_commands edit selects the list-sources row" $listCommands.Rows "list-sources"

    $missingApp = @(Get-MissingAppFiles -Stems @(Get-AppFileStems) -Exempt $exemptAppFiles)
    if ($missingApp.Count -gt 0) {
        foreach ($stem in $missingApp) {
            [void]$failures.Add("src/$stem.odin has no appRows entry and is not exempt")
        }
    } else {
        Write-Host "ok  every app file is mapped or exempt"
    }

    $missingPackages = @(Get-MissingTestPackages -Packages @(Get-TestPackages) -Table $packageRows -Prefixes $tierZeroPrefixes)
    if ($missingPackages.Count -gt 0) {
        foreach ($package in $missingPackages) {
            [void]$failures.Add("$package has tests but no packageRows entry")
        }
    } else {
        Write-Host "ok  every package with tests is mapped"
    }

    $unmappedApp = @(Get-MissingAppFiles -Stems @("build_config") -Exempt @())
    if ($unmappedApp -contains "build_config") {
        Write-Host "ok  an unmapped app file is reported"
    } else {
        [void]$failures.Add("an unmapped app file is not reported")
    }

    $submodule = Get-AffectedCommands @("experiments/odin-studio/vendor/bui")
    if ($submodule.Notes.Count -eq 0 -or $submodule.Build) {
        [void]$failures.Add("a dirty BUI submodule is noted without a rebuild command")
    } else {
        Write-Host "ok  a dirty BUI submodule is noted without a rebuild command"
    }

    $outside = Get-AffectedCommands @("apps/web/package.json")
    if ($outside.Notes.Count -eq 0) {
        [void]$failures.Add("a path outside the experiment is noted")
    } else {
        Write-Host "ok  a path outside the experiment is noted"
    }

    $known = Get-KnownRows
    if ($null -ne $known) {
        foreach ($table in @($packageRows, $appRows)) {
            foreach ($key in $table.Keys) {
                foreach ($row in $table[$key]) {
                    if (-not $known.ContainsKey($row.ToLowerInvariant())) {
                        [void]$failures.Add("the affected table names unknown row '$row'")
                    }
                }
            }
        }
        Write-Host "ok  every affected row exists in the registry"
    } else {
        Write-Host "ok  registry rows are unchecked (build the headless binary to validate)"
    }

    if ($failures.Count -gt 0) {
        foreach ($failure in $failures) {
            Write-Host "FAIL $failure" -ForegroundColor Red
        }
        Write-Host "affected-selftest: FAIL" -ForegroundColor Red
        exit 1
    }
    Write-Host "affected-selftest: all checks passed"
    exit 0
}

if ($SelfTest) {
    Invoke-SelfTest
}

function Get-GitLines {
    param([string[]]$Arguments)
    $previous = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $lines = @(& git -C $repo @Arguments 2>$null)
    } finally {
        $ErrorActionPreference = $previous
    }
    if ($LASTEXITCODE -ne 0) {
        throw "git $($Arguments -join ' ') failed"
    }
    return @($lines | Where-Object { $_ -ne "" })
}

if ($Path.Count -eq 0) {
    $diff = @(Get-GitLines -Arguments @("diff", "--name-only", "HEAD"))
    $untracked = @(Get-GitLines -Arguments @("ls-files", "--others", "--exclude-standard"))
    $Path = @($diff + $untracked)
}

if ($Path.Count -eq 0) {
    Write-Host "affected: no changed files"
    exit 0
}

$affected = Get-AffectedCommands $Path
$commands = @(Get-CommandList $affected)

if ($Json) {
    $payload = [pscustomobject]@{
        paths    = @($Path)
        packages = @($affected.Packages)
        rows     = @($affected.Rows)
        tier_one = $affected.TierOne
        bench    = $affected.Bench
        bench_cases = @($affected.BenchCases)
        commands = @($commands)
        notes    = @($affected.Notes)
    }
    Write-Host ($payload | ConvertTo-Json -Depth 4)
    exit 0
}

Write-Host "changed: $($Path.Count) file(s)"
if ($commands.Count -eq 0) {
    Write-Host "affected: no checks needed"
} else {
    Write-Host "affected: suggested checks (cheapest first)"
    foreach ($command in $commands) {
        Write-Host "  $command"
    }
}
foreach ($note in $affected.Notes) {
    Write-Host "  note: $note"
}
exit 0
