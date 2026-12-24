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

On the real 23 Dec close AMD's RSI(2) was 33.31, below the sell level of 70, so the position
bought on 22 Dec was never due to be sold.

## Correction

- `data/paper_trades.csv`: two `VOID` rows. False profit / purification reversed: 2.1749 / 0.2175 USD.
- Balance 37.2642 -> **35.3068 USD**; the original 22 Dec AMD position and share count restored.
- Ledger sums (SELL + VOID + ADJUST) equal `data/state.json` exactly.

## Prevention

`Get-BarGuard` refuses any day older than the last decided one. Six tests cover it, and a replay
with deliberately old data makes no trade (without the fix it does).
