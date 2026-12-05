#Requires -Version 5.1
# ICS is parsed read-only. Calendar files are not written back. Fields that are not fully supported are recorded in gaps.

function Unescape-IcsText {
    param([string]$Text)
    if ($null -eq $Text) { return '' }
    $s = $Text.Replace('\\', "`0")
    $s = $s.Replace('\n', "`n").Replace('\N', "`n")
    $s = $s.Replace('\,', ',').Replace('\;', ';')
    $s = $s.Replace("`0", '\')
    return $s
}

function Get-IcsUnfoldedLines {
    param([string]$Text)
    $rawLines = $Text -split "`r`n|`n|`r"
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($line in $rawLines) {
        if ($line.Length -eq 0) {
            [void]$out.Add('')
            continue
        }
        $first = $line[0]
        if ($out.Count -gt 0 -and ($first -eq ' ' -or $first -eq "`t")) {
            $prevIndex = $out.Count - 1
            $out[$prevIndex] = $out[$prevIndex] + $line.Substring(1)
        } else {
            [void]$out.Add($line)
        }
    }
    return ,$out.ToArray()
}

function Parse-IcsPropertyLine {
    param([string]$Line)
    $colon = $Line.IndexOf(':')
    if ($colon -lt 0) { return $null }
    $left = $Line.Substring(0, $colon)
    $value = $Line.Substring($colon + 1)
    $parts = $left.Split(';')
    $name = $parts[0].ToUpperInvariant()
    $params = [ordered]@{}
    for ($i = 1; $i -lt $parts.Count; $i++) {
        $kv = $parts[$i]
        $eq = $kv.IndexOf('=')
        if ($eq -lt 0) {
            $params[$kv.ToUpperInvariant()] = $true
        } else {
            $pk = $kv.Substring(0, $eq).ToUpperInvariant()
            $pv = $kv.Substring($eq + 1)
            $params[$pk] = $pv
        }
    }
    return [ordered]@{ name = $name; params = $params; value = $value }
}

function Convert-IcsDurationToSeconds {
    param([string]$Duration)
    # Only common PnWnDnHnMnS / PTnH forms are supported. Full ISO durations beyond simple week arithmetic are not supported.
    if ([string]::IsNullOrWhiteSpace($Duration)) { return $null }
    $m = [regex]::Match($Duration, '^P(?:(\d+)W)?(?:(\d+)D)?(?:T(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?)?$')
    if (-not $m.Success) { return $null }
    $sec = 0
    if ($m.Groups[1].Success) { $sec += ([int]$m.Groups[1].Value) * 7 * 86400 }
    if ($m.Groups[2].Success) { $sec += ([int]$m.Groups[2].Value) * 86400 }
    if ($m.Groups[3].Success) { $sec += ([int]$m.Groups[3].Value) * 3600 }
    if ($m.Groups[4].Success) { $sec += ([int]$m.Groups[4].Value) * 60 }
    if ($m.Groups[5].Success) { $sec += [int]$m.Groups[5].Value }
    return $sec
}

function Convert-IcsDateTime {
    param(
        [string]$Value,
        $Params,
        [TimeZoneInfo]$ConfigTimeZone,
        [System.Collections.Generic.List[string]]$Gaps
    )
    $isDate = $false
    $valueParam = [string](Get-AgentProperty -Object $Params -Name 'VALUE' -Default '')
    if ($valueParam.ToUpperInvariant() -eq 'DATE') { $isDate = $true }
    $v = $Value.Trim()
    if ($v.Length -eq 8 -and $v -match '^\d{8}$') { $isDate = $true }

    $tzid = [string](Get-AgentProperty -Object $Params -Name 'TZID' -Default '')
    $tzGap = $null
    $tz = $null
    $isUtc = $false

    if ($isDate) {
        $d = [DateTime]::ParseExact($v.Substring(0, 8), 'yyyyMMdd', [System.Globalization.CultureInfo]::InvariantCulture)
        $local = [DateTime]::SpecifyKind($d, [DateTimeKind]::Unspecified)
        $useTz = $ConfigTimeZone
        if ($null -eq $useTz) { $useTz = [TimeZoneInfo]::Utc }
        $utc = [TimeZoneInfo]::ConvertTimeToUtc($local, $useTz)
        return [ordered]@{
            utc        = $utc
            all_day    = $true
            tzid       = $tzid
            tz_resolved= $(if ($null -ne $ConfigTimeZone) { $ConfigTimeZone.Id } else { 'UTC' })
            raw        = $Value
        }
    }

    if ($v.EndsWith('Z')) {
        $isUtc = $true
        $v = $v.Substring(0, $v.Length - 1)
        $tz = [TimeZoneInfo]::Utc
    }

    $fmt = $null
    if ($v.Length -eq 15 -and $v[8] -eq 'T') { $fmt = 'yyyyMMddTHHmmss' }
    elseif ($v.Length -eq 13 -and $v[8] -eq 'T') { $fmt = 'yyyyMMddTHHmm' }
    elseif ($v.Length -eq 11 -and $v[8] -eq 'T') { $fmt = 'yyyyMMddTHH' }

    if ($null -eq $fmt) {
        [void]$Gaps.Add(('Could not parse date-time: {0}' -f $Value))
        return $null
    }

    $parsed = [DateTime]::ParseExact($v, $fmt, [System.Globalization.CultureInfo]::InvariantCulture)
    $unspec = [DateTime]::SpecifyKind($parsed, [DateTimeKind]::Unspecified)

    if ($isUtc) {
        $utc = [DateTime]::SpecifyKind($parsed, [DateTimeKind]::Utc)
        return [ordered]@{ utc = $utc; all_day = $false; tzid = 'UTC'; tz_resolved = 'UTC'; raw = $Value }
    }

    if (-not [string]::IsNullOrWhiteSpace($tzid)) {
        $tz = Get-AgentTimeZone -Id $tzid
        if ($null -eq $tz) {
            $tzGap = ('Time zone was not resolved for TZID={0}. Interpreted in the configured time zone (may be inaccurate).' -f $tzid)
            [void]$Gaps.Add($tzGap)
            $tz = $ConfigTimeZone
        }
    } else {
        $tz = $ConfigTimeZone
        [void]$Gaps.Add('Floating time (no TZID or Z). Interpreted in the configured time zone.')
    }
    if ($null -eq $tz) { $tz = [TimeZoneInfo]::Utc }
    $utc2 = [TimeZoneInfo]::ConvertTimeToUtc($unspec, $tz)
    return [ordered]@{
        utc         = $utc2
        all_day     = $false
        tzid        = $tzid
        tz_resolved = $tz.Id
        raw         = $Value
    }
}

function Convert-IcsEventToRecord {
    param($Props, [string]$SourceFile, [TimeZoneInfo]$ConfigTimeZone)
    $gaps = New-Object System.Collections.Generic.List[string]
    $uid = [string](Get-AgentProperty -Object $Props -Name 'UID' -Default '')
    $summaryProp = Get-AgentProperty -Object $Props -Name 'SUMMARY' -Default $null
    $summary = ''
    if ($null -ne $summaryProp) {
        if ($summaryProp -is [System.Collections.IDictionary] -or ($summaryProp.PSObject.Properties['value'])) {
            $summary = Unescape-IcsText -Text ([string](Get-AgentProperty -Object $summaryProp -Name 'value' -Default ''))
        } else {
            $summary = Unescape-IcsText -Text ([string]$summaryProp)
        }
    }

    function Get-Prop {
        param($Name)
        return (Get-AgentProperty -Object $Props -Name $Name -Default $null)
    }

    $startProp = Get-Prop 'DTSTART'
    $endProp = Get-Prop 'DTEND'
    $durProp = Get-Prop 'DURATION'
    $rrule = Get-Prop 'RRULE'
    $recId = Get-Prop 'RECURRENCE-ID'
    $rdate = Get-Prop 'RDATE'
    $exdate = Get-Prop 'EXDATE'

    if ($null -eq $startProp) {
        [void]$gaps.Add('Missing DTSTART. Event skipped.')
        return $null
    }

    $startVal = [string](Get-AgentProperty -Object $startProp -Name 'value' -Default '')
    $startParams = Get-AgentProperty -Object $startProp -Name 'params' -Default @{}
    $start = Convert-IcsDateTime -Value $startVal -Params $startParams -ConfigTimeZone $ConfigTimeZone -Gaps $gaps
    if ($null -eq $start) { return $null }

    $end = $null
    if ($null -ne $endProp) {
        $endVal = [string](Get-AgentProperty -Object $endProp -Name 'value' -Default '')
        $endParams = Get-AgentProperty -Object $endProp -Name 'params' -Default @{}
        $end = Convert-IcsDateTime -Value $endVal -Params $endParams -ConfigTimeZone $ConfigTimeZone -Gaps $gaps
    } elseif ($null -ne $durProp) {
        $durVal = [string](Get-AgentProperty -Object $durProp -Name 'value' -Default '')
        $sec = Convert-IcsDurationToSeconds -Duration $durVal
        if ($null -eq $sec) {
            [void]$gaps.Add(('Could not parse DURATION={0}' -f $durVal))
        } else {
            $end = [ordered]@{
                utc         = $start.utc.AddSeconds($sec)
                all_day     = $start.all_day
                tzid        = $start.tzid
                tz_resolved = $start.tz_resolved
                raw         = $durVal
            }
        }
    }

    if ($null -eq $end) {
        if ($start.all_day) {
            $end = [ordered]@{ utc = $start.utc.AddDays(1); all_day = $true; tzid = $start.tzid; tz_resolved = $start.tz_resolved; raw = 'implied+1day' }
        } else {
            $end = [ordered]@{ utc = $start.utc; all_day = $false; tzid = $start.tzid; tz_resolved = $start.tz_resolved; raw = 'implied=start' }
            [void]$gaps.Add('Missing DTEND and DURATION. End time recorded as the start time.')
        }
    }

    if ($null -ne $rrule) {
        [void]$gaps.Add('RRULE was not expanded: only the DTSTART instance is kept, and repeats are not generated.')
    }
    if ($null -ne $rdate) { [void]$gaps.Add('RDATE was not expanded') }
    if ($null -ne $exdate) { [void]$gaps.Add('EXDATE was not applied') }
    if ($null -ne $recId) { [void]$gaps.Add('RECURRENCE-ID was not expanded as a series exception') }
    if ($Props.Contains('VTIMEZONE_PRESENT') -and [bool]$Props['VTIMEZONE_PRESENT']) {
        [void]$gaps.Add('File contains VTIMEZONE, but v1 does not parse its offset rules and only maps TZID.')
    }

    $crossDay = $false
    if ($null -ne $ConfigTimeZone) {
        $ls = [TimeZoneInfo]::ConvertTimeFromUtc($start.utc, $ConfigTimeZone)
        $le = [TimeZoneInfo]::ConvertTimeFromUtc($end.utc, $ConfigTimeZone)
        if ($start.all_day) {
            # An all-day DTEND is usually an exclusive end
            if ($le.Date -gt $ls.Date.AddDays(1)) { $crossDay = $true }
        } else {
            if ($le.Date -ne $ls.Date) { $crossDay = $true }
        }
    }

    $payload = [ordered]@{
        uid          = $uid
        summary      = $summary
        all_day      = [bool]$start.all_day
        cross_day    = $crossDay
        tzid         = $start.tzid
        tz_resolved  = $start.tz_resolved
        source_file  = [System.IO.Path]::GetFileName($SourceFile)
        gaps         = @($gaps.ToArray())
        description_ingested = $false
    }

    $hashSrc = ('calendar_ics|{0}|{1}|{2}|{3}' -f $uid, $start.utc.ToString('o'), $end.utc.ToString('o'), $summary)
    $evt = [ordered]@{
        event_id        = (New-AgentId -Prefix 'ev_')
        source          = 'calendar_ics'
        ts_start_utc    = $start.utc.ToString('yyyy-MM-ddTHH:mm:ss.fffZ', [System.Globalization.CultureInfo]::InvariantCulture)
        ts_end_utc      = $end.utc.ToString('yyyy-MM-ddTHH:mm:ss.fffZ', [System.Globalization.CultureInfo]::InvariantCulture)
        ingested_at_utc = (Get-AgentUtcNowString)
        payload         = $payload
        content_hash    = (Get-AgentSha256 -Text $hashSrc)
        confidence      = 1.0
        is_deleted      = $false
        epoch           = [int](Get-AgentProperty -Object (Read-AgentState) -Name 'epoch' -Default 1)
    }
    return $evt
}

function Import-IcsFile {
    param([string]$Path)
    $text = [System.IO.File]::ReadAllText($Path, (Get-AgentUtf8))
    $lines = Get-IcsUnfoldedLines -Text $text
    $events = New-Object System.Collections.Generic.List[object]
    $inEvent = $false
    $vtimezoneSeen = $false
    $props = $null
    foreach ($line in $lines) {
        if ($line.ToUpperInvariant() -eq 'BEGIN:VTIMEZONE') { $vtimezoneSeen = $true }
        if ($line.ToUpperInvariant() -eq 'BEGIN:VEVENT') {
            $inEvent = $true
            $props = [ordered]@{}
            if ($vtimezoneSeen) { $props['VTIMEZONE_PRESENT'] = $true }
            continue
        }
        if ($line.ToUpperInvariant() -eq 'END:VEVENT') {
            if ($inEvent -and $null -ne $props) {
                $rec = Convert-IcsEventToRecord -Props $props -SourceFile $Path -ConfigTimeZone $script:AgentTimeZone
                if ($null -ne $rec) { [void]$events.Add($rec) }
            }
            $inEvent = $false
            $props = $null
            continue
        }
        if (-not $inEvent) { continue }
        $p = Parse-IcsPropertyLine -Line $line
        if ($null -eq $p) { continue }
        # For a repeated property name, keep only the first occurrence (simplified)
        if (-not $props.Contains($p.name)) {
            $props[$p.name] = $p
        }
    }
    return ,$events.ToArray()
}

function Import-IcsDirectory {
    param([string]$Dir)
    $imported = New-Object System.Collections.Generic.List[object]
    $skipped = New-Object System.Collections.Generic.List[object]
    if ([string]::IsNullOrWhiteSpace($Dir) -or -not (Test-Path -LiteralPath $Dir)) {
        return [ordered]@{ imported = @(); skipped = @(); message = 'ICS directory does not exist or is not configured. The schedule is treated as unknown.' }
    }
    if (Test-AgentIsReparsePoint -PathText $Dir) {
        return [ordered]@{ imported = @(); skipped = @(); message = 'ICS directory is a reparse point or symbolic link. Skipped.' }
    }
    $files = [System.IO.Directory]::GetFiles($Dir)
    foreach ($f in $files) {
        if (Test-AgentIsReparsePoint -PathText $f) { [void]$skipped.Add($f); continue }
        $ext = [System.IO.Path]::GetExtension($f)
        if (-not [string]::Equals($ext, '.ics', [System.StringComparison]::OrdinalIgnoreCase)) { continue }
        # ICS comes from a read-only directory the user placed files in. Reading is allowed, and the file does not have to be on the file whitelist.
        if (Test-AgentIsSecretPath -PathText $f) { [void]$skipped.Add($f); continue }
        try {
            $evts = Import-IcsFile -Path $f
            foreach ($e in @($evts)) {
                $saved = Add-AgentEvent -Event $e
                [void]$imported.Add($saved)
            }
        } catch {
            [void]$skipped.Add(($f + ' err=' + $_.Exception.Message))
        }
    }
    return [ordered]@{ imported = @($imported.ToArray()); skipped = @($skipped.ToArray()); message = $null }
}

