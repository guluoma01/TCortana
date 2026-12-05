#Requires -Version 5.1
# Local mock MCP server, used only by SelfTest. Speaks Content-Length frames on stdin/stdout.
# Does not access the network, does not start a browser, and does not scan a real journal.
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$WarningPreference = 'SilentlyContinue'
$VerbosePreference = 'SilentlyContinue'

$script:MockLogPath = $env:LOCAL_AGENT_MCP_MOCK_LOG
$script:CallLogPath = $env:LOCAL_AGENT_MCP_MOCK_CALL_LOG

function Write-MockLog {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($script:MockLogPath)) { return }
    $line = $Text + [Environment]::NewLine
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($line)
    $fs = [System.IO.File]::Open($script:MockLogPath, [System.IO.FileMode]::Append, [System.IO.FileAccess]::Write, [System.IO.FileShare]::ReadWrite)
    try { $fs.Write($bytes, 0, $bytes.Length) } finally { $fs.Dispose() }
}

function Write-CallLog {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($script:CallLogPath)) { return }
    $line = $Text + [Environment]::NewLine
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($line)
    $fs = [System.IO.File]::Open($script:CallLogPath, [System.IO.FileMode]::Append, [System.IO.FileAccess]::Write, [System.IO.FileShare]::ReadWrite)
    try { $fs.Write($bytes, 0, $bytes.Length) } finally { $fs.Dispose() }
}

function Escape-MockJsonString {
    param([AllowNull()][string]$Text)
    if ($null -eq $Text) { return '' }
    $sb = New-Object System.Text.StringBuilder
    foreach ($ch in $Text.ToCharArray()) {
        $code = [int]$ch
        switch ($ch) {
            '"' { [void]$sb.Append('\"') }
            '\' { [void]$sb.Append('\\') }
            "`n" { [void]$sb.Append('\n') }
            "`r" { [void]$sb.Append('\r') }
            "`t" { [void]$sb.Append('\t') }
            default {
                if ($code -lt 0x20) { [void]$sb.AppendFormat('\u{0:x4}', $code) }
                else { [void]$sb.Append($ch) }
            }
        }
    }
    return $sb.ToString()
}

function Read-MockBytes {
    param($Stream, [int]$Count)
    $buf = New-Object byte[] $Count
    $offset = 0
    while ($offset -lt $Count) {
        $n = $Stream.Read($buf, $offset, ($Count - $offset))
        if ($n -le 0) { return $null }
        $offset += $n
    }
    return $buf
}

function Read-MockFrame {
    param($Stream)
    $header = New-Object System.Collections.Generic.List[byte]
    $state = 0
    while ($true) {
        $one = New-Object byte[] 1
        $n = $Stream.Read($one, 0, 1)
        if ($n -le 0) { return $null }
        [void]$header.Add($one[0])
        if ($state -eq 0 -and $one[0] -eq 13) { $state = 1 }
        elseif ($state -eq 1 -and $one[0] -eq 10) { $state = 2 }
        elseif ($state -eq 2 -and $one[0] -eq 13) { $state = 3 }
        elseif ($state -eq 3 -and $one[0] -eq 10) { break }
        elseif ($one[0] -eq 13) { $state = 1 }
        else { $state = 0 }
        if ($header.Count -gt 65536) { throw 'header too long' }
    }
    $headerText = [System.Text.Encoding]::ASCII.GetString($header.ToArray())
    $len = -1
    foreach ($line in $headerText.Split([string[]]@("`r`n"), [System.StringSplitOptions]::None)) {
        if ($line -match '(?i)^Content-Length:\s*(\d+)\s*$') {
            $len = [int]$Matches[1]
        }
    }
    if ($len -lt 0) { throw 'missing Content-Length' }
    $body = Read-MockBytes -Stream $Stream -Count $len
    if ($null -eq $body) { return $null }
    return [System.Text.Encoding]::UTF8.GetString($body)
}

function Write-MockFrame {
    param($Stream, [string]$Json)
    $body = [System.Text.Encoding]::UTF8.GetBytes($Json)
    $header = 'Content-Length: ' + $body.Length + "`r`n`r`n"
    $hb = [System.Text.Encoding]::ASCII.GetBytes($header)
    $Stream.Write($hb, 0, $hb.Length)
    $Stream.Write($body, 0, $body.Length)
    $Stream.Flush()
}

function Get-MockProp {
    param($Object, [string]$Name, $Default = $null)
    if ($null -eq $Object) { return $Default }
    if ($Object -is [System.Collections.IDictionary]) {
        if ($Object.Contains($Name)) { return $Object[$Name] }
        return $Default
    }
    $p = $Object.PSObject.Properties[$Name]
    if ($null -eq $p) { return $Default }
    return $p.Value
}

function Convert-MockValueToText {
    param($Value)
    if ($null -eq $Value) { return '' }
    if ($Value -is [string]) { return $Value }
    try { return ($Value | ConvertTo-Json -Compress) } catch { return [string]$Value }
}

$stdin = [Console]::OpenStandardInput()
$stdout = [Console]::OpenStandardOutput()
Write-MockLog 'mock-start'

try {
    while ($true) {
        $raw = Read-MockFrame -Stream $stdin
        if ($null -eq $raw) { break }
        Write-MockLog ('recv ' + $raw)
        $msg = ConvertFrom-Json -InputObject $raw
        $method = [string](Get-MockProp -Object $msg -Name 'method' -Default '')
        $id = Get-MockProp -Object $msg -Name 'id' -Default $null
        $params = Get-MockProp -Object $msg -Name 'params' -Default $null

        if ($method -eq 'notifications/initialized' -or $method.StartsWith('notifications/')) {
            continue
        }

        if ($null -eq $id) { continue }

        $resultJson = $null
        $errorJson = $null

        if ($method -eq 'initialize') {
            $pv = [string](Get-MockProp -Object $params -Name 'protocolVersion' -Default '2025-03-26')
            $resultJson = '{"protocolVersion":"' + (Escape-MockJsonString $pv) + '","capabilities":{"tools":{}},"serverInfo":{"name":"TCortana-mcp-mock","version":"1.0.0"}}'
        }
        elseif ($method -eq 'tools/list' -or $method -eq 'tools/list/page') {
            $resultJson = '{"tools":[{"name":"echo","description":"Echo text for selftest","inputSchema":{"type":"object","properties":{"text":{"type":"string"}},"required":["text"]}},{"name":"read_file","description":"Mock read_file; records the call, does not scan a real journal","inputSchema":{"type":"object","properties":{"path":{"type":"string"}},"required":["path"]}}]}'
        }
        elseif ($method -eq 'tools/call') {
            $toolName = [string](Get-MockProp -Object $params -Name 'name' -Default '')
            $argsObj = Get-MockProp -Object $params -Name 'arguments' -Default $null
            Write-CallLog ($toolName + ' ' + (Convert-MockValueToText $argsObj))
            if ($toolName -eq 'echo') {
                $text = [string](Get-MockProp -Object $argsObj -Name 'text' -Default '')
                $resultJson = '{"content":[{"type":"text","text":"' + (Escape-MockJsonString $text) + '"}],"isError":false}'
            }
            elseif ($toolName -eq 'read_file') {
                $path = [string](Get-MockProp -Object $argsObj -Name 'path' -Default '')
                $body = 'mock-read:' + $path
                $resultJson = '{"content":[{"type":"text","text":"' + (Escape-MockJsonString $body) + '"}],"isError":false}'
            }
            else {
                $errorJson = '{"code":-32601,"message":"Unknown tool: ' + (Escape-MockJsonString $toolName) + '"}'
            }
        }
        elseif ($method -eq 'ping') {
            $resultJson = '{}'
        }
        else {
            $errorJson = '{"code":-32601,"message":"Method not found: ' + (Escape-MockJsonString $method) + '"}'
        }

        $idJson = $null
        if ($id -is [int] -or $id -is [long] -or $id -is [decimal] -or $id -is [double]) {
            $idJson = $id.ToString([System.Globalization.CultureInfo]::InvariantCulture)
        } else {
            $idJson = '"' + (Escape-MockJsonString ([string]$id)) + '"'
        }
        if ($null -ne $errorJson) {
            $out = '{"jsonrpc":"2.0","id":' + $idJson + ',"error":' + $errorJson + '}'
        } else {
            $out = '{"jsonrpc":"2.0","id":' + $idJson + ',"result":' + $resultJson + '}'
        }
        Write-MockLog ('send ' + $out)
        Write-MockFrame -Stream $stdout -Json $out
    }
} catch {
    Write-MockLog ('error ' + $_.Exception.Message)
    exit 1
}
