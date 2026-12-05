#Requires -Version 5.1
<#
.SYNOPSIS
  DeepSeek 官方文本 API 适配器（供 agent.ps1 点源加载）。
.DESCRIPTION
  密钥只从本程序目录 secrets\DEEPSEEK_API_KEY 或进程/用户环境变量 DEEPSEEK_API_KEY 读取，
  禁止写入日志、状态输出或报告。仅在配置已启用、用户已允许计费调用、当前处于空闲窗口、
  且模型为 deepseek-flash 时才发出 HTTP。不发送文档/日志/笔记/图片正文（当月本地保留）。
  本模块被点源时不自动发请求。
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
    # 仅在即将发起真实请求的受控路径中使用；禁止写入日志或返回给调用方。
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

    if (-not $enabled) { [void]$reasons.Add('配置 model.enabled=false') }
    if (-not $keyPresent) { [void]$reasons.Add('未找到密钥文件或环境变量 DEEPSEEK_API_KEY') }
    if (-not $allowPaid) { [void]$reasons.Add('配置 allow_paid=false，未批准计费调用') }
    if (-not $inWindow) { [void]$reasons.Add('当前不在允许的 DeepSeek 调用窗口（以 config schedule.deepseek_call_windows 为准）') }
    if ($flash -ne 'deepseek-flash') { [void]$reasons.Add('空闲窗口只允许 deepseek-flash') }
    $useOk = Test-DeepSeekUseAllowed -Use $Use
    if (-not $useOk) { [void]$reasons.Add(('用途 {0} 不被允许' -f $Use)) }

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
        note               = 'would_send_request 只说明门槛，不等于已经连通。密钥不会出现在状态里。'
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
    if ([string]::IsNullOrWhiteSpace($key)) { throw '密钥不可用。' }
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($BodyJson)
    $timeoutMs = [Math]::Max(1000, $TimeoutSeconds * 1000)
    $timeoutMsg = ('DeepSeek 调用超时（{0}秒），已中止，没有继续挂起。' -f $TimeoutSeconds)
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
        return [ordered]@{ ok = $false; sent = $false; connected = $false; status = 'invalid'; message = 'Complete 只接受已准备好的文本，不会自行打开本机文件。' }
    }
    if ($Use -eq 'state_decision' -or $Use -eq 'permission' -or $Use -eq 'life_or_death') {
        throw '禁止把生死、权限或状态机判定交给模型。'
    }
    $gate = Get-DeepSeekGate -Use $Use -LocalTime $LocalTime
    if (-not $gate.would_send_request) {
        return [ordered]@{
            ok        = $false
            sent      = $false
            connected = $false
            status    = $gate.status
            message   = ('未发送请求：{0}' -f ($gate.reasons -join '；'))
        }
    }
    $body = New-DeepSeekChatBody -Model $gate.model -SystemPrompt $SystemPrompt -Text $Text
    if ($body -match 'image_url') {
        return [ordered]@{ ok = $false; sent = $false; connected = $false; status = 'refused'; message = '文本请求不得夹带图片。' }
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
        message   = $(if ($content) { Protect-DeepSeekText -Text $content } else { '已收到响应。' })
        raw_safe  = $safeRaw
    }
}

function Invoke-AgentDeepSeekRecapIfAllowed {
    param($Report)
    $gate = Get-DeepSeekGate -Use 'recap_writing'
    if (-not $gate.would_send_request) {
        return [ordered]@{ attempted = $false; sent = $false; status = $gate.status; message = ('未调用 DeepSeek：{0}' -f ($gate.reasons -join '；')) }
    }
    $draft = $null
    if ($null -ne $Report) {
        $draft = [string](Get-AgentProperty -Object $Report -Name 'message' -Default $null)
        if ([string]::IsNullOrWhiteSpace($draft)) {
            $draft = [string](Get-AgentProperty -Object $Report -Name 'summary' -Default $null)
        }
    }
    if ([string]::IsNullOrWhiteSpace($draft)) {
        return [ordered]@{ attempted = $false; sent = $false; status = 'no_text'; message = '没有可提交的本地复盘文本，未调用。' }
    }
    # 当月正文不得离机：只提交已经生成的短复盘草稿，不附加文档或日志全文。
    if ($draft.Length -gt 800) { $draft = $draft.Substring(0, 800) }
    $sys = '你是本地复盘助手。只用 Flash。润色并压缩这段已经在本地生成的观察摘要，不要做权限或生死判定，不要索要文件。输出不超过 240 字。'
    $r = Invoke-DeepSeekComplete -Text $draft -SystemPrompt $sys -Use 'recap_writing'
    return $r
}

function Show-AgentDeepSeekStatus {
    $gate = Get-DeepSeekGate
    Write-Host 'DeepSeek 适配器状态（不会打印密钥）'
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

