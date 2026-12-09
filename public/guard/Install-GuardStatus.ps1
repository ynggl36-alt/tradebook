[CmdletBinding()]
param([switch]$StartNow)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$startViewerNow=[bool]$StartNow
. (Join-Path $PSScriptRoot 'Install-GuardStartup.ps1')

function Install-TradebookGuardStatus {
    $owner=Get-GuardStartupIdentity
    $folder=(Resolve-Path -LiteralPath (Get-GuardStartupFolder)).Path
    if ($folder -match '["%\r\n]') { throw 'Unsupported characters in the canonical guard folder.' }
    foreach ($name in @('TradebookGuardStatus.ps1','GuardStatus.psm1','GuardPolicy.psm1')) {
        if (-not (Test-Path -LiteralPath (Join-Path $folder $name) -PathType Leaf)) { throw ('Missing status helper: '+$name) }
    }
    $taskName='Tradebook Guard Status'; $taskPath='\'
    $marker='Tradebook read-only status viewer v1; interactive current-user task.'
    $program=Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $arguments='-NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "{0}"' -f (Join-Path $folder 'TradebookGuardStatus.ps1')
    $matches=@(Get-ScheduledTask -ErrorAction Stop | Where-Object { $_.TaskPath -ceq $taskPath -and $_.TaskName -ceq $taskName })
    if ($matches.Count -gt 1) { throw 'Ambiguous viewer task identity.' }
    $existing=if ($matches.Count) { $matches[0] } else { $null }
    if ($existing -and -not (Test-GuardStartupDefinition (Export-ScheduledTask -TaskName $taskName -TaskPath $taskPath -ErrorAction Stop) $owner $program $arguments $folder $marker $existing)) {
        throw 'An existing viewer task has a different definition; it was left untouched.'
    }
    if (-not $existing) {
        $action=New-ScheduledTaskAction -Execute $program -Argument $arguments -WorkingDirectory $folder
        $trigger=New-ScheduledTaskTrigger -AtLogOn -User $owner.Sid
        $principal=New-ScheduledTaskPrincipal -UserId $owner.Sid -LogonType Interactive -RunLevel Limited
        $settings=New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew -RestartCount 3 -RestartInterval ([TimeSpan]::FromMinutes(1))
        $null=Register-ScheduledTask -TaskName $taskName -TaskPath $taskPath -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Description $marker -ErrorAction Stop
    }
    Write-Host 'Read-only status viewer logon task installed or matched. No enforcement setting changed.'
    if ($startViewerNow -and (-not $existing -or $existing.State -notin @('Running','Queued'))) {
        try { Start-ScheduledTask -TaskName $taskName -TaskPath $taskPath -ErrorAction Stop }
        catch { throw ('Viewer task remains installed, but immediate start failed: '+$_.Exception.Message) }
    }
    if ($startViewerNow) { Write-Host 'Look for the status window or its icon beside the Windows clock. Task startup alone does not verify guard readiness.' }
}
if ($MyInvocation.InvocationName -ne '.') { Install-TradebookGuardStatus }
