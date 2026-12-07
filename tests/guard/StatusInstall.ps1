$ErrorActionPreference='Stop'
$repo=Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$fixture=Join-Path ([IO.Path]::GetTempPath()) ('guard-status-install-'+[guid]::NewGuid().ToString('N'))
$null=New-Item -ItemType Directory $fixture
$originalSystemRoot=$env:SystemRoot
if (-not $env:SystemRoot) { $env:SystemRoot=Join-Path $fixture 'Windows' }
try {
    # Run the actual installer script, with a deliberately clobbering prerequisite
    # param block and synthetic task APIs. This catches dot-source binding errors.
    Copy-Item (Join-Path $repo 'public/guard/Install-GuardStatus.ps1') (Join-Path $fixture 'Install-GuardStatus.ps1')
    foreach ($name in @('TradebookGuardStatus.ps1','GuardStatus.psm1','GuardPolicy.psm1')) { [IO.File]::WriteAllText((Join-Path $fixture $name),'synthetic') }
    $prerequisite=@'
param([switch]$StartNow)
function Get-GuardStartupIdentity { [pscustomobject]@{Sid='SYNTHETIC';Name='EXAMPLE'} }
function Get-GuardStartupFolder { $PSScriptRoot }
function Test-GuardStartupDefinition { return $true }
'@
    [IO.File]::WriteAllText((Join-Path $fixture 'Install-GuardStartup.ps1'),$prerequisite)
    $counter=[pscustomobject]@{Started=0;Registered=0;Args='';Level=''}
    function Get-ScheduledTask { param($ErrorAction) @() }
    function New-ScheduledTaskAction { param($Execute,$Argument,$WorkingDirectory) [pscustomobject]@{Arguments=$Argument} }
    function New-ScheduledTaskTrigger { param([switch]$AtLogOn,$User) [pscustomobject]@{User=$User} }
    function New-ScheduledTaskPrincipal { param($UserId,$LogonType,$RunLevel) [pscustomobject]@{RunLevel=$RunLevel} }
    function New-ScheduledTaskSettingsSet { param([switch]$AllowStartIfOnBatteries,[switch]$DontStopIfGoingOnBatteries,[switch]$StartWhenAvailable,$ExecutionTimeLimit,$MultipleInstances,$RestartCount,$RestartInterval) [pscustomobject]@{Instances=$MultipleInstances} }
    Set-Item Function:Register-ScheduledTask ({ param($TaskName,$TaskPath,$Action,$Trigger,$Principal,$Settings,$Description,$ErrorAction) $counter.Registered++; $counter.Args=$Action.Arguments; $counter.Level=$Principal.RunLevel }.GetNewClosure())
    Set-Item Function:Start-ScheduledTask ({ param($TaskName,$TaskPath,$ErrorAction) $counter.Started++ }.GetNewClosure())
    & (Join-Path $fixture 'Install-GuardStatus.ps1') -StartNow
    if ($counter.Registered -ne 1 -or $counter.Started -ne 1) { throw 'Actual -StartNow binding did not launch the synthetic viewer task' }
    if ($counter.Args -notmatch '-STA -WindowStyle Hidden' -or $counter.Level -cne 'Limited') { throw 'Viewer task must be STA, hidden console and limited interactive' }
    Write-Host 'PASS: actual viewer installer parameter binding; synthetic task APIs only.'
} finally { $env:SystemRoot=$originalSystemRoot; Remove-Item -LiteralPath $fixture -Recurse -Force }
