// Fresh players per scenario keep quota tests independent of legacy load fixtures.
export async function verifyDailyMatchLimit({test,q,rejects,assert}) {
 let serial=0;
 const player=async()=>{
  const n=++serial;
  const uid=(await q("insert into auth.users(id,email,email_confirmed_at) values(gen_random_uuid(),$1,now()) returning id",[`daily-quota-${Date.now()}-${n}@example.invalid`]))[0].id;
  await q('update public.profiles set full_name=$2,phone=$3,profile_completed=true where id=$1',[uid,'Quota Learner '+n,'+91910000'+String(n).padStart(4,'0')]);
  return uid;
 };
 const as=async(uid,sql,params=[])=>{
  await q('set role authenticated');
  await q(`set request.jwt.claim.sub='${uid}'`);
  try{return await q(sql,params);}finally{await q('reset role');}
 };
 const state=async uid=>(await as(uid,'select public.get_daily_match_chances() data'))[0].data;
 const bot=(await q('select id from public.profiles where is_bot and not is_banned limit 1'))[0].id;
 const make=async(a,b=bot,mode='bot')=>(await q('select sj_private.new_match($1,$2,null,null,$3) id',[a,b,mode]))[0].id;
 const finish=mid=>q('select sj_private.finalize_match($1,null)',[mid]);
 await test('Daily quota: new players have five server-owned chances and an IST reset',async()=>{
  const uid=await player();const data=await state(uid);
  assert.equal(data.limit,5);assert.equal(data.remaining,5);assert.equal(data.used,0);
  const reset=new Date(data.resets_at);assert.equal(reset.getUTCHours(),18);assert.equal(reset.getUTCMinutes(),30);
  assert.ok(reset>new Date(data.server_now));
 });
 await test('Daily quota: repeated searches and cancellation consume no hearts',async()=>{
  await q('delete from public.matchmaking_queue');
  const uid=await player();
  await as(uid,'select public.join_matchmaking()');await as(uid,'select public.get_matchmaking_status()');
  await as(uid,'select public.leave_matchmaking()');
  assert.equal((await state(uid)).remaining,5);
 });
 await test('Daily quota: a human countdown charges both players exactly once',async()=>{
  const a=await player(),b=await player();const mid=await make(a,b,'live');
  assert.equal((await q('select status from public.matches where id=$1',[mid]))[0].status,'pending');
  assert.equal((await state(a)).remaining,4);assert.equal((await state(b)).remaining,4);
  await q('select sj_private.consume_match_chances($1)',[mid]);
  await as(a,'select public.join_matchmaking()');await as(a,'select public.start_bot_match()');
  assert.equal((await state(a)).remaining,4);assert.equal((await state(b)).remaining,4);
  assert.equal((await q('select count(*)::int n from sj_private.daily_match_chances where match_id=$1',[mid]))[0].n,2);
 });
 await test('Daily quota: humans and bots share one five-game allowance',async()=>{
  const a=await player(),b=await player();
  for(let i=0;i<5;i++){const mid=await make(a,i%2?b:bot,i%2?'live':'bot');assert.equal((await state(a)).remaining,4-i);await finish(mid);}
  await rejects(()=>make(a),/DAILY_MATCH_LIMIT_REACHED/);
  await rejects(()=>as(a,'select public.join_matchmaking()'),/DAILY_MATCH_LIMIT_REACHED/);
  await rejects(()=>as(a,'select public.start_bot_match()'),/DAILY_MATCH_LIMIT_REACHED/);
  assert.equal((await state(a)).remaining,0);
  assert.equal((await q('select count(*)::int n from sj_private.daily_match_chances where user_id=$1',[bot]))[0].n,0,'system bots have no human quota');
 });
 await test('Daily quota: no partial charge when one human has no chances',async()=>{
  const full=await player(),fresh=await player();
  for(let i=0;i<5;i++)await finish(await make(full));
  const matches=(await q('select count(*)::int n from public.matches'))[0].n;
  const cycles=await q('select * from public.player_question_cycles where user_id=$1',[fresh]);
  await rejects(()=>make(fresh,full,'live'),/DAILY_MATCH_LIMIT_REACHED/);
  assert.equal((await state(fresh)).remaining,5);
  assert.equal((await q('select count(*)::int n from public.matches'))[0].n,matches);
  assert.deepEqual(await q('select * from public.player_question_cycles where user_id=$1',[fresh]),cycles);
 });
 await test('Daily quota: valid bot fallback spends one only after the search timeout',async()=>{
  await q('delete from public.matchmaking_queue');const uid=await player();
  await as(uid,'select public.join_matchmaking()');
  await rejects(()=>as(uid,'select public.start_bot_match()'),/SEARCH_NOT_EXPIRED/);
  assert.equal((await state(uid)).remaining,5);
  await q("update public.matchmaking_queue set joined_at=now()-interval '20 seconds' where user_id=$1",[uid]);
  const mid=(await as(uid,'select public.start_bot_match() data'))[0].data.match_id;
  assert.ok(mid);assert.equal((await state(uid)).remaining,4);
 });
 await test('Daily quota: failed question preparation rolls back the match and its charge',async()=>{
  const uid=await player();
  await q("create function sj_private.quota_test_failure() returns trigger language plpgsql as $$ begin raise exception 'QUOTA_TEST_FAILURE'; end $$");
  await q('create trigger quota_test_failure before insert on public.match_questions for each row execute function sj_private.quota_test_failure()');
  try{await rejects(()=>make(uid),/QUOTA_TEST_FAILURE/);}finally{await q('drop trigger quota_test_failure on public.match_questions');await q('drop function sj_private.quota_test_failure()');}
  assert.equal((await state(uid)).remaining,5);
 });
 await test('Daily quota: abandoned games keep their charge and finalization does not charge again',async()=>{
  const uid=await player();const mid=await make(uid);
  await q("update public.matches set status='abandoned' where id=$1",[mid]);
  assert.equal((await state(uid)).remaining,4);
  await finish(mid);assert.equal((await state(uid)).remaining,4);
 });
 await test('Daily quota: midnight IST selects a fresh allowance without cron or profile writes',async()=>{
  const uid=await player();await finish(await make(uid));
  await q("update sj_private.daily_match_chances set match_day=match_day-1 where user_id=$1",[uid]);
  await q("update sj_private.daily_match_counts set match_day=match_day-1 where user_id=$1",[uid]);
  assert.equal((await state(uid)).remaining,5);
  assert.deepEqual((await q("select sj_private.match_day('2026-12-04 18:29:59.999+00')::text before, sj_private.match_day('2026-12-04 18:30:00+00')::text after"))[0],{before:'2026-12-04',after:'2026-12-05'});
 });
 await test('Daily quota: exhausted stale queue entries cannot block eligible matches',async()=>{
  await q('delete from public.matchmaking_queue');
  const exhausted=await player(),a=await player(),b=await player();
  for(let i=0;i<5;i++)await finish(await make(exhausted));
  await q("insert into public.matchmaking_queue(user_id,rating,joined_at) values($1,0,now()-interval '2 seconds'),($2,0,now()-interval '2 seconds'),($3,0,now()-interval '2 seconds')",[exhausted,a,b]);
  assert.equal((await q('select sj_private.pair_waiting() n'))[0].n,1);
  assert.equal((await state(a)).remaining,4);assert.equal((await state(b)).remaining,4);
  assert.equal((await q('select count(*)::int n from public.matchmaking_queue where user_id=$1',[exhausted]))[0].n,0);
 });
 await test('Daily quota: clients cannot inspect or forge counters and internal charging',async()=>{
  const uid=await player();
  for(const sql of ['select * from sj_private.daily_match_counts','delete from sj_private.daily_match_chances',
   "select sj_private.consume_match_chances(gen_random_uuid())",'insert into public.matches(mode,player1_id,player2_id) values(\'bot\',auth.uid(),auth.uid())'])
   await rejects(()=>as(uid,sql),/permission denied/);
  assert.equal((await state(uid)).remaining,5);
  assert.equal((await q("select count(*)::int n from pg_tables where schemaname='sj_private' and tablename like 'daily_match_%' and not rowsecurity"))[0].n,0);
 });
 await test('Daily quota: started games retain four Maths rounds, scoring, XP and trophies',async()=>{
  const a=await player(),b=await player();const mid=await make(a,b,'live');
  const rounds=await q("select question_index,question_id,(snapshot->>'time_limit_seconds')::int seconds,(snapshot->>'correct_option_id')::uuid option from public.match_questions where match_id=$1 order by question_index",[mid]);
  assert.equal(rounds.length,4);assert.equal(new Set(rounds.map(r=>r.question_id)).size,4);assert.ok(rounds.every(r=>r.seconds===40));
  assert.deepEqual((await q('select xp,trophies from public.profiles where id=$1',[a]))[0],{xp:0,trophies:0});
  for(const r of rounds) await q('insert into public.match_answers(match_id,question_index,user_id,option_id,is_correct,response_ms,points) values($1,$2,$3,$4,true,1000,sj_private.battle_score(true,1000,40))',[mid,r.question_index,a,r.option]);
  await q('select sj_private.finalize_match($1,$2)',[mid,a]);
  assert.deepEqual((await q('select xp,trophies from public.profiles where id=$1',[a]))[0],{xp:32,trophies:15});
  assert.deepEqual((await q('select xp,trophies from public.profiles where id=$1',[b]))[0],{xp:5,trophies:0});
  assert.equal((await state(a)).remaining,4);assert.equal((await state(b)).remaining,4);
 });
}
