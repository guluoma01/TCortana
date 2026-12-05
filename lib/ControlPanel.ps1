#Requires -Version 5.1
# 按需四按钮窗口：只在点击时工作，关闭窗口即退出。不启动 Watch，不注册计划任务。

function Start-AgentControlPanel {
    $agent = Join-Path $script:AgentRoot 'agent.ps1'
    if (-not (Test-Path -LiteralPath $agent)) { throw ('找不到入口：{0}' -f $agent) }
    $arg = '-NoProfile -STA -ExecutionPolicy AllSigned -WindowStyle Hidden -File "{0}" -Command Panel' -f $agent
    Start-Process -FilePath 'powershell.exe' -ArgumentList $arg -WorkingDirectory $script:AgentRoot -WindowStyle Hidden | Out-Null
}

function Get-AgentControlPanelStateName {
    try {
        $view = Get-AgentStatusView
        return [string](Get-AgentProperty -Object $view -Name 'state' -Default '')
    } catch {
        return ''
    }
}

function Test-AgentControlPanelDeepSeekWindowOrPrompt {
    param(
        [string]$Title,
        [string]$ActionName
    )
    $inWindow = $false
    if (Get-Command -Name Test-AgentInDeepSeekCallWindow -ErrorAction SilentlyContinue) {
        $inWindow = [bool](Test-AgentInDeepSeekCallWindow)
    }
    if ($inWindow) { return $true }
    $msg = "现在不在 DeepSeek 可用时段，无法{0}。`r`n`r`n可用时段以本机 config.json 中 schedule.deepseek_call_windows 为准（时区见 schedule.timezone）。`r`n请在配置的时段再点击这个按钮。不会改用本地拼凑内容代替。" -f $ActionName
    [void][System.Windows.Forms.MessageBox]::Show(
        $msg,
        $Title,
        [System.Windows.Forms.MessageBoxButtons]::OK,
        [System.Windows.Forms.MessageBoxIcon]::Information
    )
    return $false
}

function Invoke-AgentControlPanelCoreMemoryUpdate {
    $title = '更新个人长期记忆'
    if (-not (Test-AgentControlPanelDeepSeekWindowOrPrompt -Title $title -ActionName '更新个人长期记忆')) {
        return
    }
    $result = $null
    if (Get-Command -Name Invoke-AgentLocked -ErrorAction SilentlyContinue) {
        $result = Invoke-AgentLocked -Script { Invoke-AgentCoreMemoryDailyUpdate }
    } else {
        $result = Invoke-AgentCoreMemoryDailyUpdate
    }
    $reason = [string](Get-AgentProperty -Object $result -Name 'reason' -Default '')
    $ok = [bool](Get-AgentProperty -Object $result -Name 'ok' -Default $false)
    $skipped = [bool](Get-AgentProperty -Object $result -Name 'skipped' -Default $false)
    $appended = 0
    try { $appended = [int](Get-AgentProperty -Object $result -Name 'appended' -Default 0) } catch { $appended = 0 }
    $path = ''
    if (Get-Command -Name Get-AgentCoreMemoryPath -ErrorAction SilentlyContinue) {
        try { $path = [string](Get-AgentCoreMemoryPath) } catch { $path = '' }
    }
    $msg = $null
    $icon = [System.Windows.Forms.MessageBoxIcon]::Information
    switch ($reason) {
        'updated' { $msg = ('已根据日记中的新内容更新个人长期记忆。本次追加 {0} 条。' -f $appended) }
        'already-updated' { $msg = '今天已经更新过个人长期记忆，未重复调用 DeepSeek。' }
        'outside-window' {
            $null = Test-AgentControlPanelDeepSeekWindowOrPrompt -Title $title -ActionName '更新个人长期记忆'
            return
        }
        'no-extract' { $msg = '今天的日记里没有可写入长期记忆的新内容，未改写长文。' }
        'no-consent' { $msg = '日记内容未经允许发送给接口，本次没有更新长期记忆。'; $icon = [System.Windows.Forms.MessageBoxIcon]::Warning }
        'seed-pending' { $msg = '个人长期记忆尚未完成初次写入，本次没有更新。'; $icon = [System.Windows.Forms.MessageBoxIcon]::Warning }
        'no-date' { $msg = '无法确定今天的日期，没有更新。'; $icon = [System.Windows.Forms.MessageBoxIcon]::Warning }
        'deepseek-failed' {
            $detail = [string](Get-AgentProperty -Object $result -Name 'message' -Default '')
            $msg = '调用 DeepSeek 失败，没有用本地拼凑内容代替。'
            if (-not [string]::IsNullOrWhiteSpace($detail)) { $msg = $msg + "`r`n`r`n" + $detail }
            $icon = [System.Windows.Forms.MessageBoxIcon]::Error
        }
        'parse-failed' { $msg = 'DeepSeek 返回的内容无法解析，本次没有改写长文。'; $icon = [System.Windows.Forms.MessageBoxIcon]::Error }
        'error' { $msg = '更新个人长期记忆时出错，本次没有改写长文。'; $icon = [System.Windows.Forms.MessageBoxIcon]::Error }
        default {
            if ($ok -and $skipped) { $msg = ('本次没有更新长期记忆（{0}）。' -f $reason) }
            elseif ($ok) { $msg = '个人长期记忆处理完成。' }
            else { $msg = ('更新个人长期记忆失败（{0}）。' -f $reason); $icon = [System.Windows.Forms.MessageBoxIcon]::Error }
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($path)) {
        $msg = $msg + "`r`n`r`n" + ('长文路径：{0}' -f $path)
    }
    [void][System.Windows.Forms.MessageBox]::Show($msg, $title, [System.Windows.Forms.MessageBoxButtons]::OK, $icon)
}

function Invoke-AgentControlPanelWorldMemoryUpdate {
    $title = '更新世界观'
    if (-not (Test-AgentControlPanelDeepSeekWindowOrPrompt -Title $title -ActionName '更新世界观长文')) {
        return
    }
    $result = $null
    if (Get-Command -Name Invoke-AgentLocked -ErrorAction SilentlyContinue) {
        $result = Invoke-AgentLocked -Script { Invoke-AgentWorldMemoryDailyUpdate }
    } else {
        $result = Invoke-AgentWorldMemoryDailyUpdate
    }
    $reason = [string](Get-AgentProperty -Object $result -Name 'reason' -Default '')
    $ok = [bool](Get-AgentProperty -Object $result -Name 'ok' -Default $false)
    $skipped = [bool](Get-AgentProperty -Object $result -Name 'skipped' -Default $false)
    $appended = 0
    try { $appended = [int](Get-AgentProperty -Object $result -Name 'appended' -Default 0) } catch { $appended = 0 }
    $path = ''
    $src = ''
    if (Get-Command -Name Get-AgentWorldMemoryPath -ErrorAction SilentlyContinue) {
        try { $path = [string](Get-AgentWorldMemoryPath) } catch { $path = '' }
    }
    if (Get-Command -Name Get-AgentCanonDirectory -ErrorAction SilentlyContinue) {
        try { $src = [string](Get-AgentCanonDirectory) } catch { $src = '' }
    }
    $msg = $null
    $icon = [System.Windows.Forms.MessageBoxIcon]::Information
    switch ($reason) {
        'updated' { $msg = ('已读取 sources 文件夹并更新世界观长文。本次追加 {0} 条。' -f $appended) }
        'already-updated' { $msg = '今天已经更新过世界观长文，未重复调用 DeepSeek。' }
        'outside-window' {
            $null = Test-AgentControlPanelDeepSeekWindowOrPrompt -Title $title -ActionName '更新世界观长文'
            return
        }
        'no-materials' { $msg = 'sources 文件夹里没有可读取的材料，本次没有更新世界观长文。' }
        'seed-pending' { $msg = '世界观长文尚未完成初次写入，本次没有更新。'; $icon = [System.Windows.Forms.MessageBoxIcon]::Warning }
        'no-date' { $msg = '无法确定今天的日期，没有更新。'; $icon = [System.Windows.Forms.MessageBoxIcon]::Warning }
        'deepseek-failed' {
            $detail = [string](Get-AgentProperty -Object $result -Name 'message' -Default '')
            $msg = '调用 DeepSeek 失败，没有用本地拼凑内容代替。'
            if (-not [string]::IsNullOrWhiteSpace($detail)) { $msg = $msg + "`r`n`r`n" + $detail }
            $icon = [System.Windows.Forms.MessageBoxIcon]::Error
        }
        'parse-failed' { $msg = 'DeepSeek 返回的内容无法解析，本次没有改写世界观长文。'; $icon = [System.Windows.Forms.MessageBoxIcon]::Error }
        'error' { $msg = '更新世界观长文时出错，本次没有改写。'; $icon = [System.Windows.Forms.MessageBoxIcon]::Error }
        default {
            if ($ok -and $skipped) { $msg = ('本次没有更新世界观长文（{0}）。' -f $reason) }
            elseif ($ok) { $msg = '世界观长文处理完成。' }
            else { $msg = ('更新世界观长文失败（{0}）。' -f $reason); $icon = [System.Windows.Forms.MessageBoxIcon]::Error }
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($src)) {
        $msg = $msg + "`r`n`r`n" + ('sources 目录：{0}' -f $src)
    }
    if (-not [string]::IsNullOrWhiteSpace($path)) {
        $msg = $msg + "`r`n" + ('长文路径：{0}' -f $path)
    }
    [void][System.Windows.Forms.MessageBox]::Show($msg, $title, [System.Windows.Forms.MessageBoxButtons]::OK, $icon)
}

function Invoke-AgentControlPanelPhotoScore {
    $title = '生成身材管理报告'
    $now = $null
    if (Get-Command -Name Get-AgentPhotoScoreShanghaiNow -ErrorAction SilentlyContinue) {
        try { $now = Get-AgentPhotoScoreShanghaiNow } catch { $now = $null }
    }
    if ($null -eq $now -or -not ($now -is [datetime])) {
        $now = [datetime]::Now
    }
    $yearMonth = $null
    if (Get-Command -Name Get-AgentYearMonthKey -ErrorAction SilentlyContinue) {
        $yearMonth = Get-AgentYearMonthKey -LocalDate $now
    }
    if ([string]::IsNullOrWhiteSpace([string]$yearMonth)) {
        $yearMonth = $now.ToString('yyyy-MM')
    }
    if (Get-Command -Name Test-AgentPhotoScoreRecentlyAttempted -ErrorAction SilentlyContinue) {
        $st = $null
        if (Get-Command -Name Read-AgentPhotoScoreStamp -ErrorAction SilentlyContinue) {
            try { $st = Read-AgentPhotoScoreStamp } catch { $st = $null }
        }
        $lastStatus = [string](Get-AgentProperty -Object $st -Name 'status' -Default '')
        if ($lastStatus -eq 'error' -and (Test-AgentPhotoScoreRecentlyAttempted -YearMonth $yearMonth -CooldownMinutes 60)) {
            [void][System.Windows.Forms.MessageBox]::Show(
                '最近一次调用智谱接口失败，仍在 60 分钟冷却时间内，本次没有再次调用。请稍后再试。',
                $title,
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Warning
            )
            return
        }
    }
    $result = $null
    # Do not use GetNewClosure here: it runs in a new dynamic module that cannot
    # see script-scoped functions loaded by agent.ps1 (Invoke-AgentPhotoScoreRun).
    $script:AgentPanelPhotoYearMonth = $yearMonth
    $script:AgentPanelPhotoAt = $now
    if (Get-Command -Name Invoke-AgentLocked -ErrorAction SilentlyContinue) {
        $result = Invoke-AgentLocked -Script { Invoke-AgentPhotoScoreRun -YearMonth $script:AgentPanelPhotoYearMonth -At $script:AgentPanelPhotoAt }
    } else {
        $result = Invoke-AgentPhotoScoreRun -YearMonth $script:AgentPanelPhotoYearMonth -At $script:AgentPanelPhotoAt
    }
    $status = [string](Get-AgentProperty -Object $result -Name 'status' -Default '')
    $path = [string](Get-AgentProperty -Object $result -Name 'report_path' -Default '')
    $ok = [bool](Get-AgentProperty -Object $result -Name 'ok' -Default $false)
    $msg = $null
    $icon = [System.Windows.Forms.MessageBoxIcon]::Information
    switch ($status) {
        'ok' { $msg = '已根据 journal\picture 中的照片生成身材管理报告。' }
        'skipped_no_key' { $msg = '未找到智谱密钥文件，没有调用接口，也没有生成报告。'; $icon = [System.Windows.Forms.MessageBoxIcon]::Warning }
        'skipped_empty' { $msg = '照片目录为空，或没有符合要求的照片（单张需小于 5MB，边长不超过 6000 像素，每次最多 8 张）。未调用接口。'; $icon = [System.Windows.Forms.MessageBoxIcon]::Warning }
        'error' {
            $detail = [string](Get-AgentProperty -Object $result -Name 'message' -Default '')
            $msg = '调用原来的智谱图片接口失败，没有改用其他模型。'
            if (-not [string]::IsNullOrWhiteSpace($detail)) { $msg = $msg + "`r`n`r`n" + $detail }
            $icon = [System.Windows.Forms.MessageBoxIcon]::Error
        }
        default {
            if ($ok) { $msg = '身材管理报告处理完成。' }
            else { $msg = ('生成身材管理报告未完成（{0}）。' -f $status); $icon = [System.Windows.Forms.MessageBoxIcon]::Warning }
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($path)) {
        $msg = $msg + "`r`n`r`n" + ('报告路径：{0}' -f $path)
    }
    [void][System.Windows.Forms.MessageBox]::Show($msg, $title, [System.Windows.Forms.MessageBoxButtons]::OK, $icon)
    if ($ok -and -not [string]::IsNullOrWhiteSpace($path) -and (Test-Path -LiteralPath $path)) {
        try { Start-Process -FilePath $path | Out-Null } catch { }
    }
}

function Show-AgentControlPanel {
    try {
        $hideType = Add-Type -MemberDefinition '[DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow(); [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);' -Name 'PanelConsoleUtil' -Namespace 'CortanaWin32' -PassThru
        $consoleHwnd = @($hideType)[0]::GetConsoleWindow()
        if ($consoleHwnd -ne [IntPtr]::Zero) { [void]@($hideType)[0]::ShowWindow($consoleHwnd, 0) }
    } catch { }
    Add-Type -AssemblyName System.Windows.Forms | Out-Null
    Add-Type -AssemblyName System.Drawing | Out-Null
    try { [void][System.Windows.Forms.Application]::EnableVisualStyles() } catch { }

    $fontName = 'Microsoft YaHei UI'
    try { $null = New-Object System.Drawing.Font($fontName, 10) } catch { $fontName = 'Microsoft YaHei' }
    $font = New-Object System.Drawing.Font($fontName, 10)
    $btnFont = New-Object System.Drawing.Font($fontName, 11)

    $stateName = Get-AgentControlPanelStateName
    $hint = '只在点击按钮时工作，关闭窗口即退出。'
    if ($stateName -eq 'dead') {
        $hint = '当前状态为 dead。评分不能自动恢复，请先双击桌面上的「激活 Cortana」。' + "`r`n" + $hint
    } elseif (-not [string]::IsNullOrWhiteSpace($stateName)) {
        $hint = ('当前状态：{0}。' -f $stateName) + $hint
    }

    $form = New-Object System.Windows.Forms.Form
    $form.Text = 'Cortana'
    $form.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
    $form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedDialog
    $form.MaximizeBox = $false
    $form.MinimizeBox = $true
    $form.Size = New-Object System.Drawing.Size(420, 360)
    $form.ShowInTaskbar = $true
    $form.Font = $font

    $status = New-Object System.Windows.Forms.Label
    $status.AutoSize = $false
    $status.Location = New-Object System.Drawing.Point(16, 260)
    $status.Size = New-Object System.Drawing.Size(370, 48)
    $status.Text = $hint
    $form.Controls.Add($status)

    $buttons = New-Object System.Collections.Generic.List[System.Windows.Forms.Button]
    $specs = @(
        @{ Text = '生成报告'; Action = { Invoke-AgentGenerateReportCommand } },
        @{ Text = '更新个人长期记忆'; Action = { Invoke-AgentControlPanelCoreMemoryUpdate } },
        @{ Text = '更新世界观'; Action = { Invoke-AgentControlPanelWorldMemoryUpdate } },
        @{ Text = '生成身材管理报告'; Action = { Invoke-AgentControlPanelPhotoScore } }
    )
    $y = 16
    foreach ($spec in $specs) {
        $btn = New-Object System.Windows.Forms.Button
        $btn.Text = [string]$spec.Text
        $btn.Font = $btnFont
        $btn.Size = New-Object System.Drawing.Size(370, 52)
        $btn.Location = New-Object System.Drawing.Point(16, $y)
        $btn.Tag = $spec.Action
        $btn.Add_Click({
            $thisBtn = $this
            $panelForm = $thisBtn.FindForm()
            $statusLabel = $null
            $allButtons = @()
            if ($null -ne $panelForm) {
                foreach ($c in $panelForm.Controls) {
                    if ($c -is [System.Windows.Forms.Button]) { $allButtons += $c }
                    elseif ($c -is [System.Windows.Forms.Label]) { $statusLabel = $c }
                }
            }
            foreach ($b in $allButtons) { $b.Enabled = $false }
            if ($null -ne $panelForm) { $panelForm.UseWaitCursor = $true }
            if ($null -ne $statusLabel) { $statusLabel.Text = ('正在执行「{0}」，请稍候…' -f $thisBtn.Text) }
            if ($null -ne $panelForm) { $panelForm.Refresh() }
            try {
                $act = $thisBtn.Tag
                if ($null -ne $act) { & $act }
            } catch {
                [void][System.Windows.Forms.MessageBox]::Show(
                    [string]$_.Exception.Message,
                    $thisBtn.Text,
                    [System.Windows.Forms.MessageBoxButtons]::OK,
                    [System.Windows.Forms.MessageBoxIcon]::Error
                )
            } finally {
                foreach ($b in $allButtons) { $b.Enabled = $true }
                if ($null -ne $panelForm) { $panelForm.UseWaitCursor = $false }
                if ($null -ne $statusLabel) {
                    $after = Get-AgentControlPanelStateName
                    $text = '只在点击按钮时工作，关闭窗口即退出。'
                    if ($after -eq 'dead') {
                        $text = '当前状态为 dead。评分不能自动恢复，请先双击桌面上的「激活 Cortana」。' + "`r`n" + '只在点击按钮时工作，关闭窗口即退出。'
                    } elseif (-not [string]::IsNullOrWhiteSpace($after)) {
                        $text = ('当前状态：{0}。只在点击按钮时工作，关闭窗口即退出。' -f $after)
                    }
                    $statusLabel.Text = $text
                }
            }
        }) | Out-Null
        [void]$buttons.Add($btn)
        $form.Controls.Add($btn)
        $y += 60
    }

    try {
        [void]$form.ShowDialog()
    } finally {
        try { if (-not $form.IsDisposed) { $form.Dispose() } } catch { }
        try { if ($null -ne $font) { $font.Dispose() } } catch { }
        try { if ($null -ne $btnFont) { $btnFont.Dispose() } } catch { }
    }
}

