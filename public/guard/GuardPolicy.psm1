Set-StrictMode -Version Latest

function Get-GuardMoment([datetime]$UtcNow) {
    $zone = [TimeZoneInfo]::FindSystemTimeZoneById('Central Standard Time')
    $local = [TimeZoneInfo]::ConvertTimeFromUtc($UtcNow.ToUniversalTime(), $zone)
    $day = $local.Date
    if ($local.Hour -ge 17) { $day = $day.AddDays(1) }
    $start = [DateTime]::SpecifyKind($day.AddDays(-1).AddHours(17), [DateTimeKind]::Unspecified)
    [pscustomobject]@{ Day = $day.ToString('yyyy-MM-dd'); Local = $local; Zone = $zone
        StartUtc = [TimeZoneInfo]::ConvertTimeToUtc($start, $zone)
        Weekday = $day.DayOfWeek -notin @([DayOfWeek]::Saturday, [DayOfWeek]::Sunday) }
}

function Test-GuardCutoff($Moment, [string]$Cutoff) {
    $time = [TimeSpan]::ParseExact($Cutoff, 'hh\:mm', [Globalization.CultureInfo]::InvariantCulture)
    return $Moment.Weekday -and $Moment.Local.TimeOfDay -ge $time -and $Moment.Local.Hour -lt 17
}
function Test-GuardTradingDay($Feed, $Moment) {
    return $Feed.CalendarAvailable -ceq 'true' -and $Feed.CalendarDay -ceq $Moment.Day -and $Feed.FullHoliday -ceq 'false' -and $Moment.Weekday
}

function Read-GuardConfig([string]$Path) {
    $c = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
    if ([decimal]$c.DailyLossLimit -le 0 -or [decimal]$c.DailyLossLimit -gt 1000000) { throw 'Set a positive USD daily loss limit.' }
    if ([string]$c.CutoffLocal -notmatch '^(?:0[0-9]|1[0-6]):[0-5][0-9]$') { throw 'Use a Central cutoff before 17:00, formatted HH:mm.' }
    $prefixes = @($c.AccountPrefixes)
    if (-not $prefixes.Count -or @($prefixes | Where-Object { $_ -notmatch '^[A-Za-z0-9_-]{2,30}$' -or $_ -match '^(?i:Sim|Playback)' }).Count) {
        throw 'Set explicit real-account prefixes. Simulator and Playback prefixes are excluded.'
    }
    $canonical = ([decimal]$c.DailyLossLimit).ToString([Globalization.CultureInfo]::InvariantCulture) + '|' + $c.CutoffLocal + '|' + (($prefixes | Sort-Object -Unique) -join ',')
    $hash = [Security.Cryptography.SHA256]::Create()
    try { $id = ([BitConverter]::ToString($hash.ComputeHash([Text.Encoding]::UTF8.GetBytes($canonical)))).Replace('-', '').ToLowerInvariant() }
    finally { $hash.Dispose() }
    $ack = $c.PSObject.Properties['ValidatedFor']
    [pscustomobject]@{ DailyLossLimit = [decimal]$c.DailyLossLimit; CutoffLocal = [string]$c.CutoffLocal; AccountPrefixes = $prefixes; Id = $id
        ValidatedFor = $(if ($null -eq $ack) { '' } else { [string]$ack.Value }) }
}

function Set-GuardUnavailable($Result, [string]$Status, [datetime]$Now) {
    $Result.Status = $Status; $Result.State.Samples = 0; $Result.State.BelowSince = $null
    $Result.State.BelowSamples = 0; $Result.State.StableAt = $Now
    return $Result
}

function Test-GuardScope([string]$Name, $Config) {
    if ($Name -match '^(?i:Sim|Playback)') { return $false }
    foreach ($prefix in $Config.AccountPrefixes) { if ($Name.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) { return $true } }
    return $false
}

function Get-GuardAssessment($Row, $Prior, $Moment, [datetime]$UtcNow, [decimal]$Limit, [long]$Sequence, [string]$Instance) {
    $r = [double]0; $u = [double]0
    $numbers = [double]::TryParse([string]$Row.realized, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$r) -and
        [double]::TryParse([string]$Row.floating, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$u)
    $valid = $numbers -and -not [double]::IsNaN($r) -and -not [double]::IsNaN($u) -and -not [double]::IsInfinity($r) -and -not [double]::IsInfinity($u)
    $epoch = $Instance + '|' + [string]$Row.epoch + '|' + $Moment.Day
    if ($null -eq $Prior -or $Prior.Epoch -ne $epoch) {
        $Prior = [pscustomobject]@{ Epoch = $epoch; Sequence = -1L; LastR = $null; LastExecution = -1L; Revision = -1L
            StableAt = $UtcNow; Samples = 0; BelowSince = $null; BelowSamples = 0; Poisoned = $false }
    }
    $result = [pscustomobject]@{ State = $Prior; Status = 'loss data unavailable'; Net = $null; Loss = $false }
    if (-not $valid -or [string]$Row.currency -ne 'USD' -or [string]$Row.connected -ne 'true' -or
        [string]$Row.realizedKnown -ne 'true' -or [string]$Row.floatingKnown -ne 'true') { return (Set-GuardUnavailable $result $result.Status $UtcNow) }
    $result.Net = [math]::Round($r + $u, 2)
    $rAt = [datetime]::MinValue
    if (-not [datetime]::TryParse([string]$Row.realizedAtUtc, [Globalization.CultureInfo]::InvariantCulture,
        [Globalization.DateTimeStyles]::RoundtripKind, [ref]$rAt) -or $rAt.ToUniversalTime() -lt $Moment.StartUtc -or $rAt.ToUniversalTime() -gt $UtcNow.AddSeconds(2)) {
        return (Set-GuardUnavailable $result 'waiting for a native realized update in this session' $UtcNow)
    }
    if ([string]$Row.flat -ne 'true') {
        $uAt = [datetime]::MinValue
        if (-not [datetime]::TryParse([string]$Row.floatingAtUtc, [Globalization.CultureInfo]::InvariantCulture,
            [Globalization.DateTimeStyles]::RoundtripKind, [ref]$uAt) -or $uAt.ToUniversalTime() -lt $Moment.StartUtc -or
            $uAt.ToUniversalTime() -gt $UtcNow.AddSeconds(2) -or ($UtcNow - $uAt.ToUniversalTime()).TotalSeconds -gt 10) {
            return (Set-GuardUnavailable $result 'floating P&L has no fresh matching native update' $UtcNow)
        }
    }
    if ([string]$Row.flat -eq 'true' -and $u -ne 0) { return (Set-GuardUnavailable $result 'position/P&L transition' $UtcNow) }
    $revision = 0L; $executionRevision = 0L; $structural = [datetime]::MinValue
    if (-not [long]::TryParse([string]$Row.revision, [ref]$revision) -or
        -not [long]::TryParse([string]$Row.executionRevision, [ref]$executionRevision) -or
        -not [datetime]::TryParse([string]$Row.structuralAtUtc, [Globalization.CultureInfo]::InvariantCulture,
            [Globalization.DateTimeStyles]::RoundtripKind, [ref]$structural) -or $structural.ToUniversalTime() -gt $UtcNow.AddSeconds(2)) {
        return (Set-GuardUnavailable $result 'execution/position observation unavailable' $UtcNow)
    }
    if ($revision -ne $Prior.Revision) {
        $Prior.Revision = $revision; $Prior.StableAt = $UtcNow; $Prior.Samples = 0; $Prior.BelowSince = $null; $Prior.BelowSamples = 0
    }
    $structural = $structural.ToUniversalTime()
    if ([string]$Row.stableRead -ne 'true' -or ($UtcNow - $structural).TotalMilliseconds -lt 750 -or ($UtcNow - $Prior.StableAt).TotalMilliseconds -lt 750) {
        $result.Status = 'settling after an execution/position/realized change'; return $result
    }
    # A counter reset is not a new trading day or permission to forget a loss.
    if ($null -ne $Prior.LastR -and $Prior.LastR -ne 0 -and $r -eq 0) { $Prior.Poisoned = $true }
    if ($Prior.Poisoned) { $result.Status = 'native counter reset; loss monitoring unavailable for this source/session'; return $result }
    if ($Sequence -le $Prior.Sequence) { $result.Status = 'waiting for a new account sample'; return $result }
    $Prior.Sequence = $Sequence; $Prior.Samples++; $Prior.LastR = $r; $Prior.LastExecution = [long]$Row.executionRevision
    $result.Status = 'observing native P&L'
    if ($result.Net -le -$Limit) {
        if ($null -eq $Prior.BelowSince) { $Prior.BelowSince = $UtcNow }
        $Prior.BelowSamples++
        $result.Loss = $Prior.Samples -ge 2 -and $Prior.BelowSamples -ge 2 -and ($UtcNow - $Prior.BelowSince).TotalMilliseconds -ge 250
    } else { $Prior.BelowSince = $null; $Prior.BelowSamples = 0 }
    return $result
}

function Get-NativeEodDeadline([string]$Label, [string]$SessionDay) {
    $match = [regex]::Match($Label, '(?i)^End of trading day\s*\(((?:0?[1-9]|1[0-2]):[0-5][0-9]\s*[AP]M)\)$')
    if (-not $match.Success) { throw 'The native end-of-day label has no recognized expiry time.' }
    $clock = [datetime]::ParseExact(($match.Groups[1].Value -replace '\s+', ' ').ToUpperInvariant(), 'h:mm tt', [Globalization.CultureInfo]::InvariantCulture)
    $date = [datetime]::ParseExact($SessionDay, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
    $local = [datetime]::SpecifyKind($date.AddHours($clock.Hour).AddMinutes($clock.Minute), [DateTimeKind]::Unspecified)
    # This interprets the native label only for validation; it never sets a custom time.
    if ($local.Hour -ge 17) { throw 'Unexpected end-of-day label. Validate NinjaTrader/Windows time zones before continuing.' }
    [TimeZoneInfo]::ConvertTimeToUtc($local, [TimeZoneInfo]::FindSystemTimeZoneById('Central Standard Time'))
}

function Write-GuardAtomic([string]$Path, [string]$Text) {
    $tmp = $Path + '.tmp'
    $bytes = [Text.UTF8Encoding]::new($false).GetBytes($Text)
    $file = [IO.FileStream]::new($tmp, [IO.FileMode]::Create, [IO.FileAccess]::Write, [IO.FileShare]::None)
    try { $file.Write($bytes, 0, $bytes.Length); $file.Flush($true) } finally { $file.Dispose() }
    if ([IO.File]::Exists($Path)) { [IO.File]::Replace($tmp, $Path, [NullString]::Value) } else { [IO.File]::Move($tmp, $Path) }
}

Export-ModuleMember -Function Get-GuardMoment, Test-GuardCutoff, Test-GuardTradingDay, Read-GuardConfig, Test-GuardScope, Get-GuardAssessment, Get-NativeEodDeadline, Write-GuardAtomic
