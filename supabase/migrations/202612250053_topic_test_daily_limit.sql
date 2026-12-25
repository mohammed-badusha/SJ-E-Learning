-- One test a day in every topic. The day changes at 12 am India time, and
-- starting a test uses that day's chance, finished or not.
begin;
set local lock_timeout='3s';
set local statement_timeout='30s';

create function sj_private.is_today(moment timestamptz) returns boolean
language sql stable set search_path='' as $$
 select coalesce((moment at time zone 'Asia/Kolkata')::date=(now() at time zone 'Asia/Kolkata')::date,false)
$$;
revoke all on function sj_private.is_today(timestamptz) from public,anon,authenticated;

create or replace function public.get_topic_tests() returns jsonb
language plpgsql volatile security definer set search_path='' as $$
declare uid uuid=sj_private.require_player(); expired uuid;
begin
 -- A test left with saved answers is scored here, because the next start may
 -- be a day away. The two minutes match the time a slow submit still counts.
 -- Locking first means two lists loading together score it only once.
 for expired in select x.subtopic_id from public.topic_tests x
  where x.user_id=uid and x.attempt_id is not null and x.completed_at is null
   and x.deadline_at<now()-interval '2 minutes'
   and exists(select 1 from jsonb_array_elements(x.answers) a where a<>'null'::jsonb)
  order by x.subtopic_id for update
 loop
  perform sj_private.finish_topic_test(uid,expired);
 end loop;
 return (with counts as (
  select s.id,s.category_id,s.name,s.sort_order,count(ready.id)::int questions,
         count(ready.id) filter(where ready.id=any(t.seen))::int done,t.best_score,
         coalesce(t.completed_at is null and t.deadline_at>now(),false) in_progress,
         sj_private.is_today(t.started_at) used_today
  from public.subtopics s
  left join public.topic_tests t on t.subtopic_id=s.id and t.user_id=uid
  left join lateral sj_private.topic_questions(s.id) ready(id) on true
  where s.is_active
  group by s.id,t.user_id,t.subtopic_id
 )
 select coalesce(jsonb_agg(jsonb_build_object('id',c.id,'name',c.name,'slug',c.slug,
   'seconds',sj_private.topic_test_seconds(c.slug),
   'topics',(select coalesce(jsonb_agg(jsonb_build_object('id',k.id,'name',k.name,
      'question_count',k.questions,'done_count',k.done,'best_score',k.best_score,
      'in_progress',k.in_progress,'done_today',k.used_today and not k.in_progress)
      order by k.questions<10,k.sort_order,k.name),'[]')
     from counts k where k.category_id=c.id)) order by c.sort_order),'[]')
 from public.categories c where c.is_active);
end $$;

-- Starts today's test, or returns the one still running for this topic.
create or replace function public.start_topic_test(topic_id uuid) returns jsonb
language plpgsql security definer set search_path='' as $$
declare uid uuid=sj_private.require_player(); t public.topic_tests; subject text; last_asked uuid[];
        picked uuid[]; started timestamptz; seconds int;
begin
 perform sj_private.rate_limit('topic_test_start',30);
 select c.slug into subject from public.subtopics s join public.categories c on c.id=s.category_id
 where s.id=topic_id and s.is_active and c.is_active;
 if subject is null then raise exception 'TOPIC_UNAVAILABLE'; end if;
 seconds=sj_private.topic_test_seconds(subject);
 insert into public.topic_tests(user_id,subtopic_id) values(uid,topic_id) on conflict do nothing;
 select * into t from public.topic_tests where user_id=uid and subtopic_id=topic_id for update;

 if t.attempt_id is null or t.completed_at is not null or t.deadline_at<=now() then
  if sj_private.is_today(t.started_at) then raise exception 'TOPIC_TEST_DONE_TODAY'; end if;
  -- Time ran out while away: keep the answers that were saved. A test left
  -- without any answer is dropped, and its questions stay unused.
  if t.attempt_id is not null and t.completed_at is null
     and exists(select 1 from jsonb_array_elements(t.answers) a where a<>'null'::jsonb) then
   perform sj_private.finish_topic_test(uid,topic_id);
   select * into t from public.topic_tests where user_id=uid and subtopic_id=topic_id;
  end if;
  last_asked=array(select (q->>'id')::uuid from jsonb_array_elements(t.questions) q);
  -- Unused questions first. Older ones only fill the gap, and the latest
  -- test's questions come back last.
  picked=array(select id from sj_private.topic_questions(topic_id) id
   order by id=any(t.seen),(id=any(t.seen) and id=any(last_asked)),random() limit 10);
  if cardinality(picked)<10 then raise exception 'NOT_ENOUGH_QUESTIONS'; end if;
  started=clock_timestamp();
  update public.topic_tests set attempt_id=gen_random_uuid(),
   questions=(select jsonb_agg(sj_private.question_snapshot(id) order by random()) from unnest(picked) id),
   answers=(select jsonb_agg(null::text) from generate_series(1,10)),
   correct_count=null,is_new_best=false,started_at=started,
   deadline_at=started+make_interval(secs=>seconds),completed_at=null,updated_at=started
  where user_id=uid and subtopic_id=topic_id returning * into t;
 end if;

 return jsonb_build_object('attempt_id',t.attempt_id,'total_seconds',seconds,
  'remaining_ms',greatest(0,floor(extract(epoch from t.deadline_at-clock_timestamp())*1000))::int,
  'answers',t.answers,
  'questions',(select jsonb_agg(sj_private.safe_question(q) order by n)
               from jsonb_array_elements(t.questions) with ordinality list(q,n)));
end $$;
commit;
