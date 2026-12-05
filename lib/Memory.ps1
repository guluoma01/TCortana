#Requires -Version 5.1
# 可追加、可查询的本地记忆。correction 通过 supersedes 覆盖旧记录。

function Get-AgentMemoryRecords {
    $paths = Get-AgentPaths
    return @(Read-AgentJsonl -Path $paths.Memory)
}

function Get-SupersededMemoryIds {
    param($Records)
    $set = @{}
    foreach ($r in @($Records)) {
        $sup = [string](Get-AgentProperty -Object $r -Name 'supersedes' -Default '')
        if (-not [string]::IsNullOrWhiteSpace($sup)) { $set[$sup] = $true }
        $sb = [string](Get-AgentProperty -Object $r -Name 'superseded_by' -Default '')
        if (-not [string]::IsNullOrWhiteSpace($sb)) {
            $id = [string](Get-AgentProperty -Object $r -Name 'memory_id' -Default '')
            if (-not [string]::IsNullOrWhiteSpace($id)) { $set[$id] = $true }
        }
    }
    return $set
}

function Get-ActiveMemories {
    $all = Get-AgentMemoryRecords
    $sup = Get-SupersededMemoryIds -Records $all
    $out = New-Object System.Collections.Generic.List[object]
    foreach ($r in @($all)) {
        $id = [string](Get-AgentProperty -Object $r -Name 'memory_id' -Default '')
        if ($sup.ContainsKey($id)) { continue }
        $del = [bool](Get-AgentProperty -Object $r -Name 'is_deleted' -Default $false)
        if ($del) { continue }
        [void]$out.Add($r)
    }
    return ,$out.ToArray()
}

function Add-AgentMemory {
    param(
        [Parameter(Mandatory=$true)][string]$Text,
        [string]$Type = 'fact',
        [string[]]$SourceEventIds,
        [string]$ReportId,
        [string]$Supersedes
    )
    $typ = $Type.ToLowerInvariant()
    if (@('fact', 'inference', 'correction').IndexOf($typ) -lt 0) {
        throw '记忆类型必须是 fact、inference 或 correction'
    }
    $st = Read-AgentState
    $id = New-AgentId -Prefix 'mem_'
    $rec = [ordered]@{
        memory_id         = $id
        typ               = $typ
        body              = $Text
        source_event_ids  = @($SourceEventIds)
        report_id         = $ReportId
        supersedes        = $Supersedes
        superseded_by     = $null
        created_at_utc    = (Get-AgentUtcNowString)
        epoch             = [int](Get-AgentProperty -Object $st -Name 'epoch' -Default 1)
        is_deleted        = $false
    }
    $paths = Get-AgentPaths
    Append-AgentJsonl -Path $paths.Memory -Object $rec
    return $rec
}

function Add-AgentCorrection {
    param(
        [Parameter(Mandatory=$true)][string]$MemoryId,
        [Parameter(Mandatory=$true)][string]$Text
    )
    $all = Get-AgentMemoryRecords
    $found = $null
    foreach ($r in @($all)) {
        if ([string](Get-AgentProperty -Object $r -Name 'memory_id') -eq $MemoryId) { $found = $r }
    }
    if ($null -eq $found) { throw ('找不到记忆：{0}' -f $MemoryId) }
    $corr = Add-AgentMemory -Text $Text -Type 'correction' -Supersedes $MemoryId
    return $corr
}

function Test-AgentTextMatch {
    param([string]$Haystack, [string]$Needle)
    if ([string]::IsNullOrWhiteSpace($Needle)) { return $true }
    if ([string]::IsNullOrWhiteSpace($Haystack)) { return $false }
    return $Haystack.ToLowerInvariant().Contains($Needle.ToLowerInvariant())
}

function Search-AgentMemoryAndEvents {
    param([string]$Text, [switch]$IncludeSuperseded)
    $hits = New-Object System.Collections.Generic.List[object]
    if ($IncludeSuperseded) {
        $mems = Get-AgentMemoryRecords
    } else {
        $mems = Get-ActiveMemories
    }
    foreach ($m in @($mems)) {
        $body = [string](Get-AgentProperty -Object $m -Name 'body' -Default '')
        $id = [string](Get-AgentProperty -Object $m -Name 'memory_id' -Default '')
        if ((Test-AgentTextMatch -Haystack $body -Needle $Text) -or (Test-AgentTextMatch -Haystack $id -Needle $Text)) {
            [void]$hits.Add([ordered]@{ kind = 'memory'; record = $m })
        }
    }
    foreach ($e in (Get-AgentEventList)) {
        $del = [bool](Get-AgentProperty -Object $e -Name 'is_deleted' -Default $false)
        if ($del) { continue }
        $eid = [string](Get-AgentProperty -Object $e -Name 'event_id' -Default '')
        $payload = Get-AgentProperty -Object $e -Name 'payload' -Default $null
        $blob = (ConvertTo-AgentJson -Value $payload)
        if ((Test-AgentTextMatch -Haystack $blob -Needle $Text) -or (Test-AgentTextMatch -Haystack $eid -Needle $Text)) {
            [void]$hits.Add([ordered]@{ kind = 'event'; record = $e })
        }
    }
    return ,$hits.ToArray()
}


# 核心长文记忆：只描述主人这个人。不是日记存档，也不是报告汇编。
# 按主题段召回；禁止把整篇长文一次性塞进提示或日报。

function Get-AgentMemoryDir {
    $paths = Get-AgentPaths
    $dir = Join-AgentPath @($paths.DataDir, 'memory')
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    return $dir
}

function Get-AgentCoreMemoryPath {
    return (Join-AgentPath @((Get-AgentMemoryDir), 'core.md'))
}

function Get-AgentCoreMemoryStampPath {
    param([Parameter(Mandatory=$true)][string]$Name)
    return (Join-AgentPath @((Get-AgentMemoryDir), $Name))
}

function Get-AgentCoreMemoryTopicNames {
    return @('性格', '习惯', '志向与想法', '身体状况', '梦想', '近况', '未来目标')
}

function Resolve-AgentCoreMemoryTopic {
    param([string]$Topic)
    $t = [string]$Topic
    if ([string]::IsNullOrWhiteSpace($t)) { return $null }
    $t = $t.Trim()
    foreach ($name in (Get-AgentCoreMemoryTopicNames)) {
        if ([string]::Equals($t, $name, [System.StringComparison]::OrdinalIgnoreCase)) { return $name }
    }
    $map = @{
        '性格' = '性格'; '个性' = '性格'; 'personality' = '性格'
        '习惯' = '习惯'; '作息' = '习惯'; '日程' = '习惯'; '日常' = '习惯'; '作息与日程' = '习惯'; 'schedule' = '习惯'; 'habits' = '习惯'; 'routine' = '习惯'
        '志向与想法' = '志向与想法'; '志向' = '志向与想法'; '想法' = '志向与想法'; 'ambitions' = '志向与想法'; 'ideas' = '志向与想法'
        '身体状况' = '身体状况'; '身体' = '身体状况'; '体况' = '身体状况'; '体态' = '身体状况'; 'physique' = '身体状况'; 'body' = '身体状况'
        '梦想' = '梦想'; 'dreams' = '梦想'
        '近况' = '近况'; '近期' = '近况'; '最近在做' = '近况'; 'recent' = '近况'
        '未来目标' = '未来目标'; '目标' = '未来目标'; 'goals' = '未来目标'
    }
    $key = $t.ToLowerInvariant()
    if ($map.ContainsKey($t)) { return [string]$map[$t] }
    if ($map.ContainsKey($key)) { return [string]$map[$key] }
    return $null
}

function Get-AgentCoreMemoryEmptyBodySentinel {
    return [string][char]0xFF08 + '暂无足够依据' + [string][char]0xFF09
}

function Test-AgentCoreMemoryBodyHasFacts {
    param([string]$Body)
    $s = [string]$Body
    if ([string]::IsNullOrWhiteSpace($s)) { return $false }
    $s = $s.Trim()
    if ($s -eq (Get-AgentCoreMemoryEmptyBodySentinel)) { return $false }
    return $true
}

function Read-AgentCoreMemoryText {
    $path = Get-AgentCoreMemoryPath
    if (-not (Test-Path -LiteralPath $path)) { return '' }
    return [System.IO.File]::ReadAllText($path, (Get-AgentUtf8 -Bom))
}

function Write-AgentMemorySidecar {
    param([string]$Name, $Object)
    $path = Get-AgentCoreMemoryStampPath -Name $Name
    $json = ConvertTo-AgentJson -Value $Object
    $bytes = (Get-AgentUtf8).GetBytes($json)
    [System.IO.File]::WriteAllBytes($path, $bytes)
    return $path
}

function Read-AgentMemorySidecar {
    param([string]$Name)
    $path = Get-AgentCoreMemoryStampPath -Name $Name
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    try {
        $raw = [System.IO.File]::ReadAllText($path, (Get-AgentUtf8))
        if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
        return (ConvertFrom-Json -InputObject $raw)
    } catch {
        return $null
    }
}

function Split-AgentCoreMemoryDocument {
    param([string]$Text)
    $topics = @(Get-AgentCoreMemoryTopicNames)
    $preamble = ''
    $sections = [ordered]@{}
    foreach ($t in $topics) { $sections[$t] = '' }
    if ([string]::IsNullOrWhiteSpace($Text)) {
        return [ordered]@{ preamble = $preamble; sections = $sections }
    }
    $lines = $Text -split "`r`n|`n|`r", -1
    $current = $null
    $buf = New-Object System.Collections.Generic.List[string]
    $preBuf = New-Object System.Collections.Generic.List[string]
    $headingRe = '^\s*##\s+(.+?)\s*$'
    foreach ($line in $lines) {
        $m = [regex]::Match([string]$line, $headingRe)
        if ($m.Success) {
            $resolved = Resolve-AgentCoreMemoryTopic -Topic $m.Groups[1].Value
            if ($null -ne $resolved) {
                if ($null -eq $current) {
                    $preamble = [string]::Join("`n", $preBuf.ToArray()).TrimEnd()
                } else {
                    $sections[$current] = [string]::Join("`n", $buf.ToArray()).TrimEnd()
                }
                $current = $resolved
                $buf = New-Object System.Collections.Generic.List[string]
                continue
            }
        }
        if ($null -eq $current) {
            [void]$preBuf.Add([string]$line)
        } else {
            [void]$buf.Add([string]$line)
        }
    }
    if ($null -eq $current) {
        $preamble = [string]::Join("`n", $preBuf.ToArray()).TrimEnd()
    } else {
        $sections[$current] = [string]::Join("`n", $buf.ToArray()).TrimEnd()
    }
    return [ordered]@{ preamble = $preamble; sections = $sections }
}

function Format-AgentCoreMemoryDocument {
    param($Document)
    $preamble = ''
    $sections = $null
    if ($null -ne $Document) {
        $preamble = [string](Get-AgentProperty -Object $Document -Name 'preamble' -Default '')
        $sections = Get-AgentProperty -Object $Document -Name 'sections' -Default $null
    }
    if ([string]::IsNullOrWhiteSpace($preamble)) {
        $preamble = "# 个人长期记忆`n`n本文件是 Cortana 对主人这个人的核心长期记忆。只描述此人是谁，不是日记原文或报告存档。"
    }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append($preamble.TrimEnd())
    [void]$sb.Append("`n`n")
    foreach ($name in (Get-AgentCoreMemoryTopicNames)) {
        [void]$sb.Append('## ')
        [void]$sb.Append($name)
        [void]$sb.Append("`n`n")
        $body = ''
        if ($null -ne $sections) {
            try { $body = [string]$sections[$name] } catch { $body = [string](Get-AgentProperty -Object $sections -Name $name -Default '') }
        }
        if (-not [string]::IsNullOrWhiteSpace($body)) {
            [void]$sb.Append($body.TrimEnd())
            [void]$sb.Append("`n`n")
        }
    }
    return $sb.ToString().TrimEnd() + "`n"
}

function Write-AgentCoreMemoryDocument {
    param($Document)
    $path = Get-AgentCoreMemoryPath
    $dir = Get-AgentMemoryDir
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $text = Format-AgentCoreMemoryDocument -Document $Document
    $bytes = (Get-AgentUtf8 -Bom).GetBytes($text)
    [System.IO.File]::WriteAllBytes($path, $bytes)
    return $path
}

function Get-AgentCoreMemorySection {
    param([string]$Topic)
    $resolved = Resolve-AgentCoreMemoryTopic -Topic $Topic
    if ($null -eq $resolved) { return '' }
    $doc = Split-AgentCoreMemoryDocument -Text (Read-AgentCoreMemoryText)
    $body = ''
    try { $body = [string]$doc.sections[$resolved] } catch { $body = '' }
    if ([string]::IsNullOrWhiteSpace($body)) { return '' }
    return $body.Trim()
}

function Get-AgentCoreMemoryBriefingSegments {
    $doc = Split-AgentCoreMemoryDocument -Text (Read-AgentCoreMemoryText)
    $sb = New-Object System.Text.StringBuilder
    $totalCap = 1600
    $perCap = 220
    foreach ($name in (Get-AgentCoreMemoryTopicNames)) {
        $body = ''
        try { $body = [string]$doc.sections[$name] } catch { $body = '' }
        $body = $body.Trim()
        if (-not (Test-AgentCoreMemoryBodyHasFacts -Body $body)) { continue }
        if ($body.Length -gt $perCap) { $body = $body.Substring(0, $perCap).TrimEnd() + '...' }
        $chunk = ('{0}：{1}' -f $name, $body)
        if (($sb.Length + $chunk.Length + 1) -gt $totalCap) {
            $remain = $totalCap - $sb.Length - 1
            if ($remain -gt 20) {
                [void]$sb.AppendLine($chunk.Substring(0, $remain).TrimEnd() + '...')
            }
            break
        }
        [void]$sb.AppendLine($chunk)
    }
    $text = $sb.ToString().TrimEnd()
    if ([string]::IsNullOrWhiteSpace($text)) {
        return '（核心长文尚无足够主题段，或仍待首次写入。）'
    }
    return $text
}

function New-AgentCoreMemorySkeleton {
    $path = Get-AgentCoreMemoryPath
    if (Test-Path -LiteralPath $path) {
        return [ordered]@{ path = $path; created = $false; message = 'core.md already exists' }
    }
    $null = Write-AgentCoreMemoryDocument -Document ([ordered]@{
        preamble = "# 个人长期记忆`n`n本文件是 Cortana 对主人这个人的核心长期记忆。只描述此人是谁，不是日记原文或报告存档。"
        sections = [ordered]@{}
    })
    return [ordered]@{ path = $path; created = $true; message = 'wrote heading skeleton' }
}

function Set-AgentCoreMemoryPendingSeed {
    param([switch]$Clear, [string]$Reason = 'initial-seed')
    if ($Clear) {
        $path = Get-AgentCoreMemoryStampPath -Name 'pending_seed.json'
        $obj = [ordered]@{
            pending        = $false
            cleared_at_utc = (Get-AgentUtcNowString)
        }
        $null = Write-AgentMemorySidecar -Name 'pending_seed.json' -Object $obj
        return $obj
    }
    $obj = [ordered]@{
        pending        = $true
        reason         = $Reason
        created_at_utc = (Get-AgentUtcNowString)
    }
    $null = Write-AgentMemorySidecar -Name 'pending_seed.json' -Object $obj
    return $obj
}

function Test-AgentCoreMemorySeedPending {
    $obj = Read-AgentMemorySidecar -Name 'pending_seed.json'
    if ($null -eq $obj) { return $false }
    return [bool](Get-AgentProperty -Object $obj -Name 'pending' -Default $false)
}

function Test-AgentCoreMemoryAlreadySeeded {
    $stamp = Read-AgentMemorySidecar -Name 'seed_stamp.json'
    if ($null -ne $stamp) {
        if ([bool](Get-AgentProperty -Object $stamp -Name 'seeded' -Default $false)) { return $true }
    }
    $text = Read-AgentCoreMemoryText
    if ([string]::IsNullOrWhiteSpace($text)) { return $false }
    $doc = Split-AgentCoreMemoryDocument -Text $text
    foreach ($name in (Get-AgentCoreMemoryTopicNames)) {
        $body = ''
        try { $body = [string]$doc.sections[$name] } catch { $body = '' }
        if (Test-AgentCoreMemoryBodyHasFacts -Body $body) { return $true }
    }
    return $false
}

function Test-AgentCoreMemoryJournalConsent {
    if (Get-Command -Name Test-AgentHasContentApiConsent -ErrorAction SilentlyContinue) {
        return [bool](Test-AgentHasContentApiConsent -Kind 'journal')
    }
    if ($null -eq $script:AgentConfig) { return $false }
    $priv = Get-AgentProperty -Object $script:AgentConfig -Name 'privacy' -Default $null
    if ($null -ne $priv) {
        $fromPriv = [bool](Get-AgentProperty -Object $priv -Name 'personal_journal_api_consent' -Default $false)
        if ($fromPriv) { return $true }
    }
    return [bool](Get-AgentProperty -Object $script:AgentConfig -Name 'personal_journal_api_consent' -Default $false)
}

function Protect-AgentCoreMemoryExtractText {
    param([string]$Text, [int]$MaxLength = 1500)
    $s = [string]$Text
    if ([string]::IsNullOrWhiteSpace($s)) { return '' }
    $s = [regex]::Replace($s, 'https?://\S+', '[url]')
    $s = [regex]::Replace($s, 'www\.\S+', '[url]')
    $s = $s.Trim()
    if ($MaxLength -gt 0 -and $s.Length -gt $MaxLength) {
        $s = $s.Substring(0, $MaxLength).TrimEnd() + '...'
    }
    return $s
}

function Get-AgentCoreMemoryCompactExtract {
    param([string]$LocalDate, [switch]$AllFiles)
    $result = [ordered]@{
        ok          = $false
        file_count  = 0
        used_count  = 0
        text        = ''
        message     = ''
    }
    $dir = $null
    if (Get-Command -Name Get-AgentJournalDirectory -ErrorAction SilentlyContinue) {
        $dir = Get-AgentJournalDirectory
    }
    if ([string]::IsNullOrWhiteSpace($dir) -or -not (Test-Path -LiteralPath $dir)) {
        $result['message'] = 'journal directory missing'
        return $result
    }
    $files = @()
    try {
        if (Get-Command -Name Get-AgentJournalFilePaths -ErrorAction SilentlyContinue) {
            $files = @(Get-AgentJournalFilePaths -Directory $dir)
        } else {
            $files = [System.IO.Directory]::GetFiles($dir)
        }
    } catch {
        $result['message'] = 'journal directory unreadable'
        return $result
    }
    $sb = New-Object System.Text.StringBuilder
    $used = 0
    $totalCap = 4500
    foreach ($f in $files) {
        if (Get-Command -Name Test-AgentIsReparsePoint -ErrorAction SilentlyContinue) {
            if (Test-AgentIsReparsePoint -PathText $f) { continue }
        }
        $result['file_count'] = [int]$result['file_count'] + 1
        $name = [System.IO.Path]::GetFileName($f)
        $isNotes = $false
        if (Get-Command -Name Test-AgentIsWorkNotesFileName -ErrorAction SilentlyContinue) {
            $isNotes = [bool](Test-AgentIsWorkNotesFileName -FileName $name)
        }
        if ($isNotes) {
            $note = ('[{0}] 金融/工作笔记文件已看到文件名；不要把账本、数字或流水写入长文。' -f $name)
            if (($sb.Length + $note.Length + 2) -le $totalCap) {
                [void]$sb.AppendLine($note)
                $used++
            }
            continue
        }
        $ex = $null
        if (Get-Command -Name Get-AgentPlainTextFromLocalFile -ErrorAction SilentlyContinue) {
            $ex = Get-AgentPlainTextFromLocalFile -PathText $f
        }
        $ok = $false
        $tx = ''
        if ($null -ne $ex) {
            $ok = [bool](Get-AgentProperty -Object $ex -Name 'ok' -Default $false)
            $tx = [string](Get-AgentProperty -Object $ex -Name 'text' -Default '')
        }
        if (-not $ok -or [string]::IsNullOrWhiteSpace($tx)) {
            $miss = ('[{0}] 未能抽出可用于描述此人的正文。' -f $name)
            if (($sb.Length + $miss.Length + 2) -le $totalCap) {
                [void]$sb.AppendLine($miss)
            }
            continue
        }
        $compact = Protect-AgentCoreMemoryExtractText -Text $tx -MaxLength 1500
        if ([string]::IsNullOrWhiteSpace($compact)) { continue }
        $label = $name
        if (-not $AllFiles -and -not [string]::IsNullOrWhiteSpace($LocalDate)) {
            $label = ('{0}（对照日期 {1}）' -f $name, $LocalDate)
        }
        $block = ('[{0}]' -f $label) + "`n" + $compact
        if (($sb.Length + $block.Length + 2) -gt $totalCap) {
            $remain = $totalCap - $sb.Length - 8
            if ($remain -gt 40) {
                [void]$sb.AppendLine($block.Substring(0, $remain).TrimEnd() + '...')
                $used++
            }
            break
        }
        [void]$sb.AppendLine($block)
        [void]$sb.AppendLine('')
        $used++
    }
    $result['used_count'] = $used
    $result['text'] = $sb.ToString().TrimEnd()
    if ($used -gt 0 -or $result['file_count'] -gt 0) {
        $result['ok'] = $true
        $result['message'] = 'compact extract ready'
    } else {
        $result['message'] = 'no journal files'
    }
    return $result
}

function Get-AgentCoreMemoryOfficialReportCompactExtract {
    param([string]$LocalDate, [switch]$AllDates)
    $result = [ordered]@{
        ok          = $false
        file_count  = 0
        used_count  = 0
        text        = ''
        message     = ''
        report_ids  = @()
        dates       = @()
    }
    $dir = $null
    try {
        if (Get-Command -Name Get-AgentPaths -ErrorAction SilentlyContinue) {
            $dir = [string]((Get-AgentPaths).ReportsDir)
        }
    } catch {
        $dir = $null
    }
    if ([string]::IsNullOrWhiteSpace($dir)) {
        $root = $script:AgentRoot
        if ([string]::IsNullOrWhiteSpace($root)) { $root = 'D:\TCortana' }
        $dir = Join-Path $root 'data\reports'
    }
    if ([string]::IsNullOrWhiteSpace($dir) -or -not (Test-Path -LiteralPath $dir)) {
        $result['message'] = 'reports directory missing'
        return $result
    }
    $files = @()
    try {
        $files = @([System.IO.Directory]::GetFiles($dir, 'rep_*.md'))
    } catch {
        $result['message'] = 'reports directory unreadable'
        return $result
    }
    $byDate = @{}
    foreach ($f in $files) {
        if (Get-Command -Name Test-AgentIsReparsePoint -ErrorAction SilentlyContinue) {
            if (Test-AgentIsReparsePoint -PathText $f) { continue }
        }
        $result['file_count'] = [int]$result['file_count'] + 1
        $raw = ''
        try {
            $enc = $null
            if (Get-Command -Name Get-AgentUtf8 -ErrorAction SilentlyContinue) {
                $enc = Get-AgentUtf8
            } else {
                $enc = New-Object System.Text.UTF8Encoding $false
            }
            $raw = [System.IO.File]::ReadAllText($f, $enc)
        } catch {
            continue
        }
        if ([string]::IsNullOrWhiteSpace($raw)) { continue }
        $status = ''
        $sm = [regex]::Match($raw, '(?m)^-\s*模型状态：\s*(.+)$')
        if ($sm.Success) { $status = $sm.Groups[1].Value.Trim() }
        if ([string]::IsNullOrWhiteSpace($status)) { continue }
        if ($status -notmatch '(?i)deepseek') { continue }
        if ($status -match '无外部\s*API' -or $status -match '规则摘要') { continue }
        $date = ''
        $dm = [regex]::Match($raw, '(?m)^#\s*日终复盘\s+(\d{4}-\d{2}-\d{2})')
        if ($dm.Success) { $date = $dm.Groups[1].Value }
        if ([string]::IsNullOrWhiteSpace($date)) {
            $name = [System.IO.Path]::GetFileName($f)
            $fm = [regex]::Match($name, '^rep_(\d{4})(\d{2})(\d{2})_')
            if ($fm.Success) {
                $date = '{0}-{1}-{2}' -f $fm.Groups[1].Value, $fm.Groups[2].Value, $fm.Groups[3].Value
            }
        }
        if ([string]::IsNullOrWhiteSpace($date)) { continue }
        if (-not $AllDates -and -not [string]::IsNullOrWhiteSpace($LocalDate) -and $date -ne $LocalDate) { continue }
        $rid = ''
        $rm = [regex]::Match($raw, '(?m)^-\s*报告 ID：\s*(\S+)')
        if ($rm.Success) { $rid = $rm.Groups[1].Value.Trim() }
        if ([string]::IsNullOrWhiteSpace($rid)) {
            $rid = [System.IO.Path]::GetFileNameWithoutExtension($f)
        }
        $genAt = $null
        $gm = [regex]::Match($raw, '(?m)^-\s*生成时间（本地）：\s*(\d{4}-\d{2}-\d{2}\s+\d{2}:\d{2}:\d{2})')
        if ($gm.Success) {
            try {
                $genAt = [datetime]::ParseExact($gm.Groups[1].Value.Trim(), 'yyyy-MM-dd HH:mm:ss', [System.Globalization.CultureInfo]::InvariantCulture)
            } catch {
                $genAt = $null
            }
        }
        if ($null -eq $genAt) {
            try { $genAt = [System.IO.File]::GetLastWriteTime($f) } catch { $genAt = [datetime]::MinValue }
        }
        $body = $raw
        $cut = $body.IndexOf('## 评分入口')
        if ($cut -ge 0) { $body = $body.Substring(0, $cut) }
        $cand = [ordered]@{
            path          = $f
            date          = $date
            report_id     = $rid
            generated_at  = $genAt
            body          = $body
        }
        if (-not $byDate.ContainsKey($date)) {
            $byDate[$date] = $cand
        } elseif ($genAt -gt $byDate[$date].generated_at) {
            $byDate[$date] = $cand
        }
    }
    $dates = @($byDate.Keys | Sort-Object)
    $sb = New-Object System.Text.StringBuilder
    $used = 0
    $totalCap = 1800
    $ids = New-Object System.Collections.Generic.List[string]
    foreach ($d in $dates) {
        $cand = $byDate[$d]
        $compact = Protect-AgentCoreMemoryExtractText -Text ([string]$cand.body) -MaxLength 900
        if ([string]::IsNullOrWhiteSpace($compact)) { continue }
        $block = ('[官方日报 {0} / {1}]' -f $cand.date, $cand.report_id) + "`n" + $compact
        if (($sb.Length + $block.Length + 2) -gt $totalCap) {
            $remain = $totalCap - $sb.Length - 8
            if ($remain -gt 40) {
                [void]$sb.AppendLine($block.Substring(0, $remain).TrimEnd() + '...')
                $used++
                [void]$ids.Add([string]$cand.report_id)
            }
            break
        }
        [void]$sb.AppendLine($block)
        [void]$sb.AppendLine('')
        $used++
        [void]$ids.Add([string]$cand.report_id)
    }
    $result['used_count'] = $used
    $result['text'] = $sb.ToString().TrimEnd()
    $result['report_ids'] = @($ids)
    $result['dates'] = @($dates)
    if ($used -gt 0) {
        $result['ok'] = $true
        $result['message'] = 'official report extract ready'
    } else {
        $result['message'] = 'no official deepseek reports'
    }
    return $result
}
function Invoke-AgentDeepSeekMemoryComplete {
    param([string]$Text, [string]$SystemPrompt, [int]$TimeoutSeconds = 90, [int]$MaxChars = 8000)
    if (-not (Get-Command -Name Get-DeepSeekGate -ErrorAction SilentlyContinue)) {
        return [ordered]@{ ok = $false; sent = $false; status = 'missing'; message = 'DeepSeek client not loaded' }
    }
    $gate = Get-DeepSeekGate -Use 'extracted_text_analysis'
    if (-not $gate.would_send_request) {
        return [ordered]@{ ok = $false; sent = $false; status = $gate.status; message = ('DeepSeek not called: {0}' -f ($gate.reasons -join '; ')) }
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
    if ($MaxChars -gt 0 -and $content.Length -gt $MaxChars) { $content = $content.Substring(0, $MaxChars) }
    return [ordered]@{
        ok      = $true
        sent    = $true
        status  = 'ok'
        model   = $gate.model
        message = $content
    }
}

function Remove-AgentMarkdownFence {
    param([string]$Text)
    $s = [string]$Text
    if ([string]::IsNullOrWhiteSpace($s)) { return '' }
    $s = $s.Trim()
    $s = [regex]::Replace($s, '^```(?:markdown|md|json)?\s*\r?\n', '')
    $s = [regex]::Replace($s, '\r?\n```\s*$', '')
    return $s.Trim()
}

function Invoke-AgentCoreMemorySeedIfDue {
    $blank = [ordered]@{ skipped = $true; seeded = $false; reason = 'no-op' }
    try {
        $null = Get-AgentMemoryDir
        $null = New-AgentCoreMemorySkeleton
        if (Test-AgentCoreMemoryAlreadySeeded) {
            if (Test-AgentCoreMemorySeedPending) { $null = Set-AgentCoreMemoryPendingSeed -Clear }
            return [ordered]@{ skipped = $true; seeded = $true; reason = 'already-seeded' }
        }
        if (-not (Test-AgentCoreMemorySeedPending)) {
            return [ordered]@{ skipped = $true; seeded = $false; reason = 'not-pending' }
        }
        $inWindow = $false
        if (Get-Command -Name Test-AgentInDeepSeekCallWindow -ErrorAction SilentlyContinue) {
            $inWindow = [bool](Test-AgentInDeepSeekCallWindow)
        }
        if (-not $inWindow) {
            return [ordered]@{ skipped = $true; seeded = $false; reason = 'outside-window' }
        }
        if (-not (Test-AgentCoreMemoryJournalConsent)) {
            Write-AgentHost -Level 'WARN' -Message 'Invoke-AgentCoreMemorySeedIfDue failed: journal API consent is not granted'
            return [ordered]@{ skipped = $true; seeded = $false; reason = 'no-consent' }
        }
        $extract = Get-AgentCoreMemoryCompactExtract -AllFiles
        if (-not [bool]$extract.ok -or [string]::IsNullOrWhiteSpace([string]$extract.text)) {
            return [ordered]@{ skipped = $true; seeded = $false; reason = 'no-extract' }
        }
        $reportExtract = Get-AgentCoreMemoryOfficialReportCompactExtract -AllDates
        $sys = @'
你在为 Cortana 写一份唯一的核心长文记忆。只描述主人这一个人。唯一目的是说明此人是谁。只写日记（及 journal 目录中的亲写材料）和官方 AI 日报所能支撑的内容，不要编造没有依据的事实。若日记与官方日报冲突，以日记为准。官方日报是 Cortana 自己的摘要，不是用户原文。不要写成日记汇编、报告存档、账本或原始数据摘抄，不要复制代码、网址或账本数字。习惯一节须包含作息与日常节奏；身体状况须包含此刻的身体状态。若某一节缺少依据，正文只写（暂无足够依据）。

只输出 Markdown，并按此顺序使用这些二级标题：
## 性格
## 习惯
## 志向与想法
## 身体状况
## 梦想
## 近况
## 未来目标
'@
        $reportText = [string]$reportExtract.text
        if ([string]::IsNullOrWhiteSpace($reportText)) {
            $reportText = '（没有可用的官方 DeepSeek 日报摘录）'
        }
        $journalText = [string]$extract.text
        if ($journalText.Length -gt 5000) { $journalText = $journalText.Substring(0, 5000) + '...' }
        $user = "下面有两份依据，请据此写第一版核心长文。日记与用户亲写材料优先；若与官方日报冲突，以日记为准。官方日报是 Cortana 自己的摘要，不是用户原文。`n`n【日记与本地笔记紧凑摘录（已去掉账本原文）】`n" + $journalText + "`n`n【官方 AI 日报紧凑摘录】`n" + $reportText
        if ($user.Length -gt 7200) { $user = $user.Substring(0, 7200) + '...' }
        $ai = Invoke-AgentDeepSeekMemoryComplete -Text $user -SystemPrompt $sys -TimeoutSeconds 90 -MaxChars 8000
        if (-not [bool]$ai.ok) {
            Write-AgentHost -Level 'WARN' -Message ('Invoke-AgentCoreMemorySeedIfDue failed: {0}' -f [string]$ai.message)
            return [ordered]@{ skipped = $false; seeded = $false; reason = 'deepseek-failed'; message = [string]$ai.message }
        }
        $md = Remove-AgentMarkdownFence -Text ([string]$ai.message)
        $doc = Split-AgentCoreMemoryDocument -Text $md
        $factCount = 0
        foreach ($name in (Get-AgentCoreMemoryTopicNames)) {
            $body = ''
            try { $body = [string]$doc.sections[$name] } catch { $body = '' }
            if (Test-AgentCoreMemoryBodyHasFacts -Body $body) { $factCount++ }
        }
        if ($factCount -le 0) {
            Write-AgentHost -Level 'WARN' -Message 'Invoke-AgentCoreMemorySeedIfDue failed: model output had no usable sections'
            return [ordered]@{ skipped = $false; seeded = $false; reason = 'empty-sections' }
        }
        $null = Write-AgentCoreMemoryDocument -Document $doc
        $stamp = [ordered]@{
            seeded         = $true
            at_utc         = (Get-AgentUtcNowString)
            file_count     = [int]$extract.file_count
            used_count     = [int]$extract.used_count
            report_ids     = @($reportExtract.report_ids)
            report_count   = [int]$reportExtract.used_count
            model          = [string]$ai.model
            section_facts  = $factCount
        }
        $null = Write-AgentMemorySidecar -Name 'seed_stamp.json' -Object $stamp
        $null = Set-AgentCoreMemoryPendingSeed -Clear
        Write-AgentHost -Message 'Core long-form memory seed written.'
        return [ordered]@{ skipped = $false; seeded = $true; reason = 'seeded'; file_count = [int]$extract.file_count; report_ids = @($reportExtract.report_ids) }
    } catch {
        Write-AgentHost -Level 'WARN' -Message ('Invoke-AgentCoreMemorySeedIfDue failed: {0}' -f $_.Exception.Message)
        return [ordered]@{ skipped = $true; seeded = $false; reason = 'error' }
    }
}

function ConvertFrom-AgentCoreMemoryUpdateJson {
    param([string]$Text)
    $s = Remove-AgentMarkdownFence -Text $Text
    if ([string]::IsNullOrWhiteSpace($s)) { return $null }
    $start = $s.IndexOf('{')
    $end = $s.LastIndexOf('}')
    if ($start -ge 0 -and $end -gt $start) {
        $s = $s.Substring($start, ($end - $start + 1))
    }
    try {
        return (ConvertFrom-Json -InputObject $s)
    } catch {
        return $null
    }
}

function Add-AgentCoreMemorySectionAppend {
    param([string]$Topic, [string]$Text)
    $resolved = Resolve-AgentCoreMemoryTopic -Topic $Topic
    if ($null -eq $resolved) { return $false }
    $add = [string]$Text
    if ([string]::IsNullOrWhiteSpace($add)) { return $false }
    $add = $add.Trim()
    $doc = Split-AgentCoreMemoryDocument -Text (Read-AgentCoreMemoryText)
    $body = ''
    try { $body = [string]$doc.sections[$resolved] } catch { $body = '' }
    $body = [string]$body
    $normBody = [regex]::Replace($body, '\s+', ' ').Trim()
    $normAdd = [regex]::Replace($add, '\s+', ' ').Trim()
    if (-not [string]::IsNullOrWhiteSpace($normAdd) -and $normBody.IndexOf($normAdd, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
        return $false
    }
    if ([string]::IsNullOrWhiteSpace($body) -or ($body.Trim() -eq (Get-AgentCoreMemoryEmptyBodySentinel))) {
        $doc.sections[$resolved] = $add
    } else {
        $doc.sections[$resolved] = $body.TrimEnd() + "`n`n" + $add
    }
    $null = Write-AgentCoreMemoryDocument -Document $doc
    return $true
}

function Format-AgentCoreMemoryReminderMarkdown {
    param($Reminders)
    $items = New-Object System.Collections.Generic.List[string]
    foreach ($r in @($Reminders)) {
        $t = [string]$r
        if (-not [string]::IsNullOrWhiteSpace($t)) { [void]$items.Add($t.Trim()) }
    }
    if ($items.Count -eq 0) { return '' }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine('## 长期记忆提醒')
    [void]$sb.AppendLine('')
    foreach ($t in $items) {
        [void]$sb.Append('- ')
        [void]$sb.AppendLine($t)
    }
    return $sb.ToString().TrimEnd() + "`n"
}

function Add-AgentReportMemoryReminders {
    param(
        [Parameter(Mandatory=$true)][string]$MarkdownPath,
        [string]$Reminders
    )
    $text = [string]$Reminders
    if ([string]::IsNullOrWhiteSpace($text)) { return [ordered]@{ ok = $true; appended = $false } }
    if (-not (Test-Path -LiteralPath $MarkdownPath)) {
        return [ordered]@{ ok = $false; appended = $false; message = 'report markdown missing' }
    }
    if ($text -notmatch '(?m)^##\s*长期记忆提醒') {
        $text = Format-AgentCoreMemoryReminderMarkdown -Reminders @($text)
    }
    if ([string]::IsNullOrWhiteSpace($text)) { return [ordered]@{ ok = $true; appended = $false } }
    $raw = [System.IO.File]::ReadAllText($MarkdownPath, (Get-AgentUtf8 -Bom))
    $marker = '## 评分入口'
    $idx = $raw.IndexOf($marker)
    if ($idx -ge 0) {
        $raw = $raw.Substring(0, $idx).TrimEnd() + "`n`n" + $text.TrimEnd() + "`n`n" + $raw.Substring($idx)
    } else {
        $raw = $raw.TrimEnd() + "`n`n" + $text.TrimEnd() + "`n"
    }
    $bytes = (Get-AgentUtf8 -Bom).GetBytes($raw)
    [System.IO.File]::WriteAllBytes($MarkdownPath, $bytes)
    return [ordered]@{ ok = $true; appended = $true }
}

function Set-AgentCoreMemoryPendingUpdate {
    param([string]$LocalDate, [switch]$Clear)
    if ($Clear) {
        $obj = [ordered]@{ pending = $false; local_date = $LocalDate; cleared_at_utc = (Get-AgentUtcNowString) }
        $null = Write-AgentMemorySidecar -Name 'pending_update.json' -Object $obj
        return $obj
    }
    $obj = [ordered]@{
        pending        = $true
        local_date     = $LocalDate
        created_at_utc = (Get-AgentUtcNowString)
    }
    $null = Write-AgentMemorySidecar -Name 'pending_update.json' -Object $obj
    return $obj
}

function Invoke-AgentCoreMemoryDailyUpdate {
    param([string]$LocalDate)
    $blank = [ordered]@{ ok = $false; skipped = $true; reminder_markdown = ''; reason = 'no-op' }
    try {
        $null = Get-AgentMemoryDir
        $null = New-AgentCoreMemorySkeleton
        if ([string]::IsNullOrWhiteSpace($LocalDate)) {
            if (Get-Command -Name Get-AgentLocalDateToday -ErrorAction SilentlyContinue) {
                $LocalDate = Get-AgentLocalDateToday
            }
        }
        if ([string]::IsNullOrWhiteSpace($LocalDate)) {
            return [ordered]@{ ok = $false; skipped = $true; reminder_markdown = ''; reason = 'no-date' }
        }
        $last = Read-AgentMemorySidecar -Name 'update_stamp.json'
        if ($null -ne $last) {
            $lastDate = [string](Get-AgentProperty -Object $last -Name 'local_date' -Default '')
            if ($lastDate -eq $LocalDate) {
                $prevMd = [string](Get-AgentProperty -Object $last -Name 'reminder_markdown' -Default '')
                return [ordered]@{ ok = $true; skipped = $true; reminder_markdown = $prevMd; reason = 'already-updated' }
            }
        }
        $inWindow = $false
        if (Get-Command -Name Test-AgentInDeepSeekCallWindow -ErrorAction SilentlyContinue) {
            $inWindow = [bool](Test-AgentInDeepSeekCallWindow)
        }
        if (-not $inWindow) {
            $null = Set-AgentCoreMemoryPendingUpdate -LocalDate $LocalDate
            return [ordered]@{ ok = $true; skipped = $true; reminder_markdown = ''; reason = 'outside-window' }
        }
        if (Test-AgentCoreMemorySeedPending) {
            $null = Invoke-AgentCoreMemorySeedIfDue
        }
        if (-not (Test-AgentCoreMemoryAlreadySeeded)) {
            $null = Set-AgentCoreMemoryPendingUpdate -LocalDate $LocalDate
            return [ordered]@{ ok = $true; skipped = $true; reminder_markdown = ''; reason = 'seed-pending' }
        }
        if (-not (Test-AgentCoreMemoryJournalConsent)) {
            Write-AgentHost -Level 'WARN' -Message 'Invoke-AgentCoreMemoryDailyUpdate failed: journal API consent is not granted'
            $null = Set-AgentCoreMemoryPendingUpdate -LocalDate $LocalDate
            return [ordered]@{ ok = $false; skipped = $true; reminder_markdown = ''; reason = 'no-consent' }
        }
        $extract = Get-AgentCoreMemoryCompactExtract -LocalDate $LocalDate
        $exText = [string]$extract.text
        $reportExtract = Get-AgentCoreMemoryOfficialReportCompactExtract -LocalDate $LocalDate
        $reportText = [string]$reportExtract.text
        if ([string]::IsNullOrWhiteSpace($exText)) {
            $null = Write-AgentMemorySidecar -Name 'update_stamp.json' -Object ([ordered]@{
                local_date         = $LocalDate
                at_utc             = (Get-AgentUtcNowString)
                appended           = 0
                reminder_markdown  = ''
                reason             = 'no-extract'
            })
            $null = Set-AgentCoreMemoryPendingUpdate -LocalDate $LocalDate -Clear
            return [ordered]@{ ok = $true; skipped = $true; reminder_markdown = ''; reason = 'no-extract' }
        }
        $current = New-Object System.Text.StringBuilder
        foreach ($name in (Get-AgentCoreMemoryTopicNames)) {
            $body = Get-AgentCoreMemorySection -Topic $name
            if (-not (Test-AgentCoreMemoryBodyHasFacts -Body $body)) { continue }
            if ($body.Length -gt 400) { $body = $body.Substring(0, 400).TrimEnd() + '...' }
            [void]$current.AppendLine(('## {0}' -f $name))
            [void]$current.AppendLine($body)
            [void]$current.AppendLine('')
        }
        $sys = @'
你在维护 Cortana 关于主人这个人的核心长文记忆。只描述此人是谁。把今日摘录与当前各主题段对照：已有内容不要再写一遍；只有新事实才追加到对应主题；若发现重复出现的失误或模式，写入 reminders。只写日记和官方 AI 日报所能支撑的内容，不要编造事实。若日记与官方日报冲突，以日记为准。官方日报是 Cortana 自己的摘要，不是用户原文。不要复制账本、代码、网址或账本数字。只输出 JSON，形状如下：
{"appends":[{"topic":"习惯","text":"一句或一小段新事实"}],"reminders":["给用户的简短提醒"]}
topic 必须是这些之一：性格、习惯、志向与想法、身体状况、梦想、近况、未来目标。若无新事实或无提醒，使用空数组。
'@
        $reportBlock = $reportText
        if ([string]::IsNullOrWhiteSpace($reportBlock)) { $reportBlock = '（没有当日可用的官方 DeepSeek 日报摘录）' }
        $user = "对照日期：{0}`n`n【当前核心长文（按主题段摘录）】`n{1}`n`n【今日日志紧凑摘录】`n{2}`n`n【当日官方 AI 日报紧凑摘录】`n{3}" -f $LocalDate, $current.ToString().TrimEnd(), $exText, $reportBlock
        if ($user.Length -gt 7000) { $user = $user.Substring(0, 7000) + '...' }
        $ai = Invoke-AgentDeepSeekMemoryComplete -Text $user -SystemPrompt $sys -TimeoutSeconds 90 -MaxChars 4000
        if (-not [bool]$ai.ok) {
            Write-AgentHost -Level 'WARN' -Message ('Invoke-AgentCoreMemoryDailyUpdate failed: {0}' -f [string]$ai.message)
            $null = Set-AgentCoreMemoryPendingUpdate -LocalDate $LocalDate
            return [ordered]@{ ok = $false; skipped = $false; reminder_markdown = ''; reason = 'deepseek-failed'; message = [string]$ai.message }
        }
        $parsed = ConvertFrom-AgentCoreMemoryUpdateJson -Text ([string]$ai.message)
        if ($null -eq $parsed) {
            Write-AgentHost -Level 'WARN' -Message 'Invoke-AgentCoreMemoryDailyUpdate failed: could not parse update JSON'
            $null = Set-AgentCoreMemoryPendingUpdate -LocalDate $LocalDate
            return [ordered]@{ ok = $false; skipped = $false; reminder_markdown = ''; reason = 'parse-failed' }
        }
        $appended = 0
        foreach ($row in @($parsed.appends)) {
            $topic = [string](Get-AgentProperty -Object $row -Name 'topic' -Default '')
            $text = [string](Get-AgentProperty -Object $row -Name 'text' -Default '')
            if (Add-AgentCoreMemorySectionAppend -Topic $topic -Text $text) { $appended++ }
        }
        $reminders = @()
        foreach ($r in @($parsed.reminders)) {
            $t = [string]$r
            if (-not [string]::IsNullOrWhiteSpace($t)) { $reminders += $t.Trim() }
        }
        $md = Format-AgentCoreMemoryReminderMarkdown -Reminders $reminders
        $null = Write-AgentMemorySidecar -Name 'reminders.json' -Object ([ordered]@{
            local_date     = $LocalDate
            reminders      = @($reminders)
            at_utc         = (Get-AgentUtcNowString)
        })
        $null = Write-AgentMemorySidecar -Name 'update_stamp.json' -Object ([ordered]@{
            local_date         = $LocalDate
            at_utc             = (Get-AgentUtcNowString)
            appended           = $appended
            reminder_markdown  = $md
            reason             = 'updated'
        })
        $null = Set-AgentCoreMemoryPendingUpdate -LocalDate $LocalDate -Clear
        return [ordered]@{
            ok                 = $true
            skipped            = $false
            reminder_markdown  = $md
            appended           = $appended
            reason             = 'updated'
        }
    } catch {
        Write-AgentHost -Level 'WARN' -Message ('Invoke-AgentCoreMemoryDailyUpdate failed: {0}' -f $_.Exception.Message)
        return [ordered]@{ ok = $false; skipped = $true; reminder_markdown = ''; reason = 'error' }
    }
}

function Invoke-AgentCoreMemoryPendingUpdateIfDue {
    $obj = Read-AgentMemorySidecar -Name 'pending_update.json'
    if ($null -eq $obj) { return [ordered]@{ skipped = $true; reason = 'none' } }
    if (-not [bool](Get-AgentProperty -Object $obj -Name 'pending' -Default $false)) {
        return [ordered]@{ skipped = $true; reason = 'not-pending' }
    }
    $inWindow = $false
    if (Get-Command -Name Test-AgentInDeepSeekCallWindow -ErrorAction SilentlyContinue) {
        $inWindow = [bool](Test-AgentInDeepSeekCallWindow)
    }
    if (-not $inWindow) { return [ordered]@{ skipped = $true; reason = 'outside-window' } }
    $date = [string](Get-AgentProperty -Object $obj -Name 'local_date' -Default '')
    return (Invoke-AgentCoreMemoryDailyUpdate -LocalDate $date)
}

function Invoke-AgentCoreMemoryMaintenanceIfDue {
    $seed = $null
    $upd = $null
    if (Get-Command -Name Invoke-AgentCoreMemorySeedIfDue -ErrorAction SilentlyContinue) {
        $seed = Invoke-AgentCoreMemorySeedIfDue
    }
    if (Get-Command -Name Invoke-AgentCoreMemoryPendingUpdateIfDue -ErrorAction SilentlyContinue) {
        $upd = Invoke-AgentCoreMemoryPendingUpdateIfDue
    }
    $worldSeed = $null
    $worldUpd = $null
    if (Get-Command -Name Invoke-AgentWorldMemorySeedIfDue -ErrorAction SilentlyContinue) {
        $worldSeed = Invoke-AgentWorldMemorySeedIfDue
    }
    if (Get-Command -Name Invoke-AgentWorldMemoryPendingUpdateIfDue -ErrorAction SilentlyContinue) {
        $worldUpd = Invoke-AgentWorldMemoryPendingUpdateIfDue
    }
    return [ordered]@{ seed = $seed; update = $upd; world_seed = $worldSeed; world_update = $worldUpd }
}

function Show-AgentCoreMemory {
    param([string]$Topic)
    $path = $null
    try { $path = Get-AgentCoreMemoryPath } catch { throw '数据目录尚未初始化' }
    if ([string]::IsNullOrWhiteSpace($Topic)) {
        Write-Host ('核心长文：{0}' -f $path)
        $doc = Split-AgentCoreMemoryDocument -Text (Read-AgentCoreMemoryText)
        foreach ($name in (Get-AgentCoreMemoryTopicNames)) {
            $body = ''
            try { $body = [string]$doc.sections[$name] } catch { $body = '' }
            $flag = '（空）'
            if (Test-AgentCoreMemoryBodyHasFacts -Body $body) {
                $one = [regex]::Replace($body.Trim(), '\s+', ' ')
                if ($one.Length -gt 80) { $one = $one.Substring(0, 80).TrimEnd() + '...' }
                $flag = $one
            }
            Write-Host ('  ## {0}  {1}' -f $name, $flag)
        }
        return
    }
    $resolved = Resolve-AgentCoreMemoryTopic -Topic $Topic
    if ($null -eq $resolved) {
        Write-AgentHost -Level 'WARN' -Message ('未知主题：{0}' -f $Topic)
        return
    }
    $body = Get-AgentCoreMemorySection -Topic $resolved
    Write-Host ('## {0}' -f $resolved)
    if ([string]::IsNullOrWhiteSpace($body)) {
        Write-Host '（该主题段为空）'
    } else {
        Write-Host $body
    }
}

# 世界观长文记忆：只记录主人如何理解世界，以及从书籍与金句中提炼的观念。
# 不得并入 core.md，也不得写成对主人这个人的肖像。按主题段召回。

function Get-AgentWorldMemoryPath {
    return (Join-AgentPath @((Get-AgentMemoryDir), 'world.md'))
}

function Get-AgentCanonDirectory {
    $root = $script:AgentRoot
    if ([string]::IsNullOrWhiteSpace($root)) { $root = 'D:\TCortana' }
    return (Join-AgentPath @($root, 'data', 'sources'))
}

function Get-AgentLegacyCanonDirectory {
    $root = $script:AgentRoot
    if ([string]::IsNullOrWhiteSpace($root)) { $root = 'D:\TCortana' }
    return (Join-AgentPath @($root, 'canon'))
}

function Initialize-AgentCanonDirectory {
    $dir = Get-AgentCanonDirectory
    $parent = Split-Path -Parent $dir
    if (-not [string]::IsNullOrWhiteSpace($parent) -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $hint = Join-AgentPath @($dir, 'README.txt')
    $text = "把想纳入世界观长文的书籍摘录、名言警句放到这个文件夹，支持 .pdf、.docx、.doc、.txt。不要把日记或账本放在这里。Cortana 只会追加新观念，不会编造书中没有的句子。`n"
    $needWrite = $true
    if (Test-Path -LiteralPath $hint) {
        try {
            $existing = [System.IO.File]::ReadAllText($hint)
            if ($existing -match '\.pdf') { $needWrite = $false }
        } catch { $needWrite = $true }
    }
    if ($needWrite) {
        [System.IO.File]::WriteAllBytes($hint, (Get-AgentUtf8 -Bom).GetBytes($text))
    }

    $legacy = $null
    if (Get-Command -Name Get-AgentLegacyCanonDirectory -ErrorAction SilentlyContinue) {
        $legacy = Get-AgentLegacyCanonDirectory
    }
    if (-not [string]::IsNullOrWhiteSpace($legacy) -and (Test-Path -LiteralPath $legacy) -and -not (Test-AgentPathEquals -A $legacy -B $dir)) {
        $cfiles = @()
        try { $cfiles = [System.IO.Directory]::GetFiles($legacy) } catch { $cfiles = @() }
        foreach ($f in $cfiles) {
            $name = [System.IO.Path]::GetFileName($f)
            if ([string]::Equals($name, 'README.txt', [System.StringComparison]::OrdinalIgnoreCase)) { continue }
            $dest = Join-AgentPath @($dir, $name)
            if (Test-Path -LiteralPath $dest) { continue }
            try { [System.IO.File]::Move($f, $dest) } catch { }
        }
        $pointer = "书籍摘录与名言警句请放到 $dir（支持 .pdf、.docx、.doc、.txt）。这个 canon 文件夹不再使用。Cortana 的世界观长文只会从 data\sources 读取更新。`n"
        [System.IO.File]::WriteAllBytes((Join-AgentPath @($legacy, 'README.txt')), (Get-AgentUtf8 -Bom).GetBytes($pointer))
    }
    return $dir
}

function Get-AgentWorldMemoryTopicNames {
    return @('喜爱的书籍', '金句与格言', '重要观念', '对世界的理解', '行事原则')
}

function Resolve-AgentWorldMemoryTopic {
    param([string]$Topic)
    $t = [string]$Topic
    if ([string]::IsNullOrWhiteSpace($t)) { return $null }
    $t = $t.Trim()
    foreach ($name in (Get-AgentWorldMemoryTopicNames)) {
        if ([string]::Equals($t, $name, [System.StringComparison]::OrdinalIgnoreCase)) { return $name }
    }
    $map = @{
        '喜爱的书籍' = '喜爱的书籍'; '书籍' = '喜爱的书籍'; '书' = '喜爱的书籍'; 'books' = '喜爱的书籍'; 'favorite books' = '喜爱的书籍'
        '金句与格言' = '金句与格言'; '金句' = '金句与格言'; '格言' = '金句与格言'; '摘抄' = '金句与格言'; 'quotes' = '金句与格言'; 'aphorisms' = '金句与格言'
        '重要观念' = '重要观念'; '观念' = '重要观念'; 'ideas' = '重要观念'; 'insights' = '重要观念'
        '对世界的理解' = '对世界的理解'; '世界观' = '对世界的理解'; 'worldview' = '对世界的理解'
        '行事原则' = '行事原则'; '原则' = '行事原则'; '纠偏' = '行事原则'; 'principles' = '行事原则'
    }
    $key = $t.ToLowerInvariant()
    if ($map.ContainsKey($t)) { return [string]$map[$t] }
    if ($map.ContainsKey($key)) { return [string]$map[$key] }
    return $null
}

function Split-AgentWorldMemoryDocument {
    param([string]$Text)
    $topics = @(Get-AgentWorldMemoryTopicNames)
    $preamble = ''
    $sections = [ordered]@{}
    foreach ($t in $topics) { $sections[$t] = '' }
    if ([string]::IsNullOrWhiteSpace($Text)) {
        return [ordered]@{ preamble = $preamble; sections = $sections }
    }
    $lines = $Text -split "`r`n|`n|`r", -1
    $current = $null
    $buf = New-Object System.Collections.Generic.List[string]
    $preBuf = New-Object System.Collections.Generic.List[string]
    $headingRe = '^\s*##\s+(.+?)\s*$'
    foreach ($line in $lines) {
        $m = [regex]::Match([string]$line, $headingRe)
        if ($m.Success) {
            $resolved = Resolve-AgentWorldMemoryTopic -Topic $m.Groups[1].Value
            if ($null -ne $resolved) {
                if ($null -eq $current) {
                    $preamble = [string]::Join("`n", $preBuf.ToArray()).TrimEnd()
                } else {
                    $sections[$current] = [string]::Join("`n", $buf.ToArray()).TrimEnd()
                }
                $current = $resolved
                $buf = New-Object System.Collections.Generic.List[string]
                continue
            }
        }
        if ($null -eq $current) { [void]$preBuf.Add([string]$line) } else { [void]$buf.Add([string]$line) }
    }
    if ($null -eq $current) {
        $preamble = [string]::Join("`n", $preBuf.ToArray()).TrimEnd()
    } else {
        $sections[$current] = [string]::Join("`n", $buf.ToArray()).TrimEnd()
    }
    return [ordered]@{ preamble = $preamble; sections = $sections }
}

function Format-AgentWorldMemoryDocument {
    param($Document)
    $preamble = ''
    $sections = $null
    if ($null -ne $Document) {
        $preamble = [string](Get-AgentProperty -Object $Document -Name 'preamble' -Default '')
        $sections = Get-AgentProperty -Object $Document -Name 'sections' -Default $null
    }
    if ([string]::IsNullOrWhiteSpace($preamble)) {
        $preamble = "# 关于世界的长期记忆`n`n本文件记录主人如何理解这个世界，以及从喜爱的书籍、金句与格言中提炼出的重要观念。它不是对主人本人的肖像，不得并入核心人物长文。按主题段召回，作为每日激励与行为纠偏建议的依据。"
    }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append($preamble.TrimEnd())
    [void]$sb.Append("`n`n")
    foreach ($name in (Get-AgentWorldMemoryTopicNames)) {
        [void]$sb.Append('## ')
        [void]$sb.Append($name)
        [void]$sb.Append("`n`n")
        $body = ''
        if ($null -ne $sections) {
            try { $body = [string]$sections[$name] } catch { $body = [string](Get-AgentProperty -Object $sections -Name $name -Default '') }
        }
        if (-not [string]::IsNullOrWhiteSpace($body)) {
            [void]$sb.Append($body.TrimEnd())
            [void]$sb.Append("`n`n")
        }
    }
    return $sb.ToString().TrimEnd() + "`n"
}

function Read-AgentWorldMemoryText {
    $path = Get-AgentWorldMemoryPath
    if (-not (Test-Path -LiteralPath $path)) { return '' }
    return [System.IO.File]::ReadAllText($path, (Get-AgentUtf8 -Bom))
}

function Write-AgentWorldMemoryDocument {
    param($Document)
    $path = Get-AgentWorldMemoryPath
    $null = Get-AgentMemoryDir
    $text = Format-AgentWorldMemoryDocument -Document $Document
    [System.IO.File]::WriteAllBytes($path, (Get-AgentUtf8 -Bom).GetBytes($text))
    return $path
}

function Get-AgentWorldMemorySection {
    param([string]$Topic)
    $resolved = Resolve-AgentWorldMemoryTopic -Topic $Topic
    if ($null -eq $resolved) { return '' }
    $doc = Split-AgentWorldMemoryDocument -Text (Read-AgentWorldMemoryText)
    $body = ''
    try { $body = [string]$doc.sections[$resolved] } catch { $body = '' }
    if ([string]::IsNullOrWhiteSpace($body)) { return '' }
    return $body.Trim()
}

function Get-AgentWorldMemoryBriefingSegments {
    $doc = Split-AgentWorldMemoryDocument -Text (Read-AgentWorldMemoryText)
    $sb = New-Object System.Text.StringBuilder
    $totalCap = 1200
    $perCap = 200
    foreach ($name in (Get-AgentWorldMemoryTopicNames)) {
        $body = ''
        try { $body = [string]$doc.sections[$name] } catch { $body = '' }
        $body = $body.Trim()
        if (-not (Test-AgentCoreMemoryBodyHasFacts -Body $body)) { continue }
        if ($body.Length -gt $perCap) { $body = $body.Substring(0, $perCap).TrimEnd() + '...' }
        $chunk = ('{0}：{1}' -f $name, $body)
        if (($sb.Length + $chunk.Length + 1) -gt $totalCap) {
            $remain = $totalCap - $sb.Length - 1
            if ($remain -gt 20) { [void]$sb.AppendLine($chunk.Substring(0, $remain).TrimEnd() + '...') }
            break
        }
        [void]$sb.AppendLine($chunk)
    }
    $text = $sb.ToString().TrimEnd()
    if ([string]::IsNullOrWhiteSpace($text)) {
        return '（世界观长文尚无足够主题段，或仍待材料写入。）'
    }
    return $text
}

function New-AgentWorldMemorySkeleton {
    $path = Get-AgentWorldMemoryPath
    if (Test-Path -LiteralPath $path) {
        return [ordered]@{ path = $path; created = $false; message = 'world.md already exists' }
    }
    $null = Write-AgentWorldMemoryDocument -Document ([ordered]@{
        preamble = "# 关于世界的长期记忆`n`n本文件记录主人如何理解这个世界，以及从喜爱的书籍、金句与格言中提炼出的重要观念。它不是对主人本人的肖像，不得并入核心人物长文。按主题段召回，作为每日激励与行为纠偏建议的依据。"
        sections = [ordered]@{}
    })
    return [ordered]@{ path = $path; created = $true; message = 'wrote heading skeleton' }
}

function Set-AgentWorldMemoryPendingSeed {
    param([switch]$Clear, [string]$Reason = 'initial-world-seed')
    if ($Clear) {
        $obj = [ordered]@{ pending = $false; cleared_at_utc = (Get-AgentUtcNowString) }
        $null = Write-AgentMemorySidecar -Name 'pending_world_seed.json' -Object $obj
        return $obj
    }
    $obj = [ordered]@{
        pending        = $true
        reason         = $Reason
        created_at_utc = (Get-AgentUtcNowString)
    }
    $null = Write-AgentMemorySidecar -Name 'pending_world_seed.json' -Object $obj
    return $obj
}

function Test-AgentWorldMemorySeedPending {
    $obj = Read-AgentMemorySidecar -Name 'pending_world_seed.json'
    if ($null -eq $obj) { return $false }
    return [bool](Get-AgentProperty -Object $obj -Name 'pending' -Default $false)
}

function Test-AgentWorldMemoryAlreadySeeded {
    $stamp = Read-AgentMemorySidecar -Name 'world_seed_stamp.json'
    if ($null -ne $stamp) {
        if ([bool](Get-AgentProperty -Object $stamp -Name 'seeded' -Default $false)) { return $true }
    }
    $text = Read-AgentWorldMemoryText
    if ([string]::IsNullOrWhiteSpace($text)) { return $false }
    $doc = Split-AgentWorldMemoryDocument -Text $text
    foreach ($name in (Get-AgentWorldMemoryTopicNames)) {
        $body = ''
        try { $body = [string]$doc.sections[$name] } catch { $body = '' }
        if (Test-AgentCoreMemoryBodyHasFacts -Body $body) { return $true }
    }
    return $false
}

function Test-AgentWorldMemoryCandidateText {
    param([string]$Text)
    $s = [string]$Text
    if ([string]::IsNullOrWhiteSpace($s)) { return $false }
    if ($s -match '[《」』「“”"]') { return $true }
    if ($s -match '名言|格言|摘抄|金句|引语|座右铭|读书|这本书|书名|aphorism|quote') { return $true }
    if ($s -match '(?i)\b(book|quote|aphorism|proverb)\b') { return $true }
    return $false
}

function Add-AgentWorldMemoryExtractFromDirectory {
    param(
        [string]$Directory,
        [string]$Tag,
        [System.Text.StringBuilder]$Builder,
        [int]$TotalCap,
        [System.Collections.IDictionary]$Result,
        [ref]$HasRef,
        $SeenPaths
    )
    $added = 0
    $cfiles = @()
    try { $cfiles = [System.IO.Directory]::GetFiles($Directory) } catch { $cfiles = @() }
    foreach ($f in $cfiles) {
        if ($null -ne $SeenPaths) {
            try { if ($SeenPaths.Contains($f)) { continue } } catch { }
        }
        if (Get-Command -Name Test-AgentIsReparsePoint -ErrorAction SilentlyContinue) {
            if (Test-AgentIsReparsePoint -PathText $f) { continue }
        }
        $name = [System.IO.Path]::GetFileName($f)
        if ([string]::Equals($name, 'README.txt', [System.StringComparison]::OrdinalIgnoreCase)) { continue }
        $ex = $null
        if (Get-Command -Name Get-AgentPlainTextFromLocalFile -ErrorAction SilentlyContinue) {
            $ex = Get-AgentPlainTextFromLocalFile -PathText $f
        }
        $ok = $false
        $tx = ''
        $reason = ''
        if ($null -ne $ex) {
            $ok = [bool](Get-AgentProperty -Object $ex -Name 'ok' -Default $false)
            $tx = [string](Get-AgentProperty -Object $ex -Name 'text' -Default '')
            $reason = [string](Get-AgentProperty -Object $ex -Name 'reason' -Default '')
        }
        if (-not $ok -or [string]::IsNullOrWhiteSpace($tx)) {
            $ext = [System.IO.Path]::GetExtension($f)
            if ($ext -match '(?i)^\.(pdf|docx|doc|txt)$') {
                if ([string]::IsNullOrWhiteSpace($reason)) { $reason = '未能抽出文本' }
                if (Get-Command -Name Write-AgentHost -ErrorAction SilentlyContinue) {
                    Write-AgentHost -Level 'WARN' -Message ('跳过资料文件 {0}：{1}' -f $name, $reason)
                }
            }
            continue
        }
        $compact = Protect-AgentCoreMemoryExtractText -Text $tx -MaxLength 1800
        if ([string]::IsNullOrWhiteSpace($compact)) { continue }
        $block = ('[{0}:{1}]' -f $Tag, $name) + "`n" + $compact
        if (($Builder.Length + $block.Length + 2) -gt $TotalCap) { break }
        [void]$Builder.AppendLine($block)
        [void]$Builder.AppendLine('')
        $Result['canon_count'] = [int]$Result['canon_count'] + 1
        if ($null -ne $HasRef) { $HasRef.Value = $true }
        if ($null -ne $SeenPaths) { try { [void]$SeenPaths.Add($f) } catch { } }
        $added++
    }
    return $added
}
function Get-AgentWorldMemoryCompactExtract {
    param([string]$LocalDate, [switch]$AllFiles)
    $result = [ordered]@{
        ok             = $false
        canon_count    = 0
        journal_count  = 0
        has_materials  = $false
        text           = ''
        message        = ''
    }
    $sb = New-Object System.Text.StringBuilder
    $totalCap = 4500
    $has = $false

    $canonDir = $null
    if (Get-Command -Name Get-AgentCanonDirectory -ErrorAction SilentlyContinue) {
        $canonDir = Get-AgentCanonDirectory
    }
    $seenSourcePaths = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    if (-not [string]::IsNullOrWhiteSpace($canonDir) -and (Test-Path -LiteralPath $canonDir)) {
        $null = Add-AgentWorldMemoryExtractFromDirectory -Directory $canonDir -Tag 'sources' -Builder $sb -TotalCap $totalCap -Result $result -HasRef ([ref]$has) -SeenPaths $seenSourcePaths
    }
    $legacyDir = $null
    if (Get-Command -Name Get-AgentLegacyCanonDirectory -ErrorAction SilentlyContinue) {
        $legacyDir = Get-AgentLegacyCanonDirectory
    }
    if (-not [string]::IsNullOrWhiteSpace($legacyDir) -and (Test-Path -LiteralPath $legacyDir)) {
        $same = $false
        if (Get-Command -Name Test-AgentPathEquals -ErrorAction SilentlyContinue) {
            $same = Test-AgentPathEquals -A $legacyDir -B $canonDir
        } elseif ([string]::Equals($legacyDir, $canonDir, [System.StringComparison]::OrdinalIgnoreCase)) {
            $same = $true
        }
        if (-not $same) {
            $null = Add-AgentWorldMemoryExtractFromDirectory -Directory $legacyDir -Tag 'canon' -Builder $sb -TotalCap $totalCap -Result $result -HasRef ([ref]$has) -SeenPaths $seenSourcePaths
        }
    }

    $includeJournal = $true
    if (Get-Command -Name Test-AgentCoreMemoryJournalConsent -ErrorAction SilentlyContinue) {
        $includeJournal = [bool](Test-AgentCoreMemoryJournalConsent)
    }
    if ($includeJournal) {
        $jdir = $null
        if (Get-Command -Name Get-AgentJournalDirectory -ErrorAction SilentlyContinue) {
            $jdir = Get-AgentJournalDirectory
        }
        if (-not [string]::IsNullOrWhiteSpace($jdir) -and (Test-Path -LiteralPath $jdir)) {
            $jfiles = @()
            try { $jfiles = [System.IO.Directory]::GetFiles($jdir) } catch { $jfiles = @() }
            foreach ($f in $jfiles) {
                if (Get-Command -Name Test-AgentIsReparsePoint -ErrorAction SilentlyContinue) {
                    if (Test-AgentIsReparsePoint -PathText $f) { continue }
                }
                $name = [System.IO.Path]::GetFileName($f)
                if (Get-Command -Name Test-AgentIsWorkNotesFileName -ErrorAction SilentlyContinue) {
                    if (Test-AgentIsWorkNotesFileName -FileName $name) { continue }
                }
                $ex = $null
                if (Get-Command -Name Get-AgentPlainTextFromLocalFile -ErrorAction SilentlyContinue) {
                    $ex = Get-AgentPlainTextFromLocalFile -PathText $f
                }
                $ok = $false
                $tx = ''
                if ($null -ne $ex) {
                    $ok = [bool](Get-AgentProperty -Object $ex -Name 'ok' -Default $false)
                    $tx = [string](Get-AgentProperty -Object $ex -Name 'text' -Default '')
                }
                if (-not $ok -or [string]::IsNullOrWhiteSpace($tx)) { continue }
                if (-not (Test-AgentWorldMemoryCandidateText -Text $tx)) { continue }
                $compact = Protect-AgentCoreMemoryExtractText -Text $tx -MaxLength 1200
                if ([string]::IsNullOrWhiteSpace($compact)) { continue }
                $block = ('[journal:{0}]' -f $name) + "`n" + $compact
                if (($sb.Length + $block.Length + 2) -gt $totalCap) { break }
                [void]$sb.AppendLine($block)
                [void]$sb.AppendLine('')
                $result['journal_count'] = [int]$result['journal_count'] + 1
                $has = $true
            }
        }
    }

    $result['has_materials'] = $has
    $result['text'] = $sb.ToString().TrimEnd()
    if ($has) {
        $result['ok'] = $true
        $result['message'] = 'world extract ready'
    } else {
        $result['message'] = 'no eligible world materials'
    }
    return $result
}

function Invoke-AgentWorldMemorySeedIfDue {
    $blank = [ordered]@{ skipped = $true; seeded = $false; reason = 'no-op' }
    try {
        $null = Get-AgentMemoryDir
        $null = Initialize-AgentCanonDirectory
        $null = New-AgentWorldMemorySkeleton
        if (Test-AgentWorldMemoryAlreadySeeded) {
            if (Test-AgentWorldMemorySeedPending) { $null = Set-AgentWorldMemoryPendingSeed -Clear }
            return [ordered]@{ skipped = $true; seeded = $true; reason = 'already-seeded' }
        }
        if (-not (Test-AgentWorldMemorySeedPending)) {
            return [ordered]@{ skipped = $true; seeded = $false; reason = 'not-pending' }
        }
        $extract = Get-AgentWorldMemoryCompactExtract -AllFiles
        if (-not [bool]$extract.has_materials) {
            return [ordered]@{ skipped = $true; seeded = $false; reason = 'no-materials' }
        }
        $inWindow = $false
        if (Get-Command -Name Test-AgentInDeepSeekCallWindow -ErrorAction SilentlyContinue) {
            $inWindow = [bool](Test-AgentInDeepSeekCallWindow)
        }
        if (-not $inWindow) {
            return [ordered]@{ skipped = $true; seeded = $false; reason = 'outside-window' }
        }
        $sys = @'
你在为 Cortana 写一份独立的世界观长文。只整理主人如何理解这个世界，以及从书籍、金句与格言中提炼出的重要观念。不要描写主人的性格、习惯、身体、日程或个人目标，那些属于另一份人物长文。不要编造书中没有的句子或观念，不要复制账本、代码或网址。若某一节缺少依据，正文只写（暂无足够依据）。

只输出 Markdown，并按此顺序使用这些二级标题：
## 喜爱的书籍
## 金句与格言
## 重要观念
## 对世界的理解
## 行事原则
'@
        $user = "下面是从 data\sources 目录与日志中筛出的、可能与书籍或观念有关的紧凑摘录。只提炼其中确实存在的内容。`n`n" + [string]$extract.text
        if ($user.Length -gt 5000) { $user = $user.Substring(0, 5000) + '...' }
        $ai = Invoke-AgentDeepSeekMemoryComplete -Text $user -SystemPrompt $sys -TimeoutSeconds 90 -MaxChars 8000
        if (-not [bool]$ai.ok) {
            Write-AgentHost -Level 'WARN' -Message ('Invoke-AgentWorldMemorySeedIfDue failed: {0}' -f [string]$ai.message)
            return [ordered]@{ skipped = $false; seeded = $false; reason = 'deepseek-failed'; message = [string]$ai.message }
        }
        $md = Remove-AgentMarkdownFence -Text ([string]$ai.message)
        $doc = Split-AgentWorldMemoryDocument -Text $md
        $factCount = 0
        foreach ($name in (Get-AgentWorldMemoryTopicNames)) {
            $body = ''
            try { $body = [string]$doc.sections[$name] } catch { $body = '' }
            if (Test-AgentCoreMemoryBodyHasFacts -Body $body) { $factCount++ }
        }
        if ($factCount -le 0) {
            Write-AgentHost -Level 'WARN' -Message 'Invoke-AgentWorldMemorySeedIfDue failed: model output had no usable sections'
            return [ordered]@{ skipped = $false; seeded = $false; reason = 'empty-sections' }
        }
        $null = Write-AgentWorldMemoryDocument -Document $doc
        $null = Write-AgentMemorySidecar -Name 'world_seed_stamp.json' -Object ([ordered]@{
            seeded        = $true
            at_utc        = (Get-AgentUtcNowString)
            canon_count   = [int]$extract.canon_count
            journal_count = [int]$extract.journal_count
            model         = [string]$ai.model
            section_facts = $factCount
        })
        $null = Set-AgentWorldMemoryPendingSeed -Clear
        Write-AgentHost -Message 'World long-form memory seed written.'
        return [ordered]@{ skipped = $false; seeded = $true; reason = 'seeded' }
    } catch {
        Write-AgentHost -Level 'WARN' -Message ('Invoke-AgentWorldMemorySeedIfDue failed: {0}' -f $_.Exception.Message)
        return [ordered]@{ skipped = $true; seeded = $false; reason = 'error' }
    }
}

function Add-AgentWorldMemorySectionAppend {
    param([string]$Topic, [string]$Text)
    $resolved = Resolve-AgentWorldMemoryTopic -Topic $Topic
    if ($null -eq $resolved) { return $false }
    $add = [string]$Text
    if ([string]::IsNullOrWhiteSpace($add)) { return $false }
    $add = $add.Trim()
    $doc = Split-AgentWorldMemoryDocument -Text (Read-AgentWorldMemoryText)
    $body = ''
    try { $body = [string]$doc.sections[$resolved] } catch { $body = '' }
    $body = [string]$body
    $normBody = [regex]::Replace($body, '\s+', ' ').Trim()
    $normAdd = [regex]::Replace($add, '\s+', ' ').Trim()
    if (-not [string]::IsNullOrWhiteSpace($normAdd) -and $normBody.IndexOf($normAdd, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
        return $false
    }
    if ([string]::IsNullOrWhiteSpace($body) -or ($body.Trim() -eq (Get-AgentCoreMemoryEmptyBodySentinel))) {
        $doc.sections[$resolved] = $add
    } else {
        $doc.sections[$resolved] = $body.TrimEnd() + "`n`n" + $add
    }
    $null = Write-AgentWorldMemoryDocument -Document $doc
    return $true
}

function Format-AgentWorldMotivationMarkdown {
    param([string]$Text)
    $t = [string]$Text
    if ([string]::IsNullOrWhiteSpace($t)) { return '' }
    $t = $t.Trim()
    if ($t -match '(?m)^##\s*今日激励') { return $t.TrimEnd() + "`n" }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine('## 今日激励与纠偏')
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine($t)
    return $sb.ToString().TrimEnd() + "`n"
}

function Add-AgentReportWorldMotivation {
    param(
        [Parameter(Mandatory=$true)][string]$MarkdownPath,
        [string]$Note
    )
    $text = [string]$Note
    if ([string]::IsNullOrWhiteSpace($text)) { return [ordered]@{ ok = $true; appended = $false } }
    if (-not (Test-Path -LiteralPath $MarkdownPath)) {
        return [ordered]@{ ok = $false; appended = $false; message = 'report markdown missing' }
    }
    $text = Format-AgentWorldMotivationMarkdown -Text $text
    if ([string]::IsNullOrWhiteSpace($text)) { return [ordered]@{ ok = $true; appended = $false } }
    $raw = [System.IO.File]::ReadAllText($MarkdownPath, (Get-AgentUtf8 -Bom))
    $marker = '## 评分入口'
    $idx = $raw.IndexOf($marker)
    if ($idx -ge 0) {
        $raw = $raw.Substring(0, $idx).TrimEnd() + "`n`n" + $text.TrimEnd() + "`n`n" + $raw.Substring($idx)
    } else {
        $raw = $raw.TrimEnd() + "`n`n" + $text.TrimEnd() + "`n"
    }
    [System.IO.File]::WriteAllBytes($MarkdownPath, (Get-AgentUtf8 -Bom).GetBytes($raw))
    return [ordered]@{ ok = $true; appended = $true }
}

function Set-AgentWorldMemoryPendingUpdate {
    param([string]$LocalDate, [switch]$Clear)
    if ($Clear) {
        $obj = [ordered]@{ pending = $false; local_date = $LocalDate; cleared_at_utc = (Get-AgentUtcNowString) }
        $null = Write-AgentMemorySidecar -Name 'pending_world_update.json' -Object $obj
        return $obj
    }
    $obj = [ordered]@{
        pending        = $true
        local_date     = $LocalDate
        created_at_utc = (Get-AgentUtcNowString)
    }
    $null = Write-AgentMemorySidecar -Name 'pending_world_update.json' -Object $obj
    return $obj
}

function Invoke-AgentWorldMemoryDailyUpdate {
    param([string]$LocalDate)
    try {
        $null = Get-AgentMemoryDir
        $null = Initialize-AgentCanonDirectory
        $null = New-AgentWorldMemorySkeleton
        if ([string]::IsNullOrWhiteSpace($LocalDate)) {
            if (Get-Command -Name Get-AgentLocalDateToday -ErrorAction SilentlyContinue) {
                $LocalDate = Get-AgentLocalDateToday
            }
        }
        if ([string]::IsNullOrWhiteSpace($LocalDate)) {
            return [ordered]@{ ok = $false; skipped = $true; motivation_markdown = ''; reason = 'no-date' }
        }
        $last = Read-AgentMemorySidecar -Name 'world_update_stamp.json'
        if ($null -ne $last) {
            $lastDate = [string](Get-AgentProperty -Object $last -Name 'local_date' -Default '')
            if ($lastDate -eq $LocalDate) {
                $prev = [string](Get-AgentProperty -Object $last -Name 'motivation_markdown' -Default '')
                return [ordered]@{ ok = $true; skipped = $true; motivation_markdown = $prev; reason = 'already-updated' }
            }
        }
        $inWindow = $false
        if (Get-Command -Name Test-AgentInDeepSeekCallWindow -ErrorAction SilentlyContinue) {
            $inWindow = [bool](Test-AgentInDeepSeekCallWindow)
        }
        if (-not $inWindow) {
            $null = Set-AgentWorldMemoryPendingUpdate -LocalDate $LocalDate
            return [ordered]@{ ok = $true; skipped = $true; motivation_markdown = ''; reason = 'outside-window' }
        }
        if (Test-AgentWorldMemorySeedPending) {
            $null = Invoke-AgentWorldMemorySeedIfDue
        }
        $seeded = Test-AgentWorldMemoryAlreadySeeded
        $extract = Get-AgentWorldMemoryCompactExtract -LocalDate $LocalDate -AllFiles
        if (-not $seeded -and -not [bool]$extract.has_materials) {
            return [ordered]@{ ok = $true; skipped = $true; motivation_markdown = ''; reason = 'no-materials' }
        }
        if (-not $seeded) {
            $null = Set-AgentWorldMemoryPendingUpdate -LocalDate $LocalDate
            return [ordered]@{ ok = $true; skipped = $true; motivation_markdown = ''; reason = 'seed-pending' }
        }
        $current = New-Object System.Text.StringBuilder
        foreach ($name in (Get-AgentWorldMemoryTopicNames)) {
            $body = Get-AgentWorldMemorySection -Topic $name
            if (-not (Test-AgentCoreMemoryBodyHasFacts -Body $body)) { continue }
            if ($body.Length -gt 400) { $body = $body.Substring(0, 400).TrimEnd() + '...' }
            [void]$current.AppendLine(('## {0}' -f $name))
            [void]$current.AppendLine($body)
            [void]$current.AppendLine('')
        }
        $sys = @'
你在维护 Cortana 的世界观长文（不是人物肖像）。只处理书籍、金句、格言，以及从中得到的对世界的理解和行事原则。已有内容不要重复追加；没有新材料就把 appends 留空。同时根据当前世界观主题段，写一句很短的今日激励或行为纠偏建议，必须能在现有文本中找到依据，不要编造。不要把性格、习惯、身体或个人日程写进来，不要复制账本、代码或网址。只输出 JSON：
{"appends":[{"topic":"重要观念","text":"一句新观念"}],"motivation":"一句今日激励或纠偏建议"}
topic 必须是这些之一：喜爱的书籍、金句与格言、重要观念、对世界的理解、行事原则。若无新内容或无法写出有依据的激励，使用空数组或空字符串。
'@
        $exText = [string]$extract.text
        if ([string]::IsNullOrWhiteSpace($exText)) { $exText = '（今日没有新的书籍或金句摘录。）' }
        $user = "对照日期：{0}`n`n【当前世界观长文（按主题段摘录）】`n{1}`n`n【可能相关的新摘录】`n{2}" -f $LocalDate, $current.ToString().TrimEnd(), $exText
        if ($user.Length -gt 5500) { $user = $user.Substring(0, 5500) + '...' }
        $ai = Invoke-AgentDeepSeekMemoryComplete -Text $user -SystemPrompt $sys -TimeoutSeconds 90 -MaxChars 4000
        if (-not [bool]$ai.ok) {
            Write-AgentHost -Level 'WARN' -Message ('Invoke-AgentWorldMemoryDailyUpdate failed: {0}' -f [string]$ai.message)
            $null = Set-AgentWorldMemoryPendingUpdate -LocalDate $LocalDate
            return [ordered]@{ ok = $false; skipped = $false; motivation_markdown = ''; reason = 'deepseek-failed'; message = [string]$ai.message }
        }
        $parsed = ConvertFrom-AgentCoreMemoryUpdateJson -Text ([string]$ai.message)
        if ($null -eq $parsed) {
            Write-AgentHost -Level 'WARN' -Message 'Invoke-AgentWorldMemoryDailyUpdate failed: could not parse update JSON'
            $null = Set-AgentWorldMemoryPendingUpdate -LocalDate $LocalDate
            return [ordered]@{ ok = $false; skipped = $false; motivation_markdown = ''; reason = 'parse-failed' }
        }
        $appended = 0
        foreach ($row in @($parsed.appends)) {
            $topic = [string](Get-AgentProperty -Object $row -Name 'topic' -Default '')
            $text = [string](Get-AgentProperty -Object $row -Name 'text' -Default '')
            if (Add-AgentWorldMemorySectionAppend -Topic $topic -Text $text) { $appended++ }
        }
        $motivation = [string](Get-AgentProperty -Object $parsed -Name 'motivation' -Default '')
        $md = Format-AgentWorldMotivationMarkdown -Text $motivation
        $null = Write-AgentMemorySidecar -Name 'world_update_stamp.json' -Object ([ordered]@{
            local_date            = $LocalDate
            at_utc                = (Get-AgentUtcNowString)
            appended              = $appended
            motivation_markdown   = $md
            reason                = 'updated'
        })
        $null = Set-AgentWorldMemoryPendingUpdate -LocalDate $LocalDate -Clear
        return [ordered]@{
            ok                    = $true
            skipped               = $false
            motivation_markdown   = $md
            appended              = $appended
            reason                = 'updated'
        }
    } catch {
        Write-AgentHost -Level 'WARN' -Message ('Invoke-AgentWorldMemoryDailyUpdate failed: {0}' -f $_.Exception.Message)
        return [ordered]@{ ok = $false; skipped = $true; motivation_markdown = ''; reason = 'error' }
    }
}

function Invoke-AgentWorldMemoryPendingUpdateIfDue {
    $obj = Read-AgentMemorySidecar -Name 'pending_world_update.json'
    if ($null -eq $obj) { return [ordered]@{ skipped = $true; reason = 'none' } }
    if (-not [bool](Get-AgentProperty -Object $obj -Name 'pending' -Default $false)) {
        return [ordered]@{ skipped = $true; reason = 'not-pending' }
    }
    $inWindow = $false
    if (Get-Command -Name Test-AgentInDeepSeekCallWindow -ErrorAction SilentlyContinue) {
        $inWindow = [bool](Test-AgentInDeepSeekCallWindow)
    }
    if (-not $inWindow) { return [ordered]@{ skipped = $true; reason = 'outside-window' } }
    $date = [string](Get-AgentProperty -Object $obj -Name 'local_date' -Default '')
    return (Invoke-AgentWorldMemoryDailyUpdate -LocalDate $date)
}

function Show-AgentWorldMemory {
    param([string]$Topic)
    $path = $null
    try { $path = Get-AgentWorldMemoryPath } catch { throw '数据目录尚未初始化' }
    if ([string]::IsNullOrWhiteSpace($Topic)) {
        Write-Host ('世界观长文：{0}' -f $path)
        $doc = Split-AgentWorldMemoryDocument -Text (Read-AgentWorldMemoryText)
        foreach ($name in (Get-AgentWorldMemoryTopicNames)) {
            $body = ''
            try { $body = [string]$doc.sections[$name] } catch { $body = '' }
            $flag = '（空）'
            if (Test-AgentCoreMemoryBodyHasFacts -Body $body) {
                $one = [regex]::Replace($body.Trim(), '\s+', ' ')
                if ($one.Length -gt 80) { $one = $one.Substring(0, 80).TrimEnd() + '...' }
                $flag = $one
            }
            Write-Host ('  ## {0}  {1}' -f $name, $flag)
        }
        return
    }
    $resolved = Resolve-AgentWorldMemoryTopic -Topic $Topic
    if ($null -eq $resolved) {
        Write-AgentHost -Level 'WARN' -Message ('未知世界观主题：{0}' -f $Topic)
        return
    }
    $body = Get-AgentWorldMemorySection -Topic $resolved
    Write-Host ('## {0}' -f $resolved)
    if ([string]::IsNullOrWhiteSpace($body)) { Write-Host '（该主题段为空）' } else { Write-Host $body }
}

function Show-AgentMemory {
    param([string]$Topic, [string]$Kind = 'core')
    $k = [string]$Kind
    if ([string]::IsNullOrWhiteSpace($k)) { $k = 'core' }
    $k = $k.Trim().ToLowerInvariant()
    if ($k -eq 'world' -or $k -eq 'shijie' -or $Kind -eq '世界' -or $Kind -eq '世界观') {
        Show-AgentWorldMemory -Topic $Topic
    } else {
        Show-AgentCoreMemory -Topic $Topic
    }
}

