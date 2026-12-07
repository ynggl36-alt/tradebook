$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('tradebook-guard-tests-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $scratch
$env:LOCALAPPDATA = $scratch
. (Join-Path $root 'public/guard/TradebookGuard.ps1')
$script:passed = 0
function Check([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
    $script:passed++
}
function Reject([scriptblock]$Action, [string]$Message) {
    $rejected = $false
    try { & $Action } catch { $rejected = $true }
    Check $rejected $Message
}
function Sample([datetime]$At, [double]$R = -10, [double]$U = -91) {
    [pscustomobject]@{ name = 'EXAMPLE-A'; connection = 'Synthetic'; provider = 'Synthetic'; currency = 'USD'; connected = 'true';
        realized = $R.ToString([Globalization.CultureInfo]::InvariantCulture); floating = $U.ToString([Globalization.CultureInfo]::InvariantCulture);
        realizedKnown = 'true'; floatingKnown = 'true'; realizedAtUtc = $At.AddMinutes(-1).ToString('o'); floatingAtUtc = $At.ToString('o');
        structuralAtUtc = $At.AddSeconds(-5).ToString('o'); revision = '1'; executionRevision = '1'; epoch = 'synthetic-epoch';
        stableRead = 'true'; flat = 'false'; positions = 'SYNTHETIC:Long:1'; error = '' }
}
try {
    $t = [datetime]::Parse('2026-06-15T15:00:00Z').ToUniversalTime()
    $moment = Get-GuardMoment $t
    Check ($moment.Day -eq '2026-06-15') 'Morning session date'
    Check ((Get-GuardMoment ([datetime]'2026-06-15T22:00:00Z')).Day -eq '2026-06-16') 'Evening starts a new session'
    Check (-not (Test-GuardCutoff (Get-GuardMoment ([datetime]'2026-06-15T22:00:00Z')) '13:00')) 'Evening must not reapply daytime cutoff'
    Check (Test-GuardCutoff (Get-GuardMoment ([datetime]'2026-06-15T18:00:00Z')) '13:00') 'Summer Central cutoff'
    Check (Test-GuardCutoff (Get-GuardMoment ([datetime]'2026-12-01T19:00:00Z')) '13:00') 'Winter Central cutoff'
    Check (-not (Test-GuardCutoff (Get-GuardMoment ([datetime]'2026-06-14T18:00:00Z')) '13:00')) 'Weekend cutoff skipped'
    Check ((Get-GuardMoment ([datetime]'2026-03-09T15:00:00Z')).StartUtc.ToString('o').StartsWith('2026-03-08T22:00:00')) 'Spring DST session start'
    Check ((Get-GuardMoment ([datetime]'2026-11-02T15:00:00Z')).StartUtc.ToString('o').StartsWith('2026-11-01T23:00:00')) 'Autumn DST session start'
    $row = Sample $t
    $a = Get-GuardAssessment $row $null $moment $t 100 1 'instance'
    Check (-not $a.Loss) 'A first threshold sample is insufficient'
    $a = Get-GuardAssessment $row $a.State $moment $t.AddSeconds(1) 100 2 'instance'
    Check (-not $a.Loss) 'One settled sample is insufficient'
    $a = Get-GuardAssessment $row $a.State $moment $t.AddMilliseconds(1300) 100 3 'instance'
    Check $a.Loss 'Two settled threshold samples trigger independently'
    $positive = Sample $t 25 0; $positive.flat = 'true'
    $b = Get-GuardAssessment $positive $null $moment $t 100 1 'instance'
    Check (-not $b.Loss) 'Another profitable account is unaffected by the loss trigger'
    $row.realizedAtUtc = $t.AddDays(-1).ToString('o')
    $a = Get-GuardAssessment $row $a.State $moment $t.AddSeconds(2) 100 4 'instance'
    Check (-not $a.Loss -and $a.State.BelowSamples -eq 0) 'Prior-session/native-unavailable gap clears breach streak'
    $row = Sample $t; $row.floatingAtUtc = $t.AddSeconds(-20).ToString('o')
    $a = Get-GuardAssessment $row $null $moment $t 100 1 'instance'
    Check ($a.Status -match 'no fresh' -and -not $a.Loss) 'A fresh XML heartbeat does not make old floating P&L fresh'
    $row = Sample $t; $row.realizedAtUtc = $t.AddMinutes(5).ToString('o')
    $a = Get-GuardAssessment $row $null $moment $t 100 1 'instance'
    Check (-not $a.Loss -and $a.Status -match 'waiting') 'Future field timestamps unavailable'
    $row = Sample $t; $row.structuralAtUtc = ''
    $a = Get-GuardAssessment $row $null $moment $t 100 1 'instance'
    Check (-not $a.Loss -and $a.Status -match 'unavailable') 'Malformed position metadata stays row-local unavailable'
    Check (Test-GuardCutoff (Get-GuardMoment ([datetime]'2026-06-15T18:00:00Z')) '13:00') 'Loss metadata failure does not suppress the time rule'
    $row = Sample $t -40 -90
    $a = Get-GuardAssessment $row $null $moment $t 100 1 'instance'
    $row.realized = '-130'; $row.revision = '2'; $row.structuralAtUtc = $t.AddSeconds(1).ToString('o')
    $a = Get-GuardAssessment $row $a.State $moment $t.AddSeconds(1) 100 2 'instance'
    Check (-not $a.Loss -and $a.Status -match 'settling') 'A close with old floating loss cannot immediately double-count'
    $row.flat = 'true'
    $a = Get-GuardAssessment $row $a.State $moment $t.AddSeconds(3) 100 3 'instance'
    Check (-not $a.Loss -and $a.Status -match 'transition') 'Flat positions with nonzero floating loss are unavailable'
    $row = Sample $t -40 0; $row.flat = 'true'
    $a = Get-GuardAssessment $row $null $moment $t 100 1 'instance'
    $a = Get-GuardAssessment $row $a.State $moment $t.AddSeconds(1) 100 2 'instance'
    $row.realized = '0'; $row.realizedAtUtc = $t.AddSeconds(2).ToString('o'); $row.executionRevision = '2'
    $a = Get-GuardAssessment $row $a.State $moment $t.AddSeconds(3) 100 3 'instance'
    Check ($a.State.Poisoned -and -not $a.Loss) 'Even execution-coincident zero resets cannot establish continuity'
    Check ((Get-NativeEodDeadline 'End of trading day (4:00 PM)' '2026-06-15').ToString('o').StartsWith('2026-06-15T21:00:00')) 'Native summer label interpreted for validation'
    Check ((Get-NativeEodDeadline 'End of trading day (4:00 PM)' '2026-12-01').ToString('o').StartsWith('2026-12-01T22:00:00')) 'Native winter label interpreted for validation'
    Reject { Get-NativeEodDeadline 'Custom (4:00 PM)' '2026-12-01' } 'Custom time is never substituted'
    Reject { Get-NativeEodDeadline 'End of trading day (5:00 PM)' '2026-12-01' } 'Unexpected expiry source needs validation'
    Check (-not (Test-GuardNativeExpiry '4:00 PM' ([datetime]'2026-12-01T22:00:00Z') ([datetime]'2026-12-01T18:00:00Z'))) 'A clock-only readback cannot establish an expiry date'
    Check (Test-GuardNativeExpiry '12/1/2026 4:00 PM' ([datetime]'2026-12-01T22:00:00Z') ([datetime]'2026-12-01T18:00:00Z')) 'Matching native dated expiry can verify'
    Check (-not (Test-GuardNativeExpiry '12/2/2026 4:00 PM' ([datetime]'2026-12-01T22:00:00Z') ([datetime]'2026-12-01T18:00:00Z'))) 'Next-session dated expiry is not the requested expiry'
    $configPath = Join-Path $scratch 'rules.json'
    Write-GuardAtomic $configPath '{"DailyLossLimit":100,"CutoffLocal":"13:00","AccountPrefixes":["EXAMPLE"]}'
    $config = Read-GuardConfig $configPath
    Check ($config.ValidatedFor -eq '') 'Installation has no live validation acknowledgement'
    Check (Test-GuardScope 'EXAMPLE-NEW' $config) 'New matching account automatically covered'
    Check (-not (Test-GuardScope 'Sim101' $config)) 'Local simulator excluded'
    $statePath = Join-Path $scratch 'state.json'
    $state = Read-GuardState $statePath $config.Id
    Check (Test-Path ($statePath + '.initialized')) 'Initialization marker persists'
    $state.Entries = @([pscustomobject]@{ Account='EXAMPLE-A'; Session='2026-06-15'; Reason='synthetic'; Status='Intent'; ExpectedUtc='2026-06-15T21:00:00Z'; NativeLabel='End of trading day (4:00 PM)'; Detail=''; CreatedUtc=$t.ToString('o') })
    $state.Evidence = @([pscustomobject]@{ Key='2026-06-15/EXAMPLE-A'; Session='2026-06-15'; LastR=-40; LastExecution=1; Poisoned=$true })
    Write-GuardAtomic $statePath ($state | ConvertTo-Json -Depth 12)
    $loaded = Read-GuardState $statePath $config.Id
    Check ($loaded.Entries[0].Status -eq 'Intent') 'Crash recovery retains verify-only intent'
    Check ($loaded.Evidence[0].Poisoned) 'Known invalid continuity survives controller restart'
    Remove-Item ($statePath + '.initialized')
    $null = Read-GuardState $statePath $config.Id
    Check (Test-Path ($statePath + '.initialized')) 'Existing state repairs an interrupted initialization marker'
    Remove-Item $statePath
    Reject { Read-GuardState $statePath $config.Id } 'Deleted initialized state is never silently recreated'
    Write-GuardAtomic $statePath '{broken'
    Reject { Read-GuardState $statePath $config.Id } 'Malformed state is never silently reset'

    $feedPath = Join-Path $scratch 'feed.xml'
    $xml = '<TradebookGuardFeed version="1" instance="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" processId="123" sequence="1" running="true" capturedAtUtc="' + $t.ToString('o') + '" calendarAvailable="true" calendarDay="2026-06-15" fullHoliday="false"><Account name="EXAMPLE-A" currency="USD" connected="true" /></TradebookGuardFeed>'
    Write-GuardAtomic $feedPath $xml
    $feed = Read-GuardFeed $feedPath $t
    Check ($feed.Rows.Count -eq 1 -and $feed.Rows[0].realized -eq '') 'Incomplete account fields stay missing, not zero'
    Check (Test-GuardTradingDay $feed $moment) 'Matching installed calendar permits a trading weekday'
    $feed.FullHoliday = 'true'
    Check (-not (Test-GuardTradingDay $feed $moment)) 'A full exchange holiday cannot schedule a next-session lock'
    $feed.FullHoliday = 'false'; $feed.CalendarAvailable = 'false'
    Check (-not (Test-GuardTradingDay $feed $moment)) 'Missing calendar does not assume every weekday is open'
    $feed.CalendarAvailable = 'true'; $feed.CalendarDay = '2026-06-16'
    Check (-not (Test-GuardTradingDay $feed $moment)) 'Calendar from another session cannot authorize a lock'
    Reject { Read-GuardFeed $feedPath $t.AddSeconds(6) } 'Stale source heartbeat rejected'
    Reject { Read-GuardFeed $feedPath $t.AddSeconds(-3) } 'Future source heartbeat rejected'
    Write-GuardAtomic $feedPath '<!DOCTYPE feed SYSTEM "file:///never-read"><TradebookGuardFeed />'
    Reject { Read-GuardFeed $feedPath $t } 'DTD/external entities forbidden'

    # Exercise the actual final-validation closure from normal script scope, without UI actions.
    $liveNow = [datetime]::UtcNow; $liveMoment = Get-GuardMoment $liveNow
    $callbackXml = $xml.Replace($t.ToString('o'), $liveNow.ToString('o')).Replace('calendarDay="2026-06-15"', ('calendarDay="' + $liveMoment.Day + '"'))
    Write-GuardAtomic $feedPath $callbackXml
    $parseErrors = $null; $tokens = $null
    $mainAst = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'public/guard/TradebookGuard.ps1'), [ref]$tokens, [ref]$parseErrors)
    Check ($parseErrors.Count -eq 0) 'Controller syntax parses'
    & {
        $entry = [pscustomobject]@{ Account='EXAMPLE-A'; Session=$liveMoment.Day }
        $callback = New-GuardValidation $feedPath 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa' 123 $entry $config
        & $callback
    }
    Check $true 'Final-validation callback resolves the captured parser in non-global script scope'

    $source = Get-Content (Join-Path $root 'public/guard/TradebookGuardMonitor.cs') -Raw
    $stubs = Get-Content (Join-Path $PSScriptRoot 'NinjaTraderStubs.cs') -Raw
    if ($PSVersionTable.PSEdition -eq 'Desktop') {
        Add-Type -TypeDefinition ($source + [Environment]::NewLine + $stubs) -ReferencedAssemblies @('System.dll','System.Core.dll','System.Xml.dll','System.Xml.Linq.dll')
    } else { Add-Type -TypeDefinition ($source + [Environment]::NewLine + $stubs) }
    Check $true 'Read-only monitor compiles against the declared API shape (not a real NinjaTrader compile)'
    # Exercise the actual background lifecycle with empty synthetic accounts, never the native platform.
    # A clean CI user owns this folder; an existing desktop installation must not be touched.
    $monitorFolder = Join-Path ([Environment]::GetFolderPath([Environment+SpecialFolder]::LocalApplicationData)) 'TradebookGuard'
    if (-not (Test-Path -LiteralPath $monitorFolder)) {
        $monitor = $null; $blocked = $null; $lease = $null
        $null = New-Item -ItemType Directory -Path $monitorFolder
        try {
            $monitor = [NinjaTrader.NinjaScript.AddOns.TradebookGuardMonitor]::new()
            $monitor.EnterState([NinjaTrader.NinjaScript.State]::SetDefaults)
            Check (-not (Test-Path (Join-Path $monitorFolder 'feed.xml'))) 'Defaults do not start a background feed'
            $monitor.EnterState([NinjaTrader.NinjaScript.State]::Active)
            $deadline = [datetime]::UtcNow.AddSeconds(5)
            while (-not (Test-Path (Join-Path $monitorFolder 'feed.xml')) -and [datetime]::UtcNow -lt $deadline) { Start-Sleep -Milliseconds 25 }
            Check (Test-Path (Join-Path $monitorFolder 'feed.xml')) 'Active starts the actual feed without a window callback'
            $status = Get-Content (Join-Path $monitorFolder 'monitor-status.txt') -Raw
            $monitor.CreateWindow([NinjaTrader.Gui.ControlCenter]::new())
            Check ((Get-Content (Join-Path $monitorFolder 'monitor-status.txt') -Raw) -eq $status) 'Window callback does not start a duplicate active feed'
            $monitor.EnterState([NinjaTrader.NinjaScript.State]::Terminated)
            $deadline = [datetime]::UtcNow.AddSeconds(5)
            do {
                try { $lease = [IO.File]::Open((Join-Path $monitorFolder 'monitor.lock'), 'Open', 'ReadWrite', 'None') }
                catch { Start-Sleep -Milliseconds 25 }
            } while ($null -eq $lease -and [datetime]::UtcNow -lt $deadline)
            Check ($null -ne $lease) 'Termination releases the feed lease without waiting on the UI thread'
            $monitor.CreateWindow([NinjaTrader.Gui.ControlCenter]::new())
            Check ((Get-Content (Join-Path $monitorFolder 'monitor-status.txt') -Raw) -eq $status) 'A late window callback cannot restart a terminated monitor'
            $blocked = [NinjaTrader.NinjaScript.AddOns.TradebookGuardMonitor]::new()
            $blocked.EnterState([NinjaTrader.NinjaScript.State]::Active)
            Check ((Get-Content (Join-Path $monitorFolder 'monitor-status.txt') -Raw) -match 'startup failed') 'Startup failure is recorded even with no Output window'
            $lease.Dispose(); $lease = $null
            $blocked.CreateWindow([NinjaTrader.Gui.ControlCenter]::new())
            Check ((Get-Content (Join-Path $monitorFolder 'monitor-status.txt') -Raw) -match 'monitor started') 'A later window callback can recover a failed startup'
        } finally {
            if ($null -ne $lease) { $lease.Dispose() }
            if ($null -ne $monitor) { $monitor.EnterState([NinjaTrader.NinjaScript.State]::Terminated) }
            if ($null -ne $blocked) { $blocked.EnterState([NinjaTrader.NinjaScript.State]::Terminated) }
            # Only remove the fixture directory this test created; allow asynchronous timer cleanup.
            $deadline = [datetime]::UtcNow.AddSeconds(5)
            do {
                try { [IO.Directory]::Delete($monitorFolder, $true); break }
                catch { Start-Sleep -Milliseconds 25 }
            } while ([datetime]::UtcNow -lt $deadline)
            if (Test-Path -LiteralPath $monitorFolder) { Write-Warning 'Temporary monitor fixture cleanup did not finish.' }
        }
    } else { Write-Host 'SKIP: monitor lifecycle fixture; an existing local guard folder was preserved.' }
    Write-Host ("PASS: {0} guard checks. Native Windows/NinjaTrader UI has NOT been exercised." -f $script:passed)
    & (Join-Path $PSScriptRoot 'Startup.ps1')
    & (Join-Path $PSScriptRoot 'Status.ps1')
    & (Join-Path $PSScriptRoot 'StatusInstall.ps1')
    & (Join-Path $PSScriptRoot 'StatusUpdate.ps1')
} finally { Remove-Item -LiteralPath $scratch -Recurse -Force }
