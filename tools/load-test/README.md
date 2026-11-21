# Staging load test

Plays real 1v1 matches end to end with bot players, through the same RPCs and
Realtime channels as the app, and reports latency, missed broadcasts and how
late the server ends rounds.

**Run it only against a separate staging Supabase project.** It creates
throwaway users (`loadtest-<run>-<n>@example.invalid`) and deletes them at the end.

## Before the first run

1. Create a staging project (free tier is fine) and run the full `supabase/setup.sql`
   on it (it already includes the latest migrations), then deploy the Edge Functions
   and the cron schedule the same way as production.
2. Make sure the staging question bank has at least 4 published Quant questions
   (the test fails fast with `NOT_ENOUGH_QUESTIONS` otherwise).

## Run

```bash
cd tools/load-test && npm install
export SUPABASE_URL=https://<ref>.supabase.co
export SUPABASE_ANON_KEY=<publishable key>
export SUPABASE_SERVICE_ROLE_KEY=<service role key>   # staging only; never commit it
export LOAD_CONFIRM_STAGING_REF=<ref>                 # must equal the project ref above
LOAD_MATCHES=10 npm start                             # smoke test first
LOAD_MATCHES=50 npm start                             # then 50, then 90
```

Options: `LOAD_RAMP_SECONDS` (default 20), `LOAD_ANSWER_MIN_MS`/`LOAD_ANSWER_MAX_MS`
(1500/8000), `LOAD_DROP_RATE` (share of rounds a bot skips, 0 to 1), `LOAD_CLEANUP=0`
to keep the bots, `LOAD_MAX_RUN_SECONDS` (600).

Each bot holds one Realtime connection, so 95 matches is about the 200-connection
free-tier cap. Step up gradually: 10, 30, 50, 90.

## Reading the result

| Measure | Meaning | Pass line |
|---|---|---|
| submit_answer p95 | time to record an answer | under 1500 ms |
| tick lag p95 | how long after a round's deadline the server ended it | under 2500 ms |
| missed broadcasts | phase changes seen by polling that no Realtime event announced | under 5 % |
| abandoned / unfinished | matches forfeited or not completed | 0 |

Also watch the Supabase dashboard (Database CPU, Realtime messages per second)
while it runs. A FAIL exits with code 1.

`npm run selftest` checks only the statistics helpers; the run itself needs staging.
