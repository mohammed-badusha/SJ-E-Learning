// Fresh players per scenario keep coin tests independent of legacy load fixtures.
export async function verifyMatchCoins({test,q,rejects,assert}) {
 let serial=0;
 const player=async()=>{
  const n=++serial;
  const uid=(await q("insert into auth.users(id,email,email_confirmed_at) values(gen_random_uuid(),$1,now()) returning id",[`coins-${Date.now()}-${n}@example.invalid`]))[0].id;
  await q('update public.profiles set full_name=$2,phone=$3,profile_completed=true where id=$1',[uid,'Coin Learner '+n,'+91910000'+String(n).padStart(4,'0')]);
  return uid;
 };
 const as=async(uid,sql,params=[])=>{
  await q('set role authenticated');
  await q(`set request.jwt.claim.sub='${uid}'`);
  try{return await q(sql,params);}finally{await q('reset role');}
 };
 const state=async uid=>(await as(uid,'select public.get_daily_match_chances() data'))[0].data;
 const coins=async uid=>(await state(uid)).coins;
 const bot=(await q('select id from public.profiles where is_bot and not is_banned limit 1'))[0].id;
 const make=async(a,b=bot,mode='bot')=>(await q('select sj_private.new_match($1,$2,null,null,$3) id',[a,b,mode]))[0].id;
 const finish=(mid,winner=null)=>q('select sj_private.finalize_match($1,$2)',[mid,winner]);
 const stakes=async mid=>(await q('select count(*)::int n from sj_private.coin_stakes where match_id=$1',[mid]))[0].n;
 const lose=async(uid,times)=>{for(let i=0;i<times;i++)await finish(await make(uid),bot);};

 await test('Coins: new players have 100, the old five-heart fields and an IST reset',async()=>{
  const data=await state(await player());
  assert.equal(data.coins,100);assert.equal(data.entry_fee,20);
  assert.equal(data.limit,5);assert.equal(data.remaining,5);assert.equal(data.used,0);
  const reset=new Date(data.resets_at);assert.equal(reset.getUTCHours(),18);assert.equal(reset.getUTCMinutes(),30);
  assert.ok(reset>new Date(data.server_now));
 });
 await test('Coins: searching and cancelling cost nothing',async()=>{
  await q('delete from public.matchmaking_queue');
  const uid=await player();
  await as(uid,'select public.join_matchmaking()');await as(uid,'select public.get_matchmaking_status()');
  await as(uid,'select public.leave_matchmaking()');
  assert.equal(await coins(uid),100);
 });
 await test('Coins: the countdown takes 20 from both players exactly once',async()=>{
  const a=await player(),b=await player();const mid=await make(a,b,'live');
  assert.equal(await coins(a),80);assert.equal(await coins(b),80);
  await q('select sj_private.consume_match_chances($1)',[mid]);
  await as(a,'select public.join_matchmaking()');await as(a,'select public.start_bot_match()');
  assert.equal(await coins(a),80);assert.equal(await coins(b),80);
  assert.equal(await stakes(mid),2);
 });
 await test('Coins: the winner gets their own 20 back once, the loser does not',async()=>{
  const a=await player(),b=await player();const mid=await make(a,b,'live');
  await finish(mid,a);
  assert.equal(await coins(a),100);assert.equal(await coins(b),80);
  await finish(mid,a);await q("update public.matches set status='completed' where id=$1",[mid]);
  assert.equal(await coins(a),100);assert.equal(await coins(b),80);
 });
 await test('Coins: a draw returns both stakes',async()=>{
  const a=await player(),b=await player();const mid=await make(a,b,'live');
  await finish(mid);
  assert.equal((await q('select winner_id from public.matches where id=$1',[mid]))[0].winner_id,null);
  assert.equal(await coins(a),100);assert.equal(await coins(b),100);
 });
 await test('Coins: leaving a match loses the stake to the opponent',async()=>{
  const a=await player(),b=await player();const mid=await make(a,b,'live');
  await as(a,'select public.forfeit_match($1)',[mid]);
  assert.equal(await coins(a),80);assert.equal(await coins(b),100);
 });
 await test('Coins: an abandoned match returns both stakes',async()=>{
  const a=await player(),b=await player();const mid=await make(a,b,'live');
  await q('select sj_private.finalize_match($1,null,true)',[mid]);
  assert.equal(await coins(a),100);assert.equal(await coins(b),100);
 });
 await test('Coins: only a lost bot match costs 20 and the bot holds no coins',async()=>{
  const uid=await player();
  const lost=await make(uid);await finish(lost,bot);assert.equal(await coins(uid),80);
  const won=await make(uid);await finish(won,uid);assert.equal(await coins(uid),80);
  assert.equal(await stakes(won),1);
  assert.equal((await q('select count(*)::int n from sj_private.coin_wallets where user_id=$1',[bot]))[0].n,0);
 });
 await test('Coins: five losses empty the day and block every way into a match',async()=>{
  const uid=await player();await lose(uid,5);
  assert.equal(await coins(uid),0);assert.equal((await state(uid)).remaining,0);
  await rejects(()=>make(uid),/DAILY_MATCH_LIMIT_REACHED/);
  await rejects(()=>as(uid,'select public.join_matchmaking()'),/DAILY_MATCH_LIMIT_REACHED/);
  await rejects(()=>as(uid,'select public.start_bot_match()'),/DAILY_MATCH_LIMIT_REACHED/);
 });
 await test('Coins: a winner is never limited to five matches and never passes 100',async()=>{
  const uid=await player();
  for(let i=0;i<7;i++)await finish(await make(uid),uid);
  assert.equal(await coins(uid),100);assert.equal((await state(uid)).remaining,5);
 });
 await test('Coins: nobody is charged when one player cannot pay',async()=>{
  const broke=await player(),fresh=await player();await lose(broke,5);
  const matches=(await q('select count(*)::int n from public.matches'))[0].n;
  const cycles=await q('select * from public.player_question_cycles where user_id=$1',[fresh]);
  await rejects(()=>make(fresh,broke,'live'),/DAILY_MATCH_LIMIT_REACHED/);
  assert.equal(await coins(fresh),100);
  assert.equal((await q('select count(*)::int n from public.matches'))[0].n,matches);
  assert.deepEqual(await q('select * from public.player_question_cycles where user_id=$1',[fresh]),cycles);
 });
 await test('Coins: the bot fallback charges only after the search timeout',async()=>{
  await q('delete from public.matchmaking_queue');const uid=await player();
  await as(uid,'select public.join_matchmaking()');
  await rejects(()=>as(uid,'select public.start_bot_match()'),/SEARCH_NOT_EXPIRED/);
  assert.equal(await coins(uid),100);
  await q("update public.matchmaking_queue set joined_at=now()-interval '20 seconds' where user_id=$1",[uid]);
  const mid=(await as(uid,'select public.start_bot_match() data'))[0].data.match_id;
  assert.ok(mid);assert.equal(await coins(uid),80);
 });
 await test('Coins: a failed question preparation rolls back the match and the charge',async()=>{
  const uid=await player();
  await q("create function sj_private.coin_test_failure() returns trigger language plpgsql as $$ begin raise exception 'COIN_TEST_FAILURE'; end $$");
  await q('create trigger coin_test_failure before insert on public.match_questions for each row execute function sj_private.coin_test_failure()');
  try{await rejects(()=>make(uid),/COIN_TEST_FAILURE/);}finally{await q('drop trigger coin_test_failure on public.match_questions');await q('drop function sj_private.coin_test_failure()');}
  assert.equal(await coins(uid),100);
 });
 await test('Coins: every IST day starts at exactly 100, whatever was lost',async()=>{
  const rich=await player(),poor=await player();
  await lose(rich,1);await lose(poor,3);
  const late=await make(rich);
  // Move everything to yesterday, including a match still being played.
  for(const table of ['coin_wallets','coin_stakes'])
   await q(`update sj_private.${table} set coin_day=coin_day-1 where user_id in($1,$2)`,[rich,poor]);
  assert.equal(await coins(rich),100);assert.equal(await coins(poor),100);
  await finish(late,rich);
  assert.equal(await coins(rich),100,'a match from yesterday pays into yesterday');
  assert.equal((await q('select balance from sj_private.coin_wallets where user_id=$1',[rich]))[0].balance,80);
  assert.deepEqual((await q("select sj_private.match_day('2026-12-04 18:29:59.999+00')::text before, sj_private.match_day('2026-12-04 18:30:00+00')::text after"))[0],{before:'2026-12-04',after:'2026-12-05'});
 });
 await test('Coins: queued players who cannot pay never block the others',async()=>{
  await q('delete from public.matchmaking_queue');
  const broke=await player(),a=await player(),b=await player();await lose(broke,5);
  await q("insert into public.matchmaking_queue(user_id,rating,joined_at) values($1,0,now()-interval '2 seconds'),($2,0,now()-interval '2 seconds'),($3,0,now()-interval '2 seconds')",[broke,a,b]);
  assert.equal((await q('select sj_private.pair_waiting() n'))[0].n,1);
  assert.equal(await coins(a),80);assert.equal(await coins(b),80);
  assert.equal((await q('select count(*)::int n from public.matchmaking_queue where user_id=$1',[broke]))[0].n,0);
 });
 await test('Coins: clients cannot read, forge or move coins',async()=>{
  const uid=await player();
  for(const sql of ['select * from sj_private.coin_wallets','update sj_private.coin_wallets set balance=999',
   'delete from sj_private.coin_stakes','select sj_private.coin_balance(auth.uid())',
   "select sj_private.consume_match_chances(gen_random_uuid())",'insert into public.matches(mode,player1_id,player2_id) values(\'bot\',auth.uid(),auth.uid())'])
   await rejects(()=>as(uid,sql),/permission denied/);
  assert.equal(await coins(uid),100);
  assert.equal((await q("select count(*)::int n from pg_tables where schemaname='sj_private' and tablename like 'coin_%' and not rowsecurity"))[0].n,0);
 });
 await test('Coins: matches keep four rounds, scoring, XP and trophies',async()=>{
  const a=await player(),b=await player();const mid=await make(a,b,'live');
  const rounds=await q("select question_index,question_id,(snapshot->>'time_limit_seconds')::int seconds,(snapshot->>'correct_option_id')::uuid option from public.match_questions where match_id=$1 order by question_index",[mid]);
  assert.equal(rounds.length,4);assert.equal(new Set(rounds.map(r=>r.question_id)).size,4);assert.deepEqual(rounds.map(r=>r.seconds),[40,40,15,15]);
  assert.deepEqual((await q('select xp,trophies from public.profiles where id=$1',[a]))[0],{xp:0,trophies:0});
  for(const r of rounds) await q('insert into public.match_answers(match_id,question_index,user_id,option_id,is_correct,response_ms,points) values($1,$2,$3,$4,true,1000,sj_private.battle_score(true,1000,40))',[mid,r.question_index,a,r.option]);
  await finish(mid,a);
  assert.deepEqual((await q('select xp,trophies from public.profiles where id=$1',[a]))[0],{xp:32,trophies:15});
  assert.deepEqual((await q('select xp,trophies from public.profiles where id=$1',[b]))[0],{xp:5,trophies:0});
  assert.equal(await coins(a),100);assert.equal(await coins(b),80);
 });
}
