// Global chat: who may read and post, and what moderation and cleanup do.
// It creates its own accounts: 0 and 1 are students, 2 is a super admin and
// 3 never finished their profile.
export async function verifyGlobalChat({db,test,q,rejects,assert}) {
 // Keep a copy of each broadcast, as hosted live delivery does.
 await db.exec(`create or replace function realtime.send(payload jsonb,event text,topic text,private boolean)
  returns void language sql security definer as $f$
  insert into realtime.sent(topic,event,payload) values($3,$2,$1);
  insert into realtime.messages(topic,payload) values($3,$1) $f$;`);
 const copies=async()=>(await q("select payload->>'id' id from realtime.messages where topic='chat:global' and payload ? 'body'")).map(r=>r.id);
 const ids=[1,2,3,4].map(n=>`cccccccc-0000-4000-8000-00000000000${n}`);
 for(let i=0;i<ids.length;i++) await q(`insert into auth.users(id,email,email_confirmed_at,raw_app_meta_data) values($1,$2,now(),'{"provider":"google"}')`,[ids[i],`chat${i}@example.invalid`]);
 for(let i=0;i<3;i++) await q('update public.profiles set full_name=$2,phone=$3,profile_completed=true where id=$1',[ids[i],'Chatter '+i,'+91930001000'+i]);
 await q("insert into public.admin_users(email,role) values('chat2@example.invalid','super_admin')");
 async function asUser(i,fn) {
  await db.exec(`set role authenticated; set request.jwt.claim.sub='${ids[i]}';`);
  try {return await fn();} finally {await db.exec('reset role').catch(()=>{});}
 }
 const uuid=n=>`aaaaaaaa-0000-4000-8000-${String(n).padStart(12,'0')}`;
 const send=(user,text,n)=>asUser(user,()=>q('select public.send_chat_message($1,$2) m',[text,uuid(n)])).then(r=>r[0].m);
 const chat=user=>asUser(user,()=>q('select public.get_chat() c')).then(r=>r[0].c);
 const bodies=async user=>(await chat(user)).messages.map(m=>m.body);
 const broadcasts=async event=>q("select payload from realtime.sent where topic='chat:global' and event=$1",[event]);

 await test('Chat: signed-out visitors and unfinished profiles get nothing',async()=>{
  await db.exec('set role anon');
  try {
   await rejects(()=>q('select public.get_chat()'),/permission denied/);
   await rejects(()=>q("select public.send_chat_message('hi',$1)",[uuid(99)]),/permission denied/);
  } finally {await db.exec('reset role');}
  await asUser(3,async()=>{
   await rejects(()=>q('select public.get_chat()'),/PROFILE_REQUIRED/);
   await rejects(()=>q('select public.accept_chat_rules()'),/PROFILE_REQUIRED/);
   assert.equal((await q('select public.can_read_chat() ok'))[0].ok,false);
  });
  await asUser(0,()=>rejects(()=>q('select * from sj_private.chat_messages'),/permission denied/));
 });
 await test('Chat: posting needs the rules accepted first',async()=>{
  assert.equal((await chat(0)).rules_accepted,false);
  await rejects(()=>send(0,'hello',1),/CHAT_RULES_REQUIRED/);
  for(const user of [0,1,2]) await asUser(user,()=>q('select public.accept_chat_rules()'));
  assert.equal((await chat(0)).rules_accepted,true);
  // This decides who receives live messages; a wrong false would fail silently.
  await asUser(0,async()=>assert.equal((await q('select public.can_read_chat() ok'))[0].ok,true));
 });
 await test('Chat: a message is stored once, broadcast, and carries no contact data',async()=>{
  const sent=await send(0,'  Good morning 👋  ',1);
  assert.equal(sent.body,'Good morning 👋');
  assert.equal((await send(0,'Good morning 👋',1)).id,sent.id);
  await rejects(()=>send(1,'stolen id',1),/CHAT_INVALID/);
  const out=await broadcasts('message');
  assert.equal(out.length,1);
  assert.deepEqual(Object.keys(out[0].payload).sort(),['avatar_url','body','created_at','id','name','user_id']);
  assert.deepEqual(await bodies(1),['Good morning 👋']);
 });
 await test('Chat: empty, long, links and phone numbers are refused; study numbers pass',async()=>{
  await rejects(()=>send(0,'   \n ',2),/CHAT_INVALID/);
  await rejects(()=>send(0,'x'.repeat(301),2),/CHAT_INVALID/);
  for(const text of ['see http://x.test/a','join t.me/abc','my site abc.in']) await rejects(()=>send(0,text,2),/CHAT_NO_LINKS/);
  for(const text of ['call 9876543210','+91 98765 43210','98765-43210 ok']) await rejects(()=>send(0,text,2),/CHAT_NO_PHONES/);
  await send(0,'1234567 + 2 = 1234569, ratio 3:4, 12.5%',2);
 });
 await test('Chat: there is no speed limit',async()=>{
  for(let n=10;n<15;n++) await send(1,'quick '+n,n);
  assert.equal((await bodies(0)).length,7);
 });
 await test('Chat: report hides it for the reporter and reaches admins',async()=>{
  await asUser(0,()=>q('select public.report_chat_message($1)',[uuid(10)]));
  await asUser(0,()=>q('select public.report_chat_message($1)',[uuid(10)]));
  await asUser(1,()=>rejects(()=>q('select public.report_chat_message($1)',[uuid(10)]),/CHAT_INVALID/));
  assert.ok(!(await bodies(0)).includes('quick 10'));
  assert.ok((await bodies(2)).includes('quick 10'));
  await asUser(0,()=>rejects(()=>q('select public.admin_chat_reports()'),/ADMIN_REQUIRED/));
  const reports=(await asUser(2,()=>q('select public.admin_chat_reports() r')))[0].r;
  assert.equal(reports.length,1);
  assert.deepEqual([reports[0].body,reports[0].reports,reports[0].still_visible],['quick 10',1,true]);
 });
 await test('Chat: blocking hides that person only from the blocker, and can be undone',async()=>{
  await asUser(0,()=>q('select public.block_chat_user($1)',[ids[1]]));
  assert.ok((await bodies(0)).every(b=>!b.startsWith('quick')));
  assert.equal((await chat(0)).blocked[0].user_id,ids[1]);
  assert.ok((await bodies(2)).includes('quick 11'));
  await asUser(0,()=>rejects(()=>q('select public.block_chat_user($1)',[ids[0]]),/CHAT_INVALID/));
  await asUser(0,()=>q('select public.unblock_chat_user($1)',[ids[1]]));
  assert.ok((await bodies(0)).includes('quick 11'));
 });
 await test('Chat: a viewer admin can read reports but not act on them',async()=>{
  await q("insert into public.admin_users(email,role) values('chat0@example.invalid','viewer')");
  try {
   await asUser(0,async()=>{
    await q('select public.admin_chat_reports()');
    await rejects(()=>q('select public.admin_delete_chat_message($1)',[uuid(10)]),/ADMIN_REQUIRED/);
    await rejects(()=>q('select public.admin_restrict_chat_user($1,24)',[ids[1]]),/ADMIN_REQUIRED/);
    await rejects(()=>q('select public.admin_resolve_chat_report($1)',[uuid(10)]),/ADMIN_REQUIRED/);
   });
   assert.equal((await chat(0)).can_moderate,false);
  } finally {await q("delete from public.admin_users where email='chat0@example.invalid'");}
  assert.equal((await chat(2)).can_moderate,true);
 });
 await test('Chat: mute, unmute and ban stop posting but not reading',async()=>{
  await asUser(2,()=>q('select public.admin_restrict_chat_user($1,24)',[ids[1]]));
  await rejects(()=>send(1,'muted',20),/CHAT_MUTED/);
  assert.ok((await chat(1)).muted_until);
  await asUser(1,()=>q('select public.accept_chat_rules()'));
  await rejects(()=>send(1,'still muted',20),/CHAT_MUTED/);
  await asUser(2,()=>q('select public.admin_restrict_chat_user($1,0)',[ids[1]]));
  await send(1,'back again',21);
  await asUser(2,()=>q('select public.admin_restrict_chat_user($1)',[ids[1]]));
  await rejects(()=>send(1,'banned',22),/CHAT_MUTED/);
  const state=await chat(1);
  assert.deepEqual([state.banned,state.muted_until,state.messages.length>0],[true,null,true]);
  await asUser(2,()=>q('select public.admin_restrict_chat_user($1,0)',[ids[1]]));
 });
 await test('Chat: admins can list who is muted or banned, students cannot',async()=>{
  const list=async()=>(await asUser(2,()=>q('select public.admin_chat_restricted() r')))[0].r;
  assert.deepEqual(await list(),[]);
  await asUser(2,()=>q('select public.admin_restrict_chat_user($1)',[ids[1]]));
  assert.deepEqual(await list(),[{user_id:ids[1],name:'Chatter 1',muted_until:null}]);
  await asUser(2,()=>q('select public.admin_restrict_chat_user($1,1)',[ids[1]]));
  assert.ok((await list())[0].muted_until);
  await asUser(2,()=>q('select public.admin_restrict_chat_user($1,0)',[ids[1]]));
  assert.deepEqual(await list(),[]);
  await asUser(0,()=>rejects(()=>q('select public.admin_chat_restricted()'),/ADMIN_REQUIRED/));
 });
 await test('Chat: an admin delete removes it everywhere and closes the report',async()=>{
  assert.ok((await copies()).includes(uuid(10)));
  await asUser(2,()=>q('select public.admin_delete_chat_message($1)',[uuid(10)]));
  assert.ok(!(await copies()).includes(uuid(10)));
  assert.ok(!(await bodies(2)).includes('quick 10'));
  assert.deepEqual((await broadcasts('deleted')).map(x=>x.payload.id),[uuid(10)]);
  assert.equal((await asUser(2,()=>q('select public.admin_chat_reports() r')))[0].r.length,0);
  assert.equal((await q("select count(*)::int n from public.audit_logs where entity='chat_messages' and diff::text like '%quick%'"))[0].n,0);
 });
 await test('Chat: messages vanish after a day while an open report keeps its copy',async()=>{
  await asUser(0,()=>q('select public.report_chat_message($1)',[uuid(11)]));
  await q("update sj_private.chat_messages set created_at=now()-interval '25 hours'");
  await q("update realtime.messages set inserted_at=(now() at time zone 'utc')-interval '25 hours' where topic='chat:global'");
  assert.deepEqual(await bodies(2),[]);
  await q('select sj_private.purge_chat()');
  assert.equal((await q('select count(*)::int n from sj_private.chat_messages'))[0].n,0);
  assert.deepEqual(await copies(),[]);
  const reports=(await asUser(2,()=>q('select public.admin_chat_reports() r')))[0].r;
  assert.deepEqual([reports.length,reports[0].body,reports[0].still_visible],[1,'quick 11',false]);
  await q("update sj_private.chat_reports set created_at=now()-interval '8 days'");
  await q('select sj_private.purge_chat()');
  assert.equal((await q('select count(*)::int n from sj_private.chat_reports'))[0].n,0);
 });
 await test('Chat: deleting an account clears that person from chat',async()=>{
  await send(1,'goodbye',30);
  await asUser(1,()=>q('select public.block_chat_user($1)',[ids[0]]));
  assert.ok((await copies()).includes(uuid(30)));
  await q('select public.anonymize_account($1)',[ids[1]]);
  assert.ok(!(await copies()).includes(uuid(30)));
  for(const table of ['chat_messages','chat_members','chat_blocks'])
   assert.equal((await q(`select count(*)::int n from sj_private.${table} where ${table==='chat_blocks'?'blocker_id':'user_id'}=$1`,[ids[1]]))[0].n,0,table);
 });
}
