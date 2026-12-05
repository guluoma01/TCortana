#Requires -Version 5.1
# Read scores from scores\score.txt; keep the PowerShell Score command.

function Get-AgentU {
    param([int[]]$C)
    $sb = New-Object System.Text.StringBuilder
    foreach ($n in $C) { [void]$sb.Append([char]$n) }
    return $sb.ToString()
}

$script:SU_CmtFile = Get-AgentU -C @(0x4ECE,0x0020,0x0073,0x0063,0x006F,0x0072,0x0065,0x0073,0x005C,0x0073,0x0063,0x006F,0x0072,0x0065,0x002E,0x0074,0x0078,0x0074,0x0020,0x8BFB,0x53D6,0x4E09,0x7EF4,0x8BC4,0x5206,0xFF0C,0x4E0E,0x0020,0x0050,0x006F,0x0077,0x0065,0x0072,0x0053,0x0068,0x0065,0x006C,0x006C,0x0020,0x0053,0x0063,0x006F,0x0072,0x0065,0x0020,0x547D,0x4EE4,0x5E76,0x5B58,0x3002)
$script:SU_T1 = Get-AgentU -C @(0x0023,0x0020,0x7ED9,0x0020,0x0043,0x006F,0x0072,0x0074,0x0061,0x006E,0x0061,0x0020,0x7684,0x8BC4,0x5206,0x3002,0x6BCF,0x9879,0x586B,0x0020,0x0031,0x0020,0x5230,0x0020,0x0035,0x0020,0x7684,0x6574,0x6570,0xFF0C,0x586B,0x9F50,0x4E09,0x9879,0x540E,0x4FDD,0x5B58,0x5373,0x53EF,0x3002)
$script:SU_T2 = Get-AgentU -C @(0x0023,0x0020,0x76D1,0x89C6,0x8FD0,0x884C,0x65F6,0x4F1A,0x81EA,0x52A8,0x8BFB,0x53D6,0x672C,0x6587,0x4EF6,0xFF1B,0x539F,0x6765,0x7684,0x0020,0x0050,0x006F,0x0077,0x0065,0x0072,0x0053,0x0068,0x0065,0x006C,0x006C,0x0020,0x0053,0x0063,0x006F,0x0072,0x0065,0x0020,0x547D,0x4EE4,0x4ECD,0x7136,0x53EF,0x7528,0x3002)
$script:SU_T3 = Get-AgentU -C @(0x0023,0x0020,0x53EF,0x9009,0x4E00,0x884C,0xFF1A,0x62A5,0x544A,0xFF1A,0x006C,0x0061,0x0074,0x0065,0x0073,0x0074)
$script:SU_T4 = Get-AgentU -C @(0x4E8B,0x5B9E,0x51C6,0x786E,0xFF1A)
$script:SU_T5 = Get-AgentU -C @(0x6709,0x7528,0xFF1A)
$script:SU_T6 = Get-AgentU -C @(0x76EE,0x6807,0x7406,0x89E3,0xFF1A)
$script:SU_T7 = Get-AgentU -C @(0x5C0A,0x91CD,0x8FB9,0x754C,0xFF1A)
$script:SU_LAcc = Get-AgentU -C @(0x4E8B,0x5B9E,0x51C6,0x786E)
$script:SU_LUse = Get-AgentU -C @(0x6709,0x7528)
$script:SU_LGoal = Get-AgentU -C @(0x76EE,0x6807,0x7406,0x89E3)
$script:SU_LGoal2 = Get-AgentU -C @(0x76EE,0x6807)
$script:SU_LGoal3 = Get-AgentU -C @(0x7406,0x89E3,0x76EE,0x6807)
$script:SU_LBnd = Get-AgentU -C @(0x5C0A,0x91CD,0x8FB9,0x754C)
$script:SU_LBnd2 = Get-AgentU -C @(0x8FB9,0x754C)
$script:SU_LRep = Get-AgentU -C @(0x62A5,0x544A)
$script:SU_MNotReady = Get-AgentU -C @(0x5C1A,0x672A,0x586B,0x9F50,0x4E09,0x9879,0x8BC4,0x5206)
$script:SU_MExtra = Get-AgentU -C @(0x0020,0x6587,0x4EF6,0x4E2D,0x591A,0x51FA,0x7684,0x6307,0x6807,0x884C,0x5DF2,0x5FFD,0x7565,0xFF0C,0x5F53,0x524D,0x4ECD,0x6309,0x4E09,0x9879,0x8BC4,0x5206,0x3002)
$script:SU_MSettled = Get-AgentU -C @(0x8BC4,0x5206,0x6587,0x4EF6,0x5DF2,0x7ED3,0x7B97,0xFF1A,0x007B,0x0030,0x007D,0x0020,0x0020,0x72B6,0x6001,0xFF1A,0x007B,0x0031,0x007D,0x0020,0x0020,0x007B,0x0032,0x007D)
$script:SU_MNoReport = Get-AgentU -C @(0x002A,0x627E,0x4E0D,0x5230,0x8981,0x8BC4,0x5206,0x7684,0x62A5,0x544A,0x002A)
$script:SU_MFail = Get-AgentU -C @(0x8BC4,0x5206,0x6587,0x4EF6,0x8BFB,0x53D6,0x5931,0x8D25,0xFF1A,0x007B,0x0030,0x007D)


function Get-AgentScoreFilePath {
    $root = [string]$script:AgentRoot
    if ([string]::IsNullOrWhiteSpace($root)) { $root = 'D:\TCortana' }
    return (Join-Path (Join-Path $root 'scores') 'score.txt')
}

function Get-AgentScoreFileStampPath {
    $paths = Get-AgentPaths
    return (Join-Path $paths.DataDir 'score_file_stamp.json')
}

function Get-AgentScoreFileTemplateText {
    $lines = New-Object System.Collections.Generic.List[string]
    [void]$lines.Add($script:SU_T1)
    [void]$lines.Add($script:SU_T2)
    [void]$lines.Add($script:SU_T3)
    [void]$lines.Add($script:SU_T4)
    [void]$lines.Add($script:SU_T5)
    [void]$lines.Add($script:SU_T6)
    return ($lines.ToArray() -join "`r`n") + "`r`n"
}

function Write-AgentScoreTemplateIfMissing {
    $path = Get-AgentScoreFilePath
    $dir = Split-Path -Parent $path
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    if (Test-Path -LiteralPath $path) { return $path }
    [System.IO.File]::WriteAllText($path, (Get-AgentScoreFileTemplateText), (Get-AgentUtf8 -Bom))
    return $path
}

function Get-AgentScoreFileSha256 {
    param([string]$Path)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $fs = [System.IO.File]::OpenRead($Path)
        try {
            $hash = $sha.ComputeHash($fs)
            return ([BitConverter]::ToString($hash)).Replace('-', '').ToLowerInvariant()
        } finally { $fs.Dispose() }
    } finally { $sha.Dispose() }
}

function Resolve-AgentScoreLabelKey {
    param([string]$Label)
    $t = [string]$Label
    if ([string]::IsNullOrWhiteSpace($t)) { return '' }
    $t = $t.Trim().TrimEnd([char[]]@([char]0xFF1A, [char]':')).Trim()
    $n = $t.ToLowerInvariant()
    if ($t -eq $script:SU_LAcc -or $n -eq 'accuracy' -or $n -eq 'factual' -or $n -eq 'factual accuracy' -or $n -eq 's_accuracy') { return 'accuracy' }
    if ($t -eq $script:SU_LUse -or $n -eq 'useful' -or $n -eq 'usefulness' -or $n -eq 's_useful') { return 'useful' }
    if ($t -eq $script:SU_LGoal -or $t -eq $script:SU_LGoal2 -or $t -eq $script:SU_LGoal3 -or $n -eq 'goal' -or $n -eq 'goals' -or $n -eq 's_goal') { return 'goal' }
    if ($t -eq $script:SU_LRep -or $n -eq 'report' -or $n -eq 'reportid' -or $n -eq 'report_id') { return 'report' }
    return ''
}

function ConvertFrom-AgentScoreFile {
    param([string]$Path)
    $out = [ordered]@{
        ready         = $false
        scores        = $null
        reportId      = 'latest'
        extraIgnored  = $false
        message       = $script:SU_MNotReady
    }
    $raw = [System.IO.File]::ReadAllText($Path, (Get-AgentUtf8 -Bom))
    $map = @{}
    $orderNums = New-Object System.Collections.Generic.List[int]
    foreach ($line in ($raw -split "`r`n|`n|`r")) {
        $trim = ([string]$line).Trim()
        if ([string]::IsNullOrWhiteSpace($trim)) { continue }
        if ($trim.StartsWith('#')) { continue }
        $label = ''
        $rest = $trim
        $idx = $trim.IndexOf([char]0xFF1A)
        if ($idx -lt 0) { $idx = $trim.IndexOf([char]':') }
        if ($idx -ge 0) {
            $label = $trim.Substring(0, $idx)
            $rest = $trim.Substring($idx + 1).Trim()
        }
        $key = Resolve-AgentScoreLabelKey -Label $label
        if ($key -eq 'report') {
            if (-not [string]::IsNullOrWhiteSpace($rest)) { $out['reportId'] = $rest }
            continue
        }
        $num = $null
        if ($rest -match '^\s*([1-5])\s*$') { $num = [int]$Matches[1] }
        elseif ($trim -match '^\s*([1-5])\s*$') { $num = [int]$Matches[1] }
        if ($null -eq $num) { continue }
        if ($key -eq '') {
            if ($label -ne '') { $out['extraIgnored'] = $true; continue }
            [void]$orderNums.Add($num)
            continue
        }
        $map[$key] = $num
    }
    $keys = @('accuracy', 'useful', 'goal')
    $arr = New-Object System.Collections.Generic.List[int]
    $needIdx = 0
    foreach ($k in $keys) {
        if ($map.ContainsKey($k)) {
            [void]$arr.Add([int]$map[$k])
        } elseif ($needIdx -lt $orderNums.Count) {
            [void]$arr.Add([int]$orderNums[$needIdx])
            $needIdx++
        }
    }
    if (($orderNums.Count - $needIdx) -gt 0) { $out['extraIgnored'] = $true }
    if ($arr.Count -ne 3) { return $out }
    $out['ready'] = $true
    $out['scores'] = $arr.ToArray()
    $out['message'] = 'ready'
    return $out
}

function Read-AgentScoreFileStamp {
    $p = Get-AgentScoreFileStampPath
    if (-not (Test-Path -LiteralPath $p)) { return $null }
    try {
        $raw = Get-Content -LiteralPath $p -Raw -Encoding UTF8
        if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
        return (ConvertFrom-Json $raw)
    } catch { return $null }
}

function Write-AgentScoreFileStamp {
    param($Stamp)
    $p = Get-AgentScoreFileStampPath
    $json = ($Stamp | ConvertTo-Json -Compress)
    [System.IO.File]::WriteAllText($p, $json, (Get-AgentUtf8 -Bom))
}

function Invoke-AgentScoreFileIfChanged {
    $blank = [ordered]@{ skipped = $true; message = '' }
    try {
        $path = Get-AgentScoreFilePath
        if (-not (Test-Path -LiteralPath $path)) { return $blank }
        $sha = Get-AgentScoreFileSha256 -Path $path
        $stamp = Read-AgentScoreFileStamp
        $oldSha = ''
        $oldSettled = $false
        if ($null -ne $stamp) {
            $oldSha = [string](Get-AgentProperty -Object $stamp -Name 'sha256' -Default '')
            $oldSettled = [bool](Get-AgentProperty -Object $stamp -Name 'settled' -Default $false)
        }
        if ($oldSettled -and ($oldSha -eq $sha)) { return $blank }
        $parsed = ConvertFrom-AgentScoreFile -Path $path
        if (-not [bool]$parsed.ready) { return $blank }
        $rid = [string]$parsed.reportId
        if ([string]::IsNullOrWhiteSpace($rid)) { $rid = 'latest' }
        $res = Submit-AgentScore -ReportId $rid -Scores $parsed.scores
        $msg = [string]$res.message
        if ([bool]$parsed.extraIgnored) { $msg = $msg + $script:SU_MExtra }
        Write-AgentHost -Message ($script:SU_MSettled -f $res.result, $res.state, $msg)
        Write-AgentScoreFileStamp -Stamp ([ordered]@{
            sha256    = $sha
            settled   = $true
            result    = [string]$res.result
            state     = [string]$res.state
            report_id = [string]$res.report_id
            at_utc    = (Get-AgentUtcNowString)
        })
        return [ordered]@{ skipped = $false; result = $res.result; state = $res.state; message = $msg; report_id = $res.report_id }
    } catch {
        $err = [string]$_.Exception.Message
        $retryLater = ($err -like $script:SU_MNoReport)
        if (-not $retryLater) {
            Write-AgentHost -Level 'WARN' -Message ($script:SU_MFail -f $err)
            try {
                $path2 = Get-AgentScoreFilePath
                $sha2 = ''
                if (Test-Path -LiteralPath $path2) { $sha2 = Get-AgentScoreFileSha256 -Path $path2 }
                Write-AgentScoreFileStamp -Stamp ([ordered]@{
                    sha256  = $sha2
                    settled = $false
                    error   = $err
                    at_utc  = (Get-AgentUtcNowString)
                })
            } catch { }
        }
        return [ordered]@{ skipped = $true; message = $err }
    }
}

