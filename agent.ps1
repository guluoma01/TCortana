#Requires -Version 5.1
<#
.SYNOPSIS
  Command-line entry for the local agent v1.
.DESCRIPTION
  Loads the lib modules. Supports Help, Start, Status, Score, Wake, SelfTest, and the other commands.
  Start does not turn on continuous watch and does not enable DeepSeek.
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [string]$Command = 'Help',

    [object]$Scores,
    [string]$ReportId,
    [string]$Text,
    [string]$MemoryId,
    [string]$Type = 'fact',
    [string]$DataDir,
    [string]$ConfigPath,
    [string]$Date,
    [string[]]$Whitelist,
    [int]$IntervalSeconds = 0,
    [switch]$NoWin32,
    [switch]$ReadFullText,
    [string]$Name,
    [string]$Topic,
    [string]$Kind = 'core'
)

$ErrorActionPreference = 'Stop'
# Use $PSScriptRoot. Windows PowerShell 5.1 has a parameter-set problem with Split-Path -LiteralPath -Parent.
$script:AgentRoot = $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($script:AgentRoot)) {
    $script:AgentRoot = (Get-Location).Path
}

$libDir = Join-Path $script:AgentRoot 'lib'
$libOrder = @(
    'Util.ps1',
    'Storage.ps1',
    'PathPolicy.ps1',
    'Schedule.ps1',
    'Extract.ps1',
    'Ics.ps1',
    'Win32.ps1',
    'Journal.ps1',
    'Observe.ps1',
    'StateMachine.ps1',
    'ScoreFile.ps1',
    'ScoreUi.ps1',
    'Report.ps1',
    'DeepSeekClient.ps1',
    'DailyReportAi.ps1',
    'PhotoScore.ps1',
    'Memory.ps1',
    'McpClient.ps1',
    'SelfTest.ps1',
    'ControlPanel.ps1'
)
foreach ($name in $libOrder) {
    $path = Join-Path $libDir $name
    if (-not (Test-Path -LiteralPath $path)) {
        throw ('Missing module: {0}' -f $path)
    }
    . $path
}

function Show-AgentHelp {
    Write-Host @'
TCortana v1

Usage (this changes the execution policy for this process only):
  powershell -NoProfile -ExecutionPolicy Bypass -File .\agent.ps1 -Command Help
  powershell -NoProfile -ExecutionPolicy Bypass -File .\agent.ps1 -Command Start
  powershell -NoProfile -ExecutionPolicy Bypass -File .\agent.ps1 -Command Status
  powershell -NoProfile -ExecutionPolicy Bypass -File .\agent.ps1 -Command SelfTest
  powershell -NoProfile -ExecutionPolicy Bypass -File .\agent.ps1 -Command Score -Scores 5,5,4 -ReportId latest
  powershell -NoProfile -ExecutionPolicy Bypass -File .\agent.ps1 -Command ScoreUi -ReportId latest
  powershell -NoProfile -ExecutionPolicy Bypass -File .\agent.ps1 -Command GenerateReport
  powershell -NoProfile -ExecutionPolicy Bypass -File .\agent.ps1 -Command Wake
  powershell -NoProfile -ExecutionPolicy Bypass -File .\agent.ps1 -Command Panel
  powershell -NoProfile -ExecutionPolicy Bypass -File .\agent.ps1 -Command Memory
  powershell -NoProfile -ExecutionPolicy Bypass -File .\agent.ps1 -Command Memory -Topic Habits
  powershell -NoProfile -ExecutionPolicy Bypass -File .\agent.ps1 -Command Memory -Kind world
  powershell -NoProfile -ExecutionPolicy Bypass -File .\agent.ps1 -Command Memory -Kind world -Topic "Working principles"

Commands: Help, Init, Start, Status, Observe, Watch, Once, Report, GenerateReport, OpenReportAtLogon, Score, ScoreUi, Remember, Query, Correct, Memory, Pause, Resume, Wake, SelfTest, DeepSeekStatus, McpStatus, McpList, Panel

Start: initialize if needed, then show status. It does not start Watch, call DeepSeek, or start an MCP server.
Watch: foreground sampling only when you run it yourself. Stop it with Ctrl+C or q. Do not leave it running in the background.
Once: do the work that is due at the fixed times in config.json (long-term memory, the worldview essay, and a photo score that is due), then exit. It does not generate a daily report and it does not loop or stay resident. Daily reports are generated only by GenerateReport (the desktop button). A scheduled task should call Once only.
Panel: open the on-demand window with four buttons (Generate report, Update personal long-term memory, Update worldview, Generate body-management report). Work runs only when you click a button. Closing the window exits. It does not start Watch and it does not register a scheduled task.
GenerateReport: during a DeepSeek window, analyze and generate today's AI daily report, then open it. The windows are schedule.deepseek_call_windows in config.json (see config.example.json for an example). Outside a window it only prompts, and can optionally open an existing report. It will not substitute a locally assembled report. The desktop button calls this command. One run, then exit.
OpenReportAtLogon: at sign-in, open yesterday's report or the most recent one, then exit. It does not generate a report and it does not loop. For the sign-in scheduled task only.
SelfTest: uses a temp directory and synthetic fixtures only. It does not scan a real journal, reach the network, start a real MCP server, or print a secret.
DeepSeekStatus: show the adapter gates (enabled, window, whether a key is present). It does not print the key and it does not send a request.
McpStatus / McpList: show MCP status, or the tool list of a server that is already running. mcp.enabled must stay false. While it is off, these commands refuse or no-op and do not start a server.

Personal journal, work notes, and window-title capture follow config.json in this directory (config.example.json is still the safer template, with those features off). MCP stays off. The everyday scheduled task uses Once. It does not keep Watch running after sign-in.
'@
}

function Initialize-AgentRuntime {
    param([switch]$ForSelfTest)
    $cfgPath = $ConfigPath
    if ([string]::IsNullOrWhiteSpace($cfgPath)) {
        $cfgPath = Join-Path $script:AgentRoot 'config.json'
        $ex = Join-Path $script:AgentRoot 'config.example.json'
        if (-not (Test-Path -LiteralPath $cfgPath) -and (Test-Path -LiteralPath $ex)) {
            $cfgPath = $ex
        }
    }
    $dd = $DataDir
    if ([string]::IsNullOrWhiteSpace($dd)) {
        $dd = Join-Path $script:AgentRoot 'data'
    }
    Initialize-AgentContext -DataDir $dd -ConfigPath $cfgPath -Whitelist $Whitelist -NoWin32:$NoWin32 -ReadFullText:$ReadFullText
}

function Invoke-AgentStart {
    Initialize-AgentRuntime
    Invoke-AgentLocked -Script {
        Initialize-AgentData -Whitelist $Whitelist
    }
    $view = Get-AgentStatusView
    Write-AgentHost -Message 'Started. Continuous watch is off and no MCP server was started. Whether DeepSeek may be called depends on the current config and the idle windows. Start itself sends no request.'
    Write-Host ('  state  : {0}' -f $view.state)
    Write-Host ('  epoch  : {0}' -f $view.epoch)
    Write-Host ('  data   : {0}' -f $view.data_dir)
    Write-Host ('  pending: {0}' -f $view.pending_report_id)
}

function Invoke-AgentGenerateReportCommand {
    Add-Type -AssemblyName System.Windows.Forms | Out-Null
    try { [void][System.Windows.Forms.Application]::EnableVisualStyles() } catch { }
    $inWindow = $false
    if (Get-Command -Name Test-AgentInDeepSeekCallWindow -ErrorAction SilentlyContinue) {
        $inWindow = [bool](Test-AgentInDeepSeekCallWindow)
    }
    if (-not $inWindow) {
        $msg = "This is outside the DeepSeek window, so the daily report cannot be analyzed or generated.`r`n`r`nThe allowed windows are schedule.deepseek_call_windows in this machine's config.json (time zone: schedule.timezone).`r`nDouble-click this button again during a configured window. A locally assembled report will not be used instead.`r`n`r`nOpen the most recent existing daily report first?"
        $choice = [System.Windows.Forms.MessageBox]::Show(
            $msg,
            'Generate and open daily report',
            [System.Windows.Forms.MessageBoxButtons]::YesNo,
            [System.Windows.Forms.MessageBoxIcon]::Information
        )
        if ($choice -eq [System.Windows.Forms.DialogResult]::Yes) {
            try {
                Start-AgentScoreWindowForReport -ReportId 'latest'
            } catch {
                [void][System.Windows.Forms.MessageBox]::Show(
                    'No existing daily report was found. Generate one during an allowed window.',
                    'Generate and open daily report',
                    [System.Windows.Forms.MessageBoxButtons]::OK,
                    [System.Windows.Forms.MessageBoxIcon]::Warning
                )
            }
        }
        return
    }

    $today = $null
    if (Get-Command -Name Get-AgentLocalDateToday -ErrorAction SilentlyContinue) {
        $today = Get-AgentLocalDateToday
    }
    $root = [string]$script:AgentRoot
    $budgetSec = 95
    $sync = [hashtable]::Synchronized(@{
        cancelled = $false
        error     = $null
        handle    = $null
        ps        = $null
        sw        = [Diagnostics.Stopwatch]::StartNew()
        budgetSec = $budgetSec
        form      = $null
        label     = $null
    })
    $worker = {
        param($Root, $Today, $Result)
        $ErrorActionPreference = 'Stop'
        try {
        $script:AgentRoot = $Root
        Set-Location $Root
        $libDir = Join-Path $Root 'lib'
        $libOrder = @(
            'Util.ps1','Storage.ps1','PathPolicy.ps1','Schedule.ps1','Extract.ps1','Ics.ps1','Win32.ps1','Journal.ps1',
            'Observe.ps1','StateMachine.ps1','ScoreFile.ps1','ScoreUi.ps1','Report.ps1','DeepSeekClient.ps1',
            'DailyReportAi.ps1','PhotoScore.ps1','Memory.ps1','McpClient.ps1','SelfTest.ps1'
        )
        foreach ($name in $libOrder) {
            $path = Join-Path $libDir $name
            if (-not (Test-Path -LiteralPath $path)) { throw ('Missing module: {0}' -f $path) }
            . $path
        }
        Initialize-AgentContext -DataDir (Join-Path $Root 'data') -ConfigPath (Join-Path $Root 'config.json')
        # Report first: do not write long-term memory on this path. Evening Once does that.
        $rep = Invoke-AgentLocked -Script {
            if ([string]::IsNullOrWhiteSpace($Today)) {
                New-AgentAiDailyReport -NoPendingState -TimeoutSeconds 90 -SkipScoreWindow
            } else {
                New-AgentAiDailyReport -LocalDate $Today -NoPendingState -TimeoutSeconds 90 -SkipScoreWindow
            }
        }
        if ($null -ne $rep -and -not [string]::IsNullOrWhiteSpace([string]$Today)) {
            if (Get-Command -Name Save-AgentAutoReportSlot -ErrorAction SilentlyContinue) {
                Save-AgentAutoReportSlot -LocalDate $Today -Slot 'manual'
            }
        }
        if ($null -ne $Result) {
            $Result.ok = $true
            $Result.rep = $rep
        }
        return $rep
        } catch {
            if ($null -ne $Result) {
                $Result.ok = $false
                $Result.error = [string]$_.Exception.Message
            }
            throw
        }
    }
    $rs = [runspacefactory]::CreateRunspace()
    $rs.ApartmentState = [System.Threading.ApartmentState]::MTA
    $rs.Open()
    $ps = [PowerShell]::Create()
    $ps.Runspace = $rs
    [void]$ps.AddScript($worker.ToString()).AddArgument($root).AddArgument($today).AddArgument($sync)
    $sync.ps = $ps
    $sync.handle = $ps.BeginInvoke()
    Write-AgentHost -Message 'Analyzing and generating the daily report. Please wait...'

    $wait = New-Object System.Windows.Forms.Form
    $wait.Text = 'Generate and open daily report'
    $wait.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
    $wait.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedDialog
    $wait.MaximizeBox = $false
    $wait.MinimizeBox = $false
    $wait.TopMost = $true
    $wait.Size = New-Object System.Drawing.Size(500, 210)
    $wait.ShowInTaskbar = $true
    $lbl = New-Object System.Windows.Forms.Label
    $lbl.AutoSize = $false
    $lbl.Location = New-Object System.Drawing.Point(16, 16)
    $lbl.Size = New-Object System.Drawing.Size(450, 100)
    $lbl.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
    $lbl.Text = "Analyzing and generating the daily report. Please wait...`r`nElapsed 0 seconds, about ${budgetSec} seconds left`r`n(a locally assembled report will not be used instead)"
    $wait.Controls.Add($lbl)
    $btn = New-Object System.Windows.Forms.Button
    $btn.Text = 'Cancel'
    $btn.Size = New-Object System.Drawing.Size(88, 28)
    $btn.Location = New-Object System.Drawing.Point(378, 130)
    $wait.AcceptButton = $null
    $wait.CancelButton = $btn
    $btn.Add_Click({
        $sync.cancelled = $true
        if (-not $wait.IsDisposed) { $wait.Close() }
    }) | Out-Null
    $wait.Controls.Add($btn)
    $sync.form = $wait
    $sync.label = $lbl
    $timer = New-Object System.Windows.Forms.Timer
    $timer.Interval = 250
    $timer.Add_Tick({
        try {
            $h = $sync.handle
            if (($null -ne $h -and $h.IsCompleted) -or $sync.cancelled) {
                $timer.Stop()
                if (-not $wait.IsDisposed) { $wait.Close() }
                return
            }
            $sec = [int][Math]::Floor($sync.sw.Elapsed.TotalSeconds)
            $left = [Math]::Max(0, ([int]$sync.budgetSec) - $sec)
            if ($sec -ge [int]$sync.budgetSec) {
                $sync.error = 'Generating the daily report timed out (90 seconds). DeepSeek did not return in time. The run was stopped and was not left hanging. Try again later.'
                $timer.Stop()
                try { if ($null -ne $sync.ps) { $sync.ps.Stop() } } catch { }
                if (-not $wait.IsDisposed) { $wait.Close() }
                return
            }
            if ($left -le 0) {
                $lbl.Text = "Analyzing and generating the daily report. Please wait...`r`nElapsed ${sec} seconds, still waiting for DeepSeek`r`n(a locally assembled report will not be used instead)"
            } else {
                $lbl.Text = "Analyzing and generating the daily report. Please wait...`r`nElapsed ${sec} seconds, about ${left} seconds left`r`n(a locally assembled report will not be used instead)"
            }
        } catch { }
    })
    $wait.Add_FormClosing({
        if ($null -eq $sync.handle -or -not $sync.handle.IsCompleted) {
            if ([string]::IsNullOrWhiteSpace([string]$sync.error)) {
                $sync.cancelled = $true
            }
        }
    })
    try {
        $timer.Start()
        [void]$wait.ShowDialog()
    } finally {
        try { $timer.Stop(); $timer.Dispose() } catch { }
        try { if (-not $wait.IsDisposed) { $wait.Dispose() } } catch { }
    }

    $unwrapError = {
        param($Exception, $Fallback)
        $msg = [string]$Fallback
        $cur = $Exception
        while ($null -ne $cur) {
            $m = [string]$cur.Message
            if (-not [string]::IsNullOrWhiteSpace($m)) {
                # Unwrap PowerShell's localized exception wrapper.
                # The first pattern matches zh-CN Windows (发生异常). The second matches en-US Windows.
                if ($m -match '发生异常[：:]\s*[""“”]?(?<inner>.+?)[""“”]?\s*$' -or $m -match 'Exception calling .+ with .+ argument\(s\)\s*:\s*[""]?(?<inner>.+?)[""]?\s*$') {
                    $inner = [string]$Matches['inner']
                    if (-not [string]::IsNullOrWhiteSpace($inner)) { $msg = $inner.Trim() }
                } elseif ($m -notmatch 'EndInvoke' -and $m -notmatch '使用.+参数调用' -and $m -notmatch 'Exception calling') {
                    $msg = $m
                }
            }
            $cur = $cur.InnerException
        }
        if ([string]::IsNullOrWhiteSpace($msg) -and $null -ne $Exception) { $msg = [string]$Exception.Message }
        return $msg
    }
    $rep = $sync.rep
    if ($sync.cancelled -and $null -ne $sync.handle -and -not $sync.handle.IsCompleted) {
        try { $ps.Stop() } catch { }
    }
    try {
        if ($null -ne $sync.handle) {
            $outs = $null
            try { $outs = $ps.EndInvoke($sync.handle) } catch [System.Management.Automation.PipelineStoppedException] {
                if ([string]::IsNullOrWhiteSpace([string]$sync.error) -and -not $sync.cancelled) {
                    $sync.error = 'Daily report generation was stopped.'
                }
            }
            if ($null -eq $rep -and $null -ne $outs -and $outs.Count -gt 0) {
                $last = $outs[$outs.Count - 1]
                if ($null -ne $last) { $rep = $last }
            }
        }
    } catch {
        if ([string]::IsNullOrWhiteSpace([string]$sync.error)) {
            $sync.error = [string](& $unwrapError $_.Exception '')
        }
    }
    if ([string]::IsNullOrWhiteSpace([string]$sync.error) -and $null -ne $ps.Streams -and $null -ne $ps.Streams.Error -and $ps.Streams.Error.Count -gt 0) {
        $err0 = $ps.Streams.Error[0]
        $ex0 = $null
        if ($null -ne $err0 -and $null -ne $err0.Exception) { $ex0 = $err0.Exception }
        $sync.error = [string](& $unwrapError $ex0 ([string]$err0))
    }
    try { $ps.Dispose() } catch { }
    try { $rs.Close(); $rs.Dispose() } catch { }

    if ($null -ne $rep) {
        Write-AgentHost -Message ('Report generated: {0}  path: {1}' -f $rep.report_id, $rep.path)
        if (Get-Command -Name Start-AgentScoreWindowForReport -ErrorAction SilentlyContinue) {
            $rid = [string]$rep.report_id
            if ([string]::IsNullOrWhiteSpace($rid)) { $rid = 'latest' }
            Start-AgentScoreWindowForReport -ReportId $rid
        }
        return
    }
    if ($sync.cancelled -and [string]::IsNullOrWhiteSpace([string]$sync.error)) {
        Write-AgentHost -Message 'Daily report generation was cancelled.'
        return
    }
    $err = [string]$sync.error
    if ([string]::IsNullOrWhiteSpace($err)) { $err = 'Failed to generate the daily report: unknown error.' }
    Write-AgentHost -Level 'WARN' -Message ('Failed to generate the daily report: {0}' -f $err)
    [void][System.Windows.Forms.MessageBox]::Show(
        ('Failed to generate the daily report: {0}' -f $err),
        'Generate and open daily report',
        [System.Windows.Forms.MessageBoxButtons]::OK,
        [System.Windows.Forms.MessageBoxIcon]::Error
    )
}

function Invoke-AgentOpenReportAtLogonCommand {
    $opened = $null
    if (Get-Command -Name Invoke-AgentOpenYesterdaysScoreWindowIfNewDay -ErrorAction SilentlyContinue) {
        $opened = Invoke-AgentOpenYesterdaysScoreWindowIfNewDay
    }
    $reason = ''
    $skipped = $true
    if ($null -ne $opened) {
        $reason = [string](Get-AgentProperty -Object $opened -Name 'reason' -Default '')
        $skipped = [bool](Get-AgentProperty -Object $opened -Name 'skipped' -Default $true)
    }
    if ($skipped -and $reason -eq 'no-yesterday-report') {
        try {
            Start-AgentScoreWindowForReport -ReportId 'latest'
            Write-AgentHost -Message 'Yesterday''s daily report was not found. Opened the most recent one.'
        } catch {
            Write-AgentHost -Level 'WARN' -Message ('No daily report can be opened: {0}' -f $_.Exception.Message)
        }
    }
}

$cmd = $Command
if ([string]::IsNullOrWhiteSpace($cmd)) { $cmd = 'Help' }
$cmdNorm = $cmd.Trim()

try {
    switch -Regex ($cmdNorm) {
        '^(?i)help|\?$' { Show-AgentHelp; break }
        '^(?i)selftest$' {
            # SelfTest manages its own temp directory. Loading the modules is enough here.
            $script:AgentNoWin32 = $true
            $code = Invoke-AgentSelfTest
            if ($code -ne 0) { exit $code }
            break
        }
        '^(?i)init$' {
            Initialize-AgentRuntime
            Invoke-AgentLocked -Script { Initialize-AgentData -Whitelist $Whitelist }
            Write-AgentHost -Message 'Initialization finished.'
            break
        }
        '^(?i)start$' { Invoke-AgentStart; break }
        '^(?i)status$' {
            Initialize-AgentRuntime
            $view = Get-AgentStatusView
            Write-Host (ConvertTo-AgentJson -Value $view)
            if (Get-Command -Name Show-AgentDeepSeekStatus -ErrorAction SilentlyContinue) {
                Show-AgentDeepSeekStatus
            }
            break
        }
        '^(?i)deepseekstatus$' {
            Initialize-AgentRuntime
            Show-AgentDeepSeekStatus
            break
        }
        '^(?i)observe$' {
            Initialize-AgentRuntime
            $r = Invoke-AgentLocked -Script { Invoke-AgentObserve -SkipWin32:$NoWin32 }
            Write-AgentHost -Message 'Observe finished (if no whitelist is configured, a full-disk scan is skipped).'
            break
        }
        '^(?i)watch$' {
            Initialize-AgentRuntime
            Write-AgentHost -Level 'WARN' -Message 'Watch needs this window to stay open. When you are done, press Ctrl+C or q. Do not register it as a sign-in task. For the everyday schedule, use Once.'
            Invoke-AgentWatch -IntervalSeconds $IntervalSeconds
            break
        }
        '^(?i)once$' {
            Initialize-AgentRuntime
            $onceResult = Invoke-AgentScheduledOnce -SkipWin32:$NoWin32
            if ($null -ne $onceResult) {
                Write-AgentHost -Message ('Once finished: {0}' -f [string](Get-AgentProperty -Object $onceResult -Name 'reason' -Default 'done'))
            }
            break
        }
        '^(?i)generatereport$' {
            Initialize-AgentRuntime
            Invoke-AgentGenerateReportCommand
            break
        }
        '^(?i)openreportatlogon$' {
            Initialize-AgentRuntime
            Invoke-AgentOpenReportAtLogonCommand
            break
        }
        '^(?i)report$' {
            Initialize-AgentRuntime
            $rep = Invoke-AgentLocked -Script { New-AgentDailyReport -LocalDate $Date }
            Write-AgentHost -Message ('Report generated: {0}  path: {1}' -f $rep.report_id, $rep.path)
            Write-AgentHost -Message $rep.message
            if (Get-Command -Name Invoke-AgentDeepSeekRecapIfAllowed -ErrorAction SilentlyContinue) {
                $flash = Invoke-AgentDeepSeekRecapIfAllowed -Report $rep
                if ($flash -and [bool]$flash.sent) {
                    Write-AgentHost -Message ('DeepSeek recap: {0}' -f (Protect-DeepSeekText -Text ([string]$flash.message)))
                } else {
                    Write-AgentHost -Message ([string]$flash.message)
                }
            }
            break
        }
        '^(?i)scoreui$' {
            Initialize-AgentRuntime
            $rid = $ReportId
            if ([string]::IsNullOrWhiteSpace($rid)) { $rid = 'latest' }
            if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
                Start-AgentScoreWindowForReport -ReportId $rid
                break
            }
            Show-AgentScoreWindow -ReportId $rid
            break
        }
        '^(?i)score$' {
            Initialize-AgentRuntime
            $rid = $ReportId
            if ([string]::IsNullOrWhiteSpace($rid)) { $rid = 'latest' }
            $res = Invoke-AgentLocked -Script { Submit-AgentScore -ReportId $rid -Scores $Scores }
            Write-AgentHost -Message ('Score result: {0}  state: {1}  {2}' -f $res.result, $res.state, $res.message)
            break
        }
        '^(?i)remember$' {
            Initialize-AgentRuntime
            if ([string]::IsNullOrWhiteSpace($Text)) { throw 'Remember requires -Text' }
            $mem = Invoke-AgentLocked -Script { Add-AgentMemory -Text $Text -Type $Type }
            Write-AgentHost -Message ('Memory written {0}' -f $mem.memory_id)
            break
        }
        '^(?i)query$' {
            Initialize-AgentRuntime
            $hits = Search-AgentMemoryAndEvents -Text $Text
            Write-Host (ConvertTo-AgentJson -Value $hits)
            break
        }
        '^(?i)correct$' {
            Initialize-AgentRuntime
            if ([string]::IsNullOrWhiteSpace($MemoryId) -or [string]::IsNullOrWhiteSpace($Text)) {
                throw 'Correct requires -MemoryId and -Text'
            }
            $c = Invoke-AgentLocked -Script { Add-AgentCorrection -MemoryId $MemoryId -Text $Text }
            Write-AgentHost -Message ('Correction written {0}' -f $c.memory_id)
            break
        }
        '^(?i)pause$' {
            Initialize-AgentRuntime
            $r = Invoke-AgentLocked -Script { Invoke-AgentPause }
            Write-AgentHost -Message $r.message
            break
        }
        '^(?i)resume$' {
            Initialize-AgentRuntime
            $r = Invoke-AgentLocked -Script { Invoke-AgentResume }
            Write-AgentHost -Message $r.message
            break
        }
        '^(?i)panel|controlpanel$' {
            Initialize-AgentRuntime
            if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
                Start-AgentControlPanel
                break
            }
            Show-AgentControlPanel
            break
        }

        '^(?i)wake$' {
            Initialize-AgentRuntime
            $r = Invoke-AgentLocked -Script { Invoke-AgentWake }
            Write-AgentHost -Message $r.message
            break
        }
        '^(?i)mcpstatus$' {
            Initialize-AgentRuntime
            $view = Invoke-AgentMcpStatusCommand
            Write-Host (ConvertTo-AgentJson -Value $view)
            break
        }
        '^(?i)mcplist$' {
            Initialize-AgentRuntime
            $tools = Invoke-AgentMcpListCommand -Name $Name
            Write-Host (ConvertTo-AgentJson -Value $tools)
            break
        }
        '^(?i)memory$' {
            Initialize-AgentRuntime
            if (Get-Command -Name Show-AgentMemory -ErrorAction SilentlyContinue) {
                Show-AgentMemory -Topic $Topic -Kind $Kind
            } else {
                Show-AgentCoreMemory -Topic $Topic
            }
            break
        }
        default {
            Write-AgentHost -Level 'WARN' -Message ('Unknown command: {0}' -f $Command)
            Show-AgentHelp
            exit 1
        }
    }
} catch {
    Write-Host ('[ERROR] ' + $_.Exception.Message)
    [IO.File]::WriteAllText('D:\TCortana\_put_auto\last_err.txt', ($_.ScriptStackTrace + [Environment]::NewLine + $_.Exception.ToString()), (New-Object System.Text.UTF8Encoding $true))
    exit 1
}

