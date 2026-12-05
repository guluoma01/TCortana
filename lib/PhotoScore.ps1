#Requires -Version 5.1
<#
.SYNOPSIS
  Posture score on the last day of each month (Zhipu GLM-4.6V-Flash), triggered by the Watch loop itself.
.DESCRIPTION
  Only the configured local photo directory is scanned. jpg, png, and jpeg files are sent as Base64 to the Zhipu open platform.
  Photo traffic goes only to that endpoint. It is not sent to DeepSeek, and image_content_api_consent is not turned on.
  Keys, raw Base64, and image body bytes are not written to logs, state, or reports.
  The score is a visual opinion based on the photos, not a medical judgment.
#>

function Get-ZhipuUtf8 {
    param([switch]$Bom)
    if ($Bom) { return New-Object System.Text.UTF8Encoding $true }
    return New-Object System.Text.UTF8Encoding $false
}

function Protect-ZhipuText {
    param([AllowNull()][string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return '' }
    $s = $Text
    $s = [regex]::Replace($s, '(?i)Bearer\s+[A-Za-z0-9\-_\.=]+', 'Bearer [redacted]')
    $s = [regex]::Replace($s, '(?i)ZHIPU_API_KEY\s*[=:]\s*\S+', 'ZHIPU_API_KEY=[redacted]')
    $s = [regex]::Replace($s, '(?i)Authorization:\s*[^\r\n]+', 'Authorization: [redacted]')
    $s = [regex]::Replace($s, '(?i)data:image\/[a-z0-9.+-]+;base64,[A-Za-z0-9+/=\s]+', 'data:image/[redacted]')
    $s = [regex]::Replace($s, '(?i)("url"\s*:\s*")[A-Za-z0-9+/]{80,}={0,2}', '${1}[redacted]')
    return $s
}

function Get-ZhipuSecretsFilePath {
    $root = $script:AgentRoot
    if ([string]::IsNullOrWhiteSpace($root)) { $root = $PSScriptRoot }
    if ([string]::IsNullOrWhiteSpace($root)) { $root = (Get-Location).Path }
    return (Join-Path $root 'secrets\ZHIPU_API_KEY')
}

function Get-ZhipuKeyValue {
    # Used only on the controlled path that is about to send a real request. Must not be written to logs or returned to the caller.
    $path = Get-ZhipuSecretsFilePath
    if (Test-Path -LiteralPath $path) {
        $text = [System.IO.File]::ReadAllText($path, (Get-ZhipuUtf8)).Trim()
        if (-not [string]::IsNullOrWhiteSpace($text)) { return $text }
    }
    foreach ($scope in @('Process', 'User', 'Machine')) {
        $v = [Environment]::GetEnvironmentVariable('ZHIPU_API_KEY', $scope)
        if (-not [string]::IsNullOrWhiteSpace($v)) { return $v }
    }
    return $null
}

function Test-ZhipuKeyPresent {
    $v = $null
    try {
        $v = Get-ZhipuKeyValue
        if ([string]::IsNullOrWhiteSpace($v)) { return $false }
        return $true
    } finally {
        $v = $null
    }
}

function Get-AgentPhotoScoreConfigObject {
    return (Get-AgentProperty -Object $script:AgentConfig -Name 'photo_score' -Default $null)
}

function Get-AgentPhotoScoreDirectory {
    $cfg = Get-AgentPhotoScoreConfigObject
    $dir = [string](Get-AgentProperty -Object $cfg -Name 'directory' -Default '')
    if ([string]::IsNullOrWhiteSpace($dir)) {
        $root = $script:AgentRoot
        if ([string]::IsNullOrWhiteSpace($root)) { $root = (Get-Location).Path }
        $dir = Join-Path $root 'journal\picture'
    }
    if (Get-Command -Name Resolve-AgentMaybeRelativePath -ErrorAction SilentlyContinue) {
        $base = $script:AgentRoot
        if ([string]::IsNullOrWhiteSpace($base)) { $base = (Get-Location).Path }
        $dir = Resolve-AgentMaybeRelativePath -PathText $dir -BaseDir $base
    }
    return $dir
}

function Get-AgentPhotoScoreSlotMinutes {
    $cfg = Get-AgentPhotoScoreConfigObject
    $raw = [string](Get-AgentProperty -Object $cfg -Name 'slot' -Default '')
    if ([string]::IsNullOrWhiteSpace($raw)) {
        $sch = $null
        if (Get-Command -Name Get-AgentScheduleObject -ErrorAction SilentlyContinue) {
            $sch = Get-AgentScheduleObject
        }
        $raw = [string](Get-AgentProperty -Object $sch -Name 'auto_photo_score_slot' -Default '22:45')
    }
    if (Get-Command -Name Parse-AgentClockMinutes -ErrorAction SilentlyContinue) {
        $mins = Parse-AgentClockMinutes -Text $raw
        if ($null -ne $mins) { return [int]$mins }
    }
    return 1365
}

function Get-AgentPhotoScoreMaxImages {
    $cfg = Get-AgentPhotoScoreConfigObject
    $n = 0
    try { $n = [int](Get-AgentProperty -Object $cfg -Name 'max_images' -Default 8) } catch { $n = 8 }
    if ($n -lt 1) { $n = 8 }
    if ($n -gt 16) { $n = 16 }
    return $n
}

function Test-AgentPhotoScoreEnabled {
    $cfg = Get-AgentPhotoScoreConfigObject
    if ($null -eq $cfg) { return $true }
    return [bool](Get-AgentProperty -Object $cfg -Name 'enabled' -Default $true)
}

function Get-AgentPhotoScoreStampPath {
    $root = $null
    if (Get-Command -Name Get-AgentPaths -ErrorAction SilentlyContinue) {
        try {
            $paths = Get-AgentPaths
            $root = [string](Get-AgentProperty -Object $paths -Name 'DataDir' -Default '')
        } catch { $root = $null }
    }
    if ([string]::IsNullOrWhiteSpace($root)) {
        $base = $script:AgentRoot
        if ([string]::IsNullOrWhiteSpace($base)) { $base = (Get-Location).Path }
        $root = Join-Path $base 'data'
    }
    return (Join-Path $root 'photo_score_stamp.json')
}

function Get-AgentPhotoScoreReportDir {
    if (Get-Command -Name Get-AgentPaths -ErrorAction SilentlyContinue) {
        try {
            $paths = Get-AgentPaths
            $d = [string](Get-AgentProperty -Object $paths -Name 'ReportsDir' -Default '')
            if (-not [string]::IsNullOrWhiteSpace($d)) { return $d }
        } catch { }
    }
    $base = $script:AgentRoot
    if ([string]::IsNullOrWhiteSpace($base)) { $base = (Get-Location).Path }
    return (Join-Path (Join-Path $base 'data') 'reports')
}

function Get-AgentPhotoScoreShanghaiNow {
    $tz = $null
    if (Get-Command -Name Get-AgentScheduleTimeZone -ErrorAction SilentlyContinue) {
        try { $tz = Get-AgentScheduleTimeZone } catch { $tz = $null }
    }
    if ($null -eq $tz -and (Get-Command -Name Get-AgentTimeZone -ErrorAction SilentlyContinue)) {
        try { $tz = Get-AgentTimeZone -Id 'Asia/Shanghai' } catch { $tz = $null }
    }
    if ($null -ne $tz) {
        return [TimeZoneInfo]::ConvertTimeFromUtc([DateTime]::UtcNow, $tz)
    }
    return [DateTime]::Now
}

function Test-AgentIsLastDayOfMonth {
    param($LocalDate)
    if ($null -eq $LocalDate) { return $false }
    if (-not ($LocalDate -is [datetime])) {
        $parsed = [datetime]::MinValue
        if (-not [datetime]::TryParse([string]$LocalDate, [ref]$parsed)) { return $false }
        $LocalDate = $parsed
    }
    $d = $LocalDate.Date
    return ($d.AddDays(1).Month -ne $d.Month)
}

function Get-AgentYearMonthKey {
    param($LocalDate)
    if ($null -eq $LocalDate) { return $null }
    if (-not ($LocalDate -is [datetime])) {
        $parsed = [datetime]::MinValue
        if (-not [datetime]::TryParse([string]$LocalDate, [ref]$parsed)) { return $null }
        $LocalDate = $parsed
    }
    return $LocalDate.ToString('yyyy-MM')
}

function Get-AgentPreviousYearMonthKey {
    param($LocalDate)
    if ($null -eq $LocalDate) { return $null }
    if (-not ($LocalDate -is [datetime])) {
        $parsed = [datetime]::MinValue
        if (-not [datetime]::TryParse([string]$LocalDate, [ref]$parsed)) { return $null }
        $LocalDate = $parsed
    }
    $prevLast = $LocalDate.Date.AddDays(-[int]$LocalDate.Day)
    return $prevLast.ToString('yyyy-MM')
}

function Read-AgentPhotoScoreStamp {
    $path = Get-AgentPhotoScoreStampPath
    $map = [ordered]@{
        last_completed_month = ''
        last_run_at          = ''
        status               = ''
        report_path          = ''
        photo_count          = 0
        note                 = ''
        last_attempt_month   = ''
        last_attempt_at      = ''
        completed_months     = @()
    }
    if (-not (Test-Path -LiteralPath $path)) { return $map }
    try {
        $raw = [System.IO.File]::ReadAllText($path, (Get-ZhipuUtf8))
        if ([string]::IsNullOrWhiteSpace($raw)) { return $map }
        $obj = $raw | ConvertFrom-Json
        if ($null -eq $obj) { return $map }
        if (Get-Command -Name ConvertTo-AgentHashtable -ErrorAction SilentlyContinue) {
            $ht = ConvertTo-AgentHashtable $obj
            foreach ($k in @($map.Keys)) {
                if ($ht.Contains($k) -and $null -ne $ht[$k]) { $map[$k] = $ht[$k] }
            }
        } else {
            foreach ($p in $obj.PSObject.Properties) {
                if ($map.Contains($p.Name) -and $null -ne $p.Value) { $map[$p.Name] = $p.Value }
            }
        }
    } catch { }
    return $map
}

function Test-AgentPhotoScoreMonthDone {
    param([string]$YearMonth)
    if ([string]::IsNullOrWhiteSpace($YearMonth)) { return $false }
    $st = Read-AgentPhotoScoreStamp
    $last = [string](Get-AgentProperty -Object $st -Name 'last_completed_month' -Default '')
    if ([string]::Equals($last, $YearMonth, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
    $list = Get-AgentProperty -Object $st -Name 'completed_months' -Default @()
    foreach ($x in @($list)) {
        if ([string]::Equals([string]$x, $YearMonth, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    return $false
}

function Save-AgentPhotoScoreStamp {
    param(
        [string]$YearMonth,
        [string]$Status,
        [string]$ReportPath,
        [int]$PhotoCount = 0,
        [string]$Note = '',
        [switch]$Completed,
        [AllowNull()]
        [Nullable[datetime]]$At
    )
    if ($null -eq $At) { $At = Get-AgentPhotoScoreShanghaiNow }
    elseif (-not ($At -is [datetime])) { $At = [datetime]$At }
    $st = Read-AgentPhotoScoreStamp
    $st['last_attempt_month'] = $YearMonth
    $st['last_attempt_at'] = $At.ToString('yyyy-MM-ddTHH:mm:ss')
    $st['status'] = $Status
    $st['report_path'] = $ReportPath
    $st['photo_count'] = $PhotoCount
    $st['note'] = $Note
    if ($Completed) {
        $st['last_completed_month'] = $YearMonth
        $st['last_run_at'] = $At.ToString('yyyy-MM-ddTHH:mm:ss')
        $done = New-Object System.Collections.Generic.List[string]
        foreach ($x in @($st['completed_months'])) {
            $sx = [string]$x
            if (-not [string]::IsNullOrWhiteSpace($sx) -and -not $done.Contains($sx)) { [void]$done.Add($sx) }
        }
        if (-not [string]::IsNullOrWhiteSpace($YearMonth) -and -not $done.Contains($YearMonth)) {
            [void]$done.Add($YearMonth)
        }
        $st['completed_months'] = $done.ToArray()
    }
    $path = Get-AgentPhotoScoreStampPath
    $dir = [System.IO.Path]::GetDirectoryName($path)
    if (-not [string]::IsNullOrWhiteSpace($dir) -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $json = $null
    if (Get-Command -Name ConvertTo-AgentJson -ErrorAction SilentlyContinue) {
        $json = ConvertTo-AgentJson -Value $st
    } else {
        $json = ($st | ConvertTo-Json -Depth 6)
    }
    [System.IO.File]::WriteAllText($path, $json, (Get-ZhipuUtf8 -Bom))
}

function Test-AgentPhotoScoreRecentlyAttempted {
    param([string]$YearMonth, [int]$CooldownMinutes = 60)
    $st = Read-AgentPhotoScoreStamp
    $m = [string](Get-AgentProperty -Object $st -Name 'last_attempt_month' -Default '')
    if (-not [string]::Equals($m, $YearMonth, [System.StringComparison]::OrdinalIgnoreCase)) { return $false }
    $raw = [string](Get-AgentProperty -Object $st -Name 'last_attempt_at' -Default '')
    if ([string]::IsNullOrWhiteSpace($raw)) { return $false }
    $parsed = [datetime]::MinValue
    if (-not [datetime]::TryParse($raw, [ref]$parsed)) { return $false }
    $now = Get-AgentPhotoScoreShanghaiNow
    return ($now - $parsed).TotalMinutes -lt $CooldownMinutes
}

function Get-AgentPhotoMime {
    param([string]$PathText)
    $ext = [System.IO.Path]::GetExtension($PathText)
    if ([string]::Equals($ext, '.png', [System.StringComparison]::OrdinalIgnoreCase)) { return 'image/png' }
    if ([string]::Equals($ext, '.jpg', [System.StringComparison]::OrdinalIgnoreCase)) { return 'image/jpeg' }
    if ([string]::Equals($ext, '.jpeg', [System.StringComparison]::OrdinalIgnoreCase)) { return 'image/jpeg' }
    return $null
}

function Get-AgentImagePixelSize {
    param([string]$PathText)
    $fs = $null
    $img = $null
    try {
        Add-Type -AssemblyName System.Drawing -ErrorAction Stop
        $fs = [System.IO.File]::Open($PathText, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        $img = [System.Drawing.Image]::FromStream($fs, $false, $false)
        return [ordered]@{ ok = $true; width = [int]$img.Width; height = [int]$img.Height; reason = '' }
    } catch {
        return [ordered]@{ ok = $false; width = 0; height = 0; reason = 'Could not read image dimensions' }
    } finally {
        if ($null -ne $img) { $img.Dispose() }
        if ($null -ne $fs) { $fs.Dispose() }
    }
}

function Get-AgentPhotoScoreCandidates {
    param([string]$Directory, [int]$MaxImages = 8)
    $list = New-Object System.Collections.Generic.List[object]
    $skipped = New-Object System.Collections.Generic.List[object]
    if ([string]::IsNullOrWhiteSpace($Directory) -or -not (Test-Path -LiteralPath $Directory)) {
        return [ordered]@{ photos = @(); skipped = @(); missing_dir = $true }
    }
    $files = @(Get-ChildItem -LiteralPath $Directory -File -Recurse -ErrorAction SilentlyContinue | Sort-Object FullName)
    foreach ($f in $files) {
        $mime = Get-AgentPhotoMime -PathText $f.FullName
        if ($null -eq $mime) { continue }
        if ($f.Length -gt 5MB) {
            [void]$skipped.Add([ordered]@{ name = $f.Name; reason = 'Over 5MB' })
            continue
        }
        if ($f.Length -le 0) {
            [void]$skipped.Add([ordered]@{ name = $f.Name; reason = 'Empty file' })
            continue
        }
        $sz = Get-AgentImagePixelSize -PathText $f.FullName
        if (-not $sz.ok) {
            [void]$skipped.Add([ordered]@{ name = $f.Name; reason = [string]$sz.reason })
            continue
        }
        if ([int]$sz.width -gt 6000 -or [int]$sz.height -gt 6000) {
            [void]$skipped.Add([ordered]@{ name = $f.Name; reason = ('Pixels exceed 6000x6000 ({0}x{1})' -f $sz.width, $sz.height) })
            continue
        }
        if ($list.Count -ge $MaxImages) {
            [void]$skipped.Add([ordered]@{ name = $f.Name; reason = ('Over the per-run limit of {0} photos' -f $MaxImages) })
            continue
        }
        [void]$list.Add([ordered]@{
            path   = $f.FullName
            name   = $f.Name
            size   = [int64]$f.Length
            width  = [int]$sz.width
            height = [int]$sz.height
            mime   = $mime
        })
    }
    return [ordered]@{ photos = $list.ToArray(); skipped = $skipped.ToArray(); missing_dir = $false }
}

function Convert-AgentPhotoToBase64 {
    param([string]$PathText)
    $bytes = [System.IO.File]::ReadAllBytes($PathText)
    try {
        return [Convert]::ToBase64String($bytes)
    } finally {
        $bytes = $null
    }
}

function Escape-ZhipuJsonString {
    param([AllowNull()][string]$Text)
    if ($null -eq $Text) { return '' }
    $s = $Text
    $s = $s.Replace('\', '\\').Replace('"', '\"').Replace("`r", '\r').Replace("`n", '\n').Replace("`t", '\t')
    return $s
}

function New-ZhipuVisionBody {
    param([string]$Model, [string]$Prompt, [object[]]$Images)
    $parts = New-Object System.Collections.Generic.List[string]
    foreach ($img in @($Images)) {
        $b64 = [string](Get-AgentProperty -Object $img -Name 'b64' -Default '')
        if ([string]::IsNullOrWhiteSpace($b64)) { continue }
        # The official docs say url may be raw Base64. A data URI is used here to mark the type. It is still not a public URL.
        $mime = [string](Get-AgentProperty -Object $img -Name 'mime' -Default 'image/jpeg')
        $url = ('data:{0};base64,{1}' -f $mime, $b64)
        [void]$parts.Add(('{{"type":"image_url","image_url":{{"url":"{0}"}}}}' -f $url))
    }
    [void]$parts.Add(('{{"type":"text","text":"{0}"}}' -f (Escape-ZhipuJsonString $Prompt)))
    $modelEsc = Escape-ZhipuJsonString $Model
    return ('{{"model":"{0}","messages":[{{"role":"user","content":[{1}]}}],"stream":false}}' -f $modelEsc, ($parts -join ','))
}

function Get-AgentPhotoScorePrompt {
    return 'From these posture or physique photos, give a visual impression score for posture and physique (1 to 10, one decimal place allowed) and short, actionable fitness and posture suggestions. This is a visual opinion based on the photos, not a medical diagnosis or a health conclusion. Answer in English, using this structure: 1. Overall score: x/10; 2. Short impression; 3. Fitness and posture suggestions (3 to 6 items). Do not repeat or echo any image encoding, key, or file path.'
}

function Invoke-ZhipuVisionHttpPost {
    param([string]$Endpoint, [string]$BodyJson, [int]$TimeoutSeconds = 180)
    $key = Get-ZhipuKeyValue
    if ([string]::IsNullOrWhiteSpace($key)) { throw 'API key is unavailable.' }
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    } catch { }
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($BodyJson)
    $req = [System.Net.HttpWebRequest]::Create($Endpoint)
    $req.Method = 'POST'
    $req.ContentType = 'application/json; charset=utf-8'
    $req.Accept = 'application/json'
    $req.Timeout = [Math]::Max(1000, $TimeoutSeconds * 1000)
    $req.ReadWriteTimeout = $req.Timeout
    $req.AutomaticDecompression = [System.Net.DecompressionMethods]::GZip -bor [System.Net.DecompressionMethods]::Deflate
    [void]$req.Headers.Add('Authorization', ('Bearer {0}' -f $key))
    $key = $null
    $req.ContentLength = $bytes.Length
    $stream = $null
    $resp = $null
    $reader = $null
    try {
        $stream = $req.GetRequestStream()
        $stream.Write($bytes, 0, $bytes.Length)
        $stream.Close()
        $stream = $null
        $resp = $req.GetResponse()
        $reader = New-Object System.IO.StreamReader($resp.GetResponseStream(), (Get-ZhipuUtf8))
        $raw = $reader.ReadToEnd()
        return $raw
    } catch [System.Net.WebException] {
        $ex = $_.Exception
        $detail = $ex.Message
        if ($null -ne $ex.Response) {
            try {
                $errReader = New-Object System.IO.StreamReader($ex.Response.GetResponseStream(), (Get-ZhipuUtf8))
                $detail = $errReader.ReadToEnd()
                $errReader.Close()
            } catch { }
        }
        throw (Protect-ZhipuText -Text $detail)
    } finally {
        if ($null -ne $reader) { $reader.Close() }
        if ($null -ne $resp) { $resp.Close() }
        if ($null -ne $stream) { $stream.Close() }
        $key = $null
        $bytes = $null
    }
}

function Get-ZhipuChatContent {
    param([string]$RawJson)
    if ([string]::IsNullOrWhiteSpace($RawJson)) { return '' }
    try {
        $obj = ConvertFrom-Json -InputObject $RawJson
        $content = $obj.choices[0].message.content
        if ($content -is [string]) { return [string]$content }
        if ($null -ne $content) {
            $bits = New-Object System.Collections.Generic.List[string]
            foreach ($part in @($content)) {
                if ($part -is [string]) {
                    [void]$bits.Add([string]$part)
                } else {
                    $t = [string](Get-AgentProperty -Object $part -Name 'text' -Default '')
                    if (-not [string]::IsNullOrWhiteSpace($t)) { [void]$bits.Add($t) }
                }
            }
            return ($bits -join [Environment]::NewLine)
        }
    } catch { }
    return ''
}

function Write-AgentPhotoScoreReport {
    param(
        [string]$YearMonth,
        [string]$Status,
        [string]$BodyText,
        [object[]]$Photos,
        [object[]]$Skipped,
        [string]$Directory,
        [string]$Model,
        [switch]$CatchUp,
        [AllowNull()]
        [Nullable[datetime]]$At
    )
    if ($null -eq $At) { $At = Get-AgentPhotoScoreShanghaiNow }
    elseif (-not ($At -is [datetime])) { $At = [datetime]$At }
    $dir = Get-AgentPhotoScoreReportDir
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $name = ('photo_score_{0}.md' -f $YearMonth)
    $path = Join-Path $dir $name
    $photoLines = New-Object System.Collections.Generic.List[string]
    $n = 0
    foreach ($p in @($Photos)) {
        $n++
        $nm = [string](Get-AgentProperty -Object $p -Name 'name' -Default '')
        $w = [string](Get-AgentProperty -Object $p -Name 'width' -Default '')
        $h = [string](Get-AgentProperty -Object $p -Name 'height' -Default '')
        [void]$photoLines.Add(('- {0} ({1}x{2})' -f $nm, $w, $h))
    }
    if ($photoLines.Count -eq 0) { [void]$photoLines.Add('- (none)') }
    $skipLines = New-Object System.Collections.Generic.List[string]
    foreach ($s in @($Skipped)) {
        [void]$skipLines.Add(('- {0}: {1}' -f [string](Get-AgentProperty -Object $s -Name 'name' -Default ''), [string](Get-AgentProperty -Object $s -Name 'reason' -Default '')))
    }
    if ($skipLines.Count -eq 0) { [void]$skipLines.Add('- (none)') }
    $kind = 'Scheduled'
    if ($CatchUp) { $kind = 'Catch-up' }
    $safeBody = Protect-ZhipuText -Text $BodyText
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine('# Monthly posture score (visual opinion, not a medical judgment)')
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine(('- Month: {0}' -f $YearMonth))
    [void]$sb.AppendLine(('- Generated: {0} (Asia/Shanghai)' -f $At.ToString('yyyy-MM-dd HH:mm')))
    [void]$sb.AppendLine(('- Kind: {0}' -f $kind))
    [void]$sb.AppendLine(('- Status: {0}' -f $Status))
    [void]$sb.AppendLine(('- Model: {0}' -f $Model))
    [void]$sb.AppendLine(('- Photo directory: {0}' -f $Directory))
    [void]$sb.AppendLine(('- Photos used: {0}' -f $n))
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('## Photos used')
    [void]$sb.AppendLine(($photoLines -join [Environment]::NewLine))
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('## Skipped files')
    [void]$sb.AppendLine(($skipLines -join [Environment]::NewLine))
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('## Score and suggestions')
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine($safeBody)
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('## Notes')
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('This report is based only on the visual impression of local photos. It is not a medical diagnosis or a health conclusion. Photos are sent only to the selected Zhipu open-platform endpoint (GLM-4.6V-Flash). They are not sent to DeepSeek or any other cloud service. The report contains no key and no image encoding.')
    [System.IO.File]::WriteAllText($path, $sb.ToString(), (Get-ZhipuUtf8 -Bom))
    return $path
}

function Invoke-AgentPhotoScoreRun {
    param(
        [string]$YearMonth,
        [switch]$CatchUp,
        [AllowNull()]
        [Nullable[datetime]]$At
    )
    if ($null -eq $At) { $At = Get-AgentPhotoScoreShanghaiNow }
    elseif (-not ($At -is [datetime])) { $At = [datetime]$At }
    $model = 'glm-4.6v-flash'
    $endpoint = 'https://open.bigmodel.cn/api/paas/v4/chat/completions'
    $cfg = Get-AgentPhotoScoreConfigObject
    $namedModel = [string](Get-AgentProperty -Object $cfg -Name 'model' -Default '')
    if (-not [string]::IsNullOrWhiteSpace($namedModel)) { $model = $namedModel }
    $namedEp = [string](Get-AgentProperty -Object $cfg -Name 'endpoint' -Default '')
    if (-not [string]::IsNullOrWhiteSpace($namedEp)) { $endpoint = $namedEp }

    $dir = Get-AgentPhotoScoreDirectory
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }

    if (-not (Test-ZhipuKeyPresent)) {
        $msg = 'Zhipu key file secrets\ZHIPU_API_KEY was not found. The API was not called.'
        $rep = Write-AgentPhotoScoreReport -YearMonth $YearMonth -Status 'skipped_no_key' -BodyText $msg -Photos @() -Skipped @() -Directory $dir -Model $model -CatchUp:$CatchUp -At $At
        Save-AgentPhotoScoreStamp -YearMonth $YearMonth -Status 'skipped_no_key' -ReportPath $rep -PhotoCount 0 -Note $msg -Completed -At $At
        Write-AgentHost -Level 'WARN' -Message ('Monthly posture score skipped (no key): {0}' -f $rep)
        return [ordered]@{ ok = $false; sent = $false; status = 'skipped_no_key'; report_path = $rep; month = $YearMonth }
    }

    $found = Get-AgentPhotoScoreCandidates -Directory $dir -MaxImages (Get-AgentPhotoScoreMaxImages)
    $photos = @($found.photos)
    $skipped = @($found.skipped)
    if ($photos.Count -eq 0) {
        $msg = 'The photo directory is empty, or it has no jpg, png, or jpeg that meets the rules (each file must be under 5MB, and neither side may exceed 6000 pixels). The API was not called.'
        $rep = Write-AgentPhotoScoreReport -YearMonth $YearMonth -Status 'skipped_empty' -BodyText $msg -Photos @() -Skipped $skipped -Directory $dir -Model $model -CatchUp:$CatchUp -At $At
        Save-AgentPhotoScoreStamp -YearMonth $YearMonth -Status 'skipped_empty' -ReportPath $rep -PhotoCount 0 -Note $msg -Completed -At $At
        Write-AgentHost -Message ('Monthly posture score skipped (no usable photos): {0}' -f $rep)
        return [ordered]@{ ok = $false; sent = $false; status = 'skipped_empty'; report_path = $rep; month = $YearMonth }
    }

    $payload = New-Object System.Collections.Generic.List[object]
    try {
        foreach ($p in $photos) {
            $b64 = Convert-AgentPhotoToBase64 -PathText ([string]$p.path)
            [void]$payload.Add([ordered]@{ mime = [string]$p.mime; b64 = $b64 })
            $b64 = $null
        }
        $body = New-ZhipuVisionBody -Model $model -Prompt (Get-AgentPhotoScorePrompt) -Images $payload.ToArray()
        $raw = Invoke-ZhipuVisionHttpPost -Endpoint $endpoint -BodyJson $body
        $body = $null
        $content = Protect-ZhipuText -Text (Get-ZhipuChatContent -RawJson $raw)
        $raw = $null
        if ([string]::IsNullOrWhiteSpace($content)) {
            $content = 'A response was received, but no text content could be parsed.'
        }
        $rep = Write-AgentPhotoScoreReport -YearMonth $YearMonth -Status 'ok' -BodyText $content -Photos $photos -Skipped $skipped -Directory $dir -Model $model -CatchUp:$CatchUp -At $At
        Save-AgentPhotoScoreStamp -YearMonth $YearMonth -Status 'ok' -ReportPath $rep -PhotoCount $photos.Count -Note 'ok' -Completed -At $At
        Write-AgentHost -Message ('Monthly posture score written: {0}' -f $rep)
        return [ordered]@{ ok = $true; sent = $true; status = 'ok'; report_path = $rep; month = $YearMonth }
    } catch {
        $err = Protect-ZhipuText -Text $_.Exception.Message
        if ([string]::IsNullOrWhiteSpace($err)) { $err = 'Call failed.' }
        $rep = Write-AgentPhotoScoreReport -YearMonth $YearMonth -Status 'error' -BodyText ('API call failed: {0}' -f $err) -Photos $photos -Skipped $skipped -Directory $dir -Model $model -CatchUp:$CatchUp -At $At
        Save-AgentPhotoScoreStamp -YearMonth $YearMonth -Status 'error' -ReportPath $rep -PhotoCount $photos.Count -Note $err -At $At
        Write-AgentHost -Level 'WARN' -Message ('Monthly posture score failed: {0}' -f $err)
        return [ordered]@{ ok = $false; sent = $true; status = 'error'; report_path = $rep; month = $YearMonth; message = $err }
    } finally {
        $payload = $null
        $body = $null
    }
}

function Invoke-AgentPhotoScoreIfDue {
    $results = New-Object System.Collections.Generic.List[object]
    if (-not (Test-AgentPhotoScoreEnabled)) { return ,$results.ToArray() }
    $now = Get-AgentPhotoScoreShanghaiNow
    $thisMonth = Get-AgentYearMonthKey -LocalDate $now
    $prevMonth = Get-AgentPreviousYearMonthKey -LocalDate $now
    $mins = (($now.Hour * 60) + $now.Minute)
    $slot = Get-AgentPhotoScoreSlotMinutes

    # If the computer was off on the last day of last month, catch up once after the new month begins, during Watch startup or the loop.
    if (-not [string]::IsNullOrWhiteSpace($prevMonth) -and -not (Test-AgentPhotoScoreMonthDone -YearMonth $prevMonth)) {
        if (-not (Test-AgentPhotoScoreRecentlyAttempted -YearMonth $prevMonth -CooldownMinutes 60)) {
            $r = Invoke-AgentPhotoScoreRun -YearMonth $prevMonth -CatchUp -At $now
            [void]$results.Add($r)
        }
    }

    if (Test-AgentIsLastDayOfMonth -LocalDate $now) {
        if ($mins -ge $slot -and -not (Test-AgentPhotoScoreMonthDone -YearMonth $thisMonth)) {
            if (-not (Test-AgentPhotoScoreRecentlyAttempted -YearMonth $thisMonth -CooldownMinutes 60)) {
                $r = Invoke-AgentPhotoScoreRun -YearMonth $thisMonth -At $now
                [void]$results.Add($r)
            }
        }
    }
    return ,$results.ToArray()
}

function Invoke-AgentPhotoScoreSelfCheck {
    $fails = New-Object System.Collections.Generic.List[string]
    $last = [datetime]'2026-11-30'
    $notLast = [datetime]'2026-11-27'
    $first = [datetime]'2026-12-01'
    if (-not (Test-AgentIsLastDayOfMonth -LocalDate $last)) { [void]$fails.Add('11-30 should be treated as the last day of the month') }
    if (Test-AgentIsLastDayOfMonth -LocalDate $notLast) { [void]$fails.Add('11-27 should not be treated as the last day of the month') }
    if (Test-AgentIsLastDayOfMonth -LocalDate $first) { [void]$fails.Add('12-01 should not be treated as the last day of the month') }
    $ym = Get-AgentYearMonthKey -LocalDate $last
    if ($ym -ne '2026-11') { [void]$fails.Add('Month key should be 2026-11') }
    $pm = Get-AgentPreviousYearMonthKey -LocalDate $first
    if ($pm -ne '2026-11') { [void]$fails.Add('The previous month of 12-01 should be 2026-11') }
    $slot = Get-AgentPhotoScoreSlotMinutes
    if ($slot -ne 1365) { [void]$fails.Add(('Default slot should be 22:45, actual minutes={0}' -f $slot)) }

    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('photo-score-selfcheck-' + [guid]::NewGuid().ToString('n'))
    New-Item -ItemType Directory -Path $tmp -Force | Out-Null
    $oldRoot = $script:AgentRoot
    $oldData = $script:AgentDataDir
    try {
        $script:AgentDataDir = $tmp
        $empty = Get-AgentPhotoScoreCandidates -Directory $tmp -MaxImages 8
        if (@($empty.photos).Count -ne 0) { [void]$fails.Add('An empty directory should not yield photos') }
        # 1x1 PNG, used to check scanning. No network request is sent.
        $png = [Convert]::FromBase64String('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==')
        $pngPath = Join-Path $tmp 'tiny.png'
        [System.IO.File]::WriteAllBytes($pngPath, $png)
        $found = Get-AgentPhotoScoreCandidates -Directory $tmp -MaxImages 8
        if (@($found.photos).Count -ne 1) { [void]$fails.Add('Expected to scan 1 png') }
        else {
            $one = @($found.photos)[0]
            if ([int]$one.width -ne 1 -or [int]$one.height -ne 1) { [void]$fails.Add('Failed to read the size of the 1x1 png') }
        }
        $txtPath = Join-Path $tmp 'note.txt'
        [System.IO.File]::WriteAllText($txtPath, 'not an image')
        $found2 = Get-AgentPhotoScoreCandidates -Directory $tmp -MaxImages 8
        if (@($found2.photos).Count -ne 1) { [void]$fails.Add('A non-image file should not be treated as a photo') }

        Save-AgentPhotoScoreStamp -YearMonth '2026-11' -Status 'skipped_empty' -ReportPath 'x.md' -PhotoCount 0 -Note 'selfcheck' -Completed -At $last
        if (-not (Test-AgentPhotoScoreMonthDone -YearMonth '2026-11')) { [void]$fails.Add('After the stamp is written, this month should be treated as done') }
        if (Test-AgentPhotoScoreMonthDone -YearMonth '2026-12') { [void]$fails.Add('A month that is not done should not be marked done') }
        $stampPath = Get-AgentPhotoScoreStampPath
        if (Test-Path -LiteralPath $stampPath) {
            $stampText = [System.IO.File]::ReadAllText($stampPath, (Get-ZhipuUtf8))
            if ($stampText -match '(?i)Bearer|data:image|ZHIPU_API_KEY\s*[=:]') {
                [void]$fails.Add('Stamp file appears to contain sensitive content')
            }
        }
    } finally {
        $script:AgentRoot = $oldRoot
        $script:AgentDataDir = $oldData
        try { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue } catch { }
    }

    $dir = $null
    try { $dir = Get-AgentPhotoScoreDirectory } catch { $dir = $null }
    $keyPresent = $false
    try { $keyPresent = [bool](Test-ZhipuKeyPresent) } catch { $keyPresent = $false }

    return [ordered]@{
        ok          = ($fails.Count -eq 0)
        fails       = $fails.ToArray()
        key_present = $keyPresent
        photo_dir   = $dir
        slot_mins   = $slot
    }
}

