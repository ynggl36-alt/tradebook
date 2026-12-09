$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$fixture = Join-Path ([IO.Path]::GetTempPath()) ('tradebook-startup-' + [guid]::NewGuid().ToString('N'))
$folder = Join-Path $fixture 'guard with spaces'
$null = New-Item -ItemType Directory $folder -Force
$oldSystemRoot = $env:SystemRoot
$env:SystemRoot = Join-Path $fixture 'Windows'
$program = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$null = New-Item -ItemType Directory (Split-Path -Parent $program) -Force
[IO.File]::WriteAllText($program, 'synthetic; never executed')
foreach ($name in @('TradebookGuard.ps1','GuardPolicy.psm1','NativeLockout.psm1')) { [IO.File]::WriteAllText((Join-Path $folder $name), 'synthetic; never executed') }
. (Join-Path $repo 'public/guard/Install-GuardStartup.ps1')
$actualWait = (Get-Command Wait-GuardStartupStatus).ScriptBlock
$script:startupPassed=0
function CheckStartup([bool]$Value,[string]$Message) { if (-not $Value) { throw $Message }; $script:startupPassed++ }
function RejectStartup([scriptblock]$Action) { try { & $Action; return $false } catch { return $true } }
function Get-GuardStartupIdentity { [pscustomobject]@{ Sid='S-1-5-21-111-222-333-1001'; Name='EXAMPLE\Trader' } }
function Get-GuardStartupFolder { return $script:startupFolder }
function Get-ScheduledTask { param($ErrorAction) if ($script:lookupFailure) { throw 'synthetic lookup failure' }; return $script:existingTasks }
function Export-ScheduledTask { param($TaskName,$TaskPath,$ErrorAction) if ($TaskPath -cne '\') { throw 'Wrong task path' }; return $script:definition }
function New-ScheduledTaskAction { param($Execute,$Argument,$WorkingDirectory) [pscustomobject]@{ Execute=$Execute; Arguments=$Argument; WorkingDirectory=$WorkingDirectory } }
function New-ScheduledTaskTrigger { param([switch]$AtLogOn,$User) [pscustomobject]@{ AtLogOn=$AtLogOn; User=$User } }
function New-ScheduledTaskPrincipal { param($UserId,$LogonType,$RunLevel) [pscustomobject]@{ UserId=$UserId; LogonType=$LogonType; RunLevel=$RunLevel } }
function New-ScheduledTaskSettingsSet {
    param([switch]$AllowStartIfOnBatteries,[switch]$DontStopIfGoingOnBatteries,[switch]$StartWhenAvailable,$ExecutionTimeLimit,$MultipleInstances,$RestartCount,$RestartInterval)
    [pscustomobject]@{ AllowBattery=[bool]$AllowStartIfOnBatteries; KeepBattery=[bool]$DontStopIfGoingOnBatteries; CatchUp=[bool]$StartWhenAvailable;
        TimeLimit=$ExecutionTimeLimit; Instances=$MultipleInstances; RestartCount=$RestartCount; RestartInterval=$RestartInterval }
}
function Register-ScheduledTask {
    param($TaskName,$TaskPath,$Action,$Trigger,$Principal,$Settings,$Description,$ErrorAction,[switch]$Force)
    if ($Force) { throw 'A force registration was attempted' }
    if ($script:raceFailure) { throw 'Synthetic task appeared during creation' }
    $script:registered++
    $script:lastRegistration = [pscustomobject]@{ Name=$TaskName; Path=$TaskPath; Action=$Action; Trigger=$Trigger; Principal=$Principal; Settings=$Settings; Description=$Description }
}
function Start-ScheduledTask {
    param($TaskName,$TaskPath,$ErrorAction)
    if ($script:startFailure) { throw 'synthetic start failure' }
    $script:started++
    $testLease = [IO.File]::Open((Join-Path $script:startupFolder 'executor.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
    $testLease.Dispose()
}
function Wait-GuardStartupStatus { param($Folder,$ExpectedMode,$After,$WaitSeconds) $script:statusChecks++; return $true }
function ResetStartup {
    $script:startupFolder=$folder; $script:existingTasks=@(); $script:lookupFailure=$false; $script:raceFailure=$false
    $script:startFailure=$false; $script:registered=0; $script:started=0; $script:statusChecks=0; $script:lastRegistration=$null
    $script:Mode='Observe'; $script:StartNow=$false
    [IO.File]::WriteAllText((Join-Path $folder 'rules.json'), '{"DailyLossLimit":100,"CutoffLocal":"13:00","AccountPrefixes":["EXAMPLE"],"ValidatedFor":""}')
}
function SetMatchingTask([string]$State='Running') {
    $args = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Minimized -File "{0}" -Mode {1} -ConfigPath "{2}"' -f (Join-Path $folder 'TradebookGuard.ps1'), $Mode, (Join-Path $folder 'rules.json')
    $escape = { param($Text) [Security.SecurityElement]::Escape($Text) }
    $script:definition = '<Task xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task"><RegistrationInfo><Description>Tradebook local guard startup v1; interactive current-user task.</Description></RegistrationInfo>' +
        '<Principals><Principal id="Author"><UserId>S-1-5-21-111-222-333-1001</UserId><LogonType>InteractiveToken</LogonType><RunLevel>LeastPrivilege</RunLevel></Principal></Principals>' +
        '<Triggers><LogonTrigger><UserId>S-1-5-21-111-222-333-1001</UserId><Enabled>true</Enabled></LogonTrigger></Triggers>' +
        '<Actions Context="Author"><Exec><Command>' + (& $escape $program) + '</Command><Arguments>' + (& $escape $args) + '</Arguments><WorkingDirectory>' + (& $escape $folder) + '</WorkingDirectory></Exec></Actions>' +
        '<Settings><Enabled>true</Enabled><MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy><DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries><StopIfGoingOnBatteries>false</StopIfGoingOnBatteries><StartWhenAvailable>true</StartWhenAvailable><ExecutionTimeLimit>PT0S</ExecutionTimeLimit><RestartOnFailure><Count>3</Count><Interval>PT1M</Interval></RestartOnFailure></Settings></Task>'
    # CIM presentation can omit the domain; ownership must come from exported XML.
    $script:existingTasks=@([pscustomobject]@{ TaskPath='\'; TaskName='Tradebook Guard'; State=$State; Principal=[pscustomobject]@{UserId='Trader';RunLevel='Limited'} })
}
function New-ProducerReport([string]$ReportMode) {
    $Mode=$ReportMode
    $moment=[pscustomobject]@{Local=[datetime]'2026-06-15T14:00:00'}
    $rows=@(1)
    $display=@('EXAMPLE-A: native total 10 / observing native P&L')
    . $script:reportProducer
    return ($report -join [Environment]::NewLine)
}
try {
    ResetStartup
    Install-TradebookGuardStartup
    CheckStartup ($script:registered -eq 1 -and $script:started -eq 0) 'Default installation registers Observe without starting'
    CheckStartup ($script:lastRegistration.Principal.RunLevel -eq 'Limited' -and $script:lastRegistration.Principal.LogonType -eq 'Interactive') 'Only limited interactive principal is installed'
    CheckStartup ($script:lastRegistration.Settings.TimeLimit -eq [TimeSpan]::Zero -and $script:lastRegistration.Settings.Instances -eq 'IgnoreNew') 'No default runtime timeout or concurrent task copies'
    CheckStartup ($script:lastRegistration.Settings.AllowBattery -and $script:lastRegistration.Settings.KeepBattery -and $script:lastRegistration.Settings.RestartCount -eq 3) 'Battery and bounded failure-restart behavior explicit'
    CheckStartup ($script:lastRegistration.Action.Arguments.Contains('"' + (Join-Path $folder 'TradebookGuard.ps1') + '"')) 'Script path with spaces stays quoted'
    ResetStartup; $Mode='Live'
    CheckStartup (RejectStartup { Install-TradebookGuardStartup }) 'Live registration requires private validation acknowledgement'
    CheckStartup ($script:registered -eq 0) 'Failed live gate changes no task'
    ResetStartup; $StartNow=$true
    Install-TradebookGuardStartup
    CheckStartup ($script:started -eq 1 -and $script:statusChecks -eq 1) 'Immediate start releases singleton probe and checks current status'
    ResetStartup; $Mode='Live'; $StartNow=$true
    $liveRules='{"DailyLossLimit":100,"CutoffLocal":"13:00","AccountPrefixes":["EXAMPLE"],"ValidatedFor":"0.1.0"}'
    [IO.File]::WriteAllText((Join-Path $folder 'rules.json'),$liveRules)
    Install-TradebookGuardStartup
    CheckStartup ($script:started -eq 1 -and $script:lastRegistration.Action.Arguments.Contains('-Mode Live')) 'Acknowledged Live mode is explicit'
    CheckStartup ((Get-Content (Join-Path $folder 'rules.json') -Raw) -ceq $liveRules) 'Installer never rewrites rules or acknowledgement'
    ResetStartup; $script:lookupFailure=$true
    CheckStartup (RejectStartup { Install-TradebookGuardStartup }) 'Lookup failure cannot masquerade as absence'
    CheckStartup ($script:registered -eq 0) 'Failed lookup never registers'
    ResetStartup; SetMatchingTask; $StartNow=$true
    Install-TradebookGuardStartup
    CheckStartup ($script:registered -eq 0 -and $script:started -eq 0 -and $script:statusChecks -eq 1) 'Matching running task is left untouched and health rechecked'
    foreach ($bad in @('owner','elevation','logon','folder','mode','timeout','expired','future','delay','trigger-timeout','idle','network','demand','repetition','duplicate')) {
        ResetStartup; SetMatchingTask 'Queued'
        switch ($bad) {
            owner { $script:definition=$script:definition.Replace('1001','1002') }
            elevation { $script:definition=$script:definition.Replace('LeastPrivilege','HighestAvailable') }
            logon { $script:definition=$script:definition.Replace('InteractiveToken','S4U') }
            folder { $script:definition=$script:definition.Replace('<WorkingDirectory>','<WorkingDirectory>wrong') }
            mode { $script:definition=$script:definition.Replace('-Mode Observe','-Mode Live') }
            timeout { $script:definition=$script:definition.Replace('PT0S','PT72H') }
            expired { $script:definition=$script:definition.Replace('</LogonTrigger>','<EndBoundary>2000-01-01T00:00:00</EndBoundary></LogonTrigger>') }
            future { $script:definition=$script:definition.Replace('</LogonTrigger>','<StartBoundary>2100-01-01T00:00:00</StartBoundary></LogonTrigger>') }
            delay { $script:definition=$script:definition.Replace('</LogonTrigger>','<Delay>PT1H</Delay></LogonTrigger>') }
            trigger-timeout { $script:definition=$script:definition.Replace('</LogonTrigger>','<ExecutionTimeLimit>PT1H</ExecutionTimeLimit></LogonTrigger>') }
            idle { $script:definition=$script:definition.Replace('</Settings>','<RunOnlyIfIdle>true</RunOnlyIfIdle></Settings>') }
            network { $script:definition=$script:definition.Replace('</Settings>','<RunOnlyIfNetworkAvailable>true</RunOnlyIfNetworkAvailable></Settings>') }
            demand { $script:definition=$script:definition.Replace('</Settings>','<AllowStartOnDemand>false</AllowStartOnDemand></Settings>') }
            repetition { $script:definition=$script:definition.Replace('</LogonTrigger>','<Repetition><Interval>PT1H</Interval></Repetition></LogonTrigger>') }
            duplicate { $script:definition=$script:definition.Replace('</Settings>','<Enabled>true</Enabled></Settings>') }
        }
        CheckStartup (RejectStartup { Install-TradebookGuardStartup }) ('Conflicting queued definition is rejected: '+$bad)
        CheckStartup ($script:registered -eq 0 -and $script:started -eq 0) ('Conflicting definition remains untouched: '+$bad)
    }
    ResetStartup; SetMatchingTask
    $script:definition=$script:definition.Replace('<Enabled>true</Enabled>','').Replace('<MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy>','')
    $StartNow=$true
    Install-TradebookGuardStartup
    CheckStartup ($script:registered -eq 0 -and $script:statusChecks -eq 1) 'Omitted documented schema defaults are compatible'
    # Windows may export the logon trigger as an account name and omit RunLevel.
    function Resolve-GuardLogonSid([string]$UserId) {
        if ($UserId -ieq 'EXAMPLE\Trader') { return 'S-1-5-21-111-222-333-1001' }
        if ($UserId -match '^S-1-') { return $UserId }
        return ''
    }
    ResetStartup; SetMatchingTask
    $script:definition=$script:definition.Replace('<LogonTrigger><UserId>S-1-5-21-111-222-333-1001','<LogonTrigger><UserId>EXAMPLE\Trader').Replace('<RunLevel>LeastPrivilege</RunLevel>','')
    $StartNow=$true
    Install-TradebookGuardStartup
    CheckStartup ($script:registered -eq 0 -and $script:statusChecks -eq 1) 'Equivalent named logon trigger with confirmed Limited readback matches'
    $script:existingTasks[0].Principal.RunLevel='Highest'
    CheckStartup (RejectStartup { Install-TradebookGuardStartup }) 'Omitted XML RunLevel with elevated readback is rejected'
    $script:existingTasks[0].Principal.RunLevel='Limited'
    $script:definition=$script:definition.Replace('EXAMPLE\Trader','EXAMPLE\Unmapped')
    CheckStartup (RejectStartup { Install-TradebookGuardStartup }) 'Unmapped logon name is rejected'
    ResetStartup; $script:raceFailure=$true
    CheckStartup (RejectStartup { Install-TradebookGuardStartup }) 'A registration collision propagates safely'
    CheckStartup ($script:registered -eq 0) 'A concurrent task is not forcibly overwritten'
    ResetStartup; $StartNow=$true; $script:startFailure=$true
    $caught=''; try { Install-TradebookGuardStartup } catch { $caught=$_.Exception.Message }
    CheckStartup ($caught -match 'REMAINS INSTALLED' -and $script:registered -eq 1) 'Start failure reports the retained logon task'
    ResetStartup
    $script:startupFolder=Join-Path $fixture 'percent%folder'; $null=New-Item -ItemType Directory $script:startupFolder
    CheckStartup (RejectStartup { Install-TradebookGuardStartup }) 'Task Scheduler environment expansion in runtime path rejected'

    # Evaluate the actual worker assignment, not a guessed replacement report.
    $tokens=$null; $parseErrors=$null
    $workerAst=[Management.Automation.Language.Parser]::ParseFile((Join-Path $repo 'public/guard/TradebookGuard.ps1'),[ref]$tokens,[ref]$parseErrors)
    CheckStartup ($parseErrors.Count -eq 0) 'Report producer parses'
    $assignment=$workerAst.Find({param($n) $n -is [Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -ceq '$report'},$true)
    CheckStartup ($null -ne $assignment) 'Actual report assignment is available'
    $script:reportProducer=[scriptblock]::Create($assignment.Extent.Text)
    $produced=New-ProducerReport 'Observe'
    CheckStartup (Test-GuardStartupReport $produced 'Observe') 'Actual worker report is accepted'
    CheckStartup (@(Get-GuardStartupProblems $produced).Count -eq 0) 'Standard unavailable-data explanation is not a fault'
    CheckStartup (-not (Test-GuardStartupReport $produced 'Live')) 'Wrong actual report mode is rejected'
    CheckStartup (Test-GuardStartupReport (New-ProducerReport 'Live') 'Live') 'Actual Live report is accepted'
    CheckStartup (@(Get-GuardStartupProblems ($produced + [Environment]::NewLine + 'EXAMPLE-B: waiting for a native realized update in this session')).Count -eq 1) 'Account readiness problem is retained'
    CheckStartup (@(Get-GuardStartupProblems ($produced + [Environment]::NewLine + 'NO NEW ACTIONS: calendar unavailable')).Count -eq 1) 'Report-level unavailability is retained'
    $separated='Tradebook guard - Observe' + [Environment]::NewLine + 'Raw Get values remain unavailable until updates.' + [Environment]::NewLine + 'EXAMPLE-A: observing native P&L'
    CheckStartup ((Test-GuardStartupReport $separated 'Observe') -and @(Get-GuardStartupProblems $separated).Count -eq 0) 'Separated headers are supported without a boilerplate warning'
    ResetStartup
    $status = Join-Path $folder 'status.txt'; $after=[datetime]::UtcNow.AddSeconds(-1)
    [IO.File]::WriteAllText($status,$produced)
    CheckStartup ([bool](& $actualWait $folder 'Observe' $after 0)) 'Fresh actual expected-mode report accepted'
    [IO.File]::SetLastWriteTimeUtc($status,[datetime]::UtcNow.AddHours(-1))
    CheckStartup (-not [bool](& $actualWait $folder 'Observe' $after 0)) 'Old status cannot establish startup health'
    [IO.File]::WriteAllText($status,(New-ProducerReport 'Live'))
    CheckStartup (-not [bool](& $actualWait $folder 'Observe' $after 0)) 'Fresh wrong-mode status cannot establish startup health'
    Write-Host ("PASS: {0} startup checks using synthetic tasks only. No Windows task registered." -f $script:startupPassed)
} finally { $env:SystemRoot=$oldSystemRoot; Remove-Item $fixture -Recurse -Force }
# Hash after restoring SystemRoot: native crypto providers require the real Windows folder.
# Git blobs use LF; normalize a possible Windows CRLF checkout for the download digest.
$installerText=[IO.File]::ReadAllText((Join-Path $repo 'public/guard/Install-GuardStartup.ps1')).Replace("`r`n","`n")
$hash=[Security.Cryptography.SHA256]::Create()
try { $digest=([BitConverter]::ToString($hash.ComputeHash([Text.Encoding]::UTF8.GetBytes($installerText)))).Replace('-','').ToLowerInvariant() }
finally { $hash.Dispose() }
Write-Host ('INSTALLER_SHA256: ' + $digest)
