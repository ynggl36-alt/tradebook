[CmdletBinding()]
param()
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module (Join-Path $PSScriptRoot 'GuardStatus.psm1') -Force

function New-GuardStatusWindow {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    [Windows.Forms.Application]::EnableVisualStyles()
    $ui=[pscustomobject]@{ Form=[Windows.Forms.Form]::new(); Head=[Windows.Forms.Label]::new()
        Summary=[Windows.Forms.Label]::new(); Rules=[Windows.Forms.Label]::new(); Age=[Windows.Forms.Label]::new()
        Grid=[Windows.Forms.DataGridView]::new(); Detail=[Windows.Forms.TextBox]::new(); Recent=[Windows.Forms.TextBox]::new()
        Tray=[Windows.Forms.NotifyIcon]::new(); Timer=[Windows.Forms.Timer]::new(); Exiting=$false
        View=$null; LastAlert=''; LastAlertUtc=[datetime]::MinValue; LastRows=''; ForceExit=$false }
    $form=$ui.Form
    $form.Text='Tradebook Guard - status'; $form.StartPosition='CenterScreen'
    $form.ClientSize=[Drawing.Size]::new(1040,610); $form.MinimumSize=[Drawing.Size]::new(820,530)
    $form.BackColor=[Drawing.ColorTranslator]::FromHtml('#101C20'); $form.ForeColor=[Drawing.Color]::WhiteSmoke
    $form.Font=[Drawing.Font]::new('Segoe UI',10)
    $layout=[Windows.Forms.TableLayoutPanel]::new(); $layout.Dock='Fill'; $layout.Padding=[Windows.Forms.Padding]::new(18)
    $layout.ColumnCount=1; $layout.RowCount=8
    foreach ($height in @(38,52,38,24)) { $null=$layout.RowStyles.Add([Windows.Forms.RowStyle]::new([Windows.Forms.SizeType]::Absolute,$height)) }
    $null=$layout.RowStyles.Add([Windows.Forms.RowStyle]::new([Windows.Forms.SizeType]::Percent,100))
    foreach ($height in @(64,88,25)) { $null=$layout.RowStyles.Add([Windows.Forms.RowStyle]::new([Windows.Forms.SizeType]::Absolute,$height)) }
    $form.Controls.Add($layout)
    $ui.Head.Font=[Drawing.Font]::new('Segoe UI',18,[Drawing.FontStyle]::Bold)
    foreach ($label in @($ui.Head,$ui.Summary,$ui.Rules,$ui.Age)) { $label.Dock='Fill'; $label.AutoEllipsis=$true }
    $ui.Age.ForeColor=[Drawing.Color]::Silver
    $layout.Controls.Add($ui.Head,0,0); $layout.Controls.Add($ui.Summary,0,1)
    $layout.Controls.Add($ui.Rules,0,2); $layout.Controls.Add($ui.Age,0,3)
    $grid=$ui.Grid; $grid.Dock='Fill'; $grid.ReadOnly=$true; $grid.AllowUserToAddRows=$false; $grid.AllowUserToDeleteRows=$false
    $grid.AllowUserToResizeRows=$false; $grid.RowHeadersVisible=$false; $grid.MultiSelect=$false
    $grid.SelectionMode='FullRowSelect'; $grid.AutoSizeColumnsMode='Fill'; $grid.BackgroundColor=$form.BackColor
    $grid.BorderStyle='None'; $grid.EnableHeadersVisualStyles=$false; $grid.RowTemplate.Height=34
    $grid.ColumnHeadersDefaultCellStyle.BackColor=[Drawing.ColorTranslator]::FromHtml('#24383D')
    $grid.ColumnHeadersDefaultCellStyle.ForeColor=[Drawing.Color]::WhiteSmoke
    $grid.DefaultCellStyle.BackColor=[Drawing.ColorTranslator]::FromHtml('#182A2F')
    $grid.DefaultCellStyle.ForeColor=[Drawing.Color]::WhiteSmoke
    $grid.DefaultCellStyle.SelectionBackColor=[Drawing.ColorTranslator]::FromHtml('#31534F')
    $grid.DefaultCellStyle.SelectionForeColor=[Drawing.Color]::White
    foreach ($spec in @(@('Account','Account',135),@('Net','Reported net P&L',105),@('Remaining','Room to loss trigger',115),@('Loss','Loss protection',125),@('Lock','Native lock readback',190))) {
        $column=[Windows.Forms.DataGridViewTextBoxColumn]::new(); $column.Name=$spec[0]; $column.HeaderText=$spec[1]
        $column.FillWeight=$spec[2]; $column.SortMode='NotSortable'; $null=$grid.Columns.Add($column)
    }
    $layout.Controls.Add($grid,0,4)
    foreach ($box in @($ui.Detail,$ui.Recent)) {
        $box.Multiline=$true; $box.ReadOnly=$true; $box.Dock='Fill'; $box.ScrollBars='Vertical'; $box.BorderStyle='FixedSingle'
        $box.BackColor=[Drawing.ColorTranslator]::FromHtml('#182A2F'); $box.ForeColor=[Drawing.Color]::WhiteSmoke
    }
    $layout.Controls.Add($ui.Detail,0,5); $layout.Controls.Add($ui.Recent,0,6)
    $footer=[Windows.Forms.Label]::new(); $footer.Dock='Fill'; $footer.ForeColor=[Drawing.Color]::Silver
    $footer.Text='Closing this window hides it to the tray. Enforcement runs in its own process.'
    $layout.Controls.Add($footer,0,7)
    $ui.Tray.Icon=[Drawing.SystemIcons]::Warning; $ui.Tray.Text='Tradebook Guard: checking status'
    $menu=[Windows.Forms.ContextMenuStrip]::new()
    $open=$menu.Items.Add('Open status'); $exit=$menu.Items.Add('Exit status display only')
    $ui.Tray.ContextMenuStrip=$menu
    $show={ $ui.Form.Show(); $ui.Form.WindowState='Normal'; $ui.Form.Activate() }.GetNewClosure()
    $open.add_Click($show); $ui.Tray.add_DoubleClick($show)
    $exit.add_Click({ $ui.Exiting=$true; $ui.Form.Close() }.GetNewClosure())
    $form.add_FormClosing({ param($sender,$eventArgs)
        if (-not $ui.Exiting -and $eventArgs.CloseReason -eq [Windows.Forms.CloseReason]::UserClosing) {
            $eventArgs.Cancel=$true; $ui.Form.Hide()
        }
    }.GetNewClosure())
    $grid.add_SelectionChanged({
        if ($ui.Grid.SelectedRows.Count -and $null -ne $ui.Grid.SelectedRows[0].Tag) { $ui.Detail.Text=[string]$ui.Grid.SelectedRows[0].Tag }
    }.GetNewClosure())
    return $ui
}

function Set-GuardStatusWindow($Ui,$View) {
    $Ui.View=$View
    $Ui.Head.Text=$View.Headline; $Ui.Summary.Text=$View.Summary; $Ui.Rules.Text=$View.Rules; $Ui.Age.Text=$View.Age
    $color=switch ($View.Severity) {
        Good { [Drawing.ColorTranslator]::FromHtml('#78C7AF') }
        Warning { [Drawing.ColorTranslator]::FromHtml('#F0C779') }
        default { [Drawing.ColorTranslator]::FromHtml('#F29393') }
    }
    $Ui.Head.ForeColor=$color
    $Ui.Tray.Icon=switch ($View.Severity) { Good { [Drawing.SystemIcons]::Information } Warning { [Drawing.SystemIcons]::Warning } default { [Drawing.SystemIcons]::Error } }
    $tip='Tradebook Guard: '+$View.Headline
    $Ui.Tray.Text=$tip.Substring(0,[math]::Min(63,$tip.Length))
    $signature=$View.Accounts | ConvertTo-Json -Depth 4 -Compress
    if ($signature -cne $Ui.LastRows) {
        $selected=''
        if ($Ui.Grid.SelectedRows.Count) { $selected=[string]$Ui.Grid.SelectedRows[0].Cells['Account'].Value }
        $Ui.Grid.Rows.Clear(); $Ui.Detail.Clear()
        foreach ($account in $View.Accounts) {
            $index=$Ui.Grid.Rows.Add([object[]]@($account.Account,$account.Net,$account.Remaining,$account.Loss,$account.Lock))
            $row=$Ui.Grid.Rows[$index]; $row.Tag=$account.Detail
            $row.Cells['Loss'].Style.ForeColor=if ($account.Ready) { [Drawing.Color]::LightGreen } else { [Drawing.Color]::Khaki }
            if ($account.Attention) { $row.Cells['Lock'].Style.ForeColor=[Drawing.Color]::LightCoral }
            if ($account.Account -ceq $selected) { $row.Selected=$true }
        }
        if ($Ui.Grid.SelectedRows.Count) { $Ui.Detail.Text=[string]$Ui.Grid.SelectedRows[0].Tag }
        $Ui.LastRows=$signature
    }
    $Ui.Recent.Text=if ($View.Recent.Count) { 'Guard action records (readback may be unconfirmed):'+[Environment]::NewLine+($View.Recent -join [Environment]::NewLine) }
        elseif ($View.Fresh) { 'No saved guard action records are included in this report.' }
        else { 'Action history is unavailable. Previous native locks may still exist.' }
}

function New-GuardStatusRefresh($Ui,[string]$Path) {
    $readStatus=(Get-Command Read-GuardStatusSnapshot).ScriptBlock
    $makeView=(Get-Command Get-GuardStatusView).ScriptBlock
    $render=(Get-Command Set-GuardStatusWindow).ScriptBlock
    return {
        try {
            $snapshot=& $readStatus $Path
            $view=& $makeView $snapshot ([datetime]::UtcNow)
        } catch { $view=& $makeView $null ([datetime]::UtcNow) ('No readable status snapshot. Check the controller update. '+$_.Exception.Message) }
        & $render $Ui $view
        if ($view.Severity -cne 'Error') { $Ui.LastAlert='' }
        $alert=$view.Severity+'|'+$view.Headline+'|'+$view.Summary
        if ($view.Severity -ceq 'Error' -and $alert -cne $Ui.LastAlert -and ([datetime]::UtcNow-$Ui.LastAlertUtc).TotalSeconds -ge 30) {
            $Ui.Tray.ShowBalloonTip(6000,'Tradebook Guard needs attention',$view.Summary,[Windows.Forms.ToolTipIcon]::Warning)
            $Ui.LastAlert=$alert; $Ui.LastAlertUtc=[datetime]::UtcNow
        }
    }.GetNewClosure()
}

function Start-GuardStatusViewer {
    if ($env:OS -ne 'Windows_NT' -or [Threading.Thread]::CurrentThread.ApartmentState -ne [Threading.ApartmentState]::STA) {
        throw 'Run the status window with Windows PowerShell -STA.'
    }
    $folder=Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'TradebookGuard'
    $path=Join-Path $folder 'status.json'
    # A viewer lease is distinct from the executor lease. It cannot stop the guard.
    $viewerLeasePath=Join-Path $folder ('viewer-session-'+[Diagnostics.Process]::GetCurrentProcess().SessionId+'.lock')
    try { $lease=[IO.FileStream]::new($viewerLeasePath,[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None) }
    catch [IO.IOException] {
        if (($_.Exception.HResult -band 0xFFFF) -eq 32) { Write-Host 'The status display is already running in this desktop session.'; return }
        throw
    }
    $ui=$null
    try {
        $ui=New-GuardStatusWindow
        $refresh=New-GuardStatusRefresh $ui $path
        $ui.Timer.Interval=1000; $ui.Timer.add_Tick($refresh)
        $ui.Tray.Visible=$true
        & $refresh
        $ui.Timer.Start()
        [Windows.Forms.Application]::Run($ui.Form)
    } finally {
        if ($null -ne $ui) { $ui.Timer.Stop(); $ui.Timer.Dispose(); $ui.Tray.Visible=$false; $ui.Tray.Dispose(); $ui.Form.Dispose() }
        $lease.Dispose()
    }
}

if ($MyInvocation.InvocationName -ne '.') { Start-GuardStatusViewer }
