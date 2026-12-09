[CmdletBinding()]
param([Parameter(Mandatory)][string]$OutputFolder)
$ErrorActionPreference = 'Stop'
if ($env:OS -ne 'Windows_NT' -or $PSVersionTable.PSEdition -ne 'Desktop' -or -not [Environment]::Is64BitProcess) {
    throw 'Use 64-bit Windows PowerShell 5.1 to build the launcher.'
}
$folder = (Resolve-Path -LiteralPath $OutputFolder).Path
$binary = Join-Path $folder 'TradebookGuardDesktop.exe'
if (Test-Path -LiteralPath $binary) { throw 'Build in an empty staging directory.' }
$sma = [System.Management.Automation.PowerShell].Assembly.Location
Add-Type -TypeDefinition (Get-Content -LiteralPath (Join-Path $PSScriptRoot 'GuardDesktop.cs') -Raw) `
    -ReferencedAssemblies @('System.dll','System.Core.dll',$sma) -OutputType WindowsApplication -OutputAssembly $binary
$probe = Start-Process -FilePath $binary -ArgumentList '--probe' -PassThru
if (-not $probe.WaitForExit(15000)) { $probe.Kill(); throw 'The launcher probe timed out.' }
if ($probe.ExitCode -ne 0) { throw ('The launcher could not open its Windows PowerShell runspace (exit '+$probe.ExitCode+').') }
Get-Item -LiteralPath $binary
