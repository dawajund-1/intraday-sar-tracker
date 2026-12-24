# Complete daily prices for the whole watchlist - or an honest "not complete".
#
# WHY
# On 23 Dec 2026 the price source had no 22 Dec close for 6 of the 8 stocks. The
# missing day was dropped silently and RSI was calculated across the gap: NVDA
# read 77.95 instead of 68.72 (sell level 70), AMD 33.31 instead of 50.86. One
# stock can also lag a day behind the others.
#
# WHAT IT DOES
#   1. Works out which days every stock must have: any day at least one watchlist
#      stock has, the last day this tracker decided, and the days it saved itself.
#      Only days known to be real sessions count, so a holiday can never block it.
#   2. If a stock misses one, asks the source again (second server, short waits).
#   3. If a PAST day is still missing, uses the close this tracker saved that night
#      (data/own_closes.json) - only if its other saved closes agree with the
#      source, so prices from before and after a stock split are never mixed.
#   4. Still missing? Reports it, and the caller must NOT decide.
#
# Only the last $BarWindow days matter: RSI(2) forgets half its past every day.
# Dot-source after OutboxLib.ps1, with $DataDir set.

$OwnClosesPath = Join-Path $DataDir "own_closes.json"
$BarWindow     = 10

function Get-LastDecidedDay {
    param($State)
    if ($State.bar_guard -and $State.bar_guard.decided) { return [string]$State.bar_guard.bar_id }
    return ""
}

function Find-MissingDays {
    # Pure. Returns ticker -> missing day ids, only for tickers that miss some.
    param([hashtable]$Series, [string[]]$Tickers, [string[]]$KnownDays = @())
    $have = @{}; $all = @($KnownDays | Where-Object { $_ })
    foreach ($t in $Tickers) {
        $have[$t] = @(foreach ($b in $Series[$t]) { Get-BarId @($b) })
        $all += $have[$t]
    }
    $calendar = @($all | Sort-Object -Unique | Select-Object -Last $BarWindow)
    $out = @{}
    foreach ($t in $Tickers) {
        # Days before a stock's own first bar are not gaps (a new listing).
        $first = $have[$t] | Select-Object -First 1
        $miss  = @($calendar | Where-Object { $_ -notin $have[$t] -and (-not $first -or $_ -gt $first) })
        if ($miss.Count) { $out[$t] = $miss }
    }
    return $out
}

function Merge-Bars {
    # Adds bars only for days the series lacks; never replaces a price it has.
    param($Bars, $Extra)
    $have = @(foreach ($b in $Bars) { Get-BarId @($b) })
    $new  = @(foreach ($b in $Extra) { if ((Get-BarId @($b)) -notin $have) { $b } })
    return @(@(@($Bars) + $new) | Where-Object { $_ } | Sort-Object time)
}

function Read-OwnCloses {
    if (-not (Test-Path $OwnClosesPath)) { return @{} }
    return (Get-Content $OwnClosesPath -Raw | ConvertFrom-Json -AsHashtable)
}

function Save-OwnCloses {
    # Remember the last closes of every stock whose prices came complete from the source.
    param($Watch, [string[]]$Tickers)
    $own = Read-OwnCloses; $out = [ordered]@{}
    foreach ($t in $Tickers) {
        if ($Watch.Series[$t] -and -not $Watch.Missing.ContainsKey($t) -and $t -notin $Watch.Repaired) {
            $out[$t] = [ordered]@{}
            foreach ($b in @($Watch.Series[$t] | Select-Object -Last ($BarWindow + 5))) { $out[$t][(Get-BarId @($b))] = [math]::Round($b.close, 4) }
        }
        elseif ($own[$t]) { $out[$t] = $own[$t] }
    }
    $out | ConvertTo-Json -Depth 4 | Set-Content $OwnClosesPath -Encoding utf8
}

function Get-OwnRepair {
    # Pure. Saved bars for $Days - or nothing, unless ALL of them were saved and at
    # least 3 other saved closes agree with the source within 0.5%.
    param($Bars, $Saved, [string[]]$Days)
    if (-not $Saved) { return @() }
    $agree = 0
    foreach ($b in @($Bars | Select-Object -Last $BarWindow)) {
        $d = Get-BarId @($b)
        if (-not $Saved.Contains($d)) { continue }
        if ([math]::Abs([double]$Saved[$d] / $b.close - 1) -gt 0.005) { return @() }
        $agree++
    }
    if ($agree -lt 3 -or @($Days | Where-Object { -not $Saved.Contains($_) }).Count) { return @() }
    return @($Days | ForEach-Object {
        [pscustomobject]@{ time = [datetime]::SpecifyKind([datetime]"${_}T14:30:00", 'Utc'); close = [double]$Saved[$_] } })
}

function Get-WatchlistBars {
    # Returns @{ Series; Missing; Repaired; Newest; Waiting; Reason }.
    # Waiting = there is a day still to decide, but its prices are not complete.
    param([string[]]$Tickers, [string]$Interval, [string]$Range, [string]$LastDecided = "",
          [scriptblock]$Trim = $null,          # removes a day still trading (decision runs only)
          [int]$Attempts = 4, [int]$WaitSeconds = 30,
          [scriptblock]$Fetch = { param($t, $try) Get-HourlyBars -Ticker $t -Interval $Interval -Range $Range -Attempt $try })
    if ($env:TRACKER_RETRY_WAIT) { $WaitSeconds = [int]$env:TRACKER_RETRY_WAIT }   # dry runs
    $daily  = $Interval -eq "1d"
    $own    = if ($daily) { Read-OwnCloses } else { @{} }
    $known  = @($LastDecided) + @($own.Values | ForEach-Object { $_.Keys })
    $series = @{}; $missing = @{}; $todo = $Tickers; $newest = $null; $open = $true
    for ($try = 1; $try -le $Attempts; $try++) {
        if ($try -gt 1) { Start-Sleep -Seconds $WaitSeconds }
        foreach ($t in $todo) {
            try {
                $bars = @(& $Fetch $t $try)
                if ($Trim -and $bars.Count) { $bars = @(& $Trim $bars) }
                $series[$t] = Merge-Bars -Bars $series[$t] -Extra $bars
            } catch { Write-Warning "$t : failed to fetch - $($_.Exception.Message)" }
        }
        if (-not $daily) { break }
        $newest  = @(foreach ($t in $Tickers) { Get-BarId $series[$t] }) | Sort-Object | Select-Object -Last 1
        $missing = Find-MissingDays -Series $series -Tickers $Tickers -KnownDays $known
        # Nothing newer than the last decision: there is nothing to wait for.
        $open    = (-not $newest) -or ($newest -gt $LastDecided)
        if (-not $open -or ($newest -and $missing.Count -eq 0)) { break }
        $todo = @($Tickers | Where-Object { -not $series[$_] -or $missing.ContainsKey($_) })
        Write-Warning "prices incomplete (try $try of $Attempts): $(Get-MissingText $missing $newest)"
    }
    if (-not $daily) { $newest = @(foreach ($t in $Tickers) { Get-BarId $series[$t] }) | Sort-Object | Select-Object -Last 1 }

    $repaired = @()
    foreach ($t in @($missing.Keys)) {
        if (-not $series[$t]) { continue }
        $fix = @(Get-OwnRepair -Bars $series[$t] -Saved $own[$t] -Days $missing[$t])
        if (-not $fix.Count) { continue }
        Write-Host "prices: $t $($missing[$t] -join ', ') filled from this tracker's own saved close."
        $series[$t] = Merge-Bars -Bars $series[$t] -Extra $fix
        $missing.Remove($t); $repaired += $t
    }
    return @{ Series = $series; Missing = $missing; Repaired = $repaired; Newest = $newest
              Waiting = [bool]($daily -and $open -and (-not $newest -or $missing.Count)); Reason = (Get-MissingText $missing $newest) }
}

function Get-MissingText {
    # Plain words for the phone: "prices are missing for AMD (22 Dec), NVDA (22 Dec)",
    # or "prices are missing for 6 stocks (22 Dec)" when there are many.
    param([hashtable]$Missing, [string]$Newest)
    if (-not $Newest) { return "the price source did not answer" }
    if (-not $Missing.Count) { return "" }
    $say = { param($Days) (@($Days | Sort-Object -Unique | Select-Object -Last 3 | ForEach-Object {
        ([datetime]$_).ToString('d MMM', [Globalization.CultureInfo]::InvariantCulture) })) -join ', ' }
    if ($Missing.Count -gt 3) { return "prices are missing for $($Missing.Count) stocks ($(& $say @($Missing.Values | ForEach-Object { $_ })))" }
    return "prices are missing for " + (@($Missing.Keys | Sort-Object | ForEach-Object { "$_ ($(& $say $Missing[$_]))" }) -join ", ")
}

function Get-PreviousRow {
    # Last good dashboard row, shown while a stock's prices are incomplete.
    param([string]$Ticker)
    $p = Join-Path $DataDir "latest_snapshot.json"
    if (-not (Test-Path $p)) { return }
    return (Get-Content $p -Raw | ConvertFrom-Json).tickers | Where-Object { $_.ticker -eq $Ticker } | Select-Object -First 1
}

function Add-LateDecisionNotice {
    # The summary already went out (or said "waiting") before this day was decided:
    # tell the owner the result once.
    param($State, $Guard, [string]$Prefix = "Result: ")
    $day   = $Guard.bar_id
    $acts  = @(@($Guard.closed) | Where-Object { $_ } | ForEach-Object { "sold $_" }) +
             @(@($Guard.opened) | Where-Object { $_ } | ForEach-Object { "bought $_" })
    $waited = $State.data_wait -and $State.data_wait.session -eq $day
    if (-not $waited -and -not ($acts.Count -and (Test-OutboxHas "SUMMARY-SESSION:$day"))) { return }
    $label = ([datetime]$day).ToString("ddd d MMM", [Globalization.CultureInfo]::InvariantCulture)
    Add-OutboxEvent -Id "LATE:$day" -Title "Decision made for $label" `
        -Message "The prices are complete now. ${Prefix}$(if ($acts.Count) { ($acts -join ', ') + ' at that day''s closing price' } else { 'no trade was needed' })." | Out-Null
}
