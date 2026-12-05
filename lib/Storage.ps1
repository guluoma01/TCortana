#Requires -Version 5.1
# Local storage: JSONL logs, atomic state JSON, and a file lock.
# This deliberately departs from SQLite in the design document: this implementation does not use SQLite and does not claim to implement it.

function Get-AgentDefaultConfig {
    return [ordered]@{
        timezone              = 'Asia/Shanghai'
        dataDir               = 'data'
        icsDir                = 'data/ics'
        whitelistDirs         = @()
        exclude               = @()
        secretExclude         = @()
        readFullText          = $false
        readFullTextExtensions= @('.txt', '.md', '.csv', '.json', '.log', '.yml', '.yaml')
        readFullTextMaxBytes  = 32768
        captureWindowTitle    = $false
        pollSeconds           = 60
        idleThresholdSeconds  = 300
        allowWin32            = $true
        schemaVersion         = 1
        mcp                   = [ordered]@{ enabled = $false; servers = @() }
    }
}

function Get-AgentPaths {
    if ($null -eq $script:AgentDataDir) {
        throw 'Data directory is not initialized yet'
    }
    $data = $script:AgentDataDir
    return [ordered]@{
        DataDir       = $data
        State         = (Join-AgentPath @($data, 'state.json'))
        StateTmp      = (Join-AgentPath @($data, 'state.json.tmp'))
        StateBak      = (Join-AgentPath @($data, 'state.json.bak'))
        Lock          = (Join-AgentPath @($data, 'state.lock'))
        Events        = (Join-AgentPath @($data, 'events.jsonl'))
        Memory        = (Join-AgentPath @($data, 'memory.jsonl'))
        Feedback      = (Join-AgentPath @($data, 'feedback.jsonl'))
        ReportsIndex  = (Join-AgentPath @($data, 'reports.jsonl'))
        ReportsDir    = (Join-AgentPath @($data, 'reports'))
        IcsDir        = $(if ($null -ne $script:AgentConfig -and $script:AgentConfig.icsDir) { $script:AgentResolvedIcsDir } else { (Join-AgentPath @($data, 'ics')) })
        Snapshots     = (Join-AgentPath @($data, 'snapshots.json'))
        Log           = (Join-AgentPath @($data, 'agent.log'))
        SkippedLines  = (Join-AgentPath @($data, 'skipped-jsonl.log'))
        Config        = $script:AgentConfigPath
    }
}

function Resolve-AgentMaybeRelativePath {
    param([string]$PathText, [string]$BaseDir)
    if ([string]::IsNullOrWhiteSpace($PathText)) { return $BaseDir }
    $p = $PathText
    if ($p.StartsWith('~/') -or $p.StartsWith('~\')) {
        $p = Join-Path $env:USERPROFILE $p.Substring(2)
    } elseif ($p -eq '~') {
        $p = $env:USERPROFILE
        if ([string]::IsNullOrWhiteSpace($p)) { $p = $env:HOME }
    }
    $isAbs = $false
    try { $isAbs = [System.IO.Path]::IsPathRooted($p) } catch { $isAbs = $false }
    if (-not $isAbs) {
        $p = Join-Path $BaseDir $p
    }
    return [System.IO.Path]::GetFullPath($p)
}

function Initialize-AgentContext {
    param(
        [string]$DataDir,
        [string]$ConfigPath,
        [string[]]$Whitelist,
        [switch]$NoWin32,
        [switch]$ReadFullText
    )
    $root = $script:AgentRoot
    if ([string]::IsNullOrWhiteSpace($root)) {
        $root = (Get-Location).Path
        $script:AgentRoot = $root
    }

    if ([string]::IsNullOrWhiteSpace($ConfigPath)) {
        $ConfigPath = Join-AgentPath @($root, 'config.json')
    } else {
        $ConfigPath = Resolve-AgentMaybeRelativePath -PathText $ConfigPath -BaseDir $root
    }
    $script:AgentConfigPath = $ConfigPath

    $cfg = Get-AgentDefaultConfig
    if (Test-Path -LiteralPath $ConfigPath) {
        $raw = [System.IO.File]::ReadAllText($ConfigPath, (Get-AgentUtf8))
        $loaded = ConvertFrom-AgentJson -Text $raw
        if ($null -ne $loaded) {
            $h = ConvertTo-AgentHashtable $loaded
            foreach ($k in $h.Keys) { $cfg[$k] = $h[$k] }
        }
    }

    if ($NoWin32) { $cfg['allowWin32'] = $false }
    if ($ReadFullText) { $cfg['readFullText'] = $true }
    if ($null -ne $Whitelist -and $Whitelist.Count -gt 0) {
        $cfg['whitelistDirs'] = @($Whitelist)
    }

    if (-not [string]::IsNullOrWhiteSpace($DataDir)) {
        $script:AgentDataDir = Resolve-AgentMaybeRelativePath -PathText $DataDir -BaseDir $root
    } else {
        $dd = [string](Get-AgentProperty -Object $cfg -Name 'dataDir' -Default 'data')
        $script:AgentDataDir = Resolve-AgentMaybeRelativePath -PathText $dd -BaseDir $root
    }

    $ics = [string](Get-AgentProperty -Object $cfg -Name 'icsDir' -Default 'data/ics')
    $script:AgentResolvedIcsDir = Resolve-AgentMaybeRelativePath -PathText $ics -BaseDir $root
    $script:AgentConfig = $cfg
    $script:AgentTimeZone = Get-AgentTimeZone -Id ([string](Get-AgentProperty -Object $cfg -Name 'timezone' -Default 'Asia/Shanghai'))
    $script:AgentNoWin32 = [bool]$NoWin32
}

function Ensure-AgentDirectories {
    $paths = Get-AgentPaths
    $dirs = @($paths.DataDir, $paths.ReportsDir, $paths.IcsDir)
    foreach ($d in $dirs) {
        if (-not (Test-Path -LiteralPath $d)) {
            [void][System.IO.Directory]::CreateDirectory($d)
        }
    }
}

function Enter-AgentLock {
    param([int]$TimeoutMs = 30000)
    $paths = Get-AgentPaths
    Ensure-AgentDirectories
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $lastErr = $null
    while ($sw.ElapsedMilliseconds -lt $TimeoutMs) {
        try {
            $script:AgentLockStream = [System.IO.File]::Open(
                $paths.Lock,
                [System.IO.FileMode]::OpenOrCreate,
                [System.IO.FileAccess]::ReadWrite,
                [System.IO.FileShare]::None
            )
            return
        } catch {
            $lastErr = $_
            Start-Sleep -Milliseconds 80
        }
    }
    throw ('Could not acquire the data-directory lock (another process may be running): {0}' -f $lastErr.Exception.Message)
}

function Exit-AgentLock {
    if ($null -ne $script:AgentLockStream) {
        try { $script:AgentLockStream.Dispose() } catch { }
        $script:AgentLockStream = $null
    }
}

function Invoke-AgentLocked {
    param([scriptblock]$Script)
    Enter-AgentLock
    try {
        & $Script
    } finally {
        Exit-AgentLock
    }
}

function Read-AgentTextFile {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    return [System.IO.File]::ReadAllText($Path, (Get-AgentUtf8))
}

function Write-AgentBytesAtomic {
    param([string]$TargetPath, [string]$TmpPath, [string]$BakPath, [byte[]]$Bytes)
    [System.IO.File]::WriteAllBytes($TmpPath, $Bytes)
    if (Test-Path -LiteralPath $TargetPath) {
        try {
            [System.IO.File]::Replace($TmpPath, $TargetPath, $BakPath)
        } catch {
            Copy-Item -LiteralPath $TargetPath -Destination $BakPath -Force
            [System.IO.File]::Copy($TmpPath, $TargetPath, $true)
            [System.IO.File]::Delete($TmpPath)
        }
    } else {
        [System.IO.File]::Move($TmpPath, $TargetPath)
    }
}

function Get-DefaultAgentState {
    return [ordered]@{
        schemaVersion     = 1
        state             = 'active'
        epoch             = 1
        pending_report_id = $null
        auto_daily_report_slots = [ordered]@{}
        updated_at_utc    = (Get-AgentUtcNowString)
        note              = 'State-machine wording. This does not claim a real life. This implementation does not use an energy buffer.'
    }
}

function Read-AgentState {
    $paths = Get-AgentPaths
    $raw = Read-AgentTextFile -Path $paths.State
    if ($null -eq $raw) {
        return (Get-DefaultAgentState)
    }
    $obj = ConvertFrom-AgentJson -Text $raw
    if ($null -eq $obj) {
        return (Get-DefaultAgentState)
    }
    $h = ConvertTo-AgentHashtable $obj
    $def = Get-DefaultAgentState
    foreach ($k in $def.Keys) {
        if (-not $h.Contains($k)) { $h[$k] = $def[$k] }
    }
    return $h
}

function Write-AgentState {
    param($State)
    $paths = Get-AgentPaths
    $State['updated_at_utc'] = Get-AgentUtcNowString
    $json = ConvertTo-AgentJson -Value $State
    $bytes = (Get-AgentUtf8 -Bom).GetBytes($json)
    Write-AgentBytesAtomic -TargetPath $paths.State -TmpPath $paths.StateTmp -BakPath $paths.StateBak -Bytes $bytes
}

function Save-AgentSnapshotMap {
    param($Map)
    $paths = Get-AgentPaths
    $json = ConvertTo-AgentJson -Value $Map
    $tmp = $paths.Snapshots + '.tmp'
    $bak = $paths.Snapshots + '.bak'
    $bytes = (Get-AgentUtf8 -Bom).GetBytes($json)
    Write-AgentBytesAtomic -TargetPath $paths.Snapshots -TmpPath $tmp -BakPath $bak -Bytes $bytes
}

function Read-AgentSnapshotMap {
    $paths = Get-AgentPaths
    $raw = Read-AgentTextFile -Path $paths.Snapshots
    if ($null -eq $raw) { return [ordered]@{ files = [ordered]@{} } }
    $obj = ConvertFrom-AgentJson -Text $raw
    if ($null -eq $obj) { return [ordered]@{ files = [ordered]@{} } }
    return $obj
}

function Append-AgentJsonl {
    param([string]$Path, $Object)
    $line = (ConvertTo-AgentJson -Value $Object) + "`n"
    $enc = Get-AgentUtf8
    $bytes = $enc.GetBytes($line)
    $fs = [System.IO.File]::Open($Path, [System.IO.FileMode]::Append, [System.IO.FileAccess]::Write, [System.IO.FileShare]::Read)
    try {
        $fs.Write($bytes, 0, $bytes.Length)
        $fs.Flush($true)
    } finally {
        $fs.Dispose()
    }
}

function Read-AgentJsonl {
    param([string]$Path)
    $result = New-Object System.Collections.Generic.List[object]
    if (-not (Test-Path -LiteralPath $Path)) { return ,$result.ToArray() }
    $lines = [System.IO.File]::ReadAllLines($Path, (Get-AgentUtf8))
    $total = $lines.Count
    for ($i = 0; $i -lt $total; $i++) {
        $t = $lines[$i].Trim()
        if ($t.Length -eq 0) { continue }
        try {
            $obj = ConvertFrom-AgentJson -Text $t
            if ($null -ne $obj) { [void]$result.Add($obj) }
        } catch {
            $isLast = ($i -eq ($total - 1))
            $msg = ('jsonl line parse failed path={0} line={1} last={2} err={3}' -f $Path, ($i + 1), $isLast, $_.Exception.Message)
            Write-AgentSkippedLine -Message $msg -Raw $t
            if (-not $isLast) {
                # A corrupt line in the middle is skipped, and reading continues
                continue
            }
            # Treat the last line as a crash truncation: skip it and do not throw
            continue
        }
    }
    return ,$result.ToArray()
}

function Write-AgentSkippedLine {
    param([string]$Message, [string]$Raw)
    try {
        $paths = Get-AgentPaths
        $stamp = Get-AgentUtcNowString
        $text = ('{0} {1} raw={2}' -f $stamp, $Message, $Raw) + [Environment]::NewLine
        $bytes = (Get-AgentUtf8).GetBytes($text)
        $fs = [System.IO.File]::Open($paths.SkippedLines, [System.IO.FileMode]::Append, [System.IO.FileAccess]::Write, [System.IO.FileShare]::Read)
        try { $fs.Write($bytes, 0, $bytes.Length) } finally { $fs.Dispose() }
    } catch { }
}

function Get-LatestById {
    param($Records, [string]$IdProperty, [string]$Id)
    $found = $null
    foreach ($r in @($Records)) {
        $v = [string](Get-AgentProperty -Object $r -Name $IdProperty)
        if ($v -eq $Id) { $found = $r }
    }
    return $found
}

function Write-AgentConfigFile {
    param([string]$Path, $Config)
    $json = ConvertTo-AgentJson -Value $Config
    # Light formatting: only a UTF-8 BOM is guaranteed, so Notepad can open the file
    $pretty = $json
    $bytes = (Get-AgentUtf8 -Bom).GetBytes($pretty)
    [System.IO.File]::WriteAllBytes($Path, $bytes)
}

function Initialize-AgentData {
    param([string[]]$Whitelist)
    Ensure-AgentDirectories
    $cfgPath = $script:AgentConfigPath
    if (-not (Test-Path -LiteralPath $cfgPath)) {
        $cfg = $script:AgentConfig
        if ($null -ne $Whitelist -and $Whitelist.Count -gt 0) {
            $cfg['whitelistDirs'] = @($Whitelist)
        }
        Write-AgentConfigFile -Path $cfgPath -Config $cfg
        $script:AgentConfig = $cfg
    } elseif ($null -ne $Whitelist -and $Whitelist.Count -gt 0) {
        $cfg = $script:AgentConfig
        $cfg['whitelistDirs'] = @($Whitelist)
        Write-AgentConfigFile -Path $cfgPath -Config $cfg
        $script:AgentConfig = $cfg
    }
    $paths = Get-AgentPaths
    if (-not (Test-Path -LiteralPath $paths.State)) {
        Write-AgentState -State (Get-DefaultAgentState)
    }
    foreach ($f in @($paths.Events, $paths.Memory, $paths.Feedback, $paths.ReportsIndex)) {
        if (-not (Test-Path -LiteralPath $f)) {
            [System.IO.File]::WriteAllBytes($f, (Get-AgentUtf8).GetBytes(''))
        }
    }
    if (-not (Test-Path -LiteralPath $paths.Snapshots)) {
        Save-AgentSnapshotMap -Map ([ordered]@{ files = [ordered]@{} })
    }
}

function Get-AgentEventList {
    $paths = Get-AgentPaths
    return @(Read-AgentJsonl -Path $paths.Events)
}

function Find-AgentEventByHash {
    param([string]$Hash)
    foreach ($e in (Get-AgentEventList)) {
        $h = [string](Get-AgentProperty -Object $e -Name 'content_hash')
        $del = Get-AgentProperty -Object $e -Name 'is_deleted' -Default $false
        if ($h -eq $Hash -and -not [bool]$del) { return $e }
    }
    return $null
}

function Add-AgentEvent {
    param($Event)
    $hash = [string](Get-AgentProperty -Object $Event -Name 'content_hash')
    if (-not [string]::IsNullOrWhiteSpace($hash)) {
        $dup = Find-AgentEventByHash -Hash $hash
        if ($null -ne $dup) { return $dup }
    }
    $paths = Get-AgentPaths
    Append-AgentJsonl -Path $paths.Events -Object $Event
    return $Event
}

