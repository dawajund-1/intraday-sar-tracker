# Reconciliation, 24 December 2026

**Status: applied, approved by the owner the same day.** Append-only: no existing row was changed.

## What happened

The late backup run (about 01:30-02:00 UTC) sometimes received a daily price series whose newest
day was the one *before* the session already decided. The guard only checked that the day was
different from the last one, so it decided the older day again. From 13 Oct to 24 Dec 2026 the
marker went back 21 times. Two of those runs traded:

| Run (UTC) | Recorded | Why it is false |
|---|---|---|
| 2026-12-23 01:3x | SELL AMD @ 504.94 | 21 Dec close, from before the 22 Dec purchase |
| 2026-12-24 01:4x | BUY AMD @ 475.64 | 22 Dec close, bought again two days later |

On the real 23 Dec close AMD's RSI(2) was 50.86, below the sell level of 70, so the position
bought on 22 Dec was never due to be sold. (The on-time run that night logged 33.31; see below.)

## Correction

- `data/paper_trades.csv`: two `VOID` rows. False profit / purification reversed: 2.1749 / 0.2175 USD.
- Balance 37.2642 -> **35.3068 USD**; the original 22 Dec AMD position and share count restored.
- Ledger sums (SELL + VOID + ADJUST) equal `data/state.json` exactly.

## Prevention

`Get-BarGuard` refuses any day older than the last decided one. Six tests cover it, and a replay
with deliberately old data makes no trade (without the fix it does).

## Second data fault found the same day (fixed 24 Dec 2026)

On 23 Dec at 21:15 UTC the price source had a gap: the 22 Dec close was missing for most stocks.
The missing day was dropped silently, so RSI was calculated across the gap (AMD 33.31
instead of 50.86, NVDA 77.95 instead of 68.72, which is on the wrong side of the sell level).
All closes since 23 Oct were recalculated: this was the only trading day decided with a gap, and
no trade was affected. A replay on the recalculated values gives the same trades as the ledger
after these corrections.

**The fix** (`scripts/BarsLib.ps1`):

- Every run compares the 8 stocks day by day over the last 10 sessions. A stock that misses a
  day is asked for again, up to 3 more times, 30 seconds apart, on the source's second server too.
- If a past day is still missing, the close this tracker saved itself (`data/own_closes.json`) is
  used, but only when at least 3 of its other saved closes match the source within 0.5%, so a stock
  split is never mixed in. The day being decided is never filled this way.
- If prices are still incomplete, nothing is decided and the marker does not move. A later run
  decides. The summary says "NO DECISION YET", and a message reports the result afterwards.
- Before the close, incomplete prices give one "No BUY or SELL check today" message instead of a
  possibly false alert.

35 tests cover it. A replay of 23 Dec with NVDA held: the old code sells by mistake, the new
code waits, then holds. The trading rule, its levels and the ledger were not changed.

**Known limit:** a day that is missing for every stock, was never decided and was never saved here
looks the same as a holiday, so it is not noticed.
