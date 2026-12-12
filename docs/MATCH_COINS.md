# 1v1 coins — 12 December 2026

Replaces the five-games-a-day limit in [DAILY_MATCH_LIMIT.md](DAILY_MATCH_LIMIT.md).
**Applied to production on 12 December 2026** (47 history rows); build 0.1.2+7
was sent to closed testing review the same day.

## Rules (confirmed by the owner)

- Every player has 100 coins per IST day; everyone is back to 100 at 00:00 IST.
  Nobody ever goes above 100.
- Both players put in 20 when the countdown begins. The winner gets their own
  20 back and the loser does not. Winners can keep playing all day.
- A draw, or a match abandoned by both sides, returns 20 to each.
- Leaving a match or staying disconnected past the grace period is a loss.
- Under 20 coins a player cannot start a match until the next day.
- Bot matches follow the same rules; bots hold no coins.
- Coins cannot be bought, sold or cashed out. Keep it that way: paid coins would
  bring Play's gambling policy into scope.

## Server

Migration `202612120047_match_coins.sql`:

- `sj_private.coin_wallets` (player, IST day) and `sj_private.coin_stakes`
  (match, player). Both have RLS enabled and no client privileges.
- The 044 functions `consume_match_chances` and `remaining_match_chances` now
  stake and count coins, so matchmaking itself is unchanged.
- A trigger on `matches.status` pays out once, however the match ends.
- A match that runs past midnight pays into the day it was staked, so it never
  changes the new day's 100.

## App builds already installed

`get_daily_match_chances()` still returns `limit`, `used` and `remaining`
(at most 5) and the error is still `DAILY_MATCH_LIMIT_REACHED`, so build 6 and
earlier keep working and show one heart per 20 coins. New builds read `coins`,
so **apply the migration before releasing them**.

## Checks

- `npm test --prefix tools/db-check`: 108 passed.
- `tools/db-check/match_coins_concurrency.mjs` on local PostgreSQL 18: 12
  simultaneous starts cannot overspend, and 12 simultaneous finishes return the
  stake once.
- `flutter analyze` clean, 65 tests passed.
