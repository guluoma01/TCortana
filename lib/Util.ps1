#Requires -Version 5.1
# Shared helpers: JSON encode and decode, path joining, time, and hashes. Compatible with Windows PowerShell 5.1.

function Join-AgentPath {
    param([Parameter(Mandatory=$true)][string[]]$Parts)
    if ($null -eq $Parts -or $Parts.Count -eq 0) {
        throw 'Join-AgentPath needs at least one path segment'
    }
    $acc = $Parts[0]
    for ($i = 1; $i -lt $Parts.Count; $i++) {
        $acc = Join-Path $acc $Parts[$i]
    }
    return $acc
}

function Get-AgentUtf8 {
    param([switch]$Bom)
    if ($Bom) {
        return New-Object System.Text.UTF8Encoding $true
    }
    return New-Object System.Text.UTF8Encoding $false
}

function Escape-AgentJsonString {
    param([AllowNull()][string]$Text)
    if ($null -eq $Text) { return '' }
    $sb = New-Object System.Text.StringBuilder
    foreach ($ch in $Text.ToCharArray()) {
        $code = [int]$ch
        switch ($ch) {
            '"' { [void]$sb.Append('\"') }
            '\' { [void]$sb.Append('\\') }
            "`b" { [void]$sb.Append('\b') }
            "`f" { [void]$sb.Append('\f') }
            "`n" { [void]$sb.Append('\n') }
            "`r" { [void]$sb.Append('\r') }
            "`t" { [void]$sb.Append('\t') }
            default {
                if ($code -lt 0x20) {
                    [void]$sb.AppendFormat('\u{0:x4}', $code)
                } else {
                    [void]$sb.Append($ch)
                }
            }
        }
    }
    return $sb.ToString()
}

function ConvertTo-AgentJson {
    param($Value, [int]$Depth = 0)
    if ($Depth -gt 30) { throw 'JSON nesting is too deep' }
    if ($null -eq $Value) { return 'null' }

    if ($Value -is [bool]) {
        if ($Value) { return 'true' } else { return 'false' }
    }

    if ($Value -is [byte] -or $Value -is [int16] -or $Value -is [uint16] -or $Value -is [int] -or $Value -is [long] -or $Value -is [uint32] -or $Value -is [uint64] -or $Value -is [decimal] -or $Value -is [double] -or $Value -is [float] -or $Value -is [int64]) {
        return $Value.ToString([System.Globalization.CultureInfo]::InvariantCulture)
    }

    if ($Value -is [string]) {
        return ('"{0}"' -f (Escape-AgentJsonString $Value))
    }

    if ($Value -is [datetime]) {
        return ('"{0}"' -f $Value.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.fffZ', [System.Globalization.CultureInfo]::InvariantCulture))
    }

    if ($Value -is [System.Collections.IDictionary]) {
        $parts = New-Object System.Collections.Generic.List[string]
        foreach ($key in $Value.Keys) {
            $k = [string]$key
            $parts.Add(('"{0}":{1}' -f (Escape-AgentJsonString $k), (ConvertTo-AgentJson -Value $Value[$key] -Depth ($Depth + 1))))
        }
        return ('{{{0}}}' -f ($parts -join ','))
    }

    $isPsCustom = $false
    if ($Value -is [psobject]) {
        if ($Value.PSObject.TypeNames -contains 'System.Management.Automation.PSCustomObject') {
            $isPsCustom = $true
        }
    }
    if ($isPsCustom) {
        $parts = New-Object System.Collections.Generic.List[string]
        foreach ($p in $Value.PSObject.Properties) {
            if ($p.MemberType -eq 'NoteProperty') {
                $parts.Add(('"{0}":{1}' -f (Escape-AgentJsonString $p.Name), (ConvertTo-AgentJson -Value $p.Value -Depth ($Depth + 1))))
            }
        }
        return ('{{{0}}}' -f ($parts -join ','))
    }

    if ($Value -is [System.Collections.IEnumerable]) {
        $items = New-Object System.Collections.Generic.List[string]
        foreach ($item in $Value) {
            $items.Add((ConvertTo-AgentJson -Value $item -Depth ($Depth + 1)))
        }
        return ('[{0}]' -f ($items -join ','))
    }

    return ('"{0}"' -f (Escape-AgentJsonString ([string]$Value)))
}

function ConvertFrom-AgentJson {
    param([AllowNull()][string]$Text)
    if ($null -eq $Text -or $Text.Trim().Length -eq 0) {
        return $null
    }
    return (ConvertFrom-Json -InputObject $Text)
}

function Get-AgentUtcNowString {
    return [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ', [System.Globalization.CultureInfo]::InvariantCulture)
}

function ConvertTo-AgentDateTimeUtc {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    $t = $Text.Trim()
    $styles = [System.Globalization.DateTimeStyles]::AdjustToUniversal -bor [System.Globalization.DateTimeStyles]::AssumeUniversal
    $dt = [datetime]::MinValue
    $formats = @(
        'yyyy-MM-ddTHH:mm:ss.fffZ',
        'yyyy-MM-ddTHH:mm:ssZ',
        'yyyy-MM-ddTHH:mm:ss.fffffffZ',
        'yyyy-MM-ddTHH:mm:ss'
    )
    foreach ($fmt in $formats) {
        $ok = [DateTime]::TryParseExact($t, $fmt, [System.Globalization.CultureInfo]::InvariantCulture, $styles, [ref]$dt)
        if ($ok) {
            return [DateTime]::SpecifyKind($dt, [DateTimeKind]::Utc)
        }
    }
    $ok2 = [DateTime]::TryParse($t, [System.Globalization.CultureInfo]::InvariantCulture, $styles, [ref]$dt)
    if ($ok2) {
        return [DateTime]::SpecifyKind($dt.ToUniversalTime(), [DateTimeKind]::Utc)
    }
    return $null
}

function Get-AgentTimeZone {
    param([string]$Id)
    if ([string]::IsNullOrWhiteSpace($Id)) {
        $Id = 'Asia/Shanghai'
    }
    $candidates = New-Object System.Collections.Generic.List[string]
    [void]$candidates.Add($Id)
    $map = @{
        'Asia/Shanghai'      = 'China Standard Time'
        'Asia/Chongqing'     = 'China Standard Time'
        'Asia/Harbin'        = 'China Standard Time'
        'Asia/Hong_Kong'     = 'China Standard Time'
        'Asia/Taipei'        = 'Taipei Standard Time'
        'Asia/Tokyo'         = 'Tokyo Standard Time'
        'Asia/Singapore'     = 'Singapore Standard Time'
        'UTC'                = 'UTC'
        'Etc/UTC'            = 'UTC'
        'Europe/London'      = 'GMT Standard Time'
        'Europe/Paris'       = 'Romance Standard Time'
        'Europe/Berlin'      = 'W. Europe Standard Time'
        'America/New_York'   = 'Eastern Standard Time'
        'America/Los_Angeles'= 'Pacific Standard Time'
        'Australia/Sydney'   = 'AUS Eastern Standard Time'
    }
    if ($map.ContainsKey($Id)) {
        [void]$candidates.Add($map[$Id])
    }
    # Reverse lookup: if a Windows time-zone name was passed in, also try common IANA ids
    foreach ($k in $map.Keys) {
        if ($map[$k] -eq $Id) {
            [void]$candidates.Add($k)
        }
    }
    foreach ($cand in $candidates) {
        try {
            return [TimeZoneInfo]::FindSystemTimeZoneById($cand)
        } catch {
            continue
        }
    }
    return $null
}

function Convert-AgentUtcToLocal {
    param([string]$UtcText, [TimeZoneInfo]$TimeZone)
    $utc = ConvertTo-AgentDateTimeUtc -Text $UtcText
    if ($null -eq $utc) { return $null }
    if ($null -eq $TimeZone) {
        return $utc
    }
    return [TimeZoneInfo]::ConvertTimeFromUtc($utc, $TimeZone)
}

function Get-AgentLocalDateStartUtc {
    param([string]$LocalDate, [TimeZoneInfo]$TimeZone)
    $d = [DateTime]::ParseExact($LocalDate, 'yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture)
    $local = [DateTime]::SpecifyKind($d, [DateTimeKind]::Unspecified)
    if ($null -eq $TimeZone) {
        return [DateTime]::SpecifyKind($local, [DateTimeKind]::Utc)
    }
    return [TimeZoneInfo]::ConvertTimeToUtc($local, $TimeZone)
}

function New-AgentId {
    param([Parameter(Mandatory=$true)][string]$Prefix)
    $g = [guid]::NewGuid().ToString('N').Substring(0, 12)
    $t = [DateTime]::UtcNow.ToString('yyyyMMddHHmmss', [System.Globalization.CultureInfo]::InvariantCulture)
    return ('{0}{1}_{2}' -f $Prefix, $t, $g)
}

function Get-AgentSha256 {
    param([Parameter(Mandatory=$true)][string]$Text)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($Text)
        $hash = $sha.ComputeHash($bytes)
        return ([BitConverter]::ToString($hash)).Replace('-', '').ToLowerInvariant()
    } finally {
        $sha.Dispose()
    }
}

function Test-AgentIsWindows {
    if ($null -ne $env:OS -and $env:OS -eq 'Windows_NT') { return $true }
    try {
        if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) { return $true }
    } catch { }
    return $false
}

function Write-AgentHost {
    param([string]$Message, [string]$Level = 'INFO')
    $prefix = ('[{0}]' -f $Level)
    Write-Host ($prefix + ' ' + $Message)
}

function ConvertTo-AgentScoreArray {
    param($Scores)
    $list = New-Object System.Collections.Generic.List[int]
    if ($null -eq $Scores) { return @() }
    $tokens = New-Object System.Collections.Generic.List[string]
    if ($Scores -is [string]) {
        $s = $Scores.Trim()
        if ($s.StartsWith('@(') -and $s.EndsWith(')')) {
            $s = $s.Substring(2, $s.Length - 3)
        }
        $parts = $s.Split(@([char]',', [char]';', [char]' '), [System.StringSplitOptions]::RemoveEmptyEntries)
        foreach ($p in $parts) { [void]$tokens.Add($p.Trim()) }
    } elseif ($Scores -is [System.Array]) {
        foreach ($p in $Scores) { [void]$tokens.Add(([string]$p).Trim()) }
    } else {
        [void]$tokens.Add(([string]$Scores).Trim())
    }
    foreach ($tok in $tokens) {
        if ($tok.Length -eq 0) { continue }
        $n = 0
        $ok = [int]::TryParse($tok, [ref]$n)
        if (-not $ok) { throw ('Could not parse score: {0}' -f $tok) }
        [void]$list.Add($n)
    }
    return ,$list.ToArray()
}

function Get-AgentProperty {
    param($Object, [string]$Name, $Default = $null)
    if ($null -eq $Object) { return $Default }
    if ($Object -is [System.Collections.IDictionary]) {
        if ($Object.Contains($Name)) { return $Object[$Name] }
        return $Default
    }
    $p = $Object.PSObject.Properties[$Name]
    if ($null -eq $p) { return $Default }
    return $p.Value
}

function ConvertTo-AgentHashtable {
    param($Object)
    $h = [ordered]@{}
    if ($null -eq $Object) { return $h }
    if ($Object -is [System.Collections.IDictionary]) {
        foreach ($k in $Object.Keys) { $h[[string]$k] = $Object[$k] }
        return $h
    }
    foreach ($p in $Object.PSObject.Properties) {
        if ($p.MemberType -eq 'NoteProperty') {
            $h[$p.Name] = $p.Value
        }
    }
    return $h
}

