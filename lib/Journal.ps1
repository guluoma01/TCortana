#Requires -Version 5.1
# Read-only access to the personal daily journal and work notes. Read only the agreed files in the configured directory. Do not create, modify, or overwrite the originals.
# Do not treat the work-notes filename as a daily journal, and do not treat other files under journal as the notes.
# The body stays local. Even if an adapter is enabled later, do not send it out without the matching consent, or while the month is still local-only.

function Get-AgentPersonalJournalConfig {
    return (Get-AgentProperty -Object $script:AgentConfig -Name 'personal_journal' -Default $null)
}

function Get-AgentWorkNotesConfig {
    return (Get-AgentProperty -Object $script:AgentConfig -Name 'work_notes' -Default $null)
}

function Test-AgentSectionIsReadOnly {
    param($Section)
    $flag = Get-AgentProperty -Object $Section -Name 'read_only' -Default $true
    if ($null -eq $flag) { return $true }
    return [bool]$flag
}

function Get-AgentJournalDirectory {
    $pj = Get-AgentPersonalJournalConfig
    $d = [string](Get-AgentProperty -Object $pj -Name 'directory' -Default '')
    if ([string]::IsNullOrWhiteSpace($d)) { return $null }
    return (Resolve-AgentMaybeRelativePath -PathText $d -BaseDir $script:AgentRoot)
}

function Get-AgentJournalFilePaths {
    param(
        [string]$Directory,
        [switch]$IncludePictures
    )
    $list = New-Object System.Collections.Generic.List[string]
    if ([string]::IsNullOrWhiteSpace($Directory) -or -not (Test-Path -LiteralPath $Directory)) {
        return ,$list.ToArray()
    }
    $skipDir = @('picture', 'pictrure')
    $stack = New-Object System.Collections.Generic.Stack[string]
    $stack.Push($Directory)
    while ($stack.Count -gt 0) {
        $dir = $stack.Pop()
        if (Get-Command -Name Test-AgentIsReparsePoint -ErrorAction SilentlyContinue) {
            if (Test-AgentIsReparsePoint -PathText $dir) { continue }
        }
        $base = [System.IO.Path]::GetFileName($dir)
        $skipThis = $false
        if (-not $IncludePictures) {
            foreach ($s in $skipDir) {
                if ([string]::Equals($base, $s, [System.StringComparison]::OrdinalIgnoreCase)) { $skipThis = $true; break }
            }
        }
        if ($skipThis) { continue }
        $files = @()
        try { $files = @([System.IO.Directory]::GetFiles($dir)) } catch { $files = @() }
        foreach ($f in $files) {
            if (Get-Command -Name Test-AgentIsReparsePoint -ErrorAction SilentlyContinue) {
                if (Test-AgentIsReparsePoint -PathText $f) { continue }
            }
            $fn = [System.IO.Path]::GetFileName($f)
            if ([string]::Equals($fn, 'README.txt', [System.StringComparison]::OrdinalIgnoreCase)) { continue }
            [void]$list.Add($f)
        }
        $subs = @()
        try { $subs = [System.IO.Directory]::GetDirectories($dir) } catch { $subs = @() }
        foreach ($d in $subs) { $stack.Push($d) }
    }
    return $list.ToArray()
}

function Test-AgentIsDailyJournalFileName {
    param([string]$FileName)
    if ([string]::IsNullOrWhiteSpace($FileName)) { return $false }
    $name = [System.IO.Path]::GetFileName($FileName)
    return [regex]::IsMatch($name, '^\d{4}-\d{2}-\d{2}\.(txt|docx)$', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
}

function Get-AgentJournalDateFromFileName {
    param([string]$FileName)
    $name = [System.IO.Path]::GetFileName($FileName)
    $m = [regex]::Match($name, '^(\d{4}-\d{2}-\d{2})\.(txt|docx)$', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    if (-not $m.Success) { return $null }
    $d = $m.Groups[1].Value
    $tmp = [datetime]::MinValue
    $ok = [datetime]::TryParseExact($d, 'yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::None, [ref]$tmp)
    if (-not $ok) { return $null }
    return $d
}

function Get-AgentWorkNotesStem {
    $wn = Get-AgentWorkNotesConfig
    $stem = [string](Get-AgentProperty -Object $wn -Name 'file' -Default 'Work Notes')
    if ([string]::IsNullOrWhiteSpace($stem)) { $stem = 'Work Notes' }
    $stem = [System.IO.Path]::GetFileName($stem)
    $ext = [System.IO.Path]::GetExtension($stem)
    if ([string]::Equals($ext, '.txt', [System.StringComparison]::OrdinalIgnoreCase) -or [string]::Equals($ext, '.docx', [System.StringComparison]::OrdinalIgnoreCase)) {
        $stem = [System.IO.Path]::GetFileNameWithoutExtension($stem)
    }
    return $stem
}

function Test-AgentIsWorkNotesFileName {
    param([string]$FileName)
    $name = [System.IO.Path]::GetFileName($FileName)
    $stem = Get-AgentWorkNotesStem
    $noExt = [System.IO.Path]::GetFileNameWithoutExtension($name)
    $ext = [System.IO.Path]::GetExtension($name)
    if (-not ([string]::Equals($ext, '.txt', [System.StringComparison]::OrdinalIgnoreCase) -or [string]::Equals($ext, '.docx', [System.StringComparison]::OrdinalIgnoreCase))) {
        return $false
    }
    return [string]::Equals($noExt, $stem, [System.StringComparison]::OrdinalIgnoreCase)
}

function Get-AgentWorkNotesCandidatePaths {
    $list = New-Object System.Collections.Generic.List[string]
    $wn = Get-AgentWorkNotesConfig
    $explicit = [string](Get-AgentProperty -Object $wn -Name 'path' -Default '')
    if (-not [string]::IsNullOrWhiteSpace($explicit)) {
        $full = Resolve-AgentMaybeRelativePath -PathText $explicit -BaseDir $script:AgentRoot
        if ((Test-Path -LiteralPath $full) -and -not (Test-AgentIsReparsePoint -PathText $full)) {
            [void]$list.Add($full)
        }
    }
    $dir = Get-AgentJournalDirectory
    $stem = Get-AgentWorkNotesStem
    if (-not [string]::IsNullOrWhiteSpace($dir) -and (Test-Path -LiteralPath $dir)) {
        foreach ($ext in @('.txt', '.docx')) {
            $p = Join-Path $dir ($stem + $ext)
            if ((Test-Path -LiteralPath $p) -and -not (Test-AgentIsReparsePoint -PathText $p)) {
                $already = $false
                foreach ($x in $list) {
                    if (Test-AgentPathEquals -A $x -B $p) { $already = $true; break }
                }
                if (-not $already) { [void]$list.Add($p) }
            }
        }
    }
    return ,$list.ToArray()
}

function Get-AgentPlainTextFromLocalFile {
    param([string]$PathText)
    $ext = [System.IO.Path]::GetExtension($PathText)
    if ([string]::Equals($ext, '.txt', [System.StringComparison]::OrdinalIgnoreCase)) {
        return (Get-AgentTxtExtract -PathText $PathText)
    }
    if ([string]::Equals($ext, '.docx', [System.StringComparison]::OrdinalIgnoreCase)) {
        return (Get-AgentDocxExtract -PathText $PathText)
    }
    if ([string]::Equals($ext, '.pdf', [System.StringComparison]::OrdinalIgnoreCase)) {
        if (Get-Command -Name Get-AgentPdfExtract -ErrorAction SilentlyContinue) {
            return (Get-AgentPdfExtract -PathText $PathText)
        }
    }
    if ([string]::Equals($ext, '.doc', [System.StringComparison]::OrdinalIgnoreCase)) {
        if (Get-Command -Name Get-AgentDocExtract -ErrorAction SilentlyContinue) {
            return (Get-AgentDocExtract -PathText $PathText)
        }
        return [ordered]@{ ok = $false; text = $null; reason = 'Legacy .doc is not supported; recorded as a gap'; kind = 'doc'; path = $PathText }
    }
    return [ordered]@{ ok = $false; text = $null; reason = 'Unsupported journal or notes extension'; kind = 'other'; path = $PathText }
}

function Test-AgentHeadingAliasMatch {
    param([string]$Line, [string[]]$Aliases)
    $s = [string]$Line
    if ([string]::IsNullOrWhiteSpace($s)) { return $false }
    $s = $s.Trim()
    $s = [regex]::Replace($s, '^(?:#{1,6}\s+)+', '')
    # Also strip Chinese list numerals and fullwidth punctuation so numbered headings still match.
    $s = [regex]::Replace($s, '^(?:[（(]?(?:[0-9]{1,2}|[一二三四五六七八九十]+)[)）]?[\.、．\)]\s*)+', '')
    $s = $s.Trim()
    $s = $s.TrimEnd('：', ':', ' ')
    $s = $s.Trim()
    if ($s.Length -eq 0) { return $false }
    $sorted = @($Aliases | Sort-Object { $_.Length } -Descending)
    foreach ($a in $sorted) {
        if ([string]::IsNullOrWhiteSpace($a)) { continue }
        if ([string]::Equals($s, $a, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    return $false
}

function ConvertFrom-AgentJournalText {
    param([string]$Text)
    # English names are the public headings. The Chinese names are the original diary headings,
    # still accepted so an existing journal parses.
    $achAliases = @(
        'Proud achievements', 'What I am proud of',
        '当天令自己自豪的成就', '令自己自豪的成就', '自豪的成就', '今日成就', '成就', '自豪',
        'Proud', 'Accomplishments', 'Accomplishment', 'Achievements', 'Achievement'
    )
    $hapAliases = @(
        'Happy moments', 'What made me happy',
        '当天开心的事', '今日开心的事', '今日开心', '开心的事', '开心', '高兴', '喜悦',
        'Happy', 'Happiness', 'Joys', 'Joy'
    )
    $impAliases = @(
        'What I want to change', 'What I want to improve',
        '未来想改变改进的方面', '想改变改进的方面', '想改进的方面', '想改变的方面', '今日改进',
        '改进', '改变', '未来', '想改进',
        'Improve', 'Improvement', 'Improvements', 'Goals', 'Goal'
    )
    $result = [ordered]@{
        structure_unknown = $true
        achievements      = $null
        happy             = $null
        improve           = $null
        raw_text          = $Text
    }
    if ([string]::IsNullOrWhiteSpace($Text)) { return $result }
    $lines = $Text -split "`r`n|`n|`r"
    $current = $null
    $buckets = @{ achievements = New-Object System.Collections.Generic.List[string]; happy = New-Object System.Collections.Generic.List[string]; improve = New-Object System.Collections.Generic.List[string] }
    $found = $false
    foreach ($line in $lines) {
        $which = $null
        if (Test-AgentHeadingAliasMatch -Line $line -Aliases $achAliases) { $which = 'achievements' }
        elseif (Test-AgentHeadingAliasMatch -Line $line -Aliases $hapAliases) { $which = 'happy' }
        elseif (Test-AgentHeadingAliasMatch -Line $line -Aliases $impAliases) { $which = 'improve' }
        if ($null -ne $which) {
            $current = $which
            $found = $true
            continue
        }
        if ($null -ne $current) {
            [void]$buckets[$current].Add($line)
        }
    }
    function Join-Bucket {
        param($List)
        $t = [string]::Join("`n", $List.ToArray()).Trim()
        if ($t.Length -eq 0) { return $null }
        return $t
    }
    if ($found) {
        $result['structure_unknown'] = $false
        $result['achievements'] = Join-Bucket $buckets['achievements']
        $result['happy'] = Join-Bucket $buckets['happy']
        $result['improve'] = Join-Bucket $buckets['improve']
    }
    return $result
}

function Get-AgentWorkNotesLineForDateParse {
    param([string]$Line)
    $s = [string]$Line
    if ([string]::IsNullOrWhiteSpace($s)) { return '' }
    $s = $s.Trim()
    $s = [regex]::Replace($s, '^(?:#{1,6}\s+)+', '')
    $s = [regex]::Replace($s, '^(?:[（(]?(?:[0-9]{1,2}|[一二三四五六七八九十]+)[)）]?[\.、．\)]\s*)+', '')
    return $s.Trim()
}

function Test-AgentIsDateHeadingLine {
    param([string]$Line, [ref]$DateOut)
    $DateOut.Value = $null
    $s = Get-AgentWorkNotesLineForDateParse -Line $Line
    if ([string]::IsNullOrWhiteSpace($s)) { return $false }
    # Also accept a Chinese date heading (日期, or 年月日).
    $m = [regex]::Match($s, '^(?:日期[:：\s]*)?(\d{4})[-/.](\d{1,2})[-/.](\d{1,2})(?:\s|$)')
    if (-not $m.Success) {
        $m = [regex]::Match($s, '^(?:日期[:：\s]*)?(\d{4})\s*年\s*(\d{1,2})\s*月\s*(\d{1,2})\s*日')
    }
    if (-not $m.Success) {
        $m = [regex]::Match($s, '^(?:日期[:：\s]*)?(\d{4})(\d{2})(\d{2})(?:\s|$)')
    }
    if (-not $m.Success) { return $false }
    $y = [int]$m.Groups[1].Value
    $mo = [int]$m.Groups[2].Value
    $d = [int]$m.Groups[3].Value
    try { $iso = (Get-Date -Year $y -Month $mo -Day $d).ToString('yyyy-MM-dd') } catch { return $false }
    $DateOut.Value = $iso
    return $true
}

function Get-AgentTextAfterDateHeading {
    param([string]$Line)
    $s = Get-AgentWorkNotesLineForDateParse -Line $Line
    $s2 = [regex]::Replace($s, '^(?:日期[:：\s]*)?(?:\d{4}[-/.]\d{1,2}[-/.]\d{1,2}|\d{4}\s*年\s*\d{1,2}\s*月\s*\d{1,2}\s*日|\d{8})(?:\s+|$)', '')
    return $s2.Trim()
}
function ConvertFrom-AgentWorkNotesText {
    param([string]$Text, [string]$AsOfLocalDate)
    $result = [ordered]@{
        sections = @()
        raw_text = $Text
        as_of    = $AsOfLocalDate
    }
    $sections = New-Object System.Collections.Generic.List[object]
    if ([string]::IsNullOrWhiteSpace($Text)) {
        $result['sections'] = @()
        return $result
    }
    $lines = $Text -split "`r`n|`n|`r"
    $curDate = $null
    $buf = New-Object System.Collections.Generic.List[string]
    $sawDate = $false

    function Flush-NoteSection {
        param([string]$DateValue, $Buffer)
        $t = [string]::Join("`n", $Buffer.ToArray()).Trim()
        $role = 'undated'
        if (-not [string]::IsNullOrWhiteSpace($DateValue)) {
            if (-not [string]::IsNullOrWhiteSpace($AsOfLocalDate) -and $DateValue -eq $AsOfLocalDate) {
                $role = 'today'
            } elseif (-not [string]::IsNullOrWhiteSpace($AsOfLocalDate) -and $DateValue -lt $AsOfLocalDate) {
                $role = 'historical_context'
            } elseif (-not [string]::IsNullOrWhiteSpace($AsOfLocalDate) -and $DateValue -gt $AsOfLocalDate) {
                $role = 'future_or_other'
            } else {
                $role = 'dated'
            }
        }
        [void]$sections.Add([ordered]@{
            date = $DateValue
            role = $role
            text = $t
        })
    }

    foreach ($line in $lines) {
        $dt = $null
        if (Test-AgentIsDateHeadingLine -Line $line -DateOut ([ref]$dt)) {
            if ($sawDate -or $buf.Count -gt 0) {
                Flush-NoteSection -DateValue $curDate -Buffer $buf
                $buf = New-Object System.Collections.Generic.List[string]
            }
            $curDate = $dt
            $sawDate = $true
            $rest = Get-AgentTextAfterDateHeading -Line $line
            if (-not [string]::IsNullOrWhiteSpace($rest)) { [void]$buf.Add($rest) }
            continue
        }
        [void]$buf.Add($line)
    }
    if ($sawDate -or $buf.Count -gt 0) {
        Flush-NoteSection -DateValue $curDate -Buffer $buf
    }
    $result['sections'] = $sections.ToArray()
    return $result
}

function Get-AgentLocalDateToday {
    $tz = $script:AgentTimeZone
    if ($null -eq $tz) {
        $tz = Get-AgentTimeZone -Id ([string](Get-AgentProperty -Object $script:AgentConfig -Name 'timezone' -Default 'Asia/Shanghai'))
    }
    if ($null -ne $tz) {
        return [TimeZoneInfo]::ConvertTimeFromUtc([DateTime]::UtcNow, $tz).ToString('yyyy-MM-dd')
    }
    return [DateTime]::UtcNow.ToString('yyyy-MM-dd')
}

function New-AgentContentEvent {
    param(
        [string]$Source,
        [string]$TsStartUtc,
        [string]$TsEndUtc,
        $Payload,
        [string]$HashSource,
        [double]$Confidence = 1.0
    )
    $st = Read-AgentState
    $epoch = [int](Get-AgentProperty -Object $st -Name 'epoch' -Default 1)
    $now = Get-AgentUtcNowString
    $evt = [ordered]@{
        event_id        = (New-AgentId -Prefix 'ev_')
        source          = $Source
        ts_start_utc    = $TsStartUtc
        ts_end_utc      = $TsEndUtc
        ingested_at_utc = $now
        payload         = $Payload
        content_hash    = (Get-AgentSha256 -Text $HashSource)
        confidence      = $Confidence
        is_deleted      = $false
        epoch           = $epoch
    }
    return (Add-AgentEvent -Event $evt)
}

function Get-AgentSnapshotBucket {
    param([string]$Name)
    $snap = Read-AgentSnapshotMap
    $h = ConvertTo-AgentHashtable $snap
    $bucket = Get-AgentProperty -Object $h -Name $Name -Default $null
    $map = [ordered]@{}
    if ($null -ne $bucket) {
        $bh = ConvertTo-AgentHashtable $bucket
        foreach ($k in $bh.Keys) { $map[$k] = $bh[$k] }
    }
    return @{ root = $h; map = $map }
}

function Save-AgentSnapshotBucket {
    param([string]$Name, $Root, $Map)
    $h = ConvertTo-AgentHashtable $Root
    $h[$Name] = $Map
    $h['updated_at_utc'] = Get-AgentUtcNowString
    Save-AgentSnapshotMap -Map $h
}

function Test-AgentFingerprintUnchanged {
    param($Previous, $Current)
    if ($null -eq $Previous) { return $false }
    $ps = [string](Get-AgentProperty -Object $Previous -Name 'sha256' -Default '')
    $cs = [string](Get-AgentProperty -Object $Current -Name 'sha256' -Default '')
    $pm = [string](Get-AgentProperty -Object $Previous -Name 'mtime_utc' -Default '')
    $cm = [string](Get-AgentProperty -Object $Current -Name 'mtime_utc' -Default '')
    $psz = [int64](Get-AgentProperty -Object $Previous -Name 'size' -Default -1)
    $csz = [int64](Get-AgentProperty -Object $Current -Name 'size' -Default -1)
    return ($ps -eq $cs -and $pm -eq $cm -and $psz -eq $csz)
}

function Import-AgentPersonalJournal {
    $events = New-Object System.Collections.Generic.List[object]
    $pj = Get-AgentPersonalJournalConfig
    $enabled = [bool](Get-AgentProperty -Object $pj -Name 'enabled' -Default $false)
    if (-not $enabled) { return ,$events.ToArray() }
    $dir = Get-AgentJournalDirectory
    if ([string]::IsNullOrWhiteSpace($dir)) { return ,$events.ToArray() }
    if (Test-AgentIsUnsafeWalkRoot -PathText $dir) {
        Write-AgentHost -Level 'WARN' -Message 'The personal journal directory points at a disk root or a user-profile directory. The walk was refused.'
        return ,$events.ToArray()
    }
    if (-not (Test-Path -LiteralPath $dir)) {
        Write-AgentHost -Message ('The personal journal directory does not exist. Skipped (it will not be created): {0}' -f $dir)
        return ,$events.ToArray()
    }
    if (Test-AgentIsReparsePoint -PathText $dir) {
        Write-AgentHost -Level 'WARN' -Message 'The personal journal directory is a reparse point. Skipped.'
        return ,$events.ToArray()
    }

    $snap = Get-AgentSnapshotBucket -Name 'journal'
    $oldMap = $snap.map
    $newMap = [ordered]@{}
    $files = @()
    try { $files = [System.IO.Directory]::GetFiles($dir) } catch { $files = @() }

    $byDate = @{}
    $otherFiles = New-Object System.Collections.Generic.List[string]
    foreach ($f in $files) {
        if (Test-AgentIsReparsePoint -PathText $f) { continue }
        if (Test-AgentIsExcluded -PathText $f) { continue }
        if (Test-AgentIsWorkNotesFileName -FileName $f) { continue }
        $ext = [System.IO.Path]::GetExtension($f)
        if (-not ([string]::Equals($ext, '.txt', [System.StringComparison]::OrdinalIgnoreCase) -or [string]::Equals($ext, '.docx', [System.StringComparison]::OrdinalIgnoreCase))) { continue }
        $date = Get-AgentJournalDateFromFileName -FileName $f
        if ($null -ne $date) {
            if (-not $byDate.ContainsKey($date)) { $byDate[$date] = New-Object System.Collections.Generic.List[string] }
            [void]$byDate[$date].Add($f)
        } else {
            [void]$otherFiles.Add($f)
        }
    }

    foreach ($date in @($byDate.Keys)) {
        $paths = @($byDate[$date])
        $parsedList = New-Object System.Collections.Generic.List[object]
        $fps = New-Object System.Collections.Generic.List[object]
        $changed = $false
        foreach ($f in $paths) {
            $key = Get-AgentFileKey -PathText $f
            $fp = Get-AgentFileFingerprint -PathText $f
            $newMap[$key] = $fp
            [void]$fps.Add($fp)
            $prev = $null
            if ($oldMap.Contains($key)) { $prev = $oldMap[$key] }
            if (-not (Test-AgentFingerprintUnchanged -Previous $prev -Current $fp)) { $changed = $true }
            $ex = Get-AgentPlainTextFromLocalFile -PathText $f
            $parsed = ConvertFrom-AgentJournalText -Text ([string](Get-AgentProperty -Object $ex -Name 'text' -Default ''))
            [void]$parsedList.Add([ordered]@{
                path               = $f
                ext                = [System.IO.Path]::GetExtension($f)
                sha256             = $fp.sha256
                extract_ok         = [bool](Get-AgentProperty -Object $ex -Name 'ok' -Default $false)
                extract_reason     = (Get-AgentProperty -Object $ex -Name 'reason' -Default $null)
                encoding           = (Get-AgentProperty -Object $ex -Name 'encoding' -Default $null)
                structure_unknown  = [bool]$parsed.structure_unknown
                achievements       = $parsed.achievements
                happy              = $parsed.happy
                improve            = $parsed.improve
                raw_text           = $parsed.raw_text
            })
        }
        if (-not $changed -and $paths.Count -gt 0) { continue }

        $tz = $script:AgentTimeZone
        $tsStart = Get-AgentUtcNowString
        $tsEnd = $tsStart
        try {
            if ($null -ne $tz) {
                $start = Get-AgentLocalDateStartUtc -LocalDate $date -TimeZone $tz
                $tsStart = $start.ToString('yyyy-MM-ddTHH:mm:ss.fffZ', [System.Globalization.CultureInfo]::InvariantCulture)
                $tsEnd = $start.AddDays(1).ToString('yyyy-MM-ddTHH:mm:ss.fffZ', [System.Globalization.CultureInfo]::InvariantCulture)
            }
        } catch { }

        # A txt and a docx for the same day are deduped side by side. One does not overwrite the other.
        $merged = [ordered]@{
            local_date        = $date
            structure_unknown = $false
            achievements      = @()
            happy             = @()
            improve           = @()
            sources           = $parsedList.ToArray()
        }
        $anyStruct = $false
        $fields = @('achievements', 'happy', 'improve')
        foreach ($field in $fields) {
            $seenHash = @{}
            $items = New-Object System.Collections.Generic.List[object]
            foreach ($p in $parsedList) {
                if (-not [bool]$p.structure_unknown) { $anyStruct = $true }
                $val = [string](Get-AgentProperty -Object $p -Name $field -Default '')
                if ([string]::IsNullOrWhiteSpace($val)) { continue }
                $norm = $val.Trim()
                $h = Get-AgentSha256 -Text $norm
                if ($seenHash.ContainsKey($h)) { continue }
                $seenHash[$h] = $true
                [void]$items.Add([ordered]@{ text = $norm; path = $p.path; sha256 = $p.sha256 })
            }
            $merged[$field] = $items.ToArray()
        }
        $merged['structure_unknown'] = (-not $anyStruct)
        $payload = [ordered]@{
            change     = 'updated'
            local_date = $date
            files      = @($paths)
            merged     = $merged
        }
        $hashSrc = ('personal_journal|{0}|{1}' -f $date, (($fps | ForEach-Object { $_.sha256 }) -join ','))
        $saved = New-AgentContentEvent -Source 'personal_journal' -TsStartUtc $tsStart -TsEndUtc $tsEnd -Payload $payload -HashSource $hashSrc -Confidence 1.0
        [void]$events.Add($saved)
    }

    $asOf = Get-AgentLocalDateToday
    foreach ($f in $otherFiles) {
        $key = Get-AgentFileKey -PathText $f
        $fp = Get-AgentFileFingerprint -PathText $f
        $newMap[$key] = $fp
        $prev = $null
        if ($oldMap.Contains($key)) { $prev = $oldMap[$key] }
        if (Test-AgentFingerprintUnchanged -Previous $prev -Current $fp) { continue }
        $ex = Get-AgentPlainTextFromLocalFile -PathText $f
        $body = [string](Get-AgentProperty -Object $ex -Name 'text' -Default '')
        $payload = [ordered]@{
            change         = 'updated'
            kind           = 'journal_other_doc'
            local_date     = $asOf
            filename_date  = $null
            path           = $f
            ext            = [System.IO.Path]::GetExtension($f)
            sha256         = $fp.sha256
            extract_ok     = [bool](Get-AgentProperty -Object $ex -Name 'ok' -Default $false)
            extract_reason = (Get-AgentProperty -Object $ex -Name 'reason' -Default $null)
            raw_text       = $body
        }
        $hashSrc = ('personal_journal_other|{0}|{1}|{2}' -f $asOf, $f, $fp.sha256)
        $saved = New-AgentContentEvent -Source 'personal_journal_other' -TsStartUtc (Get-AgentUtcNowString) -TsEndUtc (Get-AgentUtcNowString) -Payload $payload -HashSource $hashSrc -Confidence 1.0
        [void]$events.Add($saved)
    }

    Save-AgentSnapshotBucket -Name 'journal' -Root $snap.root -Map $newMap
    return ,$events.ToArray()
}

function Import-AgentWorkNotes {
    $events = New-Object System.Collections.Generic.List[object]
    $wn = Get-AgentWorkNotesConfig
    $enabled = [bool](Get-AgentProperty -Object $wn -Name 'enabled' -Default $false)
    if (-not $enabled) { return ,$events.ToArray() }
    $paths = @(Get-AgentWorkNotesCandidatePaths)
    if ($paths.Count -eq 0) {
        Write-AgentHost -Message 'Work notes are enabled, but the configured file was not found (it will not be created or rewritten).'
        return ,$events.ToArray()
    }
    $snap = Get-AgentSnapshotBucket -Name 'work_notes'
    $oldMap = $snap.map
    $newMap = [ordered]@{}
    $changed = $false
    $parsedList = New-Object System.Collections.Generic.List[object]
    $fps = New-Object System.Collections.Generic.List[object]
    $asOf = Get-AgentLocalDateToday
    foreach ($f in $paths) {
        if (Test-AgentIsExcluded -PathText $f) { continue }
        if (Test-AgentIsDailyJournalFileName -FileName $f) { continue }
        $key = Get-AgentFileKey -PathText $f
        $fp = Get-AgentFileFingerprint -PathText $f
        $newMap[$key] = $fp
        [void]$fps.Add($fp)
        $prev = $null
        if ($oldMap.Contains($key)) { $prev = $oldMap[$key] }
        if (-not (Test-AgentFingerprintUnchanged -Previous $prev -Current $fp)) { $changed = $true }
        $ex = Get-AgentPlainTextFromLocalFile -PathText $f
        $parsed = ConvertFrom-AgentWorkNotesText -Text ([string](Get-AgentProperty -Object $ex -Name 'text' -Default '')) -AsOfLocalDate $asOf
        [void]$parsedList.Add([ordered]@{
            path           = $f
            ext            = [System.IO.Path]::GetExtension($f)
            sha256         = $fp.sha256
            extract_ok     = [bool](Get-AgentProperty -Object $ex -Name 'ok' -Default $false)
            extract_reason = (Get-AgentProperty -Object $ex -Name 'reason' -Default $null)
            encoding       = (Get-AgentProperty -Object $ex -Name 'encoding' -Default $null)
            sections       = $parsed.sections
            raw_text       = $parsed.raw_text
        })
    }
    $shaJoin = New-Object System.Collections.Generic.List[string]
    foreach ($fp in $fps) { [void]$shaJoin.Add([string]$fp.sha256) }
    $secJoin = New-Object System.Collections.Generic.List[string]
    foreach ($item in $parsedList) {
        $secs = $null
        if ($item -is [System.Collections.IDictionary]) { $secs = $item['sections'] }
        else { $secs = Get-AgentProperty -Object $item -Name 'sections' -Default $null }
        if ($null -eq $secs) { continue }
        $arr = $secs
        if ($secs -is [System.Collections.Generic.List[object]]) { $arr = $secs.ToArray() }
        foreach ($sec in $arr) {
            $sd = [string](Get-AgentProperty -Object $sec -Name 'date' -Default '')
            $sr = [string](Get-AgentProperty -Object $sec -Name 'role' -Default '')
            [void]$secJoin.Add(('{0}:{1}' -f $sd, $sr))
        }
    }
    $hashSrc = ('work_notes|{0}|{1}|secs={2}' -f $asOf, ($shaJoin -join ','), ($secJoin -join ';'))
    if (-not $changed) {
        $already = Find-AgentEventByHash -Hash (Get-AgentSha256 -Text $hashSrc)
        if ($null -eq $already) { $changed = $true }
    }
    if ($changed) {
        $now = Get-AgentUtcNowString
        $payload = New-Object System.Collections.Specialized.OrderedDictionary
        $pathArr = @($paths)
        $srcArr = @()
        if ($null -ne $parsedList) { $srcArr = $parsedList.ToArray() }
        $payload['change'] = 'updated'
        $payload['as_of'] = [string]$asOf
        $payload['files'] = $pathArr
        $payload['sources'] = $srcArr
        $saved = New-AgentContentEvent -Source 'work_notes' -TsStartUtc $now -TsEndUtc $now -Payload $payload -HashSource $hashSrc -Confidence 1.0
        [void]$events.Add($saved)
    }
    Save-AgentSnapshotBucket -Name 'work_notes' -Root $snap.root -Map $newMap
    return ,$events.ToArray()
}

function Get-LatestAgentEventsBySource {
    param([string]$Source)
    $all = Get-AgentEventList
    $map = [ordered]@{}
    $order = New-Object System.Collections.Generic.List[object]
    foreach ($e in @($all)) {
        $del = [bool](Get-AgentProperty -Object $e -Name 'is_deleted' -Default $false)
        if ($del) { continue }
        if ([string](Get-AgentProperty -Object $e -Name 'source') -ne $Source) { continue }
        [void]$order.Add($e)
    }
    return ,$order.ToArray()
}

function Get-AgentJournalMergedForDate {
    param([string]$LocalDate)
    $events = @(Get-LatestAgentEventsBySource -Source 'personal_journal')
    $found = $null
    foreach ($e in $events) {
        $p = Get-AgentProperty -Object $e -Name 'payload'
        $d = [string](Get-AgentProperty -Object $p -Name 'local_date' -Default '')
        if ($d -eq $LocalDate) { $found = $e }
    }
    if ($null -eq $found) { return $null }
    $p = Get-AgentProperty -Object $found -Name 'payload'
    return (Get-AgentProperty -Object $p -Name 'merged' -Default $null)
}

function Get-AgentWorkNotesSectionsForDate {
    param([string]$LocalDate)
    $events = @(Get-LatestAgentEventsBySource -Source 'work_notes')
    if ($events.Count -eq 0) { return $null }
    $latest = $events[$events.Count - 1]
    $p = Get-AgentProperty -Object $latest -Name 'payload'
    $sources = @(Get-AgentProperty -Object $p -Name 'sources' -Default @())
    $out = New-Object System.Collections.Generic.List[object]
    $seen = @{}
    foreach ($src in $sources) {
        $secs = @(Get-AgentProperty -Object $src -Name 'sections' -Default @())
        $path = [string](Get-AgentProperty -Object $src -Name 'path' -Default '')
        foreach ($sec in $secs) {
            $d = [string](Get-AgentProperty -Object $sec -Name 'date' -Default '')
            $text = [string](Get-AgentProperty -Object $sec -Name 'text' -Default '')
            $role = 'undated'
            if ([string]::IsNullOrWhiteSpace($d)) { $role = 'undated' }
            elseif ($d -eq $LocalDate) { $role = 'today' }
            elseif ($d -lt $LocalDate) { $role = 'historical_context' }
            else { $role = 'future_or_other' }
            $key = Get-AgentSha256 -Text ('{0}|{1}|{2}' -f $d, $role, $text.Trim())
            if ($seen.ContainsKey($key)) { continue }
            $seen[$key] = $true
            [void]$out.Add([ordered]@{ date = $d; role = $role; text = $text; path = $path })
        }
    }
    return ,$out.ToArray()
}

function Get-AgentJournalOtherDocsForDate {
    param([string]$LocalDate)
    $events = @(Get-LatestAgentEventsBySource -Source 'personal_journal_other')
    $out = New-Object System.Collections.Generic.List[object]
    foreach ($e in $events) {
        $p = Get-AgentProperty -Object $e -Name 'payload'
        $d = [string](Get-AgentProperty -Object $p -Name 'local_date' -Default '')
        if ($d -ne $LocalDate) { continue }
        [void]$out.Add([ordered]@{
            event_id       = (Get-AgentProperty -Object $e -Name 'event_id')
            path           = [string](Get-AgentProperty -Object $p -Name 'path' -Default '')
            extract_ok     = [bool](Get-AgentProperty -Object $p -Name 'extract_ok' -Default $false)
            extract_reason = (Get-AgentProperty -Object $p -Name 'extract_reason' -Default $null)
            raw_text       = [string](Get-AgentProperty -Object $p -Name 'raw_text' -Default '')
        })
    }
    if ($out.Count -eq 0) { return $null }
    return ,$out.ToArray()
}

