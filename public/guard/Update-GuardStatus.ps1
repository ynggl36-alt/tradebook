[CmdletBinding()]
param([string]$SourceFolder=$PSScriptRoot)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'

function Install-GuardStatusViewerSource([string]$Folder) { & (Join-Path $Folder 'Install-GuardStatus.ps1') -StartNow }
function Get-GuardStatusUpdateFolder { Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'TradebookGuard' }
function Set-GuardSourceFile([string]$Source,[string]$Destination,[string]$Expected,[string]$Backup) {
    if ((Test-Path -LiteralPath $Destination) -and (Get-FileHash -LiteralPath $Destination -Algorithm SHA256).Hash.ToLowerInvariant() -ceq $Expected) { return }
    $temporary=$Destination+'.'+[guid]::NewGuid().ToString('N')+'.tmp'
    try {
        $bytes=[IO.File]::ReadAllBytes($Source)
        $stream=[IO.FileStream]::new($temporary,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
        try { $stream.Write($bytes,0,$bytes.Length); $stream.Flush($true) } finally { $stream.Dispose() }
        if ((Get-FileHash -LiteralPath $temporary -Algorithm SHA256).Hash.ToLowerInvariant() -cne $Expected) { throw 'Source changed during staging.' }
        if ([IO.File]::Exists($Destination)) { [IO.File]::Replace($temporary,$Destination,$Backup) }
        else { [IO.File]::Move($temporary,$Destination) }
    } finally { if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Force } }
}
function Update-TradebookGuardStatus {
    $source=(Resolve-Path -LiteralPath $SourceFolder).Path
    $folder=(Resolve-Path -LiteralPath (Get-GuardStatusUpdateFolder)).Path
    if ($source -ieq $folder) { throw 'Run the downloaded staging copy, not the installed copy.' }
    $updateLease=[IO.FileStream]::new((Join-Path $folder 'update.lock'),[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
    try {
        $names=@('TradebookGuard.ps1','GuardPolicy.psm1','NativeLockout.psm1','Install-GuardStartup.ps1',
            'GuardStatus.psm1','TradebookGuardStatus.ps1','Install-GuardStatus.ps1','Update-GuardStatus.ps1')
        $manifestPath=Join-Path $source 'status-release.json'
        $manifest=Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
        if ($manifest.Schema -ne 1 -or @($manifest.Files.PSObject.Properties).Count -ne $names.Count) { throw 'Unrecognized source manifest.' }
        foreach ($name in $names) {
            $expected=[string]$manifest.Files.$name
            if ($expected -cnotmatch '^[a-f0-9]{64}$' -or (Get-FileHash -LiteralPath (Join-Path $source $name) -Algorithm SHA256).Hash.ToLowerInvariant() -cne $expected) {
                throw ('Staged source verification failed: '+$name)
            }
        }
        # Load prerequisites only after verifying the staged source. No controller
        # is invoked or stopped, and no private configuration/state is read.
        . (Join-Path $source 'Install-GuardStartup.ps1')
        $null=Get-GuardStartupIdentity
        foreach ($name in @('GuardPolicy.psm1','NativeLockout.psm1')) {
            if ((Get-FileHash -LiteralPath (Join-Path $folder $name) -Algorithm SHA256).Hash.ToLowerInvariant() -cne [string]$manifest.Files.$name) {
                throw ('Installed enforcement helper differs: '+$name+'. No files changed.')
            }
        }
        $oldHash=(Get-FileHash -LiteralPath (Join-Path $folder 'TradebookGuard.ps1') -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($oldHash -cnotin @('06671b700d9608f174a4baed09218ef2f058987e8fb22144342ebee1ad7f2228',[string]$manifest.Files.'TradebookGuard.ps1')) {
            throw 'Installed controller differs from the supported source versions. No files changed.'
        }
        $backup=Join-Path $folder ('source-backups\status-'+[datetime]::UtcNow.ToString('yyyyMMdd-HHmmss')+'-'+[guid]::NewGuid().ToString('N'))
        $null=New-Item -ItemType Directory -Path $backup -Force
        # Dependencies first, controller last. Byte-identical enforcement helpers
        # are skipped. Each individual replacement is atomic and hash-checked.
        foreach ($name in @($names | Where-Object { $_ -cnotin @('TradebookGuard.ps1','GuardPolicy.psm1','NativeLockout.psm1') })) {
            Set-GuardSourceFile (Join-Path $source $name) (Join-Path $folder $name) ([string]$manifest.Files.$name) (Join-Path $backup $name)
        }
        $manifestHash=(Get-FileHash -LiteralPath $manifestPath -Algorithm SHA256).Hash.ToLowerInvariant()
        Set-GuardSourceFile $manifestPath (Join-Path $folder 'status-release.json') $manifestHash (Join-Path $backup 'status-release.json')
        $latestHash=(Get-FileHash -LiteralPath (Join-Path $folder 'TradebookGuard.ps1') -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($latestHash -cne $oldHash) { throw 'Controller source changed during preparation. Its final replacement was not performed.' }
        Set-GuardSourceFile (Join-Path $source 'TradebookGuard.ps1') (Join-Path $folder 'TradebookGuard.ps1') ([string]$manifest.Files.'TradebookGuard.ps1') (Join-Path $backup 'TradebookGuard.ps1')
        try { Install-GuardStatusViewerSource $folder }
        catch { throw ('Source is installed, but viewer setup/start failed. The controller was left running independently. Launch the viewer using Windows PowerShell -STA -File in the guard folder. '+$_.Exception.Message) }
        Write-Host 'Status source installed. The currently running controller was not stopped or changed in memory.'
        Write-Host 'While flat, sign out of Windows and back in, or restart the PC. An existing managed controller task loads its existing mode at sign-in.'
        Write-Host 'A manually started controller must be relaunched using its original mode. This update does not create or enable a controller task.'
        Write-Host 'Until the upgraded controller reports, the window may say status unavailable. Existing native locks and private rules/state were not edited.'
    } finally { $updateLease.Dispose() }
}
if ($MyInvocation.InvocationName -ne '.') { Update-TradebookGuardStatus }
