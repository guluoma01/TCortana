#Requires -Version 5.1
# Observer: ICS, file-whitelist metadata, and optional one-shot or looping foreground samples. Does not scan the whole disk by default, and does not install a scheduled task.

function Assert-AgentCanCollect {
    $st = Read-AgentState
    $s = [string]$st['state']
    if ($s -ne 'active') {
        throw ('Current state is {0}. Observe and collect are allowed only while active. pending_feedback must be scored first; dead needs Wake; paused needs Resume.' -f $s)
    }
    return $st
}

function Walk-AgentWhitelistFiles {
    $files = New-Object System.Collections.Generic.List[string]
    $dirs = Get-AgentWhitelistDirs
    if ($dirs.Count -eq 0) { return ,$files.ToArray() }
    foreach ($root in $dirs) {
        if (-not (Test-Path -LiteralPath $root)) { continue }
        if (Test-AgentIsUnsafeWalkRoot -PathText $root) { continue }
        if (Test-AgentIsReparsePoint -PathText $root) { continue }
        if (Test-AgentIsExcluded -PathText $root) { continue }
        $stack = New-Object System.Collections.Stack
        $stack.Push($root)
        while ($stack.Count -gt 0) {
            $dir = [string]$stack.Pop()
            if (Test-AgentIsReparsePoint -PathText $dir) { continue }
            if (Test-AgentIsExcluded -PathText $dir) { continue }
            $fileList = @()
            $dirList = @()
            try { $fileList = [System.IO.Directory]::GetFiles($dir) } catch { $fileList = @() }
            try { $dirList = [System.IO.Directory]::GetDirectories($dir) } catch { $dirList = @() }
            foreach ($f in $fileList) {
                if (Test-AgentIsReparsePoint -PathText $f) { continue }
                if (Test-AgentIsExcluded -PathText $f) { continue }
                if (Test-AgentIsOwnDataDir -PathText $f) { continue }
                [void]$files.Add($f)
            }
            foreach ($d in $dirList) {
                if (Test-AgentIsReparsePoint -PathText $d) { continue }
                if (Test-AgentIsExcluded -PathText $d) { continue }
                if (Test-AgentIsOwnDataDir -PathText $d) { continue }
                $stack.Push($d)
            }
        }
    }
    return ,$files.ToArray()
}

function Get-AgentFileKey {
    param([string]$PathText)
    return (Get-AgentPathSepNormalized (Normalize-AgentPath -PathText $PathText -BaseDir $script:AgentRoot))
}

function Update-AgentFileSnapshots {
    $now = Get-AgentUtcNowString
    $st = Read-AgentState
    $epoch = [int](Get-AgentProperty -Object $st -Name 'epoch' -Default 1)
    $snapObj = Read-AgentSnapshotMap
    $oldFiles = Get-AgentProperty -Object $snapObj -Name 'files' -Default $null
    $oldMap = [ordered]@{}
    if ($null -ne $oldFiles) {
        $h = ConvertTo-AgentHashtable $oldFiles
        foreach ($k in $h.Keys) { $oldMap[$k] = $h[$k] }
    }
    $newMap = [ordered]@{}
    $events = New-Object System.Collections.Generic.List[object]
    $list = Walk-AgentWhitelistFiles
    $seen = @{}
    foreach ($f in @($list)) {
        $key = Get-AgentFileKey -PathText $f
        if ($seen.ContainsKey($key)) { continue }
        $seen[$key] = $true
        $info = New-Object System.IO.FileInfo $f
        $mtimeUtc = $info.LastWriteTimeUtc.ToString('yyyy-MM-ddTHH:mm:ss.fffZ', [System.Globalization.CultureInfo]::InvariantCulture)
        $size = [int64]$info.Length
        $entry = [ordered]@{ path = $f; mtime_utc = $mtimeUtc; size = $size }
        $newMap[$key] = $entry
        $change = $null
        if (-not $oldMap.Contains($key)) {
            $change = 'created'
        } else {
            $prev = $oldMap[$key]
            $prevM = [string](Get-AgentProperty -Object $prev -Name 'mtime_utc' -Default '')
            $prevS = [int64](Get-AgentProperty -Object $prev -Name 'size' -Default -1)
            if ($prevM -ne $mtimeUtc -or $prevS -ne $size) { $change = 'updated' }
        }
        if ($null -ne $change) {
            $payload = [ordered]@{
                path_key = $key
                change   = $change
                mtime_utc= $mtimeUtc
                size     = $size
                fulltext = $null
            }
            # Do not read the full text by default. Write an excerpt only when that is explicitly enabled and the file is safe.
            $ex = Test-AgentSafeTextExcerpt -PathText $f
            if ($null -ne $ex -and $null -ne $ex.excerpt) {
                $payload['fulltext'] = $ex
            } elseif ($null -ne $ex) {
                $payload['fulltext'] = $ex
            }
            $hashSrc = ('fs_meta|{0}|{1}|{2}|{3}' -f $key, $change, $mtimeUtc, $size)
            $evt = [ordered]@{
                event_id        = (New-AgentId -Prefix 'ev_')
                source          = 'fs_meta'
                ts_start_utc    = $mtimeUtc
                ts_end_utc      = $mtimeUtc
                ingested_at_utc = $now
                payload         = $payload
                content_hash    = (Get-AgentSha256 -Text $hashSrc)
                confidence      = 1.0
                is_deleted      = $false
                epoch           = $epoch
            }
            $saved = Add-AgentEvent -Event $evt
            [void]$events.Add($saved)
        }
    }
    # Files that disappeared inside the whitelist
    foreach ($k in @($oldMap.Keys)) {
        if ($newMap.Contains($k)) { continue }
        # Record a deletion only when this key should still belong to the current whitelist, so changing the whitelist does not create a false deletion.
        $oldPath = [string](Get-AgentProperty -Object $oldMap[$k] -Name 'path' -Default '')
        if (-not [string]::IsNullOrWhiteSpace($oldPath) -and -not (Test-AgentIsWhitelisted -PathText $oldPath)) { continue }
        $payload = [ordered]@{ path_key = $k; change = 'deleted'; mtime_utc = $now; size = 0; fulltext = $null }
        $hashSrc = ('fs_meta|{0}|deleted|{1}' -f $k, $now)
        $evt = [ordered]@{
            event_id        = (New-AgentId -Prefix 'ev_')
            source          = 'fs_meta'
            ts_start_utc    = $now
            ts_end_utc      = $now
            ingested_at_utc = $now
            payload         = $payload
            content_hash    = (Get-AgentSha256 -Text $hashSrc)
            confidence      = 0.8
            is_deleted      = $false
            epoch           = $epoch
        }
        $saved = Add-AgentEvent -Event $evt
        [void]$events.Add($saved)
    }
    Save-AgentSnapshotMap -Map ([ordered]@{ files = $newMap; updated_at_utc = $now })
    return ,$events.ToArray()
}

function Add-AgentForegroundEvent {
    param($Sample)
    if ($null -eq $Sample) { return $null }
    $st = Read-AgentState
    $epoch = [int](Get-AgentProperty -Object $st -Name 'epoch' -Default 1)
    $now = Get-AgentUtcNowString
    $payload = [ordered]@{}
    foreach ($k in $Sample.Keys) { $payload[$k] = $Sample[$k] }
    $src = 'app_foreground'
    if ([bool]$Sample['is_idle']) { $src = 'idle' }
    # Second-resolution dedupe key, so repeated samples in the same second do not flood the log. The same process in the same second can be deduped.
    $bucket = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss', [System.Globalization.CultureInfo]::InvariantCulture)
    $hashSrc = ('{0}|{1}|{2}|{3}|{4}' -f $src, $bucket, [string]$Sample['process_name'], [string]$Sample['is_idle'], [string]$Sample['window_title'])
    $evt = [ordered]@{
        event_id        = (New-AgentId -Prefix 'ev_')
        source          = $src
        ts_start_utc    = $now
        ts_end_utc      = $now
        ingested_at_utc = $now
        payload         = $payload
        content_hash    = (Get-AgentSha256 -Text $hashSrc)
        confidence      = 0.8
        is_deleted      = $false
        epoch           = $epoch
    }
    return (Add-AgentEvent -Event $evt)
}

function Import-AgentFixtureEvents {
    param([string]$Path)
    $added = New-Object System.Collections.Generic.List[object]
    if (-not (Test-Path -LiteralPath $Path)) { return ,$added.ToArray() }
    $rows = Read-AgentJsonl -Path $Path
    $st = Read-AgentState
    $epoch = [int](Get-AgentProperty -Object $st -Name 'epoch' -Default 1)
    foreach ($r in @($rows)) {
        $h = ConvertTo-AgentHashtable $r
        if (-not $h.Contains('event_id') -or [string]::IsNullOrWhiteSpace([string]$h['event_id'])) {
            $h['event_id'] = New-AgentId -Prefix 'ev_'
        }
        if (-not $h.Contains('ingested_at_utc')) { $h['ingested_at_utc'] = Get-AgentUtcNowString }
        if (-not $h.Contains('is_deleted')) { $h['is_deleted'] = $false }
        if (-not $h.Contains('epoch')) { $h['epoch'] = $epoch }
        if (-not $h.Contains('confidence')) { $h['confidence'] = 0.8 }
        if (-not $h.Contains('content_hash') -or [string]::IsNullOrWhiteSpace([string]$h['content_hash'])) {
            $canon = ConvertTo-AgentJson -Value $h
            $h['content_hash'] = Get-AgentSha256 -Text $canon
        }
        $saved = Add-AgentEvent -Event $h
        [void]$added.Add($saved)
    }
    return ,$added.ToArray()
}


function Update-AgentDocumentExtracts {
    $events = New-Object System.Collections.Generic.List[object]
    $dir = Get-AgentDocumentsDir
    if ([string]::IsNullOrWhiteSpace($dir)) { return ,$events.ToArray() }
    if (-not (Test-AgentDocumentsExtractEnabled)) { return ,$events.ToArray() }
    if (Test-AgentIsUnsafeWalkRoot -PathText $dir) {
        Write-AgentHost -Level 'WARN' -Message 'documentsDir points at a disk root or the user profile directory. Traversal was refused (the whole disk will not be scanned).'
        return ,$events.ToArray()
    }
    if (-not (Test-Path -LiteralPath $dir)) {
        Write-AgentHost -Message ('Document drop directory does not exist; extract skipped: {0}' -f $dir)
        return ,$events.ToArray()
    }
    if (Test-AgentIsReparsePoint -PathText $dir) { return ,$events.ToArray() }
    if (Test-AgentIsExcluded -PathText $dir) { return ,$events.ToArray() }

    $snap = Get-AgentSnapshotBucket -Name 'documents'
    $oldMap = $snap.map
    $newMap = [ordered]@{}
    $docExt = Get-AgentSupportedDocumentExtensions
    $imgExt = Get-AgentSupportedImageExtensions

    $stack = New-Object System.Collections.Stack
    $stack.Push($dir)
    $files = New-Object System.Collections.Generic.List[string]
    while ($stack.Count -gt 0) {
        $cur = [string]$stack.Pop()
        if (Test-AgentIsReparsePoint -PathText $cur) { continue }
        if (Test-AgentIsExcluded -PathText $cur) { continue }
        $fileList = @()
        $dirList = @()
        try { $fileList = [System.IO.Directory]::GetFiles($cur) } catch { $fileList = @() }
        try { $dirList = [System.IO.Directory]::GetDirectories($cur) } catch { $dirList = @() }
        foreach ($f in $fileList) {
            if (Test-AgentIsReparsePoint -PathText $f) { continue }
            if (Test-AgentIsExcluded -PathText $f) { continue }
            if (Test-AgentIsOwnOutputPath -PathText $f) { continue }
            $isDoc = Test-AgentExtensionInList -PathText $f -Extensions $docExt
            $isImg = Test-AgentExtensionInList -PathText $f -Extensions $imgExt
            if (-not $isDoc -and -not $isImg) { continue }
            [void]$files.Add($f)
        }
        foreach ($d in $dirList) {
            if (Test-AgentIsReparsePoint -PathText $d) { continue }
            if (Test-AgentIsExcluded -PathText $d) { continue }
            if (Test-AgentIsOwnOutputPath -PathText $d) { continue }
            if (Test-AgentIsUnsafeWalkRoot -PathText $d) { continue }
            $stack.Push($d)
        }
    }

    $now = Get-AgentUtcNowString
    foreach ($f in $files) {
        $key = Get-AgentFileKey -PathText $f
        $fp = Get-AgentFileFingerprint -PathText $f
        $entry = [ordered]@{}
        foreach ($fk in $fp.Keys) { $entry[$fk] = $fp[$fk] }
        $entry['path'] = $f
        $newMap[$key] = $entry
        $prev = $null
        if ($oldMap.Contains($key)) { $prev = $oldMap[$key] }
        if (Test-AgentFingerprintUnchanged -Previous $prev -Current $fp) { continue }
        $ex = Get-AgentLocalFileExtract -PathText $f
        $kind = [string](Get-AgentProperty -Object $ex -Name 'kind' -Default 'other')
        $src = 'document_text'
        if ($kind -eq 'image') { $src = 'image_meta' }
        $change = 'created'
        if ($null -ne $prev) { $change = 'updated' }
        $payload = [ordered]@{
            path_key     = $key
            path         = $f
            change       = $change
            kind         = $kind
            sha256       = $fp.sha256
            size         = $fp.size
            mtime_utc    = $fp.mtime_utc
            extract      = $ex
            local_only   = $true
        }
        $hashSrc = ('{0}|{1}|{2}|{3}' -f $src, $key, $change, $fp.sha256)
        $saved = New-AgentContentEvent -Source $src -TsStartUtc $fp.mtime_utc -TsEndUtc $fp.mtime_utc -Payload $payload -HashSource $hashSrc -Confidence 1.0
        [void]$events.Add($saved)
    }
    foreach ($k in @($oldMap.Keys)) {
        if ($newMap.Contains($k)) { continue }
        $oldPath = [string](Get-AgentProperty -Object $oldMap[$k] -Name 'path' -Default '')
        if ([string]::IsNullOrWhiteSpace($oldPath)) { $oldPath = $k }
        if (-not (Test-AgentIsDocumentsDropPath -PathText $oldPath)) { continue }
        $payload = [ordered]@{ path_key = $k; path = $oldPath; change = 'deleted'; kind = $null; sha256 = $null; extract = $null }
        $hashSrc = ('document_text|{0}|deleted|{1}' -f $k, $now)
        $saved = New-AgentContentEvent -Source 'document_text' -TsStartUtc $now -TsEndUtc $now -Payload $payload -HashSource $hashSrc -Confidence 0.8
        [void]$events.Add($saved)
    }
    Save-AgentSnapshotBucket -Name 'documents' -Root $snap.root -Map $newMap
    return ,$events.ToArray()
}

function Invoke-AgentObserve {
    param([switch]$SkipWin32, [string]$FixtureEventsPath)
    $null = Assert-AgentCanCollect
    $summary = [ordered]@{
        ics        = $null
        files      = @()
        window     = $null
        fixtures   = @()
        messages   = New-Object System.Collections.Generic.List[string]
    }
    $icsDir = $script:AgentResolvedIcsDir
    $icsResult = Import-IcsDirectory -Dir $icsDir
    $summary['ics'] = $icsResult
    $summary['documents'] = @()
    $summary['journal'] = @()
    $summary['work_notes'] = @()
    $wl = Get-AgentWhitelistDirs
    if ($wl.Count -eq 0) {
        [void]$summary['messages'].Add('No whitelist is configured. General file observation was skipped (the whole disk will not be scanned)')
    } else {
        $unsafe = $false
        foreach ($d in $wl) {
            if (Test-AgentIsUnsafeWalkRoot -PathText $d) { $unsafe = $true }
        }
        if ($unsafe) {
            [void]$summary['messages'].Add('The whitelist contains a disk root or the user profile directory. Traversal of those root paths was refused (the whole disk will not be scanned)')
        }
        $fe = Update-AgentFileSnapshots
        $summary['files'] = @($fe)
    }
    $docDir = Get-AgentDocumentsDir
    if ([string]::IsNullOrWhiteSpace($docDir)) {
        [void]$summary['messages'].Add('documentsDir is not configured. Drop-directory extract was skipped')
    } else {
        $de = Update-AgentDocumentExtracts
        $summary['documents'] = @($de)
    }
    $pj = Get-AgentPersonalJournalConfig
    if ([bool](Get-AgentProperty -Object $pj -Name 'enabled' -Default $false)) {
        $je = Import-AgentPersonalJournal
        $summary['journal'] = @($je)
    } else {
        [void]$summary['messages'].Add('Personal journal is not enabled')
    }
    $wn = Get-AgentWorkNotesConfig
    if ([bool](Get-AgentProperty -Object $wn -Name 'enabled' -Default $false)) {
        $ne = Import-AgentWorkNotes
        $summary['work_notes'] = @($ne)
    } else {
        [void]$summary['messages'].Add('Work notes are not enabled')
    }
    if (-not [string]::IsNullOrWhiteSpace($FixtureEventsPath)) {
        $fx = Import-AgentFixtureEvents -Path $FixtureEventsPath
        $summary['fixtures'] = @($fx)
    }
    $doWin = -not $SkipWin32
    if ($script:AgentNoWin32) { $doWin = $false }
    if ($doWin -and (Test-AgentIsWindows)) {
        $sample = Get-AgentForegroundSample
        if ($null -ne $sample) {
            $summary['window'] = Add-AgentForegroundEvent -Sample $sample
        } else {
            [void]$summary['messages'].Add('No foreground-window or idle sample was collected this round (unknown; nothing is invented)')
        }
    } else {
        [void]$summary['messages'].Add('Win32 window capture is disabled or unavailable. Foreground app and idle are treated as unknown (unless a fixture was imported)')
    }
    return $summary
}

function Invoke-AgentWatch {
    param([int]$IntervalSeconds = 0)
    $null = Assert-AgentCanCollect
    Invoke-AgentLocked -Script { Initialize-AgentData }
    $cfgInterval = [int](Get-AgentProperty -Object $script:AgentConfig -Name 'pollSeconds' -Default 60)
    if ($IntervalSeconds -le 0) { $IntervalSeconds = $cfgInterval }
    if ($IntervalSeconds -lt 1) { $IntervalSeconds = 60 }
    Write-AgentHost -Message ('Watch started. Interval {0} seconds. Press Ctrl+C, or q then Enter, to exit. No scheduled task or background service will be installed.' -f $IntervalSeconds)
    $script:AgentWatchStop = $false
    if (Get-Command -Name Invoke-AgentOpenYesterdaysScoreWindowIfNewDay -ErrorAction SilentlyContinue) {
        try { $null = Invoke-AgentOpenYesterdaysScoreWindowIfNewDay } catch { Write-AgentHost -Level 'WARN' -Message ('Invoke-AgentOpenYesterdaysScoreWindowIfNewDay failed') }
    }
    if (Get-Command -Name Invoke-AgentCoreMemoryMaintenanceIfDue -ErrorAction SilentlyContinue) {
        try { $null = Invoke-AgentLocked -Script { Invoke-AgentCoreMemoryMaintenanceIfDue } } catch { Write-AgentHost -Level 'WARN' -Message ('Invoke-AgentCoreMemoryMaintenanceIfDue failed') }
    }
    try {
        while (-not $script:AgentWatchStop) {
            $st = Read-AgentState
            if ([string]$st['state'] -ne 'active') {
                Write-AgentHost -Level 'WARN' -Message ('State changed to {0}. Watch stopped.' -f $st['state'])
                break
            }
            $obs = Invoke-AgentObserve
            $icsN = 0
            if ($null -ne $obs.ics -and $null -ne $obs.ics.imported) { $icsN = @($obs.ics.imported).Count }
            Write-AgentHost -Message ('Sample complete: ics-related={0} file-change events={1} documents={2} journal={3} notes={4}' -f $icsN, @($obs.files).Count, @($obs.documents).Count, @($obs.journal).Count, @($obs.work_notes).Count)
            # Daily reports are button-only (GenerateReport). Watch does not auto-generate them.
            if (Get-Command -Name Invoke-AgentPhotoScoreIfDue -ErrorAction SilentlyContinue) {
                try { $null = Invoke-AgentLocked -Script { Invoke-AgentPhotoScoreIfDue } } catch { Write-AgentHost -Level 'WARN' -Message 'Invoke-AgentPhotoScoreIfDue failed' }
            }
            if (Get-Command -Name Invoke-AgentCoreMemoryMaintenanceIfDue -ErrorAction SilentlyContinue) {
                try { $null = Invoke-AgentLocked -Script { Invoke-AgentCoreMemoryMaintenanceIfDue } } catch { Write-AgentHost -Level 'WARN' -Message ('Invoke-AgentCoreMemoryMaintenanceIfDue failed') }
            }
            if (Get-Command -Name Invoke-AgentScoreFileIfChanged -ErrorAction SilentlyContinue) {
                $null = Invoke-AgentLocked -Script { Invoke-AgentScoreFileIfChanged }
            if (Get-Command -Name Invoke-AgentReportScoreFieldsIfChanged -ErrorAction SilentlyContinue) {                 $null = Invoke-AgentLocked -Script { Invoke-AgentReportScoreFieldsIfChanged }             }
            }
            $delay = $IntervalSeconds
            $step = 0
            while ($step -lt $delay -and -not $script:AgentWatchStop) {
                $hasKey = $false
                try { $hasKey = [Console]::KeyAvailable } catch { $hasKey = $false }
                if ($hasKey) {
                    $key = [Console]::ReadKey($true)
                    if ($key.Key -eq 'C' -and $key.Modifiers -eq 'Control') { $script:AgentWatchStop = $true; break }
                    if ($key.Key -eq 'Q') { $script:AgentWatchStop = $true; break }
                }
                Start-Sleep -Seconds 1
                $step++
            }
        }
    } catch [System.Management.Automation.PipelineStoppedException] {
        Write-AgentHost -Message 'Watch was interrupted.'
    } finally {
        Write-AgentHost -Message 'Watch exited. No background task was installed, and it will not start again on its own.'
    }
}

function Invoke-AgentScheduledOnce {
    param([switch]$SkipWin32)
    $null = Assert-AgentCanCollect
    Invoke-AgentLocked -Script { Initialize-AgentData }
    Write-AgentHost -Message 'Starting one scheduled run: read the required material, finish due long-term memory, the worldview long-form, and photo scoring, then exit. No daily report is generated, and the watch loop is not entered.'
    $st = Read-AgentState
    if ([string]$st['state'] -ne 'active') {
        Write-AgentHost -Level 'WARN' -Message ('Current state is {0}. The one-shot scheduled task is ending.' -f $st['state'])
        return [ordered]@{ ok = $false; reason = 'not-active'; state = [string]$st['state'] }
    }
    if (Get-Command -Name Invoke-AgentOpenYesterdaysScoreWindowIfNewDay -ErrorAction SilentlyContinue) {
        try { $null = Invoke-AgentOpenYesterdaysScoreWindowIfNewDay } catch { Write-AgentHost -Level 'WARN' -Message 'Invoke-AgentOpenYesterdaysScoreWindowIfNewDay failed' }
    }
    $obs = Invoke-AgentObserve -SkipWin32:$SkipWin32
    $icsN = 0
    if ($null -ne $obs.ics -and $null -ne $obs.ics.imported) { $icsN = @($obs.ics.imported).Count }
    Write-AgentHost -Message ('One observation complete: ics-related={0} file-change events={1} documents={2} journal={3} notes={4}' -f $icsN, @($obs.files).Count, @($obs.documents).Count, @($obs.journal).Count, @($obs.work_notes).Count)
    $reports = @()
    # Daily reports are button-only (GenerateReport). Evening Once does not auto-generate them.
    if (Get-Command -Name Invoke-AgentPhotoScoreIfDue -ErrorAction SilentlyContinue) {
        try { $null = Invoke-AgentLocked -Script { Invoke-AgentPhotoScoreIfDue } } catch { Write-AgentHost -Level 'WARN' -Message 'Invoke-AgentPhotoScoreIfDue failed' }
    }
    $mem = $null
    if (Get-Command -Name Invoke-AgentCoreMemoryMaintenanceIfDue -ErrorAction SilentlyContinue) {
        try { $mem = Invoke-AgentLocked -Script { Invoke-AgentCoreMemoryMaintenanceIfDue } } catch { Write-AgentHost -Level 'WARN' -Message 'Invoke-AgentCoreMemoryMaintenanceIfDue failed' }
    }
    if (Get-Command -Name Invoke-AgentWorldMemorySeedIfDue -ErrorAction SilentlyContinue) {
        try { $null = Invoke-AgentLocked -Script { Invoke-AgentWorldMemorySeedIfDue } } catch { Write-AgentHost -Level 'WARN' -Message 'Invoke-AgentWorldMemorySeedIfDue failed' }
    }
    if (Get-Command -Name Invoke-AgentWorldMemoryPendingUpdateIfDue -ErrorAction SilentlyContinue) {
        try { $null = Invoke-AgentLocked -Script { Invoke-AgentWorldMemoryPendingUpdateIfDue } } catch { Write-AgentHost -Level 'WARN' -Message 'Invoke-AgentWorldMemoryPendingUpdateIfDue failed' }
    }
    if (Get-Command -Name Invoke-AgentCoreMemoryDailyUpdate -ErrorAction SilentlyContinue) {
        try { $null = Invoke-AgentLocked -Script { Invoke-AgentCoreMemoryDailyUpdate } } catch { Write-AgentHost -Level 'WARN' -Message 'Invoke-AgentCoreMemoryDailyUpdate failed' }
    }
    if (Get-Command -Name Invoke-AgentWorldMemoryDailyUpdate -ErrorAction SilentlyContinue) {
        try { $null = Invoke-AgentLocked -Script { Invoke-AgentWorldMemoryDailyUpdate } } catch { Write-AgentHost -Level 'WARN' -Message 'Invoke-AgentWorldMemoryDailyUpdate failed' }
    }
    if (Get-Command -Name Invoke-AgentScoreFileIfChanged -ErrorAction SilentlyContinue) {
        try { $null = Invoke-AgentLocked -Script { Invoke-AgentScoreFileIfChanged } } catch { }
        if (Get-Command -Name Invoke-AgentReportScoreFieldsIfChanged -ErrorAction SilentlyContinue) {
            try { $null = Invoke-AgentLocked -Script { Invoke-AgentReportScoreFieldsIfChanged } } catch { }
        }
    }
    Write-AgentHost -Message 'The one-shot scheduled task has finished. The process is about to exit.'
    return [ordered]@{ ok = $true; reason = 'completed'; reports = $reports; memory = $mem }
}

