#Requires -Version 5.1
# Synthetic-fixture self-test. It does not scan a real journal, reach the network, call DeepSeek, or start Watch.

function Invoke-AgentSelfTest {
    $script:SelfPass = 0
    $script:SelfFail = 0
    $failed = New-Object System.Collections.Generic.List[string]

    function Assert-Case {
        param([string]$Name, [bool]$Cond, [string]$Detail)
        if ($Cond) {
            $script:SelfPass++
            Write-AgentHost -Message ('PASS {0}' -f $Name)
        } else {
            $script:SelfFail++
            [void]$failed.Add($Name)
            Write-AgentHost -Level 'FAIL' -Message ('FAIL {0} {1}' -f $Name, $Detail)
        }
    }

    $root = $script:AgentRoot
    $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('TCortana-selftest-' + [guid]::NewGuid().ToString('N'))
    $dataDir = Join-Path $tempRoot 'data'
    $fxDir = Join-Path $tempRoot 'fx'
    $wlDir = Join-Path $fxDir 'whitelist'
    [void][System.IO.Directory]::CreateDirectory($wlDir)
    [void][System.IO.Directory]::CreateDirectory((Join-Path $fxDir 'outside'))
    $notePath = Join-Path $wlDir 'note.txt'
    [System.IO.File]::WriteAllText($notePath, "hello selftest`n", (Get-AgentUtf8 -Bom))
    $secretPath = Join-Path $wlDir '.env'
    [System.IO.File]::WriteAllText($secretPath, "SECRET=1`n", (Get-AgentUtf8))
    $outPath = Join-Path (Join-Path $fxDir 'outside') 'should-not-see.txt'
    [System.IO.File]::WriteAllText($outPath, "outside`n", (Get-AgentUtf8))

    $icsDir = Join-Path $dataDir 'ics'
    [void][System.IO.Directory]::CreateDirectory($icsDir)
    $cfgPath = Join-Path $tempRoot 'config.json'
    $cfgMap = [ordered]@{
        timezone = 'Asia/Shanghai'
        dataDir = $dataDir
        icsDir = $icsDir
        whitelistDirs = @($wlDir)
        allowWin32 = $false
        personal_journal = [ordered]@{ enabled = $false }
        work_notes = [ordered]@{ enabled = $false; file = 'Work Notes' }
        model = [ordered]@{ enabled = $false; status = 'pending'; allow_paid = $false }
        mcp = [ordered]@{ enabled = $false; servers = @() }
    }
    $cfgBytes = (Get-AgentUtf8 -Bom).GetBytes((ConvertTo-AgentJson -Value $cfgMap))
    [System.IO.File]::WriteAllBytes($cfgPath, $cfgBytes)
    $ics = @"
BEGIN:VCALENDAR
VERSION:2.0
PRODID:-//LocalAgent//SelfTest//EN
BEGIN:VEVENT
UID:selftest-cal-001
DTSTART;TZID=Asia/Shanghai:20261125T090000
DTEND;TZID=Asia/Shanghai:20261125T103000
SUMMARY:Write the weekly report
END:VEVENT
END:VCALENDAR
"@
    [System.IO.File]::WriteAllText((Join-Path $icsDir 'sample.ics'), $ics, (Get-AgentUtf8))

    $usage = Join-Path $fxDir 'app-usage.jsonl'
    $line = '{"source":"app_foreground","ts_start_utc":"2026-11-25T01:10:00.000Z","ts_end_utc":"2026-11-25T02:00:00.000Z","payload":{"process_name":"Code","is_idle":false},"confidence":0.8}' + "`n"
    [System.IO.File]::WriteAllText($usage, $line, (Get-AgentUtf8))

    $oldRoot = $script:AgentRoot
    $oldData = $script:AgentDataDir
    $oldCfg = $script:AgentConfig
    $exitCode = 1
    try {
        Initialize-AgentContext -DataDir $dataDir -ConfigPath $cfgPath -Whitelist @($wlDir) -NoWin32
        Invoke-AgentLocked -Script {
            Initialize-AgentData -Whitelist @($wlDir)
        }

        $st = Read-AgentState
        Assert-Case 'init-active' ([string]$st['state'] -eq 'active') ([string]$st['state'])

        Invoke-AgentLocked -Script {
            $null = Invoke-AgentObserve -SkipWin32 -FixtureEventsPath $usage
        }

        $events = Get-AgentEventList
        $hasCal = $false
        $hasApp = $false
        $hasSecret = $false
        $hasOutside = $false
        foreach ($e in @($events)) {
            $src = [string](Get-AgentProperty -Object $e -Name 'source')
            $blob = ConvertTo-AgentJson -Value $e
            if ($src -eq 'calendar_ics') { $hasCal = $true }
            if ($src -eq 'app_foreground') { $hasApp = $true }
            if ($blob.ToLowerInvariant().Contains('.env') -or $blob.Contains('SECRET=1')) { $hasSecret = $true }
            if ($blob.Contains('should-not-see')) { $hasOutside = $true }
        }
        Assert-Case 'ingest-ics' $hasCal ''
        Assert-Case 'ingest-fixture-app' $hasApp ''
        Assert-Case 'secret-excluded' (-not $hasSecret) 'secret path leaked'
        Assert-Case 'outside-not-indexed' (-not $hasOutside) 'outside whitelist leaked'

        $unauth = $false
        try {
            Assert-AgentPathAuthorized -PathText $outPath -Action 'selftest'
        } catch {
            $unauth = $true
        }
        Assert-Case 'reject-unauthorized-path' $unauth ''

        Invoke-AgentLocked -Script {
            $null = Add-AgentMemory -Text 'The weekly report is already fully done' -Type 'inference'
        }
        $mems = Get-ActiveMemories
        $wrongId = $null
        foreach ($m in @($mems)) {
            if ([string](Get-AgentProperty -Object $m -Name 'body') -eq 'The weekly report is already fully done') {
                $wrongId = [string](Get-AgentProperty -Object $m -Name 'memory_id')
            }
        }
        Assert-Case 'remember-wrong' (-not [string]::IsNullOrWhiteSpace($wrongId)) ''
        Invoke-AgentLocked -Script {
            $null = Add-AgentCorrection -MemoryId $wrongId -Text 'Whether the weekly report is done is unknown; there is only a calendar entry, so it must not be treated as done'
        }
        $hits = Search-AgentMemoryAndEvents -Text 'weekly report'
        $activeHasOld = $false
        $activeHasNew = $false
        $active = Get-ActiveMemories
        foreach ($m in @($active)) {
            $body = [string](Get-AgentProperty -Object $m -Name 'body')
            if ($body -eq 'The weekly report is already fully done') { $activeHasOld = $true }
            if ($body.Contains('must not be treated as done')) { $activeHasNew = $true }
        }
        Assert-Case 'correct-supersedes' ($activeHasNew -and -not $activeHasOld) ''

        $rep1 = $null
        Invoke-AgentLocked -Script {
            $script:SelfRep = New-AgentDailyReport -LocalDate '2026-11-25'
        }
        $rep1 = $script:SelfRep
        $repPath = [string]$rep1.path
        Assert-Case 'report-created' (Test-Path -LiteralPath $repPath) $repPath
        $md = [System.IO.File]::ReadAllText($repPath, (Get-AgentUtf8))
        Assert-Case 'report-has-event-id' ($md -match 'ev_') ''
        Assert-Case 'report-not-invent-done' (-not $md.Contains('The weekly report is already fully done')) 'superseded memory used'
        Assert-Case 'report-uses-correction' ($md.Contains('must not be treated as done')) ''

        $st = Read-AgentState
        Assert-Case 'pending-after-report' ([string]$st['state'] -eq 'pending_feedback') ([string]$st['state'])

        $blocked = $false
        try {
            Invoke-AgentLocked -Script { $null = New-AgentDailyReport -LocalDate '2026-11-25' }
        } catch { $blocked = $true }
        Assert-Case 'second-report-blocked' $blocked ''

        $obsBlocked = $false
        try {
            Invoke-AgentLocked -Script { $null = Invoke-AgentObserve -SkipWin32 }
        } catch { $obsBlocked = $true }
        Assert-Case 'observe-blocked-while-pending' $obsBlocked ''

        $score = $null
        Invoke-AgentLocked -Script {
            $script:SelfScore = Submit-AgentScore -ReportId 'latest' -Scores @(5, 5, 4)
        }
        $score = $script:SelfScore
        Assert-Case 'score-positive-continue' ([string]$score.result -eq 'settled_continue') ([string]$score.result)
        $st = Read-AgentState
        Assert-Case 'active-after-positive' ([string]$st['state'] -eq 'active') ([string]$st['state'])

        Invoke-AgentLocked -Script {
            $script:SelfScore2 = Submit-AgentScore -ReportId 'latest' -Scores @(5, 5, 4)
        }
        Assert-Case 'score-idempotent' ([string]$script:SelfScore2.result -eq 'idempotent') ([string]$script:SelfScore2.result)

        Invoke-AgentLocked -Script {
            $script:SelfRep2 = New-AgentDailyReport -LocalDate '2026-11-26'
        }
        Invoke-AgentLocked -Script {
            $script:SelfScoreBad = Submit-AgentScore -ReportId 'latest' -Scores @(2, 2, 2)
        }
        Assert-Case 'score-negative-dead' ([string]$script:SelfScoreBad.state -eq 'dead') ([string]$script:SelfScoreBad.state)

        $noRevive = $false
        Invoke-AgentLocked -Script {
            $script:SelfScoreRev = Submit-AgentScore -ReportId ([string]$script:SelfRep2.report_id) -Scores @(5, 5, 5)
        }
        $rev = $script:SelfScoreRev
        if ([string]$rev.result -eq 'corrected_no_revive' -or [string]$rev.state -eq 'dead') { $noRevive = $true }
        $st = Read-AgentState
        if ([string]$st['state'] -eq 'dead') { $noRevive = $true }
        Assert-Case 'dead-no-auto-revive' $noRevive ([string]$rev.result)

        Invoke-AgentLocked -Script {
            $script:SelfWake = Invoke-AgentWake
        }
        Assert-Case 'wake-active' ([string]$script:SelfWake.state -eq 'active') ([string]$script:SelfWake.state)
        Assert-Case 'wake-new-epoch' ([int]$script:SelfWake.epoch -ge 2) ([string]$script:SelfWake.epoch)

        $paths = Get-AgentPaths
        Assert-Case 'report-locatable' (Test-Path -LiteralPath $repPath) $repPath
        Assert-Case 'data-not-real-journal' (-not (Test-AgentPathUnder -Child $paths.DataDir -Parent 'C:\Users')) $paths.DataDir

        # A truncated line must not crash the reader
        $evPath = $paths.Events
        $fs = [System.IO.File]::Open($evPath, [System.IO.FileMode]::Append, [System.IO.FileAccess]::Write, [System.IO.FileShare]::Read)
        try {
            $bad = (Get-AgentUtf8).GetBytes("{incomplete")
            $fs.Write($bad, 0, $bad.Length)
        } finally { $fs.Dispose() }
        $readOk = $false
        try {
            $null = Get-AgentEventList
            $readOk = $true
        } catch { $readOk = $false }
        Assert-Case 'jsonl-truncated-line-tolerated' $readOk ''

        # --- MCP: off by default, and the local mock does not reach the network or start a real browser ---
        $exPath = Join-Path $root 'config.example.json'
        $exOk = $false
        $exDetail = $exPath
        if (Test-Path -LiteralPath $exPath) {
            $exObj = ConvertFrom-AgentJson -Text ([System.IO.File]::ReadAllText($exPath, (Get-AgentUtf8)))
            $pj = Get-AgentProperty -Object $exObj -Name 'personal_journal'
            $pjDir = [string](Get-AgentProperty -Object $pj -Name 'directory' -Default '')
            $daily = [string](Get-AgentProperty -Object $exObj -Name 'machine_logs_dir' -Default '')
            $reports = [string](Get-AgentProperty -Object $exObj -Name 'reports_dir' -Default '')
            $wn = Get-AgentProperty -Object $exObj -Name 'work_notes'
            $wnFile = [string](Get-AgentProperty -Object $wn -Name 'file' -Default '')
            $wnEn = [bool](Get-AgentProperty -Object $wn -Name 'enabled' -Default $true)
            $md = Get-AgentProperty -Object $exObj -Name 'model'
            $mdEn = [bool](Get-AgentProperty -Object $md -Name 'enabled' -Default $true)
            $mcpEx = Get-AgentProperty -Object $exObj -Name 'mcp'
            $mcpEn = [bool](Get-AgentProperty -Object $mcpEx -Name 'enabled' -Default $true)
            $onD = ($pjDir -eq 'D:\TCortana\journal' -and $daily -eq 'D:\TCortana\daily' -and $reports -eq 'D:\TCortana\reports')
            $notUserC = ($pjDir.StartsWith('C:\Users\') -eq $false -and $daily.StartsWith('C:\Users\') -eq $false -and $reports.StartsWith('C:\Users\') -eq $false)
            $exOk = $onD -and $notUserC -and (-not $wnEn) -and ($wnFile -eq 'Work Notes') -and (-not $mdEn) -and (-not $mcpEn)
            $exDetail = ('journal={0} daily={1} reports={2} mcp={3}' -f $pjDir, $daily, $reports, $mcpEn)
        }
        Assert-Case 'config-example-paths-on-d' $exOk $exDetail

        $disStatus = Invoke-AgentMcpStatusCommand
        Assert-Case 'mcp-disabled-status' ((-not [bool]$disStatus.enabled) -and ([int]$disStatus.running_count -eq 0)) ([string]$disStatus.message)

        $listRefused = $false
        try {
            $null = Invoke-AgentMcpListCommand -Name 'filesystem'
        } catch {
            $listRefused = ($_.Exception.Message -match 'MCP')
        }
        Assert-Case 'mcp-disabled-list-refuses' $listRefused ''

        $startRefused = $false
        try {
            $null = Start-AgentMcpSession -Name 'should-not-start' -Command 'node' -ArgumentList @('-e', 'process.exit(1)')
        } catch {
            $startRefused = ($_.Exception.Message -match 'MCP')
        }
        Assert-Case 'mcp-disabled-start-refuses' $startRefused ''
        Assert-Case 'mcp-disabled-no-session' ((Get-AgentMcpStatusView).running_count -eq 0) ''

        $script:AgentConfig['mcp'] = [ordered]@{ enabled = $true; servers = @() }
        $idleView = Get-AgentMcpStatusView
        Assert-Case 'mcp-enabled-but-not-auto-started' ([int]$idleView.running_count -eq 0) ([string]$idleView.running_count)

        $hostExe = Get-AgentHostExecutable
        $mockPath = Join-Path $root (Join-Path 'fixtures' 'mcp-mock-server.ps1')
        $mockReady = (-not [string]::IsNullOrWhiteSpace($hostExe)) -and (Test-Path -LiteralPath $mockPath)
        Assert-Case 'mcp-mock-fixture-present' $mockReady ('host=' + [string]$hostExe)

        if ($mockReady) {
            $callLog = Join-Path $tempRoot 'mcp-mock-calls.log'
            $oldCall = $env:LOCAL_AGENT_MCP_MOCK_CALL_LOG
            $env:LOCAL_AGENT_MCP_MOCK_CALL_LOG = $callLog
            $mockArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $mockPath)
            try {
                $sess = Start-AgentMcpSession -Name 'mock' -Command $hostExe -ArgumentList $mockArgs -WorkingDirectory $tempRoot
                Assert-Case 'mcp-mock-initialize' ([bool]$sess.Initialized) ''

                $tools = Get-AgentMcpTools -Session $sess
                $toolNames = New-Object System.Collections.Generic.List[string]
                foreach ($tool in @($tools)) {
                    [void]$toolNames.Add([string](Get-AgentProperty -Object $tool -Name 'name'))
                }
                $hasEcho = $toolNames.Contains('echo')
                $hasRead = $toolNames.Contains('read_file')
                Assert-Case 'mcp-mock-tools-list' ($hasEcho -and $hasRead) (($toolNames -join ','))

                $echoResult = Invoke-AgentMcpTool -Session $sess -ToolName 'echo' -Arguments ([ordered]@{ text = 'ping-selftest' })
                $echoBlob = ConvertTo-AgentJson -Value $echoResult
                Assert-Case 'mcp-mock-tools-call-echo' ($echoBlob.Contains('ping-selftest')) $echoBlob

                $outsideBlocked = $false
                try {
                    $null = Invoke-AgentMcpTool -Session $sess -ToolName 'read_file' -Arguments ([ordered]@{ path = $outPath })
                } catch {
                    $outsideBlocked = $true
                }
                Assert-Case 'mcp-pathpolicy-blocks-outside' $outsideBlocked ''

                $secretBlocked = $false
                try {
                    $null = Invoke-AgentMcpTool -Session $sess -ToolName 'read_file' -Arguments ([ordered]@{ path = $secretPath })
                } catch {
                    $secretBlocked = $true
                }
                Assert-Case 'mcp-pathpolicy-blocks-secret' $secretBlocked ''

                $allowResult = Invoke-AgentMcpTool -Session $sess -ToolName 'read_file' -Arguments ([ordered]@{ path = $notePath })
                $allowBlob = ConvertTo-AgentJson -Value $allowResult
                Assert-Case 'mcp-pathpolicy-allows-whitelist' ($allowBlob.Contains('mock-read:')) $allowBlob

                $callText = ''
                if (Test-Path -LiteralPath $callLog) {
                    $callText = [System.IO.File]::ReadAllText($callLog, (Get-AgentUtf8))
                }
                $outsideLeaked = $callText.Contains('should-not-see') -or $callText.Contains($outPath)
                $secretLeaked = $callText.Contains('.env') -or $callText.Contains($secretPath)
                $allowLogged = $callText.Contains('read_file') -and $callText.Contains('note.txt')
                Assert-Case 'mcp-pathpolicy-no-outside-call' ((-not $outsideLeaked) -and (-not $secretLeaked) -and $allowLogged) $callText
            } finally {
                Stop-AgentMcpAll
                if ($null -eq $oldCall) {
                    Remove-Item Env:LOCAL_AGENT_MCP_MOCK_CALL_LOG -ErrorAction SilentlyContinue
                } else {
                    $env:LOCAL_AGENT_MCP_MOCK_CALL_LOG = $oldCall
                }
            }
            $after = Get-AgentMcpStatusView
            Assert-Case 'mcp-mock-stopped' ([int]$after.running_count -eq 0) ([string]$after.running_count)
        }

        $exitCode = 0
        if ($script:SelfFail -gt 0) { $exitCode = 1 }
    } catch {
        Write-AgentHost -Level 'FAIL' -Message ('SelfTest exception: {0}' -f $_.Exception.Message)
        $script:SelfFail++
        $exitCode = 1
    } finally {
        Write-AgentHost -Message ('SelfTest finished PASS={0} FAIL={1} temp={2}' -f $script:SelfPass, $script:SelfFail, $tempRoot)
        try { Stop-AgentMcpAll } catch { }
        Write-AgentHost -Message 'Did not scan a real journal, start Watch, call DeepSeek, start a real MCP server, or reach the network.'
        try {
            if (Test-Path -LiteralPath $tempRoot) {
                [System.IO.Directory]::Delete($tempRoot, $true)
            }
        } catch { }
        $script:AgentRoot = $oldRoot
        $script:AgentDataDir = $oldData
        $script:AgentConfig = $oldCfg
    }
    return $exitCode
}

