$script:checkLibInvariant = [Globalization.CultureInfo]::InvariantCulture

function ConvertTo-WindowsArgument {
    param([string]$Value)
    if ($null -eq $Value -or $Value.Length -eq 0) {
        return '""'
    }
    if ($Value -notmatch '[\s"]') {
        return $Value
    }
    $builder = New-Object System.Text.StringBuilder
    [void]$builder.Append('"')
    $backslashes = 0
    foreach ($character in $Value.ToCharArray()) {
        if ($character -eq '\') {
            $backslashes += 1
            continue
        }
        if ($character -eq '"') {
            [void]$builder.Append('\' * ($backslashes * 2 + 1))
            [void]$builder.Append('"')
            $backslashes = 0
            continue
        }
        if ($backslashes -gt 0) {
            [void]$builder.Append('\' * $backslashes)
            $backslashes = 0
        }
        [void]$builder.Append($character)
    }
    if ($backslashes -gt 0) {
        [void]$builder.Append('\' * ($backslashes * 2))
    }
    [void]$builder.Append('"')
    return $builder.ToString()
}

function ConvertTo-InvariantText {
    param([double]$Value)
    return $Value.ToString($script:checkLibInvariant)
}

function Select-BuildMode {
    param(
        [int]$TierIndex,
        [bool]$UseOnly,
        [string[]]$OnlyNames,
        $Rows,
        [bool]$DebugBuild,
        [bool]$ReleaseBuild,
        [bool]$Perf
    )
    if ($DebugBuild) {
        return "Debug"
    }
    if ($ReleaseBuild -or $Perf) {
        return "Release"
    }
    if ($TierIndex -le 1) {
        return "Debug"
    }
    if ($UseOnly) {
        $names = @($OnlyNames | ForEach-Object { ([string]$_).ToLowerInvariant() })
        $selected = @()
        if ($null -ne $Rows) {
            $selected = @($Rows | Where-Object { $names -contains ([string]$_.name).ToLowerInvariant() })
        }
        if ($selected.Count -gt 0) {
            foreach ($row in $selected) {
                if ([bool]$row.realtime) {
                    return "Release"
                }
            }
            return "Debug"
        }
    }
    return "Release"
}

function Resolve-UserPath {
    param([string]$Path, [string]$Base)
    if ([IO.Path]::IsPathRooted($Path)) {
        return [IO.Path]::GetFullPath($Path)
    }
    return [IO.Path]::GetFullPath([IO.Path]::Combine($Base, $Path))
}

function Read-LogText {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) {
        return ""
    }
    try {
        $text = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 -ErrorAction Stop
        if ($null -eq $text) {
            return ""
        }
        return [string]$text
    } catch {
        return ""
    }
}

function Get-SuiteSummary {
    param([string]$Text)
    $match = [regex]::Match($Text, 'Finished (\d+) tests? in ([0-9.]+)\s*([^\s.]+)', [Text.RegularExpressions.RegexOptions]::Multiline)
    if (-not $match.Success) {
        return $null
    }
    return [pscustomobject]@{
        Count    = [int]$match.Groups[1].Value
        Duration = [double]$match.Groups[2].Value
        Unit     = [string]$match.Groups[3].Value
    }
}

function Format-SuiteMeasured {
    param($Summary)
    if ($null -eq $Summary) {
        return ""
    }
    if ($Summary.Unit.StartsWith("ms")) {
        return "$($Summary.Count) tests, $([Math]::Round($Summary.Duration, 1)) ms"
    }
    if ($Summary.Unit.StartsWith("s")) {
        return "$($Summary.Count) tests, $([Math]::Round($Summary.Duration * 1000, 1)) ms"
    }
    return "$($Summary.Count) tests, $([Math]::Round($Summary.Duration, 1)) us"
}

function Get-BuildSkipProblems {
    param(
        [string]$RecordedMode,
        [string]$RequestedMode,
        [bool]$BuildInfoPresent,
        [bool]$HashesMatch,
        [bool]$BuildKeyPresent,
        [bool]$BuildKeyMatches,
        [string]$NewestSource,
        [bool]$SourceIsNewer
    )
    $stale = @()
    if ($RecordedMode -ne $RequestedMode) {
        $stale += "recorded mode '$RecordedMode' does not match the requested $RequestedMode"
    }
    if ($BuildInfoPresent -and -not $HashesMatch) {
        $stale += "the source tree differs from the last build"
    }
    if ($BuildKeyPresent -and -not $BuildKeyMatches) {
        $stale += "the BUI library key differs from the last build"
    }
    if ($SourceIsNewer -and $NewestSource -ne "") {
        $stale += "$NewestSource is newer than the binary"
    }
    return $stale
}
