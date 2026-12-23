// Migration 052: ten-question topic tests, plus migration 051's 20 second rounds.
export async function verifyTopicTests({db,test,q,rejects,assert}) {
 let serial=0;
 const player=async()=>{
  const n=++serial;
  const uid=(await q("insert into auth.users(id,email,email_confirmed_at) values(gen_random_uuid(),$1,now()) returning id",[`topic-${Date.now()}-${n}@example.invalid`]))[0].id;
  await q('update public.profiles set full_name=$2,phone=$3,profile_completed=true where id=$1',[uid,'Topic Learner '+n,'+91930000'+String(n).padStart(4,'0')]);
  return uid;
 };
 const as=async(uid,sql,params=[])=>{
  await db.exec(`set role authenticated; set request.jwt.claim.sub='${uid}';`);
  let failure;
  try {return (await q(sql,params))[0].data;}
  catch(error) {failure=error;throw error;}
  finally {try {await db.exec('reset role');} catch(error) {if(!failure) throw error;}}
 };
 const transaction=async fn=>{await q('begin');try {await fn();} finally {await q('rollback');}};
 const topicOf=async slug=>(await q(`select s.id from public.subtopics s join public.categories c on c.id=s.category_id
   join public.questions x on x.subtopic_id=s.id and x.status='published' where c.slug=$1 group by s.id order by count(*) desc limit 1`,[slug]))[0].id;
 const start=(uid,topic)=>as(uid,'select public.start_topic_test($1) data',[topic]);
 const submit=(uid,id,answers,finish=true)=>as(uid,'select public.submit_topic_test($1,$2::jsonb,$3) data',[id,JSON.stringify(answers),finish]);
 const row=(uid,topic)=>q('select * from public.topic_tests where user_id=$1 and subtopic_id=$2',[uid,topic]).then(r=>r[0]);
 const listed=async(uid,topic)=>(await as(uid,'select public.get_topic_tests() data')).flatMap(s=>s.topics).find(t=>t.id===topic);
 const size=async(topic,wanted)=>{
  await q(`update public.questions set status='archived' where subtopic_id=$1 and id not in
    (select id from sj_private.topic_questions($1) id order by id limit $2)`,[topic,wanted]);
  assert.equal((await q('select count(*)::int n from sj_private.topic_questions($1)',[topic]))[0].n,wanted);
 };
 const blank=Array(10).fill(null);
 const quant=await topicOf('quant'),english=await topicOf('english');

 await test('Topic tests: ten safe questions, one clock per subject, and a running test resumes',()=>transaction(async()=>{
  const uid=await player();
  for(const [topic,seconds] of [[quant,420],[english,200],[await topicOf('reasoning'),420],[await topicOf('general-awareness'),200]]) {
   const made=await start(uid,topic);
   assert.equal(made.questions.length,10);
   assert.equal(new Set(made.questions.map(x=>x.id)).size,10);
   assert.equal(made.total_seconds,seconds);
   assert.ok(made.remaining_ms>seconds*1000-5000&&made.remaining_ms<=seconds*1000);
   assert.deepEqual(made.answers,blank);
   assert.ok(made.questions.every(x=>x.options.length===4));
   assert.ok(!/correct_option_id|explanation|is_correct/.test(JSON.stringify(made)));
  }
  const first=await start(uid,quant);
  const picked=[first.questions[0].options[2].id,...Array(9).fill(null)];
  assert.deepEqual(await submit(uid,first.attempt_id,picked,false),{saved:true});
  const again=await start(uid,quant);
  assert.equal(again.attempt_id,first.attempt_id);
  assert.deepEqual(again.answers,picked);
  assert.deepEqual(again.questions,first.questions);
  assert.equal((await listed(uid,quant)).in_progress,true);
  assert.equal((await listed(uid,quant)).done_count,0,'questions count as done only after the test');
 }));

 await test('Topic tests: the server scores, repeats a result safely and gives no XP',()=>transaction(async()=>{
  const uid=await player();
  const money=()=>q('select xp,trophies,rating from public.profiles where id=$1',[uid]);
  const before=await money();
  await size(quant,40);
  const made=await start(uid,quant),saved=await row(uid,quant);
  const answers=saved.questions.map((x,i)=>i===9?null:i===8?x.options.find(o=>o.id!==x.correct_option_id).id:x.correct_option_id);
  const result=await submit(uid,made.attempt_id,answers);
  assert.deepEqual([result.correct_count,result.skipped_count,result.total,result.best_score,result.is_new_best,result.done_count],[8,1,10,8,true,10]);
  assert.deepEqual(result.questions.map(x=>x.is_correct),[true,true,true,true,true,true,true,true,false,false]);
  assert.equal(result.questions[9].selected_option_id,null);
  assert.ok(result.questions.every(x=>x.correct_option_id&&x.explanation));
  assert.deepEqual(await submit(uid,made.attempt_id,blank),result,'a repeated submit changes nothing');
  assert.deepEqual(await money(),before);
  const worse=await start(uid,quant);
  const low=await submit(uid,worse.attempt_id,blank);
  assert.deepEqual([low.correct_count,low.best_score,low.is_new_best],[0,8,false]);
  const shown=await listed(uid,quant);
  assert.deepEqual([shown.best_score,shown.done_count,shown.question_count,shown.in_progress],[8,20,40,false]);
 }));

 await test('Topic tests: nothing repeats until the topic is finished, then a new round starts',()=>transaction(async()=>{
  const uid=await player();
  await size(quant,35);
  const seen=new Set(),take=async()=>{
   const made=await start(uid,quant);
   const ids=made.questions.map(x=>x.id);
   assert.equal(new Set(ids).size,10);
   const result=await submit(uid,made.attempt_id,blank);
   return {ids,result};
  };
  for(let i=0;i<3;i++) for(const id of (await take()).ids) {assert.ok(!seen.has(id),'repeated early');seen.add(id);}
  const last=await take();
  assert.equal(last.ids.filter(id=>!seen.has(id)).length,5,'the last five new questions come first');
  assert.equal(last.result.done_count,35);
  const round=await take();
  assert.equal(round.result.done_count,10,'a new round counts from the start');
  assert.equal(round.ids.filter(id=>last.ids.includes(id)).length,0,'the latest questions rest first');
  const second=new Set(round.ids);
  for(let i=0;i<2;i++) for(const id of (await take()).ids) {assert.ok(!second.has(id));second.add(id);}
 }));

 await test('Topic tests: a new question joins the current round',()=>transaction(async()=>{
  const uid=await player();
  await size(quant,10);
  const made=await start(uid,quant);await submit(uid,made.attempt_id,blank);
  const extra=(await q("select id from public.questions where subtopic_id=$1 and status='archived' limit 1",[quant]))[0].id;
  await q("update public.questions set status='published' where id=$1",[extra]);
  assert.ok((await start(uid,quant)).questions.some(x=>x.id===extra));
 }));

 await test('Topic tests: fewer than ten questions stays closed and opens by itself',()=>transaction(async()=>{
  const uid=await player();
  await size(quant,9);
  assert.equal((await listed(uid,quant)).question_count,9);
  await q('savepoint small');
  await rejects(()=>start(uid,quant),/NOT_ENOUGH_QUESTIONS/);
  await q('rollback to small');await db.exec('reset role');
  await q("update public.questions set status='published' where id=(select id from public.questions where subtopic_id=$1 and status='archived' limit 1)",[quant]);
  assert.equal((await start(uid,quant)).questions.length,10);
 }));

 await test('Topic tests: time running out keeps saved answers and refuses late ones',()=>transaction(async()=>{
  const uid=await player();
  const expire=(topic,by)=>q("update public.topic_tests set deadline_at=now()-$3::interval,started_at=now()-interval '20 minutes' where user_id=$1 and subtopic_id=$2",[uid,topic,by]);
  let made=await start(uid,quant),saved=await row(uid,quant);
  const right=saved.questions.map(x=>x.correct_option_id);
  await expire(quant,'30 seconds');
  assert.equal((await submit(uid,made.attempt_id,right)).correct_count,10,'a slow connection still counts');
  made=await start(uid,quant);saved=await row(uid,quant);
  await submit(uid,made.attempt_id,[saved.questions[0].correct_option_id,...Array(9).fill(null)],false);
  await expire(quant,'3 minutes');
  assert.equal((await submit(uid,made.attempt_id,saved.questions.map(x=>x.correct_option_id))).correct_count,1,'only the saved answer counts');
  // Left with saved answers: scored on the next start. Left blank: dropped.
  made=await start(uid,english);saved=await row(uid,english);
  await submit(uid,made.attempt_id,[saved.questions[0].correct_option_id,...Array(9).fill(null)],false);
  await expire(english,'1 hour');
  assert.notEqual((await start(uid,english)).attempt_id,made.attempt_id);
  assert.deepEqual([(await listed(uid,english)).best_score,(await listed(uid,english)).done_count],[1,10]);
  await expire(english,'1 hour');await start(uid,english);
  assert.equal((await listed(uid,english)).done_count,10);
 }));

 await test('Topic tests: bad answers, other learners and visitors are refused',async()=>{
  const uid=await player(),other=await player();
  const made=await start(uid,quant);
  await rejects(()=>submit(other,made.attempt_id,blank),/ATTEMPT_NOT_FOUND/);
  for(const bad of [[],Array(9).fill(null),{},'x',['nope',...Array(9).fill(null)],[made.questions[1].options[0].id,...Array(9).fill(null)]])
   await rejects(()=>submit(uid,made.attempt_id,bad),/INVALID_ANSWERS/);
  await rejects(()=>start(uid,'00000000-0000-4000-8000-000000000000'),/TOPIC_UNAVAILABLE/);
  for(const sql of ['select * from public.topic_tests',`delete from public.topic_tests`,
    `select sj_private.finish_topic_test('${uid}','${quant}')`,`select sj_private.topic_questions('${quant}')`])
   await rejects(()=>as(uid,sql),/permission denied/);
  await db.exec('set role anon');
  try {
   for(const sql of ['select public.get_topic_tests()',`select public.start_topic_test('${quant}')`,`select public.submit_topic_test('${made.attempt_id}','[]')`])
    await rejects(()=>q(sql),/permission denied/);
  } finally {await db.exec('reset role');}
  await q('update public.profiles set deleted_at=now() where id=$1',[uid]);
  assert.equal(await row(uid,quant),undefined,'deleting an account clears its tests');
 });

 await test('20 seconds: saved questions follow their subject',()=>transaction(async()=>{
  assert.deepEqual(await q(`select c.slug,min(x.time_limit_seconds) low,max(x.time_limit_seconds) high from public.questions x
    join public.categories c on c.id=x.category_id where c.slug in ('general-awareness','english') group by 1 order by 1`),
   [{slug:'english',low:20,high:20},{slug:'general-awareness',low:20,high:20}]);
  for(const [topic,seconds] of [[english,20],[quant,15]]) {
   const id=(await q('select id from sj_private.topic_questions($1) id limit 1',[topic]))[0].id;
   await q('update public.questions set time_limit_seconds=15 where id=$1',[id]);
   assert.equal((await q('select time_limit_seconds s from public.questions where id=$1',[id]))[0].s,seconds);
  }
 }));
}
