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

$script:studioLockSuffixLimit = 96

function Get-StudioLockName {
    param([string]$Name)
    $suffix = ([string]$Name).ToLowerInvariant() -replace '[^a-z0-9_-]', '_'
    if ($suffix.Length -eq 0) {
        $suffix = "unnamed"
    }
    if ($suffix.Length -gt $script:studioLockSuffixLimit) {
        $sha = [Security.Cryptography.SHA256]::Create()
        try {
            $bytes = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes([string]$Name))
        }
        finally {
            $sha.Dispose()
        }
        $hex = [BitConverter]::ToString($bytes).Replace("-", "").ToLowerInvariant()
        $suffix = $suffix.Substring(0, 48) + "-" + $hex.Substring(0, 32)
    }
    return "Global\CapOdin-$suffix"
}

function Enter-StudioLock {
    param(
        [string]$Name,
        [int]$WaitSeconds = 0
    )
    $mutexName = Get-StudioLockName -Name $Name
    try {
        $mutex = New-Object System.Threading.Mutex($false, $mutexName)
    }
    catch {
        Write-Host "could not create the studio lock '$mutexName': $($_.Exception.Message)" -ForegroundColor Red
        return $null
    }
    try {
        if ($WaitSeconds -gt 0) {
            $acquired = $mutex.WaitOne([TimeSpan]::FromSeconds($WaitSeconds))
        }
        else {
            $acquired = $mutex.WaitOne(0)
        }
    }
    catch [System.Threading.AbandonedMutexException] {
        $acquired = $true
    }
    catch {
        Write-Host "could not acquire the studio lock '$mutexName': $($_.Exception.Message)" -ForegroundColor Red
        $mutex.Dispose()
        return $null
    }
    if (-not $acquired) {
        $mutex.Dispose()
        Write-Host "the studio lock '$mutexName' is held by another process" -ForegroundColor Yellow
        return $null
    }
    return [pscustomobject]@{
        Name  = $mutexName
        Mutex = $mutex
    }
}

function Exit-StudioLock {
    param($Lock)
    if ($null -eq $Lock) {
        return
    }
    $mutex = $Lock
    if ($Lock -isnot [System.Threading.Mutex]) {
        $mutex = $Lock.Mutex
    }
    if ($null -eq $mutex) {
        return
    }
    try {
        $mutex.ReleaseMutex()
    }
    catch {
        Write-Host "could not release the studio lock: $($_.Exception.Message)" -ForegroundColor Yellow
    }
    finally {
        $mutex.Dispose()
    }
}
