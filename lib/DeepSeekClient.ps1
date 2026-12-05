#Requires -Version 5.1
<#
.SYNOPSIS
  DeepSeek official text API adapter (dot-sourced by agent.ps1).
.DESCRIPTION
  The key is read only from secrets\DEEPSEEK_API_KEY in this program directory, or from the process or user environment variable DEEPSEEK_API_KEY.
  It must not be written to logs, status output, or reports. HTTP is sent only when config is enabled, the user has allowed paid calls, the current time is inside an idle window,
  and the model is deepseek-flash. Document, journal, note, and image body text is not sent (kept on this machine for the current month).
  Dot-sourcing this module does not send a request.
#>

function Get-DeepSeekUtf8 {
    param([switch]$Bom)
    if ($Bom) { return New-Object System.Text.UTF8Encoding $true }
    return New-Object System.Text.UTF8Encoding $false
}

function Get-DeepSeekSecretsFilePath {
    $root = $script:AgentRoot
    if ([string]::IsNullOrWhiteSpace($root)) { $root = $PSScriptRoot }
    if ([string]::IsNullOrWhiteSpace($root)) { $root = (Get-Location).Path }
    return (Join-Path $root 'secrets\DEEPSEEK_API_KEY')
}

function Get-DeepSeekKeyValue {
    # Used only on the controlled path that is about to send a real request. Must not be written to logs or returned to the caller.
    $path = Get-DeepSeekSecretsFilePath
    if (Test-Path -LiteralPath $path) {
        $text = [System.IO.File]::ReadAllText($path, (Get-DeepSeekUtf8)).Trim()
        if (-not [string]::IsNullOrWhiteSpace($text)) { return $text }
    }
    foreach ($scope in @('Process', 'User', 'Machine')) {
        $v = [Environment]::GetEnvironmentVariable('DEEPSEEK_API_KEY', $scope)
        if (-not [string]::IsNullOrWhiteSpace($v)) { return $v }
    }
    return $null
}

function Test-DeepSeekKeyPresent {
    $v = $null
    try {
        $v = Get-DeepSeekKeyValue
        if ([string]::IsNullOrWhiteSpace($v)) { return $false }
        return $true
    } finally {
        $v = $null
    }
}

function Protect-DeepSeekText {
    param([AllowNull()][string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return '' }
    $s = $Text
    $s = [regex]::Replace($s, '(?i)Bearer\s+[A-Za-z0-9\-_\.=]+', 'Bearer [redacted]')
    $s = [regex]::Replace($s, '(?i)DEEPSEEK_API_KEY\s*[=:]\s*\S+', 'DEEPSEEK_API_KEY=[redacted]')
    $s = [regex]::Replace($s, '(?i)sk-[A-Za-z0-9]{8,}', '[redacted]')
    $s = [regex]::Replace($s, '(?i)Authorization:\s*[^\r\n]+', 'Authorization: [redacted]')
    return $s
}

function Get-DeepSeekModelObject {
    $cfg = $script:AgentConfig
    $m = Get-AgentProperty -Object $cfg -Name 'model' -Default $null
    return $m
}

function Get-DeepSeekApprovedUses {
    $m = Get-DeepSeekModelObject
    $uses = Get-AgentProperty -Object $m -Name 'approved_uses' -Default $null
    if ($null -eq $uses) { return @('recap_writing', 'extracted_text_analysis') }
    return @($uses)
}

function Test-DeepSeekUseAllowed {
    param([string]$Use)
    if ([string]::IsNullOrWhiteSpace($Use)) { return $true }
    if ($Use -eq 'state_decision' -or $Use -eq 'permission' -or $Use -eq 'life_or_death') { return $false }
    foreach ($a in (Get-DeepSeekApprovedUses)) {
        if ([string]::Equals([string]$a, $Use, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    return $false
}

function Get-DeepSeekGate {
    param([string]$Use, $LocalTime)
    $reasons = New-Object System.Collections.Generic.List[string]
    $modelObj = Get-DeepSeekModelObject
    $enabled = [bool](Get-AgentProperty -Object $modelObj -Name 'enabled' -Default $false)
    $allowPaid = [bool](Get-AgentProperty -Object $modelObj -Name 'allow_paid' -Default $false)
    $imageOn = [bool](Get-AgentProperty -Object $modelObj -Name 'image_api_enabled' -Default $false)
    $keyPresent = Test-DeepSeekKeyPresent
    $inWindow = $false
    if (Get-Command -Name Test-AgentInDeepSeekCallWindow -ErrorAction SilentlyContinue) {
        $inWindow = [bool](Test-AgentInDeepSeekCallWindow -LocalTime $LocalTime)
    }
    $flash = 'deepseek-flash'
    if (Get-Command -Name Get-AgentDeepSeekIdleWindowModel -ErrorAction SilentlyContinue) {
        $flash = [string](Get-AgentDeepSeekIdleWindowModel)
    }
    if ($flash -match '(?i)pro') { $flash = 'deepseek-flash' }

    if (-not $enabled) { [void]$reasons.Add('Config has model.enabled=false') }
    if (-not $keyPresent) { [void]$reasons.Add('API key file or environment variable DEEPSEEK_API_KEY was not found') }
    if (-not $allowPaid) { [void]$reasons.Add('Config has allow_paid=false. Paid calls are not approved.') }
    if (-not $inWindow) { [void]$reasons.Add('Not inside an allowed DeepSeek call window (schedule.deepseek_call_windows in config).') }
    if ($flash -ne 'deepseek-flash') { [void]$reasons.Add('The idle window allows deepseek-flash only') }
    $useOk = Test-DeepSeekUseAllowed -Use $Use
    if (-not $useOk) { [void]$reasons.Add(('Use {0} is not allowed' -f $Use)) }

    $canSend = $enabled -and $keyPresent -and $allowPaid -and $inWindow -and $useOk -and ($flash -eq 'deepseek-flash')
    $status = [string](Get-AgentProperty -Object $modelObj -Name 'status' -Default 'pending')
    if (-not $enabled) { $status = 'disabled' }
    elseif ($canSend) { $status = 'ready' }
    elseif ($keyPresent) { $status = 'enabled_waiting_window' }
    else { $status = 'pending' }

    $endpoint = [string](Get-AgentProperty -Object $modelObj -Name 'endpoint' -Default 'https://api.deepseek.com/chat/completions')
    if ([string]::IsNullOrWhiteSpace($endpoint)) { $endpoint = 'https://api.deepseek.com/chat/completions' }

    return [ordered]@{
        provider           = 'deepseek'
        key_present        = $keyPresent
        key_source         = $(if ($keyPresent) { 'present' } else { 'none' })
        enabled            = $enabled
        allow_paid         = $allowPaid
        in_call_window     = $inWindow
        status             = $status
        would_send_request = $canSend
        connected          = $false
        image_api_enabled  = $imageOn
        endpoint           = $endpoint
        model              = $flash
        reasons            = @($reasons.ToArray())
        note               = 'would_send_request only describes the gate. It does not mean a connection was made. The key never appears in status.'
    }
}

function New-DeepSeekChatBody {
    param([string]$Model, [string]$SystemPrompt, [string]$Text)
    function Escape-Json([string]$s) {
        if ($null -eq $s) { return '' }
        $s = $s.Replace('\', '\\').Replace('"', '\"').Replace("`r", '\r').Replace("`n", '\n').Replace("`t", '\t')
        return $s
    }
    $msgs = New-Object System.Collections.Generic.List[string]
    if (-not [string]::IsNullOrWhiteSpace($SystemPrompt)) {
        [void]$msgs.Add(('{{"role":"system","content":"{0}"}}' -f (Escape-Json $SystemPrompt)))
    }
    [void]$msgs.Add(('{{"role":"user","content":"{0}"}}' -f (Escape-Json $Text)))
    return ('{{"model":"{0}","messages":[{1}],"stream":false}}' -f (Escape-Json $Model), ($msgs -join ','))
}

function Invoke-DeepSeekHttpPost {
    param([string]$Endpoint, [string]$BodyJson, [int]$TimeoutSeconds = 60)
    $key = Get-DeepSeekKeyValue
    if ([string]::IsNullOrWhiteSpace($key)) { throw 'API key is unavailable.' }
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($BodyJson)
    $timeoutMs = [Math]::Max(1000, $TimeoutSeconds * 1000)
    $timeoutMsg = ('DeepSeek call timed out ({0} seconds) and was aborted. It was not left hanging.' -f $TimeoutSeconds)
    $req = [System.Net.HttpWebRequest]::Create($Endpoint)
    $req.Method = 'POST'
    $req.ContentType = 'application/json; charset=utf-8'
    $req.Accept = 'application/json'
    $req.Timeout = $timeoutMs
    $req.ReadWriteTimeout = $timeoutMs
    $req.KeepAlive = $false
    $req.AutomaticDecompression = [System.Net.DecompressionMethods]::GZip -bor [System.Net.DecompressionMethods]::Deflate
    [void]$req.Headers.Add('Authorization', ('Bearer {0}' -f $key))
    $key = $null
    $req.ContentLength = $bytes.Length
    $stream = $null
    $resp = $null
    $reader = $null
    $sw = [Diagnostics.Stopwatch]::StartNew()
    try {
        $ar1 = $req.BeginGetRequestStream($null, $null)
        $left = $timeoutMs - [int]$sw.ElapsedMilliseconds
        if ($left -le 0 -or -not $ar1.AsyncWaitHandle.WaitOne($left, $false)) {
            try { $req.Abort() } catch { }
            throw $timeoutMsg
        }
        $stream = $req.EndGetRequestStream($ar1)
        $stream.Write($bytes, 0, $bytes.Length)
        $stream.Close()
        $stream = $null
        $ar2 = $req.BeginGetResponse($null, $null)
        $left = $timeoutMs - [int]$sw.ElapsedMilliseconds
        if ($left -le 0 -or -not $ar2.AsyncWaitHandle.WaitOne($left, $false)) {
            try { $req.Abort() } catch { }
            throw $timeoutMsg
        }
        $resp = $req.EndGetResponse($ar2)
        $reader = New-Object System.IO.StreamReader($resp.GetResponseStream(), (Get-DeepSeekUtf8))
        $raw = $reader.ReadToEnd()
        return $raw
    } catch [System.Net.WebException] {
        $ex = $_.Exception
        if ($ex.Status -eq [System.Net.WebExceptionStatus]::Timeout -or $ex.Status -eq [System.Net.WebExceptionStatus]::RequestCanceled) {
            throw $timeoutMsg
        }
        $detail = $ex.Message
        if ($null -ne $ex.Response) {
            try {
                $errReader = New-Object System.IO.StreamReader($ex.Response.GetResponseStream(), (Get-DeepSeekUtf8))
                $detail = $errReader.ReadToEnd()
                $errReader.Close()
            } catch { }
        }
        throw (Protect-DeepSeekText -Text $detail)
    } catch {
        if ($_.Exception.Message -eq $timeoutMsg) { throw }
        throw (Protect-DeepSeekText -Text $_.Exception.Message)
    } finally {
        if ($null -ne $reader) { $reader.Close() }
        if ($null -ne $resp) { $resp.Close() }
        if ($null -ne $stream) { $stream.Close() }
        $key = $null
    }
}

function Invoke-DeepSeekComplete {
    param([string]$Text, [string]$SystemPrompt, [string]$Use, $LocalTime)
    if ([string]::IsNullOrWhiteSpace($Text)) {
        return [ordered]@{ ok = $false; sent = $false; connected = $false; status = 'invalid'; message = 'Complete accepts only text that is already prepared. It will not open local files on its own.' }
    }
    if ($Use -eq 'state_decision' -or $Use -eq 'permission' -or $Use -eq 'life_or_death') {
        throw 'Life-or-death, permission, and state-machine decisions must not be handed to the model.'
    }
    $gate = Get-DeepSeekGate -Use $Use -LocalTime $LocalTime
    if (-not $gate.would_send_request) {
        return [ordered]@{
            ok        = $false
            sent      = $false
            connected = $false
            status    = $gate.status
            message   = ('Request not sent: {0}' -f ($gate.reasons -join '; '))
        }
    }
    $body = New-DeepSeekChatBody -Model $gate.model -SystemPrompt $SystemPrompt -Text $Text
    if ($body -match 'image_url') {
        return [ordered]@{ ok = $false; sent = $false; connected = $false; status = 'refused'; message = 'A text request must not include images.' }
    }
    $raw = Invoke-DeepSeekHttpPost -Endpoint $gate.endpoint -BodyJson $body
    $safeRaw = Protect-DeepSeekText -Text $raw
    $content = $null
    try {
        $obj = ConvertFrom-Json -InputObject $raw
        $content = [string]$obj.choices[0].message.content
    } catch {
        $content = $null
    }
    if (-not [string]::IsNullOrWhiteSpace($content) -and $content.Length -gt 240) {
        $content = $content.Substring(0, 240)
    }
    return [ordered]@{
        ok        = $true
        sent      = $true
        connected = $true
        status    = 'ok'
        model     = $gate.model
        message   = $(if ($content) { Protect-DeepSeekText -Text $content } else { 'Response received.' })
        raw_safe  = $safeRaw
    }
}

function Invoke-AgentDeepSeekRecapIfAllowed {
    param($Report)
    $gate = Get-DeepSeekGate -Use 'recap_writing'
    if (-not $gate.would_send_request) {
        return [ordered]@{ attempted = $false; sent = $false; status = $gate.status; message = ('DeepSeek was not called: {0}' -f ($gate.reasons -join '; ')) }
    }
    $draft = $null
    if ($null -ne $Report) {
        $draft = [string](Get-AgentProperty -Object $Report -Name 'message' -Default $null)
        if ([string]::IsNullOrWhiteSpace($draft)) {
            $draft = [string](Get-AgentProperty -Object $Report -Name 'summary' -Default $null)
        }
    }
    if ([string]::IsNullOrWhiteSpace($draft)) {
        return [ordered]@{ attempted = $false; sent = $false; status = 'no_text'; message = 'There is no local recap text to submit. DeepSeek was not called.' }
    }
    # Body text for the current month must not leave the machine. Submit only the short recap draft already generated locally. Do not attach full document or journal text.
    if ($draft.Length -gt 800) { $draft = $draft.Substring(0, 800) }
    $sys = 'You are a local recap assistant. Use Flash only. Polish and compress this observation summary that was already generated locally. Do not make permission or life-or-death judgments, and do not ask for files. Do not exceed 240 characters.'
    $r = Invoke-DeepSeekComplete -Text $draft -SystemPrompt $sys -Use 'recap_writing'
    return $r
}

function Show-AgentDeepSeekStatus {
    $gate = Get-DeepSeekGate
    Write-Host 'DeepSeek adapter status (the key is not printed)'
    Write-Host ('  enabled            : {0}' -f $gate.enabled)
    Write-Host ('  allow_paid         : {0}' -f $gate.allow_paid)
    Write-Host ('  key_present        : {0}' -f $gate.key_present)
    Write-Host ('  in_call_window     : {0}' -f $gate.in_call_window)
    Write-Host ('  model              : {0}' -f $gate.model)
    Write-Host ('  would_send_request : {0}' -f $gate.would_send_request)
    Write-Host ('  status             : {0}' -f $gate.status)
    foreach ($r in @($gate.reasons)) {
        Write-Host ('  - {0}' -f $r)
    }
}

