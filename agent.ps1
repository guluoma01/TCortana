#Requires -Version 5.1
<#
.SYNOPSIS
  本地智能体 v1 的命令行入口。
.DESCRIPTION
  加载 lib 模块，支持 Help / Start / Status / Score / Wake / SelfTest 等。
  Start 不会开启持续监视，也不会启用 DeepSeek。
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
# 使用 $PSScriptRoot，避免 Windows PowerShell 5.1 中 Split-Path -LiteralPath -Parent 的参数集问题。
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
        throw ('缺少模块：{0}' -f $path)
    }
    . $path
}

function Show-AgentHelp {
    Write-Host @'
本地智能体 v1

用法（只改这一次进程的执行策略）：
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
  powershell -NoProfile -ExecutionPolicy Bypass -File .\agent.ps1 -Command Memory -Topic 习惯
  powershell -NoProfile -ExecutionPolicy Bypass -File .\agent.ps1 -Command Memory -Kind world
  powershell -NoProfile -ExecutionPolicy Bypass -File .\agent.ps1 -Command Memory -Kind world -Topic 行事原则

命令：Help, Init, Start, Status, Observe, Watch, Once, Report, GenerateReport, OpenReportAtLogon, Score, ScoreUi, Remember, Query, Correct, Memory, Pause, Resume, Wake, SelfTest, DeepSeekStatus, McpStatus, McpList, Panel

Start：如需要则初始化，然后显示状态。不会启动 Watch，也不会调用 DeepSeek，也不会启动 MCP 服务器。
Watch：仅在你明确手动运行时前台采样，用 Ctrl+C 或 q 结束。不要让它在后台一直开着。
Once：按 config.json 里的固定时刻做一次到期工作（长期记忆、世界观长文、到期的照片评分）后退出，不生成日报，不循环、不常驻。日报只通过 GenerateReport（桌面按钮）生成。计划任务只应调用 Once。
Panel：打开四个按钮的按需窗口（生成报告、更新个人长期记忆、更新世界观、生成身材管理报告）。只在点击按钮时工作，关闭窗口即退出。不启动 Watch，不注册计划任务。
GenerateReport：在 DeepSeek 可用时段分析并生成当天 AI 日报，然后打开。具体可用时段以 config.json 的 schedule.deepseek_call_windows 为准（示例见 config.example.json）；时段外只提示并可选打开已有日报，不用本地拼凑代替。桌面按钮调用此命令，一次运行后退出。
OpenReportAtLogon：开机时一次性打开昨天或最近的日报后退出，不生成报告，不循环。仅供开机计划任务使用。
SelfTest：只用临时目录和合成夹具，不扫描真实 journal，不访问网络，不启动真实 MCP 服务器，也不打印密钥。
DeepSeekStatus：查看适配器门槛（启用、窗口、是否具备密钥），不打印密钥，本身不发请求。
McpStatus / McpList：查看 MCP 状态或已启动服务器的工具列表。mcp.enabled 必须保持 false，关闭时拒绝或空操作，不会拉起服务器。

个人日志、工作笔记与窗口标题采集以本目录的 config.json 为准（config.example.json 仍是更安全的默认关闭模板）。MCP 保持关闭。日常计划任务使用 Once，不在开机后持续运行 Watch。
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
    Write-AgentHost -Message '程序已启动。未开启持续监视，也未启动 MCP 服务器。DeepSeek 是否可调用见当前配置与空闲窗口，Start 本身不会发请求。'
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
        $msg = "现在不在 DeepSeek 可用时段，无法分析并生成日报。`r`n`r`n可用时段以本机 config.json 中 schedule.deepseek_call_windows 为准（时区见 schedule.timezone）。`r`n请在配置的时段再双击这个按钮。不会改用本地拼凑报告代替。`r`n`r`n要先打开已有的最近一份日报吗？"
        $choice = [System.Windows.Forms.MessageBox]::Show(
            $msg,
            '生成并打开日报',
            [System.Windows.Forms.MessageBoxButtons]::YesNo,
            [System.Windows.Forms.MessageBoxIcon]::Information
        )
        if ($choice -eq [System.Windows.Forms.DialogResult]::Yes) {
            try {
                Start-AgentScoreWindowForReport -ReportId 'latest'
            } catch {
                [void][System.Windows.Forms.MessageBox]::Show(
                    '没有找到已有日报。请在可用时段再生成。',
                    '生成并打开日报',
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
            if (-not (Test-Path -LiteralPath $path)) { throw ('缺少模块：{0}' -f $path) }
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
    Write-AgentHost -Message '正在分析并生成日报，请稍候…'

    $wait = New-Object System.Windows.Forms.Form
    $wait.Text = '生成并打开日报'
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
    $lbl.Text = "正在分析并生成日报，请稍候…`r`n已用时 0 秒，预计剩余约 ${budgetSec} 秒`r`n（不会改用本地拼凑报告）"
    $wait.Controls.Add($lbl)
    $btn = New-Object System.Windows.Forms.Button
    $btn.Text = '取消'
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
                $sync.error = '生成日报超时（90秒）。DeepSeek 没有在时限内返回结果，已中止，没有继续挂起。请稍后再试。'
                $timer.Stop()
                try { if ($null -ne $sync.ps) { $sync.ps.Stop() } } catch { }
                if (-not $wait.IsDisposed) { $wait.Close() }
                return
            }
            if ($left -le 0) {
                $lbl.Text = "正在分析并生成日报，请稍候…`r`n已用时 ${sec} 秒，仍在等待 DeepSeek 返回`r`n（不会改用本地拼凑报告）"
            } else {
                $lbl.Text = "正在分析并生成日报，请稍候…`r`n已用时 ${sec} 秒，预计剩余约 ${left} 秒`r`n（不会改用本地拼凑报告）"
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
                if ($m -match '发生异常[：:]\s*[""“”]?(?<inner>.+?)[""“”]?\s*$') {
                    $inner = [string]$Matches['inner']
                    if (-not [string]::IsNullOrWhiteSpace($inner)) { $msg = $inner.Trim() }
                } elseif ($m -notmatch 'EndInvoke' -and $m -notmatch '使用.+参数调用') {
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
                    $sync.error = '生成日报已中止。'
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
        Write-AgentHost -Message ('报告已生成：{0}  路径：{1}' -f $rep.report_id, $rep.path)
        if (Get-Command -Name Start-AgentScoreWindowForReport -ErrorAction SilentlyContinue) {
            $rid = [string]$rep.report_id
            if ([string]::IsNullOrWhiteSpace($rid)) { $rid = 'latest' }
            Start-AgentScoreWindowForReport -ReportId $rid
        }
        return
    }
    if ($sync.cancelled -and [string]::IsNullOrWhiteSpace([string]$sync.error)) {
        Write-AgentHost -Message '已取消生成日报。'
        return
    }
    $err = [string]$sync.error
    if ([string]::IsNullOrWhiteSpace($err)) { $err = '生成日报失败：未知错误。' }
    Write-AgentHost -Level 'WARN' -Message ('生成日报失败：{0}' -f $err)
    [void][System.Windows.Forms.MessageBox]::Show(
        ('生成日报失败：{0}' -f $err),
        '生成并打开日报',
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
            Write-AgentHost -Message '未找到昨天的日报，已打开最近一份。'
        } catch {
            Write-AgentHost -Level 'WARN' -Message ('没有可打开的日报：{0}' -f $_.Exception.Message)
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
            # 自测自己管理临时目录，先加载模块即可。
            $script:AgentNoWin32 = $true
            $code = Invoke-AgentSelfTest
            if ($code -ne 0) { exit $code }
            break
        }
        '^(?i)init$' {
            Initialize-AgentRuntime
            Invoke-AgentLocked -Script { Initialize-AgentData -Whitelist $Whitelist }
            Write-AgentHost -Message '初始化完成。'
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
            Write-AgentHost -Message 'Observe 完成（若未配置白名单则跳过全盘扫描）。'
            break
        }
        '^(?i)watch$' {
            Initialize-AgentRuntime
            Write-AgentHost -Level 'WARN' -Message 'Watch 需要你一直开着这个窗口。结束后请 Ctrl+C 或按 q。不要注册成开机任务。日常定时请用 Once。'
            Invoke-AgentWatch -IntervalSeconds $IntervalSeconds
            break
        }
        '^(?i)once$' {
            Initialize-AgentRuntime
            $onceResult = Invoke-AgentScheduledOnce -SkipWin32:$NoWin32
            if ($null -ne $onceResult) {
                Write-AgentHost -Message ('Once 结束：{0}' -f [string](Get-AgentProperty -Object $onceResult -Name 'reason' -Default 'done'))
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
            Write-AgentHost -Message ('报告已生成：{0}  路径：{1}' -f $rep.report_id, $rep.path)
            Write-AgentHost -Message $rep.message
            if (Get-Command -Name Invoke-AgentDeepSeekRecapIfAllowed -ErrorAction SilentlyContinue) {
                $flash = Invoke-AgentDeepSeekRecapIfAllowed -Report $rep
                if ($flash -and [bool]$flash.sent) {
                    Write-AgentHost -Message ('DeepSeek 复盘：{0}' -f (Protect-DeepSeekText -Text ([string]$flash.message)))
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
            Write-AgentHost -Message ('评分结果：{0}  状态：{1}  {2}' -f $res.result, $res.state, $res.message)
            break
        }
        '^(?i)remember$' {
            Initialize-AgentRuntime
            if ([string]::IsNullOrWhiteSpace($Text)) { throw 'Remember 需要 -Text' }
            $mem = Invoke-AgentLocked -Script { Add-AgentMemory -Text $Text -Type $Type }
            Write-AgentHost -Message ('已写入记忆 {0}' -f $mem.memory_id)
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
                throw 'Correct 需要 -MemoryId 与 -Text'
            }
            $c = Invoke-AgentLocked -Script { Add-AgentCorrection -MemoryId $MemoryId -Text $Text }
            Write-AgentHost -Message ('已写入纠正 {0}' -f $c.memory_id)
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
            Write-AgentHost -Level 'WARN' -Message ('未知命令：{0}' -f $Command)
            Show-AgentHelp
            exit 1
        }
    }
} catch {
    Write-Host ('[ERROR] ' + $_.Exception.Message)
    [IO.File]::WriteAllText('D:\TCortana\_put_auto\last_err.txt', ($_.ScriptStackTrace + [Environment]::NewLine + $_.Exception.ToString()), (New-Object System.Text.UTF8Encoding $true))
    exit 1
}

