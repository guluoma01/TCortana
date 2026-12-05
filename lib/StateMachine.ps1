#Requires -Version 5.1
# Deterministic state machine: score, pause, resume, wake. A model must not rewrite state.
# This departs from an energy buffer in the design notes: a positive score continues; otherwise the result is settled as dead.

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
        storage           = 'JSONL + atomic state JSON (not SQLite)'
        scoring_rule      = 'Three scores from 1 to 5. A mean >= 4 and every item >= 3 is positive and continues; anything else settles as dead. An unscored report stays pending and stops new observation and review. A score cannot wake the agent by itself.'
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
    if ($allowed.IndexOf($State) -lt 0) { throw ('Illegal state: {0}' -f $State) }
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
        # The same report_id can appear more than once (appended updates). Keep the last record, which has the latest status.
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
    # Assign before enumerating. Wrapping a function that returns ,$array in @() can fail to match a single record.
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
        names    = @('Factual accuracy', 'Useful', 'Goal understanding')
    }
}

function Submit-AgentScore {
    param(
        [string]$ReportId,
        $Scores
    )
    # Do not wrap an int[] that was returned with a leading comma in @(). That makes Count equal 1.
    $arr = ConvertTo-AgentScoreArray -Scores $Scores
    if ($null -eq $arr) { $arr = @() }
    elseif ($arr -isnot [System.Array]) { $arr = @($arr) }
    if ($arr.Count -ne 3) {
        throw 'A score must be 3 integers, in order: Factual accuracy, Useful, Goal understanding. Example: -Scores 5,5,4'
    }
    foreach ($s in $arr) {
        if ($s -lt 1 -or $s -gt 5) { throw 'Each score must be an integer from 1 to 5' }
    }
    $decision = Resolve-AgentScoreDecision -Scores $arr
    $st = Read-AgentState
    $report = Get-LatestReportRecord -ReportId $ReportId
    if ($null -eq $report) { throw 'No report was found to score. Run Report first, or check -ReportId.' }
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
                message  = 'The same score is already settled. This call is an idempotent no-op and the state is unchanged.'
            }
        }
        $rev = 1 + [int](Get-AgentProperty -Object $existing -Name 'revision_n' -Default 1)
        $fb['revision_n'] = $rev
        $fb['revised_at_utc'] = Get-AgentUtcNowString
        if ([string]$st['state'] -eq 'dead') {
            $fb['note'] = 'The correction was recorded, but a score cannot wake the agent by itself. Use Wake manually to start a new epoch.'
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
                message  = 'After the correction the positive condition no longer holds, so the state is settled as dead. Automatic collection and review have stopped.'
            }
        }
        return [ordered]@{
            result   = 'corrected'
            state    = $st['state']
            report_id= $rid
            decision = $decision
            message  = 'The score record was corrected. It is still positive, so the state is unchanged.'
        }
    }

    if ([string]$st['state'] -eq 'dead') {
        throw 'The state is already dead. A score will not restore it. Use Wake.'
    }

    $pending = [string]$st['pending_report_id']
    $stName = [string]$st['state']
    $pendingMatch = (-not [string]::IsNullOrWhiteSpace($pending)) -and ($pending -eq $rid)
    $pendingOk = $pendingMatch -and ($stName -eq 'pending_feedback' -or $stName -eq 'paused')
    $reportStatus = [string](Get-AgentProperty -Object $report -Name 'status' -Default '')
    $autoOk = ($reportStatus -eq 'auto') -and ($stName -eq 'active' -or $stName -eq 'paused')
    if (-not $pendingOk -and -not $autoOk) {
        if (-not $pendingMatch) {
            throw ('There is no pending score for this report (pending={0}, report={1}).' -f $pending, $rid)
        }
        throw ('The current state {0} does not allow the first settlement of this report.' -f $stName)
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
            message  = 'The positive score is settled. Observation and review can continue.'
        }
    } else {
        $null = Set-AgentRuntimeState -State 'dead' -ClearPending
        return [ordered]@{
            result   = 'settled_dead'
            state    = 'dead'
            report_id= $rid
            decision = $decision
            message  = 'The positive condition was not met (mean >= 4 and every item >= 3), so automatic observation and review have stopped. Use Wake to restore manually and start a new epoch.'
        }
    }
}

function Invoke-AgentPause {
    $st = Read-AgentState
    if ([string]$st['state'] -eq 'dead') { throw 'The state is already dead. Wake first.' }
    if ([string]$st['state'] -eq 'paused') {
        return [ordered]@{ state = 'paused'; message = 'Already paused.' }
    }
    $pending = $st['pending_report_id']
    $null = Set-AgentRuntimeState -State 'paused' -PendingReportId $pending
    return [ordered]@{ state = 'paused'; pending_report_id = $pending; message = 'Paused. No new observation or review. A report that is still waiting for a score can still be scored.' }
}

function Invoke-AgentResume {
    $st = Read-AgentState
    if ([string]$st['state'] -ne 'paused') { throw ('Not paused ({0}), so Resume cannot run.' -f $st['state']) }
    $pending = [string]$st['pending_report_id']
    if (-not [string]::IsNullOrWhiteSpace($pending)) {
        $null = Set-AgentRuntimeState -State 'pending_feedback' -PendingReportId $pending
        return [ordered]@{ state = 'pending_feedback'; message = 'Restored to waiting for a score. Score it before observation can continue.' }
    }
    $null = Set-AgentRuntimeState -State 'active' -ClearPending
    return [ordered]@{ state = 'active'; message = 'Restored to active.' }
}

function Invoke-AgentWake {
    $st = Read-AgentState
    if ([string]$st['state'] -ne 'dead') {
        throw ('Wake is allowed only from dead. Current state is {0}.' -f $st['state'])
    }
    $epoch = 1 + [int](Get-AgentProperty -Object $st -Name 'epoch' -Default 1)
    $null = Set-AgentRuntimeState -State 'active' -Epoch $epoch -ClearPending
    return [ordered]@{
        state   = 'active'
        epoch   = $epoch
        message = ('Woken manually. New epoch {0}. Scores on old reports do not wake this system by themselves.' -f $epoch)
    }
}

