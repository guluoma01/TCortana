#Requires -Version 5.1
# Daily-report score window. Submit the three scores at the end of the report. The scores folder is not required.

function Get-AgentScoreWindowFooterText {
    $n = [Environment]::NewLine
    return @(
        ''
        '## Score entry'
        ''
        'In the score window, enter an integer from 1 to 5 for each of the three items, then click Submit score. You do not need to score in the scores folder.'
        'You can also fill in the scores below and save this file. Watch will read it automatically:'
        '- Factual accuracy:'
        '- Useful:'
        '- Goal understanding:'
        ''
        'Positive condition (all must hold): arithmetic mean >= 4, and every item >= 3. Leaving a report unscored is not a negative score.'
        ''
    ) -join $n
}

function ConvertFrom-AgentReportScoreFields {
    param([string]$Path)
    $out = [ordered]@{
        ready    = $false
        scores   = $null
        reportId = 'latest'
        message  = 'The three scores are not all filled in yet'
    }
    if ([string]::IsNullOrWhiteSpace($Path) -or -not (Test-Path -LiteralPath $Path)) { return $out }
    $raw = [System.IO.File]::ReadAllText($Path, (Get-AgentUtf8 -Bom))
    # Also accept reports that still use the original Chinese heading.
    $idx = $raw.IndexOf('## Score entry')
    if ($idx -lt 0) { $idx = $raw.IndexOf('## 评分入口') }
    if ($idx -lt 0) { return $out }
    $section = $raw.Substring($idx)
    $map = @{}
    foreach ($line in ($section -split "`r`n|`n|`r")) {
        $trim = ([string]$line).Trim().TrimStart('-').Trim()
        if ([string]::IsNullOrWhiteSpace($trim)) { continue }
        if ($trim.StartsWith('#')) { continue }
        $label = ''
        $rest = $trim
        $cidx = $trim.IndexOf([char]0xFF1A)
        if ($cidx -lt 0) { $cidx = $trim.IndexOf([char]':') }
        if ($cidx -ge 0) {
            $label = $trim.Substring(0, $cidx)
            $rest = $trim.Substring($cidx + 1).Trim()
        }
        $key = ''
        if (Get-Command -Name Resolve-AgentScoreLabelKey -ErrorAction SilentlyContinue) {
            $key = [string](Resolve-AgentScoreLabelKey -Label $label)
        }
        if ($key -eq 'report') {
            if (-not [string]::IsNullOrWhiteSpace($rest)) { $out['reportId'] = $rest }
            continue
        }
        if (@('accuracy', 'useful', 'goal') -notcontains $key) { continue }
        if ($rest -match '^\s*([1-5])\s*$') { $map[$key] = [int]$Matches[1] }
    }
    $arr = New-Object System.Collections.Generic.List[int]
    foreach ($k in @('accuracy', 'useful', 'goal')) {
        if ($map.ContainsKey($k)) { [void]$arr.Add([int]$map[$k]) }
    }
    if ($arr.Count -ne 3) { return $out }
    $out['ready'] = $true
    $out['scores'] = $arr.ToArray()
    $out['message'] = 'ready'
    return $out
}

function Get-AgentReportScoreStampPath {
    $paths = Get-AgentPaths
    return (Join-Path $paths.DataDir 'report_score_stamp.json')
}

function Invoke-AgentReportScoreFieldsIfChanged {
    $blank = [ordered]@{ skipped = $true; message = '' }
    try {
        $report = Get-LatestReportRecord -ReportId 'latest'
        if ($null -eq $report) { return $blank }
        $rid = [string](Get-AgentProperty -Object $report -Name 'report_id')
        $mdPath = [string](Get-AgentProperty -Object $report -Name 'markdown_path')
        if ([string]::IsNullOrWhiteSpace($mdPath) -or -not (Test-Path -LiteralPath $mdPath)) { return $blank }
        $sha = Get-AgentScoreFileSha256 -Path $mdPath
        $stampPath = Get-AgentReportScoreStampPath
        $stamp = $null
        if (Test-Path -LiteralPath $stampPath) {
            try {
                $rawStamp = Get-Content -LiteralPath $stampPath -Raw -Encoding UTF8
                if (-not [string]::IsNullOrWhiteSpace($rawStamp)) { $stamp = ConvertFrom-Json $rawStamp }
            } catch { $stamp = $null }
        }
        $oldSha = ''
        $oldSettled = $false
        $oldRid = ''
        if ($null -ne $stamp) {
            $oldSha = [string](Get-AgentProperty -Object $stamp -Name 'sha256' -Default '')
            $oldSettled = [bool](Get-AgentProperty -Object $stamp -Name 'settled' -Default $false)
            $oldRid = [string](Get-AgentProperty -Object $stamp -Name 'report_id' -Default '')
        }
        if ($oldSettled -and ($oldSha -eq $sha) -and ($oldRid -eq $rid)) { return $blank }
        $parsed = ConvertFrom-AgentReportScoreFields -Path $mdPath
        if (-not [bool]$parsed.ready) { return $blank }
        $res = Submit-AgentScore -ReportId $rid -Scores $parsed.scores
        $obj = [ordered]@{
            sha256    = $sha
            settled   = $true
            report_id = $rid
            result    = [string]$res.result
            state     = [string]$res.state
            at_utc    = (Get-AgentUtcNowString)
        }
        [System.IO.File]::WriteAllText($stampPath, ($obj | ConvertTo-Json -Compress), (Get-AgentUtf8 -Bom))
        Write-AgentHost -Message ('Score at the end of the report settled: {0}  state: {1}  {2}' -f $res.result, $res.state, $res.message)
        return [ordered]@{ skipped = $false; result = $res.result; state = $res.state; message = $res.message; report_id = $rid }
    } catch {
        $err = [string]$_.Exception.Message
        if ($err -notlike '*No report was found to score*') {
            Write-AgentHost -Level 'WARN' -Message ('Failed to read the score at the end of the report: {0}' -f $err)
        }
        return [ordered]@{ skipped = $true; message = $err }
    }
}

function Start-AgentScoreWindowForReport {
    param([string]$ReportId = 'latest')
    if ([string]::IsNullOrWhiteSpace($ReportId)) { $ReportId = 'latest' }
    $agent = Join-Path $script:AgentRoot 'agent.ps1'
    if (-not (Test-Path -LiteralPath $agent)) { throw ('Entry script not found: {0}' -f $agent) }
    $arg = '-NoProfile -STA -ExecutionPolicy Bypass -File "{0}" -Command ScoreUi -ReportId "{1}"' -f $agent, $ReportId
    Start-Process -FilePath 'powershell.exe' -ArgumentList $arg -WorkingDirectory $script:AgentRoot -WindowStyle Normal | Out-Null
}

function Show-AgentScoreWindow {
    param([string]$ReportId = 'latest')
    Add-Type -AssemblyName System.Windows.Forms | Out-Null
    Add-Type -AssemblyName System.Drawing | Out-Null
    try { [void][System.Windows.Forms.Application]::EnableVisualStyles() } catch { }
    $report = Get-LatestReportRecord -ReportId $ReportId
    if ($null -eq $report) { throw 'No report was found to score. Generate a daily report first.' }
    $rid = [string](Get-AgentProperty -Object $report -Name 'report_id')
    $mdPath = [string](Get-AgentProperty -Object $report -Name 'markdown_path')
    $body = ''
    if (-not [string]::IsNullOrWhiteSpace($mdPath) -and (Test-Path -LiteralPath $mdPath)) {
        $body = [System.IO.File]::ReadAllText($mdPath, (Get-AgentUtf8 -Bom))
    }
    $fontName = 'Segoe UI'
    try { $null = New-Object System.Drawing.Font($fontName, 10) } catch { $fontName = 'Microsoft YaHei UI' }
    $font = New-Object System.Drawing.Font($fontName, 10)
    $form = New-Object System.Windows.Forms.Form
    $form.Text = ('Score daily report  {0}' -f $rid)
    $form.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
    $form.Size = New-Object System.Drawing.Size(960, 760)
    $form.MinimumSize = New-Object System.Drawing.Size(640, 480)
    $form.TopMost = $true
    $form.ShowInTaskbar = $true
    $form.Font = $font
    $panel = New-Object System.Windows.Forms.Panel
    $panel.Dock = [System.Windows.Forms.DockStyle]::Bottom
    $panel.Height = 150
    $txt = New-Object System.Windows.Forms.TextBox
    $txt.Multiline = $true
    $txt.ScrollBars = [System.Windows.Forms.ScrollBars]::Both
    $txt.ReadOnly = $true
    $txt.WordWrap = $true
    $txt.Dock = [System.Windows.Forms.DockStyle]::Fill
    $txt.Font = $font
    $txt.Text = $body
    $txt.HideSelection = $true
    $txt.TabStop = $false
    $hint = New-Object System.Windows.Forms.Label
    $hint.Text = 'Score this daily report below (1-5 for each item), then click Submit score. Leaving it unscored is not a negative score.'
    $hint.Location = New-Object System.Drawing.Point(16, 10)
    $hint.AutoSize = $true
    $boxes = New-Object System.Collections.Generic.List[object]
    $x = 16
    foreach ($name in @('Factual accuracy', 'Useful', 'Goal understanding')) {
        $lb = New-Object System.Windows.Forms.Label
        $lb.Text = $name
        $lb.Location = New-Object System.Drawing.Point($x, 42)
        $lb.AutoSize = $true
        $cb = New-Object System.Windows.Forms.ComboBox
        $cb.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
        $cb.Width = 70
        $cb.Location = New-Object System.Drawing.Point($x, 68)
        foreach ($n in 1..5) { [void]$cb.Items.Add([string]$n) }
        [void]$boxes.Add($cb)
        [void]$panel.Controls.Add($lb)
        [void]$panel.Controls.Add($cb)
        $x += 160
    }
    $btn = New-Object System.Windows.Forms.Button
    $btn.Text = 'Submit score'
    $btn.Width = 140
    $btn.Height = 32
    $btn.Location = New-Object System.Drawing.Point(16, 108)
    $status = New-Object System.Windows.Forms.Label
    $status.AutoSize = $true
    $status.Location = New-Object System.Drawing.Point(170, 114)
    $ctx = [ordered]@{ ReportId = $rid; Boxes = $boxes; Status = $status; Button = $btn; Form = $form }
    $form.Tag = $ctx
    $btn.Tag = $ctx
    $click = {
        $c = $this.Tag
        $vals = New-Object System.Collections.Generic.List[int]
        foreach ($cb in $c.Boxes) {
            if ([string]::IsNullOrWhiteSpace([string]$cb.SelectedItem)) {
                $c.Status.Text = 'Choose all three items first (1-5).'
                return
            }
            [void]$vals.Add([int]$cb.SelectedItem)
        }
        try {
            $c.Button.Enabled = $false
            $rid2 = [string]$c.ReportId
            $arr = $vals.ToArray()
            $res = Invoke-AgentLocked -Script { Submit-AgentScore -ReportId $rid2 -Scores $arr }
            [void][System.Windows.Forms.MessageBox]::Show(
                ('Score result: {0}{1}State: {2}{1}{3}' -f $res.result, [Environment]::NewLine, $res.state, $res.message),
                'Score submitted',
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Information
            )
            $c.Form.Close()
        } catch {
            $c.Button.Enabled = $true
            $c.Status.Text = [string]$_.Exception.Message
            [void][System.Windows.Forms.MessageBox]::Show(
                [string]$_.Exception.Message,
                'Score not submitted',
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Warning
            )
        }
    }
    $btn.Add_Click($click)
    $shown = {
        $this.Activate()
        $this.TopMost = $true
        $box = $null
        foreach ($ctl in $this.Controls) {
            if ($ctl -is [System.Windows.Forms.TextBox]) { $box = $ctl; break }
        }
        if ($null -ne $box -and $box.Text.Length -gt 0) {
            $box.SelectionStart = $box.Text.Length
            $box.ScrollToCaret()
            $box.SelectionLength = 0
        }
    }.GetNewClosure()
    $form.Add_Shown($shown)
    [void]$panel.Controls.Add($hint)
    [void]$panel.Controls.Add($btn)
    [void]$panel.Controls.Add($status)
    $form.Controls.Add($txt)
    $form.Controls.Add($panel)
    try {
        [void]$form.ShowDialog()
    } finally {
        $form.Dispose()
        $font.Dispose()
    }
}

function Get-AgentBootScoreUiStampPath {
    $paths = Get-AgentPaths
    return (Join-Path $paths.DataDir 'boot_scoreui_stamp.json')
}

function Get-AgentReportRecordForLocalDate {
    param([string]$LocalDate)
    if ([string]::IsNullOrWhiteSpace($LocalDate)) { return $null }
    $all = @(Get-AgentReportRecords)
    $prefix = 'rep_{0}_' -f $LocalDate.Replace('-', '')
    $picked = $null
    $pickedDs = $null
    foreach ($r in $all) {
        $id = [string](Get-AgentProperty -Object $r -Name 'report_id')
        $ld = [string](Get-AgentProperty -Object $r -Name 'local_date' -Default '')
        if ($ld -ne $LocalDate -and -not $id.StartsWith($prefix)) { continue }
        $picked = $r
        $gen = [string](Get-AgentProperty -Object $r -Name 'generator' -Default '')
        if ($gen -like '*deepseek*') { $pickedDs = $r }
    }
    if ($null -ne $pickedDs) { return $pickedDs }
    return $picked
}

function Invoke-AgentOpenYesterdaysScoreWindowIfNewDay {
    $blank = [ordered]@{ skipped = $true; reason = 'no-op' }
    try {
        $today = Get-AgentLocalDateToday
        if ([string]::IsNullOrWhiteSpace($today)) { return $blank }
        $stampPath = Get-AgentBootScoreUiStampPath
        $oldDate = ''
        if (Test-Path -LiteralPath $stampPath) {
            try {
                $rawStamp = Get-Content -LiteralPath $stampPath -Raw -Encoding UTF8
                if (-not [string]::IsNullOrWhiteSpace($rawStamp)) {
                    $stamp = ConvertFrom-Json $rawStamp
                    $oldDate = [string](Get-AgentProperty -Object $stamp -Name 'date' -Default '')
                }
            } catch { $oldDate = '' }
        }
        if ($oldDate -eq $today) {
            return [ordered]@{ skipped = $true; reason = 'already-shown-today' }
        }
        $ydt = [datetime]::ParseExact($today, 'yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture)
        $yesterday = $ydt.AddDays(-1).ToString('yyyy-MM-dd')
        $report = Get-AgentReportRecordForLocalDate -LocalDate $yesterday
        if ($null -eq $report) {
            $objMiss = [ordered]@{
                date      = $today
                yesterday = $yesterday
                report_id = ''
                opened    = $false
                at_utc    = (Get-AgentUtcNowString)
            }
            [System.IO.File]::WriteAllText($stampPath, ($objMiss | ConvertTo-Json -Compress), (Get-AgentUtf8 -Bom))
            return [ordered]@{ skipped = $true; reason = 'no-yesterday-report'; date = $today; yesterday = $yesterday }
        }
        $rid = [string](Get-AgentProperty -Object $report -Name 'report_id')
        Start-AgentScoreWindowForReport -ReportId $rid
        $obj = [ordered]@{
            date      = $today
            yesterday = $yesterday
            report_id = $rid
            opened    = $true
            at_utc    = (Get-AgentUtcNowString)
        }
        [System.IO.File]::WriteAllText($stampPath, ($obj | ConvertTo-Json -Compress), (Get-AgentUtf8 -Bom))
        Write-AgentHost -Message ('Boot score window opened for {0} ({1})' -f $yesterday, $rid)
        return [ordered]@{ skipped = $false; date = $today; yesterday = $yesterday; report_id = $rid }
    } catch {
        Write-AgentHost -Level 'WARN' -Message 'Invoke-AgentOpenYesterdaysScoreWindowIfNewDay failed'
        return [ordered]@{ skipped = $true; reason = 'error' }
    }
}

