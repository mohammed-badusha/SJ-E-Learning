// Run only after concurrency.mjs has populated a disposable local database.
// This deliberately cannot connect to a hosted Supabase project.
import {execFile} from 'node:child_process';
import {promisify} from 'node:util';
import {mkdtemp,writeFile} from 'node:fs/promises';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import assert from 'node:assert/strict';

assert.equal(process.env.BATCH_BENCH_LOCAL,'1','Set BATCH_BENCH_LOCAL=1 for this disposable-database benchmark');
const psql=process.env.PSQL_PATH??'C:/Program Files/PostgreSQL/18/bin/psql.exe';
const sizes=(process.env.BATCH_BENCH_SIZES??'1000,10000').split(',').map(Number);
assert.ok(sizes.every(n=>Number.isInteger(n)&&n>=4));
const args=['-X','-q','-A','-t','-v','ON_ERROR_STOP=1','-h','127.0.0.1','-p',process.env.PGPORT??'55432',
 '-U',process.env.PGUSER??process.env.USERNAME??'USER','-d',process.env.PGDATABASE??'postgres'];
const exec=promisify(execFile);
const directory=await mkdtemp(join(tmpdir(),'sj-batch-benchmark-'));
const path=join(directory,'benchmark.sql');
await writeFile(path,`
create temporary table batch_timings(pool_size int,kind text,selector text,iteration int,ms numeric);
do $$
declare subject uuid; topic uuid; p1 uuid; p2 uuid; qid uuid; existing int; target int;
        iteration int; implementation text; kind text; selected uuid[]; chosen uuid;
        started timestamptz; round_number int; expected_size int;
begin
 select id into subject from public.categories where slug='quant';
 select id into topic from public.subtopics where category_id=subject and is_active order by sort_order limit 1;
 select id into p1 from auth.users order by id limit 1;
 select id into p2 from auth.users where id<>p1 order by id limit 1;
 if p1 is null or p2 is null then raise exception 'Run concurrency.mjs fixtures first'; end if;
 foreach target in array array[${sizes.join(',')}] loop
  select count(*) into existing from public.questions where category_id=subject and status='published';
  if existing>target then raise exception 'Pool already exceeds benchmark size %',target; end if;
  for iteration in 1..(target-existing) loop
   insert into public.questions(category_id,subtopic_id,question_text,difficulty,time_limit_seconds,explanation,status)
   values(subject,topic,'Batch benchmark '||target||'/'||iteration,'medium',40,'Test','published') returning id into qid;
   insert into public.question_options(question_id,option_text,is_correct,sort_order)
   values(qid,'A',true,0),(qid,'B',false,1),(qid,'C',false,2),(qid,'D',false,3);
  end loop;
  analyze public.questions; analyze public.question_options;
  foreach kind in array array['warm','cold'] loop
   -- Alternate old/new ordering so neither consistently gets a cache advantage.
   for iteration in 0..10 loop
    foreach implementation in array (case when iteration%2=0 then array['old','batch'] else array['batch','old'] end) loop
     delete from public.player_question_cycles where user_id in(p1,p2) and category_id=subject;
     if kind='warm' then
      perform sj_private.prepare_question_cycle(p1,subject);
      perform sj_private.prepare_question_cycle(p2,subject);
     end if;
     selected='{}'::uuid[];
     started=clock_timestamp();
     if implementation='batch' then
      selected=sj_private.shared_match_questions(p1,p2,subject,'live');
     else
      for round_number in 1..4 loop
       chosen=sj_private.shared_match_question(p1,p2,subject,'live',selected);
       selected=array_append(selected,chosen);
      end loop;
     end if;
     if iteration>0 then
      insert into batch_timings values(target,kind,implementation,iteration,
       extract(epoch from clock_timestamp()-started)*1000);
     end if;
     if cardinality(selected)<>4 or (select count(distinct id) from unnest(selected) picked(id))<>4 then
      raise exception 'Invalid question set';
     end if;
     select count(*) into expected_size from public.player_question_cycles
      where user_id in(p1,p2) and category_id=subject and next_index=4;
     if expected_size<>2 then raise exception 'Incorrect player histories'; end if;
    end loop;
   end loop;
  end loop;
 end loop;
end $$;
select json_agg(summary) from (
 select pool_size,kind,selector,count(*) samples,
  round(percentile_cont(0.5) within group(order by ms)::numeric,2) median_ms,
  round(percentile_cont(0.95) within group(order by ms)::numeric,2) p95_ms
 from batch_timings group by pool_size,kind,selector order by pool_size,kind,selector
) summary;
`);
const result=await exec(psql,[...args,'-f',path],{maxBuffer:1_000_000});
console.log(result.stdout.trim());
