# Move to a new Supabase project (Mumbai) and keep your data

Why: the current project runs in Sydney, which adds about 250 ms to every tap for students in India. A project's region cannot be changed, so you create a new one in **Mumbai (ap-south-1)** and copy the data across.

Keep the old project running until the new one is fully tested. Delete it last.

## Step 1 — Create the new project

1. Supabase dashboard → **New project**.
2. **Region: South Asia (Mumbai)**. Choose a long random database password and save it in your password manager.
3. For a real launch use the **Pro** plan (about $25/month): no pausing after 7 days, daily backups, more connections.
4. When it is ready, note the **project ref** (the part before `.supabase.co`), the **publishable key** (Settings → API Keys) and use the **Session pooler** connection string (Connect button) for anything that needs the database directly.

## Step 2 — Install the app database

1. **SQL Editor → New query.** Paste the whole of `supabase/setup.sql` and run it once.
   It already contains all 41 migrations: tables, security rules, matchmaking, the match engine and the cron jobs.
2. Check **Integrations → Cron** shows `sj-match-engine` (every second), `sj-daily-resume` and `sj-daily-generate`.
3. Do not run `setup.sql` twice, and do not run it on the old project.

## Step 3 — Copy the data

The new database starts nearly empty (categories and settings only). Copy these from the old project, **in this order**:

1. **Accounts** — `auth.users` and `auth.identities`. Players keep the same user id and the same Google link, so they sign in with Google as before and keep their profile, rating and history. (Everyone will have to sign in again once, because sessions do not move.)
2. **Profiles and learning data** — `profiles`, questions and options, matches and answers, XP and rating history, daily sets, admin users.

You cannot do this from the dashboard. Two ways:

- **Easiest: I run the copy for you.** Give me the old and new project's session-pooler connection strings (host, port, user) and passwords. I list every table with row counts, copy in the right order, and compare the counts afterwards. Use throwaway passwords or reset them after.
- **Yourself:** install the Supabase CLI and Docker, then `supabase db dump --data-only` on the old project and load it into the new one. This is fiddly; the order above matters.

If you are still pre-launch and the old project only holds test accounts, skip this step: start clean, add your admin row and import the questions again.

## Step 4 — Google sign-in on the new project

You do **not** need new Google clients. The Android client depends only on the package name and signing key, not on Supabase.

**In Google Cloud Console** (same project as before) → **Google Auth Platform → Clients**:
1. Open the existing **Web** client.
2. Under **Authorised redirect URIs** add (keep the old one for now):
   `https://NEWREF.supabase.co/auth/v1/callback`
3. Save. Copy the **Client ID**; if you no longer have the **Client secret**, add a new secret on the same page.
4. Nothing to change on the Android client (`in.sjacademy.quiz_arena` plus your SHA-1 stays valid). When you ship from the Play Store, also add the **Play App Signing** SHA-1 and your upload key's SHA-1.

**In the new Supabase project** → **Authentication**:
1. **Sign In / Providers → Google** → enable, paste the same Web **Client ID** and **Client secret**.
2. **URL Configuration** → set the Site URL, and add the redirect URL `com.sjelearning.quiz://login-callback/` (plus `http://localhost:5173` while testing on web).
3. Turn off every other sign-in method (email/password, anonymous). The app uses Google only.

## Step 5 — Edge function

Only `delete_account` is used by the app (the Delete my account button). Deploy it with the Supabase CLI:

```bash
supabase login
supabase link --project-ref NEWREF
supabase functions deploy delete_account
```

`match_tick` and `start_bot_match` are not called by the app (matches advance through the database cron job), so they are optional.

## Step 6 — Point the app at the new project

In `config/dev.json` change only:
- `SUPABASE_URL` → `https://NEWREF.supabase.co`
- `SUPABASE_PUBLISHABLE_KEY` → the new publishable key

Then build and install:

```bash
flutter build apk --debug --dart-define-from-file=config/dev.json
```

## Step 7 — Test before switching anyone over

1. Sign in with Google on a phone. You should land on Home with your old rating and history.
2. Sign in on a second phone and play a full match.
3. Open the Admin tab with your admin account.
4. Optional but recommended: run the load test against the new project (`tools/load-test/README.md`).

## Step 8 — Go live and clean up

1. Release the new app build (it talks to the new project). Old app versions keep using the old project, so keep it running until almost everyone has updated.
2. Do one last copy of the data that changed since Step 3 (new sign-ups, new matches).
3. After a few days with no traffic on the old project, pause it, then delete it.
4. Never commit the database password or the service-role key.
