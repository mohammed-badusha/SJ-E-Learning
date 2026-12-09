# Activate SJ E-Learning

The public URL and key you provided are already in local `config/dev.json`. The Web Google client ID has also been added to local config. The owner reports installing the SQL and enabling the Google provider; end-to-end sign-in still needs verification. No privileged Supabase credentials have been supplied.

## 1. Install the database

1. Create a separate, empty Supabase project. The existing production project is already initialized; do not run this setup there.
2. Open **SQL Editor → New query**.
3. Open `supabase/setup.sql` from this project, copy the entire file into the editor, and run it once.
4. The script atomically creates the app schema, RLS, RPCs, Cron jobs, configuration, canonical topics and migration history. It refuses existing public tables/views, `sj_private`, Auth users or recorded migrations before doing any work. Use a new project if this guard rejects the target.
5. Confirm 4 categories, 56 subtopics, **zero questions**, and 45 entries in `supabase_migrations.schema_migrations`. Staff must import reviewed questions before gameplay is available. `admin_users` seeds the configured owner as `super_admin`.
6. Check **Integrations → Cron** for `sj-match-engine` (every second), `sj-daily-resume`, and `sj-daily-generate`. The engine must remain enabled for real battles. [Supabase Cron documentation](https://supabase.com/docs/guides/cron).

Regenerate the script with `node tools/prepare_setup.mjs` after adding a migration; the Python wrapper uses the same generator. The three retired historical data operations are excluded from both the setup and the individual migration files; their required schema and functions remain. See [the baseline and history runbook](FRESH_DATABASE_BASELINE.md).

For later upgrades, review new migration SQL, verify history, and dry-run against the intended project before an approved push. Do not rerun the combined setup on an existing installation. Use the intended project reference, not a copied production command:

```sh
supabase login
supabase link --project-ref <intended-project-ref>
supabase migration list --remote
supabase db push --dry-run
```

CLI login/password prompts stay on your machine. Never send them through chat.

## 2. Enable Google sign-in (start with web)

1. Open [Google Cloud Console](https://console.cloud.google.com/) and select or create a project.
2. In **Google Auth Platform**, configure branding as **SJ E-Learning**, choose the intended audience and add your own Google accounts as test users while the app is in testing.
3. Create an OAuth client of type **Web application**. Add these JavaScript origins for local testing:
   - `http://localhost:5173`
   - `http://127.0.0.1:5173`
4. Set its authorised redirect URI to:

   ```text
   https://ptlrqrppximlfjbhrghs.supabase.co/auth/v1/callback
   ```

5. Copy the **Web client ID**. Put it in `config/dev.json` as `GOOGLE_WEB_CLIENT_ID`. You can send this public ID to me to wire it up.
6. In Supabase **Authentication → Sign In / Providers → Google**, enable Google. Paste the Web client ID and its client secret there. **Keep the client secret in Supabase; do not put it in the app or chat.** If adding multiple platform IDs, put the web ID first.
7. In Supabase **Authentication → URL Configuration**, use `http://localhost:5173` as the development Site URL and add these redirect URLs:
   - `http://localhost:5173`
   - `http://127.0.0.1:5173`
   - `com.sjelearning.quiz://login-callback/`
8. Disable unwanted sign-in providers, including email/password and anonymous sign-in, in the dashboard. The app implements Google only.

The app requests Google identity only. Web uses Supabase browser OAuth; Android uses Google's native account picker and passes the Google tokens to Supabase Auth. The legacy Android callback may remain in the allowlist, but the native flow does not use it. Provider setup reference: [Supabase Google sign-in](https://supabase.com/docs/guides/auth/social-sign-in/auth-google).

Run:

```sh
flutter run -d chrome --web-port 5173 --dart-define-from-file=config/dev.json
```

Sign in with Google, complete the mandatory name and mobile number, and confirm Home opens. Signing in as `badushamc312@gmail.com` should also show the **Admin** tab. Test a second account with the same phone: it should be rejected.

## 3. Android Google sign-in

Register an Android OAuth client for the actual package name `in.sjacademy.quiz_arena` and the signing certificate SHA-1. The existing Web OAuth client ID is passed as `serverClientId` and must remain in Supabase's Google provider settings. See [Android sign-in setup](ANDROID_GOOGLE_SIGNIN.md). No Firebase Auth is used.

```sh
flutter run --dart-define-from-file=config/dev.json
flutter build apk --debug --dart-define-from-file=config/dev.json
```

## 4. iOS (when needed)

Before building for iOS, configure its app callback URL scheme and allow it in Supabase Auth redirect URLs. Verify the browser returns to the iOS app after Google sign-in.

## 5. Define admins directly in Supabase

Open **Table Editor → admin_users → Insert row**:

| Field | Value |
| --- | --- |
| `email` | Staff member's Google email, lowercase |
| `role` | `viewer`, `editor`, or `super_admin` |
| `is_active` | `true` |
| `user_id` | Leave blank; linked on their first sign-in |

`viewer` reads admin pages; `editor` manages learning content; `super_admin` also manages staff and settings. Set `is_active = false` to revoke access. Server checks apply immediately; the app refreshes the displayed role when resumed. Super admins can also do this under **Admin → Users & roles**.

The initial SQL seeds your requested email. There is no service-role key or admin email allow-list in the Flutter client.

## 6. Edge Functions and Realtime

With Supabase CLI authenticated locally:

```sh
supabase functions deploy start_bot_match --project-ref ptlrqrppximlfjbhrghs
supabase functions deploy delete_account --project-ref ptlrqrppximlfjbhrghs
```

Both handlers validate the bearer token using Supabase Auth. Account deletion uses the service-role credential only inside the Edge Function. Hosted Supabase supplies its standard server environment variables.

The app's bot fallback also has a guarded direct RPC, so it works without the optional Edge wrapper. Game advancement is handled by the database Cron engine. `match_tick` is an optional server-only recovery endpoint; configure `MATCH_TICK_SECRET` as an Edge secret before deploying it, and never expose that secret to the app.

Private Realtime channels are used for match events. Keep **Allow public access** disabled in Realtime settings. The migration installs a membership-based receive policy and no client broadcast permission. [Realtime authorisation reference](https://supabase.com/docs/guides/realtime/authorization).

## 7. Before release

Use separate projects/configs for staging and production. Review [BUILD_STATUS.md](BUILD_STATUS.md), import reviewed questions, complete the outstanding features, configure real Android signing, and verify on two physical phones. Do not publish the debug build as a production release.

## Player pictures (upgrading an existing project)

For existing projects, compare installed schema and recorded history before applying any upgrade; do not replay historical SQL manually. Fresh installations use the guarded combined setup. Gallery thumbnails are stored privately in Postgres and require no Storage bucket, anonymous policies or service key. No OAuth settings change.

## Release signing (Android)

Create an upload keystore once and keep it outside git:

```bash
keytool -genkey -v -keystore ~/sj-upload.jks -keyalg RSA -keysize 2048 -validity 10000 -alias upload
```

Then create `android/key.properties` (git-ignored) with `storeFile`, `storePassword`, `keyAlias` and `keyPassword`.
`flutter build appbundle --release` signs with it. Without that file the build falls back to debug signing and must not be published.
Register the release SHA-1 as an Android OAuth client in Google Cloud, or native sign-in fails in the release build.
