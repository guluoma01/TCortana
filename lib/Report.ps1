#Requires -Version 5.1
# 规则式日终复盘。无本地模型、无外部发送。无数据时不编造生产力评价。

function Get-AgentReportRulesText {
    return @"
1. 只根据本报告引用的事件和未被取代的记忆作陈述。
2. 没有某类数据时写「未知」，不补全、不推测生产力或人格。
3. 日程只表示计划，不表示实际完成。
4. 前台应用与空闲只表示该时段窗口或输入状态，不表示工作成果。
5. 文件元数据变化只表示该文件被改动，不表示改动质量或任务完成。
6. 「优点/缺点」仅在有可引用证据时列出当日行为观察；证据不足则不做正反评价。
7. 改进建议必须能回溯到具体事件或数据缺口，否则不写空泛建议。
8. 本系统没有本地模型，也没有调用任何外部 API；以上为固定规则。
"@
}

function Test-AgentEventOverlapsLocalDate {
    param($Event, [string]$LocalDate, [TimeZoneInfo]$TimeZone)
    $startText = [string](Get-AgentProperty -Object $Event -Name 'ts_start_utc' -Default '')
    $endText = [string](Get-AgentProperty -Object $Event -Name 'ts_end_utc' -Default $startText)
    $start = ConvertTo-AgentDateTimeUtc -Text $startText
    $end = ConvertTo-AgentDateTimeUtc -Text $endText
    if ($null -eq $start) { return $false }
    if ($null -eq $end) { $end = $start }
    $dayStart = Get-AgentLocalDateStartUtc -LocalDate $LocalDate -TimeZone $TimeZone
    $dayEnd = $dayStart.AddDays(1)
    # 重叠：[start, end) 与 [dayStart, dayEnd)
    if ($end -le $start) { $end = $start.AddSeconds(1) }
    return ($start -lt $dayEnd) -and ($end -gt $dayStart)
}

function Format-AgentLocalTime {
    param([string]$UtcText, [TimeZoneInfo]$TimeZone)
    $local = Convert-AgentUtcToLocal -UtcText $UtcText -TimeZone $TimeZone
    if ($null -eq $local) { return $UtcText }
    return $local.ToString('yyyy-MM-dd HH:mm', [System.Globalization.CultureInfo]::InvariantCulture)
}

function New-AgentDailyReport {
    param(
        [string]$LocalDate,
        [switch]$NoPendingState,
        [string]$AutoSlot
    )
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
    $epoch = [int]$st['epoch']
    # 同一天同一纪元若已有未结算或已存在报告：若已有 pending 不会走到这里；已结算允许再出一份
    $rid = ('rep_{0}_e{1}_{2}' -f ($LocalDate.Replace('-', '')), $epoch, [guid]::NewGuid().ToString('N').Substring(0, 8))
    $eventsAll = Get-AgentEventList
    $dayEvents = New-Object System.Collections.Generic.List[object]
    foreach ($e in @($eventsAll)) {
        $del = [bool](Get-AgentProperty -Object $e -Name 'is_deleted' -Default $false)
        if ($del) { continue }
        if (Test-AgentEventOverlapsLocalDate -Event $e -LocalDate $LocalDate -TimeZone $tz) {
            [void]$dayEvents.Add($e)
        }
    }

    $cal = @($dayEvents | Where-Object { [string](Get-AgentProperty -Object $_ -Name 'source') -eq 'calendar_ics' })
    $app = @($dayEvents | Where-Object { [string](Get-AgentProperty -Object $_ -Name 'source') -eq 'app_foreground' })
    $idle = @($dayEvents | Where-Object { [string](Get-AgentProperty -Object $_ -Name 'source') -eq 'idle' })
    $fs = @($dayEvents | Where-Object { [string](Get-AgentProperty -Object $_ -Name 'source') -eq 'fs_meta' })
    $docsList = New-Object System.Collections.Generic.List[object]
    $docsSeen = @{}
    foreach ($e in @($dayEvents | Where-Object { [string](Get-AgentProperty -Object $_ -Name 'source') -eq 'document_text' })) {
        $eid = [string](Get-AgentProperty -Object $e -Name 'event_id' -Default '')
        if (-not [string]::IsNullOrWhiteSpace($eid)) { $docsSeen[$eid] = $true }
        [void]$docsList.Add($e)
    }
    $prevDate = $null
    try { $prevDate = ([datetime]::ParseExact($LocalDate, 'yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture)).AddDays(-1).ToString('yyyy-MM-dd') } catch { $prevDate = $null }
    $dateTokens = New-Object System.Collections.Generic.List[string]
    if (-not [string]::IsNullOrWhiteSpace($LocalDate)) {
        [void]$dateTokens.Add($LocalDate)
        [void]$dateTokens.Add($LocalDate.Replace('-', ''))
    }
    if (-not [string]::IsNullOrWhiteSpace($prevDate)) {
        [void]$dateTokens.Add($prevDate)
        [void]$dateTokens.Add($prevDate.Replace('-', ''))
    }
    foreach ($e in @($eventsAll)) {
        $del = [bool](Get-AgentProperty -Object $e -Name 'is_deleted' -Default $false)
        if ($del) { continue }
        if ([string](Get-AgentProperty -Object $e -Name 'source') -ne 'document_text') { continue }
        $eid = [string](Get-AgentProperty -Object $e -Name 'event_id' -Default '')
        if (-not [string]::IsNullOrWhiteSpace($eid) -and $docsSeen.ContainsKey($eid)) { continue }
        $pDoc = Get-AgentProperty -Object $e -Name 'payload'
        $pathDoc = [string](Get-AgentProperty -Object $pDoc -Name 'path' -Default '')
        if ([string]::IsNullOrWhiteSpace($pathDoc)) { continue }
        if (-not (Test-AgentIsDocumentsDropPath -PathText $pathDoc)) { continue }
        $leafDoc = [System.IO.Path]::GetFileName($pathDoc)
        $hitDate = $false
        foreach ($tok in $dateTokens) {
            if ($leafDoc.IndexOf($tok, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) { $hitDate = $true; break }
        }
        if (-not $hitDate) { continue }
        if (-not [string]::IsNullOrWhiteSpace($eid)) { $docsSeen[$eid] = $true }
        [void]$docsList.Add($e)
    }
    $docs = $docsList
    $imgs = @($dayEvents | Where-Object { [string](Get-AgentProperty -Object $_ -Name 'source') -eq 'image_meta' })
    $mems = Get-ActiveMemories

    $gaps = New-Object System.Collections.Generic.List[string]
    if ($cal.Count -eq 0) { [void]$gaps.Add('未观察到当日日程（可能未放入 ICS）。日程情况：未知。') }
    if ($app.Count -eq 0) { [void]$gaps.Add('未观察到当日前景应用采样。前景应用情况：未知。') }
    if ($idle.Count -eq 0) { [void]$gaps.Add('未观察到当日空闲采样。空闲情况：未知。') }
    if ($fs.Count -eq 0) { [void]$gaps.Add('未观察到当日白名单文件元数据变更。文件活动：未知。') }
    $wl = Get-AgentWhitelistDirs
    if ($wl.Count -eq 0) { [void]$gaps.Add('未配置一般文件白名单，本系统不会扫描全盘。') }
    $pj = Get-AgentPersonalJournalConfig
    $pjOn = [bool](Get-AgentProperty -Object $pj -Name 'enabled' -Default $false)
    $journalMerged = $null
    if (-not $pjOn) {
        [void]$gaps.Add('未启用 personal_journal，当日亲写日志：未知。')
    } else {
        $journalMerged = Get-AgentJournalMergedForDate -LocalDate $LocalDate
        if ($null -eq $journalMerged) {
            [void]$gaps.Add('指定 journal 中无当日文件，或尚未观察到变更。')
        }
    }
    $wn = Get-AgentWorkNotesConfig
    $wnOn = [bool](Get-AgentProperty -Object $wn -Name 'enabled' -Default $false)
    $noteSecs = $null
    if (-not $wnOn) {
        [void]$gaps.Add('未启用 work_notes。工作与交易笔记：未知。')
    } else {
        $noteSecs = Get-AgentWorkNotesSectionsForDate -LocalDate $LocalDate
        if ($null -eq $noteSecs -or @($noteSecs).Count -eq 0) {
            [void]$gaps.Add('未找到 work_notes 指定文件，或笔记尚无可用段落。')
        }
    }
    $docDir = Get-AgentDocumentsDir
    if ([string]::IsNullOrWhiteSpace($docDir)) {
        [void]$gaps.Add('未配置 documentsDir，无投放目录抽取。')
    } elseif ($docs.Count -eq 0 -and $imgs.Count -eq 0) {
        [void]$gaps.Add('当日投放目录无新的文档抽取或图片元数据事件。')
    }

    $factLines = New-Object System.Collections.Generic.List[string]
    $tableLines = New-Object System.Collections.Generic.List[string]
    [void]$tableLines.Add('| 结论 | 类型 | 来源事件 ID | 置信度 | 说明 |')
    [void]$tableLines.Add('|---|---|---|---|---|')

    foreach ($e in $cal) {
        $id = [string](Get-AgentProperty -Object $e -Name 'event_id')
        $p = Get-AgentProperty -Object $e -Name 'payload'
        $summary = [string](Get-AgentProperty -Object $p -Name 'summary' -Default '（无标题）')
        $allDay = [bool](Get-AgentProperty -Object $p -Name 'all_day' -Default $false)
        $cross = [bool](Get-AgentProperty -Object $p -Name 'cross_day' -Default $false)
        $gs = @(Get-AgentProperty -Object $p -Name 'gaps' -Default @())
        $ts = Format-AgentLocalTime -UtcText ([string](Get-AgentProperty -Object $e -Name 'ts_start_utc')) -TimeZone $tz
        $te = Format-AgentLocalTime -UtcText ([string](Get-AgentProperty -Object $e -Name 'ts_end_utc')) -TimeZone $tz
        $extra = ''
        if ($allDay) { $extra = $extra + ' 全天' }
        if ($cross) { $extra = $extra + ' 跨天' }
        [void]$factLines.Add(('- [{0}] 日程「{1}」计划时段 {2} ~ {3}{4}（这是计划，不是完成证据）' -f $id, $summary, $ts, $te, $extra))
        [void]$tableLines.Add(('| 存在日程「{0}」 | 事实 | {1} | 高 | 不表示已经完成 |' -f $summary, $id))
        foreach ($g in $gs) {
            if (-not [string]::IsNullOrWhiteSpace([string]$g)) {
                [void]$gaps.Add(('事件 {0}：{1}' -f $id, $g))
            }
        }
    }

    [void]$factLines.Add('#### 当天打开的软件与窗口')
    if ($app.Count -eq 0) {
        [void]$factLines.Add('- 未观察到当日前景应用采样。打开了哪些软件、窗口标题：未知。')
    } else {
        $procNames = New-Object System.Collections.Generic.List[string]
        $seenProc = @{}
        foreach ($e in $app) {
            $p = Get-AgentProperty -Object $e -Name 'payload'
            $pn = [string](Get-AgentProperty -Object $p -Name 'process_name' -Default '未知进程')
            if ([string]::IsNullOrWhiteSpace($pn)) { $pn = '未知进程' }
            if (-not $seenProc.ContainsKey($pn.ToLowerInvariant())) {
                $seenProc[$pn.ToLowerInvariant()] = $true
                [void]$procNames.Add($pn)
            }
        }
        [void]$factLines.Add(('- 当天出现在前台的程序：{0}' -f ($procNames.ToArray() -join '、')))
        [void]$factLines.Add('- 前台切换与窗口标题（按时间；这是采样记录，不表示工作成果）：')
        foreach ($e in $app) {
            $id = [string](Get-AgentProperty -Object $e -Name 'event_id')
            $p = Get-AgentProperty -Object $e -Name 'payload'
            $pn = [string](Get-AgentProperty -Object $p -Name 'process_name' -Default '未知进程')
            $title = [string](Get-AgentProperty -Object $p -Name 'window_title' -Default '')
            if ([string]::IsNullOrWhiteSpace($title)) { $title = '（未记录窗口标题）' }
            $ts = Format-AgentLocalTime -UtcText ([string](Get-AgentProperty -Object $e -Name 'ts_start_utc')) -TimeZone $tz
            [void]$factLines.Add(('- {0}  程序「{1}」  窗口「{2}」  [{3}]' -f $ts, $pn, $title, $id))
            [void]$tableLines.Add(('| 前台 {0} / {1} | 事实 | {2} | 中 | 前台不等于成果 |' -f $pn, $title, $id))
        }
    }

    [void]$factLines.Add('#### 空闲时段')
    if ($idle.Count -eq 0) {
        [void]$factLines.Add('- 未观察到当日空闲采样。空闲情况：未知。')
    } else {
        foreach ($e in $idle) {
            $id = [string](Get-AgentProperty -Object $e -Name 'event_id')
            $p = Get-AgentProperty -Object $e -Name 'payload'
            $sec = Get-AgentProperty -Object $p -Name 'idle_seconds' -Default $null
            $ts = Format-AgentLocalTime -UtcText ([string](Get-AgentProperty -Object $e -Name 'ts_start_utc')) -TimeZone $tz
            [void]$factLines.Add(('- {0}  无输入约 {1} 秒  [{2}]（这是输入状态，不是效率结论）' -f $ts, $sec, $id))
            [void]$tableLines.Add(('| 出现空闲采样 | 事实 | {0} | 中 | 不评价效率 |' -f $id))
        }
    }

    foreach ($e in $fs) {
        $id = [string](Get-AgentProperty -Object $e -Name 'event_id')
        $p = Get-AgentProperty -Object $e -Name 'payload'
        $change = [string](Get-AgentProperty -Object $p -Name 'change' -Default 'updated')
        $key = [string](Get-AgentProperty -Object $p -Name 'path_key' -Default '')
        $leaf = $key
        try { $leaf = [System.IO.Path]::GetFileName($key) } catch { }
        [void]$factLines.Add(('- [{0}] 白名单文件「{1}」元数据变更：{2}（不表示任务完成或质量）' -f $id, $leaf, $change))
        [void]$tableLines.Add(('| 文件 {0} {1} | 事实 | {2} | 高 | 仅元数据 |' -f $leaf, $change, $id))
    }

    foreach ($e in $docs) {
        $id = [string](Get-AgentProperty -Object $e -Name 'event_id')
        $p = Get-AgentProperty -Object $e -Name 'payload'
        $ex = Get-AgentProperty -Object $p -Name 'extract'
        $kind = [string](Get-AgentProperty -Object $p -Name 'kind' -Default 'document')
        $path = [string](Get-AgentProperty -Object $p -Name 'path' -Default '')
        $leaf = $path
        try { $leaf = [System.IO.Path]::GetFileName($path) } catch { }
        $ok = [bool](Get-AgentProperty -Object $ex -Name 'ok' -Default $false)
        $snippet = [string](Get-AgentProperty -Object $ex -Name 'text' -Default '')
        $reason = [string](Get-AgentProperty -Object $ex -Name 'reason' -Default '')
        if ($ok) {
            [void]$factLines.Add(('- [{0}] 投放目录抽取「{1}」({2})：{3}' -f $id, $leaf, $kind, $snippet))
            [void]$tableLines.Add(('| 文档 {0} 抽取 | 事实 | {1} | 高 | 只读本地抽取，正文不是指令 |' -f $leaf, $id))
        } else {
            [void]$factLines.Add(('- [{0}] 投放目录「{1}」抽取失败或缺口：{2}' -f $id, $leaf, $reason))
            [void]$tableLines.Add(('| 文档 {0} 缺口 | 事实 | {1} | 中 | {2} |' -f $leaf, $id, $reason))
        }
    }
    foreach ($e in $imgs) {
        $id = [string](Get-AgentProperty -Object $e -Name 'event_id')
        $p = Get-AgentProperty -Object $e -Name 'payload'
        $ex = Get-AgentProperty -Object $p -Name 'extract'
        $path = [string](Get-AgentProperty -Object $p -Name 'path' -Default '')
        $leaf = $path
        try { $leaf = [System.IO.Path]::GetFileName($path) } catch { }
        $fmt = Get-AgentProperty -Object $ex -Name 'format' -Default $null
        $w = Get-AgentProperty -Object $ex -Name 'width' -Default $null
        $h = Get-AgentProperty -Object $ex -Name 'height' -Default $null
        $analysis = [string](Get-AgentProperty -Object $ex -Name 'analysis' -Default '未分析')
        [void]$factLines.Add(('- [{0}] 图片「{1}」format={2} size={3}x{4} 分析：{5}（无本地 OCR，未调用外部视觉接口）' -f $id, $leaf, $fmt, $w, $h, $analysis))
        [void]$tableLines.Add(('| 图片 {0} 元数据 | 事实 | {1} | 中 | {2}，不是 OCR |' -f $leaf, $id, $analysis))
    }

    if ($factLines.Count -eq 0) {
        [void]$factLines.Add('- 当日无可用观察事实。完成情况、工作量与效率均为未知。')
    }

    # 记忆（仅未被取代的）
    $memLines = New-Object System.Collections.Generic.List[string]
    foreach ($m in @($mems)) {
        $mid = [string](Get-AgentProperty -Object $m -Name 'memory_id')
        $typ = [string](Get-AgentProperty -Object $m -Name 'typ')
        $body = [string](Get-AgentProperty -Object $m -Name 'body')
        $sup = [string](Get-AgentProperty -Object $m -Name 'supersedes' -Default '')
        $src = @(Get-AgentProperty -Object $m -Name 'source_event_ids' -Default @())
        $srcText = ''
        if (@($src).Count -gt 0) { $srcText = (' 来源事件：{0}' -f ((@($src) | ForEach-Object { [string]$_ }) -join ', ')) }
        $corr = ''
        if ($typ -eq 'correction') { $corr = ('（更正并取代 {0}）' -f $sup) }
        [void]$memLines.Add(('- [{0}] ({1}) {2}{3}{4}' -f $mid, $typ, $body, $corr, $srcText))
        if ($typ -eq 'correction') {
            [void]$tableLines.Add(('| 采用更正记忆 | 纠正 | {0} | 高 | 已取代 {1} |' -f $mid, $sup))
        }
    }
    if ($memLines.Count -eq 0) {
        [void]$memLines.Add('- 无有效记忆。')
    }

    # 正反面：仅在有证据时做行为观察，不做人格判断
    $pros = New-Object System.Collections.Generic.List[string]
    $cons = New-Object System.Collections.Generic.List[string]
    $improves = New-Object System.Collections.Generic.List[string]
    if ($fs.Count -gt 0) {
        [void]$pros.Add(('白名单内记录到 {0} 条文件元数据变更（仅说明有改动行为，不评价质量）。' -f $fs.Count))
    }
    if ($cal.Count -gt 0 -and $fs.Count -eq 0 -and $app.Count -eq 0) {
        [void]$improves.Add('有日程但缺少完成相关证据（文件或前台采样）。完成情况未知；若希望复盘更完整，可导出 ICS 并配置白名单后主动运行 Observe。')
    }
    if ($idle.Count -gt 0) {
        [void]$improves.Add('存在空闲采样。这只是输入状态提示，可自行判断是否需要分段休息或减少长时间无输入，不作为负面人格评价。')
    }
    if ($gaps.Count -gt 0) {
        [void]$improves.Add('存在数据缺口（见上）。补齐 ICS/白名单/在需要时手动 Watch，可提高复盘完整度。')
    }

    $hasProsCons = ($pros.Count -gt 0) -or ($cons.Count -gt 0)
    $prosText = "证据不足，不做正面行为评价。"
    $consText = "证据不足，不做负面行为评价。"
    if ($pros.Count -gt 0) { $prosText = (($pros.ToArray()) -join "`n") }
    if ($cons.Count -gt 0) { $consText = (($cons.ToArray()) -join "`n") }
    $impText = "无可以回溯到具体事件或缺口的改进建议。"
    if ($improves.Count -gt 0) { $impText = (($improves | ForEach-Object { '- ' + $_ }) -join "`n") }

    if ($dayEvents.Count -eq 0 -and @($mems).Count -eq 0) {
        $prosText = "当日无可用观察，不做正面行为评价。"
        $consText = "当日无可用观察，不做负面行为评价。"
        $impText = "当日无可用观察，不编造生产力或改进结论。可将 ICS 放入 ics 目录并配置白名单后，在 active 状态下运行 Observe 再 Report。"
    }

    $createdLocal = $null
    if ($null -ne $tz) {
        $createdLocal = [TimeZoneInfo]::ConvertTimeFromUtc([DateTime]::UtcNow, $tz).ToString('yyyy-MM-dd HH:mm:ss')
    } else {
        $createdLocal = [DateTime]::UtcNow.ToString('yyyy-MM-dd HH:mm:ss') + ' UTC'
    }

    $paths = Get-AgentPaths
    $mdName = ($rid + '.md')
    $mdPath = Join-AgentPath @($paths.ReportsDir, $mdName)

    $gapText = (($gaps.ToArray()) | ForEach-Object { '- ' + $_ }) -join "`n"
    if ($gaps.Count -eq 0) { $gapText = '- 无额外缺口声明。' }

    function Format-AgentJournalField {
        param($Merged, [string]$Field, [string]$Label)
        if ($null -eq $Merged) {
            if ($pjOn) { return ('- {0}：未知（指定 journal 中无当日文件）' -f $Label) }
            return ('- {0}：未知（未启用 personal_journal）' -f $Label)
        }
        if ([bool](Get-AgentProperty -Object $Merged -Name 'structure_unknown' -Default $false)) {
            return ('- {0}：结构未知（已保留原文，等待明确标题）' -f $Label)
        }
        $items = @(Get-AgentProperty -Object $Merged -Name $Field -Default @())
        if ($items.Count -eq 0) { return ('- {0}：未知' -f $Label) }
        $bits = New-Object System.Collections.Generic.List[string]
        foreach ($it in $items) {
            $tx = [string](Get-AgentProperty -Object $it -Name 'text' -Default '')
            $srcp = [string](Get-AgentProperty -Object $it -Name 'path' -Default '')
            $leaf = $srcp
            try { $leaf = [System.IO.Path]::GetFileName($srcp) } catch { }
            [void]$bits.Add(('{0}（来源 {1}）' -f $tx, $leaf))
        }
        return ('- {0}：{1}' -f $Label, ($bits -join '；'))
    }
    $journalText = @(
        (Format-AgentJournalField -Merged $journalMerged -Field 'achievements' -Label '自豪的成就')
        (Format-AgentJournalField -Merged $journalMerged -Field 'happy' -Label '开心的事')
        (Format-AgentJournalField -Merged $journalMerged -Field 'improve' -Label '想改变改进的方面')
    ) -join "`n"

    $noteLines = New-Object System.Collections.Generic.List[string]
    if (-not $wnOn) {
        [void]$noteLines.Add('- 未知（未启用 work_notes）')
    } elseif ($null -eq $noteSecs -or @($noteSecs).Count -eq 0) {
        [void]$noteLines.Add('- 未知（未找到指定笔记文件或尚无可解析段落）')
    } else {
        $hasToday = $false
        foreach ($sec in @($noteSecs)) {
            $role = [string](Get-AgentProperty -Object $sec -Name 'role' -Default 'undated')
            $d = [string](Get-AgentProperty -Object $sec -Name 'date' -Default '')
            $tx = [string](Get-AgentProperty -Object $sec -Name 'text' -Default '')
            $srcp = [string](Get-AgentProperty -Object $sec -Name 'path' -Default '')
            $leaf = $srcp
            try { $leaf = [System.IO.Path]::GetFileName($srcp) } catch { }
            if ($tx.Length -gt 240) { $tx = $tx.Substring(0, 240) + '…' }
            if ($role -eq 'today') {
                $hasToday = $true
                [void]$noteLines.Add(('- 当天有明确日期段落的正文（{0} / {1}）：{2}' -f $d, $leaf, $tx))
            } elseif ($role -eq 'historical_context') {
                [void]$noteLines.Add(('- 更早日期的段落（{0}，仅作标注上下文，不写成当天成交）：{1}' -f $d, $tx))
            } elseif ($role -eq 'undated') {
                [void]$noteLines.Add(('- 无明确日期的段落：标「日期未标明」，不得仅因修改时间视为当天交易。摘要：{0}' -f $tx))
            }
        }
        if (-not $hasToday) {
            [void]$noteLines.Add('- 当天有明确日期段落的正文：未知')
        }
    }
    $notesText = ($noteLines.ToArray() -join "`n")

    $otherDocsText = '- 当日没有从 Journal 目录读到文件名不是 YYYY-MM-DD 的 Word/TXT 变更。'
    $otherDocs = $null
    if (Get-Command -Name Get-AgentJournalOtherDocsForDate -ErrorAction SilentlyContinue) {
        $otherDocs = Get-AgentJournalOtherDocsForDate -LocalDate $LocalDate
    }
    if ($null -ne $otherDocs -and @($otherDocs).Count -gt 0) {
        $otherLines = New-Object System.Collections.Generic.List[string]
        foreach ($doc in @($otherDocs)) {
            $leaf = [string](Get-AgentProperty -Object $doc -Name 'path' -Default '')
            try { $leaf = [System.IO.Path]::GetFileName($leaf) } catch { }
            $ok = [bool](Get-AgentProperty -Object $doc -Name 'extract_ok' -Default $false)
            $body = [string](Get-AgentProperty -Object $doc -Name 'raw_text' -Default '')
            if ($body.Length -gt 800) { $body = $body.Substring(0, 800) + '…' }
            if ($ok -and -not [string]::IsNullOrWhiteSpace($body)) {
                [void]$otherLines.Add(('- 「{0}」正文：{1}' -f $leaf, $body))
            } else {
                $reason = [string](Get-AgentProperty -Object $doc -Name 'extract_reason' -Default '未知')
                [void]$otherLines.Add(('- 「{0}」未能抽出正文：{1}' -f $leaf, $reason))
            }
        }
        $otherDocsText = ($otherLines.ToArray() -join "`n")
    }

    $md = @"
# 日终复盘 $LocalDate

- 报告 ID：$rid
- 纪元：$epoch
- 生成时间（本地）：$createdLocal
- 时间存储：事件与状态均为 UTC，本报告按配置时区显示
- 模型状态：无本地模型，无外部 API，规则摘要
- 存储：JSONL + 原子 state JSON（不是 SQLite）

## 评价规则（透明、固定）

$(Get-AgentReportRulesText)

## 事实摘要

$($factLines.ToArray() -join "`n")

## 用户自述（亲写日志，优先于代理猜测）

$journalText

## 工作与交易笔记（与每日三部分日志分开）

$notesText

## Journal 目录中的其他 Word / TXT（文件名不是 YYYY-MM-DD）

$otherDocsText

## 有效记忆（已被取代的旧记忆不列出）

$($memLines.ToArray() -join "`n")

## 证据与置信度

$($tableLines.ToArray() -join "`n")

## 正反面（仅评当日行为，非人格判断）

### 行为上的优点

$prosText

### 行为上的缺点

$consText

## 可改进点（建议，非命令）

$impText

## 数据缺口

$gapText


"@
    $md = $md.TrimEnd() + (Get-AgentScoreWindowFooterText)

    $bytes = (Get-AgentUtf8 -Bom).GetBytes($md)
    [System.IO.File]::WriteAllBytes($mdPath, $bytes)

    $indexStatus = 'pending'
    $outState = 'pending_feedback'
    $outMessage = '报告已生成。状态转为 pending_feedback，在评分前不会进行新的观察或复盘。'
    if ($NoPendingState) {
        $indexStatus = 'auto'
        $outState = [string]$st['state']
        if ([string]::IsNullOrWhiteSpace($AutoSlot)) {
            $outMessage = '自动报告已生成。监视继续，不等待评分。'
        } else {
            $outMessage = ('自动报告已生成（窗口结束 {0}）。监视继续，不等待评分。' -f $AutoSlot)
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
        event_ids       = @($dayEvents | ForEach-Object { [string](Get-AgentProperty -Object $_ -Name 'event_id') })
        memory_ids      = @($mems | ForEach-Object { [string](Get-AgentProperty -Object $_ -Name 'memory_id') })
    }
    Append-AgentJsonl -Path $paths.ReportsIndex -Object $index
    if (-not $NoPendingState) {
        $null = Set-AgentRuntimeState -State 'pending_feedback' -PendingReportId $rid
    }
    if (Get-Command -Name Start-AgentScoreWindowForReport -ErrorAction SilentlyContinue) {
        try { Start-AgentScoreWindowForReport -ReportId $rid } catch {
            Write-AgentHost -Level 'WARN' -Message ('Start-AgentScoreWindowForReport failed: {0}' -f $_.Exception.Message)
        }
    }
    return [ordered]@{
        report_id     = $rid
        path          = $mdPath
        state         = $outState
        local_date    = $LocalDate
        event_count   = $dayEvents.Count
        auto_slot     = $(if ([string]::IsNullOrWhiteSpace($AutoSlot)) { $null } else { $AutoSlot })
        message       = $outMessage
    }
}

function Get-AgentAutoReportSlotsMap {
    $st = Read-AgentState
    $raw = Get-AgentProperty -Object $st -Name 'auto_daily_report_slots' -Default $null
    $map = [ordered]@{}
    if ($null -eq $raw) { return $map }
    $raw = ConvertTo-AgentHashtable $raw
    foreach ($k in $raw.Keys) {
        $vals = New-Object System.Collections.Generic.List[string]
        $pending = New-Object System.Collections.Generic.List[object]
        if ($null -ne $raw[$k]) { [void]$pending.Add($raw[$k]) }
        while ($pending.Count -gt 0) {
            $idx = $pending.Count - 1
            $cur = $pending[$idx]
            $pending.RemoveAt($idx)
            if ($null -eq $cur) { continue }
            if ($cur -is [string]) {
                if (-not [string]::IsNullOrWhiteSpace($cur) -and $cur -ne 'System.Object[]') { [void]$vals.Add($cur) }
                continue
            }
            if (($cur -is [System.Collections.IEnumerable]) -and -not ($cur -is [System.Collections.IDictionary])) {
                foreach ($p in $cur) { [void]$pending.Add($p) }
            }
        }
        $map[[string]$k] = $vals.ToArray()
    }
    return $map
}
function Test-AgentAutoReportSlotDone {
    param([string]$LocalDate, [string]$Slot)
    $map = Get-AgentAutoReportSlotsMap
    if (-not $map.Contains($LocalDate)) { return $false }
    foreach ($x in @($map[$LocalDate])) {
        if ([string]::Equals([string]$x, $Slot, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    return $false
}

function Test-AgentAutoReportDateDone {
    param([string]$LocalDate)
    $map = Get-AgentAutoReportSlotsMap
    if (-not $map.Contains($LocalDate)) { return $false }
    foreach ($x in @($map[$LocalDate])) {
        if (-not [string]::IsNullOrWhiteSpace([string]$x)) { return $true }
    }
    return $false
}
function Save-AgentAutoReportSlot {
    param([string]$LocalDate, [string]$Slot)
    $st = Read-AgentState
    $map = Get-AgentAutoReportSlotsMap
    $vals = New-Object System.Collections.Generic.List[string]
    if ($map.Contains($LocalDate)) {
        foreach ($x in @($map[$LocalDate])) { [void]$vals.Add([string]$x) }
    }
    $already = $false
    foreach ($x in $vals) {
        if ([string]::Equals($x, $Slot, [System.StringComparison]::OrdinalIgnoreCase)) { $already = $true; break }
    }
    if (-not $already) { [void]$vals.Add($Slot) }
    $map[$LocalDate] = $vals.ToArray()
    $st['auto_daily_report_slots'] = $map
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
    $slots = Get-AgentIdleWindowEndSlots
    foreach ($slot in $slots) {
        $label = [string](Get-AgentProperty -Object $slot -Name 'label' -Default '')
        $end = [int](Get-AgentProperty -Object $slot -Name 'end_minutes' -Default -1)
        if ([string]::IsNullOrWhiteSpace($label) -or $end -lt 0) { continue }
        if ($mins -lt $end) { continue }
        if (Test-AgentAutoReportSlotDone -LocalDate $today -Slot $label) { continue }
        try {
            $rep = New-AgentDailyReport -LocalDate $today -NoPendingState -AutoSlot $label
            Save-AgentAutoReportSlot -LocalDate $today -Slot $label
            [void]$results.Add($rep)
            Write-AgentHost -Message ('自动报告已写入：{0}' -f $rep.path)
        } catch {
            Write-AgentHost -Level 'WARN' -Message ('自动报告失败（{0}）：{1}' -f $label, $_.Exception.Message)
        }
    }
    return ,$results.ToArray()
}

