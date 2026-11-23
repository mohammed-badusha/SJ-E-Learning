// Behavioral checks for the batch selector, including the original selector as
// an oracle at cycle boundaries. Every fixture change is rolled back.
export async function verifyBatchMatches({test,q,ids,asUser,rejects,assert}) {
 const subject=(await q("select id from public.categories where slug='quant'"))[0].id;
 const pool=(await q("select id from public.questions where category_id=$1 and status='published' order by id",[subject])).map(r=>r.id);
 const players=[ids[0],ids[1]];
 const bot=(await q('select id from public.profiles where is_bot limit 1'))[0].id;
 const revision=(await q('select revision from sj_private.question_pool_versions where category_id=$1',[subject]))[0].revision;
 const transaction=async fn=>{await q('begin');try {await fn();} finally {await q('rollback');}};
 const bag=async(player,tail)=>q(`insert into public.player_question_cycles(user_id,category_id,question_ids,next_index,catalog_revision)
  values($1,$2,$3,$4,$5) on conflict(user_id,category_id) do update
  set question_ids=excluded.question_ids,next_index=excluded.next_index,catalog_revision=excluded.catalog_revision`,
  [player,subject,[...pool.filter(id=>!tail.includes(id)),...tail],pool.length-tail.length,revision]);
 const states=()=>q(`select user_id,question_ids,next_index,catalog_revision from public.player_question_cycles
  where user_id=any($1) and category_id=$2 order by user_id`,[players,subject]);
 const batch=async(mode='live')=>(await q('select sj_private.shared_match_questions($1,$2,$3,$4) ids',
  [players[0],mode==='bot'?bot:players[1],subject,mode]))[0].ids;
 const legacy=async(mode='live')=>{
  const selected=[];
  for(let i=0;i<4;i++) selected.push((await q('select sj_private.shared_match_question($1,$2,$3,$4,$5) id',
   [players[0],mode==='bot'?bot:players[1],subject,mode,selected]))[0].id);
  return selected;
 };
 const reset=async saved=>{
  for(const s of saved) await q(`update public.player_question_cycles set question_ids=$3,next_index=$4,catalog_revision=$5
   where user_id=$1 and category_id=$2`,[s.user_id,subject,s.question_ids,s.next_index,s.catalog_revision]);
 };

 await test('Batch live draws preserve priority tiers and exactly reproduce per-question history updates',()=>transaction(async()=>{
  // All-common, then common plus either-player fallbacks, then disjoint tails.
  for(const [a,b] of [[pool.slice(0,10),pool.slice(0,10)],
   [pool.slice(0,4),[pool[0],...pool.slice(4,7)]],[pool.slice(0,4),pool.slice(4,8)]]) {
   await bag(players[0],a); await bag(players[1],b);
   const before=await states();
   const selected=await batch();
   const after=await states();
   assert.equal(selected.length,4); assert.equal(new Set(selected).size,4);
   const priority=id=>a.includes(id)&&b.includes(id)?0:a.includes(id)||b.includes(id)?1:2;
   const available=new Set(pool);
   for(const id of selected) {
    assert.equal(priority(id),Math.min(...[...available].map(priority)));
    available.delete(id);
   }
   await reset(before);
   for(const id of selected) for(const player of players)
    await q('select sj_private.mark_question_seen($1,$2,$3)',[player,subject,id]);
   assert.deepEqual(await states(),after,'batched histories must match the original marking behavior');
  }
 }));

 await test('Batch bot draws keep the exact shuffled order without advancing the bot or opponent',()=>transaction(async()=>{
  await bag(players[0],pool.slice(0,8)); await bag(players[1],pool.slice(8,16));
  await q('delete from public.player_question_cycles where user_id=$1',[bot]);
  const before=await states();
  const selected=await batch('bot');
  const after=await states();
  assert.deepEqual(selected,pool.slice(0,4));
  assert.deepEqual(after.find(s=>s.user_id===players[1]),before.find(s=>s.user_id===players[1]));
  assert.equal((await q('select count(*)::int n from public.player_question_cycles where user_id=$1',[bot]))[0].n,0);
  await reset(before);
  assert.deepEqual(await legacy('bot'),selected);
  assert.deepEqual(await states(),after);
 }));

 await test('Cycle-boundary live and bot draws match the original selector including reshuffles',()=>transaction(async()=>{
  for(const mode of ['bot','live']) for(const [a,b] of [[0,1],[1,0],[1,1],[2,3],[3,4],[4,1]]) {
   await bag(players[0],a?pool.slice(-a):[]);
   await bag(players[1],b?pool.slice(0,b):[]);
   const before=await states();
   await q('select setseed(0.2718)');
   const selected=await batch(mode);
   const after=await states();
   assert.equal(new Set(selected).size,4);
   await reset(before); await q('select setseed(0.2718)');
   assert.deepEqual(await legacy(mode),selected,`draw differs at boundary ${mode}/${a}/${b}`);
   assert.deepEqual(await states(),after);
  }
 }));

 await test('Two exhausted live cycles reshuffle before a batch and advance only four entries',()=>transaction(async()=>{
  await bag(players[0],[]); await bag(players[1],[]);
  const selected=await batch();
  assert.equal(new Set(selected).size,4);
  for(const s of await states()) {
   assert.equal(s.next_index,4);
   assert.deepEqual(s.question_ids.slice(0,4),selected);
   assert.deepEqual(new Set(s.question_ids),new Set(pool));
  }
 }));

 await test('Batch eligibility excludes archived, invalid-option and foreign-subject questions',()=>transaction(async()=>{
  // Used-prefix invalid entries remain in bags by design; they must not leak
  // into a shared draw. Catalog edits must reconcile both unused tails first.
  const archived=pool[0],invalid=pool[1];
  await bag(players[0],pool.slice(0,10)); await bag(players[1],pool.slice(0,10));
  await q("update public.questions set status='archived' where id=$1",[archived]);
  await q('delete from public.question_options where question_id=$1 and sort_order=3',[invalid]);
  const selected=await batch();
  assert.equal(new Set(selected).size,4);
  assert.ok(!selected.includes(archived)&&!selected.includes(invalid));
  assert.equal((await q(`select count(*)::int n from public.questions q where q.id=any($1)
   and q.category_id=$2 and q.status='published'
   and (select count(*) from public.question_options o where o.question_id=q.id)=4`,[selected,subject]))[0].n,4);
  const current=await states();
  const rev=(await q('select revision from sj_private.question_pool_versions where category_id=$1',[subject]))[0].revision;
  assert.ok(current.every(s=>s.catalog_revision===rev));
 }));

 await test('Four-question pool remains playable across repeated cycle resets',()=>transaction(async()=>{
  await q("update public.questions set status='archived' where category_id=$1 and not id=any($2)",[subject,pool.slice(0,4)]);
  await q('delete from public.player_question_cycles where user_id=any($1)',[players]);
  for(const mode of ['live','bot','live','bot']) {
   const selected=await batch(mode);
   assert.deepEqual(new Set(selected),new Set(pool.slice(0,4)));
  }
 }));

 await test('Failed match creation rolls back batched histories and all match side effects',()=>transaction(async()=>{
  await bag(players[0],pool.slice(0,8)); await bag(players[1],pool.slice(0,8));
  const before=await states();
  const counts=()=>q(`select (select count(*)::int from public.matches) matches,
   (select count(*)::int from public.match_questions) questions,
   (select count(*)::int from public.match_players) players,
   (select count(*)::int from realtime.sent) broadcasts`);
  const beforeCounts=await counts();
  await q(`create function sj_private.reject_batch_match_test() returns trigger language plpgsql as $$
   begin raise exception 'INJECTED_MATCH_FAILURE'; end $$`);
  await q(`create trigger reject_batch_match_test before insert on public.match_questions
   for each row execute function sj_private.reject_batch_match_test()`);
  await q('savepoint failed_match');
  await rejects(()=>q("select sj_private.new_match($1,$2,null,null,'live')",players),/INJECTED_MATCH_FAILURE/);
  await q('rollback to savepoint failed_match');
  assert.deepEqual(await states(),before);
  assert.deepEqual(await counts(),beforeCounts);
 }));

 await test('Clients cannot directly call the internal batch selector',async()=>{
  await asUser(0,()=>rejects(()=>batch(),/permission denied/));
 });
}
