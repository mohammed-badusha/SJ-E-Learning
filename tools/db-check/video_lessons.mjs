// Video lessons: who may read, who may change, and what gets rejected.
// Fixtures from verify.mjs: user 0 is a student, user 2 is the super admin.
export async function verifyVideoLessons({db,test,q,asUser,rejects,assert}) {
 const topic=(await q("select s.id,s.category_id from public.subtopics s join public.categories c on c.id=s.category_id where c.slug='quant' and s.is_active order by s.sort_order limit 1"))[0];
 const add=(user,id,title,target=topic.id)=>asUser(user,()=>q('select public.admin_add_video($1,$2,$3) id',[target,id,title]));
 let video;

 await test('Video lessons: an editor adds a link and the subject comes from its topic',async()=>{
  video=(await add(2,'aqz-KE-bpKQ','  Percentage basics  '))[0].id;
  const row=(await q('select category_id,title,youtube_id from public.videos where id=$1',[video]))[0];
  assert.deepEqual(row,{category_id:topic.category_id,title:'Percentage basics',youtube_id:'aqz-KE-bpKQ'});
  assert.equal((await q("select count(*)::int n from public.audit_logs where entity='videos' and action='add'"))[0].n,1);
 });
 await test('Video lessons: students can watch and count but never change',()=>asUser(0,async()=>{
  assert.equal((await q('select id,title,youtube_id from public.videos where subtopic_id=$1 order by created_at,id',[topic.id])).length,1);
  assert.deepEqual(await q('select * from public.get_video_counts()'),[{category_id:topic.category_id,subtopic_id:topic.id,videos:1}]);
  await rejects(()=>q('select public.admin_add_video($1,$2,$3)',[topic.id,'M7lc1UVf-VE','Nope']),/ADMIN_REQUIRED/);
  await rejects(()=>q('select public.admin_remove_video($1)',[video]),/ADMIN_REQUIRED/);
  await rejects(()=>q("insert into public.videos(category_id,subtopic_id,youtube_id,title) values($1,$2,'M7lc1UVf-VE','Nope')",[topic.category_id,topic.id]),/permission denied/);
  await rejects(()=>q("update public.videos set title='Nope'"),/permission denied/);
  await rejects(()=>q('delete from public.videos'),/permission denied/);
  await rejects(()=>q('select created_by from public.videos'),/permission denied/);
 }));
 await test('Video lessons: signed-out visitors see nothing',async()=>{
  await db.exec('set role anon');
  try {
   await rejects(()=>q('select id from public.videos'),/permission denied/);
   await rejects(()=>q('select * from public.get_video_counts()'),/permission denied/);
  } finally {await db.exec('reset role');}
 });
 await test('Video lessons: duplicates and bad input are refused',async()=>{
  await rejects(()=>add(2,'aqz-KE-bpKQ','Again'),/VIDEO_ALREADY_ADDED/);
  await rejects(()=>add(2,'too-short','Bad link'),/INVALID_VIDEO/);
  await rejects(()=>add(2,'M7lc1UVf-VE','   '),/INVALID_TITLE/);
  await rejects(()=>add(2,'M7lc1UVf-VE','x'.repeat(151)),/INVALID_TITLE/);
  await rejects(()=>add(2,'M7lc1UVf-VE','No topic','00000000-0000-4000-8000-000000000000'),/TOPIC_UNAVAILABLE/);
 });
 await test('Video lessons: a view-only admin cannot add or remove',async()=>{
  await q("insert into public.admin_users(email,role) values('student1@example.com','viewer')");
  try {
   await rejects(()=>add(1,'M7lc1UVf-VE','Viewer'),/ADMIN_REQUIRED/);
   await asUser(1,()=>rejects(()=>q('select public.admin_remove_video($1)',[video]),/ADMIN_REQUIRED/));
  } finally {await q("delete from public.admin_users where email='student1@example.com'");}
 });
 await test('Video lessons: removing is audited and cannot happen twice',async()=>{
  await asUser(2,()=>q('select public.admin_remove_video($1)',[video]));
  assert.equal((await q('select count(*)::int n from public.videos'))[0].n,0);
  assert.equal((await q("select count(*)::int n from public.audit_logs where entity='videos' and action='remove'"))[0].n,1);
  await asUser(2,()=>rejects(()=>q('select public.admin_remove_video($1)',[video]),/VIDEO_NOT_FOUND/));
 });
}
