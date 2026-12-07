$ErrorActionPreference='Stop'
$repo=Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$fixture=Join-Path ([IO.Path]::GetTempPath()) ('guard-status-update-'+[guid]::NewGuid().ToString('N'))
$stage=Join-Path $fixture 'stage'; $installed=Join-Path $fixture 'installed'
$null=New-Item -ItemType Directory $stage,$installed
$script:updatePassed=0
function CheckUpdate([bool]$Value,[string]$Message) { if (-not $Value) { throw $Message }; $script:updatePassed++ }
try {
    $names=@('TradebookGuard.ps1','GuardPolicy.psm1','NativeLockout.psm1','Install-GuardStartup.ps1','GuardStatus.psm1','TradebookGuardStatus.ps1','Install-GuardStatus.ps1','Update-GuardStatus.ps1')
    $release=Get-Content (Join-Path $repo 'public/guard/status-release.json') -Raw | ConvertFrom-Json
    foreach ($name in $names) {
        $text=[IO.File]::ReadAllText((Join-Path $repo ('public/guard/'+$name))).Replace("`r`n","`n")
        $hash=[Security.Cryptography.SHA256]::Create()
        try { $digest=([BitConverter]::ToString($hash.ComputeHash([Text.Encoding]::UTF8.GetBytes($text)))).Replace('-','').ToLowerInvariant() }
        finally { $hash.Dispose() }
        CheckUpdate ($digest -ceq [string]$release.Files.$name) ('Release digest matches Git source: '+$name)
        [IO.File]::WriteAllText((Join-Path $stage $name),$text,[Text.UTF8Encoding]::new($false))
    }
    # Synthetic prerequisite identity; no task service, platform identity or account data.
    [IO.File]::WriteAllText((Join-Path $stage 'Install-GuardStartup.ps1'),"param([switch]`$StartNow)`nfunction Get-GuardStartupIdentity { [pscustomobject]@{Sid='SYNTHETIC'} }")
    $files=[ordered]@{}
    foreach ($name in $names) { $files[$name]=(Get-FileHash (Join-Path $stage $name) -Algorithm SHA256).Hash.ToLowerInvariant() }
    [IO.File]::WriteAllText((Join-Path $stage 'status-release.json'),([pscustomobject]@{Schema=1;Files=$files} | ConvertTo-Json))
    foreach ($name in @('TradebookGuard.ps1','GuardPolicy.psm1','NativeLockout.psm1')) { Copy-Item (Join-Path $stage $name) (Join-Path $installed $name) }
    foreach ($name in @('rules.json','state.json','state.json.initialized','feed.xml')) { [IO.File]::WriteAllText((Join-Path $installed $name),'PRIVATE FIXTURE SENTINEL - never read or rewritten') }
    . (Join-Path $repo 'public/guard/Update-GuardStatus.ps1') -SourceFolder $stage
    $context=[pscustomobject]@{Folder=$installed;Viewer=0}
    Set-Item Function:Get-GuardStatusUpdateFolder ({ $context.Folder }.GetNewClosure())
    Set-Item Function:Install-GuardStatusViewerSource ({ param($Folder) $context.Viewer++ }.GetNewClosure())
    function Stop-ScheduledTask { throw 'Updater must not stop any controller' }
    function Start-ScheduledTask { throw 'Updater must not start any controller' }
    $executor=[IO.File]::Open((Join-Path $installed 'executor.lock'),'OpenOrCreate','ReadWrite','None')
    try { Update-TradebookGuardStatus } finally { $executor.Dispose() }
    CheckUpdate ($context.Viewer -eq 1) 'Update is compatible with an independently running executor and only starts the viewer'
    foreach ($name in @('rules.json','state.json','state.json.initialized','feed.xml')) {
        CheckUpdate (([IO.File]::ReadAllText((Join-Path $installed $name))) -ceq 'PRIVATE FIXTURE SENTINEL - never read or rewritten') ('Private source is untouched: '+$name)
    }
    $source=Join-Path $fixture 'new.ps1'; $destination=Join-Path $fixture 'old.ps1'; $backup=Join-Path $fixture 'old-backup.ps1'
    [IO.File]::WriteAllText($source,'new verified source'); [IO.File]::WriteAllText($destination,'original source')
    $digest=(Get-FileHash $source -Algorithm SHA256).Hash.ToLowerInvariant()
    $failed=$false; try { Set-GuardSourceFile $source $destination ('0'*64) $backup } catch { $failed=$true }
    CheckUpdate ($failed -and [IO.File]::ReadAllText($destination) -ceq 'original source') 'Digest failure cannot truncate the working destination'
    CheckUpdate (@(Get-ChildItem -LiteralPath $fixture -Filter '*.tmp').Count -eq 0) 'Failed staging cleans its temporary sibling'
    Set-GuardSourceFile $source $destination $digest $backup
    CheckUpdate ([IO.File]::ReadAllText($destination) -ceq 'new verified source' -and [IO.File]::ReadAllText($backup) -ceq 'original source') 'Atomic replacement retains the original source backup'
    $stamp=(Get-Item $destination).LastWriteTimeUtc
    Set-GuardSourceFile $source $destination $digest $backup
    CheckUpdate ((Get-Item $destination).LastWriteTimeUtc -eq $stamp) 'Identical sources are never rewritten'
    [IO.File]::WriteAllText((Join-Path $stage 'GuardStatus.psm1'),'corrupted staging')
    $failed=$false; try { Update-TradebookGuardStatus } catch { $failed=$true }
    CheckUpdate ($failed -and $context.Viewer -eq 1) 'Incomplete staging fails before touching installed source or tasks'
    Write-Host ('PASS: '+$script:updatePassed+' source-update checks. No controller/task was started or stopped.')
} finally { Remove-Item -LiteralPath $fixture -Recurse -Force }
