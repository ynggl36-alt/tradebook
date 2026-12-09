$ErrorActionPreference='Stop'
$repo=Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
Import-Module (Join-Path $repo 'public/guard/GuardStatus.psm1') -Force
Import-Module (Join-Path $repo 'public/guard/GuardPolicy.psm1')
$fixture=Join-Path ([IO.Path]::GetTempPath()) ('tradebook-status-'+[guid]::NewGuid().ToString('N'))
$null=New-Item -ItemType Directory $fixture
$statusCounter=[pscustomobject]@{Passed=0}
Set-Item Function:CheckStatus ({ param([bool]$Value,[string]$Message) if (-not $Value) { throw $Message }; $statusCounter.Passed++ }.GetNewClosure())
function NewStatusFixture([datetime]$Now) {
    $config=[pscustomobject]@{DailyLossLimit=[decimal]100.75;CutoffLocal='13:00'}
    $feed=[pscustomobject]@{At=$Now.AddMilliseconds(-100)}
    $readings=@(
        [pscustomobject]@{Account='EXAMPLE-A';Connected=$true;ReportedNet=[decimal]-10;PnlReady=$true;PnlReason='observing native P&L'},
        [pscustomobject]@{Account='EXAMPLE-B';Connected=$true;ReportedNet=[decimal]-20;PnlReady=$false;PnlReason='waiting for a native realized update in this session'}
    )
    $state=[pscustomobject]@{Entries=@()}
    New-GuardStatusSnapshot $config 'Live' $feed $readings $state $true $Now $Now 12345
}
function CopyStatus($Value) { $Value | ConvertTo-Json -Depth 10 | ConvertFrom-Json }
try {
    $now=([datetime]'2026-06-15T15:00:00Z').ToUniversalTime()
    $s=NewStatusFixture $now
    $v=Get-GuardStatusView $s $now
    CheckStatus ($v.Fresh -and $v.Ready -eq 1 -and $v.Total -eq 2 -and $v.Severity -ceq 'Warning') 'Running is distinct from partial account readiness'
    CheckStatus ($v.Accounts[1].Loss -ceq 'Waiting for session P&L' -and $v.Accounts[1].Remaining -ceq '--') 'Unready total cannot imply remaining protection'
    $s.Accounts[1].PnlReason='settling after an execution/position/realized change'
    $v=Get-GuardStatusView $s $now
    CheckStatus ($v.Accounts[1].Loss -ceq 'Waiting for stable data' -and $v.Ready -eq 1) 'Settling is distinct from a missing session value'
    CheckStatus ($v.Rules.Contains('100.75')) 'Fractional private trigger is preserved'
    CheckStatus ($v.Accounts[0].Lock -ceq 'Not checked' -and $v.Accounts[0].Detail.Contains('manual locks may exist')) 'No action record is not proof of unlocked'
    $s.Accounts[1].PnlReady=$true
    CheckStatus ((Get-GuardStatusView $s $now).Severity -ceq 'Good') 'Healthy mode and all account readiness can be displayed together'
    $s.Mode='Observe'; $v=Get-GuardStatusView $s $now
    CheckStatus ($v.Ready -eq 0 -and $v.Severity -ceq 'Warning' -and $v.Summary.Contains('not sending')) 'Observation never displays loss protection ready'
    $s.Mode='Live'; $s.CanAct=$false
    CheckStatus ((Get-GuardStatusView $s $now).Ready -eq 0) 'Calendar/session denial gates readiness independently of P&L'
    $s=NewStatusFixture $now; $s.Accounts[1].PnlReady=$true; $s.FeedUtc=$now.AddSeconds(-7).ToString('o')
    CheckStatus ((Get-GuardStatusView $s $now).Ready -eq 0 -and (Get-GuardStatusView $s $now).Severity -ceq 'Error') 'A fresh JSON document cannot freshen its old native feed'
    $s=NewStatusFixture $now; $s.AssessedUtc=$now.AddSeconds(-7).ToString('o')
    CheckStatus (-not (Get-GuardStatusView $s $now).DataFresh) 'Long native automation does not freshen its earlier assessment'
    $s=NewStatusFixture $now
    CheckStatus (-not (Get-GuardStatusView $s $now.AddSeconds(9)).Fresh) 'Stopped producer becomes unavailable without another write'
    $s.UpdatedUtc=$now.AddSeconds(4).ToString('o')
    CheckStatus (-not (Get-GuardStatusView $s $now).Fresh) 'Future publication is rejected'
    foreach ($field in @('FeedUtc','AssessedUtc')) {
        $s=NewStatusFixture $now; $s.$field=$now.AddSeconds(4).ToString('o')
        CheckStatus (-not (Get-GuardStatusView $s $now).Fresh) ('Future input is rejected: '+$field)
    }
    $s=NewStatusFixture $now; $s.Health='Stopped'; $s.Problem='Single observation ended.'
    CheckStatus ((Get-GuardStatusView $s $now).Headline -ceq 'Guard is not running') 'A finished ReportOnce cannot look continuously active'
    $s.Health='Unavailable'; $s.Problem="Could not find file 'C:\Synthetic\feed.xml'."
    $v=Get-GuardStatusView $s $now
    CheckStatus ($v.Headline -ceq 'Waiting for NinjaTrader account data' -and $v.Ready -eq 0 -and $v.Summary.Contains('Neither rule')) 'Missing feed means neither rule can act'
    $s.Health='Unavailable'; $s.Problem='Synthetic read failure'
    CheckStatus ((Get-GuardStatusView $s $now).Severity -ceq 'Error') 'Fresh error report remains unavailable'
    $s=NewStatusFixture $now; $s.Accounts=@()
    CheckStatus ((Get-GuardStatusView $s $now).Severity -ceq 'Error') 'An empty roster never displays all-ready success'
    foreach ($badNet in @($null,'')) {
        $s=NewStatusFixture $now; $s.Accounts[0].ReportedNet=$badNet
        CheckStatus (-not (Get-GuardStatusView $s $now).Accounts[0].Ready) 'Missing reported net cannot be ready'
    }
    $s=NewStatusFixture $now; $s.Accounts[0].ReportedNet=0
    CheckStatus ((Get-GuardStatusView $s $now).Accounts[0].Ready) 'Explicit numerical zero remains valid'
    $s.Accounts[0].ReportedNet='not a number'
    CheckStatus ((Get-GuardStatusView $s $now).Severity -ceq 'Error') 'Invalid totals fail closed'
    foreach ($badNet in @($false,$true,'  ')) {
        $s=NewStatusFixture $now; $s.Accounts[0].ReportedNet=$badNet
        CheckStatus (-not (Get-GuardStatusView $s $now).Accounts.Count) 'Boolean or whitespace totals cannot masquerade as numeric zero'
    }
    $s=NewStatusFixture $now; $s.Accounts[0].PnlReady='true'
    CheckStatus ((Get-GuardStatusView $s $now).Severity -ceq 'Error') 'String booleans cannot masquerade as readiness'
    $s=NewStatusFixture $now; $s.Accounts[1].Account=$s.Accounts[0].Account
    CheckStatus ((Get-GuardStatusView $s $now).Severity -ceq 'Error') 'Malformed duplicate wire identities fail closed'
    $boundary=([datetime]'2026-06-15T22:00:00Z').ToUniversalTime()
    $s=NewStatusFixture $boundary.AddSeconds(-1); $s.UpdatedUtc=$boundary.AddSeconds(1).ToString('o')
    CheckStatus (-not (Get-GuardStatusView $s $boundary.AddSeconds(1)).DataFresh) 'Publication crossing session rollover cannot relabel old readiness'
    $config=[pscustomobject]@{DailyLossLimit=100;CutoffLocal='13:00'}
    $entry=[pscustomobject]@{Account='EXAMPLE-MISSING';Session='2026-06-15';Reason='synthetic';Status='Pending';Detail='Synthetic native failure';NativeLabel='';ExpectedUtc='';CreatedUtc=$now.ToString('o')}
    $state=[pscustomobject]@{Entries=@($entry)}
    $s=New-GuardStatusSnapshot $config 'Live' ([pscustomobject]@{At=$now}) @([pscustomobject]@{Account='EXAMPLE-A';Connected=$true;ReportedNet=10;PnlReady=$true;PnlReason='observing native P&L'}) $state $true $now $now 12345
    CheckStatus ((Get-GuardStatusView $s $now).Severity -ceq 'Error' -and $s.Unconfirmed -eq 1) 'A disappeared account lock failure remains visible globally'
    $entry.Account='EXAMPLE-A'; $entry.Status='Intent'; $entry.ExpectedUtc=$now.AddSeconds(-1).ToString('o')
    $s=New-GuardStatusSnapshot $config 'Live' ([pscustomobject]@{At=$now}) @([pscustomobject]@{Account='EXAMPLE-A';Connected=$true;ReportedNet=10;PnlReady=$true;PnlReason='observing native P&L'}) $state $true $now $now 12345
    CheckStatus ((Get-GuardStatusView $s $now).Accounts[0].Lock -ceq 'Outcome unconfirmed') 'An inferred deadline never erases final-click ambiguity'
    $entry.Status='ActiveUnverifiedExpiry'
    $s=New-GuardStatusSnapshot $config 'Live' ([pscustomobject]@{At=$now}) @([pscustomobject]@{Account='EXAMPLE-A';Connected=$true;ReportedNet=10;PnlReady=$true;PnlReason='observing native P&L'}) $state $true $now $now 12345
    CheckStatus ((Get-GuardStatusView $s $now).Accounts[0].Attention) 'Time-only readback never becomes confirmed by a clock calculation'
    $later=$now.AddDays(1)
    $s=New-GuardStatusSnapshot $config 'Live' ([pscustomobject]@{At=$later}) @() $state $true $later $later 12345
    CheckStatus ($s.Recent.Count -eq 1 -and $s.Recent[0].Status -ceq 'ActiveUnverifiedExpiry') 'Prior time-only observation stays explicitly historical'
    $v=Get-GuardStatusView $s $later.AddSeconds(9)
    CheckStatus ($v.Recent.Count -eq 1 -and -not $v.Fresh) 'Stale status retains last-recorded action evidence'
    $s=NewStatusFixture $now; $s.Accounts[0].LockStatus='Ended'
    CheckStatus ((Get-GuardStatusView $s $now).Accounts[0].Lock.Contains('No lock requested')) 'Near-expiry no-send is not a completed lock'
    CheckStatus (-not (Get-GuardStatusView $s $now).Accounts[0].Ready) 'Consumed no-send entry is not eligible for another loss request this session'
    $s.Accounts[0].LockStatus='Confirmed'; $s.Accounts[0].ExpectedUtc=''
    CheckStatus ((Get-GuardStatusView $s $now).Severity -ceq 'Error') 'Confirmed without a dated expiry is invalid'
    $s.Accounts[0].ExpectedUtc=$now.AddSeconds(-1).ToString('o')
    CheckStatus (-not (Get-GuardStatusView $s $now).Accounts[0].Ready -and -not (Get-GuardStatusView $s $now).Accounts[0].Locked) 'Expired recorded lock cannot imply current protection or a new request'
    $s.Accounts[0].ExpectedUtc=$now.AddMinutes(30).ToString('o')
    CheckStatus ((Get-GuardStatusView $s $now).Accounts[0].Locked -and -not (Get-GuardStatusView $s $now).Accounts[0].Ready) 'Active dated lock record stays distinct from new-request readiness'
    $s=CopyStatus (NewStatusFixture $now)
    CheckStatus ((Get-GuardStatusView $s $now).Ready -eq 1) 'Wire round trip works on both WinPS strings and newer parsed DateTimes'
    $statusPath=Join-Path $fixture 'status.json'
    Write-GuardAtomic $statusPath ($s | ConvertTo-Json -Depth 10)
    $read=Read-GuardStatusSnapshot $statusPath
    CheckStatus ((Get-GuardStatusView $read $now).Ready -eq 1) 'Actual atomic writer/reader preserve the readiness contract'
    [IO.File]::WriteAllText($statusPath,'{broken')
    $rejected=$false; try { $null=Read-GuardStatusSnapshot $statusPath } catch { $rejected=$true }
    CheckStatus $rejected 'Corrupt JSON is not silently converted to healthy status'
    $noThrow=$true
    try { Write-GuardStatusSnapshot (Join-Path $fixture 'absent') $config 'Live' $null @() $state $false $now $now 12345 'synthetic' -WarningAction SilentlyContinue } catch { $noThrow=$false }
    CheckStatus $noThrow 'Display publication failure cannot escape into the enforcement loop'
    if ($env:OS -eq 'Windows_NT') { & (Join-Path $PSScriptRoot 'StatusWindow.ps1') }
    Write-Host ('PASS: '+$statusCounter.Passed+' status contract/window checks; synthetic data only.')
} finally { Remove-Item -LiteralPath $fixture -Recurse -Force }
