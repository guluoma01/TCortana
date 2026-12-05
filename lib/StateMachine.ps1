#Requires -Version 5.1
# 确定性状态机：评分、暂停、恢复、唤醒。禁止由模型改写状态。
# 偏离设计文档中的能量缓冲：按用户最新要求，正面则继续，否则结算为 dead。

function Get-AgentStatusView {
    $st = Read-AgentState
    $events = Get-AgentEventList
    $mems = Get-ActiveMemories
    $paths = Get-AgentPaths
    $reports = @(Read-AgentJsonl -Path $paths.ReportsIndex)
    $latest = $null
    if ($reports.Count -gt 0) { $latest = $reports[$reports.Count - 1] }
    return [ordered]@{
        state             = $st['state']
        epoch             = $st['epoch']
        pending_report_id = $st['pending_report_id']
        updated_at_utc    = $st['updated_at_utc']
        event_count       = @($events).Count
        active_memory     = @($mems).Count
        latest_report     = $latest
        data_dir          = $paths.DataDir
        timezone          = (Get-AgentProperty -Object $script:AgentConfig -Name 'timezone' -Default 'Asia/Shanghai')
        storage           = 'JSONL + atomic state JSON（不是 SQLite）'
        scoring_rule      = '三维 1-5，平均>=4 且每项>=3 为正面并继续；其他结算为 dead。未评分保持 pending，停止新观察与复盘。评分不能自动复活。'
    }
}

function Set-AgentRuntimeState {
    param(
        [Parameter(Mandatory=$true)][string]$State,
        [object]$Epoch,
        [object]$PendingReportId,
        [switch]$ClearPending
    )
    $allowed = @('active', 'pending_feedback', 'paused', 'dead')
    if ($allowed.IndexOf($State) -lt 0) { throw ('非法状态：{0}' -f $State) }
    $st = Read-AgentState
    $st['state'] = $State
    if ($null -ne $Epoch) { $st['epoch'] = [int]$Epoch }
    if ($ClearPending) {
        $st['pending_report_id'] = $null
    } elseif ($PSBoundParameters.ContainsKey('PendingReportId')) {
        $st['pending_report_id'] = $PendingReportId
    }
    Write-AgentState -State $st
    return $st
}

function Get-AgentReportRecords {
    $paths = Get-AgentPaths
    return @(Read-AgentJsonl -Path $paths.ReportsIndex)
}

function Get-LatestReportRecord {
    param([string]$ReportId)
    $all = Get-AgentReportRecords
    if ([string]::IsNullOrWhiteSpace($ReportId) -or $ReportId.ToLowerInvariant() -eq 'latest') {
        $st = Read-AgentState
        $pending = [string]$st['pending_report_id']
        if (-not [string]::IsNullOrWhiteSpace($pending)) {
            $foundP = $null
            foreach ($r in $all) {
                if ([string](Get-AgentProperty -Object $r -Name 'report_id') -eq $pending) { $foundP = $r }
            }
            if ($null -ne $foundP) { return $foundP }
        }
        if ($all.Count -eq 0) { return $null }
        # 同一 report_id 可能有多条索引（追加更新），取最后一条记录对应的最新状态
        $map = [ordered]@{}
        $order = New-Object System.Collections.Generic.List[string]
        foreach ($r in $all) {
            $id = [string](Get-AgentProperty -Object $r -Name 'report_id')
            if (-not $map.Contains($id)) { [void]$order.Add($id) }
            $map[$id] = $r
        }
        if ($order.Count -eq 0) { return $null }
        $lastId = $order[$order.Count - 1]
        return $map[$lastId]
    }
    $found = $null
    foreach ($r in $all) {
        if ([string](Get-AgentProperty -Object $r -Name 'report_id') -eq $ReportId) { $found = $r }
    }
    return $found
}

function Get-LatestFeedback {
    param([string]$ReportId)
    $paths = Get-AgentPaths
    # 先赋值再枚举，避免 @(fn) 套在「return ,$array」上时，单条记录匹配失败。
    $all = Read-AgentJsonl -Path $paths.Feedback
    $found = $null
    foreach ($r in @($all)) {
        if ([string](Get-AgentProperty -Object $r -Name 'report_id') -eq $ReportId) { $found = $r }
    }
    return $found
}

function Test-AgentScoresEqual {
    param([int[]]$A, [int[]]$B)
    if ($null -eq $A -or $null -eq $B) { return $false }
    if ($A.Count -ne 3 -or $B.Count -ne 3) { return $false }
    for ($i = 0; $i -lt 3; $i++) {
        if ([int]$A[$i] -ne [int]$B[$i]) { return $false }
    }
    return $true
}

function Resolve-AgentScoreDecision {
    param([int[]]$Scores)
    $sum = 0
    $allGe3 = $true
    foreach ($s in $Scores) {
        $sum += [int]$s
        if ([int]$s -lt 3) { $allGe3 = $false }
    }
    $avg = [math]::Round(($sum / 3.0), 1, [MidpointRounding]::AwayFromZero)
    $positive = ($avg -ge 4.0) -and $allGe3
    return [ordered]@{
        avg      = $avg
        all_ge_3 = $allGe3
        positive = $positive
        scores   = $Scores
        names    = @('事实准确', '有用', '目标理解')
    }
}

function Submit-AgentScore {
    param(
        [string]$ReportId,
        $Scores
    )
    # 不要对带前置逗号返回的 int[] 再套 @()，否则 Count 会变成 1。
    $arr = ConvertTo-AgentScoreArray -Scores $Scores
    if ($null -eq $arr) { $arr = @() }
    elseif ($arr -isnot [System.Array]) { $arr = @($arr) }
    if ($arr.Count -ne 3) {
        throw '评分必须是 3 个整数，顺序为：事实准确, 有用, 目标理解。例如 -Scores 5,5,4'
    }
    foreach ($s in $arr) {
        if ($s -lt 1 -or $s -gt 5) { throw '每项评分必须是 1 到 5 的整数' }
    }
    $decision = Resolve-AgentScoreDecision -Scores $arr
    $st = Read-AgentState
    $report = Get-LatestReportRecord -ReportId $ReportId
    if ($null -eq $report) { throw '找不到要评分的报告。请先使用 Report，或检查 -ReportId。' }
    $rid = [string](Get-AgentProperty -Object $report -Name 'report_id')
    $existing = Get-LatestFeedback -ReportId $rid
    $paths = Get-AgentPaths

    $fb = [ordered]@{
        report_id       = $rid
        s_accuracy      = [int]$arr[0]
        s_useful        = [int]$arr[1]
        s_goal          = [int]$arr[2]
        s_boundary      = $null
        avg             = $decision.avg
        positive        = [bool]$decision.positive
        submitted_at_utc= (Get-AgentUtcNowString)
        revision_n      = 1
        status          = 'settled'
        note            = $null
    }

    if ($null -ne $existing) {
        $old = @(
            [int](Get-AgentProperty -Object $existing -Name 's_accuracy'),
            [int](Get-AgentProperty -Object $existing -Name 's_useful'),
            [int](Get-AgentProperty -Object $existing -Name 's_goal')
        )
        if (Test-AgentScoresEqual -A $old -B $arr) {
            return [ordered]@{
                result   = 'idempotent'
                state    = $st['state']
                report_id= $rid
                decision = $decision
                message  = '相同评分已结算，本次为幂等空操作，状态不变。'
            }
        }
        $rev = 1 + [int](Get-AgentProperty -Object $existing -Name 'revision_n' -Default 1)
        $fb['revision_n'] = $rev
        $fb['revised_at_utc'] = Get-AgentUtcNowString
        if ([string]$st['state'] -eq 'dead') {
            $fb['note'] = '更正已记录，但评分不能自动复活。需要手动 Wake 并开启新纪元。'
            Append-AgentJsonl -Path $paths.Feedback -Object $fb
            return [ordered]@{
                result   = 'corrected_no_revive'
                state    = 'dead'
                report_id= $rid
                decision = $decision
                message  = $fb['note']
            }
        }
        Append-AgentJsonl -Path $paths.Feedback -Object $fb
        if (-not $decision.positive) {
            $null = Set-AgentRuntimeState -State 'dead' -ClearPending
            return [ordered]@{
                result   = 'corrected_dead'
                state    = 'dead'
                report_id= $rid
                decision = $decision
                message  = '更正后不再满足正面条件，已结算为 dead。自动采集与复盘已停止。'
            }
        }
        return [ordered]@{
            result   = 'corrected'
            state    = $st['state']
            report_id= $rid
            decision = $decision
            message  = '已更正评分记录。当前仍为正面，状态不变。'
        }
    }

    if ([string]$st['state'] -eq 'dead') {
        throw '当前已是 dead。评分不会自动恢复，请使用 Wake。'
    }

    $pending = [string]$st['pending_report_id']
    $stName = [string]$st['state']
    $pendingMatch = (-not [string]::IsNullOrWhiteSpace($pending)) -and ($pending -eq $rid)
    $pendingOk = $pendingMatch -and ($stName -eq 'pending_feedback' -or $stName -eq 'paused')
    $reportStatus = [string](Get-AgentProperty -Object $report -Name 'status' -Default '')
    $autoOk = ($reportStatus -eq 'auto') -and ($stName -eq 'active' -or $stName -eq 'paused')
    if (-not $pendingOk -and -not $autoOk) {
        if (-not $pendingMatch) {
            throw ('没有与该报告对应的待评记录（pending={0}，报告={1}）。' -f $pending, $rid)
        }
        throw ('当前状态 {0} 不允许首次结算该报告。' -f $stName)
    }

    Append-AgentJsonl -Path $paths.Feedback -Object $fb
    if ($decision.positive) {
        $newState = 'active'
        if ([string]$st['state'] -eq 'paused') { $newState = 'paused' }
        $null = Set-AgentRuntimeState -State $newState -ClearPending
        return [ordered]@{
            result   = 'settled_continue'
            state    = $newState
            report_id= $rid
            decision = $decision
            message  = '正面评价已结算，可以继续观察与复盘。'
        }
    } else {
        $null = Set-AgentRuntimeState -State 'dead' -ClearPending
        return [ordered]@{
            result   = 'settled_dead'
            state    = 'dead'
            report_id= $rid
            decision = $decision
            message  = '未达到正面条件（需平均>=4 且每项>=3），已停止自动观察与复盘。可用 Wake 手动恢复并开启新纪元。'
        }
    }
}

function Invoke-AgentPause {
    $st = Read-AgentState
    if ([string]$st['state'] -eq 'dead') { throw '已是 dead 状态，请先 Wake。' }
    if ([string]$st['state'] -eq 'paused') {
        return [ordered]@{ state = 'paused'; message = '已经是暂停状态。' }
    }
    $pending = $st['pending_report_id']
    $null = Set-AgentRuntimeState -State 'paused' -PendingReportId $pending
    return [ordered]@{ state = 'paused'; pending_report_id = $pending; message = '已暂停。不会进行新的观察或复盘。若有待评报告仍可评分。' }
}

function Invoke-AgentResume {
    $st = Read-AgentState
    if ([string]$st['state'] -ne 'paused') { throw ('当前不是暂停（{0}），无法 Resume。' -f $st['state']) }
    $pending = [string]$st['pending_report_id']
    if (-not [string]::IsNullOrWhiteSpace($pending)) {
        $null = Set-AgentRuntimeState -State 'pending_feedback' -PendingReportId $pending
        return [ordered]@{ state = 'pending_feedback'; message = '已恢复到待评分，须先评分后才能继续观察。' }
    }
    $null = Set-AgentRuntimeState -State 'active' -ClearPending
    return [ordered]@{ state = 'active'; message = '已恢复为 active。' }
}

function Invoke-AgentWake {
    $st = Read-AgentState
    if ([string]$st['state'] -ne 'dead') {
        throw ('仅 dead 状态可 Wake。当前为 {0}。' -f $st['state'])
    }
    $epoch = 1 + [int](Get-AgentProperty -Object $st -Name 'epoch' -Default 1)
    $null = Set-AgentRuntimeState -State 'active' -Epoch $epoch -ClearPending
    return [ordered]@{
        state   = 'active'
        epoch   = $epoch
        message = ('已手动唤醒，新纪元 {0}。旧报告的评分不会自动复活本系统。' -f $epoch)
    }
}

