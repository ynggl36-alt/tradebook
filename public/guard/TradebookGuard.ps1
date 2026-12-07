[CmdletBinding()]
param(
    [ValidateSet('Observe', 'Live')][string]$Mode = 'Observe',
    [string]$ConfigPath = (Join-Path $env:LOCALAPPDATA 'TradebookGuard\rules.json'),
    [switch]$ReportOnce
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'GuardPolicy.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'NativeLockout.psm1') -Force

function Read-GuardFeed([string]$Path, [datetime]$UtcNow) {
    $settings = [Xml.XmlReaderSettings]::new()
    $settings.DtdProcessing = [Xml.DtdProcessing]::Prohibit; $settings.XmlResolver = $null
    $settings.MaxCharactersInDocument = 1048576
    $stream = [IO.FileStream]::new($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
    $reader = [Xml.XmlReader]::Create($stream, $settings)
    try { $document = [Xml.XmlDocument]::new(); $document.XmlResolver = $null; $document.Load($reader) } finally { $reader.Dispose(); $stream.Dispose() }
    $root = $document.DocumentElement
    if ($root.Name -cne 'TradebookGuardFeed' -or $root.GetAttribute('version') -cne '1' -or $root.GetAttribute('running') -cne 'true') { throw 'The native feed is unavailable or incompatible.' }
    $at = [datetime]::Parse($root.GetAttribute('capturedAtUtc'), [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
    if (($UtcNow - $at).TotalSeconds -gt 5 -or ($at - $UtcNow).TotalSeconds -gt 2) { throw 'Native feed heartbeat is stale or its clock is inconsistent. No new lock requests.' }
    $rows = @(foreach ($node in @($root.SelectNodes('Account'))) {
        $row = [ordered]@{}
        foreach ($field in @('name','connection','provider','currency','connected','realized','floating','realizedKnown','floatingKnown',
            'realizedAtUtc','floatingAtUtc','structuralAtUtc','revision','executionRevision','epoch','stableRead','flat','positions','error')) {
            $row[$field] = $node.GetAttribute($field)
        }
        [pscustomobject]$row
    })
    $sequence = [long]$root.GetAttribute('sequence'); $processIdValue = [int]$root.GetAttribute('processId')
    $instance = $root.GetAttribute('instance')
    if ($sequence -lt 1 -or $processIdValue -le 0 -or $instance -notmatch '^[a-f0-9]{32}$') { throw 'Invalid native feed identity.' }
    [pscustomobject]@{ Rows = $rows; At = $at; Sequence = $sequence; ProcessId = $processIdValue; Instance = $instance
        CalendarAvailable = $root.GetAttribute('calendarAvailable'); CalendarDay = $root.GetAttribute('calendarDay'); FullHoliday = $root.GetAttribute('fullHoliday') }
}

function Read-GuardState([string]$Path, [string]$Policy) {
    $marker = $Path + '.initialized'
    if (-not (Test-Path -LiteralPath $Path)) {
        if (Test-Path -LiteralPath $marker) { throw 'Guard state is missing after initialization. Do not reset it; restore or inspect the saved intents.' }
        $state = [pscustomobject]@{ Schema = 1; Policy = $Policy; Entries = @(); Evidence = @() }
        Write-GuardAtomic $Path ($state | ConvertTo-Json -Depth 12)
        Write-GuardAtomic $marker 'Initialized; the state file must not be silently recreated.'
        return $state
    }
    $state = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
    if ($state.Schema -ne 1 -or $state.Policy -cne $Policy -or $null -eq $state.Entries -or $null -eq $state.Evidence) {
        throw 'Guard state/configuration is incompatible. No live actions. Do not delete state to work around this.'
    }
    $keys = @{}
    foreach ($entry in @($state.Entries)) {
        if ($entry.Status -notin @('Pending','Intent','Confirmed','ActiveUnverifiedExpiry','Ended') -or -not $entry.Account -or $entry.Session -notmatch '^\d{4}-\d{2}-\d{2}$') { throw 'Malformed saved guard action.' }
        $key = $entry.Session + '/' + $entry.Account
        if ($keys.ContainsKey($key)) { throw 'Duplicate saved guard actions. No automatic recovery.' }
        $keys[$key] = $true
        if ($entry.Status -in @('Intent','Confirmed','ActiveUnverifiedExpiry') -and -not $entry.ExpectedUtc) { throw 'A saved final-confirmation intent lacks its expected native expiry.' }
    }
    if (-not (Test-Path -LiteralPath $marker)) { Write-GuardAtomic $marker 'Initialized; saved intents must not be silently recreated.' }
    return $state
}

function New-GuardValidation([string]$FeedPath, [string]$ExpectedInstance, [int]$ExpectedProcess, $Entry, $Config) {
    $reader = (Get-Command Read-GuardFeed -CommandType Function).ScriptBlock
    $momentReader = (Get-Command Get-GuardMoment -CommandType Function).ScriptBlock
    $scopeTest = (Get-Command Test-GuardScope -CommandType Function).ScriptBlock
    return {
        $fresh = & $reader $FeedPath ([datetime]::UtcNow)
        $currentMoment = & $momentReader ([datetime]::UtcNow)
        if ($fresh.Instance -cne $ExpectedInstance -or $fresh.ProcessId -ne $ExpectedProcess -or $currentMoment.Day -cne $Entry.Session) { throw 'Native source/session changed during preparation.' }
        if ($fresh.CalendarAvailable -cne 'true' -or $fresh.CalendarDay -cne $Entry.Session -or $fresh.FullHoliday -cne 'false') { throw 'Exchange calendar no longer authorizes a new lock.' }
        $current = @($fresh.Rows | Where-Object name -ceq $Entry.Account)
        if ($current.Count -ne 1 -or $current[0].connected -cne 'true' -or -not (& $scopeTest $current[0].name $Config)) { throw 'The intended account is no longer uniquely connected and in scope.' }
    }.GetNewClosure()
}

function Invoke-TradebookGuard {
    if ($env:OS -ne 'Windows_NT') { throw 'Run this executor on the Windows computer running NinjaTrader.' }
    if ([TimeZoneInfo]::Local.Id -ne 'Central Standard Time') { throw 'Windows must use the US Central time zone so native expiry labels can be checked safely.' }
    $config = Read-GuardConfig $ConfigPath
    if ($Mode -eq 'Live' -and $config.ValidatedFor -cne '0.1.0') { throw 'Live mode is disabled pending actual NinjaTrader compilation, P&L comparison and local validation for version 0.1.0. Start in Observe mode.' }
    $folder = Split-Path -Parent $ConfigPath
    $feedPath = Join-Path $folder 'feed.xml'; $statePath = Join-Path $folder 'state.json'
    $statusEnabled = $false
    try {
        Import-Module (Join-Path $PSScriptRoot 'GuardStatus.psm1') -Force -ErrorAction Stop
        $statusEnabled = $true
    } catch { Write-Warning ('Optional status display is unavailable: ' + $_.Exception.Message) }
    $lease = [IO.FileStream]::new((Join-Path $folder 'executor.lock'), [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
    $state = $null
    try {
        $state = Read-GuardState $statePath $config.Id
        $cache = @{}; $lastSequence = -1L; $lastInstance = ''; $lastReport = [datetime]::MinValue
        $started = [datetime]::UtcNow; $lastError = ''; $retry = @{}
        $lastStatusError = [datetime]::MinValue
        if ($Mode -eq 'Live') { Initialize-GuardAutomation }
        Write-Host ("Tradebook guard: {0}. {1} covered prefixes. This local process must remain running." -f $Mode, ($config.AccountPrefixes -join ', '))
        if ($Mode -eq 'Observe') { Write-Host 'OBSERVATION ONLY: no lock requests will be sent.' -ForegroundColor Yellow }
        while ($true) {
            try {
                $now = [datetime]::UtcNow
                $feed = Read-GuardFeed $feedPath $now
                $process = Get-Process -Id $feed.ProcessId -ErrorAction Stop
                if ($process.ProcessName -cne 'NinjaTrader') { throw 'The feed no longer belongs to the running NinjaTrader process.' }
                if ($feed.Instance -cne $lastInstance) { $cache.Clear(); $lastSequence = -1L; $lastInstance = $feed.Instance }
                if ($feed.Sequence -lt $lastSequence) { throw 'Native feed sequence moved backward. No new actions.' }
                $lastSequence = $feed.Sequence
                $moment = Get-GuardMoment $now
                $canAct = Test-GuardTradingDay $feed $moment
                $rows = @($feed.Rows | Where-Object { Test-GuardScope $_.name $config })
                $duplicateNames = @($rows | Group-Object name | Where-Object Count -gt 1 | ForEach-Object Name)
                $display = [Collections.Generic.List[string]]::new()
                $statusReadings = [Collections.Generic.List[object]]::new()
                $save = $false
                foreach ($row in $rows) {
                    $name = [string]$row.name
                    if ($name -in $duplicateNames) {
                        $display.Add($name + ': DUPLICATE ID; no automatic actions')
                        if ($statusEnabled -and -not @($statusReadings | Where-Object Account -ieq $name).Count) { $statusReadings.Add([pscustomobject]@{Account=$name;Connected=$false;ReportedNet=$null;PnlReady=$false;PnlReason='Duplicate account identity'}) }
                        continue
                    }
                    $evidenceKey = $moment.Day + '/' + $name
                    $prior = if ($cache.ContainsKey($name)) { $cache[$name] } else { $null }
                    $a = Get-GuardAssessment $row $prior $moment $now $config.DailyLossLimit $feed.Sequence $feed.Instance
                    if ($null -eq $prior -or $prior.Epoch -ne $a.State.Epoch) {
                        $old = @($state.Evidence | Where-Object Key -ceq $evidenceKey)
                        if ($old.Count -gt 1) { throw 'Duplicate native continuity evidence.' }
                        if ($old.Count -eq 1) {
                            $a.State.LastR = $old[0].LastR; $a.State.LastExecution = [long]$old[0].LastExecution; $a.State.Poisoned = [bool]$old[0].Poisoned
                            $a = Get-GuardAssessment $row $a.State $moment $now $config.DailyLossLimit $feed.Sequence $feed.Instance
                        }
                    }
                    $cache[$name] = $a.State
                    if ($statusEnabled) {
                        $statusReadings.Add([pscustomobject]@{ Account=$name; Connected=($row.connected -ceq 'true')
                            ReportedNet=$a.Net; PnlReady=($a.Status -ceq 'observing native P&L'); PnlReason=$a.Status })
                    }
                    $savedEvidence = @($state.Evidence | Where-Object Key -ceq $evidenceKey)
                    if ($savedEvidence.Count -eq 0 -or $savedEvidence[0].LastR -ne $a.State.LastR -or $savedEvidence[0].LastExecution -ne $a.State.LastExecution -or $savedEvidence[0].Poisoned -ne $a.State.Poisoned) {
                        $state.Evidence = @($state.Evidence | Where-Object Key -cne $evidenceKey) + @([pscustomobject]@{
                            Key = $evidenceKey; Session = $moment.Day; LastR = $a.State.LastR; LastExecution = $a.State.LastExecution; Poisoned = $a.State.Poisoned })
                        $save = $true
                    }
                    $timeDue = $canAct -and (Test-GuardCutoff $moment $config.CutoffLocal)
                    $reason = if ($timeDue) { 'time cutoff' } elseif ($canAct -and $a.Loss) { 'daily loss' } else { '' }
                    $entries = @($state.Entries | Where-Object { $_.Account -ceq $name -and $_.Session -ceq $moment.Day })
                    if ($entries.Count -gt 1) { throw 'Duplicate account/session lock requests.' }
                    if ($Mode -eq 'Live' -and $reason -and $entries.Count -eq 0 -and $row.connected -eq 'true') {
                        $entry = [pscustomobject]@{ Account = $name; Session = $moment.Day; Reason = $reason; Status = 'Pending'; ExpectedUtc = ''; NativeLabel = ''; Detail = ''; CreatedUtc = $now.ToString('o') }
                        $state.Entries = @($state.Entries) + @($entry); $entries = @($entry); $save = $true
                    }
                    $net = if ($null -eq $a.Net) { 'unavailable' } else { $a.Net.ToString('C2', [Globalization.CultureInfo]::GetCultureInfo('en-US')) }
                    $action = if ($entries.Count -and $entries[0].ExpectedUtc -and $now -ge [datetime]$entries[0].ExpectedUtc) { ' / handled; native expiry passed' }
                        elseif ($entries.Count) { ' / ' + $entries[0].Status } elseif ($reason) { ' / WOULD LOCK: ' + $reason } else { '' }
                    $display.Add($name + ': native total ' + $net + ' / ' + $a.Status + $action)
                }
                # Bounded continuity cache; ambiguous final intents are never pruned or retried.
                $keep = ([datetime]::ParseExact($moment.Day, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)).AddDays(-7).ToString('yyyy-MM-dd')
                $state.Evidence = @($state.Evidence | Where-Object { $_.Session -ge $keep })
                if ($save) { Write-GuardAtomic $statePath ($state | ConvertTo-Json -Depth 12) }
                if ($Mode -eq 'Live' -and $canAct) {
                    foreach ($entry in @($state.Entries | Where-Object { $_.Session -ceq $moment.Day -and $_.Status -in @('Pending','Intent') })) {
                        if ($entry.Account -in $duplicateNames -or -not @($rows | Where-Object name -ceq $entry.Account).Count) { continue }
                        $requestKey = $entry.Session + '/' + $entry.Account
                        if ($retry.ContainsKey($requestKey) -and $now -lt $retry[$requestKey]) { continue }
                        $validate = New-GuardValidation $feedPath $feed.Instance $feed.ProcessId $entry $config
                        $atomicWriter = (Get-Command Write-GuardAtomic -CommandType Function).ScriptBlock
                        $intent = {
                            param($deadline, $label)
                            $entry.Status = 'Intent'; $entry.ExpectedUtc = $deadline.ToString('o'); $entry.NativeLabel = $label
                            & $atomicWriter $statePath ($state | ConvertTo-Json -Depth 12)
                        }.GetNewClosure()
                        try {
                            $result = Invoke-GuardNativeEod $entry $feed.ProcessId $validate $intent
                            $entry.Status = $result.Status; $entry.Detail = $result.Detail
                            if ($result.Status -eq 'ActiveUnverifiedExpiry') { Write-Warning ($entry.Account + ': ' + $result.Detail) }
                        } catch {
                            $detail = $_.Exception.Message
                            if ($entry.Detail -cne $detail) { Write-Warning ($entry.Account + ': ' + $detail) }
                            $entry.Detail = $detail
                            $retry[$requestKey] = [datetime]::UtcNow.AddSeconds(10)
                        }
                        Write-GuardAtomic $statePath ($state | ConvertTo-Json -Depth 12)
                    }
                }
                if (($ReportOnce -and ($now - $started).TotalSeconds -ge 5) -or (-not $ReportOnce -and ($now - $lastReport).TotalSeconds -ge 3)) {
                    $report = @('Tradebook guard - ' + $Mode, 'Read: ' + $moment.Local.ToString('yyyy-MM-dd HH:mm:ss') + ' Central',
                        'Covered connected accounts: ' + $rows.Count, 'Raw Get values without current-session native updates remain unavailable for loss actions.') + @($display)
                    if (-not $rows.Count) { $report += 'NO COVERED ACCOUNTS. Check the connection and account prefixes; no loss protection is established.' }
                    if (-not $canAct) { $report += 'NO NEW ACTIONS: outside a supported exchange trading day, or its installed calendar is unavailable/outdated.' }
                    $text = $report -join [Environment]::NewLine
                    Write-Host $text
                    Write-GuardAtomic (Join-Path $folder 'status.txt') $text
                    if ($statusEnabled) {
                        try { Write-GuardStatusSnapshot $folder $config $Mode $feed $statusReadings.ToArray() $state $canAct $now ([datetime]::UtcNow) $PID }
                        catch { Write-Warning ('Status display update failed: ' + $_.Exception.Message) }
                    }
                    $lastReport = $now
                }
                $lastError = ''
                if ($ReportOnce -and ($now - $started).TotalSeconds -ge 5) { break }
            } catch {
                foreach ($p in $cache.Values) { $p.Samples = 0; $p.BelowSamples = 0; $p.BelowSince = $null; $p.StableAt = [datetime]::UtcNow }
                $message = 'GUARD UNAVAILABLE: ' + $_.Exception.Message
                if ($message -cne $lastError) { Write-Warning $message; $lastError = $message }
                Write-GuardAtomic (Join-Path $folder 'status.txt') $message
                if ($statusEnabled -and ([datetime]::UtcNow - $lastStatusError).TotalSeconds -ge 3) {
                    try { Write-GuardStatusSnapshot $folder $config $Mode $null @() $state $false ([datetime]::UtcNow) ([datetime]::UtcNow) $PID $message }
                    catch { Write-Warning ('Status display update failed: ' + $_.Exception.Message) }
                    $lastStatusError = [datetime]::UtcNow
                }
                if ($ReportOnce -and ([datetime]::UtcNow - $started).TotalSeconds -ge 5) { break }
            }
            Start-Sleep -Milliseconds 250
        }
    } finally {
        if ($statusEnabled -and $null -ne $state) {
            try { Write-GuardStatusSnapshot $folder $config $Mode $null @() $state $false ([datetime]::UtcNow) ([datetime]::UtcNow) $PID 'Controller stopped. Continuous enforcement is not running.' $true }
            catch { Write-Warning ('Status display update failed: ' + $_.Exception.Message) }
        }
        $lease.Dispose()
    }
}

if ($MyInvocation.InvocationName -ne '.') { Invoke-TradebookGuard }
