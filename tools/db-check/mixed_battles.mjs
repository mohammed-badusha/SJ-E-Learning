// Migration 050: one round per subject in a fixed order, with random bot times.
export async function verifyMixedBattles({db,test,q,rejects,assert}) {
 let serial=0;
 const player=async()=>{
  const n=++serial;
  const uid=(await q("insert into auth.users(id,email,email_confirmed_at) values(gen_random_uuid(),$1,now()) returning id",[`mixed-${Date.now()}-${n}@example.invalid`]))[0].id;
  await q('update public.profiles set full_name=$2,phone=$3,profile_completed=true where id=$1',[uid,'Mixed Learner '+n,'+91920000'+String(n).padStart(4,'0')]);
  return uid;
 };
 const bot=(await q('select id from public.profiles where is_bot and not is_banned limit 1'))[0].id;
 const make=async(a,b=bot,mode='bot')=>(await q('select sj_private.new_match($1,$2,null,null,$3) id',[a,b,mode]))[0].id;
 const transaction=async fn=>{await q('begin');try {await fn();} finally {await q('rollback');}};
 const subjects=['reasoning','quant','general-awareness','english'];
 const rounds=mid=>q(`select mq.question_index,mq.question_id,c.slug,(mq.snapshot->>'time_limit_seconds')::int seconds
   from public.match_questions mq join public.questions question on question.id=mq.question_id
   join public.categories c on c.id=question.category_id where mq.match_id=$1 order by mq.question_index`,[mid]);

 await test('Mixed battles: Reasoning, Maths, GK then English with their own timers',async()=>{
  for(const mode of ['bot','live']) {
   const a=await player(),b=mode==='live'?await player():bot;
   const made=await rounds(await make(a,b,mode));
   assert.deepEqual(made.map(r=>[r.question_index,r.slug,r.seconds]),
    [[0,'reasoning',40],[1,'quant',40],[2,'general-awareness',20],[3,'english',20]]);
  }
  // The Daily Challenge keeps its own subject order.
  assert.deepEqual((await q('select subject_slug from public.battle_rounds order by round_index')).map(r=>r.subject_slug),
   ['reasoning','general-awareness','quant','english']);
 });

 await test('Mixed battles: no question repeats until a subject bag is used up',()=>transaction(async()=>{
  const a=await player(),b=await player(),seen=new Set();
  for(let i=0;i<3;i++) {
   const mid=await make(a,b,'live');
   for(const row of await rounds(mid)) {
    assert.ok(!seen.has(row.question_id),'a question repeated before the bag was used up');
    seen.add(row.question_id);
   }
   await q('select sj_private.finalize_match($1,$2)',[mid,null]);
  }
  const used=await q('select next_index from public.player_question_cycles where user_id=any($1)',[[a,b]]);
  assert.equal(used.length,8);
  assert.ok(used.every(row=>row.next_index===3));
  // Past the end of every bag the next match still gets four questions.
  await q('update public.player_question_cycles set next_index=cardinality(question_ids) where user_id=any($1)',[[a,b]]);
  assert.equal(new Set((await rounds(await make(a,b,'live'))).map(r=>r.question_id)).size,4);
 }));

 await test('Mixed battles: the draw prefers questions neither player has seen',()=>transaction(async()=>{
  const a=await player(),b=await player();
  const subject=(await q("select id from public.categories where slug='reasoning'"))[0].id;
  for(const uid of [a,b]) await q('select sj_private.prepare_question_cycle($1,$2)',[uid,subject]);
  const pool=(await q("select id from public.questions where category_id=$1 and status='published' order by id",[subject])).map(r=>r.id);
  const fresh=pool[pool.length-1];
  for(const uid of [a,b]) await q('update public.player_question_cycles set question_ids=$3,next_index=$4 where user_id=$1 and category_id=$2',
   [uid,subject,pool,pool.length-1]);
  assert.equal((await rounds(await make(a,b,'live')))[0].question_id,fresh);
 }));

 await test('Mixed battles: bot times are random within 25-38s and 9-13s',async()=>{
  for(const [duration,lower,upper] of [[40,25000,38000],[20,9000,13000],[15,9000,13000]]) {
   const samples=(await q('select sj_private.bot_response_ms($1,$2,n%2=0) ms from generate_series(1,400) n',['Balanced',duration])).map(r=>r.ms);
   assert.ok(samples.every(ms=>ms>=lower&&ms<upper),`${duration}s answers outside ${lower}-${upper}`);
   assert.ok(new Set(samples).size>200,`${duration}s answer times were not random`);
  }
  const mid=await make(await player());
  const plans=await q('select question_index,response_ms,will_be_correct from public.bot_plans where match_id=$1 order by question_index',[mid]);
  assert.ok(plans.every(p=>p.question_index<2
   ?p.response_ms>=25000&&p.response_ms<38000
   :p.response_ms>=9000&&p.response_ms<13000));
  const correct=plans.filter(p=>p.will_be_correct).length;
  assert.ok(correct>=2&&correct<=4);
 });

 await test('Mixed battles: the server plays all four rounds to the end',()=>transaction(async()=>{
  const a=await player(),mid=await make(a);
  for(let tick=0;tick<20;tick++) {
   const match=(await q('select status,phase,current_question_index question_index from public.matches where id=$1',[mid]))[0];
   if(match.status==='completed') break;
   // Move the clock to just after the bot's planned answer, before the deadline.
   await q(`update public.match_questions mq set
     started_at=now()-make_interval(secs=>(p.response_ms+200)/1000.0),deadline_at=now()+interval '1 second'
     from public.bot_plans p where mq.match_id=$1 and mq.question_index=$2 and p.match_id=mq.match_id
     and p.question_index=mq.question_index and mq.started_at is not null and $3='question'`,[mid,match.question_index,match.phase]);
   await q("update public.matches set next_tick_at=now()-interval '1 second',started_at=now()-interval '1 second' where id=$1",[mid]);
   await q('select sj_private.tick_match($1)',[mid]);
   if(match.phase==='question') {
    await q("update public.match_questions set deadline_at=now()-interval '1 second' where match_id=$1 and question_index=$2",[mid,match.question_index]);
    await q("update public.matches set next_tick_at=now()-interval '1 second' where id=$1",[mid]);
    await q('select sj_private.tick_match($1)',[mid]);
   }
  }
  assert.equal((await q('select status from public.matches where id=$1',[mid]))[0].status,'completed');
  const answers=await q(`select a.question_index from public.match_answers a join public.bot_plans p
    on p.match_id=a.match_id and p.question_index=a.question_index where a.match_id=$1 and a.user_id=$2
    and a.response_ms=p.response_ms`,[mid,bot]);
  assert.equal(answers.length,4,'the bot answers every round at its planned time');
 }));

 await test('Mixed battles: every subject needs a playable question before queueing',async()=>{
  const uid=await player();
  for(const slug of subjects) {
   await db.exec('begin');
   try {
    assert.equal((await q('select sj_private.battle_pool_ready() ready'))[0].ready,true);
    await q("update public.questions set status='draft' where category_id=(select id from public.categories where slug=$1)",[slug]);
    assert.equal((await q('select sj_private.battle_pool_ready() ready'))[0].ready,false,`${slug} is required`);
    await db.exec(`set role authenticated; set request.jwt.claim.sub='${uid}';`);
    await rejects(()=>q('select public.join_matchmaking()'),/NOT_ENOUGH_QUESTIONS/);
   } finally {await db.exec('rollback');await db.exec('reset role');}
  }
 });

 await test('Mixed battles: clients cannot call the picker or create matches',async()=>{
  const uid=await player();
  await db.exec(`set role authenticated; set request.jwt.claim.sub='${uid}';`);
  try {
   for(const sql of ['select sj_private.next_match_question(auth.uid(),auth.uid(),gen_random_uuid(),\'bot\')',
     "select sj_private.new_match(auth.uid(),auth.uid(),null,null,'bot')",'select * from public.bot_plans'])
    await rejects(()=>q(sql),/permission denied/);
  } finally {await db.exec('reset role');}
 });
}
