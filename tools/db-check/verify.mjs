import { PGlite } from '@electric-sql/pglite';
import { readFile, readdir } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import assert from 'node:assert/strict';
import {openHostedHarness} from './hosted-harness.mjs';
const root=fileURLToPath(new URL('../../',import.meta.url));
const hosted=process.env.SJ_DISPOSABLE_SUPABASE_CONFIG;
const db=hosted?await openHostedHarness(hosted,{observeBroadcasts:true}):new PGlite();
try {
if(!hosted) await db.exec(`create role anon; create role authenticated; create role service_role bypassrls;
create schema auth; create schema realtime;
create table auth.users(id uuid primary key,email text,email_confirmed_at timestamptz,raw_user_meta_data jsonb default '{}',raw_app_meta_data jsonb default '{}');
create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid $$;
grant usage on schema auth,realtime to authenticated; grant execute on function auth.uid() to authenticated;
create table realtime.messages(id int,topic text,payload jsonb,inserted_at timestamp default (now() at time zone 'utc')); alter table realtime.messages enable row level security;
create function realtime.topic() returns text language sql stable as $$ select current_setting('realtime.topic',true) $$;
create table realtime.sent(topic text,event text,payload jsonb);
create function realtime.send(payload jsonb,event text,topic text,private boolean) returns void language sql as $$ insert into realtime.sent values(topic,event,payload) $$;`);
if(!hosted) for(const f of (await readdir(root+'supabase/migrations')).sort()) {
 if(f.includes('scheduler')) continue; // pg_cron needs the actual Supabase server; never mock its execution.
 // Legacy gameplay fixtures deliberately create dozens of games/player/day.
 // Test the existing rules first, then test the limit and coins as upgrades below.
 if(f==='202612040044_daily_match_limit.sql'||f==='202612120047_match_coins.sql'||f==='202612140050_mixed_battles.sql'||f==='202612230051_twenty_second_rounds.sql') continue;
 try { await db.exec(await readFile(root+'supabase/migrations/'+f,'utf8')); console.log('Migration OK:',f); }
 catch(e) {console.error('MIGRATION FAILED:',f,e.message); process.exit(1);}
}
if(!hosted) try { await db.exec(await readFile(root+'supabase/seed.sql','utf8')); } catch(e) {console.error('SEED FAILED:',e.message);process.exit(1);}
console.log('Seed OK');
assert.equal((await db.query('select count(*)::int n from public.questions')).rows[0].n,0,'fresh installations must have an empty question bank');
assert.deepEqual((await db.query("select c.slug,count(*)::int n from public.subtopics s join public.categories c on c.id=s.category_id where s.is_active group by c.slug order by c.slug")).rows,
  [{slug:'english',n:13},{slug:'general-awareness',n:10},{slug:'quant',n:14},{slug:'reasoning',n:13}]);
// Test-only content. The shipped seed stays empty until staff add questions.
const fixtures=[];
for(const slug of ['quant','reasoning','general-awareness','english']) {
 const category=(await db.query('select c.id,s.id topic from public.categories c join public.subtopics s on s.category_id=c.id where c.slug=$1 and s.is_active order by s.sort_order limit 1',[slug])).rows[0];
 for(let n=0;n<40;n++) {
  fixtures.push(`insert into public.questions(category_id,subtopic_id,question_text,difficulty,time_limit_seconds,explanation,status)
    values('${category.id}','${category.topic}','Local test ${slug} ${n}?','${['easy','medium','hard'][n%3]}',15,'Test explanation','published') returning id`);
 }
}
for(const statement of fixtures) {
 await db.exec('begin');
 const id=(await db.query(statement)).rows[0].id;
 await db.query(`insert into public.question_options(question_id,option_text,is_correct,sort_order)
   values($1,'A',true,0),($1,'B',false,1),($1,'C',false,2),($1,'D',false,3)`,[id]);
 await db.exec('commit');
}
const ids=['11111111-1111-4111-8111-111111111111','22222222-2222-4222-8222-222222222222','33333333-3333-4333-8333-333333333333','44444444-4444-4444-8444-444444444444'];
const googlePicture='https://lh3.googleusercontent.com/a/test-avatar';
for(let i=0;i<ids.length;i++) await db.query(`insert into auth.users(id,email,email_confirmed_at,raw_app_meta_data,raw_user_meta_data) values($1,$2,now(),'{"provider":"google"}',$3)`,[ids[i],i===2?'badushamc312@gmail.com':`student${i}@example.com`,i===3?{picture:googlePicture}:{}]);
let tests=0;
async function test(name,fn) { try {await fn(); console.log('PASS',name);tests++;} catch(e) {console.error('FAIL',name,e.message, e.where ?? '');throw e;} }
async function asUser(i,fn) {
 await db.exec(`set role authenticated; set request.jwt.claim.sub='${ids[i]}';`);
 let failure;
 try {return await fn();}
 catch(error) {failure=error;throw error;}
 finally {try {await db.exec('reset role;');} catch(error) {if(!failure) throw error;}}
}
async function q(sql,params=[]) {return (await db.query(sql,params)).rows;}
async function rejects(fn,pattern) {await assert.rejects(fn,pattern);}
if(!hosted) {
await test('Google picture metadata becomes the new learner avatar',async()=>{
 assert.equal((await q('select avatar_url from public.profiles where id=$1',[ids[3]]))[0].avatar_url,googlePicture);
});
await test('Unfinished profiles cannot start a game',()=>asUser(0,()=>rejects(()=>q('select public.start_practice()'),/PROFILE_REQUIRED/)));
for(let i=0;i<3;i++) await asUser(i,()=>q('select public.complete_profile($1,$2)',[`Student ${i}`,`+91987654321${i}`]));
await test('New players start at zero trophies and cannot edit them',async()=>{
 assert.deepEqual((await q('select trophies from public.profiles where id=$1',[ids[0]]))[0],{trophies:0});
 await asUser(0,()=>rejects(()=>q('update public.profiles set trophies=100'),/can only be updated to DEFAULT|permission denied/i));
 assert.equal(Number((await asUser(0,()=>q("select metric from jsonb_to_recordset(public.get_leaderboard('all_time')->'rows') as x(id uuid,metric numeric) where id=$1",[ids[0]])))[0].metric),0);
});
await test('Duplicate phone numbers rejected',()=>asUser(3,()=>rejects(()=>q("select public.complete_profile('Duplicate Student','+919876543210')"),/PHONE_IN_USE/)));
await test('Invalid phone and short names rejected',()=>asUser(3,async()=>{
 await rejects(()=>q("select public.complete_profile('A','+919876543219')"),/INVALID_NAME/);
 await rejects(()=>q("select public.complete_profile('Student','+911234567890')"),/INVALID_PHONE/);
}));
await test('Students cannot read correct answers or question snapshots',()=>asUser(0,async()=>{
 await rejects(()=>q('select is_correct from public.question_options'),/permission denied/);
 await rejects(()=>q('select snapshot from public.match_questions'),/permission denied/);
 await rejects(()=>q('select * from public.bot_plans'),/permission denied/);
}));
await test('Students cannot modify rating or read another phone',()=>asUser(0,async()=>{
 await rejects(()=>q('update public.profiles set rating=9999'),/permission denied/);
 await rejects(()=>q('update public.profiles set xp=9999'),/permission denied/);
 assert.equal((await q('select id,phone from public.profiles where id=$1',[ids[1]])).length,0);
}));
await test('Balanced XP thresholds and existing player totals remain intact',async()=>{
 for(const [xp,level] of [[0,1],[99,1],[100,2],[249,2],[250,3],[449,3],[450,4],[699,4],[700,5]])
  assert.equal((await q('select sj_private.level_for_xp($1) level',[xp]))[0].level,level);
 await q('begin');
 try {
  await q('update public.profiles set xp=249,level=3,rating=123 where id=$1',[ids[0]]);
  await q('update public.profiles set level=sj_private.level_for_xp(xp) where id=$1',[ids[0]]);
  assert.deepEqual((await q('select xp,level,trophies from public.profiles where id=$1',[ids[0]]))[0],
   {xp:249,level:2,trophies:123});
 } finally { await q('rollback'); }
});
await test('Seeded admin recognized; normal account rejected',async()=>{
 assert.equal((await asUser(2,()=>q('select public.get_my_role() role')))[0].role,'super_admin');
 assert.equal((await asUser(0,()=>q('select public.get_my_role() role')))[0].role,'student');
 await asUser(0,()=>rejects(()=>q('select public.admin_dashboard()'),/ADMIN_REQUIRED/));
});
await test('Role revocation immediately denies privileged RPC',async()=>{
 await q("update public.admin_users set is_active=false where email='badushamc312@gmail.com'");
 await asUser(2,()=>rejects(()=>q('select public.admin_dashboard()'),/ADMIN_REQUIRED/));
 await q("update public.admin_users set is_active=true where email='badushamc312@gmail.com'");
});
let practice;
await test('Practice start strips answer key and explanation',async()=>{
 practice=(await asUser(0,()=>q('select public.start_practice() data')))[0].data;
 assert.equal(practice.question.correct_option_id,undefined);assert.equal(practice.question.explanation,undefined);
});
await test('First practice answer wins, retries idempotent; future question denied',async()=>{
 const params=[practice.attempt_id,0,practice.question.options[0].id];
 const first=(await asUser(0,()=>q('select public.submit_practice_answer($1,$2,$3) data',params)))[0].data;
 const second=(await asUser(0,()=>q('select public.submit_practice_answer($1,$2,$3) data',[...params.slice(0,2),practice.question.options[1].id])))[0].data;
 assert.deepEqual(first,second);
 await asUser(0,()=>rejects(()=>q('select public.get_practice_question($1,3)',[practice.attempt_id]),/QUESTION_NOT_ACTIVE/));
 await asUser(1,()=>rejects(()=>q('select public.get_practice_question($1,1)',[practice.attempt_id]),/ATTEMPT_NOT_FOUND/));
 await asUser(0,()=>q('select public.get_practice_question($1,1)',[practice.attempt_id]));
});
await test('Score caps, grace period floor and final double',async()=>{
 assert.equal((await q('select sj_private.score(true,0,15) s'))[0].s,20);
 assert.equal((await q('select sj_private.score(true,15500,15) s'))[0].s,10);
 assert.equal((await q('select sj_private.score(false,0,15,true) s'))[0].s,0);
 assert.equal((await q('select sj_private.score(true,0,15,true) s'))[0].s,40);
});
let mid;
await test('Two humans match exactly once and answer keys stay hidden',async()=>{
 const first=(await asUser(0,()=>q('select public.join_matchmaking() data')))[0].data;
 assert.equal(first.match_id,null);
 const second=(await asUser(1,()=>q('select public.join_matchmaking() data')))[0].data;
 mid=second.match_id;assert.ok(mid);
 const again=(await asUser(0,()=>q('select public.join_matchmaking() data')))[0].data;
 assert.equal(again.match_id,mid);
 assert.equal((await q('select count(*)::int c from public.matchmaking_queue'))[0].c,0);
 await asUser(2,()=>rejects(()=>q('select public.get_match_state($1)',[mid]),/MATCH_NOT_FOUND/));
 await q("update public.matches set next_tick_at=now()-interval '1 second' where id=$1",[mid]);
 await q('select sj_private.tick_match($1)',[mid]);
 const state=(await asUser(0,()=>q('select public.get_match_state($1) data',[mid])))[0].data;
 assert.equal(state.question.correct_option_id,undefined);assert.equal(state.result,null);
 assert.equal(state.question.subject_name,'Quantitative Aptitude');
});
const photoFixture='iVBORw0KGgoAAAANSUhEUgAAAMAAAADACAAAAAB3tzPbAAAAO0lEQVR4nO3BMQEAAADCoPVPbQ0PoAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAgHcDkMAAAZ1kLtkAAAAASUVORK5CYII=';
const savePortrait=(i,portrait,data=null)=>asUser(i,()=>q('select public.save_profile_portrait($1,$2,$3,$4)',[`Student ${i}`,`+91987654321${i}`,portrait,data]));
const readPhoto=(i,photo,match=null)=>asUser(i,async()=>(await q('select public.get_player_photo($1,$2) data',[photo,match]))[0].data);
await test('Signed-in learners can see gallery portraits without exposing bytes in match polls',async()=>{
 await savePortrait(0,'gallery',photoFixture);
 const state=(await asUser(1,()=>q('select public.get_match_state($1) data',[mid])))[0].data;
 const ref=state.players.find(p=>p.id===ids[0]).avatar_url;
 assert.match(ref,/^photo:/);assert.ok(!JSON.stringify(state).includes(photoFixture));
 const key=ref.slice(6);
 assert.equal(await readPhoto(0,key),photoFixture); assert.equal(await readPhoto(1,key,mid),photoFixture);
 assert.equal(await readPhoto(2,key,mid),photoFixture);assert.equal(await readPhoto(1,key),photoFixture);
 await q('set role anon');
 try { await rejects(()=>q('select public.get_player_photo($1)',[key]),/permission denied/); }
 finally { await q('reset role'); }
 await savePortrait(0,'preset:curie');assert.equal(await readPhoto(0,key),null);
});
await test('Google picture references reach matches and leaderboards',async()=>{
 const google=googlePicture;
 await q('update public.profiles set avatar_url=$1 where id=$2',[google,ids[0]]);
 const state=(await asUser(1,()=>q('select public.get_match_state($1) data',[mid])))[0].data;
 assert.equal(state.players.find(p=>p.id===ids[0]).avatar_url,google);
 const board=(await asUser(1,()=>q("select public.get_leaderboard('weekly') data")))[0].data.rows;
 assert.equal(board.find(p=>p.id===ids[0]).avatar_url,google);
 await q("update public.profiles set avatar_url='preset:curie' where id=$1",[ids[0]]);
});
await test('Leaderboard returns identities and versions in one ranked response',async()=>{
 const before=(await q('select avatar_revision from public.profiles where id=$1',[ids[0]]))[0].avatar_revision;
 await q("update public.profiles set avatar_url='preset:curie' where id=$1",[ids[0]]);
 assert.equal((await q('select avatar_revision from public.profiles where id=$1',[ids[0]]))[0].avatar_revision,before);
 await q("update public.profiles set avatar_url='preset:einstein' where id=$1",[ids[0]]);
 const board=(await asUser(0,()=>q("select public.get_leaderboard('all_time') data")))[0].data.rows;
 const mine=board.find(row=>row.id===ids[0]);
 assert.equal(mine.avatar_url,'preset:einstein');
 assert.equal(mine.avatar_revision,before+1);
 assert.equal(mine.full_name,'Student 0');
 assert.ok(board.every(row=>Number.isInteger(row.rank)&&typeof row.full_name==='string'&&'avatar_url' in row));
 await q("update public.profiles set avatar_url='preset:curie' where id=$1",[ids[0]]);
});
await test('Bad portraits roll back profile changes and originals are not retained after deletion',async()=>{
 await asUser(0,()=>rejects(()=>q("select public.save_profile_portrait('Changed Name','+919876543210','gallery','invalid!')"),/invalid|INVALID/i));
 assert.equal((await q('select full_name from public.profiles where id=$1',[ids[0]]))[0].full_name,'Student 0');
 await savePortrait(1,'gallery',photoFixture);
});
await test('Duplicate live submissions locked; result revealed only once both answer',async()=>{
 const state=(await asUser(0,()=>q('select public.get_match_state($1) data',[mid])))[0].data;
 const option=state.question.options[0].id;
 await asUser(0,()=>q('select public.submit_answer($1,0,$2)',[mid,option]));
 await asUser(0,()=>q('select public.submit_answer($1,0,$2)',[mid,state.question.options[1].id]));
 assert.equal((await q('select count(*)::int c from public.match_answers where match_id=$1',[mid]))[0].c,1);
 assert.equal((await asUser(0,()=>q('select public.get_match_state($1) data',[mid])))[0].data.result,null);
 await asUser(1,()=>q('select public.submit_answer($1,0,$2)',[mid,option]));
 assert.ok((await asUser(0,()=>q('select public.get_match_state($1) data',[mid])))[0].data.result.correct_option_id);
});
await test('Finalization idempotent and participant history protected',async()=>{
 await asUser(0,()=>q('select public.forfeit_match($1)',[mid]));
 const xp=(await q('select xp from public.profiles where id=$1',[ids[1]]))[0].xp;
 await q('select sj_private.finalize_match($1)',[mid]);
 assert.equal((await q('select xp from public.profiles where id=$1',[ids[1]]))[0].xp,xp);
 await asUser(2,()=>rejects(()=>q('select public.get_match_review($1)',[mid]),/REVIEW_UNAVAILABLE/));
});
await test('Human battle gives fifteen for a win and floors a loss at zero',async()=>{
 const players=await q('select user_id,result,rating_before,rating_after from public.match_players where match_id=$1',[mid]);
 const winner=players.find(p=>p.user_id===ids[1]);
 const loser=players.find(p=>p.user_id===ids[0]);
 assert.equal(winner.result,'win');assert.equal(winner.rating_after-winner.rating_before,15);
 assert.equal(loser.result,'loss');assert.equal(loser.rating_after,0);
 assert.equal((await q('select trophies from public.profiles where id=$1',[ids[1]]))[0].trophies,15);
 assert.equal((await q('select trophies from public.profiles where id=$1',[ids[0]]))[0].trophies,0);
});
await test('Weekly podium returns portraits for its three leaders only',async()=>{
 const rows=(await asUser(0,()=>q('select public.get_weekly_podium_portraits() data')))[0].data.rows;
 assert.equal(rows.length,3);
 assert.equal(new Set(rows.map(row=>row.id)).size,3);
 assert.ok(rows.every(row=>[ids[0],ids[1],ids[2]].includes(row.id)));
 assert.equal(rows.find(row=>row.id===ids[1]).photo_png,photoFixture);
});
await test('Bot wins award fifteen and losses demote across the Silver boundary',async()=>{
 await q('begin');
 try {
  const bot=(await q("insert into public.profiles(full_name,is_bot,rating,level,avatar_url) values('Test Bot',true,1000,8,'color:#5B4CFF') returning id"))[0].id;
  await q('update public.profiles set rating=1000 where id=$1',[ids[0]]);
  const lost=(await q("select sj_private.new_match($1,$2,null,null,'bot') id",[ids[0],bot]))[0].id;
  await q('select sj_private.finalize_match($1,$2)',[lost,bot]);
  assert.equal((await q('select trophies from public.profiles where id=$1',[ids[0]]))[0].trophies,995);
  const won=(await q("select sj_private.new_match($1,$2,null,null,'bot') id",[ids[0],bot]))[0].id;
  await q('select sj_private.finalize_match($1,$2)',[won,ids[0]]);
  assert.equal((await q('select trophies from public.profiles where id=$1',[ids[0]]))[0].trophies,1010);
 } finally { await q('rollback'); }
});
await test('Long-round bot timing follows each style and only missed rounds can time out',async()=>{
 for(const [style,lower,upper] of [
  ['Speedster',28000,32000],['Balanced',30000,35000],
  ['Analytical',33000,38000],['Wildcard',28000,39000]
 ]) {
  const samples=(await q('select sj_private.bot_response_ms($1,40,true) ms from generate_series(1,100)',[style])).map(row=>row.ms);
  assert.ok(samples.every(ms=>ms>=lower&&ms<upper),`${style} response outside ${lower}–${upper}`);
  assert.ok(new Set(samples).size>1,`${style} response time was fixed`);
 }
 const incorrect=(await q('select sj_private.bot_response_ms($1,40,false) ms from generate_series(1,400)',['Balanced'])).map(row=>row.ms);
 assert.ok(incorrect.some(ms=>ms===40000),'some missed rounds should time out');
 assert.ok(incorrect.some(ms=>ms<40000),'missed rounds should not always time out');
 for(const [style,lower,upper] of [['Speedster',2000,6000],['Balanced',3000,8000],['Analytical',5000,11000],['Wildcard',2000,14000]]) {
  const samples=(await q('select sj_private.bot_response_ms($1,15,true) ms from generate_series(1,50)',[style])).map(row=>row.ms);
  assert.ok(samples.every(ms=>ms>=lower&&ms<upper),`${style} short-round timing changed`);
 }
});
await test('A timed-out bot never submits after the round deadline',async()=>{
 await q('begin');
 try {
  const bot=(await q("insert into public.profiles(full_name,is_bot,rating,level,avatar_url) values('Timing Test Bot',true,1000,8,'color:#5B4CFF') returning id"))[0].id;
  const match=(await q("select sj_private.new_match($1,$2,null,null,'bot') id",[ids[0],bot]))[0].id;
  await q("update public.matches set next_tick_at=now()-interval '1 second' where id=$1",[match]);
  await q('select sj_private.tick_match($1)',[match]);
  await q('update public.bot_plans set response_ms=40000,will_be_correct=false where match_id=$1 and question_index=0',[match]);
  await q("update public.match_questions set started_at=now()-interval '41 seconds',deadline_at=now()-interval '1 second' where match_id=$1 and question_index=0",[match]);
  await q('select sj_private.tick_match($1)',[match]);
  assert.equal((await q('select count(*)::int n from public.match_answers where match_id=$1 and user_id=$2',[match,bot]))[0].n,0);
  assert.equal((await q('select phase from public.matches where id=$1',[match]))[0].phase,'result');
  const lateMatch=(await q("select sj_private.new_match($1,$2,null,null,'bot') id",[ids[0],bot]))[0].id;
  await q("update public.matches set next_tick_at=now()-interval '1 second' where id=$1",[lateMatch]);
  await q('select sj_private.tick_match($1)',[lateMatch]);
  await q('update public.bot_plans set response_ms=38000 where match_id=$1 and question_index=0',[lateMatch]);
  await q("update public.match_questions set started_at=now()-interval '41 seconds',deadline_at=now()-interval '1 second' where match_id=$1 and question_index=0",[lateMatch]);
  await q('select sj_private.tick_match($1)',[lateMatch]);
  assert.equal((await q('select count(*)::int n from public.match_answers where match_id=$1 and user_id=$2',[lateMatch,bot]))[0].n,0,'a late server tick must not backdate an answer');
 } finally { await q('rollback'); }
});
await test('Bot cannot start early and uses one queue entry',async()=>{
 await asUser(0,()=>q('select public.join_matchmaking()'));
 await asUser(0,()=>rejects(()=>q('select public.start_bot_match()'),/SEARCH_NOT_EXPIRED/));
 await q("update public.matchmaking_queue set joined_at=now()-interval '21 seconds'");
 const bot=(await asUser(0,()=>q('select public.start_bot_match() data')))[0].data;
 assert.ok(bot.match_id);
 const again=(await asUser(0,()=>q('select public.start_bot_match() data')))[0].data;
 assert.equal(bot.match_id,again.match_id);
});
await test('Daily users share identical ordered question set; second start resumes',async()=>{
 const d1=(await asUser(0,()=>q('select public.start_daily_attempt() data')))[0].data;
 const d2=(await asUser(1,()=>q('select public.start_daily_attempt() data')))[0].data;
 assert.equal(d1.question.id,d2.question.id);assert.deepEqual(d1.question.options,d2.question.options);
 const again=(await asUser(0,()=>q('select public.start_daily_attempt() data')))[0].data;
 assert.equal(d1.attempt_id,again.attempt_id);
 await asUser(0,()=>rejects(()=>q('select public.get_daily_question($1,3)',[d1.attempt_id]),/QUESTION_NOT_ACTIVE/));
 await asUser(1,()=>rejects(()=>q('select public.submit_daily_answer($1,0,null)',[d1.attempt_id]),/ATTEMPT_NOT_FOUND/));
});
await test('Human and bot battles use four distinct 40-second Maths questions; Daily stays mixed',async()=>{
 const bot=(await q("select id from public.matches where mode='bot' and status='pending' limit 1"))[0].id;
 for(const matchId of [mid,bot]) {
  const rounds=await q(`select mq.question_id,c.slug,(mq.snapshot->>'time_limit_seconds')::int seconds
    from public.match_questions mq join public.questions question on question.id=mq.question_id
    join public.categories c on c.id=question.category_id
    where mq.match_id=$1 order by mq.question_index`,[matchId]);
  assert.equal(rounds.length,4);
  assert.equal(new Set(rounds.map(round=>round.question_id)).size,4);
  assert.ok(rounds.every(round=>round.slug==='quant'&&round.seconds===40));
 }
 const daily=await q(`select c.slug,(dq.snapshot->>'time_limit_seconds')::int seconds
   from public.daily_challenge_questions dq join public.daily_challenges dc on dc.id=dq.challenge_id
   join public.questions question on question.id=dq.question_id
   join public.categories c on c.id=question.category_id
   where dc.challenge_date=(now() at time zone 'Asia/Kolkata')::date
   order by dq.question_index`);
 assert.deepEqual(daily.map(round=>[round.slug,round.seconds]),
   [['reasoning',40],['general-awareness',15],['quant',40],['english',15]]);
});
await test('Battle subject label follows Supabase category name without a new client query',async()=>{
 await q('begin');
 try {
  await q("update public.categories set name='Mathematics' where slug='quant'");
  const state=(await asUser(0,()=>q('select public.get_match_state($1) data',[mid])))[0].data;
  assert.equal(state.question.subject_name,'Mathematics');
  assert.equal(state.question.correct_option_id,undefined);
 } finally {await q('rollback');}
});
await test('Maths battles stay unique when a learner cycle reshuffles mid-match',async()=>{
 const subject=(await q("select id from public.categories where slug='quant'"))[0].id;
 const bot=(await q("select player2_id id from public.matches where mode='bot' limit 1"))[0].id;
 await q('begin');
 try {
  for(const player of [ids[0],ids[1]]) {
   await q('select sj_private.prepare_question_cycle($1,$2)',[player,subject]);
   await q('update public.player_question_cycles set next_index=cardinality(question_ids)-2 where user_id=$1 and category_id=$2',[player,subject]);
  }
  for(const [opponent,mode] of [[bot,'bot'],[ids[1],'live']]) {
   const match=(await q('select sj_private.new_match($1,$2,null,null,$3) id',[ids[0],opponent,mode]))[0].id;
   const questions=await q('select question_id from public.match_questions where match_id=$1',[match]);
   assert.equal(new Set(questions.map(row=>row.question_id)).size,4);
  }
 } finally {await q('rollback');}
});
await test('Admin role changes, viewer restrictions and settings validation',async()=>{
 await asUser(2,()=>q("select public.admin_set_role('student1@example.com','viewer',true)"));
 assert.equal((await asUser(1,()=>q('select public.get_my_role() role')))[0].role,'viewer');
 await asUser(1,()=>rejects(()=>q("select public.admin_save_category('{\"name\":\"Test\",\"slug\":\"test\"}')"),/ADMIN_REQUIRED/));
 await asUser(1,()=>rejects(()=>q("select public.admin_save_setting('questions_per_match','4')"),/ADMIN_REQUIRED/));
 await asUser(2,()=>q("select public.admin_save_setting('questions_per_match','4')"));
 await asUser(2,()=>rejects(()=>q("select public.admin_save_setting('questions_per_match','30')"),/INVALID_SETTING/));
 await asUser(2,()=>q("select public.admin_save_setting('questions_per_match','4')"));
 await asUser(2,()=>rejects(()=>q("select public.admin_set_role('badushamc312@gmail.com','viewer',true)"),/KEEP_ONE_SUPER_ADMIN/));
});
await test('A complete bot battle advances server-side and awards rewards once',async()=>{
 const bot=(await q("select id from public.matches where mode='bot' and status='pending'"))[0].id;
 for(let i=0;i<4;i++){
  await q("update public.matches set next_tick_at=now()-interval '1 second' where id=$1",[bot]);
  await q('select sj_private.tick_match($1)',[bot]);
  const state=(await asUser(0,()=>q('select public.get_match_state($1) data',[bot])))[0].data;
  assert.equal(state.question_index,i);
  const key=(await q('select snapshot->>\'correct_option_id\' key from public.match_questions where match_id=$1 and question_index=$2',[bot,i]))[0].key;
  await asUser(0,()=>q('select public.submit_answer($1,$2,$3)',[bot,i,key]));
  await q('update public.bot_plans set response_ms=0 where match_id=$1 and question_index=$2',[bot,i]);
  await q('select sj_private.tick_match($1)',[bot]);
  const result=(await asUser(0,()=>q('select public.get_match_state($1) data',[bot])))[0].data;
  assert.equal(result.phase,'result');assert.ok(result.result.correct_option_id);
 }
 await q("update public.matches set next_tick_at=now()-interval '1 second' where id=$1",[bot]);
 await q('select sj_private.tick_match($1)',[bot]);
 assert.equal((await q('select status from public.matches where id=$1',[bot]))[0].status,'completed');
 const botAward=(await q('select xp_gained from public.match_players where match_id=$1 and user_id=$2',[bot,ids[0]]))[0].xp_gained;
 assert.ok([17,24,32].includes(botAward));
 const payout=(await q('select result,rating_before,rating_after from public.match_players where match_id=$1 and user_id=$2',[bot,ids[0]]))[0];
 assert.equal(payout.rating_after,Math.max(0,payout.rating_before+(payout.result==='win'?15:payout.result==='loss'?-5:0)));
});
await test('New match XP uses the same win, draw, and loss formula against people and bots',async()=>{
 await q('begin');
 try {
  const bot=(await q('select id from public.profiles where is_bot limit 1'))[0].id;
  for(const [mode,opponent] of [['live',ids[1]],['bot',bot]]) {
   for(const [outcome,expected] of [['win',32],['draw',24],['loss',17]]) {
    const mid=(await q('select sj_private.new_match($1,$2,null,null,$3) id',[ids[0],opponent,mode]))[0].id;
    const rounds=await q("select question_index,(snapshot->>'correct_option_id')::uuid option_id from public.match_questions where match_id=$1 order by question_index",[mid]);
    assert.equal(rounds.length,4);
    for(const round of rounds) {
     await q('insert into public.match_answers(match_id,question_index,user_id,option_id,is_correct,response_ms,points) values($1,$2,$3,$4,true,1000,2)',
      [mid,round.question_index,ids[0],round.option_id]);
     if(outcome==='draw') await q('insert into public.match_answers(match_id,question_index,user_id,option_id,is_correct,response_ms,points) values($1,$2,$3,$4,true,1000,2)',
      [mid,round.question_index,opponent,round.option_id]);
    }
    const before=(await q('select xp,trophies from public.profiles where id=$1',[ids[0]]))[0];
    await q('select sj_private.finalize_match($1,$2)',[mid,outcome==='draw'?null:outcome==='win'?ids[0]:opponent]);
    const award=(await q('select xp_gained,result from public.match_players where match_id=$1 and user_id=$2',[mid,ids[0]]))[0];
    assert.deepEqual(award,{xp_gained:expected,result:outcome});
    const after=(await q('select xp,trophies,level from public.profiles where id=$1',[ids[0]]))[0];
    assert.equal(after.xp,before.xp+expected);
    assert.equal(after.level,(await q('select sj_private.level_for_xp($1) level',[after.xp]))[0].level);
    assert.equal(after.trophies,Math.max(0,before.trophies+(outcome==='win'?15:outcome==='loss'?-5:0)));
    await q('select sj_private.finalize_match($1,$2)',[mid,ids[0]]);
    assert.deepEqual((await q('select xp,trophies,level from public.profiles where id=$1',[ids[0]]))[0],after);
   }
  }
 } finally { await q('rollback'); }
});
await test('Zero-correct battles award only the win, draw, or loss base XP',async()=>{
 await q('begin');
 try {
  for(const [outcome,expected] of [['win',20],['draw',12],['loss',5]]) {
   const mid=(await q("select sj_private.new_match($1,$2,null,null,'live') id",[ids[0],ids[1]]))[0].id;
   await q('select sj_private.finalize_match($1,$2)',[mid,outcome==='draw'?null:outcome==='win'?ids[0]:ids[1]]);
   assert.equal((await q('select xp_gained from public.match_players where match_id=$1 and user_id=$2',[mid,ids[0]]))[0].xp_gained,expected);
  }
 } finally { await q('rollback'); }
});
await test('Daily XP is returned by both RPCs, awarded once, and practice awards none',async()=>{
 await q('begin');
 try {
  await asUser(3,()=>q("select public.complete_profile('XP Test Learner','+919876543213')"));
  const challenge=(await q("select id from public.daily_challenges where challenge_date=(now() at time zone 'Asia/Kolkata')::date"))[0].id;
  const aid=(await q('insert into public.daily_attempts(challenge_id,user_id) values($1,$2) returning id',[challenge,ids[3]]))[0].id;
  for(const round of await q('select question_index from public.daily_challenge_questions where challenge_id=$1 order by question_index',[challenge]))
   await q('insert into public.daily_attempt_answers(attempt_id,question_index,is_correct,response_ms,points) values($1,$2,true,1000,10)',[aid,round.question_index]);
  const before=(await q('select xp,trophies from public.profiles where id=$1',[ids[3]]))[0];
  const first=(await asUser(3,()=>q('select public.finish_daily_attempt($1) data',[aid])))[0].data;
  assert.equal(first.xp_gained,24);
  assert.equal(first.correct_count,4);
  const resumed=(await asUser(3,()=>q('select public.start_daily_attempt() data')))[0].data;
  assert.equal(resumed.xp_gained,24);
  const after=(await q('select xp,trophies,level from public.profiles where id=$1',[ids[3]]))[0];
  assert.equal(after.xp,before.xp+24);
  assert.equal(after.trophies,before.trophies);
  assert.equal(after.level,(await q('select sj_private.level_for_xp($1) level',[after.xp]))[0].level);
  assert.equal((await asUser(3,()=>q('select public.finish_daily_attempt($1) data',[aid])))[0].data.xp_gained,24);
  assert.equal((await q('select xp from public.profiles where id=$1',[ids[3]]))[0].xp,after.xp);
  const practiceId=(await q("select id from public.practice_attempts where user_id=$1 limit 1",[ids[0]]))[0].id;
  await q("update public.practice_attempts set answers=(select jsonb_agg('{}'::jsonb) from jsonb_array_elements(questions)) where id=$1",[practiceId]);
  const practiceXp=(await q('select xp from public.profiles where id=$1',[ids[0]]))[0].xp;
  await asUser(0,()=>q('select public.finish_practice($1)',[practiceId]));
  assert.equal((await q('select xp from public.profiles where id=$1',[ids[0]]))[0].xp,practiceXp);
 } finally { await q('rollback'); }
});
await test('An early answer unlocks exactly one daily question, resumes there, and retries once',async()=>{
 const attempt=(await asUser(1,()=>q('select public.start_daily_attempt() data')))[0].data;
 const args=[attempt.attempt_id,0,attempt.question.options[0].id];
 await asUser(1,()=>q('select public.submit_daily_answer($1,$2,$3)',args));
 const next=(await asUser(1,()=>q('select public.get_daily_question($1,1) data',[args[0]])))[0].data;
 assert.ok(new Date(next.started_at)<new Date(attempt.question.deadline_at));
 await asUser(1,()=>q('select public.submit_daily_answer($1,$2,$3)',args));
 const resumed=(await asUser(1,()=>q('select public.start_daily_attempt() data')))[0].data;
 assert.equal(resumed.question_index,1);assert.equal(resumed.question.deadline_at,next.deadline_at);
 await asUser(1,()=>rejects(()=>q('select public.get_daily_question($1,2)',[args[0]]),/QUESTION_NOT_ACTIVE/));
 for(let i=1;i<attempt.question_count;i++)await asUser(1,()=>q('select public.submit_daily_answer($1,$2,null)',[args[0],i]));
 const result=(await asUser(1,()=>q('select public.start_daily_attempt() data')))[0].data;
 assert.equal(result.completed,true);
});
await test('Returning after a missed question can finish immediately on the last answer',async()=>{
 const attempt=(await asUser(2,()=>q('select public.start_daily_attempt() data')))[0].data;
 await q("update public.daily_attempts set started_at=now()-make_interval(secs=>$2) where id=$1",[attempt.attempt_id,attempt.question.time_limit_seconds+1]);
 const resume=(await asUser(2,()=>q('select public.start_daily_attempt() data')))[0].data;
 assert.equal(resume.question_index,1);
 for(let i=1;i<resume.question_count;i++)await asUser(2,()=>q('select public.submit_daily_answer($1,$2,null)',[resume.attempt_id,i]));
 assert.equal((await asUser(2,()=>q('select public.finish_daily_attempt($1) data',[resume.attempt_id])))[0].data.score,0);
});
await test('Category pages, learner directory and atomic JSON imports enforce roles and preserve topics',async()=>{
 const row={question:'What is 15% of 200?',option_a:'25',option_b:'30',option_c:'35',option_d:'40',correct_answer:'B',subject:'Quantitative Aptitude',topic:'Percentage',difficulty:'Easy',explanation:'15% of 200 = 30'};
 const submit=(rows)=>asUser(2,()=>q('select public.admin_import_questions($1::jsonb) data',[JSON.stringify({questions:rows})]));
 const before=(await q('select count(*)::int n from public.questions'))[0].n;
 await rejects(()=>submit([row,{...row,correct_answer:'X'}]),/Question 2/);
 assert.equal((await q('select count(*)::int n from public.questions'))[0].n,before);
 const many=Array.from({length:55},(_,i)=>({...row,question:row.question+' #'+i}));
 assert.equal((await submit(many))[0].data.imported,55);
 assert.equal((await submit(many))[0].data.already_imported,true);
 const groups=(await asUser(2,()=>q('select public.admin_question_groups($1) data',['#'])))[0].data.categories;
 const first=(await asUser(2,()=>q('select public.admin_question_summary_page($1,$2) data',[groups[0].id,'#'])))[0].data.rows;
 assert.equal(first.length,50);assert.equal(first[0].topic_name,'Percentages');assert.ok(!('options' in first[0]));
 const detail=(await asUser(2,()=>q('select public.admin_question_detail($1) data',[first[0].id])))[0].data;
 assert.equal(detail.options.find(o=>o.is_correct).option_text,'30');
 const legacy=(await asUser(2,()=>q('select public.admin_question_page($1,$2) data',[groups[0].id,'#'])))[0].data.rows;
 assert.equal(legacy[0].options.find(o=>o.is_correct).option_text,'30');
 const more=(await asUser(2,()=>q('select public.admin_question_summary_page($1,$2,$3) data',[groups[0].id,'#',first.at(-1).id])))[0].data.rows;
 assert.equal(new Set([...first,...more].map(o=>o.id)).size,55);
 const users=(await asUser(2,()=>q('select public.admin_user_page() data')))[0].data.rows;assert.ok(users.some(u=>u.phone));assert.ok(!('fcm_token' in users[0]));
 for (const sql of ['select public.admin_user_page()','select public.admin_question_groups()', "select public.admin_import_questions('{}')"]){
   await asUser(0,()=>rejects(()=>q(sql),/ADMIN_REQUIRED/));
 }
});
await test('Only editors can archive questions, while match and daily snapshots survive',async()=>{
 const matchQuestion=(await q('select question_id id from public.match_questions where question_id is not null limit 1'))[0].id;
 const dailyQuestion=(await q('select question_id id from public.daily_challenge_questions where question_id is not null limit 1'))[0].id;
 await asUser(0,()=>rejects(()=>q('select public.admin_archive_question($1)',[matchQuestion]),/ADMIN_REQUIRED/));
 await asUser(1,()=>rejects(()=>q('select public.admin_archive_question($1)',[matchQuestion]),/ADMIN_REQUIRED/));
 await asUser(0,()=>rejects(()=>q('select public.admin_question_detail($1)',[matchQuestion]),/ADMIN_REQUIRED/));
 await q('begin');
 try {
  await asUser(2,()=>q("select public.admin_set_role('student0@example.com','editor',true)"));
  assert.equal((await asUser(0,()=>q('select public.admin_archive_question($1) archived',[matchQuestion])))[0].archived,true);
 } finally { await q('rollback'); }
 await q('begin');
 try {
  for(const id of new Set([matchQuestion,dailyQuestion])) {
   assert.equal((await asUser(2,()=>q('select public.admin_archive_question($1) archived',[id])))[0].archived,true);
   assert.equal((await q('select status from public.questions where id=$1',[id]))[0].status,'archived');
   assert.equal((await asUser(2,()=>q('select public.admin_archive_question($1) archived',[id])))[0].archived,false);
  }
  assert.equal((await q('select count(*)::int n from public.match_questions where question_id=$1 and snapshot is not null',[matchQuestion]))[0].n>0,true);
  assert.equal((await q('select count(*)::int n from public.daily_challenge_questions where question_id=$1 and snapshot is not null',[dailyQuestion]))[0].n>0,true);
  const category=(await q('select category_id id from public.questions where id=$1',[matchQuestion]))[0].id;
  const page=(await asUser(2,()=>q('select public.admin_question_summary_page($1) data',[category])))[0].data.rows;
  assert.ok(!page.some(row=>row.id===matchQuestion));
  const all=(await asUser(2,()=>q('select public.admin_question_summary_page(null::uuid) data')))[0].data;
  assert.ok(all.total>=all.rows.length);
  await q('insert into public.player_question_cycles(user_id,category_id,question_ids,next_index,catalog_revision) values($1,$2,array[$3::uuid],0,-1) on conflict(user_id,category_id) do update set question_ids=excluded.question_ids,next_index=0,catalog_revision=-1',[ids[0],category,matchQuestion]);
  const remaining=(await q('select (sj_private.prepare_question_cycle($1,$2)).question_ids ids',[ids[0],category]))[0].ids;
  assert.ok(!remaining.includes(matchQuestion),'archived question must leave the unused shuffle bag');
 } finally { await q('rollback'); }
});
await test('Import normalizes names, publishes immediately, and rejects unknown topics',async()=>{
 const quant=(await q("select id from public.categories where slug='quant'"))[0].id;
 assert.equal((await q("select sj_private.resolve_import_name('Quantitative Aptitide') id"))[0].id,quant);
 assert.equal((await q("select s.name from public.subtopics s where s.id=sj_private.resolve_import_name('Percantage',$1)",[quant]))[0].name,'Percentages');
 const row={question:'What is 12% of 50?',option_a:'4',option_b:'5',option_c:'6',option_d:'7',correct_answer:'C',subject:'Maths',topic:'Percentages',difficulty:'EASY'};
 const before=(await q('select count(*)::int n from public.questions'))[0].n;
 await asUser(2,()=>rejects(()=>q('select public.admin_import_questions($1::jsonb)',[JSON.stringify({questions:[row,{...row,topic:'Imaginary topic'}]})]),/unknown topic/));
 assert.equal((await q('select count(*)::int n from public.questions'))[0].n,before);
 await asUser(2,()=>q('select public.admin_import_questions($1::jsonb)',[JSON.stringify({questions:[row]})]));
 const saved=(await q("select q.status,q.time_limit_seconds,q.explanation,s.name topic from public.questions q join public.subtopics s on s.id=q.subtopic_id where q.question_text='What is 12% of 50?'"))[0];
 assert.deepEqual(saved,{status:'published',time_limit_seconds:15,explanation:'',topic:'Percentages'});
});
await test('Expired daily attempts auto-submit once and award a streak',async()=>{
 const aid=(await q('select id from public.daily_attempts where user_id=$1',[ids[0]]))[0].id;
 const before=(await q('select xp from public.profiles where id=$1',[ids[0]]))[0].xp;
 await q("update public.daily_attempts set started_at=now()-interval '1 hour' where id=$1",[aid]);
 await q('select sj_private.daily_maintenance()');
 assert.ok((await q('select completed_at from public.daily_attempts where id=$1',[aid]))[0].completed_at);
 const p=(await q('select xp,current_streak from public.profiles where id=$1',[ids[0]]))[0];assert.equal(p.current_streak,1);
 assert.equal(p.xp,before+12);
 await q('select sj_private.daily_maintenance()');assert.equal((await q('select xp from public.profiles where id=$1',[ids[0]]))[0].xp,p.xp);
});
await test('Missing tomorrow content cannot block expired Daily attempts',async()=>{
 await q('begin');
 try {
  const today=(await q("select id from public.daily_challenges where challenge_date=(now() at time zone 'Asia/Kolkata')::date"))[0].id;
  const aid=(await q("insert into public.daily_attempts(challenge_id,user_id,started_at) values($1,$2,now()-interval '1 hour') returning id",[today,ids[3]]))[0].id;
  await q("delete from public.daily_challenges where challenge_date=(now() at time zone 'Asia/Kolkata')::date+1");
  await q("update public.questions set status='archived' where category_id=(select id from public.categories where slug='english')");
  await q('select sj_private.daily_maintenance()');
  assert.ok((await q('select completed_at from public.daily_attempts where id=$1',[aid]))[0].completed_at);
 } finally { await q('rollback'); }
});
await test('Admin question save validates options and edits used questions without changing history',async()=>{
 const category=(await q("select id from public.categories where slug='quant'"))[0].id;
 const topic=(await q('select id from public.subtopics where category_id=$1 and is_active order by sort_order limit 1',[category]))[0].id;
 const payload={category_id:category,subtopic_id:topic,question_text:'A new test question?',explanation:'',difficulty:'easy',options:[{option_text:'First',is_correct:true},{option_text:'Second',is_correct:false},{option_text:'Third',is_correct:false},{option_text:'Fourth',is_correct:false}]};
 await asUser(0,()=>rejects(()=>q('select public.admin_save_question($1::jsonb)',[JSON.stringify(payload)]),/ADMIN_REQUIRED/));
 await asUser(1,()=>rejects(()=>q('select public.admin_save_question($1::jsonb)',[JSON.stringify(payload)]),/ADMIN_REQUIRED/));
 const saved=(await asUser(2,()=>q('select public.admin_save_question($1::jsonb) id',[JSON.stringify(payload)])))[0].id;
 assert.ok(saved);
 await asUser(2,()=>rejects(()=>q('select public.admin_save_question($1::jsonb)',[JSON.stringify({...payload,options:[{option_text:'Same',is_correct:true},{option_text:'Same',is_correct:false},{option_text:'Third',is_correct:false},{option_text:'Fourth',is_correct:false}]})]),/ONE_CORRECT_AND_UNIQUE_OPTIONS_REQUIRED/));
 const used=(await q('select q.id,q.category_id,q.subtopic_id,q.difficulty from public.match_questions mq join public.questions q on q.id=mq.question_id limit 1'))[0];
 const daily=(await q('select q.id,q.category_id,q.subtopic_id,q.difficulty from public.daily_challenge_questions dq join public.questions q on q.id=dq.question_id limit 1'))[0];
 const matchSnapshot=(await q('select snapshot from public.match_questions where question_id=$1 limit 1',[used.id]))[0].snapshot;
 const dailySnapshot=(await q('select snapshot from public.daily_challenge_questions where question_id=$1 limit 1',[daily.id]))[0].snapshot;
 const scores=await q('select match_id,user_id,score from public.match_players order by match_id,user_id');
 await q('begin');
 try {
  const count=(await q('select count(*)::int n from public.questions'))[0].n;
  await asUser(2,()=>q("select public.admin_set_role('student0@example.com','editor',true)"));
  const other=(await q("select id from public.questions where category_id=$1 and id<>$2 and status='published' limit 1",[used.category_id,used.id]))[0].id;
  await q('insert into public.player_question_cycles(user_id,category_id,question_ids,next_index,catalog_revision) values($1,$2,array[$3::uuid,$4::uuid],1,-1) on conflict(user_id,category_id) do update set question_ids=excluded.question_ids,next_index=1,catalog_revision=-1',[ids[0],used.category_id,used.id,other]);
  const edited={...payload,id:used.id,category_id:used.category_id,subtopic_id:used.subtopic_id,difficulty:used.difficulty,question_text:'Updated for future matches?',explanation:'New explanation'};
  assert.equal((await asUser(0,()=>q('select public.admin_save_question($1::jsonb) id',[JSON.stringify(edited)])))[0].id,used.id);
  assert.equal((await q('select count(*)::int n from public.questions'))[0].n,count);
  assert.deepEqual((await q('select snapshot from public.match_questions where question_id=$1 limit 1',[used.id]))[0].snapshot,matchSnapshot);
  const future=(await q('select sj_private.question_snapshot($1) data',[used.id]))[0].data;
  assert.equal(future.question_text,edited.question_text);
  assert.notEqual(future.correct_option_id,matchSnapshot.correct_option_id);
  const cycle=(await q('select (sj_private.prepare_question_cycle($1,$2)).question_ids ids',[ids[0],used.category_id]))[0].ids;
  assert.equal(cycle[0],used.id);
  assert.equal((await q('select next_index from public.player_question_cycles where user_id=$1 and category_id=$2',[ids[0],used.category_id]))[0].next_index,1);
  const dailyEdit={...edited,id:daily.id,category_id:daily.category_id,subtopic_id:daily.subtopic_id,difficulty:daily.difficulty,question_text:'Updated for future daily challenges?'};
  assert.equal((await asUser(2,()=>q('select public.admin_save_question($1::jsonb) id',[JSON.stringify(dailyEdit)])))[0].id,daily.id);
  assert.deepEqual((await q('select snapshot from public.daily_challenge_questions where question_id=$1 limit 1',[daily.id]))[0].snapshot,dailySnapshot);
  assert.deepEqual(await q('select match_id,user_id,score from public.match_players order by match_id,user_id'),scores);
 } finally { await q('rollback'); }
});
await test('Daily scheduling and analytics enforce admin permission',async()=>{
 const day=(await q("select ((now() at time zone 'Asia/Kolkata')::date+3)::text as \"day\""))[0].day;
 await asUser(2,()=>q("select public.admin_schedule_daily($1,'Scheduled test')",[day]));
 const calendar=(await asUser(2,()=>q('select public.admin_daily_calendar() data')))[0].data;
 assert.equal(calendar.days.length,30);
 assert.ok((await asUser(2,()=>q('select public.admin_analytics() data')))[0].data.questions.length>0);
 await asUser(0,()=>rejects(()=>q('select public.admin_daily_calendar()'),/ADMIN_REQUIRED/));
});
await test('Completed battle report exposes real timing and both choices only to participants',async()=>{
 const bot=(await q("select id from public.matches where mode='bot' and status='completed'"))[0].id;
 const report=(await asUser(0,()=>q('select public.get_match_review($1) data',[bot])))[0].data;
 assert.equal(report.rounds_played,4);assert.equal(report.players.length,2);
 const me=report.players.find(p=>p.id===ids[0]);
 assert.equal(me.correct,4);assert.equal(me.wrong,0);assert.equal(me.unanswered,0);assert.equal(me.accuracy,100);
 assert.ok(Math.abs(me.base_points+me.speed_bonus-me.score)<0.00001);
 assert.ok(Math.abs(report.questions.reduce((sum,q)=>sum+q.points,0)-me.score)<0.00001);
 assert.equal(report.questions.at(-1).multiplier,1);
 assert.ok(report.questions.every(q=>q.response_ms!==null&&q.opponent_response_ms!==null));
 assert.ok(report.questions.every(q=>q.opponent_option_id&&q.correct_option_id));
 await asUser(2,()=>rejects(()=>q('select public.get_match_review($1)',[bot]),/REVIEW_UNAVAILABLE/));
 const partial=(await asUser(0,()=>q('select public.get_match_review($1) data',[mid])))[0].data;
 assert.equal(partial.question_count,4);assert.equal(partial.rounds_played,1);
 assert.equal(partial.questions.length,1); // Never describe unplayed questions as incorrect.
});
await test('Report portraits are visible to the two participants after the match',async()=>{
 const report=(await asUser(0,()=>q('select public.get_match_review($1) data',[mid])))[0].data;
 assert.equal(report.players.find(p=>p.id===ids[0]).avatar_url,'preset:curie');
 const key=report.players.find(p=>p.id===ids[1]).avatar_url.slice(6);
 assert.equal(await readPhoto(0,key,mid),photoFixture);
 assert.equal(await readPhoto(2,key,mid),photoFixture);
});
await test('History and staff directory include player picture references',async()=>{
 const history=(await asUser(0,()=>q('select public.get_history_page() data')))[0].data.rows;
 assert.match(history.find(row=>row.id===mid).avatar_url,/^photo:/);
 const directory=(await asUser(2,()=>q('select public.admin_user_page() data')))[0].data.rows;
 assert.equal(directory.find(row=>row.id===ids[0]).avatar_url,'preset:curie');
});
const {verifyRedesign}=await import('./redesign.mjs');
await verifyRedesign({test,q,asUser,rejects,assert,ids});
await test('Each learner has a private bot bag with no repeats until the cycle ends',async()=>{
 await q('delete from public.player_bot_cycles where user_id in ($1,$2)',[ids[0],ids[3]]);
 const available=(await q('select id from public.profiles where is_bot and not is_banned and deleted_at is null')).map(row=>row.id);
 assert.ok(available.length>=130);
 const first=(await q('select sj_private.next_bot_for_player($1) id',[ids[0]]))[0].id;
 const other=(await q('select sj_private.next_bot_for_player($1) id',[ids[3]]))[0].id;
 const seen=new Set([first]);
 for(let i=1;i<available.length;i++) {
  const selected=(await q('select sj_private.next_bot_for_player($1) id',[ids[0]]))[0].id;
  assert.ok(!seen.has(selected),`bot repeated before cycle end: ${selected}`);
  seen.add(selected);
 }
 assert.deepEqual(seen,new Set(available));
 const state=(await q('select cardinality(bot_ids)::int size,next_index from public.player_bot_cycles where user_id=$1',[ids[0]]))[0];
 assert.deepEqual(state,{size:available.length,next_index:available.length});
 assert.equal((await q('select next_index from public.player_bot_cycles where user_id=$1',[ids[3]]))[0].next_index,1);
 assert.ok(available.includes(other));
 assert.ok(available.includes((await q('select sj_private.next_bot_for_player($1) id',[ids[0]]))[0].id),'next cycle reshuffles available bots');
 await asUser(0,()=>rejects(()=>q('select * from public.player_bot_cycles'),/permission denied/));
});
await test('New bots join the unused tail and disabled bots leave it',async()=>{
 const player=ids[3];
 const before=(await q('select bot_ids,next_index from public.player_bot_cycles where user_id=$1',[player]))[0];
 const upcoming=before.bot_ids[before.next_index];
 const name=`Shuffle test ${Date.now()}`;
 await q("insert into sj_private.bot_names(name,avatar_color,experience_level,play_style) values($1,'#5B4CFF',8,'Balanced')",[name]);
 const newBot=(await q('select id from public.profiles where full_name=$1 and is_bot',[name]))[0].id;
 await q('update public.profiles set is_banned=true where id=$1',[upcoming]);
 const selected=(await q('select sj_private.next_bot_for_player($1) id',[player]))[0].id;
 const after=(await q('select bot_ids,next_index from public.player_bot_cycles where user_id=$1',[player]))[0];
 assert.notEqual(selected,upcoming);
 assert.ok(after.bot_ids.includes(newBot));
 assert.ok(!after.bot_ids.includes(upcoming));
 assert.equal(after.next_index,2);
 assert.equal(new Set(after.bot_ids).size,after.bot_ids.length);
 assert.equal((await q('select count(*)::int n from public.player_bot_cycles where user_id=$1',[player]))[0].n,1);
 await q('delete from sj_private.bot_names where name=$1',[name]);
 assert.equal((await q('select is_banned from public.profiles where id=$1',[newBot]))[0].is_banned,true);
 await q('select sj_private.next_bot_for_player($1)',[player]);
 const reconciled=(await q('select bot_ids,next_index from public.player_bot_cycles where user_id=$1',[player]))[0];
 assert.ok(!reconciled.bot_ids.slice(reconciled.next_index).includes(newBot));
 await q('update public.profiles set is_banned=true where id=$1',[selected]);
 await q('select sj_private.next_bot_for_player($1)',[player]);
 await q('update public.profiles set is_banned=false where id=$1',[selected]);
 await q('select sj_private.next_bot_for_player($1)',[player]);
 const reenabled=(await q('select bot_ids,next_index from public.player_bot_cycles where user_id=$1',[player]))[0];
 assert.ok(reenabled.bot_ids.slice(0,reenabled.next_index).includes(selected));
 assert.ok(!reenabled.bot_ids.slice(reenabled.next_index).includes(selected));
});
await test('Each learner draws every subject question once before that cycle reshuffles',async()=>{
 const subject=(await q("select id from public.categories where slug='reasoning'"))[0].id;
 const bot=(await q('select id from public.profiles where is_bot limit 1'))[0].id;
 await q('delete from public.player_question_cycles where user_id in ($1,$2)',[ids[0],ids[3]]);
 const available=(await q("select id from public.questions where category_id=$1 and status='published'",[subject])).map(row=>row.id);
 const seen=new Set();
 for(let i=0;i<available.length;i++) {
  const selected=(await q('select sj_private.shared_match_question($1,$2,$3,$4) id',[ids[0],bot,subject,'bot']))[0].id;
  assert.ok(!seen.has(selected),`question repeated before subject cycle ended: ${selected}`);
  seen.add(selected);
 }
 assert.deepEqual(seen,new Set(available));
 assert.equal((await q('select next_index from public.player_question_cycles where user_id=$1 and category_id=$2',[ids[0],subject]))[0].next_index,available.length);
 assert.equal((await q('select count(*)::int n from public.player_question_cycles where user_id=$1',[ids[3]]))[0].n,0);
 assert.ok(available.includes((await q('select sj_private.shared_match_question($1,$2,$3,$4) id',[ids[0],bot,subject,'bot']))[0].id));
 await asUser(0,()=>rejects(()=>q('select * from public.player_question_cycles'),/permission denied/));
});
await test('New questions enter the unused tail and disabled questions leave it',async()=>{
 const subject=(await q("select id from public.categories where slug='english'"))[0].id;
 const topic=(await q('select id from public.subtopics where category_id=$1 and is_active limit 1',[subject]))[0].id;
 const before=(await q('select (sj_private.prepare_question_cycle($1,$2)).*',[ids[0],subject]))[0];
 const disabled=before.question_ids[before.next_index];
 const added=(await q("insert into public.questions(category_id,subtopic_id,question_text,difficulty,time_limit_seconds,explanation,status) values($1,$2,'New shuffle bag question?', 'medium',15,'Test','draft') returning id",[subject,topic]))[0].id;
 await q("insert into public.question_options(question_id,option_text,is_correct,sort_order) values($1,'A',true,0),($1,'B',false,1),($1,'C',false,2),($1,'D',false,3)",[added]);
 await q("update public.questions set status='published' where id=$1",[added]);
 await q("update public.questions set status='archived' where id=$1",[disabled]);
 const after=(await q('select (sj_private.prepare_question_cycle($1,$2)).*',[ids[0],subject]))[0];
 assert.ok(after.question_ids.slice(after.next_index).includes(added));
 assert.ok(!after.question_ids.slice(after.next_index).includes(disabled));
 assert.equal(new Set(after.question_ids).size,after.question_ids.length);
 await q("update public.questions set status='published' where id=$1",[disabled]);
 await q('delete from public.questions where id=$1',[added]);
 const restored=(await q('select (sj_private.prepare_question_cycle($1,$2)).*',[ids[0],subject]))[0];
 assert.ok(restored.question_ids.slice(restored.next_index).includes(disabled));
 assert.ok(!restored.question_ids.slice(restored.next_index).includes(added));
});
await test('Human matches prefer a question unused by both, then by either player',async()=>{
 const subject=(await q("select id from public.categories where slug='quant'"))[0].id;
 const pool=(await q("select id from public.questions where category_id=$1 and status='published' order by id",[subject])).map(row=>row.id);
 const [a,b,c]=pool;
 for(const uid of [ids[0],ids[3]]) await q('select sj_private.prepare_question_cycle($1,$2)',[uid,subject]);
 const revision=(await q('select revision from sj_private.question_pool_versions where category_id=$1',[subject]))[0].revision;
 await q('update public.player_question_cycles set question_ids=$3,next_index=$4,catalog_revision=$5 where user_id=$1 and category_id=$2',
  [ids[0],subject,[...pool.filter(id=>id!==a&&id!==b),a,b],pool.length-2,revision]);
 await q('update public.player_question_cycles set question_ids=$3,next_index=$4,catalog_revision=$5 where user_id=$1 and category_id=$2',
  [ids[3],subject,[...pool.filter(id=>id!==b&&id!==c),b,c],pool.length-2,revision]);
 const common=(await q("select sj_private.shared_match_question($1,$2,$3,'live') id",[ids[0],ids[3],subject]))[0].id;
 assert.equal(common,b);
 const fallback=(await q("select sj_private.shared_match_question($1,$2,$3,'live') id",[ids[0],ids[3],subject]))[0].id;
 assert.ok([a,c].includes(fallback));
 const states=await q('select user_id,next_index from public.player_question_cycles where user_id in ($1,$2) and category_id=$3',[ids[0],ids[3],subject]);
 assert.equal(states.find(row=>row.user_id===ids[0]).next_index,pool.length-1+(fallback===a?1:0));
 assert.equal(states.find(row=>row.user_id===ids[3]).next_index,pool.length-1+(fallback===c?1:0));
});
await test('Automatic daily sets rotate globally and stay unique across a cycle boundary',async()=>{
 await q("update sj_private.daily_question_cycle set question_ids='{}',next_index=0,catalog_revision=-1 where singleton");
 const first=(await q("select sj_private.generate_daily('2027-01-01') id"))[0].id;
 const second=(await q("select sj_private.generate_daily('2027-01-02') id"))[0].id;
 const firstIds=(await q('select question_id from public.daily_challenge_questions where challenge_id=$1 order by question_index',[first])).map(row=>row.question_id);
 const secondIds=(await q('select question_id from public.daily_challenge_questions where challenge_id=$1 order by question_index',[second])).map(row=>row.question_id);
 assert.equal(new Set(firstIds).size,4);
 assert.equal(new Set(secondIds).size,4);
 assert.equal(firstIds.filter(id=>secondIds.includes(id)).length,0);
 const rounds=await q(`select d.challenge_id,d.question_index,c.slug,(d.snapshot->>'time_limit_seconds')::int seconds
   from public.daily_challenge_questions d join public.categories c on c.id=(d.snapshot->>'category_id')::uuid
   where d.challenge_id in ($1,$2) order by d.challenge_id,d.question_index`,[first,second]);
 for(const cid of [first,second]) assert.deepEqual(rounds.filter(r=>r.challenge_id===cid).map(r=>[r.slug,r.seconds]),
   [['reasoning',40],['general-awareness',15],['quant',40],['english',15]]);
 const cycle=(await q('select question_ids,next_index from sj_private.daily_question_cycle where singleton'))[0];
 const remaining=cycle.question_ids.slice(-3);
 await q('update sj_private.daily_question_cycle set next_index=$1 where singleton',[cycle.question_ids.length-3]);
 const third=(await q("select sj_private.generate_daily('2027-01-03') id"))[0].id;
 const thirdIds=(await q('select question_id from public.daily_challenge_questions where challenge_id=$1',[third])).map(row=>row.question_id);
 assert.equal(new Set(thirdIds).size,4);
 assert.ok(thirdIds.some(id=>remaining.includes(id)));
});
await test('Disabled daily questions leave the global unused tail until re-enabled',async()=>{
 await q("update sj_private.daily_question_cycle set question_ids='{}',next_index=0,catalog_revision=-1 where singleton");
 await q('select sj_private.prepare_daily_question_cycle()');
 const before=(await q('select question_ids,next_index from sj_private.daily_question_cycle where singleton'))[0];
 const upcoming=before.question_ids[before.next_index];
 await q("update public.questions set status='archived' where id=$1",[upcoming]);
 const disabled=(await q('select (sj_private.prepare_daily_question_cycle()).*'))[0];
 assert.ok(!disabled.question_ids.slice(disabled.next_index).includes(upcoming));
 await q("update public.questions set status='published' where id=$1",[upcoming]);
 const restored=(await q('select (sj_private.prepare_daily_question_cycle()).*'))[0];
 assert.ok(restored.question_ids.slice(restored.next_index).includes(upcoming));
});
await test('A manually scheduled daily set keeps staff order without advancing the automatic bag',async()=>{
 const day=(await q("select ((now() at time zone 'Asia/Kolkata')::date+7)::text as \"day\""))[0].day;
 const chosen=(await q("select (select q.id from public.questions q join public.categories c on c.id=q.category_id where c.slug=b.subject_slug and q.status='published' order by q.id limit 1) id from public.battle_rounds b order by b.round_index")).map(row=>row.id);
 const before=(await q('select question_ids,next_index from sj_private.daily_question_cycle where singleton'))[0];
 const cid=(await asUser(2,()=>q("select public.admin_schedule_daily($1,'Manual shuffle test',$2) id",[day,chosen])))[0].id;
 const assigned=(await q('select question_id from public.daily_challenge_questions where challenge_id=$1 order by question_index',[cid])).map(row=>row.question_id);
 const after=(await q('select question_ids,next_index from sj_private.daily_question_cycle where singleton'))[0];
 assert.deepEqual(assigned,chosen);
 assert.deepEqual(after,before);
 await asUser(2,()=>rejects(()=>q("select public.admin_schedule_daily($1,'Invalid test',$2)",[day,chosen.slice(0,3)]),/FOUR_SUBJECT_QUESTIONS_REQUIRED/));
 await asUser(2,()=>rejects(()=>q("select public.admin_schedule_daily($1,'Invalid test',$2)",[day,[chosen[0],chosen[0],chosen[2],chosen[3]]]),/FOUR_SUBJECT_QUESTIONS_REQUIRED/));
});
await test('Starting the shared daily set marks its questions once for that learner',async()=>{
 await asUser(3,()=>q("select public.complete_profile('Daily Shuffle Learner','+919876543213')"));
 await q('delete from public.player_question_cycles where user_id=$1',[ids[3]]);
 const today=(await asUser(3,()=>q('select public.get_today_challenge() data')))[0].data;
 const prior=(await q('select q.question_id,p.category_id from public.daily_challenge_questions q join public.questions p on p.id=q.question_id where q.challenge_id=$1 order by q.question_index limit 1',[today.id]))[0];
 await q('select sj_private.mark_question_seen($1,$2,$3)',[ids[3],prior.category_id,prior.question_id]);
 const started=(await asUser(3,()=>q('select public.start_daily_attempt() data')))[0].data;
 assert.equal(started.question_count,4);
 const counted=(await q('select coalesce(sum(next_index),0)::int n from public.player_question_cycles where user_id=$1',[ids[3]]))[0].n;
 assert.equal(counted,4);
 await asUser(3,()=>q('select public.start_daily_attempt()'));
 assert.equal((await q('select coalesce(sum(next_index),0)::int n from public.player_question_cycles where user_id=$1',[ids[3]]))[0].n,4);
 assert.equal((await q('select count(*)::int n from public.daily_attempts where user_id=$1 and challenge_id=$2',[ids[3],today.id]))[0].n,1);
});
await test('Lightweight heartbeat is participant-only and reports state changes',async()=>{
 await asUser(3,()=>rejects(()=>q('select public.heartbeat_match($1)',[mid]),/MATCH_NOT_FOUND/));
 const bot=(await q("insert into public.profiles(full_name,is_bot,rating,level,avatar_url) values('Timing Bot',true,1000,8,'color:#5B4CFF') returning id"))[0].id;
 const match=(await q("select sj_private.new_match($1,$2,null,null,'bot') id",[ids[3],bot]))[0].id;
 const state=(await asUser(3,()=>q('select public.heartbeat_match($1) data',[match])))[0].data;
 assert.equal(state.status,'pending');
 assert.equal(state.phase,'countdown');
 assert.equal(state.question_index,0);
 assert.equal(state.opponent_connected,true);
 assert.equal(state.answered_count,0);
 await q('update public.bot_plans set response_ms=30000 where match_id=$1 and question_index=0',[match]);
 await q("update public.matches set next_tick_at=now()-interval '1 second' where id=$1",[match]);
 await q('select sj_private.tick_all()');
 const scheduled=(await q(`select m.phase,m.next_tick_at,mq.started_at,mq.deadline_at
  from public.matches m join public.match_questions mq on mq.match_id=m.id and mq.question_index=0
  where m.id=$1`,[match]))[0];
 assert.equal(scheduled.phase,'question');
 assert.equal(new Date(scheduled.next_tick_at).getTime(),new Date(scheduled.started_at).getTime()+30000);
 const option=(await asUser(3,()=>q('select public.get_match_state($1) data',[match])))[0].data.question.options[0].id;
 await asUser(3,()=>q('select public.submit_answer($1,0,$2)',[match,option]));
 assert.equal(new Date((await q('select next_tick_at from public.matches where id=$1',[match]))[0].next_tick_at).getTime(),
  new Date(scheduled.next_tick_at).getTime(),'early human answer must not cancel bot wake-up');
 await q("update public.match_questions set started_at=now()-interval '31 seconds',deadline_at=now()+interval '9 seconds' where match_id=$1 and question_index=0",[match]);
 await q("update public.matches set next_tick_at=now()-interval '1 second' where id=$1",[match]);
 await q('select sj_private.tick_all()');
 assert.equal((await q('select count(*)::int n from public.match_answers where match_id=$1',[match]))[0].n,2);
 assert.equal((await q('select phase from public.matches where id=$1',[match]))[0].phase,'result');
});
await test('Match countdown and heartbeats start after question preparation',async()=>{
 const bot=(await q("insert into public.profiles(full_name,is_bot,rating,level,avatar_url) values('Preparation Bot',true,1000,8,'color:#5B4CFF') returning id"))[0].id;
 await q('truncate realtime.sent');
 await q(`create function sj_private.delay_match_question_for_test() returns trigger language plpgsql as $$
  begin perform pg_sleep(0.12); return new; end $$`);
 await q(`create trigger delay_match_question_for_test before insert on public.match_questions
  for each row execute function sj_private.delay_match_question_for_test()`);
 let match;
 try { match=(await q("select sj_private.new_match($1,$2,null,null,'bot') id",[ids[3],bot]))[0].id; }
 finally {
  await q('drop trigger delay_match_question_for_test on public.match_questions');
  await q('drop function sj_private.delay_match_question_for_test()');
 }
 const timestamps=(await q(`select m.started_at,m.next_tick_at,p.heartbeat_at,
   extract(epoch from m.started_at-clock_timestamp()) as countdown_left,
   extract(epoch from clock_timestamp()-p.heartbeat_at) as heartbeat_age
   from public.matches m join public.match_players p on p.match_id=m.id
   where m.id=$1 and p.user_id=$2`,[match,ids[3]]))[0];
 assert.ok(Number(timestamps.countdown_left)>2.5,'the 3-second countdown must not be consumed by question preparation');
 assert.ok(Number(timestamps.heartbeat_age)<0.5,'the first heartbeat must be fresh when the match is ready');
 assert.equal(new Date(timestamps.started_at).getTime(),new Date(timestamps.next_tick_at).getTime());
 assert.equal((await q("select count(*)::int n from realtime.sent where topic=$1",[`data:user:${ids[3]}`]))[0].n,0,
  'creating a match must not trigger an unrelated full session refresh');
 assert.ok((await q("select count(*)::int n from realtime.sent where topic='data:admin'"))[0].n>0,
  'staff dashboard invalidation remains available');
});
await test('Matchmaking fallback reads only the caller state without queue writes',async()=>{
 const player=(await q(`insert into auth.users(id,email,email_confirmed_at,raw_app_meta_data)
  values(gen_random_uuid(),'status-player@example.com',now(),'{"provider":"google"}') returning id`))[0].id;
 await q("update public.profiles set full_name='Status player',phone='+919876549099',profile_completed=true where id=$1",[player]);
 const asPlayer=async fn=>{
  await db.exec(`set role authenticated; set request.jwt.claim.sub='${player}';`);
  try { return await fn(); } finally { await db.exec('reset role'); }
 };
 const empty=(await asPlayer(()=>q('select public.get_matchmaking_status() data')))[0].data;
 assert.equal(empty.match_id,null);
 assert.equal(empty.joined_at,null);
 await q('insert into public.matchmaking_queue(user_id,rating) values($1,1000)',[player]);
 const queued=(await asPlayer(()=>q('select public.get_matchmaking_status() data')))[0].data;
 assert.ok(queued.joined_at);
 assert.equal(queued.search_timeout_seconds,10);
 assert.equal((await q("select count(*)::int n from sj_private.rate_limits where user_id=$1 and action='join'",[player]))[0].n,0);
 assert.equal((await q('select count(*)::int n from public.matchmaking_queue where user_id=$1',[player]))[0].n,1);
 const bot=(await q("insert into public.profiles(full_name,is_bot,rating,level,avatar_url) values('Status Bot',true,1000,8,'color:#5B4CFF') returning id"))[0].id;
 const match=(await q("select sj_private.new_match($1,$2,null,null,'bot') id",[player,bot]))[0].id;
 assert.equal((await asPlayer(()=>q('select public.get_matchmaking_status() data')))[0].data.match_id,match);
});
await test('Reconnected player continues; one or both stale players resolve correctly',async()=>{
 const players=[];
 for(let i=0;i<2;i++) {
  const player=(await q(`insert into auth.users(id,email,email_confirmed_at,raw_app_meta_data)
   values(gen_random_uuid(),$1,now(),'{"provider":"google"}') returning id`,[`reconnect${i}@example.com`]))[0].id;
  await q('update public.profiles set full_name=$2,phone=$3,profile_completed=true where id=$1',
   [player,`Reconnect player ${i}`,`+91987654900${i}`]);
  players.push(player);
 }
 const match=(await q("select sj_private.new_match($1,$2,null,null,'live') id",players))[0].id;
 await q("update public.match_players set heartbeat_at=now()-interval '35 seconds' where match_id=$1",[match]);
 // A direct participant heartbeat is the same server path used on resume.
 await db.exec(`set role authenticated; set request.jwt.claim.sub='${players[0]}';`);
 try { await q('select public.heartbeat_match($1)',[match]); }
 finally { await db.exec('reset role'); }
 await q('select sj_private.tick_match($1)',[match]);
 assert.equal((await q('select status from public.matches where id=$1',[match]))[0].status,'pending');
 await q("update public.match_players set heartbeat_at=now()-interval '41 seconds' where match_id=$1 and user_id=$2",[match,players[1]]);
 await q('select sj_private.tick_match($1)',[match]);
 const oneStale=(await q('select status,winner_id from public.matches where id=$1',[match]))[0];
 assert.equal(oneStale.status,'completed');
 assert.equal(oneStale.winner_id,players[0]);
 const both=(await q("select sj_private.new_match($1,$2,null,null,'live') id",players))[0].id;
 const ratings=await q('select id,rating from public.profiles where id=any($1::uuid[]) order by id',[players]);
 await q("update public.match_players set heartbeat_at=now()-interval '41 seconds' where match_id=$1",[both]);
 await q('select sj_private.tick_match($1)',[both]);
 assert.equal((await q('select status from public.matches where id=$1',[both]))[0].status,'abandoned');
 assert.deepEqual(await q('select id,rating from public.profiles where id=any($1::uuid[]) order by id',[players]),ratings);
});
await test('Thirty scheduled matches wake only when due',async()=>{
 await q('begin');
 try {
  const bot=(await q("insert into public.profiles(full_name,is_bot,rating,level,avatar_url) values('Batch Bot',true,1000,8,'color:#5B4CFF') returning id"))[0].id;
  const matches=[];
  for(let i=0;i<30;i++) {
   const player=(await q(`insert into auth.users(id,email,email_confirmed_at,raw_app_meta_data)
    values(gen_random_uuid(),$1,now(),'{"provider":"google"}') returning id`,[`batch${i}@example.com`]))[0].id;
   await q('update public.profiles set full_name=$2,phone=$3,profile_completed=true where id=$1',
    [player,`Batch player ${i}`,`+9198765433${String(i).padStart(2,'0')}`]);
   const match=(await q("select sj_private.new_match($1,$2,null,null,'bot') id",[player,bot]))[0].id;
   matches.push(match);
  }
  await q("update public.matches set next_tick_at=now()+interval '20 seconds' where id=any($1::uuid[])",[matches]);
  await q("update public.matches set next_tick_at=now()-interval '1 second' where id=$1",[matches[0]]);
  const before=performance.now();
  await q('select sj_private.tick_all()');
  const elapsed=Math.round(performance.now()-before);
  assert.equal((await q('select count(*)::int n from public.matches where id=any($1::uuid[]) and phase=$2',[matches,'question']))[0].n,1);
  console.log(`  30-match due-filter check: ${elapsed} ms in local PGlite`);
  await q("update public.matches set next_tick_at=now()-interval '1 second' where id=any($1::uuid[])",[matches.slice(1)]);
  await q('select sj_private.tick_all()');
  assert.equal((await q('select count(*)::int n from public.matches where id=any($1::uuid[]) and phase=$2',[matches,'question']))[0].n,30);
 } finally { await q('rollback'); }
});
await test('Account deletion is service-only and removes personal data without breaking history',async()=>{
 await asUser(0,()=>rejects(()=>q('select public.anonymize_account($1)',[ids[1]]),/permission denied/));
 await q('select sj_private.next_bot_for_player($1)',[ids[1]]);
 await q('select public.anonymize_account($1)',[ids[1]]);
 assert.equal((await q('select count(*)::int n from public.player_bot_cycles where user_id=$1',[ids[1]]))[0].n,0);
 assert.equal((await q('select count(*)::int n from public.player_question_cycles where user_id=$1',[ids[1]]))[0].n,0);
 assert.equal((await q('select count(*)::int n from sj_private.player_photos where owner_id=$1',[ids[1]]))[0].n,0);
 await q('delete from auth.users where id=$1',[ids[1]]);
 const p=(await q('select full_name,email,phone,auth_user_id,profile_completed from public.profiles where id=$1',[ids[1]]))[0];
 assert.equal(p.full_name,'Deleted learner');assert.equal(p.email,null);assert.equal(p.phone,null);assert.equal(p.auth_user_id,null);assert.equal(p.profile_completed,false);
 assert.ok((await q('select count(*)::int n from public.match_players where user_id=$1',[ids[1]]))[0].n>0);
});
await test('Joining the queue is gated by the same quant pool that builds matches',async()=>{
 const player=(await q(`insert into auth.users(id,email,email_confirmed_at,raw_app_meta_data)
  values(gen_random_uuid(),'pool-player@example.com',now(),'{"provider":"google"}') returning id`))[0].id;
 await q("update public.profiles set full_name='Pool player',phone='+919876549098',profile_completed=true where id=$1",[player]);
 const asPlayer=async fn=>{
  await db.exec(`set role authenticated; set request.jwt.claim.sub='${player}';`);
  try { return await fn(); } finally { await db.exec('reset role'); }
 };
 await db.exec('begin');
 try {
  // Only quant has questions: other subjects must not block queueing.
  await q("update public.questions set status='draft' where category_id in (select id from public.categories where slug<>'quant')");
  assert.equal((await q('select sj_private.battle_pool_ready() ready'))[0].ready,true);
  const joined=(await asPlayer(()=>q('select public.join_matchmaking() data')))[0].data;
  assert.ok(joined.joined_at,'player should be queued with a quant-only bank');
  await q('delete from public.matchmaking_queue where user_id=$1',[player]);
  // Fewer than four playable quant questions: queueing and match creation both refuse.
  await q("update public.questions set status='draft' where category_id=(select id from public.categories where slug='quant')");
  assert.equal((await q('select sj_private.battle_pool_ready() ready'))[0].ready,false);
  await asPlayer(async()=>{
  // The refusal aborts the transaction; a savepoint keeps the role reset usable.
  await db.exec('savepoint refused');
  await rejects(()=>q('select public.join_matchmaking()'),/NOT_ENOUGH_QUESTIONS/);
  await db.exec('rollback to savepoint refused');
 });
 } finally { await db.exec('rollback'); }
});
await test('Opponent stays connected for 10 seconds between 4-second heartbeats',async()=>{
 // ids[1] was anonymized above, so this check signs up two fresh players.
 const humans=[];
 for(const [n,phone] of [['a','+919876549101'],['b','+919876549102']]) {
  const id=(await q(`insert into auth.users(id,email,email_confirmed_at,raw_app_meta_data)
   values(gen_random_uuid(),'window-${n}@example.com',now(),'{"provider":"google"}') returning id`))[0].id;
  await q("update public.profiles set full_name=$2,phone=$3,profile_completed=true where id=$1",[id,'Window '+n,phone]);
  humans.push(id);
 }
 const live=(await q("select sj_private.new_match($1,$2,null,null,'live') id",humans))[0].id;
 const as=async(id,fn)=>{await db.exec(`set role authenticated; set request.jwt.claim.sub='${id}';`);try{return await fn();}finally{await db.exec('reset role');}};
 const connectedSeenBy=async(viewer,match)=>(await as(viewer,()=>q('select public.heartbeat_match($1) data',[match])))[0].data.opponent_connected;
 await q("update public.match_players set heartbeat_at=now()-interval '8 seconds' where match_id=$1 and user_id=$2",[live,humans[1]]);
 assert.equal(await connectedSeenBy(humans[0],live),true,'one missed 4s beat plus latency must not look disconnected');
 const state=(await as(humans[0],()=>q('select public.get_match_state($1) data',[live])))[0].data;
 assert.equal(state.players.find(p=>p.id===humans[1]).connected,true,'get_match_state uses the same window');
 await q("update public.match_players set heartbeat_at=now()-interval '11 seconds' where match_id=$1 and user_id=$2",[live,humans[1]]);
 assert.equal(await connectedSeenBy(humans[0],live),false,'after 10 seconds the opponent is shown as disconnected');
});
await test('A backgrounded player keeps the seat for 40 seconds, then forfeits',async()=>{
 const humans=[];
 for(const [n,phone] of [['a','+919876549201'],['b','+919876549202']]) {
  const id=(await q(`insert into auth.users(id,email,email_confirmed_at,raw_app_meta_data)
   values(gen_random_uuid(),'grace-${n}@example.com',now(),'{"provider":"google"}') returning id`))[0].id;
  await q("update public.profiles set full_name=$2,phone=$3,profile_completed=true where id=$1",[id,'Grace '+n,phone]);
  humans.push(id);
 }
 const match=(await q("select sj_private.new_match($1,$2,null,null,'live') id",humans))[0].id;
 await q("update public.match_players set heartbeat_at=now()-interval '30 seconds' where match_id=$1 and user_id=$2",[match,humans[1]]);
 await q('select sj_private.tick_all()');
 assert.equal((await q('select status from public.matches where id=$1',[match]))[0].status,'pending','30 seconds away is still inside the grace window');
 await q("update public.match_players set heartbeat_at=now()-interval '41 seconds' where match_id=$1 and user_id=$2",[match,humans[1]]);
 await q('select sj_private.tick_all()');
 const done=(await q('select status,winner_id from public.matches where id=$1',[match]))[0];
 assert.equal(done.status,'completed');assert.equal(done.winner_id,humans[0]);
});
await test('One device owns a player seat until its heartbeats stop',async()=>{
 const humans=[];
 for(const [n,phone] of [['a','+919876549211'],['b','+919876549212']]) {
  const id=(await q(`insert into auth.users(id,email,email_confirmed_at,raw_app_meta_data)
   values(gen_random_uuid(),'device-${n}@example.com',now(),'{"provider":"google"}') returning id`))[0].id;
  await q("update public.profiles set full_name=$2,phone=$3,profile_completed=true where id=$1",[id,'Device '+n,phone]);
  humans.push(id);
 }
 const match=(await q("select sj_private.new_match($1,$2,null,null,'live') id",humans))[0].id;
 const beat=async device=>{
  await db.exec(`set role authenticated; set request.jwt.claim.sub='${humans[0]}';`);
  try { return await q('select public.heartbeat_match($1,$2) data',[match,device]); }
  finally { await db.exec('reset role'); }
 };
 await beat('phone-a');
 await beat('phone-a');
 await assert.rejects(()=>beat('phone-b'),/DEVICE_CONFLICT/);
 // Legacy clients send no device id and are not blocked.
 await db.exec(`set role authenticated; set request.jwt.claim.sub='${humans[0]}';`);
 try { await q('select public.heartbeat_match($1)',[match]); } finally { await db.exec('reset role'); }
 await q("update public.match_players set heartbeat_at=now()-interval '12 seconds' where match_id=$1 and user_id=$2",[match,humans[0]]);
 await beat('phone-b');
 assert.equal((await q('select device_id from public.match_players where match_id=$1 and user_id=$2',[match,humans[0]]))[0].device_id,'phone-b','a seat whose owner went quiet can be taken over');
});
await test('Waiting players are paired by the ticker, including across a rating gap',async()=>{
 const users=[];
 for(let i=0;i<4;i++) {
  const id=(await q(`insert into auth.users(id,email,email_confirmed_at,raw_app_meta_data)
   values(gen_random_uuid(),$1,now(),'{"provider":"google"}') returning id`,[`pair${i}@example.com`]))[0].id;
  await q('update public.profiles set full_name=$2,phone=$3,profile_completed=true,rating=$4 where id=$1',[id,'Pair '+i,`+9198765492${20+i}`,[1000,1000,1000,1250][i]]);
  users.push(id);
 }
 // Two players who both joined without seeing each other (the same-instant race).
 await q('delete from public.matchmaking_queue');
 await q("insert into public.matchmaking_queue(user_id,rating,joined_at) values($1,1000,now()-interval '2 seconds'),($2,1000,now()-interval '2 seconds')",[users[0],users[1]]);
 assert.equal((await q('select sj_private.pair_waiting() n'))[0].n,1);
 const made=(await q("select count(*)::int n from public.matches where mode='live' and player1_id=any($1) and player2_id=any($1)",[users.slice(0,2)]))[0].n;
 assert.equal(made,1);
 assert.equal((await q('select count(*)::int n from public.matchmaking_queue'))[0].n,0,'paired players leave the queue');
 // A 250-point gap is too wide at first, then allowed once the window has grown.

 await q("insert into public.matchmaking_queue(user_id,rating,joined_at) values($1,1000,now()-interval '2 seconds'),($2,1250,now()-interval '2 seconds')",[users[2],users[3]]);
 assert.equal((await q('select sj_private.pair_waiting() n'))[0].n,0,'250 points apart does not match yet');
 await q("update public.matchmaking_queue set joined_at=now()-interval '11 seconds'");
 assert.equal((await q('select sj_private.pair_waiting() n'))[0].n,1,'the rating window widens while waiting');
});
const {verifyBatchMatches}=await import('./batch_match.mjs');
await verifyBatchMatches({test,q,ids,asUser,rejects,assert});
await test('Every public table has RLS enabled',async()=>assert.equal((await q("select count(*)::int n from pg_tables where schemaname='public' and not rowsecurity"))[0].n,0));
}
if(!hosted) {
 const upgradeUser=(await q("insert into auth.users(id,email,email_confirmed_at) values(gen_random_uuid(),'quota-upgrade@example.invalid',now()) returning id"))[0].id;
 await q("update public.profiles set full_name='Upgrade Learner',phone='+919300009999',profile_completed=true where id=$1",[upgradeUser]);
 const upgradeBot=(await q('select id from public.profiles where is_bot and not is_banned limit 1'))[0].id;
 for(let i=0;i<4;i++) {
  const match=(await q("select sj_private.new_match($1,$2,null,null,'bot') id",[upgradeUser,upgradeBot]))[0].id;
  await q('update public.matches set status=$2 where id=$1',[match,i===1?'abandoned':i===2?'pending':'completed']);
  if(i===3) await q("update public.matches set started_at=now()-interval '1 day' where id=$1",[match]);
 }
 const oldTables=(await q("select schemaname||'.'||tablename name from pg_tables where schemaname in ('public','sj_private','auth') order by 1")).map(r=>r.name);
 const fingerprint=async()=>{
  const rows=[];
  for(const name of oldTables) {
   assert.match(name,/^[a-z_]+\.[a-z_]+$/);
   rows.push((await q(`select '${name}' name,count(*)::int n,md5(coalesce(string_agg(md5(row_to_json(t)::text),'' order by md5(row_to_json(t)::text)),'')) hash from ${name} t`))[0]);
  }
  return rows;
 };
 const before=await fingerprint();
 await db.exec(await readFile(root+'supabase/migrations/202612040044_daily_match_limit.sql','utf8'));
 await test('Daily quota upgrade preserves all existing data and counts today\'s three starts',async()=>{
  assert.deepEqual(await fingerprint(),before);
  assert.equal((await q('select sj_private.remaining_match_chances($1) n',[upgradeUser]))[0].n,2);
 });
 await db.exec(await readFile(root+'supabase/migrations/202612120047_match_coins.sql','utf8'));
 await test('Coins upgrade preserves all existing data and starts everyone at 100',async()=>{
  assert.deepEqual(await fingerprint(),before);
  assert.equal((await q('select sj_private.coin_balance($1) n',[upgradeUser]))[0].n,100);
 });
 const beforeMixed=await fingerprint();
 await db.exec(await readFile(root+'supabase/migrations/202612140050_mixed_battles.sql','utf8'));
 await test('Mixed battle upgrade preserves all existing data',async()=>{
  assert.deepEqual(await fingerprint(),beforeMixed);
 });
 const today=(await q("select id from public.daily_challenges where challenge_date=(now() at time zone 'Asia/Kolkata')::date"))[0].id;
 const tomorrow=(await q("select sj_private.generate_daily((now() at time zone 'Asia/Kolkata')::date+1) id"))[0].id;
 assert.ok((await q('select count(*)::int n from public.daily_attempts where challenge_id=$1',[today]))[0].n>0);
 await db.exec(await readFile(root+'supabase/migrations/202612230051_twenty_second_rounds.sql','utf8'));
 await test('20 seconds: a started Daily keeps its timers and can still be saved; the next one changes',async()=>{
  const seconds=id=>q("select (snapshot->>'time_limit_seconds')::int s from public.daily_challenge_questions where challenge_id=$1 order by question_index",[id]).then(rows=>rows.map(r=>r.s));
  assert.deepEqual(await seconds(today),[40,15,40,15]);
  assert.deepEqual(await seconds(tomorrow),[40,20,40,20]);
  for(const id of [today,tomorrow]) await q('update public.daily_challenges set title=title where id=$1',[id]);
  await rejects(()=>q("update public.daily_challenge_questions set snapshot=snapshot||'{\"time_limit_seconds\":15}' where challenge_id=$1 and question_index=1",[tomorrow]),/FOUR_SUBJECT_QUESTIONS_REQUIRED/);
  const later=(await q("select sj_private.generate_daily((now() at time zone 'Asia/Kolkata')::date+9) id"))[0].id;
  assert.deepEqual(await seconds(later),[40,20,40,20]);
 });
}
const {verifyMatchCoins}=await import('./match_coins.mjs');
await verifyMatchCoins({test,q,rejects,assert});
if(!hosted) {
 const {verifyMixedBattles}=await import('./mixed_battles.mjs');
 await verifyMixedBattles({db,test,q,rejects,assert});
 const {verifyTopicTests}=await import('./topic_tests.mjs');
 await verifyTopicTests({db,test,q,rejects,assert});
 const {verifyVideoLessons}=await import('./video_lessons.mjs');
 await verifyVideoLessons({db,test,q,asUser,rejects,assert});
 const {verifyGlobalChat}=await import('./global_chat.mjs');
 await verifyGlobalChat({db,test,q,rejects,assert});
}
console.log(`\n${tests} database checks passed (${hosted?'real disposable Supabase':'local PostgreSQL harness'}).`);
} finally { await db.close(); }
