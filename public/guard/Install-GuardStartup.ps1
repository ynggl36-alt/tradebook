[CmdletBinding()]
param(
    [ValidateSet('Observe','Live')][string]$Mode = 'Observe',
    [switch]$StartNow
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'GuardPolicy.psm1') -Force

function Get-GuardStartupFolder {
    Join-Path ([Environment]::GetFolderPath([Environment+SpecialFolder]::LocalApplicationData)) 'TradebookGuard'
}
function Get-GuardStartupIdentity {
    if ($env:OS -ne 'Windows_NT' -or [TimeZoneInfo]::Local.Id -ne 'Central Standard Time') {
        throw 'Install on the NinjaTrader Windows computer using US Central time.'
    }
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
    if ($principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Use a normal, non-administrator PowerShell window. NinjaTrader must also run without administrator elevation.'
    }
    [pscustomobject]@{ Sid=$identity.User.Value; Name=$identity.Name }
}
function Resolve-GuardLogonSid([string]$UserId) {
    if (-not $UserId -or $UserId -match '^S-1-') { return $UserId }
    try {
        return [Security.Principal.NTAccount]::new($UserId).Translate([Security.Principal.SecurityIdentifier]).Value
    } catch [Security.Principal.IdentityNotMappedException] {
        return ''
    }
}
function Test-GuardStartupDefinition([string]$Text, $Owner, [string]$Program, [string]$Arguments, [string]$Folder, [string]$Marker, $ScheduledTask) {
    $settings = [Xml.XmlReaderSettings]::new()
    $settings.DtdProcessing = [Xml.DtdProcessing]::Prohibit; $settings.XmlResolver = $null
    $settings.MaxCharactersInDocument = 1048576
    $inputText = [IO.StringReader]::new($Text)
    $reader = [Xml.XmlReader]::Create($inputText, $settings)
    try { $xml = [Xml.XmlDocument]::new(); $xml.XmlResolver=$null; $xml.Load($reader) }
    finally { $reader.Dispose(); $inputText.Dispose() }
    $ns = [Xml.XmlNamespaceManager]::new($xml.NameTable)
    $ns.AddNamespace('t', 'http://schemas.microsoft.com/windows/2004/02/mit/task')
    $value = {
        param([string]$Path)
        $nodes = @($xml.SelectNodes('/t:Task/t:' + $Path, $ns))
        if ($nodes.Count -gt 1) { throw 'Duplicate scheduled-task definition fields.' }
        if ($nodes.Count -eq 0) { return '' }
        return [string]$nodes[0].InnerText
    }
    if ((& $value 'RegistrationInfo/t:Description') -cne $Marker) { return $false }
    # Registered XML preserves the principal SID even when CIM display names lose their domain.
    if (@($xml.SelectNodes('/t:Task/t:Principals/t:Principal', $ns)).Count -ne 1 -or
        (& $value 'Principals/t:Principal/t:UserId') -cne $Owner.Sid -or
        (& $value 'Principals/t:Principal/t:LogonType') -cne 'InteractiveToken') { return $false }
    $runLevel = & $value 'Principals/t:Principal/t:RunLevel'
    if (-not $runLevel) {
        # Windows exports can omit least privilege. Confirm it with the live Scheduler readback.
        if (-not $ScheduledTask -or -not $ScheduledTask.Principal -or
            [string]$ScheduledTask.Principal.RunLevel -ine 'Limited') { return $false }
    } elseif ($runLevel -cne 'LeastPrivilege') { return $false }
    if (@($xml.SelectNodes('/t:Task/t:Actions/*', $ns)).Count -ne 1 -or
        (& $value 'Actions/t:Exec/t:Command') -ine $Program -or
        (& $value 'Actions/t:Exec/t:Arguments') -cne $Arguments -or
        (& $value 'Actions/t:Exec/t:WorkingDirectory') -ine $Folder) { return $false }
    if (@($xml.SelectNodes('/t:Task/t:Triggers/*', $ns)).Count -ne 1 -or
        (Resolve-GuardLogonSid (& $value 'Triggers/t:LogonTrigger/t:UserId')) -cne $Owner.Sid) { return $false }
    if (@($xml.SelectNodes('/t:Task/t:Triggers/t:LogonTrigger/t:Repetition', $ns)).Count) { return $false }
    foreach ($path in @('Triggers/t:LogonTrigger/t:Enabled','Settings/t:Enabled','Settings/t:AllowStartOnDemand')) {
        $enabled = & $value $path
        if ($enabled -and $enabled -cne 'true') { return $false }
    }
    # A matching manual run is not proof that a restricted logon trigger will run later.
    foreach ($path in @('Triggers/t:LogonTrigger/t:StartBoundary','Triggers/t:LogonTrigger/t:EndBoundary')) {
        if ((& $value $path).Trim()) { return $false }
    }
    foreach ($path in @('Triggers/t:LogonTrigger/t:Delay','Triggers/t:LogonTrigger/t:ExecutionTimeLimit')) {
        $duration = & $value $path
        if ($duration) {
            try { if ([Xml.XmlConvert]::ToTimeSpan($duration) -ne [TimeSpan]::Zero) { return $false } }
            catch { return $false }
        }
    }
    foreach ($path in @('Settings/t:RunOnlyIfIdle','Settings/t:RunOnlyIfNetworkAvailable','Settings/t:DisallowStartOnRemoteAppSession')) {
        $condition = & $value $path
        if ($condition -and $condition -cne 'false') { return $false }
    }
    $instances = & $value 'Settings/t:MultipleInstancesPolicy'
    if ($instances -and $instances -cne 'IgnoreNew') { return $false }
    $required = @{
        'Settings/t:DisallowStartIfOnBatteries'='false'; 'Settings/t:StopIfGoingOnBatteries'='false'
        'Settings/t:StartWhenAvailable'='true'; 'Settings/t:RestartOnFailure/t:Count'='3'
    }
    foreach ($path in $required.Keys) { if ((& $value $path) -cne $required[$path]) { return $false } }
    try {
        if ([Xml.XmlConvert]::ToTimeSpan((& $value 'Settings/t:ExecutionTimeLimit')) -ne [TimeSpan]::Zero -or
            [Xml.XmlConvert]::ToTimeSpan((& $value 'Settings/t:RestartOnFailure/t:Interval')) -ne [TimeSpan]::FromMinutes(1)) { return $false }
    } catch { return $false }
    return $true
}
function Test-GuardStartupReport([string]$Text, [string]$ExpectedMode) {
    $prefix = 'Tradebook guard - ' + $ExpectedMode
    # The existing producer puts its metadata on one line. Accept separated headers too.
    return $Text.StartsWith($prefix + ' Read: ', [StringComparison]::Ordinal) -or
        $Text.StartsWith($prefix + [Environment]::NewLine, [StringComparison]::Ordinal)
}
function Get-GuardStartupProblems([string]$Text) {
    foreach ($line in ($Text -split '\r?\n')) {
        # The standard explanatory header includes the word "unavailable"; it is not a fault.
        if ($line -match '^(Tradebook guard - |Read: |Covered connected accounts: |Raw Get values )') { continue }
        if ($line -match '(?i)waiting|unavailable|no fresh|NO COVERED ACCOUNTS|NO NEW ACTIONS|counter reset|settling') { $line }
    }
}
function Wait-GuardStartupStatus([string]$Folder, [string]$ExpectedMode, [datetime]$After, [int]$WaitSeconds = 15) {
    $statusPath = Join-Path $Folder 'status.txt'
    $deadline = [datetime]::UtcNow.AddSeconds($WaitSeconds)
    do {
        if (Test-Path -LiteralPath $statusPath) {
            try {
                $file = Get-Item -LiteralPath $statusPath
                $text = Get-Content -LiteralPath $statusPath -Raw
                if ($file.LastWriteTimeUtc -ge $After -and (Test-GuardStartupReport $text $ExpectedMode)) {
                    Write-Host ('Fresh controller report received: ' + $ExpectedMode)
                    if (@(Get-GuardStartupProblems $text).Count) {
                        Write-Warning 'Controller is reporting, but some protection/data remains unavailable. Inspect the current report.'
                    }
                    Write-Host $text
                    return $true
                }
            } catch { }
        }
        Start-Sleep -Milliseconds 250
    } while ([datetime]::UtcNow -lt $deadline)
    Write-Warning ('No fresh ' + $ExpectedMode + ' report was confirmed. The logon task remains installed; start/health are not verified. Inspect Task Scheduler and current status.txt.')
    return $false
}
function Install-TradebookGuardStartup {
    $owner = Get-GuardStartupIdentity
    $folder = (Resolve-Path -LiteralPath (Get-GuardStartupFolder)).Path
    if ($folder -match '["%\r\n]') { throw 'Unsupported characters in the canonical guard folder.' }
    foreach ($name in @('TradebookGuard.ps1','GuardPolicy.psm1','NativeLockout.psm1')) {
        if (-not (Test-Path -LiteralPath (Join-Path $folder $name) -PathType Leaf)) { throw ('Missing local helper: ' + $name) }
    }
    $rulesPath = Join-Path $folder 'rules.json'
    $config = Read-GuardConfig $rulesPath
    if ($Mode -eq 'Live' -and $config.ValidatedFor -cne '0.1.0') {
        throw 'Live startup requires the matching private validation acknowledgement. No task changed.'
    }
    $taskName = 'Tradebook Guard'; $taskPath = '\'
    $marker = 'Tradebook local guard startup v1; interactive current-user task.'
    $program = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    if (-not (Test-Path -LiteralPath $program -PathType Leaf)) { throw 'Windows PowerShell was not found.' }
    $workerPath = Join-Path $folder 'TradebookGuard.ps1'
    $arguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Minimized -File "{0}" -Mode {1} -ConfigPath "{2}"' -f $workerPath, $Mode, $rulesPath
    # An unfiltered enumeration failure must not be mistaken for an absent task.
    $matches = @(Get-ScheduledTask -ErrorAction Stop | Where-Object { $_.TaskPath -ceq $taskPath -and $_.TaskName -ceq $taskName })
    if ($matches.Count -gt 1) { throw 'Ambiguous scheduled-task identity. Nothing changed.' }
    $existing = if ($matches.Count) { $matches[0] } else { $null }
    if ($existing) {
        $definition = Export-ScheduledTask -TaskName $taskName -TaskPath $taskPath -ErrorAction Stop
        if (-not (Test-GuardStartupDefinition $definition $owner $program $arguments $folder $marker $existing)) {
            throw 'An existing task has a different owner, mode or definition. It was left untouched; do not overwrite it blindly.'
        }
    }
    $active = $existing -and $existing.State -in @('Running','Queued')
    $probe = $null
    try {
        if ($StartNow -and -not $active) {
            $probe = [IO.FileStream]::new((Join-Path $folder 'executor.lock'), [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
        }
        if (-not $existing) {
            $action = New-ScheduledTaskAction -Execute $program -Argument $arguments -WorkingDirectory $folder
            $trigger = New-ScheduledTaskTrigger -AtLogOn -User $owner.Sid
            $principal = New-ScheduledTaskPrincipal -UserId $owner.Sid -LogonType Interactive -RunLevel Limited
            $options = @{
                AllowStartIfOnBatteries=$true; DontStopIfGoingOnBatteries=$true; StartWhenAvailable=$true
                ExecutionTimeLimit=[TimeSpan]::Zero; MultipleInstances='IgnoreNew'
                RestartCount=3; RestartInterval=[TimeSpan]::FromMinutes(1)
            }
            $settings = New-ScheduledTaskSettingsSet @options
            $registration = @{
                TaskName=$taskName; TaskPath=$taskPath; Action=$action; Trigger=$trigger
                Principal=$principal; Settings=$settings; Description=$marker; ErrorAction='Stop'
            }
            # Never force replacement of a task that appeared after lookup.
            $null = Register-ScheduledTask @registration
        }
    } finally { if ($null -ne $probe) { $probe.Dispose() } }
    Write-Host ('Current-user logon task installed or matched: ' + $taskName + ' / ' + $Mode)
    if ($StartNow) {
        $after = [datetime]::UtcNow
        if (-not $active) {
            try { Start-ScheduledTask -TaskName $taskName -TaskPath $taskPath -ErrorAction Stop }
            catch { throw ('The ' + $Mode + ' logon task REMAINS INSTALLED, but immediate start failed: ' + $_.Exception.Message) }
        }
        $null = Wait-GuardStartupStatus $folder $Mode $after
    } else { Write-Host 'Controller starts at the next sign-in. Immediate enforcement was not started.' }
    Write-Host 'Keep Windows awake and NinjaTrader running normally with its monitor. Accepted native locks persist; this local task is not tamper-proof.'
}
if ($MyInvocation.InvocationName -ne '.') { Install-TradebookGuardStartup }
