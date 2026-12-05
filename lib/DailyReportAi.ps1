#Requires -Version 5.1
# 日报硬性前置：先读 journal/Journey 目录中的日记和财务流水，再用 DeepSeek 生成正文。
# 禁止用本地粘贴代码、网址或原始数据代替总结。不打印密钥。

function Get-AgentDailyReportPolicy {
    $cfg = $script:AgentConfig
    $raw = Get-AgentProperty -Object $cfg -Name 'daily_report' -Default $null
    $dir = $null
    if (Get-Command -Name Get-AgentJournalDirectory -ErrorAction SilentlyContinue) {
        $dir = Get-AgentJournalDirectory
    }
    $journey = $dir
    if ($null -ne $raw) {
        $j2 = [string](Get-AgentProperty -Object $raw -Name 'journey_directory' -Default '')
        if (-not [string]::IsNullOrWhiteSpace($j2)) { $journey = $j2 }
    }
    $reqJ = $true
    $reqW = $true
    $reqD = $true
    $forbid = $true
    $morningPrev = $true
    if ($null -ne $raw) {
        if ($null -ne (Get-AgentProperty -Object $raw -Name 'require_journal_read' -Default $null)) {
            $reqJ = [bool](Get-AgentProperty -Object $raw -Name 'require_journal_read' -Default $true)
        }
        if ($null -ne (Get-AgentProperty -Object $raw -Name 'require_work_notes_read' -Default $null)) {
            $reqW = [bool](Get-AgentProperty -Object $raw -Name 'require_work_notes_read' -Default $true)
        }
        if ($null -ne (Get-AgentProperty -Object $raw -Name 'require_deepseek' -Default $null)) {
            $reqD = [bool](Get-AgentProperty -Object $raw -Name 'require_deepseek' -Default $true)
        }
        if ($null -ne (Get-AgentProperty -Object $raw -Name 'forbid_raw_dump' -Default $null)) {
            $forbid = [bool](Get-AgentProperty -Object $raw -Name 'forbid_raw_dump' -Default $true)
        }
        if ($null -ne (Get-AgentProperty -Object $raw -Name 'morning_slot_uses_previous_day' -Default $null)) {
            $morningPrev = [bool](Get-AgentProperty -Object $raw -Name 'morning_slot_uses_previous_day' -Default $true)
        }
    }
    return [ordered]@{
        require_journal_read            = $reqJ
        require_work_notes_read         = $reqW
        require_deepseek                = $reqD
        forbid_raw_dump                 = $forbid
        morning_slot_uses_previous_day  = $morningPrev
        journey_directory               = $journey
    }
}

function Get-AgentPreviousLocalDate {
    param([string]$LocalDate)
    $dt = [datetime]::ParseExact($LocalDate, 'yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture)
    return $dt.AddDays(-1).ToString('yyyy-MM-dd')
}

function Get-AgentReportDateForAutoSlot {
    param([string]$Today, [string]$SlotLabel)
    $pol = Get-AgentDailyReportPolicy
    if ($pol.morning_slot_uses_previous_day -and $SlotLabel -eq '08:00') {
        return (Get-AgentPreviousLocalDate -LocalDate $Today)
    }
    return $Today
}

function Read-AgentJournalFromDiskForDate {
    param([string]$LocalDate)
    $result = [ordered]@{
        ok          = $false
        dir         = $null
        dir_ok      = $false
        has_file    = $false
        extract_ok  = $false
        paths       = @()
        merged      = $null
        raw_text    = ''
        message     = ''
    }
    $dir = $null
    if (Get-Command -Name Get-AgentJournalDirectory -ErrorAction SilentlyContinue) {
        $dir = Get-AgentJournalDirectory
    }
    $pol = Get-AgentDailyReportPolicy
    if ([string]::IsNullOrWhiteSpace($dir) -and -not [string]::IsNullOrWhiteSpace([string]$pol.journey_directory)) {
        $dir = [string]$pol.journey_directory
    }
    $result['dir'] = $dir
    if ([string]::IsNullOrWhiteSpace($dir)) {
        $result['message'] = '未配置 journal/Journey 目录。'
        return $result
    }
    if (-not (Test-Path -LiteralPath $dir)) {
        $result['message'] = 'journal/Journey 目录不存在。'
        return $result
    }
    $result['dir_ok'] = $true
    $files = @()
    try { if (Get-Command -Name Get-AgentJournalFilePaths -ErrorAction SilentlyContinue) { $files = @(Get-AgentJournalFilePaths -Directory $dir) } else { $files = [System.IO.Directory]::GetFiles($dir) } } catch {
        $result['message'] = '无法读取 journal/Journey 目录。'
        return $result
    }
    $matched = New-Object System.Collections.Generic.List[string]
    foreach ($f in $files) {
        if (Get-Command -Name Test-AgentIsReparsePoint -ErrorAction SilentlyContinue) {
            if (Test-AgentIsReparsePoint -PathText $f) { continue }
        }
        [void]$matched.Add($f)
    }
    $result['paths'] = $matched.ToArray()
    if ($matched.Count -eq 0) {
        $result['ok'] = $true
        $result['message'] = ('已读取目录，但没有 {0} 的日记文件。' -f $LocalDate)
        return $result
    }
    $result['has_file'] = $true
    $texts = New-Object System.Collections.Generic.List[string]
    $anyOk = $false
    $merged = $null
    foreach ($f in $matched) {
        $ex = Get-AgentPlainTextFromLocalFile -PathText $f
        $ok = [bool](Get-AgentProperty -Object $ex -Name 'ok' -Default $false)
        $tx = [string](Get-AgentProperty -Object $ex -Name 'text' -Default '')
        if ($ok) { $anyOk = $true }
        $name=[System.IO.Path]::GetFileName($f); if (-not [string]::IsNullOrWhiteSpace($tx)) { [void]$texts.Add(("[{0}]`n{1}" -f $name,$tx)) } else { [void]$texts.Add(("[{0}] empty" -f $name)) }
        if (Get-Command -Name ConvertFrom-AgentJournalText -ErrorAction SilentlyContinue) {
            $parsed = ConvertFrom-AgentJournalText -Text $tx
            if ($null -eq $merged) { $merged = $parsed }
        }
    }
    $result['extract_ok'] = $anyOk
    $result['merged'] = $merged
    $raw = [string]::Join("`n`n", $texts.ToArray())
    if ($raw.Length -gt 12000) { $raw = $raw.Substring(0, 12000) + '...' }
    $result['raw_text'] = $raw
    if (-not $anyOk) {
        $result['message'] = '日记文件存在但未能抽出正文。'
        return $result
    }
    $result['ok'] = $true
    $result['message'] = '已读取日记文件。'
    return $result
}

function Read-AgentWorkNotesFromDiskForDate {
    param([string]$LocalDate)
    $result = [ordered]@{
        ok         = $false
        has_file   = $false
        extract_ok = $false
        paths      = @()
        sections   = @()
        raw_text   = ''
        message    = ''
    }
    $paths = @()
    if (Get-Command -Name Get-AgentWorkNotesCandidatePaths -ErrorAction SilentlyContinue) {
        $paths = @(Get-AgentWorkNotesCandidatePaths)
    }
    $result['paths'] = $paths
    if ($paths.Count -eq 0) {
        $result['message'] = '未找到财务流水/工作笔记文件。'
        return $result
    }
    $result['has_file'] = $true
    $allSecs = New-Object System.Collections.Generic.List[object]
    $texts = New-Object System.Collections.Generic.List[string]
    $anyOk = $false
    foreach ($f in $paths) {
        $ex = Get-AgentPlainTextFromLocalFile -PathText $f
        $ok = [bool](Get-AgentProperty -Object $ex -Name 'ok' -Default $false)
        $tx = [string](Get-AgentProperty -Object $ex -Name 'text' -Default '')
        if ($ok) { $anyOk = $true }
        if (-not [string]::IsNullOrWhiteSpace($tx)) { [void]$texts.Add($tx) }
        if (Get-Command -Name ConvertFrom-AgentWorkNotesText -ErrorAction SilentlyContinue) {
            $parsed = ConvertFrom-AgentWorkNotesText -Text $tx -AsOfLocalDate $LocalDate
            $secs = @(Get-AgentProperty -Object $parsed -Name 'sections' -Default @())
            foreach ($sec in $secs) { [void]$allSecs.Add($sec) }
        }
    }
    $result['extract_ok'] = $anyOk
    $result['sections'] = $allSecs.ToArray()
    $raw = [string]::Join("`n`n", $texts.ToArray())
    if ($raw.Length -gt 12000) { $raw = $raw.Substring(0, 12000) + '...' }
    $result['raw_text'] = $raw
    if (-not $anyOk) {
        $result['message'] = '财务流水文件存在但未能抽出正文。'
        return $result
    }
    $result['ok'] = $true
    $result['message'] = '已读取财务流水文件。'
    return $result
}

function Test-AgentDailyReportPreconditions {
    param([string]$LocalDate)
    $pol = Get-AgentDailyReportPolicy
    $journal = Read-AgentJournalFromDiskForDate -LocalDate $LocalDate
    $notes = Read-AgentWorkNotesFromDiskForDate -LocalDate $LocalDate
    $errors = New-Object System.Collections.Generic.List[string]
    if ($pol.require_journal_read) {
        if (-not [bool]$journal.dir_ok) {
            [void]$errors.Add([string]$journal.message)
        } elseif ([bool]$journal.has_file -and -not [bool]$journal.extract_ok) {
            [void]$errors.Add([string]$journal.message)
        }
    }

    return [ordered]@{
        ok      = ($errors.Count -eq 0)
        errors  = $errors.ToArray()
        policy  = $pol
        journal = $journal
        notes   = $notes
    }
}

function Convert-AgentExcelDateTime {
    param($Value)
    if ($null -eq $Value) { return $null }
    if ($Value -is [datetime]) { return [datetime]$Value }
    $s = [string]$Value
    if ([string]::IsNullOrWhiteSpace($s)) { return $null }
    $s = $s.Trim()
    $dt = [datetime]::MinValue
    $styles = [System.Globalization.DateTimeStyles]::None
    $inv = [System.Globalization.CultureInfo]::InvariantCulture
    foreach ($fmt in @('yyyy-MM-dd HH:mm:ss','yyyy-MM-dd HH:mm','yyyy/MM/dd HH:mm:ss','yyyy/MM/dd HH:mm','yyyy-MM-dd','yyyyMMdd','yyyy/MM/dd')) {
        if ([datetime]::TryParseExact($s, $fmt, $inv, $styles, [ref]$dt)) { return $dt }
    }
    $num = 0.0
    if ([double]::TryParse($s, [System.Globalization.NumberStyles]::Float, $inv, [ref]$num)) {
        if ($num -gt 20000 -and $num -lt 80000) {
            try { return [datetime]::FromOADate($num) } catch { return $null }
        }
    }
    if ([datetime]::TryParse($s, $inv, $styles, [ref]$dt)) { return $dt }
    return $null
}

function Convert-AgentDurationToSeconds {
    param($Value)
    if ($null -eq $Value) { return 0.0 }
    if ($Value -is [timespan]) { return [double]([timespan]$Value).TotalSeconds }
    $s = [string]$Value
    if ([string]::IsNullOrWhiteSpace($s)) { return 0.0 }
    $s = $s.Trim()
    $ts = [timespan]::Zero
    if ([timespan]::TryParse($s, [ref]$ts)) { return [double]$ts.TotalSeconds }
    $num = 0.0
    if ([double]::TryParse($s, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$num)) {
        if ($num -gt 0 -and $num -lt 10) { return $num * 86400.0 }
        if ($num -ge 10) { return $num }
    }
    return 0.0
}

function Format-AgentDurationShort {
    param([double]$Seconds)
    if ($Seconds -lt 0) { $Seconds = 0 }
    $ts = [timespan]::FromSeconds([math]::Round($Seconds))
    if ($ts.TotalHours -ge 1) { return ('{0}小时{1}分' -f [int][math]::Floor($ts.TotalHours), $ts.Minutes) }
    if ($ts.TotalMinutes -ge 1) { return ('{0}分' -f [int][math]::Round($ts.TotalMinutes)) }
    return ('{0}秒' -f [int][math]::Round($ts.TotalSeconds))
}

function Get-AgentManicTimeDailySummary {
    param([string]$LocalDate)
    $result = [ordered]@{
        ok                 = $false
        has_data_for_date  = $false
        export_dates       = @()
        files              = @()
        text               = ''
        message            = ''
    }
    $dir = $null
    if (Get-Command -Name Get-AgentDocumentsDir -ErrorAction SilentlyContinue) {
        $dir = Get-AgentDocumentsDir
    }
    if ([string]::IsNullOrWhiteSpace($dir) -or -not (Test-Path -LiteralPath $dir)) {
        $result['message'] = '投放目录不存在，无法读取 ManicTime 导出。'
        $result['text'] = $result['message']
        return $result
    }
    $paths = @()
    try { $paths = [System.IO.Directory]::GetFiles($dir, 'ManicTime-*.xlsx') } catch { $paths = @() }
    if ($paths.Count -eq 0) {
        $result['ok'] = $true
        $result['message'] = '投放目录中没有 ManicTime 的 xlsx 导出。'
        $result['text'] = $result['message']
        return $result
    }
    if (-not (Get-Command -Name Get-AgentXlsxExtract -ErrorAction SilentlyContinue)) {
        $result['message'] = '缺少本地 xlsx 解析，无法读取 ManicTime。'
        $result['text'] = $result['message']
        return $result
    }

    $exportDates = New-Object System.Collections.Generic.List[string]
    $seenDate = @{}
    $apps = @{}
    $docs = @{}
    $totalSec = 0.0
    $segCount = 0
    $minStart = $null
    $maxEnd = $null
    $usedFiles = New-Object System.Collections.Generic.List[string]

    foreach ($p in $paths) {
        if (Get-Command -Name Test-AgentIsReparsePoint -ErrorAction SilentlyContinue) {
            if (Test-AgentIsReparsePoint -PathText $p) { continue }
        }
        $fn = [System.IO.Path]::GetFileName($p)
        $kind = 'other'
        if ($fn -match '(?i)Application') { $kind = 'applications' }
        elseif ($fn -match '(?i)Document') { $kind = 'documents' }
        $ex = Get-AgentXlsxExtract -PathText $p
        $ok = [bool](Get-AgentProperty -Object $ex -Name 'ok' -Default $false)
        if (-not $ok) { continue }
        [void]$usedFiles.Add($fn)
        foreach ($sh in @($ex.sheets)) {
            $byRow = @{}
            foreach ($c in @($sh.cells)) {
                $addr = [string](Get-AgentProperty -Object $c -Name 'address' -Default '')
                if ($addr -notmatch '^([A-Z]+)(\d+)$') { continue }
                $col = $Matches[1]
                $row = [int]$Matches[2]
                if (-not $byRow.ContainsKey($row)) { $byRow[$row] = @{} }
                $byRow[$row][$col] = (Get-AgentProperty -Object $c -Name 'value' -Default $null)
            }
            if ($byRow.Count -lt 2) { continue }
            $headerRow = ($byRow.Keys | Measure-Object -Minimum).Minimum
            if ($null -eq $headerRow -or $null -eq $byRow[$headerRow]) { continue }
            $colMap = @{}
            $headerCells = $byRow[$headerRow]
            foreach ($k in @($headerCells.Keys)) {
                $label = [string]$headerCells[$k]
                if ([string]::IsNullOrWhiteSpace($label)) { continue }
                $colMap[$k] = $label.Trim()
            }
            $colName = $null; $colStart = $null; $colEnd = $null; $colDur = $null; $colProc = $null
            foreach ($k in $colMap.Keys) {
                $lb = $colMap[$k]
                if ($lb -match '^(?i)name|名称|标题$') { $colName = $k }
                elseif ($lb -match '^(?i)start|开始$') { $colStart = $k }
                elseif ($lb -match '^(?i)end|结束$') { $colEnd = $k }
                elseif ($lb -match '^(?i)duration|持续时间|时长$') { $colDur = $k }
                elseif ($lb -match '^(?i)process|进程$') { $colProc = $k }
            }
            foreach ($row in ($byRow.Keys | Sort-Object)) {
                if ($row -eq $headerRow) { continue }
                $cells = $byRow[$row]
                if ($null -eq $cells) { continue }
                $start = $null
                if ($null -ne $colStart) { $start = Convert-AgentExcelDateTime -Value $cells[$colStart] }
                if ($null -eq $start) { continue }
                $day = $start.ToString('yyyy-MM-dd')
                if (-not $seenDate.ContainsKey($day)) {
                    $seenDate[$day] = $true
                    [void]$exportDates.Add($day)
                }
                if ($day -ne $LocalDate) { continue }
                $end = $null
                if ($null -ne $colEnd) { $end = Convert-AgentExcelDateTime -Value $cells[$colEnd] }
                $sec = 0.0
                if ($null -ne $colDur) { $sec = Convert-AgentDurationToSeconds -Value $cells[$colDur] }
                if ($sec -le 0 -and $null -ne $start -and $null -ne $end) { $sec = ($end - $start).TotalSeconds }
                if ($sec -lt 0) { $sec = 0 }
                $name = ''
                if ($null -ne $colName) { $name = [string]$cells[$colName] }
                $proc = ''
                if ($null -ne $colProc) { $proc = [string]$cells[$colProc] }
                if ([string]::IsNullOrWhiteSpace($proc)) { $proc = '(unknown)' }
                $totalSec += $sec
                $segCount++
                if ($null -eq $minStart -or $start -lt $minStart) { $minStart = $start }
                if ($null -ne $end -and ($null -eq $maxEnd -or $end -gt $maxEnd)) { $maxEnd = $end }
                elseif ($null -eq $maxEnd -or $start -gt $maxEnd) { $maxEnd = $start }
                if ($kind -eq 'documents') {
                    $key = $name
                    if ([string]::IsNullOrWhiteSpace($key)) { $key = $proc }
                    if (-not $docs.ContainsKey($key)) { $docs[$key] = @{ seconds = 0.0; name = $key } }
                    $docs[$key].seconds += $sec
                } else {
                    if (-not $apps.ContainsKey($proc)) { $apps[$proc] = @{ seconds = 0.0; process = $proc; titles = @{} } }
                    $apps[$proc].seconds += $sec
                    if (-not [string]::IsNullOrWhiteSpace($name)) {
                        if (-not $apps[$proc].titles.ContainsKey($name)) { $apps[$proc].titles[$name] = 0.0 }
                        $apps[$proc].titles[$name] += $sec
                    }
                }
            }
        }
    }

    $result['files'] = $usedFiles.ToArray()
    $result['export_dates'] = @($exportDates.ToArray() | Sort-Object)
    $result['ok'] = $true
    $sb = New-Object System.Text.StringBuilder
    if ($segCount -le 0) {
        $result['has_data_for_date'] = $false
        $avail = '(无)'
        if ($result['export_dates'].Count -gt 0) { $avail = [string]::Join('、', @($result['export_dates'])) }
        $files = if ($usedFiles.Count -gt 0) { [string]::Join('、', $usedFiles.ToArray()) } else { '(无)' }
        [void]$sb.AppendLine(('投放目录中没有 {0} 的 ManicTime 导出记录。已看到的导出日期：{1}。文件：{2}。不要把其他日期的记录写成当天的行为。' -f $LocalDate, $avail, $files))
        $result['text'] = $sb.ToString().TrimEnd()
        $result['message'] = 'no-rows-for-date'
        return $result
    }

    $result['has_data_for_date'] = $true
    [void]$sb.AppendLine(('日期 {0} 的 ManicTime 本地摘要（已在本机解析，不是原始表格）：' -f $LocalDate))
    if ($null -ne $minStart) {
        $span = $minStart.ToString('HH:mm')
        if ($null -ne $maxEnd) { $span = $span + '-' + $maxEnd.ToString('HH:mm') }
        [void]$sb.AppendLine(('记录时段：{0}；片段数：{1}；合计时长：{2}。' -f $span, $segCount, (Format-AgentDurationShort -Seconds $totalSec)))
    }
    $topApps = @($apps.Values | Sort-Object { $_.seconds } -Descending | Select-Object -First 8)
    if ($topApps.Count -gt 0) {
        $parts = New-Object System.Collections.Generic.List[string]
        foreach ($a in $topApps) {
            $title = ''
            if ($null -ne $a -and $null -ne $a.titles -and $a.titles.Count -gt 0) {
                $best = @($a.titles.GetEnumerator() | Sort-Object { $_.Value } -Descending | Select-Object -First 1)
                if ($best.Count -gt 0 -and $null -ne $best[0] -and -not [string]::IsNullOrWhiteSpace([string]$best[0].Key)) {
                    $t = [string]$best[0].Key
                    if ($t.Length -gt 40) { $t = $t.Substring(0, 40) + '...' }
                    $title = ('，如「{0}」' -f $t)
                }
            }
            [void]$parts.Add(('{0} {1}{2}' -f $a.process, (Format-AgentDurationShort -Seconds $a.seconds), $title))
        }
        [void]$sb.AppendLine(('主要进程：{0}。' -f ([string]::Join('；', $parts.ToArray()))))
    }
    $topDocs = @($docs.Values | Sort-Object { $_.seconds } -Descending | Select-Object -First 6)
    if ($topDocs.Count -gt 0) {
        $dparts = New-Object System.Collections.Generic.List[string]
        foreach ($d in $topDocs) {
            $n = [string]$d.name
            if ($n.Length -gt 50) { $n = $n.Substring(0, 50) + '...' }
            [void]$dparts.Add(('{0}（{1}）' -f $n, (Format-AgentDurationShort -Seconds $d.seconds)))
        }
        [void]$sb.AppendLine(('文档/页面活动：{0}。' -f ([string]::Join('；', $dparts.ToArray()))))
    }
    [void]$sb.AppendLine('请据此概括当天行为模式，不要粘贴原始表格或长列表。')
    $text = $sb.ToString().TrimEnd()
    if ($text.Length -gt 1200) { $text = $text.Substring(0, 1200).TrimEnd() + '...' }
    $result['text'] = $text
    $result['message'] = 'ok'
    return $result
}

function Get-AgentDailyReportSystemPrompt {
    $lines = @(
        '你是用户的每日复盘助手。先理解用户当天的目标，读完材料里 journal 目录每一个文件的摘录，以及分别提供的人物长文（关于用户）与世界观长文（关于世界）主题段，再写成有用的中文日报。不要复制粘贴代码、网址或原始数据作为正文，不要编造没有依据的事实，不要做权限或生死判定。不要把建议写进「评分入口」或窗口评分部分。',
        '',
        '正文结构：',
        '1. 目标理解',
        '2. 当天做了什么（若材料里有 ManicTime 本地行为摘要，必须据此概括当天行为模式；若没有对应日期的导出，要写明，不要把其他日期写成当天）',
        '3. journal 目录要点（覆盖其中每一个文件）',
        '4. 缺口与待跟进',
        '5. 中肯建议：结合关于用户的长文、关于世界的长文，以及 journal 中的内容，只选最关键的几点给出中肯、公允、真诚的建议。不要多写，不要罗列成清单，不要说教，不要恭维。每一条都必须能在上述材料中找到依据；不要编造书籍、名言、人物或日记事实。若长文仍是标题骨架，或没有足够依据，请省略本节，或只写一句谨慎说明，不要编造。'
    )
    return [string]::Join([string][char]10, $lines)
}

function Test-AgentDailyReportLongformHasFacts {
    param([string]$Kind)
    $kindKey = [string]$Kind
    $doc = $null
    $names = @()
    if ([string]::Equals($kindKey, 'world', [System.StringComparison]::OrdinalIgnoreCase)) {
        if (-not (Get-Command -Name Read-AgentWorldMemoryText -ErrorAction SilentlyContinue)) { return $false }
        if (-not (Get-Command -Name Split-AgentWorldMemoryDocument -ErrorAction SilentlyContinue)) { return $false }
        $doc = Split-AgentWorldMemoryDocument -Text (Read-AgentWorldMemoryText)
        if (Get-Command -Name Get-AgentWorldMemoryTopicNames -ErrorAction SilentlyContinue) {
            $names = @(Get-AgentWorldMemoryTopicNames)
        }
    } else {
        if (-not (Get-Command -Name Read-AgentCoreMemoryText -ErrorAction SilentlyContinue)) { return $false }
        if (-not (Get-Command -Name Split-AgentCoreMemoryDocument -ErrorAction SilentlyContinue)) { return $false }
        $doc = Split-AgentCoreMemoryDocument -Text (Read-AgentCoreMemoryText)
        if (Get-Command -Name Get-AgentCoreMemoryTopicNames -ErrorAction SilentlyContinue) {
            $names = @(Get-AgentCoreMemoryTopicNames)
        }
    }
    if ($null -eq $doc) { return $false }
    foreach ($name in $names) {
        $body = ''
        try { $body = [string]$doc.sections[$name] } catch { $body = '' }
        if (Get-Command -Name Test-AgentCoreMemoryBodyHasFacts -ErrorAction SilentlyContinue) {
            if (Test-AgentCoreMemoryBodyHasFacts -Body $body) { return $true }
        } elseif (-not [string]::IsNullOrWhiteSpace($body)) {
            $t = $body.Trim()
            $sentinel = [string][char]0xFF08 + '暂无足够依据' + [string][char]0xFF09
            if ($t.Length -gt 0 -and $t -ne $sentinel) { return $true }
        }
    }
    return $false
}

function Test-AgentDailyReportJournalHasFacts {
    param($JournalRead)
    if ($null -eq $JournalRead) { return $false }
    if (-not [bool](Get-AgentProperty -Object $JournalRead -Name 'extract_ok' -Default $false)) { return $false }
    $raw = [string](Get-AgentProperty -Object $JournalRead -Name 'raw_text' -Default '')
    if ([string]::IsNullOrWhiteSpace($raw)) { return $false }
    $lines = $raw -split "`r`n|`n|`r"
    foreach ($line in $lines) {
        $s = ([string]$line).Trim()
        if ([string]::IsNullOrWhiteSpace($s)) { continue }
        if ($s -match '^\[[^\]]+\]\s*empty\s*$') { continue }
        if ($s -match '^\[[^\]]+\]\s*$') { continue }
        return $true
    }
    return $false
}

function Build-AgentDailyReportBriefing {
    param(
        [string]$LocalDate,
        $JournalRead,
        $NotesRead
    )
    $cap = 8000
    $headerSb = New-Object System.Text.StringBuilder
    [void]$headerSb.AppendLine(('复盘日期：{0}' -f $LocalDate))
    [void]$headerSb.AppendLine('请先理解用户当天的目标与自述，再写有用的日报。不要复制粘贴代码、网址或原始数据作为正文，不要编造没有依据的事实。不要把完整书籍 PDF 或投放目录原文写入建议，世界观请只使用已提炼的主题段。')
    [void]$headerSb.AppendLine('')

    $coreHas = $false
    $worldHas = $false
    $journalHas = $false
    if (Get-Command -Name Test-AgentDailyReportLongformHasFacts -ErrorAction SilentlyContinue) {
        try { $coreHas = [bool](Test-AgentDailyReportLongformHasFacts -Kind 'core') } catch { $coreHas = $false }
        try { $worldHas = [bool](Test-AgentDailyReportLongformHasFacts -Kind 'world') } catch { $worldHas = $false }
    }
    if (Get-Command -Name Test-AgentDailyReportJournalHasFacts -ErrorAction SilentlyContinue) {
        try { $journalHas = [bool](Test-AgentDailyReportJournalHasFacts -JournalRead $JournalRead) } catch { $journalHas = $false }
    }

    if (-not $coreHas -and -not $worldHas -and -not $journalHas) {
        [void]$headerSb.AppendLine('【建议一节】材料不足（人物长文与世界观长文仍为标题骨架，或没有可依据的日记）。请省略建议一节，或只写一句谨慎说明，不要编造。')
    } else {
        $parts = New-Object System.Collections.Generic.List[string]
        if ($coreHas) { [void]$parts.Add('人物长文') }
        if ($worldHas) { [void]$parts.Add('世界观长文') }
        if ($journalHas) { [void]$parts.Add('journal 摘录') }
        $src = [string]::Join('、', $parts.ToArray())
        $line = '【建议一节】请结合下列{0}中确实存在的内容，只选最关键的几点写中肯、公允、真诚的建议。不要多、不要说教、不要恭维。每一条都必须能在这些材料里找到依据；不要编造书籍、名言、人物或日记事实。不要把建议写进「评分入口」或窗口评分部分。' -f $src
        if (-not $coreHas) { $line = $line + ' 人物长文尚无足够主题段，不要假装它提供了依据。' }
        if (-not $worldHas) { $line = $line + ' 世界观长文尚无足够主题段，不要编造书籍或名言。' }
        [void]$headerSb.AppendLine($line)
    }
    [void]$headerSb.AppendLine('')

    $coreBlock = ''
    if (Get-Command -Name Get-AgentCoreMemoryBriefingSegments -ErrorAction SilentlyContinue) {
        try {
            $memBrief = [string](Get-AgentCoreMemoryBriefingSegments)
            if (-not [string]::IsNullOrWhiteSpace($memBrief)) {
                $coreBlock = '【长期记忆（按主题段，勿整篇粘贴）】' + "`n" + $memBrief.TrimEnd()
            }
        } catch {
            Write-AgentHost -Level 'WARN' -Message ('Get-AgentCoreMemoryBriefingSegments failed: {0}' -f $_.Exception.Message)
        }
    }

    $worldBlock = ''
    if (Get-Command -Name Get-AgentWorldMemoryBriefingSegments -ErrorAction SilentlyContinue) {
        try {
            $worldBrief = [string](Get-AgentWorldMemoryBriefingSegments)
            if (-not [string]::IsNullOrWhiteSpace($worldBrief)) {
                $worldBlock = '【世界观记忆（按主题段，勿整篇粘贴）】' + "`n" + $worldBrief.TrimEnd()
            }
        } catch {
            Write-AgentHost -Level 'WARN' -Message ('Get-AgentWorldMemoryBriefingSegments failed: {0}' -f $_.Exception.Message)
        }
    }

    $jSb = New-Object System.Text.StringBuilder
    [void]$jSb.AppendLine('【亲写日记】')
    if ($null -eq $JournalRead -or -not [bool]$JournalRead.dir_ok) {
        [void]$jSb.AppendLine('目录不可用。')
    } elseif (-not [bool]$JournalRead.has_file) {
        [void]$jSb.AppendLine(('没有找到 {0} 的日记文件。' -f $LocalDate))
    } elseif (-not [bool]$JournalRead.extract_ok) {
        [void]$jSb.AppendLine('日记文件未能抽出正文。')
    } else {
        $merged = $JournalRead.merged
        if ($null -ne $merged -and -not [bool](Get-AgentProperty -Object $merged -Name 'structure_unknown' -Default $true)) {
            $ach = [string](Get-AgentProperty -Object $merged -Name 'achievements' -Default '')
            $hap = [string](Get-AgentProperty -Object $merged -Name 'happy' -Default '')
            $imp = [string](Get-AgentProperty -Object $merged -Name 'improve' -Default '')
            if (-not [string]::IsNullOrWhiteSpace($ach)) { [void]$jSb.AppendLine(('自豪的成就：{0}' -f $ach)) }
            if (-not [string]::IsNullOrWhiteSpace($hap)) { [void]$jSb.AppendLine(('开心的事：{0}' -f $hap)) }
            if (-not [string]::IsNullOrWhiteSpace($imp)) { [void]$jSb.AppendLine(('想改变改进的方面：{0}' -f $imp)) }
        }
        $raw = [string]$JournalRead.raw_text
        if (-not [string]::IsNullOrWhiteSpace($raw)) {
            [void]$jSb.AppendLine('日记原文摘要：')
            [void]$jSb.AppendLine($raw)
        }
    }
    $journalBlock = $jSb.ToString().TrimEnd()

    $mtBlock = ''
    if (Get-Command -Name Get-AgentManicTimeDailySummary -ErrorAction SilentlyContinue) {
        try {
            $mt = Get-AgentManicTimeDailySummary -LocalDate $LocalDate
            $mtText = ''
            if ($null -ne $mt) { $mtText = [string](Get-AgentProperty -Object $mt -Name 'text' -Default '') }
            if (-not [string]::IsNullOrWhiteSpace($mtText)) {
                $mtBlock = '【ManicTime 当天行为摘要（本机解析，禁止粘贴原始表）】' + "`n" + $mtText.TrimEnd()
            }
        } catch {
            Write-AgentHost -Level 'WARN' -Message ('Get-AgentManicTimeDailySummary failed: {0}' -f $_.Exception.Message)
            $mtBlock = '【ManicTime 当天行为摘要】读取失败，当天行为模式未知，不要编造。'
        }
    }

    $oSb = New-Object System.Text.StringBuilder
    [void]$oSb.AppendLine('【当天观察摘要（仅作辅助，不要整段粘贴）】')
    $tz = $script:AgentTimeZone
    $eventsAll = @()
    if (Get-Command -Name Get-AgentEventList -ErrorAction SilentlyContinue) {
        $eventsAll = @(Get-AgentEventList)
    }
    $proc = New-Object System.Collections.Generic.List[string]
    $seen = @{}
    $calCount = 0
    $idleCount = 0
    $docNames = New-Object System.Collections.Generic.List[string]
    foreach ($e in $eventsAll) {
        $del = [bool](Get-AgentProperty -Object $e -Name 'is_deleted' -Default $false)
        if ($del) { continue }
        if (Get-Command -Name Test-AgentEventOverlapsLocalDate -ErrorAction SilentlyContinue) {
            if (-not (Test-AgentEventOverlapsLocalDate -Event $e -LocalDate $LocalDate -TimeZone $tz)) { continue }
        }
        $evtSrc = [string](Get-AgentProperty -Object $e -Name 'source' -Default '')
        $p = Get-AgentProperty -Object $e -Name 'payload'
        if ($evtSrc -eq 'app_foreground') {
            $pn = [string](Get-AgentProperty -Object $p -Name 'process_name' -Default '')
            if (-not [string]::IsNullOrWhiteSpace($pn)) {
                $k = $pn.ToLowerInvariant()
                if (-not $seen.ContainsKey($k)) {
                    $seen[$k] = $true
                    [void]$proc.Add($pn)
                }
            }
        } elseif ($evtSrc -eq 'calendar_ics') {
            $calCount++
        } elseif ($evtSrc -eq 'idle') {
            $idleCount++
        } elseif ($evtSrc -eq 'document_text' -or $evtSrc -eq 'image_meta') {
            $fn = [string](Get-AgentProperty -Object $p -Name 'path' -Default '')
            if ([string]::IsNullOrWhiteSpace($fn)) { $fn = [string](Get-AgentProperty -Object $p -Name 'name' -Default '') }
            try { if (-not [string]::IsNullOrWhiteSpace($fn)) { $fn = [System.IO.Path]::GetFileName($fn) } } catch { }
            if (-not [string]::IsNullOrWhiteSpace($fn) -and $docNames.Count -lt 12) { [void]$docNames.Add($fn) }
        }
    }
    if ($proc.Count -gt 0) { [void]$oSb.AppendLine(('打开过的软件：{0}' -f ([string]::Join('、', $proc.ToArray())))) }
    else { [void]$oSb.AppendLine('未观察到当天前景应用采样。') }
    [void]$oSb.AppendLine(('日程事件数：{0}；空闲采样数：{1}' -f $calCount, $idleCount))
    if ($docNames.Count -gt 0) { [void]$oSb.AppendLine(('投放目录文件名（不要展开原文）：{0}' -f ([string]::Join('、', $docNames.ToArray())))) }
    $obsBlock = $oSb.ToString().TrimEnd()

    $preList = New-Object System.Collections.Generic.List[string]
    [void]$preList.Add($headerSb.ToString().TrimEnd())
    if (-not [string]::IsNullOrWhiteSpace($coreBlock)) { [void]$preList.Add($coreBlock) }
    if (-not [string]::IsNullOrWhiteSpace($worldBlock)) { [void]$preList.Add($worldBlock) }
    $preJournal = [string]::Join("`n`n", $preList.ToArray())
    $mtLen = 0
    if (-not [string]::IsNullOrWhiteSpace($mtBlock)) { $mtLen = $mtBlock.Length + 4 }
    $used = $preJournal.Length + 4 + $obsBlock.Length + $mtLen
    $remain = $cap - $used
    if ($remain -lt 240) { $remain = 240 }
    $jText = $journalBlock
    if ($jText.Length -gt $remain) {
        $cut = $remain - 3
        if ($cut -lt 1) { $cut = 1 }
        $jText = $jText.Substring(0, $cut).TrimEnd() + '...'
    }
    $all = New-Object System.Collections.Generic.List[string]
    [void]$all.Add($preJournal)
    if (-not [string]::IsNullOrWhiteSpace($jText)) { [void]$all.Add($jText) }
    if (-not [string]::IsNullOrWhiteSpace($mtBlock)) { [void]$all.Add($mtBlock) }
    if (-not [string]::IsNullOrWhiteSpace($obsBlock)) { [void]$all.Add($obsBlock) }
    $textOut = [string]::Join("`n`n", $all.ToArray())
    if ($textOut.Length -gt $cap) { $textOut = $textOut.Substring(0, $cap) + '...' }
    return $textOut
}
function Invoke-AgentDeepSeekDailyReportComplete {
    param([string]$Text, [string]$SystemPrompt, [int]$TimeoutSeconds = 90)
    if ($TimeoutSeconds -lt 1) { $TimeoutSeconds = 90 }
    $gate = Get-DeepSeekGate -Use 'recap_writing'
    if (-not $gate.would_send_request) {
        return [ordered]@{ ok = $false; sent = $false; status = $gate.status; message = ('未调用 DeepSeek：{0}' -f ($gate.reasons -join '；')) }
    }
    $body = New-DeepSeekChatBody -Model $gate.model -SystemPrompt $SystemPrompt -Text $Text
    try {
        $raw = Invoke-DeepSeekHttpPost -Endpoint $gate.endpoint -BodyJson $body -TimeoutSeconds $TimeoutSeconds
    } catch {
        return [ordered]@{ ok = $false; sent = $true; status = 'error'; message = ('DeepSeek 请求失败：{0}' -f $_.Exception.Message) }
    }
    $content = $null
    try {
        $obj = ConvertFrom-Json -InputObject $raw
        $content = [string]$obj.choices[0].message.content
    } catch {
        $content = $null
    }
    if (Get-Command -Name Protect-DeepSeekText -ErrorAction SilentlyContinue) {
        $content = Protect-DeepSeekText -Text $content
    }
    if ([string]::IsNullOrWhiteSpace($content)) {
        return [ordered]@{ ok = $false; sent = $true; status = 'empty'; message = 'DeepSeek 返回空内容。' }
    }
    if ($content.Length -gt 8000) { $content = $content.Substring(0, 8000) }
    return [ordered]@{
        ok      = $true
        sent    = $true
        status  = 'ok'
        model   = $gate.model
        message = $content
    }
}

function New-AgentAiDailyReport {
    param(
        [string]$LocalDate,
        [switch]$NoPendingState,
        [string]$AutoSlot,
        [int]$TimeoutSeconds = 90,
        [switch]$SkipScoreWindow
    )
    # Daily report is generated first. Long-term memory seed/update is not called here;
    # the evening Once task (22:00/22:15) writes memory independently and must not delay this path.
    if ($TimeoutSeconds -lt 1) { $TimeoutSeconds = 90 }
    $st = Read-AgentState
    if ([string]$st['state'] -ne 'active') {
        throw ('当前状态为 {0}，仅 active 时可生成复盘。' -f $st['state'])
    }
    $tz = $script:AgentTimeZone
    if ([string]::IsNullOrWhiteSpace($LocalDate)) {
        if ($null -ne $tz) {
            $LocalDate = [TimeZoneInfo]::ConvertTimeFromUtc([DateTime]::UtcNow, $tz).ToString('yyyy-MM-dd')
        } else {
            $LocalDate = [DateTime]::UtcNow.ToString('yyyy-MM-dd')
        }
    }
    $pre = Test-AgentDailyReportPreconditions -LocalDate $LocalDate
    $pol = $pre.policy
    if (-not [bool]$pre.ok) {
        throw ('日报前置条件未满足：{0}' -f ([string]::Join('；', @($pre.errors))))
    }
    if ([bool]$pol.require_deepseek) {
        $gate = Get-DeepSeekGate -Use 'recap_writing'
        if (-not $gate.would_send_request) {
            throw ('日报必须通过 DeepSeek 生成，当前不能调用：{0}' -f ($gate.reasons -join '；'))
        }
    }
    $briefing = Build-AgentDailyReportBriefing -LocalDate $LocalDate -JournalRead $pre.journal -NotesRead $pre.notes
    $sys = Get-AgentDailyReportSystemPrompt
    $ai = Invoke-AgentDeepSeekDailyReportComplete -Text $briefing -SystemPrompt $sys -TimeoutSeconds $TimeoutSeconds
    if (-not [bool]$ai.ok) {
        throw ('日报未能通过 DeepSeek 生成：{0}' -f [string]$ai.message)
    }
    $epoch = [int]$st['epoch']
    $rid = ('rep_{0}_e{1}_{2}' -f ($LocalDate.Replace('-', '')), $epoch, [guid]::NewGuid().ToString('N').Substring(0, 8))
    $createdLocal = $LocalDate
    if ($null -ne $tz) {
        $createdLocal = [TimeZoneInfo]::ConvertTimeFromUtc([DateTime]::UtcNow, $tz).ToString('yyyy-MM-dd HH:mm:ss')
    }
    $jDir = [string]$pre.journal.dir
    $jNames = New-Object System.Collections.Generic.List[string]
    foreach ($jp in @($pre.journal.paths)) {
        try { [void]$jNames.Add([System.IO.Path]::GetFileName([string]$jp)) } catch { [void]$jNames.Add([string]$jp) }
    }
    $jList = $(if ($jNames.Count -gt 0) { [string]::Join([string][char]0x3001, $jNames.ToArray()) } else { '(none)' })
    $mtLine = '- ManicTime：未加载摘要函数'
    if (Get-Command -Name Get-AgentManicTimeDailySummary -ErrorAction SilentlyContinue) {
        try {
            $mtH = Get-AgentManicTimeDailySummary -LocalDate $LocalDate
            $mtNote = [string](Get-AgentProperty -Object $mtH -Name 'text' -Default '')
            $hasMt = [bool](Get-AgentProperty -Object $mtH -Name 'has_data_for_date' -Default $false)
            if ($hasMt) {
                $mtFiles = @()
                if ($null -ne $mtH -and $null -ne $mtH.files) { $mtFiles = @($mtH.files) }
                $mtLine = ('- ManicTime：已纳入当天行为摘要（{0}）' -f ([string]::Join([string][char]0x3001, $mtFiles)))
            } else {
                $first = ''
                if (-not [string]::IsNullOrWhiteSpace($mtNote)) {
                    $mtLines = @($mtNote.Split([char]10) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
                    if ($mtLines.Count -gt 0) { $first = [string]$mtLines[0].Trim() }
                }
                $mtLine = ('- ManicTime：{0}' -f $(if ([string]::IsNullOrWhiteSpace($first)) { '投放目录没有当天导出' } else { $first }))
            }
        } catch {
            Write-AgentHost -Level 'WARN' -Message ('Get-AgentManicTimeDailySummary failed: {0}' -f $_.Exception.Message)
            $mtLine = '- ManicTime：摘要读取失败，未纳入'
        }
    }
    $header = @(
        ('# 日终复盘 {0}' -f $LocalDate)
        ''
        ('- 报告 ID：{0}' -f $rid)
        ('- 纪元：{0}' -f $epoch)
        ('- 生成时间（本地）：{0}' -f $createdLocal)
        '- 模型状态：已通过 DeepSeek 生成正文（deepseek-flash）'
        ('- 已读取 journal 目录：{0}' -f $jDir)
        ('- 已读取该目录全部文件：{0}' -f $jList)
        $mtLine
        ''
    ) -join "`n"
    $footer = Get-AgentScoreWindowFooterText
    $md = $header + [string]$ai.message + $footer
    $paths = Get-AgentPaths
    $mdName = ($rid + '.md')
    $mdPath = Join-AgentPath @($paths.ReportsDir, $mdName)
    $bytes = (Get-AgentUtf8 -Bom).GetBytes($md)
    [System.IO.File]::WriteAllBytes($mdPath, $bytes)
    $indexStatus = 'pending'
    $outState = 'pending_feedback'
    $outMessage = '报告已生成。状态转为 pending_feedback，在评分前不会进行新的观察或复盘。'
    if ($NoPendingState) {
        $indexStatus = 'auto'
        $outState = [string]$st['state']
        if ([string]::IsNullOrWhiteSpace($AutoSlot)) {
            $outMessage = '自动报告已由 DeepSeek 生成。监视继续，不等待评分。'
        } else {
            $outMessage = ('自动报告已由 DeepSeek 生成（窗口 {0}）。监视继续，不等待评分。' -f $AutoSlot)
        }
    }
    $index = [ordered]@{
        report_id       = $rid
        epoch           = $epoch
        local_date      = $LocalDate
        created_at_utc  = (Get-AgentUtcNowString)
        markdown_path   = $mdPath
        status          = $indexStatus
        auto_slot       = $(if ([string]::IsNullOrWhiteSpace($AutoSlot)) { $null } else { $AutoSlot })
        generator       = 'deepseek-flash'
        journal_read    = [bool]$pre.journal.ok
        work_notes_read = [bool]$pre.notes.ok
    }
    Append-AgentJsonl -Path $paths.ReportsIndex -Object $index
    if (-not $NoPendingState) {
        $null = Set-AgentRuntimeState -State 'pending_feedback' -PendingReportId $rid
    }
    if ((-not $SkipScoreWindow) -and (Get-Command -Name Start-AgentScoreWindowForReport -ErrorAction SilentlyContinue)) {
        try { Start-AgentScoreWindowForReport -ReportId $rid } catch {
            Write-AgentHost -Level 'WARN' -Message ('Start-AgentScoreWindowForReport failed: {0}' -f $_.Exception.Message)
        }
    }
    return [ordered]@{
        report_id     = $rid
        path          = $mdPath
        state         = $outState
        local_date    = $LocalDate
        auto_slot     = $(if ([string]::IsNullOrWhiteSpace($AutoSlot)) { $null } else { $AutoSlot })
        message       = $outMessage
        generator     = 'deepseek-flash'
    }
}

function Save-AgentPendingAiReport {
    param([string]$LocalDate, [string]$Slot)
    $st = Read-AgentState
    $st['pending_ai_report_date'] = $LocalDate
    $st['pending_ai_report_slot'] = $Slot
    Write-AgentState -State $st
}

function Clear-AgentPendingAiReport {
    $st = Read-AgentState
    $st['pending_ai_report_date'] = $null
    $st['pending_ai_report_slot'] = $null
    Write-AgentState -State $st
}

function Invoke-AgentAutoDailyReportsIfDue {
    $results = New-Object System.Collections.Generic.List[object]
    if (-not (Test-AgentAutoDailyReportEnabled)) { return ,$results.ToArray() }
    $st = Read-AgentState
    if ([string]$st['state'] -ne 'active') { return ,$results.ToArray() }
    Initialize-AgentData
    $tz = Get-AgentScheduleTimeZone
    if ($null -ne $tz) {
        $now = [TimeZoneInfo]::ConvertTimeFromUtc([DateTime]::UtcNow, $tz)
    } else {
        $now = [DateTime]::UtcNow
    }
    $today = $now.ToString('yyyy-MM-dd')
    $mins = (($now.Hour * 60) + $now.Minute)
    $inWindow = $false
    if (Get-Command -Name Test-AgentInDeepSeekCallWindow -ErrorAction SilentlyContinue) {
        $inWindow = [bool](Test-AgentInDeepSeekCallWindow)
    }

    $pendingDate = [string](Get-AgentProperty -Object $st -Name 'pending_ai_report_date' -Default '')
    $pendingSlot = [string](Get-AgentProperty -Object $st -Name 'pending_ai_report_slot' -Default '')
    if (-not [string]::IsNullOrWhiteSpace($pendingDate) -and $inWindow) {
        try {
            $repP = New-AgentAiDailyReport -LocalDate $pendingDate -NoPendingState -AutoSlot $pendingSlot
            Clear-AgentPendingAiReport
            [void]$results.Add($repP)
            Write-AgentHost -Message ('待补的 DeepSeek 日报已写入：{0}' -f $repP.path)
        } catch {
            Write-AgentHost -Level 'WARN' -Message ('待补 DeepSeek 日报失败：{0}' -f $_.Exception.Message)
        }
    }

    foreach ($slot in @(Get-AgentIdleWindowEndSlots)) {
        $label = [string](Get-AgentProperty -Object $slot -Name 'label' -Default '')
        $end = [int](Get-AgentProperty -Object $slot -Name 'end_minutes' -Default -1)
        if ([string]::IsNullOrWhiteSpace($label) -or $end -lt 0) { continue }
        if ($mins -lt $end) { continue }
        if (Get-Command -Name Test-AgentAutoReportDateDone -ErrorAction SilentlyContinue) { if (Test-AgentAutoReportDateDone -LocalDate $today) { continue } }
        if (Test-AgentAutoReportSlotDone -LocalDate $today -Slot $label) { continue }
        $reportDate = Get-AgentReportDateForAutoSlot -Today $today -SlotLabel $label
        try {
            $rep = New-AgentAiDailyReport -LocalDate $reportDate -NoPendingState -AutoSlot $label
            Save-AgentAutoReportSlot -LocalDate $today -Slot $label
            [void]$results.Add($rep)
            Write-AgentHost -Message ('自动报告已写入：{0}' -f $rep.path)
        } catch {
            Write-AgentHost -Level 'WARN' -Message ('自动报告失败（{0}）：{1}' -f $label, $_.Exception.Message)
            $pol = Get-AgentDailyReportPolicy
            if ([bool]$pol.require_deepseek) {
                Save-AgentPendingAiReport -LocalDate $reportDate -Slot $label
            }
        }
    }
    return ,$results.ToArray()
}

