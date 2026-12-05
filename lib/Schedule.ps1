#Requires -Version 5.1
# DeepSeek 空闲窗口解析，以及文件正文外发同意检查。
# 本模块不发起网络请求，不读取或写入 API 密钥，也不启用适配器。
# 空闲窗口为半开区间 [start, end)，默认时区 Asia/Shanghai。
# 窗口内若日后启用适配器，只允许 deepseek-flash，不允许 Pro。
# file_content_local_only_during_month 为 true 时，不得把文档、日志、笔记或图片正文送出本机。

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
        # 数组优先；若旧字段含数组中没有的窗口，一并收录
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
    # 跨午夜： [a, 1440) ∪ [0, b)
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
    # 空闲窗口禁止 Pro，即使配置写错也强制回到 Flash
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
    # 也检查顶层键，避免配置写在 privacy 外时漏判（默认仍为 false）
    return [bool](Get-AgentProperty -Object $script:AgentConfig -Name $key -Default $false)
}

function Test-AgentFileContentLocalOnlyDuringMonth {
    $sch = Get-AgentScheduleObject
    return [bool](Get-AgentProperty -Object $sch -Name 'file_content_local_only_during_month' -Default $true)
}

function Test-AgentMaySendContentOffMachine {
    param([string]$Kind)
    # 文档、日志、笔记、图片正文：自然月内本地-only、无对应同意、或适配器关闭时一律禁止。
    # 本阶段不实现实际上传；本函数供日后调用点与自测使用。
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
    # 仅表示「若适配器已启用，此刻是否落在允许的 Flash 空闲窗口」。
    # 不发送请求。即使返回 true，也不得附带文档/日志/笔记/图片正文。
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
    # 计划任务只在这些固定时刻各执行一次（agent.ps1 -Command Once），不持续循环监视。
    # 时刻来自 config.json 的 schedule.auto_daily_report_slots，不要在这里写死钟点。
    return ,(Get-AgentIdleWindowEndSlots)
}

