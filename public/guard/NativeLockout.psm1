Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'GuardPolicy.psm1') -ErrorAction Stop

function Initialize-GuardAutomation {
    Add-Type -AssemblyName UIAutomationClient
    Add-Type -AssemblyName UIAutomationTypes
}
function Find-GuardControl($Root, [string]$Id) {
    $c = [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::AutomationIdProperty, $Id)
    $items = $Root.FindAll([Windows.Automation.TreeScope]::Descendants, $c)
    if ($items.Count -ne 1) { throw "Expected one '$Id' control; found $($items.Count)." }
    return $items[0]
}
function Test-GuardControl($Element) { return $Element.Current.IsEnabled -and -not $Element.Current.IsOffscreen }
function Wait-GuardControl($Root, [string]$Id) {
    for ($i = 0; $i -lt 30; $i++) {
        try { $e = Find-GuardControl $Root $Id; if (Test-GuardControl $e) { return $e } } catch { }
        Start-Sleep -Milliseconds 100
    }
    throw "Control '$Id' did not become available."
}
function Get-GuardTexts($Root) {
    $c = [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ControlTypeProperty, [Windows.Automation.ControlType]::Text)
    foreach ($e in $Root.FindAll([Windows.Automation.TreeScope]::Descendants, $c)) {
        if (-not $e.Current.IsOffscreen -and $e.Current.Name) { ([string]$e.Current.Name).Trim() }
    }
}
function Assert-GuardAccount($Wizard, [string]$Account) {
    $pattern = '^' + [regex]::Escape($Account) + '(?:\s*:.*)?$'
    if (@((Get-GuardTexts $Wizard) | Where-Object { $_ -cmatch $pattern }).Count -ne 1) {
        throw 'The native dialog does not uniquely confirm the intended account.'
    }
}
function Press-GuardPreparation($Root, [string]$Id) {
    if ($Id -notin @('LockoutButton', 'LockoutWizardLockAccountButton', 'LockoutWizardNoGoBackButton', 'LockoutWizardCancelButton')) {
        throw 'That control is not a permitted preparation/cancellation action.'
    }
    $button = Find-GuardControl $Root $Id
    if (-not (Test-GuardControl $button)) { throw "Button '$Id' is unavailable." }
    $button.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
}
function Get-GuardCenter([int]$ProcessId) {
    $process = Get-Process -Id $ProcessId -ErrorAction Stop
    if ($process.ProcessName -cne 'NinjaTrader') { throw 'The feed process is not NinjaTrader.' }
    $c = [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ProcessIdProperty, $ProcessId)
    $centers = @([Windows.Automation.AutomationElement]::RootElement.FindAll([Windows.Automation.TreeScope]::Children, $c) |
        Where-Object { $_.Current.ClassName -eq 'ControlCenter' })
    if ($centers.Count -ne 1) { throw 'Exactly one matching Control Center is required.' }
    $center = $centers[0]
    $window = $center.GetCurrentPattern([Windows.Automation.WindowPattern]::Pattern)
    if ($center.Current.IsOffscreen -or $window.Current.WindowVisualState -eq [Windows.Automation.WindowVisualState]::Minimized) {
        $window.SetWindowVisualState([Windows.Automation.WindowVisualState]::Normal)
    }
    $tab = Find-GuardControl $center 'AccountsGridTabItem'
    $tab.GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select()
    return $center
}
function Get-GuardNativeRow($Center, [string]$Account) {
    $grid = Find-GuardControl $Center 'AccountsGrid'
    $condition = [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty, $Account)
    $scroll = $null
    foreach ($e in @($grid) + @($grid.FindAll([Windows.Automation.TreeScope]::Descendants, [Windows.Automation.Condition]::TrueCondition))) {
        $p = $null
        if ($e.TryGetCurrentPattern([Windows.Automation.ScrollPattern]::Pattern, [ref]$p) -and $p.Current.VerticallyScrollable) { $scroll = $p; break }
    }
    for ($page = 0; $page -lt 100; $page++) {
        $rows = @($grid.FindAll([Windows.Automation.TreeScope]::Descendants, $condition) |
            Where-Object { $_.Current.AutomationId -match '^RecordRow[0-9]+_Display name$' })
        if ($rows.Count -gt 1) { throw 'Duplicate native account names; no lock request sent.' }
        if ($rows.Count -eq 1 -and -not $rows[0].Current.IsOffscreen) {
            $prefix = $rows[0].Current.AutomationId -replace 'Display name$', ''
            return [pscustomobject]@{ Grid = $grid; Prefix = $prefix }
        }
        if ($null -eq $scroll) { break }
        if ($page -eq 0) { $scroll.SetScrollPercent([Windows.Automation.ScrollPattern]::NoScroll, 0) }
        else {
            if ($scroll.Current.VerticalScrollPercent -ge 100) { break }
            $scroll.Scroll([Windows.Automation.ScrollAmount]::NoAmount, [Windows.Automation.ScrollAmount]::LargeIncrement)
        }
        Start-Sleep -Milliseconds 50
    }
    throw 'The intended account row could not be located. No fallback account is used.'
}
function Read-GuardNativeStatus($Center, [string]$Account) {
    $row = Get-GuardNativeRow $Center $Account
    $until = ([string](Find-GuardControl $row.Grid ($row.Prefix + 'Locked until')).Current.Name).Trim()
    $cell = Find-GuardControl $row.Grid ($row.Prefix + 'Lockout')
    $button = Find-GuardControl $cell 'LockoutButton'
    if ((Find-GuardControl $row.Grid ($row.Prefix + 'Display name')).Current.Name -cne $Account) { throw 'The account grid changed during native readback.' }
    [pscustomobject]@{ Until = $until; Enabled = $button.Current.IsEnabled; Cell = $cell }
}
function Test-GuardNativeExpiry([string]$Text, [datetime]$ExpectedUtc, [datetime]$UtcNow) {
    if (-not $Text -or $UtcNow -ge $ExpectedUtc) { return $false }
    $local = [TimeZoneInfo]::ConvertTimeFromUtc($ExpectedUtc.ToUniversalTime(), [TimeZoneInfo]::FindSystemTimeZoneById('Central Standard Time'))
    $parsed = [datetime]::MinValue
    if (-not [datetime]::TryParse($Text, [Globalization.CultureInfo]::GetCultureInfo('en-US'), [Globalization.DateTimeStyles]::None, [ref]$parsed)) { return $false }
    # Clock-only UI text cannot prove a date. It is reported separately, never invented.
    if ($Text -notmatch '\d[/-]\d' -or $parsed.Date -ne $local.Date) { return $false }
    return $parsed.Hour -eq $local.Hour -and $parsed.Minute -eq $local.Minute
}
function Invoke-GuardNativeEod($Entry, [int]$ProcessId, [scriptblock]$Validate, [scriptblock]$SaveIntent) {
    $wizard = $null
    $account = [string]$Entry.Account
    $center = Get-GuardCenter $ProcessId
    $status = Read-GuardNativeStatus $center $account
    if ($Entry.Status -eq 'Intent') {
        if (-not $status.Enabled -and (Test-GuardNativeExpiry $status.Until ([datetime]$Entry.ExpectedUtc) ([datetime]::UtcNow))) {
            return [pscustomobject]@{ Status = 'Confirmed'; Detail = $status.Until }
        }
        throw 'A prior final confirmation may have been sent. Verify-only recovery; no second confirmation will be attempted.'
    }
    if ($status.Until -or -not $status.Enabled) { throw 'Account already locked or native lock unavailable. Its duration is not assumed to be end-of-day.' }
    $condition = [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::AutomationIdProperty, 'LockoutWizardWindow')
    if ($center.FindAll([Windows.Automation.TreeScope]::Descendants, $condition).Count) { throw 'An existing lockout dialog needs attention. It was left untouched.' }
    try {
        Press-GuardPreparation $status.Cell 'LockoutButton'
        $wizard = Wait-GuardControl $center 'LockoutWizardWindow'
        Assert-GuardAccount $wizard $account
        $combo = Wait-GuardControl $wizard 'LockoutWizardOptionCombo'
        $expand = $combo.GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern)
        $expand.Expand()
        $selected = $null; $label = ''
        for ($i = 0; $i -lt 30; $i++) {
            $options = @()
            $list = [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ControlTypeProperty, [Windows.Automation.ControlType]::ListItem)
            foreach ($item in $combo.FindAll([Windows.Automation.TreeScope]::Descendants, $list)) {
                $labels = @([string]$item.Current.Name) + @(Get-GuardTexts $item)
                $eod = @($labels | ForEach-Object { ($_ -replace '\s+', ' ').Trim() } | Where-Object {
                    $_ -match '(?i)^End of trading day\s*\((?:0?[1-9]|1[0-2]):[0-5][0-9]\s*[AP]M\)$'
                } | Sort-Object -Unique)
                if ($eod.Count -eq 1) { $options += [pscustomobject]@{ Item = $item; Label = $eod[0] } }
            }
            if ($options.Count -gt 1) { throw 'Ambiguous native end-of-day option.' }
            if ($options.Count -eq 1) { $selected = $options[0].Item; $label = $options[0].Label; break }
            Start-Sleep -Milliseconds 100
        }
        if ($null -eq $selected) { throw 'Native end-of-day option is missing or changed.' }
        $deadline = Get-NativeEodDeadline $label $Entry.Session
        if (($deadline - [datetime]::UtcNow).TotalSeconds -le 30) { return [pscustomobject]@{ Status = 'Ended'; Detail = 'Native expiry is past or too close. No next-session lock was requested.' } }
        $selection = $selected.GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern)
        $selection.Select()
        if (-not $selection.Current.IsSelected) { throw 'Native end-of-day selection was not accepted.' }
        $expand.Collapse()
        Assert-GuardAccount $wizard $account
        Press-GuardPreparation $wizard 'LockoutWizardLockAccountButton'
        $yes = Wait-GuardControl $wizard 'LockoutWizardYesLockButton'
        Assert-GuardAccount $wizard $account
        $texts = @(Get-GuardTexts $wizard)
        if (@($texts | Where-Object { $_ -ceq ($account + ' :  ' + $label) -or $_ -match ('^' + [regex]::Escape($account) + '\s*:\s*' + [regex]::Escape($label) + '$') }).Count -ne 1) {
            throw 'The final confirmation did not preserve the intended native option.'
        }
        if ($yes.Current.Name -cne 'Yes, Lock Account' -or -not (Test-GuardControl $yes)) { throw 'Unexpected final native button.' }
        & $Validate
        if (($deadline - [datetime]::UtcNow).TotalSeconds -le 30) { return [pscustomobject]@{ Status = 'Ended'; Detail = 'The session ended during preparation. No request sent.' } }
        # Persist before the only final invocation. Any later failure is verify-only forever for this intent.
        & $SaveIntent $deadline $label
        & $Validate
        Assert-GuardAccount $wizard $account
        $texts = @(Get-GuardTexts $wizard)
        if (@($texts | Where-Object { $_ -match ('^' + [regex]::Escape($account) + '\s*:\s*' + [regex]::Escape($label) + '$') }).Count -ne 1 -or
            -not (Test-GuardControl $yes) -or ($deadline - [datetime]::UtcNow).TotalSeconds -le 30) { throw 'The final native context changed after saving intent. Verify-only recovery is required.' }
        $yes.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
        for ($i = 0; $i -lt 30; $i++) {
            Start-Sleep -Milliseconds 100
            try {
                $after = Read-GuardNativeStatus $center $account
                if (-not $after.Enabled -and (Test-GuardNativeExpiry $after.Until $deadline ([datetime]::UtcNow))) {
                    return [pscustomobject]@{ Status = 'Confirmed'; Detail = $after.Until }
                }
                if (-not $after.Enabled -and $after.Until) {
                    return [pscustomobject]@{ Status = 'ActiveUnverifiedExpiry'; Detail = 'Native lock is active: ' + $after.Until + '. Its full expiry date is not confirmed. No second request will be sent.' }
                }
            } catch { }
        }
        throw 'Final confirmation was attempted once; native readback is inconclusive. Check NinjaTrader. No automatic second confirmation.'
    } finally {
        if ($null -ne $wizard) {
            try {
                Assert-GuardAccount $wizard $account
                $back = Find-GuardControl $wizard 'LockoutWizardNoGoBackButton'
                if (Test-GuardControl $back) { Press-GuardPreparation $wizard 'LockoutWizardNoGoBackButton' }
                $cancel = Find-GuardControl $wizard 'LockoutWizardCancelButton'
                if (Test-GuardControl $cancel) { Press-GuardPreparation $wizard 'LockoutWizardCancelButton' }
            } catch { }
        }
    }
}

Export-ModuleMember -Function Initialize-GuardAutomation, Invoke-GuardNativeEod, Test-GuardNativeExpiry
