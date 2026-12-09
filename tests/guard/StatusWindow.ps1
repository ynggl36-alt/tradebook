# Actual WinForms rendering/lifecycle checks; no native account actions or tasks.
$ErrorActionPreference='Stop'
$repo=Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
function Invoke-StatusWindowFixture {
    . (Join-Path $repo 'public/guard/TradebookGuardStatus.ps1')
    $ui=New-GuardStatusWindow
    $temp=Join-Path ([IO.Path]::GetTempPath()) ('guard-view-'+[guid]::NewGuid().ToString('N')+'.json')
    try {
        $now=[datetime]::UtcNow
        $s=NewStatusFixture $now
        Write-GuardAtomic $temp ($s | ConvertTo-Json -Depth 10)
        $refresh=New-GuardStatusRefresh $ui $temp
        # This invokes the same dynamic-module callback as the real timer.
        & $refresh
        CheckStatus ($ui.Head.Text.Contains('1 of 2') -and $ui.Grid.Rows.Count -eq 2) 'Actual refresh resolves script-local renderer and shows partial readiness'
        CheckStatus ($ui.Grid.Rows[1].Cells['Loss'].Value -ceq 'Waiting for session P&L') 'Actual grid exposes missing account readiness'
        $before=(Get-FileHash $temp -Algorithm SHA256).Hash
        $ui.Form.Show(); [Windows.Forms.Application]::DoEvents()
        $ui.Form.Close(); [Windows.Forms.Application]::DoEvents()
        CheckStatus (-not $ui.Form.IsDisposed -and -not $ui.Form.Visible) 'Window X hides the display instead of exiting'
        CheckStatus ((Get-FileHash $temp -Algorithm SHA256).Hash -ceq $before) 'Viewing and hiding do not mutate source status'
        $ui.Form.Show(); [Windows.Forms.Application]::DoEvents()
        $s.Accounts[1].PnlReady=$true
        Write-GuardAtomic $temp ($s | ConvertTo-Json -Depth 10); & $refresh
        CheckStatus ($ui.View.Severity -ceq 'Good') 'Actual renderer recovers from partial readiness'
        $ui.Form.Text='Tradebook Guard - SYNTHETIC UI CHECK'
        $output=Join-Path $repo 'test-results'
        $null=New-Item -ItemType Directory -Path $output -Force
        $bitmap=[Drawing.Bitmap]::new($ui.Form.Width,$ui.Form.Height)
        try { $ui.Form.DrawToBitmap($bitmap,[Drawing.Rectangle]::new(0,0,$bitmap.Width,$bitmap.Height)); $bitmap.Save((Join-Path $output 'guard-status-preview.png')) }
        finally { $bitmap.Dispose() }
        $s.UpdatedUtc=[datetime]::UtcNow.AddSeconds(-20).ToString('o')
        Write-GuardAtomic $temp ($s | ConvertTo-Json -Depth 10); & $refresh
        CheckStatus ($ui.View.Severity -ceq 'Error' -and $ui.Grid.Rows.Count -eq 0) 'Stale data clears actual grid readiness'
        $ui.Exiting=$true; $ui.Form.Close()
        CheckStatus $ui.Form.IsDisposed 'Explicit display exit disposes its window'
    } finally {
        $ui.Timer.Dispose(); $ui.Tray.Dispose(); $ui.Form.Dispose()
        Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue
    }
}
Invoke-StatusWindowFixture
