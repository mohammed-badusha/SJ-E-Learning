# Batched match question selection

Migration `202611230042_batch_match_questions.sql` batches the four Maths
questions when both human players have at least four unused cycle entries
(or the learner does in a bot match). It checks eligibility and ranks once,
then updates each learner's history once. Questions unused by both players
still take priority over questions unused by either player. Bot matches keep
the learner's shuffled order and do not advance a bot's history.

If fewer than four unused entries remain, the existing sequential selector
handles the entire draw. A cycle can reset inside that draw, changing the
priority of later questions; a fixed initial ranking would change gameplay.
Exhausted cycles are prepared before choosing the path. All draws stay inside
the existing transaction and ordered player locks.

Migration `202611230043_matchmaking_pool_recheck.sql` closes a pre-existing
concurrency race found during validation: after waiting for the pool lock, a
join must check again whether another join already matched that player. This
prevents recreating a deleted queue entry and assigning a second active match.

Scoring, timers, countdown initialization, answer privacy, snapshots, bot
plans, Daily Challenge and practice rules are unchanged. No APK change is
needed for these database migrations. `supabase/setup.sql` includes them for
fresh installations; existing projects apply only the new migrations.

## Regression checks

```powershell
npm ci --prefix tools/db-check
npm test --prefix tools/db-check
node tools/db-check/catalog_reset.mjs
```

The suite covers selection priorities, exact history equivalence to the old
per-question marking, bot ordering, cycle-boundary equivalence, catalog edits,
four-question pools, permissions, and transaction rollback, alongside the
existing full gameplay and security checks.

## Local PostgreSQL checks

Use a disposable PostgreSQL database on localhost with the Auth/Realtime mocks
created by `concurrency.mjs`. Never use an existing project database: the
concurrency script creates the full schema and test users.

```powershell
$env:PGPORT='55432'
$env:PGDATABASE='your_disposable_database'
$env:LOAD_PLAYERS='30'
$env:LOAD_QUESTIONS_PER_SUBJECT='1000'
$env:LOAD_PREQUEUE='1'
node tools/db-check/concurrency.mjs

# Reuse that disposable database; the benchmark grows its Maths question pool.
$env:BATCH_BENCH_LOCAL='1'
$env:BATCH_BENCH_SIZES='1000,10000'
node tools/db-check/batch_benchmark.mjs
```

For a pre-change concurrency comparison, set `LOAD_BASELINE_BATCH=1` and run
`concurrency.mjs` against a different empty disposable database. This skips
both new migrations. Unset it before running the updated implementation.

The benchmark alternates old/new execution order, discards the first sample,
and reports ten samples per selector for warm and cold player cycles. Warm
timings exclude initial cycle preparation; cold timings include it. Initial
shuffle construction is intentionally unchanged, so cold-start gains can be
smaller than warm-cycle gains. These local synthetic timings do not establish
production latency. Before production deployment, benchmark against the real
catalog size and run the staging Supabase Auth/Realtime load checks described
in `tools/load-test/README.md`.

## Local results, 2026-11-23

PostgreSQL 18, ten timed samples per case after warmup, alternating selector
order. Times below cover question selection and history updates, not network
requests, matchmaking, snapshots, or broadcasts.

| Maths questions | Player cycles | Old median | Batch median |
|---|---|---|---|
| 1,000 | Warm | 41.56 ms | 4.22 ms |
| 1,000 | Cold | 55.16 ms | 17.97 ms |
| 10,000 | Warm | 2,529.63 ms | 41.87 ms |
| 10,000 | Cold | 3,301.34 ms | 808.24 ms |

At 10,000 questions, warm p95 fell from 2,971.64 ms to 44.62 ms; cold p95
fell from 3,365.49 ms to 814.73 ms. Cold-cycle preparation remains a material
cost and is outside the scope of this change. These results are synthetic
local evidence, not a prediction of hosted Supabase timings.

The final revised SQL also passed a native PostgreSQL run with 60 simultaneous,
prequeued players and 1,000 questions per subject: exactly 30 distinct human
matches, 60 accepted answers, no duplicate active pairings, no duplicate
answers, and no detected deadlocks. All 83 database regression checks and the
historical catalog-reset check passed. Supabase Auth, Realtime delivery and
Cron still require staging integration validation.

## Live deployment, 2026-11-23

Applied migrations `202611230042` and `202611230043` to project
`ptlrqrppximlfjbhrghs` through its authenticated Supabase SQL Editor in one
guarded transaction. All five relevant baseline function bodies matched the
repository before deployment. All three updated function bodies were checked
against their expected hashes before commit and verified again afterwards.

The project previously had no migration-history table. The deployment created
`supabase_migrations.schema_migrations` with RLS enabled and access revoked
from public, anon and authenticated, then recorded these two migrations.
Earlier manually installed migrations were initially unrecorded. A subsequent
read-only audit on 2026-11-23 verified the surviving schema, function definitions,
declared permissions, scheduled jobs and current seed/backfill effects. CLI
`migration repair --status applied` then recorded 38 verified older entries.
At that stage, history contained 40 of the 43 local versions. The app-schema fingerprints
before and after repair are identical; no old migration SQL was executed.

Three entries were held pending: `202611100021` (historical rating reset),
`202611110022` (two NULL-avatar profiles match the old backfill predicate),
and `202611110023` (historical destructive catalog replacement). A dry-run push
confirmed only these three remain. Do not push them or rerun the first-install
setup over the live project. Detailed evidence and the final report are in
`.build/migration-history-audit/final-report.json`.

A later read-only investigation found both NULL-avatar profiles have revision
1; SQL NULL is the app's supported "Use initials" choice. The original
"incomplete backfill" interpretation was too broad, and neither profile should
be automatically changed. Current ratings follow trophy rules, and the catalog
chronology strongly supports a prior replacement. Recommendations to preserve
all current data and reconcile these entries only after approval are recorded
in `.build/remaining-migrations-investigation/recommendations.json`. No history
records or player data were changed during that investigation.

Post-deployment checks found 305 eligible Maths questions, all four existing
SJ cron jobs enabled, the batch selector denied to app client roles, and no
duplicate active player seats. A live rollback-only check selected four
distinct human-match questions and four bot-match questions, checked human
question eligibility, and verified exact restoration of both players' full
question-cycle records. No test matches or player-history changes were kept.
One smoke sample measured old selection at 22.31 ms and batch selection at
8.28 ms; this single sample is not an end-to-end latency benchmark. These
checks do not constitute a two-phone Auth/Realtime integration test.

The exact guarded deployment, expected hashes, rollback script and smoke SQL
are saved locally under `.build/live-batch-deployment/`.

## Final history reconciliation, 2026-11-23

Following guarded fresh-install and real Supabase integration testing, the user
approved history-only repair of the three retired data-operation versions.
Read-only production preflight matched all 662 baseline objects and confirmed
exactly those three missing entries. Repair recorded them without executing old
SQL. Production is now **43/43 synchronized**; the following dry-run reported no
pending SQL, seeds or roles. Schema and all 34 application/Auth table content
fingerprints were identical before and after. No actual production push/reset
or gameplay data change occurred. See [the final report](../../docs/PRODUCTION_MIGRATION_HISTORY_REPORT.md).
