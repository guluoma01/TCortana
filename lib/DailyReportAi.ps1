#Requires -Version 5.1
# Daily-report prerequisites: read the diary and the financial or work notes in the journal/Journey directory, then have DeepSeek write the body.
# Do not substitute a local paste of code, URLs, or raw data for the summary. Do not print secrets.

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
        $result['message'] = 'The journal/Journey directory is not configured.'
        return $result
    }
    if (-not (Test-Path -LiteralPath $dir)) {
        $result['message'] = 'The journal/Journey directory does not exist.'
        return $result
    }
    $result['dir_ok'] = $true
    $files = @()
    try { if (Get-Command -Name Get-AgentJournalFilePaths -ErrorAction SilentlyContinue) { $files = @(Get-AgentJournalFilePaths -Directory $dir) } else { $files = [System.IO.Directory]::GetFiles($dir) } } catch {
        $result['message'] = 'The journal/Journey directory cannot be read.'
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
        $result['message'] = ('The directory was read, but there is no diary file for {0}.' -f $LocalDate)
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
        $result['message'] = 'The diary file exists, but its body could not be extracted.'
        return $result
    }
    $result['ok'] = $true
    $result['message'] = 'The diary file was read.'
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
        $result['message'] = 'The financial ledger or work-notes file was not found.'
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
        $result['message'] = 'The financial ledger file exists, but its body could not be extracted.'
        return $result
    }
    $result['ok'] = $true
    $result['message'] = 'The financial ledger file was read.'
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
    if ($ts.TotalHours -ge 1) { return ('{0}h {1}m' -f [int][math]::Floor($ts.TotalHours), $ts.Minutes) }
    if ($ts.TotalMinutes -ge 1) { return ('{0}m' -f [int][math]::Round($ts.TotalMinutes)) }
    return ('{0}s' -f [int][math]::Round($ts.TotalSeconds))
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
        $result['message'] = 'The drop folder does not exist, so the ManicTime export cannot be read.'
        $result['text'] = $result['message']
        return $result
    }
    $paths = @()
    try { $paths = [System.IO.Directory]::GetFiles($dir, 'ManicTime-*.xlsx') } catch { $paths = @() }
    if ($paths.Count -eq 0) {
        $result['ok'] = $true
        $result['message'] = 'The drop folder has no ManicTime xlsx export.'
        $result['text'] = $result['message']
        return $result
    }
    if (-not (Get-Command -Name Get-AgentXlsxExtract -ErrorAction SilentlyContinue)) {
        $result['message'] = 'Local xlsx parsing is unavailable, so ManicTime cannot be read.'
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
                # Also match original Chinese ManicTime column titles.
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
        $avail = '(none)'
        if ($result['export_dates'].Count -gt 0) { $avail = [string]::Join('、', @($result['export_dates'])) }
        $files = if ($usedFiles.Count -gt 0) { [string]::Join(', ', $usedFiles.ToArray()) } else { '(none)' }
        [void]$sb.AppendLine(('The drop folder has no ManicTime export rows for {0}. Export dates seen: {1}. Files: {2}. Do not describe another date as this day.' -f $LocalDate, $avail, $files))
        $result['text'] = $sb.ToString().TrimEnd()
        $result['message'] = 'no-rows-for-date'
        return $result
    }

    $result['has_data_for_date'] = $true
    [void]$sb.AppendLine(('ManicTime local summary for {0} (parsed on this machine, not the raw table):' -f $LocalDate))
    if ($null -ne $minStart) {
        $span = $minStart.ToString('HH:mm')
        if ($null -ne $maxEnd) { $span = $span + '-' + $maxEnd.ToString('HH:mm') }
        [void]$sb.AppendLine(('Recorded span: {0}; segments: {1}; total duration: {2}.' -f $span, $segCount, (Format-AgentDurationShort -Seconds $totalSec)))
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
                    $title = (', for example "{0}"' -f $t)
                }
            }
            [void]$parts.Add(('{0} {1}{2}' -f $a.process, (Format-AgentDurationShort -Seconds $a.seconds), $title))
        }
        [void]$sb.AppendLine(('Main processes: {0}.' -f ([string]::Join('; ', $parts.ToArray()))))
    }
    $topDocs = @($docs.Values | Sort-Object { $_.seconds } -Descending | Select-Object -First 6)
    if ($topDocs.Count -gt 0) {
        $dparts = New-Object System.Collections.Generic.List[string]
        foreach ($d in $topDocs) {
            $n = [string]$d.name
            if ($n.Length -gt 50) { $n = $n.Substring(0, 50) + '...' }
            [void]$dparts.Add(('{0}（{1}）' -f $n, (Format-AgentDurationShort -Seconds $d.seconds)))
        }
        [void]$sb.AppendLine(('Document and page activity: {0}.' -f ([string]::Join('; ', $dparts.ToArray()))))
    }
    [void]$sb.AppendLine('Summarize the day from this. Do not paste the raw table or a long list.')
    $text = $sb.ToString().TrimEnd()
    if ($text.Length -gt 1200) { $text = $text.Substring(0, 1200).TrimEnd() + '...' }
    $result['text'] = $text
    $result['message'] = 'ok'
    return $result
}

function Get-AgentDailyReportSystemPrompt {
    $lines = @(
        'You are the user''s daily review assistant. First understand the user''s goal for the day. Read the excerpt of every file in the journal directory, and the topic sections provided separately for the personal essay (about the user) and the worldview essay (about the world). Then write a useful daily report in English. Do not paste code, URLs, or raw data as the body. Do not invent facts that the material does not support. Do not decide permissions or life-or-death. Do not put suggestions in the Score entry section or in the window score fields.',
        '',
        'Body structure:',
        '1. Understanding the goal',
        '2. What happened today (if the material includes a local ManicTime behavior summary, summarize the day from it; if there is no export for this date, say so, and do not describe another date as today)',
        '3. Points from the journal directory (cover every file)',
        '4. Gaps and follow-ups',
        '5. Candid suggestions: using the essay about the user, the essay about the world, and the journal, choose only the most important points and write candid, fair, sincere suggestions. Keep them few. Do not turn them into a checklist, do not lecture, and do not flatter. Every point must be supported by that material. Do not invent books, quotations, people, or diary facts. If an essay is still only a heading skeleton, or there is not enough evidence, omit this section or write one cautious sentence. Do not invent.'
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
            $sentinel = '(Not enough evidence yet)'
            # Original empty-section placeholder, fullwidth parentheses, so older essays still count as empty.
            $legacy = [string][char]0xFF08 + '暂无足够依据' + [string][char]0xFF09
            if ($t.Length -gt 0 -and $t -ne $sentinel -and $t -ne $legacy) { return $true }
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
    [void]$headerSb.AppendLine(('Review date: {0}' -f $LocalDate))
    [void]$headerSb.AppendLine('First understand the user goal and own words for the day, then write a useful daily report in English. Do not paste code, URLs, or raw data as the body. Do not invent unsupported facts. Do not put a full book PDF or drop-folder original into the suggestions. For the worldview, use only the distilled topic sections.')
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
        [void]$headerSb.AppendLine('[Suggestions] The material is thin (the personal essay and the worldview essay are still heading skeletons, or there is no diary to rely on). Omit the suggestions section, or write one cautious sentence. Do not invent.')
    } else {
        $parts = New-Object System.Collections.Generic.List[string]
        if ($coreHas) { [void]$parts.Add('the personal essay') }
        if ($worldHas) { [void]$parts.Add('the worldview essay') }
        if ($journalHas) { [void]$parts.Add('the journal excerpts') }
        $src = [string]::Join('、', $parts.ToArray())
        $line = '[Suggestions] Using only what is actually in {0}, choose the most important points and write candid, fair, sincere suggestions. Keep them few. Do not lecture and do not flatter. Every point must be supported by that material. Do not invent books, quotations, people, or diary facts. Do not put suggestions in the Score entry section or in the window score fields.' -f $src
        if (-not $coreHas) { $line = $line + ' The personal essay does not yet have enough topic sections. Do not pretend it supplied evidence.' }
        if (-not $worldHas) { $line = $line + ' The worldview essay does not yet have enough topic sections. Do not invent books or quotations.' }
        [void]$headerSb.AppendLine($line)
    }
    [void]$headerSb.AppendLine('')

    $coreBlock = ''
    if (Get-Command -Name Get-AgentCoreMemoryBriefingSegments -ErrorAction SilentlyContinue) {
        try {
            $memBrief = [string](Get-AgentCoreMemoryBriefingSegments)
            if (-not [string]::IsNullOrWhiteSpace($memBrief)) {
                $coreBlock = '[Long-term memory (by topic section; do not paste the whole essay)]' + "`n" + $memBrief.TrimEnd()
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
                $worldBlock = '[Worldview memory (by topic section; do not paste the whole essay)]' + "`n" + $worldBrief.TrimEnd()
            }
        } catch {
            Write-AgentHost -Level 'WARN' -Message ('Get-AgentWorldMemoryBriefingSegments failed: {0}' -f $_.Exception.Message)
        }
    }

    $jSb = New-Object System.Text.StringBuilder
    [void]$jSb.AppendLine('[Diary in the user''s own words]')
    if ($null -eq $JournalRead -or -not [bool]$JournalRead.dir_ok) {
        [void]$jSb.AppendLine('The directory is not available.')
    } elseif (-not [bool]$JournalRead.has_file) {
        [void]$jSb.AppendLine(('No diary file was found for {0}.' -f $LocalDate))
    } elseif (-not [bool]$JournalRead.extract_ok) {
        [void]$jSb.AppendLine('The diary file body could not be extracted.')
    } else {
        $merged = $JournalRead.merged
        if ($null -ne $merged -and -not [bool](Get-AgentProperty -Object $merged -Name 'structure_unknown' -Default $true)) {
            $ach = [string](Get-AgentProperty -Object $merged -Name 'achievements' -Default '')
            $hap = [string](Get-AgentProperty -Object $merged -Name 'happy' -Default '')
            $imp = [string](Get-AgentProperty -Object $merged -Name 'improve' -Default '')
            if (-not [string]::IsNullOrWhiteSpace($ach)) { [void]$jSb.AppendLine(('Proud achievements: {0}' -f $ach)) }
            if (-not [string]::IsNullOrWhiteSpace($hap)) { [void]$jSb.AppendLine(('Happy moments: {0}' -f $hap)) }
            if (-not [string]::IsNullOrWhiteSpace($imp)) { [void]$jSb.AppendLine(('What I want to change: {0}' -f $imp)) }
        }
        $raw = [string]$JournalRead.raw_text
        if (-not [string]::IsNullOrWhiteSpace($raw)) {
            [void]$jSb.AppendLine('Diary excerpt:')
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
                $mtBlock = '[ManicTime behavior summary for the day (parsed on this machine; do not paste the raw table)]' + "`n" + $mtText.TrimEnd()
            }
        } catch {
            Write-AgentHost -Level 'WARN' -Message ('Get-AgentManicTimeDailySummary failed: {0}' -f $_.Exception.Message)
            $mtBlock = '[ManicTime behavior summary for the day] The read failed. The day pattern is unknown. Do not invent it.'
        }
    }

    $oSb = New-Object System.Text.StringBuilder
    [void]$oSb.AppendLine('[Observation summary for the day (supporting only; do not paste it wholesale)]')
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
    if ($proc.Count -gt 0) { [void]$oSb.AppendLine(('Programs opened: {0}' -f ([string]::Join(', ', $proc.ToArray())))) }
    else { [void]$oSb.AppendLine('No foreground-app samples were observed for the day.') }
    [void]$oSb.AppendLine(('Calendar events: {0}; idle samples: {1}' -f $calCount, $idleCount))
    if ($docNames.Count -gt 0) { [void]$oSb.AppendLine(('Drop-folder file names (do not expand the originals): {0}' -f ([string]::Join(', ', $docNames.ToArray())))) }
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
        return [ordered]@{ ok = $false; sent = $false; status = $gate.status; message = ('DeepSeek was not called: {0}' -f ($gate.reasons -join '; ')) }
    }
    $body = New-DeepSeekChatBody -Model $gate.model -SystemPrompt $SystemPrompt -Text $Text
    try {
        $raw = Invoke-DeepSeekHttpPost -Endpoint $gate.endpoint -BodyJson $body -TimeoutSeconds $TimeoutSeconds
    } catch {
        return [ordered]@{ ok = $false; sent = $true; status = 'error'; message = ('DeepSeek request failed: {0}' -f $_.Exception.Message) }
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
        return [ordered]@{ ok = $false; sent = $true; status = 'empty'; message = 'DeepSeek returned empty content.' }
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
        throw ('The current state is {0}. A review can be generated only while active.' -f $st['state'])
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
        throw ('Daily report prerequisites were not met: {0}' -f ([string]::Join('; ', @($pre.errors))))
    }
    if ([bool]$pol.require_deepseek) {
        $gate = Get-DeepSeekGate -Use 'recap_writing'
        if (-not $gate.would_send_request) {
            throw ('The daily report must be generated by DeepSeek, and it cannot be called right now: {0}' -f ($gate.reasons -join '; '))
        }
    }
    $briefing = Build-AgentDailyReportBriefing -LocalDate $LocalDate -JournalRead $pre.journal -NotesRead $pre.notes
    $sys = Get-AgentDailyReportSystemPrompt
    $ai = Invoke-AgentDeepSeekDailyReportComplete -Text $briefing -SystemPrompt $sys -TimeoutSeconds $TimeoutSeconds
    if (-not [bool]$ai.ok) {
        throw ('The daily report could not be generated by DeepSeek: {0}' -f [string]$ai.message)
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
    $mtLine = '- ManicTime: summary function was not loaded'
    if (Get-Command -Name Get-AgentManicTimeDailySummary -ErrorAction SilentlyContinue) {
        try {
            $mtH = Get-AgentManicTimeDailySummary -LocalDate $LocalDate
            $mtNote = [string](Get-AgentProperty -Object $mtH -Name 'text' -Default '')
            $hasMt = [bool](Get-AgentProperty -Object $mtH -Name 'has_data_for_date' -Default $false)
            if ($hasMt) {
                $mtFiles = @()
                if ($null -ne $mtH -and $null -ne $mtH.files) { $mtFiles = @($mtH.files) }
                $mtLine = ('- ManicTime: today''s behavior summary was included ({0})' -f ([string]::Join(', ', $mtFiles)))
            } else {
                $first = ''
                if (-not [string]::IsNullOrWhiteSpace($mtNote)) {
                    $mtLines = @($mtNote.Split([char]10) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
                    if ($mtLines.Count -gt 0) { $first = [string]$mtLines[0].Trim() }
                }
                $mtLine = ('- ManicTime: {0}' -f $(if ([string]::IsNullOrWhiteSpace($first)) { 'the drop folder has no export for this day' } else { $first }))
            }
        } catch {
            Write-AgentHost -Level 'WARN' -Message ('Get-AgentManicTimeDailySummary failed: {0}' -f $_.Exception.Message)
            $mtLine = '- ManicTime: the summary could not be read and was left out'
        }
    }
    $header = @(
        ('# End-of-day review {0}' -f $LocalDate)
        ''
        ('- Report ID: {0}' -f $rid)
        ('- Epoch: {0}' -f $epoch)
        ('- Generated (local): {0}' -f $createdLocal)
        '- Model status: body generated by DeepSeek (deepseek-flash)'
        ('- Journal directory read: {0}' -f $jDir)
        ('- Every file in that directory was read: {0}' -f $jList)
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
    $outMessage = 'Report generated. State is now pending_feedback. No new observation or review until it is scored.'
    if ($NoPendingState) {
        $indexStatus = 'auto'
        $outState = [string]$st['state']
        if ([string]::IsNullOrWhiteSpace($AutoSlot)) {
            $outMessage = 'Automatic report was generated by DeepSeek. Watch continues and does not wait for a score.'
        } else {
            $outMessage = ('Automatic report was generated by DeepSeek (window {0}). Watch continues and does not wait for a score.' -f $AutoSlot)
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
            Write-AgentHost -Message ('Deferred DeepSeek daily report written: {0}' -f $repP.path)
        } catch {
            Write-AgentHost -Level 'WARN' -Message ('Deferred DeepSeek daily report failed: {0}' -f $_.Exception.Message)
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
            Write-AgentHost -Message ('Automatic report written: {0}' -f $rep.path)
        } catch {
            Write-AgentHost -Level 'WARN' -Message ('Automatic report failed ({0}): {1}' -f $label, $_.Exception.Message)
            $pol = Get-AgentDailyReportPolicy
            if ([bool]$pol.require_deepseek) {
                Save-AgentPendingAiReport -LocalDate $reportDate -Slot $label
            }
        }
    }
    return ,$results.ToArray()
}

