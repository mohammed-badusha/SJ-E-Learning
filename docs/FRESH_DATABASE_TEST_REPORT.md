# Fresh database baseline verification — 23 November 2026

**Subsequent status update:** the separately approved production history-only
repair is complete: **43/43** synchronized, no pending SQL, unchanged schema and
identical application/Auth data fingerprints. See the [final production report](PRODUCTION_MIGRATION_HISTORY_REPORT.md).
The production approval boundary described below records the state when these
fresh-install tests finished, before that later approval and repair.

## Outcome and production safety

The guarded fresh-install baseline is implemented and tested on a separate
Free-plan Supabase project, `SJ-baseline-disposable-20261123`
(`hnknkzlgabuqelkunwyv`). No paid upgrade or add-on was purchased. Only synthetic
test accounts, questions and game records were used. Production user records
were not copied.

No production SQL, migration repair, push or reset was executed in this work.
The repository's existing production link remains unchanged; hosted test
commands used an explicit disposable-project reference and isolated CLI work
directory. Test harnesses independently reject production reference
`ptlrqrppximlfjbhrghs`. Production data was not modified by this work.

## Implemented changes

- Retired only the top-level rating resets in `202611100021`, existing-avatar
  backfill in `202611110022`, and catalog deletion/replacement and related data
  rewrites in `202611110023`. Required DDL, functions, grants and triggers remain.
- Removed the superseded topic-only seed from migration `202611090015`, keeping
  its schema, functions and triggers. Migration 023 now initializes the 56
  canonical topics without deleting existing topics or questions.
- Recorded source and removed-statement hashes in the retirement manifest.
  Generator checks fail closed if reviewed historical sources change.
- Replaced both generator paths with one SQL-aware implementation. It preserves
  dollar-quoted function bodies, rejects unsafe transaction controls and wraps
  setup/configuration/history in one transaction.
- Added guards against initialized schemas/tables/views, existing Auth users and
  nonempty migration history. Fresh setup records every included migration;
  explicit RLS activation does not depend on provider event-trigger defaults.
- Added CI-run safety and preservation checks through `npm test`, and updated
  setup/history instructions. Future versions are discovered automatically;
  tests do not require the migration count to remain fixed at 43.

## Schema and access comparison

The fresh hosted installation and the final post-test schema matched **662
schema contract objects**, using schema-only evidence from the earlier read-only
production audit:

| Object | Verified |
| --- | ---: |
| App tables, including RLS and table privileges | 33 |
| Columns, types, defaults, nullability and column privileges | 245 |
| Constraints | 132 |
| Indexes | 81 |
| Triggers | 45 |
| RLS policies, including private Realtime receive policies | 7 |
| Final function signatures, body hashes, security mode, search paths and privileges | 116 |
| Required active Cron schedules | 3 |

All 116 required function bodies matched the audited versions. The comparison
does not copy unrelated production-only maintenance helpers. Real Supabase
Auth, Realtime and pg_cron were used; local mocks were not substituted for the
hosted integration test.

## Gameplay and data preservation

All **83 distinct database regression checks** passed locally and on hosted
Supabase. Hosted checks ran in phases while adapting the harness to Supabase's
default privileges and initializing its Realtime message partitions. No gameplay
function was changed to make these tests pass.

Coverage included profile validation; portrait access and initials; admin roles
and revocation; question import/edit/archive; practice; private leaderboard and
history access; human/bot battles; scoring/trophies/XP; retry idempotency; daily
generation/resumption/completion; shuffle cycles and four-question batch
selection; pairing; heartbeat/reconnect/device ownership; and account-related
database permissions.

A separate migration-boundary test injects synthetic existing records before
migrations 021–023, then applies the revised chain. It verifies retained nonzero
player/queue/active-seat ratings, a NULL initials avatar despite Google metadata,
historical topics/questions/options, match and daily question references,
published and unplayed challenges, attempts/reports and import deduplication
records. Canonical initialization adds its topics without deleting the old one.

The exact generated setup was also attempted against the populated disposable
database. It rejected execution with `FRESH_BASELINE_ONLY`; fingerprints of all
**34 application/private/history tables** were identical before and after.

## Real Auth, private Realtime and Cron

Four synthetic authenticated clients completed **two real matches** through the
same RPC/private-channel flow used by the application. All four clients finished;
there were no abandoned or unfinished matches, no answer retries and no missed
expected broadcasts (0/31). Sixteen answers were submitted; 67 broadcasts were
received. Answer submission p95 was **86 ms**. Cron advanced the matches without
the test script calling the private ticker for these matches.

The first cold-project subscription attempt failed while Realtime initialized;
a subsequent complete run passed. The regression observer strips only the
provider-added event UUID when comparing application payload fields. Hosted
preflight now requires initialized message partitions, and subscriptions have
bounded failure reporting. The permissions test checks that a direct preference
update cannot change data, accommodating either a permission error or RLS
affecting zero rows.

This is a small integration smoke test, not a production-capacity benchmark.
Google OAuth on a handset, Flutter UI flows and optional Edge Function deployment
were not tested; no production provider secrets were copied to the test project.

## Migration history and future deployment

1. Fresh setup recorded all **43 application migrations** atomically. CLI
   `migration list` confirmed 43/43 local/remote matches.
2. Test-project `db push --dry-run --skip-vault` reported no pending SQL, seeds or
   roles.
3. A harmless **test-only** migration,
   `202611240044_disposable_future_probe.sql`, was created only in the isolated
   test checkout. Its dry-run listed exactly that file. A normal test-project
   push applied it successfully.
4. The next history listing showed 44/44 matches, including that probe; the next
   dry-run again reported no pending work. The test probe is absent from the
   application's migrations directory and generated setup.
5. Final schema comparison still matched the 662 baseline objects, and all three
   required Cron jobs were active. Local tests and `git diff --check` passed.

Supabase CLI labels the main branch of every project `production`; log entries
with that label refer to the explicitly named **disposable** project here, not
the application's production project. The CLI's email-config deprecation warning
did not affect history synchronization or these checks.

Future migrations can use the normal versioned workflow after history is
reconciled: review SQL, test on a disposable/staging project, regenerate setup,
run checks, inspect the target/history and dry-run before an approved deployment.
Successful testing of this workflow is not approval for arbitrary future SQL.

## Production recommendations at test completion (subsequently completed)

Production was last verified at **40/43** recorded versions during the earlier
authorized audit. It was not queried again in this task. These exact entries
remain for separately approved history-only reconciliation:

| Version | Recommendation |
| --- | --- |
| `202611100021` | Mark applied as a retired one-time reset; preserve current ratings/trophies. |
| `202611110022` | Mark applied as a retired backfill; preserve existing avatar/initials choices. |
| `202611110023` | Mark applied as a retired catalog operation; preserve current questions/topics/history. |

The earlier read-only schema audit plus this fresh-install verification support
that recommendation. Marking them applied records acceptance of the current
baseline and retirement of the old data operations; it does not assert that
every old DML statement ran.

**No production repair has been performed.** Fresh-install history is fixed in
the code, but production's history issue remains open until approval for the
three exact repair entries, followed by production history listing and a dry-run.
Recheck target/history/schema read-only immediately before that approved repair;
stop on any unexpected differences. Do not run the retired SQL or a production
push/reset to resolve it.

Commit/share the reviewed source, generator, manifest and tests with other
developers so all installations use the same baseline. The Free disposable
project is retained for review. After verifying all schedules active and
completing gameplay tests, its three background jobs were paused to avoid
unnecessary ongoing test activity. Its synthetic records and test-only probe are
not production migrations. Remove the disposable project later with approval.

Detailed local evidence is under `.build/fresh-baseline-test/`: hosted regression
logs/coverage, schema exports, 43/44-version CLI history/dry-runs, future probe
deployment, Auth/Realtime result and the reentry-guard fingerprints. Credentials
remain outside the repository and are not included in this report.
