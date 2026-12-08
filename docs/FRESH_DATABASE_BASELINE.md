# Guarded database baseline and migration history

## Accepted production baseline

The existing production state is accepted as the baseline for the three retired
one-time operations. Retirement is an explicit decision, not a claim that every
historical data statement ran. The earlier read-only audit found their required
schema and functions already present. Existing ratings, portraits, questions,
topics, snapshots and user choices must be retained.

| Version | Retired operation | Required behavior retained |
| --- | --- | --- |
| `202611100021` | Reset existing player/queue/active-seat ratings | Zero default for new players, trophy column/constraints and reward functions |
| `202611110022` | Backfill existing avatars from Google metadata | New-user Google portrait handling and shared portrait APIs; NULL remains initials |
| `202611110023` | Delete/replace catalog, clear imports, detach history and change challenges | Report schema/FK protections, canonical topic initialization and import/admin functions |

Migration `202611090015` also stops inserting the obsolete topic seed that the old
catalog replacement deleted. Its schema, triggers and functions remain. The
canonical 56 topics are initialized once by migration 023 with conflict-safe
insertion. Existing topics are not deleted by that insertion.

The retirement manifest at `supabase/baseline/retired-operations.json` records
original/current source hashes and the removed statement hashes. No executable
copy of retired data operations is included in installation scripts. The
generator fails if these reviewed sources change without updating the manifest.

## Fresh installation

Run `node tools/prepare_setup.mjs`, then run the generated `supabase/setup.sql`
once on a **new empty Supabase project**. The Python entry point delegates to the
same generator. The combined script refuses existing public tables/views,
`sj_private`, Auth users or nonempty migration history before changing anything.
All schema, configuration and history entries commit in one transaction.

The current baseline includes 44 migrations, 4 categories, 56 topics and no
sample questions. Import reviewed content before enabling gameplay. All 35 app
tables have RLS explicitly enabled. The standard migration history table records
every included version, including the three versions whose data operations were
retired. Future setup generation automatically includes new migration versions.

The individual historical migration sources are also safe from the three retired
operations, so a fresh CLI migration chain cannot accidentally replay them.
The combined setup is preferred because it additionally guards initialized
databases and records history atomically. Never use it for upgrades.

## Existing production reconciliation — completed

After separate user approval on 23 November 2026, read-only preflight confirmed
the production schema matched the baseline and only the three versions above
were absent from history. `migration repair --status applied` recorded exactly
those entries without executing their SQL. Production now has **43/43** versions
synchronized; the following `db push --dry-run --skip-vault` found no pending
migrations, seeds or roles. Schema and all 34 application/Auth table fingerprints
were unchanged. See [the final production report](PRODUCTION_MIGRATION_HISTORY_REPORT.md).

This records the completed 23 November history repair. The separately approved
daily-limit migration 044 was deployed on 4 December; production now has **44/44**
versions synchronized. See [the daily limit runbook](DAILY_MATCH_LIMIT.md).

No actual production push/reset was run or is needed for this history issue. Do not
replay these old files. Their history entries record acceptance of the current
baseline and retirement of the old data operations.

Migration 015 already has a production history entry; do not replay or remove it
because its bootstrap topic seed changed. Existing remote history SQL may retain
the old source text. CLI reconciliation uses migration versions. Do not overwrite
the reviewed safe local sources by fetching historical remote SQL over them.
Commit and share the source/manifest/generator changes before another developer
initializes a database or deploys a migration.

## Future migrations

Create a new unique, increasing timestamp version. Preserve reviewed historical
files, review new SQL for data effects and test it on a disposable/staging target.
Regenerate `setup.sql` and run `npm test --prefix tools/db-check`. The safety suite
checks setup freshness, retired-source integrity, initialized-database rejection,
existing fixture preservation and inclusion of future migration versions.

Use an explicitly selected project and isolated CLI work directory when testing.
List history and run a dry-run before any approved deployment. Never reuse a
test project's link for production. Production's history is synchronized, so
normal reviewed new migrations can proceed. Stop on unexpected history/schema
differences; do not bypass them with `--include-all`.

## Verification record

See `docs/FRESH_DATABASE_TEST_REPORT.md` for disposable hosted test results and
limitations, and `docs/PRODUCTION_MIGRATION_HISTORY_REPORT.md` for the completed
production reconciliation and data-safety verification.
