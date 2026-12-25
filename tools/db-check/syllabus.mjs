// Migration 054 on a question bank shaped like the live one: the topics follow
// the SSC GD syllabus and nothing a learner already did is lost.
import {PGlite} from '@electric-sql/pglite';
import {readFile,readdir} from 'node:fs/promises';
import {fileURLToPath} from 'node:url';
import assert from 'node:assert/strict';

const root=fileURLToPath(new URL('../../',import.meta.url));
const read=path=>readFile(root+path,'utf8');
const names=(await readdir(root+'supabase/migrations')).filter(n=>!n.includes('scheduler')).sort();
const migration=await read('supabase/migrations/202612260054_ssc_gd_syllabus.sql');
const step=await read('supabase/production/054_sort_questions.sql');
const marker=/^-- PRODUCTION STEP:.*$/m;
assert.match(migration,marker);
const live=migration.replace(marker,()=>step);

const syllabus={
 quant:['Number Systems','Computation of Whole Numbers','Decimals, Fractions and Relationship Between Numbers','Fundamental Arithmetical Operations','Percentages','Ratio and Proportion','Averages','Interest','Profit and Loss','Discount','Mensuration','Time and Distance','Ratio and Time','Time and Work'],
 reasoning:['Analogies','Similarities and Differences','Spatial Visualization','Spatial Orientation','Visual Memory','Discrimination','Observation','Relationship Concepts','Arithmetical Reasoning','Figural Classification','Number and Letter Series','Non-Verbal Series','Coding and Decoding'],
 'general-awareness':['History','Culture','Geography','Economic Scene','General Polity','Indian Constitution','Scientific Research','Sports','Current Affairs','Static GK'],
 english:['Spot the Error','Fill in the Blanks','Idioms and Phrases','One Word Substitution','Improvement of Sentences','Active/Passive Voice of Verbs','Shuffling of Sentence Parts','Shuffling of Sentences in a Passage','Spellings/Detecting Misspelt Words','Cloze Passage','Conversion into Direct/Indirect Narration','Synonyms, Homonyms and Antonyms','Reading Comprehension'],
};
// Published questions per topic on the live database, 25 December 2026.
const bank={quant:{'Number System':7,Percentage:74,'Ratio & Proportion':45,'Profit & Loss':84,Average:5,'Time & Work':6,'Time, Speed & Distance':77,'Simple & Compound Interest':5,Algebra:7,Geometry:5,Trigonometry:6,Mensuration:6,'Data Interpretation':5,Simplification:6,'Surds & Indices':4},
 reasoning:{Series:100},'general-awareness':{'Indian Polity':50,Geography:101},
 english:{Vocabulary:10,Grammar:10,Comprehension:5,'Synonyms & Antonyms':10,'Idioms & Phrases':10,'One Word Substitution':10,'Sentence Correction':10,'Fill in the Blanks':10,'Cloze Test':10,'Spelling Errors':5,'Active & Passive Voice':5,'Direct & Indirect Speech':5}};
const archived=['026fa7e8','0e088077','49f3a33c','bfcfc368'];
const oldNames={'Fundamental Arithmetical Operations':'Simplification','Profit and Loss':'Profit & Loss'};
const listed=[...step.matchAll(/\('([0-9a-f]{8})','([^']+)',(?:'([^']+)'|null)\)/g)].map(m=>({prefix:m[1],from:oldNames[m[2]]??m[2],to:m[3]}));
assert.equal(listed.length,47);

async function database({before053}) {
 const db=new PGlite();
 const q=async(sql,params)=>(await db.query(sql,params)).rows;
 await db.exec(`create role anon; create role authenticated; create role service_role bypassrls;
create schema auth; create schema realtime;
create table auth.users(id uuid primary key,email text,email_confirmed_at timestamptz,raw_user_meta_data jsonb default '{}',raw_app_meta_data jsonb default '{}');
create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid $$;
create table realtime.messages(id int,topic text); alter table realtime.messages enable row level security;
create function realtime.topic() returns text language sql stable as $$ select current_setting('realtime.topic',true) $$;
create function realtime.send(payload jsonb,event text,topic text,private boolean) returns void language sql as $$ select $$;`);
 for(const name of names) {
  if(name>='202612260054'||(before053&&name.startsWith('202612250053'))) continue;
  await db.exec(await read('supabase/migrations/'+name));
 }
 return {db,q};
}
async function fill({db,q}) {
 await db.exec('begin');
 for(const [slug,topics] of Object.entries(bank)) for(const [topic,count] of Object.entries(topics)) {
  const s=(await q('select s.id,s.category_id from public.subtopics s join public.categories c on c.id=s.category_id where c.slug=$1 and s.name=$2',[slug,topic]))[0];
  assert.ok(s,topic);
  const fixed=listed.filter(x=>x.from===topic).map(x=>x.prefix);
  const total=count+fixed.filter(x=>archived.includes(x)).length;
  for(let n=0;n<total;n++) {
   const id=fixed[n]?`${fixed[n]}-0000-4000-8000-000000000000`:(await q('select gen_random_uuid() id'))[0].id;
   await q(`insert into public.questions(id,category_id,subtopic_id,question_text,difficulty,explanation,status) values($1,$2,$3,$4,'easy','Why','published')`,[id,s.category_id,s.id,`${topic} question ${n}?`]);
   await q("insert into public.question_options(question_id,option_text,is_correct,sort_order) values($1,'A',true,0),($1,'B',false,1),($1,'C',false,2),($1,'D',false,3)",[id]);
   if(archived.includes(fixed[n])) await q("update public.questions set status='archived' where id=$1",[id]);
  }
 }
 await db.exec('commit');
}
const activeTopics=async q=>Object.fromEntries((await q(`select c.slug,array_agg(s.name order by s.sort_order,s.name) names
 from public.subtopics s join public.categories c on c.id=s.category_id where s.is_active group by c.slug`)).map(r=>[r.slug,r.names]));
const published=async q=>Object.fromEntries((await q(`select s.name,count(*)::int n from public.questions q join public.subtopics s on s.id=q.subtopic_id
 where q.status='published' group by s.name`)).map(r=>[r.name,r.n]));

for(const before053 of [true,false]) {
 const {db,q}=await database({before053});
 await fill({db,q});
 const uid='11111111-1111-4111-8111-111111111111',rival='22222222-2222-4222-8222-222222222222';
 for(const [id,phone] of [[uid,'+919300000001'],[rival,'+919300000002']]) {
  await q('insert into auth.users(id,email,email_confirmed_at) values($1,$2,now())',[id,id.slice(0,4)+'@example.invalid']);
  await q("update public.profiles set full_name='Learner',phone=$2,profile_completed=true where id=$1",[id,phone]);
 }
 const as=async(sql,params=[])=>{
  await db.exec(`set role authenticated; set request.jwt.claim.sub='${uid}'`);
  try {return (await q(sql,params))[0].data;} finally {await db.exec('reset role');}
 };
 const topic=async name=>(await q('select id from public.subtopics where name=$1',[name]))[0].id;
 // History that must survive: a test, a played match, a report and a video.
 const percentage=await topic('Percentage'),gk=await topic('Static GK');
 const test=await as('select public.start_topic_test($1) data',[percentage]);
 const result=await as('select public.submit_topic_test($1,$2::jsonb,true) data',[test.attempt_id,JSON.stringify(Array(10).fill(null))]);
 const gone='1336fe74-0000-4000-8000-000000000000',reported='bfcfc368-0000-4000-8000-000000000000';
 const quant=(await q("select id from public.categories where slug='quant'"))[0].id;
 const match=(await q("insert into public.matches(category_id,mode,player1_id,player2_id,status) values($1,'live',$2,$3,'completed') returning id",[quant,uid,rival]))[0].id;
 const copy={id:gone,question_text:'Algebra question 0?',options:[]};
 await q("insert into public.match_questions(match_id,question_index,question_id,snapshot,option_order) values($1,0,$2,$3,'[]')",[match,gone,copy]);
 await q("insert into public.question_reports(question_id,reason) values($1,'unclear')",[reported]);
 const gkCategory=(await q('select category_id id from public.subtopics where id=$1',[gk]))[0].id;
 await q("insert into public.videos(category_id,subtopic_id,youtube_id,title) values($1,$2,'abcdefghijk','1000 Gk Questions')",[gkCategory,gk]);
 // Tomorrow's Daily Challenge holds a question that is about to go.
 await q("select sj_private.generate_daily((now() at time zone 'Asia/Kolkata')::date+1)");
 await q(`update public.daily_challenge_questions set question_id=$1,snapshot=sj_private.question_snapshot($1)||jsonb_build_object('time_limit_seconds',snapshot->'time_limit_seconds')
   where snapshot->>'category_id'=$2`,[gone,quant]);

 // A bank that no longer matches the list stops everything.
 await q("update public.questions set subtopic_id=$1 where id='c8f4d46c-0000-4000-8000-000000000000'",[percentage]);
 await assert.rejects(()=>db.exec(live),/SYLLABUS_QUESTIONS_CHANGED/);
 await db.exec('rollback');
 assert.equal((await activeTopics(q)).quant.length,15,'a stopped change leaves the old topics');
 await q("update public.questions set subtopic_id=$1 where id='c8f4d46c-0000-4000-8000-000000000000'",[await topic('Geometry')]);

 await db.exec(live);
 if(before053) await db.exec(await read('supabase/migrations/202612250053_topic_test_daily_limit.sql'));
 assert.deepEqual(await activeTopics(q),syllabus);
 assert.deepEqual(await published(q),{
  'Number Systems':7,'Computation of Whole Numbers':2,'Decimals, Fractions and Relationship Between Numbers':2,'Fundamental Arithmetical Operations':3,
  Percentages:77,'Ratio and Proportion':45,Averages:6,Interest:5,'Profit and Loss':81,Discount:3,Mensuration:7,'Time and Distance':77,'Time and Work':6,
  'Number and Letter Series':100,Geography:101,'Indian Constitution':50,'Fill in the Blanks':19,'Idioms and Phrases':10,'One Word Substitution':10,
  'Improvement of Sentences':11,'Active/Passive Voice of Verbs':5,'Spellings/Detecting Misspelt Words':5,'Cloze Passage':10,
  'Conversion into Direct/Indirect Narration':5,'Synonyms, Homonyms and Antonyms':20,'Reading Comprehension':5});
 assert.equal((await q("select count(*)::int n from public.questions where question_text ~ '^(Algebra|Trigonometry|Surds)'"))[0].n,0);
 assert.equal((await q("select count(*)::int n from public.questions q join public.subtopics s on s.id=q.subtopic_id where not s.is_active"))[0].n,0);
 // Learners keep their progress, and history keeps its own copies.
 assert.equal((await q('select name from public.subtopics where id=$1',[percentage]))[0].name,'Percentages');
 const shown=(await as('select public.get_topic_tests() data')).flatMap(s=>s.topics);
 assert.equal(shown.length,50);
 assert.deepEqual((t=>[t.done_count,t.best_score])(shown.find(t=>t.id===percentage)),[10,result.best_score]);
 assert.deepEqual((await q('select question_id,snapshot from public.match_questions where match_id=$1',[match]))[0],{question_id:null,snapshot:copy});
 assert.equal((await q('select question_id from public.question_reports'))[0].question_id,null);
 assert.match((await q('select question_snapshot t from public.question_reports'))[0].t,/^Surds & Indices question/);
 assert.equal((await q("select s.name from public.videos v join public.subtopics s on s.id=v.subtopic_id and s.is_active"))[0].name,'Static GK');
 const daily=await q("select q.question_id,x.status from public.daily_challenges c join public.daily_challenge_questions q on q.challenge_id=c.id left join public.questions x on x.id=q.question_id where c.challenge_date=(now() at time zone 'Asia/Kolkata')::date+1");
 assert.equal(daily.length,4);assert.ok(daily.every(x=>x.status==='published'));
 // Battles still fill all four subjects.
 const made=(await q("select sj_private.new_match($1,$2,null,null,'live') id",[uid,rival]))[0].id;
 assert.equal((await q('select count(*)::int n from public.match_questions where match_id=$1',[made]))[0].n,4);
 // Import accepts syllabus names, old names, "&" for "and", and small typos.
 const resolve=async(slug,name)=>(await q('select s.name from public.subtopics s where s.id=sj_private.resolve_import_name($2,(select id from public.categories where slug=$1))',[slug,name]))[0]?.name;
 for(const [slug,list] of Object.entries(syllabus)) for(const name of list) {
  assert.equal(await resolve(slug,name),name);
  assert.equal(await resolve(slug,name.toUpperCase().replaceAll(' AND ',' & ')),name);
 }
 for(const [slug,old,now] of [['quant','Percentage','Percentages'],['quant','Percantage','Percentages'],['quant','Time, Speed & Distance','Time and Distance'],['quant','Simple & Compound Interest','Interest'],['quant','Simplification','Fundamental Arithmetical Operations'],['quant','Average','Averages'],['quant','Number System','Number Systems'],
  ['reasoning','Series','Number and Letter Series'],['reasoning','Arithmetic Number Series','Number and Letter Series'],['reasoning','Analogy','Analogies'],['reasoning','Blood Relations','Relationship Concepts'],['reasoning','Coding-Decoding','Coding and Decoding'],['reasoning','Direction Sense','Spatial Orientation'],
  ['general-awareness','Indian Polity','Indian Constitution'],['general-awareness','Physics','Scientific Research'],['general-awareness','Economics','Economic Scene'],['general-awareness','Current Events','Current Affairs'],['general-awareness','Indian History','History'],
  ['english','Vocabulary','Synonyms, Homonyms and Antonyms'],['english','Synonyms & Antonyms','Synonyms, Homonyms and Antonyms'],['english','Cloze Test','Cloze Passage'],['english','Spelling Errors','Spellings/Detecting Misspelt Words'],['english','Active & Passive Voice','Active/Passive Voice of Verbs'],['english','Direct & Indirect Speech','Conversion into Direct/Indirect Narration'],['english','Sentence Correction','Improvement of Sentences'],['english','Comprehension','Reading Comprehension']])
  assert.equal(await resolve(slug,old),now,old);
 for(const [slug,name] of [['quant','Trigonometry'],['quant','Algebra'],['reasoning','Syllogism'],['general-awareness','Books & Authors'],['english','Grammar']]) assert.equal(await resolve(slug,name),undefined,name);
 for(const name of ['Maths','Elementary Mathematics','Quantitative Aptitude']) assert.equal((await q('select sj_private.resolve_import_name($1) id',[name]))[0].id,quant);
 await db.close();
 console.log('Syllabus OK',before053?'(before migration 053)':'(after migration 053)');
}

// Without the live step, leftovers are only set aside, never deleted.
{
 const {db,q}=await database({before053:false});
 await fill({db,q});
 const total=(await q('select count(*)::int n from public.questions'))[0].n;
 await db.exec(migration);
 assert.equal((await q('select count(*)::int n from public.questions'))[0].n,total);
 assert.equal((await q("select count(*)::int n from public.questions q join public.subtopics s on s.id=q.subtopic_id where not s.is_active and q.status<>'archived'"))[0].n,0);
 assert.deepEqual(await activeTopics(q),syllabus);
 await db.close();
 console.log('Syllabus OK (plain migration keeps every question)');
}
