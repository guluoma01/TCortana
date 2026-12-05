#Requires -Version 5.1
# 观察器：ICS、文件白名单元数据、可选一次/循环前台采样。不默认全盘，不装计划任务。

function Assert-AgentCanCollect {
    $st = Read-AgentState
    $s = [string]$st['state']
    if ($s -ne 'active') {
        throw ('当前状态为 {0}，仅 active 时可观察/采集。pending_feedback 需先评分；dead 需 Wake；paused 需 Resume。' -f $s)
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
            # 默认不读全文；仅当显式打开且文件安全时写入摘录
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
    # 白名单内消失的文件
    foreach ($k in @($oldMap.Keys)) {
        if ($newMap.Contains($k)) { continue }
        # 仅当该 key 仍应属于当前白名单时记删除，避免改白名单造成误删事件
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
    # 秒级去重键（避免同一秒重复采样刷屏）；同一秒同进程可去重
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
        Write-AgentHost -Level 'WARN' -Message 'documentsDir 指向磁盘根或用户配置目录，已拒绝遍历（不会扫描全盘）。'
        return ,$events.ToArray()
    }
    if (-not (Test-Path -LiteralPath $dir)) {
        Write-AgentHost -Message ('文档投放目录不存在，已跳过抽取：{0}' -f $dir)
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
        [void]$summary['messages'].Add('未配置白名单，已跳过一般文件观察（不会扫描全盘）')
    } else {
        $unsafe = $false
        foreach ($d in $wl) {
            if (Test-AgentIsUnsafeWalkRoot -PathText $d) { $unsafe = $true }
        }
        if ($unsafe) {
            [void]$summary['messages'].Add('白名单含磁盘根或用户配置目录，已拒绝这些根路径上的遍历（不会扫描全盘）')
        }
        $fe = Update-AgentFileSnapshots
        $summary['files'] = @($fe)
    }
    $docDir = Get-AgentDocumentsDir
    if ([string]::IsNullOrWhiteSpace($docDir)) {
        [void]$summary['messages'].Add('未配置 documentsDir，已跳过投放目录抽取')
    } else {
        $de = Update-AgentDocumentExtracts
        $summary['documents'] = @($de)
    }
    $pj = Get-AgentPersonalJournalConfig
    if ([bool](Get-AgentProperty -Object $pj -Name 'enabled' -Default $false)) {
        $je = Import-AgentPersonalJournal
        $summary['journal'] = @($je)
    } else {
        [void]$summary['messages'].Add('个人日志未启用')
    }
    $wn = Get-AgentWorkNotesConfig
    if ([bool](Get-AgentProperty -Object $wn -Name 'enabled' -Default $false)) {
        $ne = Import-AgentWorkNotes
        $summary['work_notes'] = @($ne)
    } else {
        [void]$summary['messages'].Add('工作笔记未启用')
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
            [void]$summary['messages'].Add('本轮未采集到前台窗口/空闲样本（未知，不编造）')
        }
    } else {
        [void]$summary['messages'].Add('已禁用或不可用 Win32 窗口采集，前台应用/空闲视为未知（除非已导入夹具）')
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
    Write-AgentHost -Message ('Watch 已开始，间隔 {0} 秒。按 Ctrl+C 或 q 回车退出。不会安装计划任务或后台服务。' -f $IntervalSeconds)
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
                Write-AgentHost -Level 'WARN' -Message ('状态已变为 {0}，Watch 停止。' -f $st['state'])
                break
            }
            $obs = Invoke-AgentObserve
            $icsN = 0
            if ($null -ne $obs.ics -and $null -ne $obs.ics.imported) { $icsN = @($obs.ics.imported).Count }
            Write-AgentHost -Message ('采样完成 ics相关={0} 文件变更事件={1} 文档={2} 日志={3} 笔记={4}' -f $icsN, @($obs.files).Count, @($obs.documents).Count, @($obs.journal).Count, @($obs.work_notes).Count)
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
        Write-AgentHost -Message 'Watch 被中断。'
    } finally {
        Write-AgentHost -Message 'Watch 已退出。未安装后台任务，也不会自动再次启动。'
    }
}

function Invoke-AgentScheduledOnce {
    param([switch]$SkipWin32)
    $null = Assert-AgentCanCollect
    Invoke-AgentLocked -Script { Initialize-AgentData }
    Write-AgentHost -Message '开始一次定时任务：读入必要材料，完成到期的长期记忆、世界观长文和照片评分后退出，不生成日报，不进入循环监视。'
    $st = Read-AgentState
    if ([string]$st['state'] -ne 'active') {
        Write-AgentHost -Level 'WARN' -Message ('当前状态为 {0}，一次定时任务结束。' -f $st['state'])
        return [ordered]@{ ok = $false; reason = 'not-active'; state = [string]$st['state'] }
    }
    if (Get-Command -Name Invoke-AgentOpenYesterdaysScoreWindowIfNewDay -ErrorAction SilentlyContinue) {
        try { $null = Invoke-AgentOpenYesterdaysScoreWindowIfNewDay } catch { Write-AgentHost -Level 'WARN' -Message 'Invoke-AgentOpenYesterdaysScoreWindowIfNewDay failed' }
    }
    $obs = Invoke-AgentObserve -SkipWin32:$SkipWin32
    $icsN = 0
    if ($null -ne $obs.ics -and $null -ne $obs.ics.imported) { $icsN = @($obs.ics.imported).Count }
    Write-AgentHost -Message ('一次观察完成 ics相关={0} 文件变更事件={1} 文档={2} 日志={3} 笔记={4}' -f $icsN, @($obs.files).Count, @($obs.documents).Count, @($obs.journal).Count, @($obs.work_notes).Count)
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
    Write-AgentHost -Message '一次定时任务已结束，进程即将退出。'
    return [ordered]@{ ok = $true; reason = 'completed'; reports = $reports; memory = $mem }
}

