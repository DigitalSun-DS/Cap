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

function Convert-GateList {
    param($Gates)
    $converted = @()
    foreach ($gate in @($Gates)) {
        if ($null -eq $gate) { continue }
        $metric = [string]$gate.metric
        $entry = @{ Metric = $metric }
        $labels = @()
        if ($null -ne $gate.max) {
            $value = [double]$gate.max
            $entry["Max"] = $value
            $labels += ("{0} <= {1}" -f $metric, (ConvertTo-InvariantText $value))
        }
        if ($null -ne $gate.min) {
            $value = [double]$gate.min
            $entry["Min"] = $value
            $labels += ("{0} >= {1}" -f $metric, (ConvertTo-InvariantText $value))
        }
        if ($labels.Count -eq 0) { continue }
        $entry["Label"] = ($labels -join ", ")
        $converted += $entry
    }
    return $converted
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

function Find-Match {
    param([string]$Text, [string]$Pattern)
    return [regex]::Match($Text, $Pattern, [Text.RegularExpressions.RegexOptions]::Multiline)
}

function Get-SuiteSummary {
    param([string]$Text)
    $match = Find-Match $Text 'Finished (\d+) tests? in ([0-9.]+)\s*([^\s.]+)'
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

function New-Validation {
    param(
        [bool]$Ok,
        [string]$Measured,
        [string]$Limit,
        [string]$Details = ""
    )
    return [pscustomobject]@{
        Ok       = $Ok
        Measured = $Measured
        Limit    = $Limit
        Details  = $Details
    }
}

function Find-JsonResult {
    param([string]$Text)
    foreach ($line in ($Text -split "`r?`n")) {
        $trimmed = $line.Trim()
        if (-not $trimmed.StartsWith('{"test":')) {
            continue
        }
        try {
            return ($trimmed | ConvertFrom-Json)
        } catch {
            return $null
        }
    }
    return $null
}

function Test-JsonOutput {
    param([string]$Out, [string]$Err, [hashtable]$Context)
    $result = Find-JsonResult $Out
    if ($null -eq $result) {
        return New-Validation -Ok $false -Measured "no json" -Limit "-" -Details "the app did not print a JSON result line"
    }

    $problems = @()
    $measured = @()
    foreach ($property in $result.metrics.PSObject.Properties) {
        $value = [double]$property.Value
        $measured += ("{0}={1:0.###}" -f $property.Name, $value)
    }
    if ($measured.Count -eq 0) {
        $measured += "ok"
    }

    $limitText = @()
    if ($Context.ContainsKey("Gates")) {
        foreach ($gate in $Context.Gates) {
            $enabled = $gate.ContainsKey("Min") -or ($gate.ContainsKey("Max") -and $null -ne $gate.Max)
            if ($enabled) {
                $limitText += $gate.Label
            }
        }
    }
    $wallOk = $true
    if ($Context.ContainsKey("MaxWallSeconds") -and [double]$Context.MaxWallSeconds -gt 0 -and $null -ne $Context.Seconds) {
        if ([double]$Context.Seconds -gt [double]$Context.MaxWallSeconds) {
            $problems += "wall $($Context.Seconds) s > $($Context.MaxWallSeconds) s"
            $wallOk = $false
        }
        $limitText += "wall <= $($Context.MaxWallSeconds) s"
    }
    if ($limitText.Count -eq 0) {
        $limitText += "report only"
    }

    $details = @()
    if ($null -ne $result.detail -and [string]$result.detail -ne "") {
        $details += [string]$result.detail
    }
    $details += $problems

    $ok = ([bool]$result.ok) -and $wallOk
    return New-Validation -Ok $ok -Measured ($measured -join ", ") -Limit ($limitText -join ", ") -Details ($details -join "; ")
}
