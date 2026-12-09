Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'GuardPolicy.psm1') -ErrorAction Stop

# Observability only. Readiness comes from the controller's existing assessment;
# this module never places an order, invokes a lock or changes an account rule.
function New-GuardStatusSnapshot($Config, [string]$Mode, $Feed, [object[]]$Readings, $State,
    [bool]$CanAct, [datetime]$AssessedUtc, [datetime]$Now, [int]$ControllerProcessId, [string]$Problem = '', [bool]$Stopped = $false) {
    $moment = Get-GuardMoment $AssessedUtc
    $accounts = @(foreach ($reading in $Readings) {
        $entries = @($State.Entries | Where-Object { $_.Account -ceq $reading.Account -and $_.Session -ceq $moment.Day })
        $entry = if ($entries.Count -eq 1) { $entries[0] } else { $null }
        [pscustomobject]@{
            Account=[string]$reading.Account; Connected=[bool]$reading.Connected
            ReportedNet=$reading.ReportedNet; PnlReady=[bool]$reading.PnlReady; PnlReason=[string]$reading.PnlReason
            LockStatus=$(if ($entry) { [string]$entry.Status } else { 'NotChecked' })
            LockReason=$(if ($entry) { [string]$entry.Reason } else { '' })
            LockDetail=$(if ($entry) { [string]$entry.Detail } else { '' })
            NativeLabel=$(if ($entry) { [string]$entry.NativeLabel } else { '' })
            ExpectedUtc=$(if ($entry -and $entry.ExpectedUtc) { (Get-GuardStatusDate $entry.ExpectedUtc).ToString('o') } else { '' })
        }
    })
    $uncertain = @($State.Entries | Where-Object { $_.Status -ceq 'Intent' -or ($_.Session -ceq $moment.Day -and $_.Status -cin @('Pending','ActiveUnverifiedExpiry')) })
    $failures = @($State.Entries | Where-Object { $_.Session -ceq $moment.Day -and $_.Status -cin @('Pending','Intent') -and $_.Detail })
    $recent = @($State.Entries | Where-Object { $_.Session -ceq $moment.Day -or $_.Status -cin @('Pending','Intent','ActiveUnverifiedExpiry') } |
        Sort-Object @{Expression={ $_.Status -ceq 'Intent' };Descending=$true}, @{Expression='CreatedUtc';Descending=$true} | Select-Object -First 20 | ForEach-Object {
        [pscustomobject]@{ Account=[string]$_.Account; RequestedUtc=(Get-GuardStatusDate $_.CreatedUtc).ToString('o')
            Session=[string]$_.Session; Reason=[string]$_.Reason; Status=[string]$_.Status; Detail=[string]$_.Detail }
    })
    [pscustomobject]@{
        Schema=1; Mode=$Mode; Health=$(if ($Stopped) { 'Stopped' } elseif ($Problem) { 'Unavailable' } else { 'Reporting' })
        UpdatedUtc=$Now.ToUniversalTime().ToString('o'); AssessedUtc=$AssessedUtc.ToUniversalTime().ToString('o')
        FeedUtc=$(if ($null -ne $Feed) { $Feed.At.ToUniversalTime().ToString('o') } else { '' })
        ControllerProcessId=$ControllerProcessId; Session=$moment.Day; CanAct=$CanAct
        DailyLossLimit=$Config.DailyLossLimit; CutoffLocal=$Config.CutoffLocal
        Problem=$Problem; Accounts=$accounts; Recent=$recent; Unconfirmed=$uncertain.Count; ActionFailures=$failures.Count
    }
}

function Write-GuardStatusSnapshot([string]$Folder, $Config, [string]$Mode, $Feed, [object[]]$Readings,
    $State, [bool]$CanAct, [datetime]$AssessedUtc, [datetime]$Now, [int]$ControllerProcessId, [string]$Problem = '', [bool]$Stopped = $false) {
    try {
        $snapshot = New-GuardStatusSnapshot $Config $Mode $Feed $Readings $State $CanAct $AssessedUtc $Now $ControllerProcessId $Problem $Stopped
        Write-GuardAtomic (Join-Path $Folder 'status.json') ($snapshot | ConvertTo-Json -Depth 8 -Compress)
    } catch {
        # Failure of optional status publication must not stop enforcement.
        Write-Warning ('Status display update failed: ' + $_.Exception.Message)
    }
}

function Read-GuardStatusSnapshot([string]$Path) {
    $stream = [IO.FileStream]::new($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read,
        ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
    try {
        if ($stream.Length -gt 2097152) { throw 'Status report is too large.' }
        $reader = [IO.StreamReader]::new($stream, [Text.Encoding]::UTF8, $true)
        try { return ($reader.ReadToEnd() | ConvertFrom-Json) } finally { $reader.Dispose() }
    } finally { $stream.Dispose() }
}

function Get-GuardStatusDate($Text) {
    if ($Text -is [datetime]) {
        if ($Text.Kind -eq [DateTimeKind]::Unspecified) { throw 'Invalid status timestamp.' }
        return $Text.ToUniversalTime()
    }
    $parsed = [datetime]::MinValue
    if (-not [datetime]::TryParse($Text, [Globalization.CultureInfo]::InvariantCulture,
        [Globalization.DateTimeStyles]::RoundtripKind, [ref]$parsed) -or $parsed.Kind -eq [DateTimeKind]::Unspecified) {
        throw 'Invalid status timestamp.'
    }
    return $parsed.ToUniversalTime()
}

function Get-GuardStatusView($Snapshot, [datetime]$Now = [datetime]::UtcNow, [string]$ReadError = '') {
    $view = [pscustomobject]@{
        Severity='Error'; Headline='Guard status unavailable'; Summary='No fresh controller report. Loss protection is not confirmed.'
        Mode='Unknown'; Fresh=$false; DataFresh=$false; Ready=0; Locked=0; Total=0; Rules=''; Age=''; Accounts=@(); Recent=@()
    }
    if ($ReadError) {
        $view.Summary='No readable guard report. Check the Tradebook Guard task in Windows Task Scheduler.'
        $view.Age=$ReadError
        return $view
    }
    try {
        $s=$Snapshot
        if ($null -eq $s -or $s.Schema -ne 1 -or $s.Mode -cnotin @('Live','Observe') -or
            $s.Health -cnotin @('Reporting','Unavailable','Stopped') -or $s.CanAct -isnot [bool] -or
            [int]$s.ControllerProcessId -le 0 -or @($s.Accounts).Count -gt 500) { throw 'Unrecognized status format. Update the status helper.' }
        $updated=Get-GuardStatusDate $s.UpdatedUtc
        $age=($Now.ToUniversalTime()-$updated).TotalSeconds
        if ($age -lt -2) { throw 'Controller report time is ahead of this computer.' }
        $view.Mode=$s.Mode; $view.Age=('Last report {0:0}s ago' -f [math]::Max(0,$age))
        $view.Recent=@($s.Recent | Select-Object -First 20 | ForEach-Object {
            '{0} | {1}: {2} / {3}{4}' -f $_.Session,$_.Account,$_.Reason,$_.Status,$(if ($_.Detail) { ' / '+$_.Detail } else { '' })
        })
        if ($age -gt 8) {
            $view.Headline='Guard stopped reporting'
            $view.Summary='The report is stale. Protection is unverified. Check the Tradebook Guard task in Windows Task Scheduler.'
            return $view
        }
        $view.Fresh=$true
        if ($s.Health -ceq 'Stopped') {
            $view.Headline='Guard is not running'
            $view.Summary='Automatic locks are off. To restart, use Tradebook Guard in Windows Task Scheduler.'
            return $view
        }
        if ($s.Health -ceq 'Unavailable') {
            $view.Headline='Guard reporting a problem'
            $view.Summary=[string]$s.Problem
            if ($s.Problem -match '(?is)could not find (?:file|a part of the path).*feed\.xml') {
                $view.Headline='Waiting for NinjaTrader account data'
                $view.Summary='The guard is running, but its NinjaTrader feed is missing. Neither rule can send new locks. Open NinjaTrader and check its Guard monitor if this persists.'
            }
            return $view
        }
        $feedAt=Get-GuardStatusDate $s.FeedUtc; $assessed=Get-GuardStatusDate $s.AssessedUtc
        $feedAge=($Now.ToUniversalTime()-$feedAt).TotalSeconds; $assessmentAge=($Now.ToUniversalTime()-$assessed).TotalSeconds
        if ($feedAge -lt -2 -or $assessmentAge -lt -2) { throw 'Account report time is ahead of this computer.' }
        $moment=Get-GuardMoment $Now
        $view.DataFresh=$feedAge -le 5 -and $assessmentAge -le 5 -and $s.Session -ceq $moment.Day
        $limit=[decimal]$s.DailyLossLimit
        if ($limit -le 0 -or $limit -gt 1000000 -or [string]$s.CutoffLocal -notmatch '^(?:0[0-9]|1[0-6]):[0-5][0-9]$') { throw 'Invalid reported rules.' }
        $culture=[Globalization.CultureInfo]::GetCultureInfo('en-US')
        $view.Rules=('Daily loss trigger: -{0}  |  Cutoff: {1} Central  |  Now: {2}' -f $limit.ToString('C2',$culture),$s.CutoffLocal,$moment.Local.ToString('h:mm:ss tt'))
        $seen=@{}
        $view.Accounts=@(foreach ($r in @($s.Accounts)) {
            if (-not $r.Account -or ([string]$r.Account).Length -gt 128 -or $seen.ContainsKey([string]$r.Account) -or
                $r.Connected -isnot [bool] -or $r.PnlReady -isnot [bool]) { throw 'Invalid or duplicate status account.' }
            $seen[[string]$r.Account]=$true
            $knownNet=$null -ne $r.ReportedNet -and [string]$r.ReportedNet -ne ''
            $net=$null
            if ($knownNet) {
                if ($r.ReportedNet -is [bool] -or $r.ReportedNet -is [string] -or $r.ReportedNet -is [datetime]) { throw 'Reported total must be a JSON number.' }
                $net=[decimal]$r.ReportedNet
            }
            $ready=$view.DataFresh -and $r.Connected -and $r.PnlReady -and $knownNet -and $s.Mode -ceq 'Live' -and $s.CanAct
            $reason=[string]$r.PnlReason
            $loss=if ($ready) { 'Ready' } elseif (-not $view.DataFresh) { 'Data delayed' }
                elseif (-not $r.Connected) { 'Disconnected' } elseif ($s.Mode -ceq 'Observe') { 'Observation only' }
                elseif (-not $s.CanAct) { 'New locks unavailable' }
                elseif ($reason -ceq 'waiting for a native realized update in this session') { 'Waiting for session P&L' }
                elseif ($reason -match '^settling|position/P&L transition|waiting for a new account sample') { 'Waiting for stable data' }
                elseif ($reason -match '^floating P&L has no fresh') { 'Waiting for open P&L' }
                else { 'P&L unavailable' }
            $netText='Unavailable'; $remaining='--'
            if ($knownNet -and $view.DataFresh) {
                $netText=$net.ToString('C2',$culture)
                if ($ready) { $remaining=([math]::Max([decimal]0,$limit+$net)).ToString('C2',$culture) }
            }
            $lock='Not checked'; $attention=$false; $detail=[string]$r.LockDetail
            switch -CaseSensitive ([string]$r.LockStatus) {
                NotChecked { }
                Pending { $lock='Lock pending'; $attention=$true }
                Intent { $lock='Outcome unconfirmed'; $attention=$true }
                Confirmed {
                    if (-not $r.ExpectedUtc) { throw 'A confirmed lock lacks its dated expiry.' }
                    $lock='Native lock confirmed'
                }
                ActiveUnverifiedExpiry { $lock='Lock observed; date unverified'; $attention=$true }
                Ended { $lock='No lock requested (near/past expiry)' }
                default { throw 'Invalid reported lock state.' }
            }
            if ($r.ExpectedUtc) {
                $deadline=Get-GuardStatusDate $r.ExpectedUtc
                if ($Now.ToUniversalTime() -ge $deadline -and $r.LockStatus -ceq 'Confirmed') { $lock='Recorded expiry passed' }
            }
            $locked=$r.LockStatus -ceq 'Confirmed' -and $Now.ToUniversalTime() -lt $deadline
            if ($r.LockStatus -cne 'NotChecked') {
                $ready=$false; $remaining='--'
                $loss=switch -CaseSensitive ([string]$r.LockStatus) {
                    Pending { 'Lock pending' }
                    Intent { 'Outcome unconfirmed' }
                    ActiveUnverifiedExpiry { 'Lock observed; date unverified' }
                    Confirmed { if ($locked) { 'Native lock recorded' } else { 'Handled for session' } }
                    default { 'Handled for session' }
                }
            }
            if ($loss -ceq 'Waiting for session P&L') {
                $reason='NinjaTrader has not provided a realized P&L update the guard can verify for this session. A displayed balance or being flat does not establish readiness.'
            }
            if (-not $view.DataFresh) { $reason='Account data is stale; readiness cannot be confirmed.' }
            $details=$reason
            if ($detail) { $details+=' | '+$detail }
            if ($r.NativeLabel) { $details+=' | Native choice: '+[string]$r.NativeLabel }
            if ($lock -ceq 'Not checked') { $details+=' | Native lock status has not been checked; manual locks may exist.' }
            if ($loss -ceq 'Handled for session') { $details+=' | This session already has a saved action record; the guard will not submit a new request for it.' }
            [pscustomobject]@{ Account=[string]$r.Account; Net=$netText; Remaining=$remaining; Loss=$loss
                Ready=[bool]$ready; Locked=[bool]$locked; Lock=$lock; Attention=$attention; Detail=$details }
        })
        $view.Total=$view.Accounts.Count; $view.Ready=@($view.Accounts | Where-Object Ready).Count
        $view.Locked=@($view.Accounts | Where-Object Locked).Count
        $view.Severity='Warning'
        $view.Headline=('{0} - {1} of {2} accounts loss-ready' -f $s.Mode,$view.Ready,$view.Total)
        if ($view.Locked) { $view.Headline+=(' | {0} native locks recorded' -f $view.Locked) }
        if (-not $view.Total) { $view.Severity='Error'; $view.Summary='No covered accounts are reporting. Check NinjaTrader and the monitor.' }
        elseif (-not $view.DataFresh) { $view.Severity='Error'; $view.Summary='Controller is reporting, but its account data is delayed. Loss readiness is not confirmed.' }
        elseif ($s.Mode -ceq 'Observe') { $view.Summary='Observation only. The controller is not sending automatic lock requests.' }
        elseif (-not $s.CanAct) { $view.Summary='Controller is running. The exchange calendar/session does not currently permit new lock requests.' }
        elseif ([int]$s.ActionFailures -gt 0) { $view.Severity='Error'; $view.Summary='A native lock attempt failed or has an unconfirmed result. Inspect account details and recent actions.' }
        elseif ([int]$s.Unconfirmed -gt 0 -or @($view.Accounts | Where-Object Attention).Count) { $view.Summary='A saved lock attempt has a pending or unconfirmed outcome. Inspect account details and recent actions.' }
        elseif (($view.Ready+$view.Locked) -lt $view.Total) { $view.Summary='Guard is running. Only rows marked Ready are eligible for a new loss lock. The time cutoff does not require P&L readiness.' }
        else { $view.Severity='Good'; $view.Summary='Controller is reporting. Each displayed account is loss-ready or has a confirmed native lock record whose dated expiry is still ahead.' }
        return $view
    } catch {
        $view.Severity='Error'; $view.Headline='Guard status could not be verified'; $view.Summary=$_.Exception.Message
        $view.Fresh=$false; $view.DataFresh=$false; $view.Ready=0; $view.Locked=0; $view.Accounts=@(); $view.Recent=@()
        return $view
    }
}

Export-ModuleMember -Function New-GuardStatusSnapshot, Write-GuardStatusSnapshot, Read-GuardStatusSnapshot, Get-GuardStatusView
