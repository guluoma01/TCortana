#Requires -Version 5.1
# Rule-based end-of-day review. No local model and no external send. When data is missing, do not invent a productivity judgment.

function Get-AgentReportRulesText {
    return @"
1. State only what the events cited in this report, and memories that have not been superseded, support.
2. When a kind of data is missing, write "unknown". Do not fill it in, and do not infer productivity or personality.
3. A calendar entry is a plan. It is not evidence that the work was done.
4. Foreground apps and idle time describe the window or input state in that period, not work output.
5. A file-metadata change means that file was modified. It does not judge the change or mean a task was finished.
6. "Strengths / weaknesses" list only that day's observable behavior when there is evidence to cite. If the evidence is thin, do not make a positive or negative judgment.
7. An improvement suggestion must trace back to a specific event or a data gap. Otherwise do not write a vague suggestion.
8. This system has no local model and did not call any external API. The rules above are fixed.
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
    # Overlap of [start, end) with [dayStart, dayEnd)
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
    $epoch = [int]$st['epoch']
    # Same day and epoch: a pending report never reaches here; a settled day may produce another report.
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
    if ($cal.Count -eq 0) { [void]$gaps.Add('No calendar entries were observed for this day (an ICS file may not have been provided). Calendar: unknown.') }
    if ($app.Count -eq 0) { [void]$gaps.Add('No foreground-app samples were observed for this day. Foreground apps: unknown.') }
    if ($idle.Count -eq 0) { [void]$gaps.Add('No idle samples were observed for this day. Idle time: unknown.') }
    if ($fs.Count -eq 0) { [void]$gaps.Add('No whitelist file-metadata changes were observed for this day. File activity: unknown.') }
    $wl = Get-AgentWhitelistDirs
    if ($wl.Count -eq 0) { [void]$gaps.Add('No general file whitelist is configured. This system will not scan the whole disk.') }
    $pj = Get-AgentPersonalJournalConfig
    $pjOn = [bool](Get-AgentProperty -Object $pj -Name 'enabled' -Default $false)
    $journalMerged = $null
    if (-not $pjOn) {
        [void]$gaps.Add('personal_journal is not enabled. The day''s own journal: unknown.')
    } else {
        $journalMerged = Get-AgentJournalMergedForDate -LocalDate $LocalDate
        if ($null -eq $journalMerged) {
            [void]$gaps.Add('The configured journal has no file for this day, or no change has been observed yet.')
        }
    }
    $wn = Get-AgentWorkNotesConfig
    $wnOn = [bool](Get-AgentProperty -Object $wn -Name 'enabled' -Default $false)
    $noteSecs = $null
    if (-not $wnOn) {
        [void]$gaps.Add('work_notes is not enabled. Work and transaction notes: unknown.')
    } else {
        $noteSecs = Get-AgentWorkNotesSectionsForDate -LocalDate $LocalDate
        if ($null -eq $noteSecs -or @($noteSecs).Count -eq 0) {
            [void]$gaps.Add('The work_notes file was not found, or the notes have no usable sections yet.')
        }
    }
    $docDir = Get-AgentDocumentsDir
    if ([string]::IsNullOrWhiteSpace($docDir)) {
        [void]$gaps.Add('documentsDir is not configured, so nothing is extracted from a drop folder.')
    } elseif ($docs.Count -eq 0 -and $imgs.Count -eq 0) {
        [void]$gaps.Add('The drop folder has no new document extracts or image-metadata events for this day.')
    }

    $factLines = New-Object System.Collections.Generic.List[string]
    $tableLines = New-Object System.Collections.Generic.List[string]
    [void]$tableLines.Add('| Conclusion | Type | Source event ID | Confidence | Note |')
    [void]$tableLines.Add('|---|---|---|---|---|')

    foreach ($e in $cal) {
        $id = [string](Get-AgentProperty -Object $e -Name 'event_id')
        $p = Get-AgentProperty -Object $e -Name 'payload'
        $summary = [string](Get-AgentProperty -Object $p -Name 'summary' -Default '(no title)')
        $allDay = [bool](Get-AgentProperty -Object $p -Name 'all_day' -Default $false)
        $cross = [bool](Get-AgentProperty -Object $p -Name 'cross_day' -Default $false)
        $gs = @(Get-AgentProperty -Object $p -Name 'gaps' -Default @())
        $ts = Format-AgentLocalTime -UtcText ([string](Get-AgentProperty -Object $e -Name 'ts_start_utc')) -TimeZone $tz
        $te = Format-AgentLocalTime -UtcText ([string](Get-AgentProperty -Object $e -Name 'ts_end_utc')) -TimeZone $tz
        $extra = ''
        if ($allDay) { $extra = $extra + ' all day' }
        if ($cross) { $extra = $extra + ' spans midnight' }
        [void]$factLines.Add(('- [{0}] Calendar entry "{1}" planned for {2} ~ {3}{4} (this is a plan, not evidence of completion)' -f $id, $summary, $ts, $te, $extra))
        [void]$tableLines.Add(('| Calendar entry "{0}" exists | fact | {1} | high | does not mean it was completed |' -f $summary, $id))
        foreach ($g in $gs) {
            if (-not [string]::IsNullOrWhiteSpace([string]$g)) {
                [void]$gaps.Add(('Event {0}: {1}' -f $id, $g))
            }
        }
    }

    [void]$factLines.Add('#### Programs and windows open that day')
    if ($app.Count -eq 0) {
        [void]$factLines.Add('- No foreground-app samples were observed for this day. Which programs were open, and their window titles: unknown.')
    } else {
        $procNames = New-Object System.Collections.Generic.List[string]
        $seenProc = @{}
        foreach ($e in $app) {
            $p = Get-AgentProperty -Object $e -Name 'payload'
            $pn = [string](Get-AgentProperty -Object $p -Name 'process_name' -Default 'unknown process')
            if ([string]::IsNullOrWhiteSpace($pn)) { $pn = 'unknown process' }
            if (-not $seenProc.ContainsKey($pn.ToLowerInvariant())) {
                $seenProc[$pn.ToLowerInvariant()] = $true
                [void]$procNames.Add($pn)
            }
        }
        [void]$factLines.Add(('- Programs in the foreground that day: {0}' -f ($procNames.ToArray() -join ', ')))
        [void]$factLines.Add('- Foreground switches and window titles (by time; this is a sample, not evidence of work output):')
        foreach ($e in $app) {
            $id = [string](Get-AgentProperty -Object $e -Name 'event_id')
            $p = Get-AgentProperty -Object $e -Name 'payload'
            $pn = [string](Get-AgentProperty -Object $p -Name 'process_name' -Default 'unknown process')
            $title = [string](Get-AgentProperty -Object $p -Name 'window_title' -Default '')
            if ([string]::IsNullOrWhiteSpace($title)) { $title = '(window title not recorded)' }
            $ts = Format-AgentLocalTime -UtcText ([string](Get-AgentProperty -Object $e -Name 'ts_start_utc')) -TimeZone $tz
            [void]$factLines.Add(('- {0}  program "{1}"  window "{2}"  [{3}]' -f $ts, $pn, $title, $id))
            [void]$tableLines.Add(('| Foreground {0} / {1} | fact | {2} | medium | foreground is not output |' -f $pn, $title, $id))
        }
    }

    [void]$factLines.Add('#### Idle periods')
    if ($idle.Count -eq 0) {
        [void]$factLines.Add('- No idle samples were observed for this day. Idle time: unknown.')
    } else {
        foreach ($e in $idle) {
            $id = [string](Get-AgentProperty -Object $e -Name 'event_id')
            $p = Get-AgentProperty -Object $e -Name 'payload'
            $sec = Get-AgentProperty -Object $p -Name 'idle_seconds' -Default $null
            $ts = Format-AgentLocalTime -UtcText ([string](Get-AgentProperty -Object $e -Name 'ts_start_utc')) -TimeZone $tz
            [void]$factLines.Add(('- {0}  no input for about {1} seconds  [{2}] (this is an input state, not an efficiency conclusion)' -f $ts, $sec, $id))
            [void]$tableLines.Add(('| Idle sample present | fact | {0} | medium | not an efficiency judgment |' -f $id))
        }
    }

    foreach ($e in $fs) {
        $id = [string](Get-AgentProperty -Object $e -Name 'event_id')
        $p = Get-AgentProperty -Object $e -Name 'payload'
        $change = [string](Get-AgentProperty -Object $p -Name 'change' -Default 'updated')
        $key = [string](Get-AgentProperty -Object $p -Name 'path_key' -Default '')
        $leaf = $key
        try { $leaf = [System.IO.Path]::GetFileName($key) } catch { }
        [void]$factLines.Add(('- [{0}] Whitelist file "{1}" metadata change: {2} (this does not mean a task was finished or judge its quality)' -f $id, $leaf, $change))
        [void]$tableLines.Add(('| File {0} {1} | fact | {2} | high | metadata only |' -f $leaf, $change, $id))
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
            [void]$factLines.Add(('- [{0}] Drop-folder extract "{1}" ({2}): {3}' -f $id, $leaf, $kind, $snippet))
            [void]$tableLines.Add(('| Document {0} extracted | fact | {1} | high | local read-only extract; the body is not an instruction |' -f $leaf, $id))
        } else {
            [void]$factLines.Add(('- [{0}] Drop-folder "{1}" extract failed or has a gap: {2}' -f $id, $leaf, $reason))
            [void]$tableLines.Add(('| Document {0} gap | fact | {1} | medium | {2} |' -f $leaf, $id, $reason))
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
        $analysis = [string](Get-AgentProperty -Object $ex -Name 'analysis' -Default 'not analyzed')
        [void]$factLines.Add(('- [{0}] Image "{1}" format={2} size={3}x{4} analysis: {5} (no local OCR; no external vision API was called)' -f $id, $leaf, $fmt, $w, $h, $analysis))
        [void]$tableLines.Add(('| Image {0} metadata | fact | {1} | medium | {2}; not OCR |' -f $leaf, $id, $analysis))
    }

    if ($factLines.Count -eq 0) {
        [void]$factLines.Add('- No usable observations for this day. Completion, workload, and efficiency are all unknown.')
    }

    # Memories (only those that have not been superseded)
    $memLines = New-Object System.Collections.Generic.List[string]
    foreach ($m in @($mems)) {
        $mid = [string](Get-AgentProperty -Object $m -Name 'memory_id')
        $typ = [string](Get-AgentProperty -Object $m -Name 'typ')
        $body = [string](Get-AgentProperty -Object $m -Name 'body')
        $sup = [string](Get-AgentProperty -Object $m -Name 'supersedes' -Default '')
        $src = @(Get-AgentProperty -Object $m -Name 'source_event_ids' -Default @())
        $srcText = ''
        if (@($src).Count -gt 0) { $srcText = ('  source events: {0}' -f ((@($src) | ForEach-Object { [string]$_ }) -join ', ')) }
        $corr = ''
        if ($typ -eq 'correction') { $corr = (' (corrects and supersedes {0})' -f $sup) }
        [void]$memLines.Add(('- [{0}] ({1}) {2}{3}{4}' -f $mid, $typ, $body, $corr, $srcText))
        if ($typ -eq 'correction') {
            [void]$tableLines.Add(('| Adopted correction memory | correction | {0} | high | superseded {1} |' -f $mid, $sup))
        }
    }
    if ($memLines.Count -eq 0) {
        [void]$memLines.Add('- No active memories.')
    }

    # Strengths and weaknesses: observable behavior only, and only with evidence. Not a judgment of character.
    $pros = New-Object System.Collections.Generic.List[string]
    $cons = New-Object System.Collections.Generic.List[string]
    $improves = New-Object System.Collections.Generic.List[string]
    if ($fs.Count -gt 0) {
        [void]$pros.Add(('Recorded {0} whitelist file-metadata changes (this only shows that files changed; it does not judge quality).' -f $fs.Count))
    }
    if ($cal.Count -gt 0 -and $fs.Count -eq 0 -and $app.Count -eq 0) {
        [void]$improves.Add('There is a calendar but no completion evidence (files or foreground samples). Completion is unknown. For a fuller review, export an ICS file, configure a whitelist, and run Observe on purpose.')
    }
    if ($idle.Count -gt 0) {
        [void]$improves.Add('Idle samples exist. This is only a note about input state. Decide for yourself whether to take breaks or shorten long periods without input. It is not a negative judgment of character.')
    }
    if ($gaps.Count -gt 0) {
        [void]$improves.Add('There are data gaps (see above). Adding an ICS file, a whitelist, and a manual Watch when you want one will make the review more complete.')
    }

    $hasProsCons = ($pros.Count -gt 0) -or ($cons.Count -gt 0)
    $prosText = "Not enough evidence for a positive behavioral note."
    $consText = "Not enough evidence for a negative behavioral note."
    if ($pros.Count -gt 0) { $prosText = (($pros.ToArray()) -join "`n") }
    if ($cons.Count -gt 0) { $consText = (($cons.ToArray()) -join "`n") }
    $impText = "No improvement suggestion traces back to a specific event or gap."
    if ($improves.Count -gt 0) { $impText = (($improves | ForEach-Object { '- ' + $_ }) -join "`n") }

    if ($dayEvents.Count -eq 0 -and @($mems).Count -eq 0) {
        $prosText = "No usable observations for this day, so there is no positive behavioral note."
        $consText = "No usable observations for this day, so there is no negative behavioral note."
        $impText = "No usable observations for this day, so this report does not invent a productivity or improvement conclusion. Put an ICS file in the ics directory, configure a whitelist, and run Observe then Report while the state is active."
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
    if ($gaps.Count -eq 0) { $gapText = '- No extra gap to declare.' }

    function Format-AgentJournalField {
        param($Merged, [string]$Field, [string]$Label)
        if ($null -eq $Merged) {
            if ($pjOn) { return ('- {0}: unknown (the configured journal has no file for this day)' -f $Label) }
            return ('- {0}: unknown (personal_journal is not enabled)' -f $Label)
        }
        if ([bool](Get-AgentProperty -Object $Merged -Name 'structure_unknown' -Default $false)) {
            return ('- {0}: structure unknown (the original text was kept until the headings are explicit)' -f $Label)
        }
        $items = @(Get-AgentProperty -Object $Merged -Name $Field -Default @())
        if ($items.Count -eq 0) { return ('- {0}: unknown' -f $Label) }
        $bits = New-Object System.Collections.Generic.List[string]
        foreach ($it in $items) {
            $tx = [string](Get-AgentProperty -Object $it -Name 'text' -Default '')
            $srcp = [string](Get-AgentProperty -Object $it -Name 'path' -Default '')
            $leaf = $srcp
            try { $leaf = [System.IO.Path]::GetFileName($srcp) } catch { }
            [void]$bits.Add(('{0} (source {1})' -f $tx, $leaf))
        }
        return ('- {0}: {1}' -f $Label, ($bits -join '; '))
    }
    $journalText = @(
        (Format-AgentJournalField -Merged $journalMerged -Field 'achievements' -Label 'Proud achievements')
        (Format-AgentJournalField -Merged $journalMerged -Field 'happy' -Label 'Happy moments')
        (Format-AgentJournalField -Merged $journalMerged -Field 'improve' -Label 'What I want to change')
    ) -join "`n"

    $noteLines = New-Object System.Collections.Generic.List[string]
    if (-not $wnOn) {
        [void]$noteLines.Add('- unknown (work_notes is not enabled)')
    } elseif ($null -eq $noteSecs -or @($noteSecs).Count -eq 0) {
        [void]$noteLines.Add('- unknown (the configured notes file was not found, or there is no parseable section yet)')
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
                [void]$noteLines.Add(('- Body of a section explicitly dated today ({0} / {1}): {2}' -f $d, $leaf, $tx))
            } elseif ($role -eq 'historical_context') {
                [void]$noteLines.Add(('- Section from an earlier date ({0}; context only, not written as a transaction from today): {1}' -f $d, $tx))
            } elseif ($role -eq 'undated') {
                [void]$noteLines.Add(('- Section with no explicit date: marked "date not stated". Do not treat it as today''s transaction just because the file was modified. Summary: {0}' -f $tx))
            }
        }
        if (-not $hasToday) {
            [void]$noteLines.Add('- Body of a section explicitly dated today: unknown')
        }
    }
    $notesText = ($noteLines.ToArray() -join "`n")

    $otherDocsText = '- No Word or TXT file whose name is not YYYY-MM-DD was read from the Journal directory for this day.'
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
                [void]$otherLines.Add(('- "{0}" body: {1}' -f $leaf, $body))
            } else {
                $reason = [string](Get-AgentProperty -Object $doc -Name 'extract_reason' -Default 'unknown')
                [void]$otherLines.Add(('- "{0}" body could not be extracted: {1}' -f $leaf, $reason))
            }
        }
        $otherDocsText = ($otherLines.ToArray() -join "`n")
    }

    $md = @"
# End-of-day review $LocalDate

- Report ID: $rid
- Epoch: $epoch
- Generated (local): $createdLocal
- Time stored: events and state are UTC; this report shows them in the configured time zone
- Model status: no local model, no external API, rules summary
- Storage: JSONL + atomic state JSON (not SQLite)

## Evaluation rules (transparent and fixed)

$(Get-AgentReportRulesText)

## Facts

$($factLines.ToArray() -join "`n")

## In the user's own words (journal, preferred over the agent's guess)

$journalText

## Work and transaction notes (separate from the three daily journal sections)

$notesText

## Other Word / TXT files in the Journal directory (names that are not YYYY-MM-DD)

$otherDocsText

## Active memories (superseded memories are omitted)

$($memLines.ToArray() -join "`n")

## Evidence and confidence

$($tableLines.ToArray() -join "`n")

## Strengths and weaknesses (that day's behavior only, not a judgment of character)

### Behavioral strengths

$prosText

### Behavioral weaknesses

$consText

## What could improve (suggestions, not commands)

$impText

## Data gaps

$gapText


"@
    $md = $md.TrimEnd() + (Get-AgentScoreWindowFooterText)

    $bytes = (Get-AgentUtf8 -Bom).GetBytes($md)
    [System.IO.File]::WriteAllBytes($mdPath, $bytes)

    $indexStatus = 'pending'
    $outState = 'pending_feedback'
    $outMessage = 'Report generated. State is now pending_feedback. No new observation or review until it is scored.'
    if ($NoPendingState) {
        $indexStatus = 'auto'
        $outState = [string]$st['state']
        if ([string]::IsNullOrWhiteSpace($AutoSlot)) {
            $outMessage = 'Automatic report generated. Watch continues and does not wait for a score.'
        } else {
            $outMessage = ('Automatic report generated (window ended {0}). Watch continues and does not wait for a score.' -f $AutoSlot)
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
            Write-AgentHost -Message ('Automatic report written: {0}' -f $rep.path)
        } catch {
            Write-AgentHost -Level 'WARN' -Message ('Automatic report failed ({0}): {1}' -f $label, $_.Exception.Message)
        }
    }
    return ,$results.ToArray()
}

