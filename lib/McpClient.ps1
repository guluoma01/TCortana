#Requires -Version 5.1
# stdio MCP client: JSON-RPC 2.0 with MCP/LSP Content-Length frames.
# Off by default. Does not download packages and does not access the network. Start does not launch a server on its own.
# Local path arguments must pass PathPolicy first. MCP must not be used to bypass the whitelist.

function Get-AgentMcpConfig {
    $cfg = $script:AgentConfig
    $mcp = Get-AgentProperty -Object $cfg -Name 'mcp' -Default $null
    if ($null -eq $mcp) {
        return [ordered]@{ enabled = $false; servers = @() }
    }
    $enabled = [bool](Get-AgentProperty -Object $mcp -Name 'enabled' -Default $false)
    $servers = @((Get-AgentProperty -Object $mcp -Name 'servers' -Default @()))
    return [ordered]@{ enabled = $enabled; servers = $servers }
}

function Test-AgentMcpEnabled {
    $mcp = Get-AgentMcpConfig
    return [bool]$mcp.enabled
}

function Get-AgentMcpRefusalMessage {
    return 'MCP is off (mcp.enabled=false). No MCP server was started. It may be enabled only after it passes tests and is approved.'
}

function Initialize-AgentMcpState {
    if ($null -eq $script:AgentMcpSessions) {
        $script:AgentMcpSessions = @{}
    }
    if ($null -eq $script:AgentMcpLock) {
        $script:AgentMcpLock = New-Object object
    }
}

function Get-AgentHostExecutable {
    try {
        $p = (Get-Process -Id $PID).Path
        if (-not [string]::IsNullOrWhiteSpace($p) -and (Test-Path -LiteralPath $p)) {
            return $p
        }
    } catch { }
    if (Test-AgentIsWindows) {
        $exe = Join-Path $PSHOME 'powershell.exe'
        if (Test-Path -LiteralPath $exe) { return $exe }
    }
    $pwsh = Join-Path $PSHOME 'pwsh'
    if (Test-Path -LiteralPath $pwsh) { return $pwsh }
    $pwshExe = Join-Path $PSHOME 'pwsh.exe'
    if (Test-Path -LiteralPath $pwshExe) { return $pwshExe }
    return $null
}

function ConvertTo-AgentProcessArgumentString {
    param([string[]]$ArgumentList)
    if ($null -eq $ArgumentList -or $ArgumentList.Count -eq 0) { return '' }
    $parts = New-Object System.Collections.Generic.List[string]
    foreach ($a in $ArgumentList) {
        $s = [string]$a
        if ($s -match '[\s"]') {
            $e = $s.Replace('\', '\\').Replace('"', '\"')
            [void]$parts.Add('"' + $e + '"')
        } else {
            [void]$parts.Add($s)
        }
    }
    return ($parts -join ' ')
}

function Get-AgentMcpServerConfig {
    param([string]$Name)
    $mcp = Get-AgentMcpConfig
    foreach ($s in @($mcp.servers)) {
        $n = [string](Get-AgentProperty -Object $s -Name 'name' -Default '')
        if ($n -eq $Name) { return $s }
    }
    return $null
}

function Read-AgentStreamBytes {
    param($Stream, [int]$Count, [int]$TimeoutMs)
    if ($Count -le 0) { return [byte[]]@() }
    $buf = New-Object byte[] $Count
    $offset = 0
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($offset -lt $Count) {
        $remainTime = $TimeoutMs - [int]$sw.ElapsedMilliseconds
        if ($remainTime -le 0) {
            throw 'MCP read timed out'
        }
        $remain = $Count - $offset
        $ar = $Stream.BeginRead($buf, $offset, $remain, $null, $null)
        $ok = $ar.AsyncWaitHandle.WaitOne($remainTime)
        if (-not $ok) {
            throw 'MCP read timed out'
        }
        $n = $Stream.EndRead($ar)
        if ($n -le 0) {
            throw 'MCP connection closed'
        }
        $offset += $n
    }
    return $buf
}

function ConvertTo-AgentMcpHeaderText {
    param([byte[]]$Bytes)
    $start = 0
    if ($null -ne $Bytes -and $Bytes.Length -ge 3 -and $Bytes[0] -eq 239 -and $Bytes[1] -eq 187 -and $Bytes[2] -eq 191) {
        $start = 3
    }
    $count = $Bytes.Length - $start
    if ($count -le 0) { return '' }
    return [System.Text.Encoding]::ASCII.GetString($Bytes, $start, $count)
}

function Read-AgentMcpFrame {
    param($Stream, [int]$TimeoutMs = 15000)
    $header = New-Object System.Collections.Generic.List[byte]
    $state = 0
    while ($true) {
        $b = Read-AgentStreamBytes -Stream $Stream -Count 1 -TimeoutMs $TimeoutMs
        [void]$header.Add($b[0])
        if ($state -eq 0 -and $b[0] -eq 13) { $state = 1 }
        elseif ($state -eq 1 -and $b[0] -eq 10) { $state = 2 }
        elseif ($state -eq 2 -and $b[0] -eq 13) { $state = 3 }
        elseif ($state -eq 3 -and $b[0] -eq 10) { break }
        elseif ($b[0] -eq 13) { $state = 1 }
        else { $state = 0 }
        if ($header.Count -gt 65536) {
            throw 'MCP message header is too long'
        }
    }
    $headerText = ConvertTo-AgentMcpHeaderText -Bytes $header.ToArray()
    $len = -1
    $lines = $headerText.Split([string[]]@("`r`n"), [System.StringSplitOptions]::None)
    foreach ($line in $lines) {
        if ($line -match '(?i)^Content-Length:\s*(\d+)\s*$') {
            $len = [int]$Matches[1]
        }
    }
    if ($len -lt 0) {
        throw 'MCP message is missing Content-Length'
    }
    if ($len -gt 16777216) {
        throw ('MCP message body is too large: {0}' -f $len)
    }
    $body = Read-AgentStreamBytes -Stream $Stream -Count $len -TimeoutMs $TimeoutMs
    $json = [System.Text.Encoding]::UTF8.GetString($body)
    return (ConvertFrom-AgentJson -Text $json)
}

function Write-AgentMcpFrame {
    param($Stream, $Object)
    $json = ConvertTo-AgentJson -Value $Object
    $body = [System.Text.Encoding]::UTF8.GetBytes($json)
    $header = 'Content-Length: ' + $body.Length + "`r`n`r`n"
    $hb = [System.Text.Encoding]::ASCII.GetBytes($header)
    $Stream.Write($hb, 0, $hb.Length)
    $Stream.Write($body, 0, $body.Length)
    $Stream.Flush()
}

function Convert-AgentMcpFileUriToPath {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    if (-not $Text.StartsWith('file:', [System.StringComparison]::OrdinalIgnoreCase)) {
        return $null
    }
    try {
        $uri = New-Object System.Uri $Text
        if ($uri.IsFile) { return $uri.LocalPath }
    } catch { }
    return $null
}

function Get-AgentLocalPathsFromMcpArguments {
    param($Arguments)
    $found = New-Object System.Collections.Generic.List[string]
    $pathKeySet = @{}
    foreach ($k in @('path','paths','file','filepath','file_path','filename','directory','dir','root','source','destination','dest','target','uri','cwd')) {
        $pathKeySet[$k] = $true
    }

    function Add-IfLocalPath {
        param([string]$Text, [string]$KeyHint)
        if ([string]::IsNullOrWhiteSpace($Text)) { return }
        $filePath = Convert-AgentMcpFileUriToPath -Text $Text
        if (-not [string]::IsNullOrWhiteSpace($filePath)) {
            [void]$found.Add($filePath)
            return
        }
        $keyIsPath = $false
        if (-not [string]::IsNullOrWhiteSpace($KeyHint)) {
            $keyIsPath = $pathKeySet.ContainsKey($KeyHint.ToLowerInvariant())
        }
        $rooted = $false
        try { $rooted = [System.IO.Path]::IsPathRooted($Text) } catch { $rooted = $false }
        $hasSep = $Text.Contains('\') -or $Text.Contains('/')
        $isDrive = $Text -match '^[A-Za-z]:'
        if ($keyIsPath -and ($rooted -or $hasSep -or $isDrive)) {
            [void]$found.Add($Text)
            return
        }
        if ($rooted -and ($hasSep -or $isDrive)) {
            # Do not treat an http(s) URL as a local path
            if ($Text -match '^[A-Za-z][A-Za-z0-9+.-]*://') { return }
            [void]$found.Add($Text)
        }
    }

    function Walk-McpValue {
        param($Object, [string]$KeyHint)
        if ($null -eq $Object) { return }
        if ($Object -is [string]) {
            Add-IfLocalPath -Text $Object -KeyHint $KeyHint
            return
        }
        if ($Object -is [System.Collections.IDictionary]) {
            foreach ($k in $Object.Keys) {
                Walk-McpValue -Object $Object[$k] -KeyHint ([string]$k)
            }
            return
        }
        $isPs = $false
        if ($Object -is [psobject]) {
            if ($Object.PSObject.TypeNames -contains 'System.Management.Automation.PSCustomObject') {
                $isPs = $true
            }
        }
        if ($isPs) {
            foreach ($p in $Object.PSObject.Properties) {
                if ($p.MemberType -eq 'NoteProperty') {
                    Walk-McpValue -Object $p.Value -KeyHint $p.Name
                }
            }
            return
        }
        if ($Object -is [System.Collections.IEnumerable] -and $Object -isnot [string]) {
            foreach ($item in $Object) {
                Walk-McpValue -Object $item -KeyHint $KeyHint
            }
        }
    }

    Walk-McpValue -Object $Arguments -KeyHint $null
    return ,$found.ToArray()
}

function Test-AgentMcpFilesystemLikeTool {
    param([string]$ServerName, [string]$ToolName)
    if ([string]::Equals($ServerName, 'filesystem', [System.StringComparison]::OrdinalIgnoreCase)) {
        return $true
    }
    if ([string]::IsNullOrWhiteSpace($ToolName)) { return $false }
    $tn = $ToolName.ToLowerInvariant()
    $names = @(
        'read_file','write_file','edit_file','create_file','append_file',
        'list_directory','list_dir','create_directory','create_dir',
        'move_file','delete_file','get_file_info','search_files',
        'directory_tree','read_text_file','read_media_file','write_text_file'
    )
    return ($names -contains $tn)
}

function Assert-AgentMcpToolPathsAuthorized {
    param($Arguments, [string]$ServerName, [string]$ToolName)
    $paths = Get-AgentLocalPathsFromMcpArguments -Arguments $Arguments
    $paths = @($paths)
    if ($paths.Count -eq 0) {
        if (Test-AgentMcpFilesystemLikeTool -ServerName $ServerName -ToolName $ToolName) {
            $tn = ''
            if (-not [string]::IsNullOrWhiteSpace($ToolName)) { $tn = $ToolName.ToLowerInvariant() }
            $meta = @('list_allowed_directories')
            if ($meta -contains $tn) { return }
            throw ('Refused a filesystem MCP tool call that has no explicit local path: server={0} tool={1}' -f $ServerName, $ToolName)
        }
        return
    }
    foreach ($p in $paths) {
        $full = Resolve-AgentMaybeRelativePath -PathText $p -BaseDir $script:AgentRoot
        Assert-AgentPathAuthorized -PathText $full -Action ('mcp:{0}:{1}' -f $ServerName, $ToolName)
    }
}

function Start-AgentMcpProcess {
    param(
        [Parameter(Mandatory=$true)][string]$Command,
        [string[]]$ArgumentList,
        [string]$WorkingDirectory
    )
    if ([string]::IsNullOrWhiteSpace($Command)) {
        throw 'MCP server has no command configured'
    }
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $Command
    $psi.Arguments = (ConvertTo-AgentProcessArgumentString -ArgumentList @($ArgumentList))
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $noBom = Get-AgentUtf8
    $psi.StandardOutputEncoding = $noBom
    $psi.StandardErrorEncoding = $noBom
    if (-not [string]::IsNullOrWhiteSpace($WorkingDirectory) -and (Test-Path -LiteralPath $WorkingDirectory)) {
        $psi.WorkingDirectory = $WorkingDirectory
    }
    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi
    # Windows PowerShell 5.1 wraps Process.StandardInput in a StreamWriter that uses [Console]::InputEncoding.
    # If that encoding includes a UTF-8 BOM, touching BaseStream can write EF BB BF to the child stdin first and the handshake fails.
    $oldIn = [Console]::InputEncoding
    try {
        [Console]::InputEncoding = $noBom
        $started = $proc.Start()
        if (-not $started) {
            throw ('Could not start the MCP process: {0}' -f $Command)
        }
        # Take the stdin and stdout wrappers before restoring the console encoding, so a BOM is not written afterward.
        [void]$proc.StandardInput
        [void]$proc.StandardOutput
    } finally {
        [Console]::InputEncoding = $oldIn
    }
    return $proc
}

function New-AgentMcpSessionObject {
    param(
        [string]$Name,
        $Process,
        $ServerConfig
    )
    return [ordered]@{
        Name = $Name
        Process = $Process
        Stdin = $Process.StandardInput.BaseStream
        Stdout = $Process.StandardOutput.BaseStream
        NextId = 1
        Initialized = $false
        ServerInfo = $null
        Tools = @()
        ProtocolVersion = $null
        Config = $ServerConfig
        StartedAtUtc = (Get-AgentUtcNowString)
    }
}

function Stop-AgentMcpSession {
    param([string]$Name)
    Initialize-AgentMcpState
    if (-not $script:AgentMcpSessions.ContainsKey($Name)) { return }
    $sess = $script:AgentMcpSessions[$Name]
    $script:AgentMcpSessions.Remove($Name)
    $proc = Get-AgentProperty -Object $sess -Name 'Process' -Default $null
    if ($null -eq $proc) { return }
    try {
        if (-not $proc.HasExited) {
            $proc.Kill()
            [void]$proc.WaitForExit(3000)
        }
    } catch { }
    try { $proc.Dispose() } catch { }
}

function Stop-AgentMcpAll {
    Initialize-AgentMcpState
    $names = @($script:AgentMcpSessions.Keys)
    foreach ($n in $names) {
        Stop-AgentMcpSession -Name $n
    }
}

function Invoke-AgentMcpRpc {
    param(
        $Session,
        [string]$Method,
        $Params,
        [int]$TimeoutMs = 15000,
        [switch]$IsNotification
    )
    $proc = $Session.Process
    if ($null -eq $proc -or $proc.HasExited) {
        throw ('MCP process has exited: {0}' -f $Session.Name)
    }
    $msg = [ordered]@{
        jsonrpc = '2.0'
        method = $Method
    }
    if ($null -ne $Params) {
        $msg['params'] = $Params
    }
    $id = 0
    if (-not $IsNotification) {
        $id = [int]$Session.NextId
        $Session.NextId = $id + 1
        $msg['id'] = $id
    }
    Write-AgentMcpFrame -Stream $Session.Stdin -Object $msg
    if ($IsNotification) { return $null }

    $deadline = [System.Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        $remain = $TimeoutMs - [int]$deadline.ElapsedMilliseconds
        if ($remain -le 0) {
            throw ('MCP timed out waiting for a response: method={0} id={1}' -f $Method, $id)
        }
        $resp = Read-AgentMcpFrame -Stream $Session.Stdout -TimeoutMs $remain
        $respId = Get-AgentProperty -Object $resp -Name 'id' -Default $null
        if ($null -eq $respId) {
            # A notification or a server request. Self-test and this client ignore it.
            continue
        }
        if ([string]$respId -ne [string]$id) {
            continue
        }
        $err = Get-AgentProperty -Object $resp -Name 'error' -Default $null
        if ($null -ne $err) {
            $em = [string](Get-AgentProperty -Object $err -Name 'message' -Default 'MCP error')
            $ec = Get-AgentProperty -Object $err -Name 'code' -Default $null
            throw ('MCP error method={0} code={1} message={2}' -f $Method, $ec, $em)
        }
        return (Get-AgentProperty -Object $resp -Name 'result' -Default $null)
    }
}

function Initialize-AgentMcpHandshake {
    param($Session, [int]$TimeoutMs = 15000)
    $params = [ordered]@{
        protocolVersion = '2025-03-26'
        capabilities = [ordered]@{
            roots = [ordered]@{ listChanged = $false }
        }
        clientInfo = [ordered]@{
            name = 'TCortana'
            version = '1.0.0'
        }
    }
    $result = Invoke-AgentMcpRpc -Session $Session -Method 'initialize' -Params $params -TimeoutMs $TimeoutMs
    $Session.ProtocolVersion = [string](Get-AgentProperty -Object $result -Name 'protocolVersion' -Default '2025-03-26')
    $Session.ServerInfo = Get-AgentProperty -Object $result -Name 'serverInfo' -Default $null
    [void](Invoke-AgentMcpRpc -Session $Session -Method 'notifications/initialized' -Params ([ordered]@{}) -IsNotification)
    $Session.Initialized = $true
    return $result
}

function Get-AgentMcpTools {
    param($Session, [int]$TimeoutMs = 15000)
    $tools = New-Object System.Collections.Generic.List[object]
    $cursor = $null
    $guard = 0
    do {
        $guard++
        if ($guard -gt 20) { throw 'MCP tools/list returned too many pages' }
        $params = [ordered]@{}
        if (-not [string]::IsNullOrWhiteSpace([string]$cursor)) {
            $params['cursor'] = $cursor
        }
        $result = Invoke-AgentMcpRpc -Session $Session -Method 'tools/list' -Params $params -TimeoutMs $TimeoutMs
        $batch = @((Get-AgentProperty -Object $result -Name 'tools' -Default @()))
        foreach ($t in $batch) { [void]$tools.Add($t) }
        $cursor = Get-AgentProperty -Object $result -Name 'nextCursor' -Default $null
    } while (-not [string]::IsNullOrWhiteSpace([string]$cursor))
    $arr = $tools.ToArray()
    $Session.Tools = @($arr)
    return ,$arr
}

function Invoke-AgentMcpTool {
    param(
        $Session,
        [string]$ToolName,
        $Arguments,
        [int]$TimeoutMs = 20000
    )
    if ([string]::IsNullOrWhiteSpace($ToolName)) {
        throw 'tools/call requires a tool name'
    }
    Assert-AgentMcpToolPathsAuthorized -Arguments $Arguments -ServerName ([string]$Session.Name) -ToolName $ToolName
    $params = [ordered]@{
        name = $ToolName
        arguments = $Arguments
    }
    return (Invoke-AgentMcpRpc -Session $Session -Method 'tools/call' -Params $params -TimeoutMs $TimeoutMs)
}

function Start-AgentMcpSession {
    param(
        [string]$Name,
        [string]$Command,
        [string[]]$ArgumentList,
        [string]$WorkingDirectory,
        $ServerConfig,
        [int]$TimeoutMs = 15000
    )
    if (-not (Test-AgentMcpEnabled)) {
        throw (Get-AgentMcpRefusalMessage)
    }
    Initialize-AgentMcpState
    if ([string]::IsNullOrWhiteSpace($Name)) { throw 'MCP server requires a name' }
    if ($script:AgentMcpSessions.ContainsKey($Name)) {
        Stop-AgentMcpSession -Name $Name
    }
    $proc = $null
    try {
        $proc = Start-AgentMcpProcess -Command $Command -ArgumentList $ArgumentList -WorkingDirectory $WorkingDirectory
        $sess = New-AgentMcpSessionObject -Name $Name -Process $proc -ServerConfig $ServerConfig
        [void](Initialize-AgentMcpHandshake -Session $sess -TimeoutMs $TimeoutMs)
        $script:AgentMcpSessions[$Name] = $sess
        return $sess
    } catch {
        $detail = $_.Exception.Message
        if ($null -ne $proc) {
            try {
                if ($proc.HasExited) {
                    $errText = ''
                    try { $errText = $proc.StandardError.ReadToEnd() } catch { }
                    $detail = '{0} (process exited code={1} stderr={2})' -f $detail, $proc.ExitCode, $errText
                }
            } catch { }
            try { if (-not $proc.HasExited) { $proc.Kill() } } catch { }
            try { $proc.Dispose() } catch { }
        }
        throw $detail
    }
}

function Get-AgentMcpStatusView {
    Initialize-AgentMcpState
    $mcp = Get-AgentMcpConfig
    $running = New-Object System.Collections.Generic.List[object]
    foreach ($key in @($script:AgentMcpSessions.Keys)) {
        $sess = $script:AgentMcpSessions[$key]
        $proc = $sess.Process
        $alive = $false
        $pidVal = $null
        try {
            if ($null -ne $proc -and -not $proc.HasExited) {
                $alive = $true
                $pidVal = $proc.Id
            }
        } catch { }
        [void]$running.Add([ordered]@{
            name = $key
            alive = $alive
            pid = $pidVal
            initialized = [bool]$sess.Initialized
        })
    }
    $servers = New-Object System.Collections.Generic.List[object]
    foreach ($s in @($mcp.servers)) {
        [void]$servers.Add([ordered]@{
            name = [string](Get-AgentProperty -Object $s -Name 'name' -Default '')
            enabled = [bool](Get-AgentProperty -Object $s -Name 'enabled' -Default $false)
            command = [string](Get-AgentProperty -Object $s -Name 'command' -Default '')
        })
    }
    $msg = 'MCP is off. No server was started.'
    if ($mcp.enabled) {
        $msg = 'MCP is enabled in config, but Start does not launch a server by default. Use an explicit command.'
    }
    if ($running.Count -gt 0) {
        $msg = 'An MCP session already exists.'
    }
    return [ordered]@{
        enabled = [bool]$mcp.enabled
        running_count = $running.Count
        running = @($running.ToArray())
        servers = @($servers.ToArray())
        message = $msg
    }
}

function Invoke-AgentMcpStatusCommand {
    if (-not (Test-AgentMcpEnabled)) {
        return [ordered]@{
            enabled = $false
            running_count = 0
            running = @()
            servers = @()
            message = (Get-AgentMcpRefusalMessage)
        }
    }
    return (Get-AgentMcpStatusView)
}

function Invoke-AgentMcpListCommand {
    param([string]$Name)
    if (-not (Test-AgentMcpEnabled)) {
        throw (Get-AgentMcpRefusalMessage)
    }
    Initialize-AgentMcpState
    if ([string]::IsNullOrWhiteSpace($Name)) {
        throw 'McpList requires the name of a server that is already started (-Name). Configured servers are not started automatically.'
    }
    if (-not $script:AgentMcpSessions.ContainsKey($Name)) {
        throw ('MCP server is not started: {0}. Start it explicitly first. Start does not launch it on its own.' -f $Name)
    }
    $sess = $script:AgentMcpSessions[$Name]
    return (Get-AgentMcpTools -Session $sess)
}

