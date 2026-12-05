#Requires -Version 5.1
# On-demand four-button window. Work runs only on click. Closing the window exits. It does not start Watch and it does not register a scheduled task.

function Start-AgentControlPanel {
    $agent = Join-Path $script:AgentRoot 'agent.ps1'
    if (-not (Test-Path -LiteralPath $agent)) { throw ('Entry script not found: {0}' -f $agent) }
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
    $msg = "This is outside the DeepSeek window, so it cannot {0}.`r`n`r`nThe allowed windows are schedule.deepseek_call_windows in this machine's config.json (time zone: schedule.timezone).`r`nClick this button again during a configured window. Locally assembled text will not be used instead." -f $ActionName
    [void][System.Windows.Forms.MessageBox]::Show(
        $msg,
        $Title,
        [System.Windows.Forms.MessageBoxButtons]::OK,
        [System.Windows.Forms.MessageBoxIcon]::Information
    )
    return $false
}

function Invoke-AgentControlPanelCoreMemoryUpdate {
    $title = 'Update personal long-term memory'
    if (-not (Test-AgentControlPanelDeepSeekWindowOrPrompt -Title $title -ActionName 'update personal long-term memory')) {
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
        'updated' { $msg = ('Personal long-term memory was updated from new material in the journal. {0} item(s) were appended.' -f $appended) }
        'already-updated' { $msg = 'Personal long-term memory was already updated today. DeepSeek was not called again.' }
        'outside-window' {
            $null = Test-AgentControlPanelDeepSeekWindowOrPrompt -Title $title -ActionName 'update personal long-term memory'
            return
        }
        'no-extract' { $msg = 'Today''s journal has nothing new that belongs in long-term memory. The essay was not rewritten.' }
        'no-consent' { $msg = 'Journal text is not allowed to be sent to the API, so long-term memory was not updated.'; $icon = [System.Windows.Forms.MessageBoxIcon]::Warning }
        'seed-pending' { $msg = 'Personal long-term memory has not finished its first write, so it was not updated.'; $icon = [System.Windows.Forms.MessageBoxIcon]::Warning }
        'no-date' { $msg = 'Today''s date could not be determined, so nothing was updated.'; $icon = [System.Windows.Forms.MessageBoxIcon]::Warning }
        'deepseek-failed' {
            $detail = [string](Get-AgentProperty -Object $result -Name 'message' -Default '')
            $msg = 'The DeepSeek call failed. Locally assembled text was not used instead.'
            if (-not [string]::IsNullOrWhiteSpace($detail)) { $msg = $msg + "`r`n`r`n" + $detail }
            $icon = [System.Windows.Forms.MessageBoxIcon]::Error
        }
        'parse-failed' { $msg = 'The DeepSeek response could not be parsed, so the essay was not rewritten.'; $icon = [System.Windows.Forms.MessageBoxIcon]::Error }
        'error' { $msg = 'Updating personal long-term memory failed, so the essay was not rewritten.'; $icon = [System.Windows.Forms.MessageBoxIcon]::Error }
        default {
            if ($ok -and $skipped) { $msg = ('Long-term memory was not updated ({0}).' -f $reason) }
            elseif ($ok) { $msg = 'Personal long-term memory finished.' }
            else { $msg = ('Failed to update personal long-term memory ({0}).' -f $reason); $icon = [System.Windows.Forms.MessageBoxIcon]::Error }
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($path)) {
        $msg = $msg + "`r`n`r`n" + ('Essay path: {0}' -f $path)
    }
    [void][System.Windows.Forms.MessageBox]::Show($msg, $title, [System.Windows.Forms.MessageBoxButtons]::OK, $icon)
}

function Invoke-AgentControlPanelWorldMemoryUpdate {
    $title = 'Update worldview'
    if (-not (Test-AgentControlPanelDeepSeekWindowOrPrompt -Title $title -ActionName 'update the worldview essay')) {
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
        'updated' { $msg = ('Read the sources folder and updated the worldview essay. {0} item(s) were appended.' -f $appended) }
        'already-updated' { $msg = 'The worldview essay was already updated today. DeepSeek was not called again.' }
        'outside-window' {
            $null = Test-AgentControlPanelDeepSeekWindowOrPrompt -Title $title -ActionName 'update the worldview essay'
            return
        }
        'no-materials' { $msg = 'The sources folder has no readable material, so the worldview essay was not updated.' }
        'seed-pending' { $msg = 'The worldview essay has not finished its first write, so it was not updated.'; $icon = [System.Windows.Forms.MessageBoxIcon]::Warning }
        'no-date' { $msg = 'Today''s date could not be determined, so nothing was updated.'; $icon = [System.Windows.Forms.MessageBoxIcon]::Warning }
        'deepseek-failed' {
            $detail = [string](Get-AgentProperty -Object $result -Name 'message' -Default '')
            $msg = 'The DeepSeek call failed. Locally assembled text was not used instead.'
            if (-not [string]::IsNullOrWhiteSpace($detail)) { $msg = $msg + "`r`n`r`n" + $detail }
            $icon = [System.Windows.Forms.MessageBoxIcon]::Error
        }
        'parse-failed' { $msg = 'The DeepSeek response could not be parsed, so the worldview essay was not rewritten.'; $icon = [System.Windows.Forms.MessageBoxIcon]::Error }
        'error' { $msg = 'Updating the worldview essay failed, so it was not rewritten.'; $icon = [System.Windows.Forms.MessageBoxIcon]::Error }
        default {
            if ($ok -and $skipped) { $msg = ('The worldview essay was not updated ({0}).' -f $reason) }
            elseif ($ok) { $msg = 'The worldview essay finished.' }
            else { $msg = ('Failed to update the worldview essay ({0}).' -f $reason); $icon = [System.Windows.Forms.MessageBoxIcon]::Error }
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($src)) {
        $msg = $msg + "`r`n`r`n" + ('sources directory: {0}' -f $src)
    }
    if (-not [string]::IsNullOrWhiteSpace($path)) {
        $msg = $msg + "`r`n" + ('Essay path: {0}' -f $path)
    }
    [void][System.Windows.Forms.MessageBox]::Show($msg, $title, [System.Windows.Forms.MessageBoxButtons]::OK, $icon)
}

function Invoke-AgentControlPanelPhotoScore {
    $title = 'Generate body-management report'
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
                'The last call to the Zhipu API failed and is still inside the 60-minute cooldown, so it was not called again. Try later.',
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
        'ok' { $msg = 'Generated the body-management report from the photos in journal\picture.' }
        'skipped_no_key' { $msg = 'The Zhipu key file was not found. The API was not called and no report was generated.'; $icon = [System.Windows.Forms.MessageBoxIcon]::Warning }
        'skipped_empty' { $msg = 'The photo directory is empty, or no photo met the rules (each file under 5MB, neither side over 6000 pixels, at most 8 photos). The API was not called.'; $icon = [System.Windows.Forms.MessageBoxIcon]::Warning }
        'error' {
            $detail = [string](Get-AgentProperty -Object $result -Name 'message' -Default '')
            $msg = 'The call to the configured Zhipu image API failed. A different model was not used instead.'
            if (-not [string]::IsNullOrWhiteSpace($detail)) { $msg = $msg + "`r`n`r`n" + $detail }
            $icon = [System.Windows.Forms.MessageBoxIcon]::Error
        }
        default {
            if ($ok) { $msg = 'The body-management report finished.' }
            else { $msg = ('The body-management report did not finish ({0}).' -f $status); $icon = [System.Windows.Forms.MessageBoxIcon]::Warning }
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($path)) {
        $msg = $msg + "`r`n`r`n" + ('Report path: {0}' -f $path)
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

    $fontName = 'Segoe UI'
    try { $null = New-Object System.Drawing.Font($fontName, 10) } catch { $fontName = 'Microsoft YaHei UI' }
    $font = New-Object System.Drawing.Font($fontName, 10)
    $btnFont = New-Object System.Drawing.Font($fontName, 11)

    $stateName = Get-AgentControlPanelStateName
    $hint = 'Work runs only when you click a button. Closing the window exits.'
    if ($stateName -eq 'dead') {
        $hint = 'State is dead. A score cannot bring it back. Double-click "Activate Cortana" on the desktop first.' + "`r`n" + $hint
    } elseif (-not [string]::IsNullOrWhiteSpace($stateName)) {
        $hint = ('Current state: {0}. ' -f $stateName) + $hint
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
        @{ Text = 'Generate report'; Action = { Invoke-AgentGenerateReportCommand } },
        @{ Text = 'Update personal long-term memory'; Action = { Invoke-AgentControlPanelCoreMemoryUpdate } },
        @{ Text = 'Update worldview'; Action = { Invoke-AgentControlPanelWorldMemoryUpdate } },
        @{ Text = 'Generate body-management report'; Action = { Invoke-AgentControlPanelPhotoScore } }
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
            if ($null -ne $statusLabel) { $statusLabel.Text = ('Running "{0}". Please wait...' -f $thisBtn.Text) }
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
                    $text = 'Work runs only when you click a button. Closing the window exits.'
                    if ($after -eq 'dead') {
                        $text = 'State is dead. A score cannot bring it back. Double-click "Activate Cortana" on the desktop first.' + "`r`n" + 'Work runs only when you click a button. Closing the window exits.'
                    } elseif (-not [string]::IsNullOrWhiteSpace($after)) {
                        $text = ('Current state: {0}. Work runs only when you click a button. Closing the window exits.' -f $after)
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

