# Daily 1v1 hearts — 4 December 2026

> Superseded by [MATCH_COINS.md](MATCH_COINS.md): 1v1 now uses daily coins.

## Behavior

Each human player has five 1v1 starts per IST calendar day, shared between human
and bot matches. As confirmed by the owner, a chance is spent when an opponent
has been assigned, questions are prepared and the existing countdown begins.
Searching, retrying a search, cancellation and failed preparation do not spend a
chance. An assigned game that is later abandoned still counts. Resuming the same
game on another device does not spend another chance.

The Home 1v1 card displays a heart icon and `5/5` through `0/5`. At zero the button
is disabled and shows: **Daily limit reached. Come back tomorrow!** A direct
matchmaking route or a modified client cannot bypass the server limit. Existing
active-match recovery remains allowed even after the fifth heart was spent.

The new IST day starts at 18:30 UTC (00:00 IST). The server selects a new daily
counter; no midnight cron job, profile rewrite or device clock is required.

## Server implementation

New migration: `202612040044_daily_match_limit.sql`.

- `sj_private.daily_match_counts` stores each human/day's used count with a
  primary key and a database check of 0–5. A conditional atomic upsert rejects a
  sixth charge, including concurrent requests and stale repeatable-read snapshots.
- `sj_private.daily_match_chances` records one charge per match/human. It has no
  cascading match FK, so removing game history cannot restore chances. Account
  deletion still removes that user's quota records through the profile FK.
- Ordered per-player locks and the server clock assign both human participants
  to the same day. All quota writes are in the match-creation transaction: a
  failed second-player charge or failed match setup rolls back the entire start.
- A short migration table lock serializes the initial snapshot with live starts.
  A private countdown-update trigger also charges an old function invocation
  already running during deployment. Lock acquisition is limited to three
  seconds, so a busy database causes rollback rather than an indefinite wait.
- The four existing entry/creation functions retain their existing gameplay
  bodies with only quota charging/checks and exhausted-player filtering added.
  Question selection, countdown, fallback timeout, bot behavior, scoring,
  rewards and heartbeat/device rules are unchanged.
- Both new tables have RLS enabled and no client/service-role table privileges.
  Internal helpers are not callable by clients. The authenticated, self-only
  `get_daily_match_chances()` RPC returns remaining hearts and server reset time.
- Existing games assigned on the upgrade day initialize only the new quota
  tables from saved server start timestamps, so deployment does not grant five
  additional games to someone who already played that day. Existing profile,
  rating, trophy, question, topic, match and answer rows are never rewritten.

## Client refresh

Hearts come from the RPC, never persistent local storage. The display refreshes
on the existing private data invalidations, match assignment, return to Home,
app resume and the server-provided midnight deadline. A once-per-minute fallback
recovers missed events while foregrounded; background timers are stopped.
Invalidations during an in-flight request queue one subsequent read, preventing
an older response from hiding a just-started match. Account changes discard old
responses. Failed/unknown quota reads disable the button and offer retry; the
client never grants hearts optimistically at midnight.

## Verification

- `npm test --prefix tools/db-check`: **96 checks passed**, plus baseline safety
  and historical data-preservation suites. The original 83 gameplay checks run
  before the upgrade because their fixtures intentionally create more than five
  games/player/day; 13 upgrade/feature checks then verify the actual quota.
- Upgrade fingerprints of every existing public/private/Auth fixture table are
  identical before/after migration. A dedicated upgrade fixture counts three
  current-day games and excludes yesterday's game.
- Post-upgrade tests verify mixed human/bot usage, both human charges, retries,
  zero-charge searches/cancellation, timeout fallback, failed preparation,
  rollback if either player is exhausted, abandoned-game charging, IST midnight,
  stale queue filtering, denied client writes, four 40-second Maths rounds, XP
  rewards and trophy rules.
- Isolated native PostgreSQL on `127.0.0.1:55439`:
  - Existing concurrency check: 20 players formed 10 human matches, 20 accepted
    answers, no deadlocks or duplicate answers/seats.
  - 12 simultaneous private starts: exactly five commits and seven quota errors.
  - 12 authenticated devices racing for the last chance: one match ID and one
    charge, with all retries resuming that game.
  - Repeatable-read races: safe serialization/quota rejection and no overspend.
  - An old match-start call blocked in its INSERT during upgrade resumed after
    commit and was charged exactly once by the countdown trigger. The full 96
    database checks and concurrent-request cases passed again with this safeguard.
- Complete Flutter suite: **58 tests passed**, including six new hearts/refresh
  tests. Existing Home, phone, large-text and other layout tests passed.
- Matching cached Flutter toolchain: static analysis passed with no issues.
  Dependencies were not changed to work around the older SDK on PATH.
- Home screenshots were inspected; the existing card design is retained with
  the added heart row. Fresh setup now records 44 versions and the schema
  verification contract includes the new tables/functions.

Implementation-test logs are local under `.build/daily-limit-*`. Those tests
used only disposable local data. The subsequent approved production deployment
is recorded below. No APK was built or installed as part of this deployment.

## Production deployment — completed 4 December 2026

After explicit owner approval, migration `202612040044` was deployed to
`SJ E Learning` (`ptlrqrppximlfjbhrghs`) using CLI with Vault/seed/role changes
excluded. Read-only preflight matched the prior 662-object production baseline
and confirmed exactly 044 pending. No other migration or reset was executed.

Verification:

- **44/44** local/remote versions synchronized, with an empty following dry-run.
- All **686** updated schema contract objects matched, including the private
  countdown trigger, quota helpers, role grants and RLS.
- Before/after row counts and content hashes for all **34 existing application
  and Auth tables were identical**. Only the new quota tables were initialized
  from existing starts: one ledger row and one daily counter at verification.
- Counter consistency errors: zero. Bot charges: zero. No counter exceeded five.
- The RPC returned a valid quota under the authenticated role inside a
  server-enforced read-only transaction, with the next reset at 18:30 UTC /
  00:00 IST. Direct client counter writes and internal charging were denied.
- A real HTTP request with the app's public key reached the new RPC and was
  correctly denied as anonymous (`42501`), confirming API cache visibility.
- No production test games, users or test charges were created. The Management
  API's read-only role lacked RPC execute permission as intended; verification
  used a temporary authenticated role/claim in a read-only transaction instead
  of changing grants.

Detailed deployment evidence is in `.build/daily-limit-production/`, including
preflight, dry-runs, deployed SQL hash, schema exports, data fingerprints, access
checks and `final-report.json`.

## Remaining app release step

The server limit is live. Build/release the matching Flutter code to show hearts
and the friendly limit message on phones, then verify the card against real
accounts. The installed old app receives server enforcement but does not gain
the new UI automatically. Share/commit the new migration and matching app source
before other developers deploy further migrations.

The regenerated `supabase/setup.sql` is only for fresh empty projects. The two
new private quota tables are the only new persisted gameplay state; the old
gameplay data and the retired historical operations remain protected.
