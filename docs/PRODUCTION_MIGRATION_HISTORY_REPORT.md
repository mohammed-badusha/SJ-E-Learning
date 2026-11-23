# Production migration-history repair — 23 November 2026

## Result

**Complete: 43/43 local and production migration versions are synchronized.**
No pending migrations, seeds or roles were reported by the final dry-run.
Production schema and application/Auth data remained unchanged.

Target: `SJ E Learning` (`ptlrqrppximlfjbhrghs`), verified `ACTIVE_HEALTHY`.

## Read-only preflight

- Confirmed the production project metadata and repository link.
- Confirmed exactly 43 local versions and 40 recorded production versions.
- Confirmed the only missing history entries were `202611100021`,
  `202611110022` and `202611110023`; no unexpected local or remote versions.
- Matched all 662 required schema contract objects, including function bodies,
  signatures, permissions/search paths, tables/columns, constraints, indexes,
  triggers, RLS policies and required Cron schedules.
- Compared the complete captured application schema/dependencies, including
  previously audited production-only maintenance helpers, with the earlier
  production audit: no drift.
- Captured read-only row counts and content hashes for all 33 public/private
  application tables and `auth.users`. No user records were exported.

All checks passed before any repair was attempted.

## Approved history-only change

Executed only:

```sh
supabase migration repair 202611100021 202611110022 202611110023 \
  --status applied --remote=ptlrqrppximlfjbhrghs --yes
```

The CLI confirmed exactly those three versions, status `applied`, with
`repairAll: false`. This reconciles migration metadata with the accepted current
baseline and retirement decision:

| Version | Historical operation retired |
| --- | --- |
| `202611100021` | Existing player/queue/active-seat rating reset |
| `202611110022` | Existing-profile Google avatar backfill |
| `202611110023` | Catalog deletion/replacement and related data rewrites |

Recording these versions does not claim every historical data statement ran.
Required schema was already present; the one-time data operations were retired.
No old migration SQL or combined setup SQL was executed against production.

## Post-repair verification

- `migration list --remote=ptlrqrppximlfjbhrghs`: **43/43 matched**, with no
  unmatched local or remote version.
- Read-only catalogs: all 43 expected versions recorded; complete application
  schema/dependencies identical to the preflight; all 662 baseline checks passed.
- All **34 application/Auth table row counts and content hashes matched
  exactly** before and after repair. This includes questions/options, topics,
  profiles, ratings/generated trophies, matches/answers, daily/practice data,
  portraits, private cycles/import records and Auth users.
- `db push --dry-run --skip-vault --remote=ptlrqrppximlfjbhrghs` returned
  `upToDate: true`, `migrations: []`, `seeds: []`, `roles: []`.

Only migration-history metadata changed. No production questions, ratings,
trophies, profiles, avatars, matches or other gameplay data were changed.
No actual production `db push` or `db reset` was run. No unexpected state was
found and no further production change is required for this history issue.

## Future installations and migrations

The guarded fresh-install generator records the same 43 application versions
and excludes the retired data operations while preserving required schema.
The disposable-project test already verified deployment of a subsequent new
migration and an empty following dry-run. Its test-only migration is not in the
application migration directory or production history.

Future changes can follow the normal reviewed new-migration workflow. Do not
replay old migrations or rerun combined setup on production. Share/commit the
reviewed baseline source, manifest, generator and tests so other developers use
the same safe installation path. See [the baseline runbook](FRESH_DATABASE_BASELINE.md)
and [fresh-install test report](FRESH_DATABASE_TEST_REPORT.md).

Evidence is saved locally under `.build/production-history-final/`, including
project/history/schema preflight, row-count/content-hash snapshots, exact repair
result, 43/43 history listing, dry-run and machine-readable final report.
