[CmdletBinding(SupportsShouldProcess,DefaultParameterSetName='Install')]
param(
    [Parameter(Mandatory,ParameterSetName='Install')][string]$LauncherPath,
    [Parameter(Mandatory,ParameterSetName='Restore')][switch]$RestoreConsole
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$migrationCmdlet = $PSCmdlet
$folder = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'TradebookGuard'
. (Join-Path $folder 'Install-GuardStartup.ps1')
$owner = Get-GuardStartupIdentity
$folder = (Resolve-Path -LiteralPath $folder).Path
if ($folder -match '["%\r\n]') { throw 'Unsupported characters in the guard path.' }
$launcher = Join-Path $folder 'TradebookGuardDesktop.exe'
$rules = Join-Path $folder 'rules.json'
$config = Read-GuardConfig $rules
$task = Get-ScheduledTask -TaskName 'Tradebook Guard' -TaskPath '\' -ErrorAction Stop
$definition = Export-ScheduledTask -TaskName 'Tradebook Guard' -TaskPath '\' -ErrorAction Stop
$marker = 'Tradebook local guard startup v1; interactive current-user task.'
$psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$worker = Join-Path $folder 'TradebookGuard.ps1'
$match = @(foreach ($mode in @('Observe','Live')) {
    $oldArgs = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Minimized -File "{0}" -Mode {1} -ConfigPath "{2}"' -f $worker,$mode,$rules
    if (Test-GuardStartupDefinition $definition $owner $psExe $oldArgs $folder $marker $task) { [pscustomobject]@{Mode=$mode; Migrated=$false} }
    if (Test-GuardStartupDefinition $definition $owner $launcher $mode $folder $marker $task) { [pscustomobject]@{Mode=$mode; Migrated=$true} }
})
if ($match.Count -ne 1) { throw 'The existing guard startup definition did not match; it was left untouched.' }
$mode = $match[0].Mode
if ($mode -ceq 'Live' -and $config.ValidatedFor -cne '0.1.0') { throw 'The saved Live acknowledgement is missing.' }
if ($RestoreConsole) {
    if (-not $match[0].Migrated) { Write-Host 'The original console action is already in place.'; return }
    $oldArgs = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Minimized -File "{0}" -Mode {1} -ConfigPath "{2}"' -f $worker,$mode,$rules
    if ($migrationCmdlet.ShouldProcess('Tradebook Guard at next Windows sign-in', "Restore the original action in existing $mode mode")) {
        if ((Export-ScheduledTask -TaskName $task.TaskName -TaskPath $task.TaskPath -ErrorAction Stop) -cne $definition) {
            throw 'The guard task changed during setup; it was left untouched.'
        }
        $action = New-ScheduledTaskAction -Execute $psExe -Argument $oldArgs -WorkingDirectory $folder
        $null = Set-ScheduledTask -TaskName $task.TaskName -TaskPath $task.TaskPath -Action $action -ErrorAction Stop
        $updated = Export-ScheduledTask -TaskName $task.TaskName -TaskPath $task.TaskPath -ErrorAction Stop
        $updatedTask = Get-ScheduledTask -TaskName $task.TaskName -TaskPath $task.TaskPath -ErrorAction Stop
        if (-not (Test-GuardStartupDefinition $updated $owner $psExe $oldArgs $folder $marker $updatedTask)) {
            throw 'The restored definition could not be verified. Check Task Scheduler before relying on next sign-in.'
        }
        Write-Host 'Original action restored for the next sign-in. No task was started or stopped.'
    }
    return
}
$source = (Resolve-Path -LiteralPath $LauncherPath).Path
if ($source -ieq $launcher) { throw 'Use the separately built staging executable.' }
if ($migrationCmdlet.ShouldProcess('Tradebook Guard at next Windows sign-in', "Use the console-free launcher in existing $mode mode")) {
    $probe = Start-Process -FilePath $source -ArgumentList '--probe' -PassThru
    if (-not $probe.WaitForExit(15000)) { $probe.Kill(); throw 'Launcher probe timed out; the task was not changed.' }
    if ($probe.ExitCode -ne 0) { throw 'Launcher probe failed; the task was not changed.' }
    $digest = (Get-FileHash -LiteralPath $source).Hash
    if (-not [IO.File]::Exists($launcher)) {
        $temp = $launcher + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
        try {
            [IO.File]::Copy($source,$temp,$false)
            if ((Get-FileHash -LiteralPath $temp).Hash -cne $digest) { throw 'Staged launcher hash changed.' }
            [IO.File]::Move($temp,$launcher)
        } finally { if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) } }
    }
    if ((Get-FileHash -LiteralPath $launcher).Hash -cne $digest) { throw 'An installed launcher differs; it was not replaced.' }
    if (-not $match[0].Migrated) {
        if ((Export-ScheduledTask -TaskName $task.TaskName -TaskPath $task.TaskPath -ErrorAction Stop) -cne $definition) {
            throw 'The guard task changed during setup; it was left untouched.'
        }
        $action = New-ScheduledTaskAction -Execute $launcher -Argument $mode -WorkingDirectory $folder
        $null = Set-ScheduledTask -TaskName $task.TaskName -TaskPath $task.TaskPath -Action $action -ErrorAction Stop
        $updated = Export-ScheduledTask -TaskName $task.TaskName -TaskPath $task.TaskPath -ErrorAction Stop
        $updatedTask = Get-ScheduledTask -TaskName $task.TaskName -TaskPath $task.TaskPath -ErrorAction Stop
        if (-not (Test-GuardStartupDefinition $updated $owner $launcher $mode $folder $marker $updatedTask)) {
            throw 'The task was updated but its new definition could not be verified. Check Task Scheduler before relying on next sign-in.'
        }
    }
    Write-Host "Existing mode: $mode. The task was not stopped or started. Verify a fresh report after the next sign-in."
}
