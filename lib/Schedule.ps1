#Requires -Version 5.1
# Parses DeepSeek idle windows, and checks consent before file body text leaves the machine.
# This module does not make network requests, does not read or write API keys, and does not enable the adapter.
# An idle window is a half-open interval [start, end). The default time zone is Asia/Shanghai.
# If the adapter is enabled later, only deepseek-flash is allowed inside the window. Pro is not allowed.
# When file_content_local_only_during_month is true, document, journal, note, and image body text must not leave this machine.

function Parse-AgentClockMinutes {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    $t = $Text.Trim()
    $m = [regex]::Match($t, '^(\d{1,2}):(\d{2})(?::\d{2})?$')
    if (-not $m.Success) { return $null }
    $hh = [int]$m.Groups[1].Value
    $mm = [int]$m.Groups[2].Value
    if ($hh -lt 0 -or $hh -gt 23) { return $null }
    if ($mm -lt 0 -or $mm -gt 59) { return $null }
    return (($hh * 60) + $mm)
}

function ConvertTo-AgentClockWindow {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    $t = $Text.Trim()
    $m = [regex]::Match($t, '^(\d{1,2}:\d{2}(?::\d{2})?)\s*[-–—]\s*(\d{1,2}:\d{2}(?::\d{2})?)$')
    if (-not $m.Success) { return $null }
    $a = Parse-AgentClockMinutes -Text $m.Groups[1].Value
    $b = Parse-AgentClockMinutes -Text $m.Groups[2].Value
    if ($null -eq $a -or $null -eq $b) { return $null }
    $ah = [int][math]::Floor($a / 60)
    $am = [int]($a % 60)
    $bh = [int][math]::Floor($b / 60)
    $bm = [int]($b % 60)
    $label = ('{0:d2}:{1:d2}-{2:d2}:{3:d2}' -f $ah, $am, $bh, $bm)
    return [ordered]@{
        start_minutes   = [int]$a
        end_minutes     = [int]$b
        label           = $label
        inclusive_start = $true
        exclusive_end   = $true
    }
}

function Get-AgentScheduleObject {
    return (Get-AgentProperty -Object $script:AgentConfig -Name 'schedule' -Default $null)
}

function Get-AgentDeepSeekCallWindows {
    param($Schedule)
    if ($null -eq $Schedule) { $Schedule = Get-AgentScheduleObject }
    $list = New-Object System.Collections.Generic.List[object]
    $seen = @{}
    $rawList = New-Object System.Collections.Generic.List[string]
    $arr = Get-AgentProperty -Object $Schedule -Name 'deepseek_call_windows' -Default $null
    if ($null -ne $arr) {
        foreach ($x in @($arr)) {
            $s = [string]$x
            if (-not [string]::IsNullOrWhiteSpace($s)) { [void]$rawList.Add($s) }
        }
    }
    $legacy = Get-AgentProperty -Object $Schedule -Name 'deepseek_call_window' -Default $null
    if ($rawList.Count -eq 0 -and $null -ne $legacy) {
        if ($legacy -is [System.Array]) {
            foreach ($x in @($legacy)) {
                $s = [string]$x
                if (-not [string]::IsNullOrWhiteSpace($s)) { [void]$rawList.Add($s) }
            }
        } else {
            $s = [string]$legacy
            if (-not [string]::IsNullOrWhiteSpace($s)) { [void]$rawList.Add($s) }
        }
    } elseif ($rawList.Count -gt 0 -and $null -ne $legacy -and -not ($legacy -is [System.Array])) {
        # Prefer the array. If the legacy field contains a window that is not in the array, include that window too.
        $s = [string]$legacy
        if (-not [string]::IsNullOrWhiteSpace($s)) { [void]$rawList.Add($s) }
    }
    foreach ($item in $rawList) {
        $parts = $item.Split(@([char]',', [char]';'), [System.StringSplitOptions]::RemoveEmptyEntries)
        foreach ($p in $parts) {
            $w = ConvertTo-AgentClockWindow -Text $p
            if ($null -eq $w) { continue }
            $lab = [string]$w['label']
            if ($seen.ContainsKey($lab)) { continue }
            $seen[$lab] = $true
            [void]$list.Add($w)
        }
    }
    return ,$list.ToArray()
}

function Test-AgentMinutesInCallWindow {
    param([int]$Minutes, $Window)
    if ($null -eq $Window) { return $false }
    if ($Minutes -lt 0 -or $Minutes -gt 1439) { return $false }
    $a = [int](Get-AgentProperty -Object $Window -Name 'start_minutes' -Default -1)
    $b = [int](Get-AgentProperty -Object $Window -Name 'end_minutes' -Default -1)
    if ($a -lt 0 -or $b -lt 0) { return $false }
    # Crosses midnight: [a, 1440) ∪ [0, b)
    if ($b -le $a) {
        return (($Minutes -ge $a) -or ($Minutes -lt $b))
    }
    return (($Minutes -ge $a) -and ($Minutes -lt $b))
}

function ConvertTo-AgentMinutesFromTime {
    param($LocalTime)
    if ($null -eq $LocalTime) { return $null }
    if ($LocalTime -is [datetime]) {
        return (($LocalTime.Hour * 60) + $LocalTime.Minute)
    }
    $s = [string]$LocalTime
    $mins = Parse-AgentClockMinutes -Text $s
    if ($null -ne $mins) { return [int]$mins }
    return $null
}

function Get-AgentScheduleTimeZone {
    param($Schedule)
    if ($null -eq $Schedule) { $Schedule = Get-AgentScheduleObject }
    $tzId = [string](Get-AgentProperty -Object $Schedule -Name 'timezone' -Default '')
    if ([string]::IsNullOrWhiteSpace($tzId)) {
        $tzId = [string](Get-AgentProperty -Object $script:AgentConfig -Name 'timezone' -Default 'Asia/Shanghai')
    }
    if ([string]::IsNullOrWhiteSpace($tzId)) { $tzId = 'Asia/Shanghai' }
    return (Get-AgentTimeZone -Id $tzId)
}

function Test-AgentDeepSeekWeekendUnrestricted {
    param($Schedule)
    if ($null -eq $Schedule) { $Schedule = Get-AgentScheduleObject }
    return [bool](Get-AgentProperty -Object $Schedule -Name 'deepseek_weekend_unrestricted' -Default $false)
}

function Test-AgentIsWeekendInScheduleTimeZone {
    param($LocalTime, $Schedule)
    if ($null -eq $Schedule) { $Schedule = Get-AgentScheduleObject }
    $dt = $null
    if ($LocalTime -is [datetime]) {
        $dt = [datetime]$LocalTime
    } else {
        $tz = Get-AgentScheduleTimeZone -Schedule $Schedule
        if ($null -ne $tz) {
            $dt = [TimeZoneInfo]::ConvertTimeFromUtc([DateTime]::UtcNow, $tz)
        } else {
            $dt = [TimeZoneInfo]::ConvertTimeFromUtc([DateTime]::UtcNow, [TimeZoneInfo]::Local)
        }
    }
    $dow = $dt.DayOfWeek
    return ($dow -eq [DayOfWeek]::Saturday -or $dow -eq [DayOfWeek]::Sunday)
}
function Test-AgentInDeepSeekCallWindow {
    param($LocalTime, $Schedule)
    if ($null -eq $Schedule) { $Schedule = Get-AgentScheduleObject }
    if ($null -eq $LocalTime) {
        $tz = Get-AgentScheduleTimeZone -Schedule $Schedule
        if ($null -ne $tz) {
            $LocalTime = [TimeZoneInfo]::ConvertTimeFromUtc([DateTime]::UtcNow, $tz)
        } else {
            $LocalTime = [DateTime]::UtcNow
        }
    }
    if ((Test-AgentDeepSeekWeekendUnrestricted -Schedule $Schedule) -and (Test-AgentIsWeekendInScheduleTimeZone -LocalTime $LocalTime -Schedule $Schedule)) {
        return $true
    }
    $windows = Get-AgentDeepSeekCallWindows -Schedule $Schedule
    if (@($windows).Count -eq 0) { return $false }
    $mins = ConvertTo-AgentMinutesFromTime -LocalTime $LocalTime
    if ($null -eq $mins) { return $false }
    foreach ($w in @($windows)) {
        if (Test-AgentMinutesInCallWindow -Minutes ([int]$mins) -Window $w) { return $true }
    }
    return $false
}

function Get-AgentMatchedDeepSeekCallWindow {
    param($LocalTime, $Schedule)
    if ($null -eq $Schedule) { $Schedule = Get-AgentScheduleObject }
    if ($null -eq $LocalTime) {
        $tz = Get-AgentScheduleTimeZone -Schedule $Schedule
        if ($null -ne $tz) {
            $LocalTime = [TimeZoneInfo]::ConvertTimeFromUtc([DateTime]::UtcNow, $tz)
        } else {
            $LocalTime = [DateTime]::UtcNow
        }
    }
    if ((Test-AgentDeepSeekWeekendUnrestricted -Schedule $Schedule) -and (Test-AgentIsWeekendInScheduleTimeZone -LocalTime $LocalTime -Schedule $Schedule)) {
        return [ordered]@{
            label         = 'weekend-all-day'
            start_minutes = 0
            end_minutes   = 0
            all_day       = $true
        }
    }
    $windows = Get-AgentDeepSeekCallWindows -Schedule $Schedule
    $mins = ConvertTo-AgentMinutesFromTime -LocalTime $LocalTime
    if ($null -eq $mins) { return $null }
    foreach ($w in @($windows)) {
        if (Test-AgentMinutesInCallWindow -Minutes ([int]$mins) -Window $w) { return $w }
    }
    return $null
}

function Get-AgentDeepSeekIdleWindowModel {
    param($Schedule)
    if ($null -eq $Schedule) { $Schedule = Get-AgentScheduleObject }
    $named = [string](Get-AgentProperty -Object $Schedule -Name 'deepseek_window_model' -Default 'deepseek-flash')
    if ([string]::IsNullOrWhiteSpace($named)) { $named = 'deepseek-flash' }
    # Pro is forbidden in the idle window. A wrong config is forced back to Flash.
    if ($named -match '(?i)pro') {
        return 'deepseek-flash'
    }
    return 'deepseek-flash'
}

function Get-AgentPrivacyObject {
    $cfg = $script:AgentConfig
    $p = Get-AgentProperty -Object $cfg -Name 'privacy' -Default $null
    if ($null -ne $p) { return $p }
    return $cfg
}

function Test-AgentHasContentApiConsent {
    param([string]$Kind)
    $priv = Get-AgentPrivacyObject
    $key = $null
    switch -Regex ($Kind) {
        '^(?i)document|docx|xlsx|txt|file$' { $key = 'document_content_api_consent' }
        '^(?i)image|img|picture$' { $key = 'image_content_api_consent' }
        '^(?i)journal|personal_journal$' { $key = 'personal_journal_api_consent' }
        '^(?i)work_notes|worknotes|notes$' { $key = 'work_notes_api_consent' }
        default { return $false }
    }
    $fromPriv = [bool](Get-AgentProperty -Object $priv -Name $key -Default $false)
    if ($fromPriv) { return $true }
    # Also check the top-level key, so a setting written outside privacy is not missed (the default is still false).
    return [bool](Get-AgentProperty -Object $script:AgentConfig -Name $key -Default $false)
}

function Test-AgentFileContentLocalOnlyDuringMonth {
    $sch = Get-AgentScheduleObject
    return [bool](Get-AgentProperty -Object $sch -Name 'file_content_local_only_during_month' -Default $true)
}

function Test-AgentMaySendContentOffMachine {
    param([string]$Kind)
    # Document, journal, note, and image body text is always forbidden when the calendar month is local-only, the matching consent is absent, or the adapter is off.
    # This stage does not upload anything. This function is for later call sites and for self-tests.
    $model = Get-AgentProperty -Object $script:AgentConfig -Name 'model' -Default $null
    $enabled = [bool](Get-AgentProperty -Object $model -Name 'enabled' -Default $false)
    if (-not $enabled) { return $false }
    $fileKinds = @('document', 'docx', 'xlsx', 'txt', 'file', 'image', 'img', 'picture', 'journal', 'personal_journal', 'work_notes', 'worknotes', 'notes')
    $isFile = $false
    $k = [string]$Kind
    foreach ($x in $fileKinds) {
        if ([string]::Equals($k, $x, [System.StringComparison]::OrdinalIgnoreCase)) { $isFile = $true; break }
    }
    if ($isFile) {
        if (Test-AgentFileContentLocalOnlyDuringMonth) { return $false }
        if (-not (Test-AgentHasContentApiConsent -Kind $Kind)) { return $false }
        return $false
    }
    return $false
}

function Test-AgentMayAttemptDeepSeekFlashCall {
    param($LocalTime, $Schedule)
    # Means only this: if the adapter is already enabled, whether this moment falls in an allowed Flash idle window.
    # Does not send a request. Even when this returns true, document, journal, note, and image body text must not be attached.
    $model = Get-AgentProperty -Object $script:AgentConfig -Name 'model' -Default $null
    $enabled = [bool](Get-AgentProperty -Object $model -Name 'enabled' -Default $false)
    if (-not $enabled) { return $false }
    if (-not (Test-AgentInDeepSeekCallWindow -LocalTime $LocalTime -Schedule $Schedule)) { return $false }
    $m = Get-AgentDeepSeekIdleWindowModel -Schedule $Schedule
    if ($m -ne 'deepseek-flash') { return $false }
    return $true
}
function Test-AgentAutoDailyReportEnabled {
    $sch = Get-AgentScheduleObject
    return [bool](Get-AgentProperty -Object $sch -Name 'auto_daily_report' -Default $false)
}

function Get-AgentIdleWindowEndSlots {
    $list = New-Object System.Collections.Generic.List[object]
    $seen = @{}
    $schObj = Get-AgentScheduleObject
    $explicit = $null
    if ($null -ne $schObj) { $explicit = Get-AgentProperty -Object $schObj -Name 'auto_daily_report_slots' -Default $null }
    if ($null -ne $explicit) {
        $raw = New-Object System.Collections.Generic.List[string]
        if ($explicit -is [System.Array]) { foreach ($x in $explicit) { $sx=[string]$x; if (-not [string]::IsNullOrWhiteSpace($sx)) { [void]$raw.Add($sx.Trim()) } } }
        else { $sx=[string]$explicit; if (-not [string]::IsNullOrWhiteSpace($sx)) { [void]$raw.Add($sx.Trim()) } }
        if ($raw.Count -gt 0) {
            foreach ($item in $raw) {
                $mins = Parse-AgentClockMinutes -Text $item
                if ($null -eq $mins) { continue }
                $b2 = [int]$mins
                if ($b2 -lt 0 -or $b2 -gt 1439) { continue }
                $bh = [int][math]::Floor($b2 / 60)
                $bm = [int]($b2 % 60)
                $label = ('{0:d2}:{1:d2}' -f $bh, $bm)
                if ($seen.ContainsKey($label)) { continue }
                $seen[$label] = $true
                [void]$list.Add([ordered]@{ label = $label; end_minutes = $b2 })
            }
            return ,$list.ToArray()
        }
    }
    $windows = Get-AgentDeepSeekCallWindows

    foreach ($w in $windows) {
       $b = [int](Get-AgentProperty -Object $w -Name 'end_minutes' -Default -1)
        if ($b -lt 0 -or $b -gt 1439) { continue }
        $bh = [int][math]::Floor($b / 60)
        $bm = [int]($b % 60)
        $label = ('{0:d2}:{1:d2}' -f $bh, $bm)
        if ($seen.ContainsKey($label)) { continue }
        $seen[$label] = $true
        [void]$list.Add([ordered]@{
            label       = $label
            end_minutes = $b
        })
    }
    return ,$list.ToArray()
}

function Get-AgentFixedOneShotSlots {
    # A scheduled task runs once at each of these fixed times (agent.ps1 -Command Once). It does not keep a watch loop running.
    # The times come from schedule.auto_daily_report_slots in config.json. Do not hard-code clock times here.
    return ,(Get-AgentIdleWindowEndSlots)
}

