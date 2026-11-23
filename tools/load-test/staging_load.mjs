// Load test for the live 1v1 battle flow. It plays real matches end to end
// through the same RPCs and Realtime channels the app uses.
//
// RUN ONLY AGAINST A STAGING PROJECT. It creates throwaway users and many
// matches. See README.md for setup. Nothing here runs unless every guard passes.
import { createClient } from '@supabase/supabase-js';
import { randomBytes } from 'node:crypto';
import assert from 'node:assert/strict';
import pg from 'pg';
import WebSocket from 'ws';

// ---------- statistics (unit-tested by --selftest) ----------
export function percentile(values, p) {
  if (!values.length) return null;
  const sorted = [...values].sort((a, b) => a - b);
  const rank = Math.min(sorted.length - 1, Math.max(0, Math.ceil((p / 100) * sorted.length) - 1));
  return Math.round(sorted[rank]);
}
export function summarize(values) {
  return {
    n: values.length,
    p50: percentile(values, 50),
    p95: percentile(values, 95),
    p99: percentile(values, 99),
    max: values.length ? Math.round(Math.max(...values)) : null,
  };
}

if (process.argv.includes('--selftest')) {
  assert.equal(percentile([], 50), null);
  assert.equal(percentile([5], 99), 5);
  assert.equal(percentile([1, 2, 3, 4, 5, 6, 7, 8, 9, 10], 50), 5);
  assert.equal(percentile([1, 2, 3, 4, 5, 6, 7, 8, 9, 10], 95), 10);
  assert.deepEqual(summarize([10, 20, 30]), { n: 3, p50: 20, p95: 30, p99: 30, max: 30 });
  console.log('selftest passed');
  process.exit(0);
}

// ---------- configuration and safety guards ----------
const env = (name, fallback) => process.env[name] ?? fallback;
const url = env('SUPABASE_URL');
const anonKey = env('SUPABASE_ANON_KEY');
const serviceKey = env('SUPABASE_SERVICE_ROLE_KEY');
const matches = Number(env('LOAD_MATCHES', 50));
const rampSeconds = Number(env('LOAD_RAMP_SECONDS', 20));
const answerMinMs = Number(env('LOAD_ANSWER_MIN_MS', 1500));
const answerMaxMs = Number(env('LOAD_ANSWER_MAX_MS', 8000));
const dropRate = Number(env('LOAD_DROP_RATE', 0.15)); // chance a bot skips a round, so some rounds run to their deadline
const cleanup = env('LOAD_CLEANUP', '1') !== '0';
const maxRunSeconds = Number(env('LOAD_MAX_RUN_SECONDS', 600));
const heartbeatMs = 4000;

function fail(message) {
  console.error(`\nRefusing to run: ${message}\n`);
  process.exit(2);
}
// Bots are created either with the service-role key (admin API) or, when that is
// not set, directly in Postgres using PGHOST/PGPORT/PGUSER/PGPASSWORD.
const sqlMode = !serviceKey && !!env('PGHOST');
if (!url || !anonKey || (!serviceKey && !sqlMode)) {
  fail('set SUPABASE_URL, SUPABASE_ANON_KEY and either SUPABASE_SERVICE_ROLE_KEY or PGHOST/PGPORT/PGUSER/PGPASSWORD.');
}
const host = new URL(url).hostname;
const ref = host.split('.')[0];
if (ref === 'ptlrqrppximlfjbhrghs') fail('Production project is permanently denied by this test tool.');
if (env('LOAD_CONFIRM_STAGING_REF') !== ref) {
  fail(`set LOAD_CONFIRM_STAGING_REF=${ref} to confirm "${host}" is a staging project, not production.`);
}
if (!Number.isInteger(matches) || matches < 1 || matches > 500) fail('LOAD_MATCHES must be 1 to 500.');
const bots = matches * 2;
if (bots > 190) {
  console.warn(`Warning: ${bots} bots open ${bots} Realtime connections; the free tier allows about 200. Expect connection errors above that.`);
}

// ---------- measurements ----------
const metrics = {
  submitMs: [], heartbeatMs: [], stateMs: [], joinMs: [], matchWaitMs: [],
  roundEndLateMs: [], eventToStateMs: [],
  broadcasts: 0, missedBroadcasts: 0, expectedBroadcasts: 0,
  errors: new Map(), completed: 0, abandoned: 0, unfinished: 0, matchesSeen: new Set(),
  submits: 0, answerRetriesNeeded: 0,
};
const countError = (where, e) => {
  const key = `${where}: ${String(e?.message ?? e).slice(0, 80)}`;
  metrics.errors.set(key, (metrics.errors.get(key) ?? 0) + 1);
};
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const timed = async (bucket, fn) => {
  const t = performance.now();
  try { return await fn(); } finally { bucket.push(performance.now() - t); }
};
const subscribed = channel => new Promise((resolve,reject) => {
  const timer=setTimeout(()=>reject(new Error('Realtime subscription timed out')),20000);
  channel.subscribe((status,error)=>{
    if(status==='SUBSCRIBED') {clearTimeout(timer);resolve();}
    else if(['CHANNEL_ERROR','TIMED_OUT','CLOSED'].includes(status)) {clearTimeout(timer);reject(new Error(`Realtime subscription ${status}: ${error?.message??'no detail'}`));}
  });
});

// ---------- setup: throwaway users ----------
const runId = randomBytes(4).toString('hex');
const admin = sqlMode ? null : createClient(url, serviceKey, { auth: { persistSession: false, autoRefreshToken: false } });
const db = sqlMode ? new pg.Client({ host: env('PGHOST'), port: Number(env('PGPORT', 5432)), user: env('PGUSER'), password: env('PGPASSWORD'), database: env('PGDATABASE', 'postgres'), ssl: { rejectUnauthorized: false } }) : null;
if (db) await db.connect();
const password = randomBytes(12).toString('base64url');
const createdIds = [];

function botPhone(index) {
  // Indian mobile numbers are required and must be unique.
  return `+91${6 + (index % 4)}${String(runId.charCodeAt(0) * 1000 + index).padStart(9, '0').slice(-9)}`;
}

async function createBot(index) {
  const email = `loadtest-${runId}-${index}@example.invalid`;
  const phone = botPhone(index);
  if (sqlMode) {
    const id = (await db.query('select gen_random_uuid() id')).rows[0].id;
    // Token columns must be empty strings, not NULL, or the auth server rejects the row.
    await db.query(`insert into auth.users(instance_id,id,aud,role,email,encrypted_password,email_confirmed_at,
        raw_app_meta_data,raw_user_meta_data,created_at,updated_at,confirmation_token,recovery_token,email_change_token_new,email_change)
      values('00000000-0000-0000-0000-000000000000',$1,'authenticated','authenticated',$2,extensions.crypt($3,extensions.gen_salt('bf')),now(),
        '{"provider":"email","providers":["email"]}','{}',now(),now(),'','','','')`, [id, email, password]);
    await db.query(`insert into auth.identities(id,provider_id,user_id,identity_data,provider,last_sign_in_at,created_at,updated_at)
      values(gen_random_uuid(),$1::text,$1::uuid,jsonb_build_object('sub',$1::text,'email',$2::text,'email_verified',true),'email',now(),now(),now())`, [id, email]);
    await db.query('update public.profiles set full_name=$2,phone=$3,profile_completed=true where id=$1', [id, `Load bot ${index}`, phone]);
    createdIds.push(id);
    return { email, id };
  }
  const { data, error } = await admin.auth.admin.createUser({ email, password, email_confirm: true });
  if (error) throw error;
  createdIds.push(data.user.id);
  const { error: profileError } = await admin.from('profiles')
    .update({ full_name: `Load bot ${index}`, phone, profile_completed: true })
    .eq('id', data.user.id);
  if (profileError) throw profileError;
  return { email, id: data.user.id };
}

// ---------- one bot ----------
async function playBot(bot, index, deadline) {
  const client = createClient(url, anonKey, {
    auth: { persistSession: false, autoRefreshToken: true },
    realtime: { transport: WebSocket },
  });
  // Auth throttles bursts of sign-ins from one IP, so spread them out and back off on 429.
  await sleep(index * 150);
  let signInError;
  for (let attempt = 0; attempt < 6; attempt++) {
    ({ error: signInError } = await client.auth.signInWithPassword({ email: bot.email, password }));
    if (!signInError || signInError.status !== 429) break;
    await sleep(2000 * (attempt + 1));
  }
  if (signInError) throw new Error(`sign-in (${signInError.status ?? '?'} ${signInError.code ?? ''}): ${signInError.message}`);
  const device = randomBytes(8).toString('hex');
  const rpc = async (name, params) => {
    const { data, error } = await client.rpc(name, params);
    if (error) throw new Error(error.message || error.code);
    return data;
  };

  // Join and wait for a match; Realtime is the fast path, polling the fallback.
  let matchId = null;
  const userChannel = client.channel(`user:${bot.id}`, { config: { private: true } });
  userChannel.on('broadcast', { event: 'match_found' }, ({ payload }) => { matchId ??= payload?.match_id; });
  await subscribed(userChannel);
  await sleep((index / bots) * rampSeconds * 1000);
  const joinedAt = performance.now();
  const first = await timed(metrics.joinMs, () => rpc('join_matchmaking'));
  matchId ??= first?.match_id;
  while (!matchId && Date.now() < deadline) {
    await sleep(4000);
    const status = await rpc('join_matchmaking');
    matchId ??= status?.match_id;
  }
  if (!matchId) throw new Error('never matched');
  metrics.matchWaitMs.push(performance.now() - joinedAt);
  metrics.matchesSeen.add(matchId);
  await client.removeChannel(userChannel);

  // In the match: subscribe, heartbeat, answer.
  const seen = { question_start: new Map(), question_result: new Map(), match_end: new Map() };
  const channel = client.channel(`match:${matchId}`, { config: { private: true } });
  let lastEventAt = 0;
  for (const event of ['question_start', 'question_result', 'opponent_answered', 'match_end']) {
    channel.on('broadcast', { event }, ({ payload }) => {
      metrics.broadcasts += 1;
      lastEventAt = performance.now();
      const key = payload?.question_index ?? 'end';
      seen[event]?.set(key, performance.now());
    });
  }
  await subscribed(channel);

  let offset = 0; // server minus local, best (shortest round trip) sample
  let bestRtt = Infinity;
  let state = null;
  let answeredIndex = -1;
  let lastPhaseKey = '';
  const sync = (sent, received, serverNow) => {
    const rtt = received - sent;
    if (rtt < bestRtt) {
      bestRtt = rtt;
      // Wall-clock time at the midpoint of the request, versus the server's clock.
      const midpoint = Date.now() - (performance.now() - sent) + rtt / 2;
      offset = new Date(serverNow).getTime() - midpoint;
    }
  };
  const fetchState = async () => {
    const sent = performance.now();
    const next = await timed(metrics.stateMs, () => rpc('get_match_state', { match_id: matchId, device_id: device }));
    sync(sent, performance.now(), next.server_now);
    return next;
  };

  const observe = (next) => {
    const key = `${next.status}:${next.phase}:${next.question_index}`;
    if (key !== lastPhaseKey) {
      // A phase change the poll saw: did a broadcast announce it first?
      const event = next.phase === 'question' ? 'question_start' : next.phase === 'result' ? 'question_result' : null;
      if (event && lastPhaseKey) {
        metrics.expectedBroadcasts += 1;
        const arrived = seen[event].get(next.question_index);
        if (arrived === undefined) metrics.missedBroadcasts += 1;
        else metrics.eventToStateMs.push(Math.max(0, performance.now() - arrived));
      }
      if (next.phase === 'result' && state?.question?.deadline_at) {
        const late = Date.now() + offset - new Date(state.question.deadline_at).getTime();
        // Only rounds that ran to their deadline say anything about tick speed.
        if (late > -250 && late < 15000 && (state.answered?.length ?? 0) < 2) metrics.roundEndLateMs.push(Math.max(0, late));
      }
      lastPhaseKey = key;
    }
    state = next;
  };

  const answer = async (next) => {
    if (answeredIndex === next.question_index) return;
    answeredIndex = next.question_index;
    if (Math.random() < dropRate) return; // simulates a player who never answers
    const options = next.question?.options ?? [];
    if (!options.length) return;
    const delay = answerMinMs + Math.random() * (answerMaxMs - answerMinMs);
    await sleep(delay);
    const option = options[Math.floor(Math.random() * options.length)].id;
    metrics.submits += 1;
    for (let attempt = 0; attempt < 2; attempt++) {
      try {
        await timed(metrics.submitMs, () => rpc('submit_answer', {
          match_id: matchId, question_index: next.question_index, option_id: option, device_id: device,
        }));
        return;
      } catch (e) {
        if (String(e.message).includes('TIME_UP')) return;
        if (attempt === 0) metrics.answerRetriesNeeded += 1;
        else countError('submit_answer', e);
      }
    }
  };

  const heartbeat = setInterval(async () => {
    try {
      const sent = performance.now();
      const beat = await timed(metrics.heartbeatMs, () => rpc('heartbeat_match', { match_id: matchId, device_id: device }));
      sync(sent, performance.now(), beat.server_now);
      if (!state || beat.question_index !== state.question_index || beat.phase !== state.phase || beat.status !== state.status) {
        observe(await fetchState());
      }
    } catch (e) { countError('heartbeat', e); }
  }, heartbeatMs);

  try {
    observe(await fetchState());
    while (Date.now() < deadline) {
      if (['completed', 'abandoned'].includes(state.status)) break;
      if (state.phase === 'question') void answer(state);
      // Realtime normally wakes this loop early; this is only the safety net.
      const woke = lastEventAt;
      for (let waited = 0; waited < 3000 && lastEventAt === woke; waited += 100) await sleep(100);
      observe(await fetchState());
    }
    if (state.status === 'completed') metrics.completed += 1;
    else if (state.status === 'abandoned') metrics.abandoned += 1;
    else metrics.unfinished += 1;
  } finally {
    clearInterval(heartbeat);
    await client.removeChannel(channel);
    await client.auth.signOut();
  }
}

// ---------- run ----------
async function main() {
  console.log(`Staging project ${ref}: ${matches} matches (${bots} bots), run ${runId}`);
  const startedAt = Date.now();
  const deadline = startedAt + maxRunSeconds * 1000;
  const players = [];
  // One SQL connection handles one statement at a time; the admin API can run in parallel.
  const parallel = sqlMode ? 1 : 10;
  for (let i = 0; i < bots; i += parallel) {
    const batch = await Promise.all(Array.from({ length: Math.min(parallel, bots - i) }, (_, k) => createBot(i + k)));
    players.push(...batch);
  }
  console.log(`Created ${players.length} bots in ${((Date.now() - startedAt) / 1000).toFixed(1)}s. Playing…`);
  const playStart = Date.now();
  const results = await Promise.allSettled(players.map((bot, i) => playBot(bot, i, deadline)));
  results.forEach((r) => r.status === 'rejected' && countError('bot', r.reason));
  report((Date.now() - playStart) / 1000);
}

function report(seconds) {
  const rows = {
    'join_matchmaking call ms': summarize(metrics.joinMs),
    'queue wait until matched ms': summarize(metrics.matchWaitMs),
    'submit_answer ms': summarize(metrics.submitMs),
    'heartbeat_match ms': summarize(metrics.heartbeatMs),
    'get_match_state ms': summarize(metrics.stateMs),
    'broadcast -> state seen ms': summarize(metrics.eventToStateMs),
    'round end after deadline ms (tick lag)': summarize(metrics.roundEndLateMs),
  };
  console.log(`\n=== Result after ${seconds.toFixed(0)}s ===`);
  console.table(rows);
  const missRate = metrics.expectedBroadcasts ? (100 * metrics.missedBroadcasts) / metrics.expectedBroadcasts : 0;
  console.log({
    matches_started: metrics.matchesSeen.size,
    bots_completed: metrics.completed, bots_abandoned: metrics.abandoned, bots_unfinished: metrics.unfinished,
    broadcasts_received: metrics.broadcasts,
    missed_broadcasts: `${metrics.missedBroadcasts}/${metrics.expectedBroadcasts} (${missRate.toFixed(1)}%)`,
    answers_sent: metrics.submits, answers_needing_retry: metrics.answerRetriesNeeded,
  });
  if (metrics.errors.size) {
    console.log('\nErrors:');
    for (const [key, count] of [...metrics.errors].sort((a, b) => b[1] - a[1])) console.log(`  ${count}x ${key}`);
  }
  // Pass/fail thresholds a launch should meet. Adjust deliberately, not to pass.
  const problems = [];
  const submit = summarize(metrics.submitMs);
  if (submit.p95 !== null && submit.p95 > 1500) problems.push(`submit_answer p95 ${submit.p95} ms > 1500`);
  const lag = summarize(metrics.roundEndLateMs);
  if (lag.p95 !== null && lag.p95 > 2500) problems.push(`tick lag p95 ${lag.p95} ms > 2500`);
  if (missRate > 5) problems.push(`missed broadcasts ${missRate.toFixed(1)}% > 5%`);
  if (metrics.abandoned > 0) problems.push(`${metrics.abandoned} bots in abandoned matches`);
  if (metrics.unfinished > 0) problems.push(`${metrics.unfinished} bots did not finish`);
  if (metrics.errors.size) problems.push(`${[...metrics.errors.values()].reduce((a, b) => a + b, 0)} errors`);
  console.log(problems.length ? `\nFAIL\n- ${problems.join('\n- ')}` : '\nPASS');
  process.exitCode = problems.length ? 1 : 0;
}

async function removeBots() {
  if (!cleanup || !createdIds.length) return;
  if (sqlMode) {
    try {
      // Matches and answers reference the profiles; remove the bots' data first.
      const mine = `select id from public.matches where player1_id=any($1::uuid[]) or player2_id=any($1::uuid[])`;
      await db.query('begin');
      await db.query(`delete from public.match_answers where match_id in (${mine})`, [createdIds]);
      await db.query(`delete from public.matches where id in (${mine})`, [createdIds]);
      await db.query('delete from auth.users where id=any($1::uuid[])', [createdIds]);
      await db.query('commit');
      console.log(`Cleanup: removed ${createdIds.length} bot users and their matches.`);
    } catch (e) {
      await db.query('rollback').catch(() => {});
      console.log(`Cleanup failed (${e.message}); delete users with email like loadtest-${runId}-%.`);
    }
    await db.end().catch(() => {});
    return;
  }
  let removed = 0;
  for (const id of createdIds) {
    const { error } = await admin.auth.admin.deleteUser(id);
    if (!error) removed += 1;
  }
  console.log(`Cleanup: removed ${removed}/${createdIds.length} bot users` +
    (removed < createdIds.length ? ` (delete the rest by email prefix loadtest-${runId}-)` : '.'));
}

process.on('SIGINT', async () => { await removeBots(); process.exit(130); });
try { await main(); } catch (e) { console.error(e); process.exitCode = 1; } finally { await removeBots(); }
process.exit(process.exitCode ?? 0);
